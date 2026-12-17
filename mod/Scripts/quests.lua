-- GPL-3.0, adapted for CaretakerCoop 2026-12-16. See THIRD_PARTY.md.
-- Each player's quest state lives in their own PlayerState.PlayerGameProgress.Quests
-- .QuestState (quest id -> VoyageQuestData) and the world save carries the host's, so
-- a friend joining later gets every quest the host finished (bench 2026-12-05). A quest
-- the guest finished stayed in the guest's game only and came back unfinished from the
-- host's next save: players saw quests start over (issue #3, 2026-12-05). A finished
-- quest is now sent and the other game completes it too (CompleteQuest). The log
-- records every change of status and task progress for the bug reports.
-- A step done by the guest before the host counted only in the guest's game, and
-- the host could then never finish the quest (issue #4 point 6, 2026-12-05): each
-- task one game completes is sent. CompleteTask does nothing to the quests' own logic
-- tasks (type 18, e.g. BP_QuestLogic_LazarusRackState: true, no change; bench
-- 2026-12-05), so each game keeps the tasks the other finished, and once every task is
-- done in one game or the other the quest is completed in both (CompleteQuest).
local M = {}

local POLL_SECONDS = 3
local STATUS = { [0] = "None", "Available", "Unavailable", "Starting", "InProgress", "Ready", "Completed", "Failed", "Aborted" }

local net, log, localPC
-- Keep incoming work across level streaming. Only the journal can confirm it.
local pending, otherTasks, nextShare = {}, {}, 0
local lastPoll = -100
local known                 -- quest name -> "status tasks", nil until the first read
local RECYCLING = "DA_Quest_Main_NEW_Rags_to_Riches"
local received, published, nextSnapshot = {}, {}, 0

local function read()
    local pc = localPC()
    local ps = pc and pc.PlayerState
    if not (ps and ps:IsValid()) then return nil end
    local out = {}
    ps.PlayerGameProgress.Quests.QuestState:ForEach(function(k, v)
        local name = k:get().PrimaryAssetName:ToString()
        local d = v:get()
        local tasks = {}
        d.TaskProgress:ForEach(function(i, n) tasks[#tasks + 1] = i:get() .. "=" .. n:get() end)
        table.sort(tasks)
        local st = d.Status
        out[name] = (STATUS[st] or tostring(st)) .. (#tasks > 0 and (" " .. table.concat(tasks, ",")) or "")
    end)
    return out
end

function M.init(netModule, logFn, localPCFn)
    net, log, localPC = netModule, logFn, localPCFn
end

local questCache = {}
local function questAsset(name)
    local c = questCache[name]
    if c and c:IsValid() then return c end
    for _, q in ipairs(FindObjects(0, "VoyageQuest", "", 0, 0, false) or {}) do
        local ok, hit = pcall(function()
            return q:IsValid() and q:GetFName():ToString() == name and not q:GetFullName():find("Default__", 1, true)
        end)
        if ok and hit then questCache[name] = q return q end
    end
end

local function taskDone(name, idx)
    local quest = questAsset(name)
    local sub = FindFirstOf("VoyageQuestSubsystem")
    if not (quest and sub and sub:IsValid()) then return nil end
    local qo = sub:GetQuestObject(localPC(), quest)
    if not (qo and qo:IsValid()) then return nil end
    return qo:IsTaskCompleted(idx)
end

-- This quest's progress map stores completion bits. The journal reads the
-- amounts from live Blueprint instances. Never edit a quest asset or template.
local function recycleProgress(now, t)
    if not now[RECYCLING] or not now[RECYCLING]:match("^InProgress") then return end
    local q = questAsset(RECYCLING)
    local sub = FindFirstOf("VoyageQuestSubsystem")
    if not (q and sub and sub:IsValid()) then return end
    local qo = sub:GetQuestObject(localPC(), q)
    if not (qo and qo:IsValid()) then return end
    local parent = qo:GetFullName():match("^%S+ (.+)$")
    if not parent or not parent:find(":VoyageQuestSubsystem_",1,true) then return end
    local prefix = "BP_QuestLogic_Recycle_C " .. parent .. "."
    local refresh = t >= nextSnapshot
    for _,obj in ipairs(FindAllOf("BP_QuestLogic_Recycle_C") or {}) do
        if obj:IsValid() and obj:GetFullName():sub(1,#prefix) == prefix then
            local i, total, target = obj.TaskIndex, obj.TotalRecycled, obj.Required
            if i >= 0 and i <= 2 and target == 10 and total >= 0 then
                local progress = math.min(total, target)
                local amount = received[i] or 0
                if amount > progress then
                    obj.TotalRecycled = amount
                    progress = math.min(obj.TotalRecycled, target)
                    log("recycle task %d: %d -> %d of %d", i,total,progress,target)
                end
                if refresh or published[i] ~= progress then
                    if net.send("recycle",i,progress) then published[i] = progress end
                end
            end
        end
    end
    if refresh then nextSnapshot = t + 15 end
end

local function tasksOf(s)
    local out = {}
    for i, n in (s or ""):gmatch("(%d+)=(%d+)") do out[tonumber(i)] = tonumber(n) end
    return out
end

local function reconcile(name, status, t)
    if status:match("^Completed") then
        pending[name], otherTasks[name] = nil, nil
        return
    end
    if not (status:match("^InProgress") or status:match("^Ready")) then return end
    local tasks = otherTasks[name]
    if not (pending[name] or tasks) then return end
    local quest = questAsset(name)
    local sub = FindFirstOf("VoyageQuestSubsystem")
    if not (quest and sub and sub:IsValid()) then return end
    if not pending[name] then
        local qo = sub:GetQuestObject(localPC(), quest)
        if not (qo and qo:IsValid()) then return end
        local required, missing, todo = 0, 0, {}
        -- Never call an engine method on an unverified remote array index.
        quest.TasksArray:ForEach(function(i, entry)
            local idx = i-1
            local done = qo:IsTaskCompleted(idx)
            if tasks[idx] and not done and tasks[idx] <= t then todo[#todo+1]=idx end
            if not entry:get().bOptional then
                required = required+1
                if not done and not tasks[idx] then missing = missing+1 end
            end
        end)
        if required == 0 or missing > 0 then
            for _,idx in ipairs(todo) do
                -- Some BP tasks return success without changing the quest.
                -- Keep their evidence for the union, without replaying effects.
                tasks[idx] = t+6
                local result = sub:CompleteTask(localPC(), quest, idx)
                if result then tasks[idx] = math.huge end
                log("quest %s task %d requested: %s", name,idx,tostring(result))
            end
            return
        end
        pending[name]=0
    end
    if pending[name] <= t then
        pending[name]=t+6
        local result = sub:CompleteQuest(localPC(),quest,false)
        log("quest %s completion requested: %s",name,tostring(result))
        if result then pending[name]=t+30 end
    end
end

function M.handle(msg)
    if msg[1] == "recycle" then
        local i, amount = tonumber(msg[3]), tonumber(msg[4])
        if i and i%1 == 0 and i >= 0 and i <= 2 and amount and amount%1 == 0 and amount >= 0 and amount <= 10 then
            received[i] = math.max(received[i] or 0, amount)
        end
        return true
    end
    if msg[1] ~= "questtask" and msg[1] ~= "questdone" then return false end
    local name=msg[3]
    if not name or #name > 160 or not name:match("^[%w_%-]+$") then return true end
    if known and known[name] and known[name]:match("^Completed") then return true end
    if msg[1] == "questtask" then
        local i = tonumber(msg[4])
        if not (msg[3] and i and i%1 == 0 and i >= 0 and i <= 255) then return true end
        if msg[3] == RECYCLING then
            if i > 2 then return true end
            received[i] = 10
        end
        otherTasks[name]=otherTasks[name] or {}
        otherTasks[name][i]=otherTasks[name][i] or 0
    else
        pending[name]=pending[name] or 0
    end
    return true
end

function M.tick(t)
    if t - lastPoll < POLL_SECONDS then return end
    lastPoll = t
    local ok, now = pcall(read)
    if not ok then
        if known ~= false then log("uppdrag: gick inte att läsa (%s)", tostring(now)) end
        known = false
        return
    end
    if not now then return end
    local okR, errR = pcall(recycleProgress,now,t)
    if not okR then log("recycle progress unavailable: %s",tostring(errR)) end
    if not known then
        local list, n = {}, 0
        for name, s in pairs(now) do n = n + 1 list[#list + 1] = name .. " " .. s end
        table.sort(list)
        log("uppdrag: %d i världen: %s", n, table.concat(list, "; "))
    end
    local refresh = t >= nextShare
    if refresh then nextShare = t+15 end
    for name,s in pairs(now) do
        local before=known and known[name]
        if before ~= s and known then log("quest %s: %s -> %s",name,before or "new",s) end
        -- A peer joining with an older checkpoint missed the original edges.
        if refresh or before ~= s then
            if s:match("^Completed") then
                net.send("questdone",name)
            elseif s:match("^InProgress") or s:match("^Ready") then
                for idx,n in pairs(tasksOf(s)) do
                    if n > 0 then
                        local okT,done=pcall(taskDone,name,idx)
                        if okT and done then net.send("questtask",name,idx) end
                    end
                end
            end
        end
        local okQ,errQ=pcall(reconcile,name,s,t)
        if not okQ then log("quest %s pending: %s",name,tostring(errQ)) end
    end
    known = now
end

function M.reset()
    received, published, nextSnapshot = {}, {}, 0
    known, lastPoll, pending, questCache, otherTasks, nextShare = nil, -100, {}, {}, {}, 0
end

return M
