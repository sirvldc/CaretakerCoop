-- GPL-3.0. Integration of the gameplay modules listed in THIRD_PARTY.md.
local S={}
local U=require("UEHelpers")
local net=require("bridge")
local crew=require("crew")
local log,host,slot,focus,started,nextSave,step,restart,quitting
local now=os.clock
local CHECKPOINT_INTERVAL=5*60
local function pc() return U.GetPlayerController() end
function RotP(r) return r and (r.pitch or r.Pitch) end
function Rot(p,y,r) return {pitch=p,Pitch=p,Yaw=y,Roll=r} end
local function summon(path,spawn,rot)
    if not path:match("^/Game/[%w_/]+%.[%w_]+_C$") then return end
    local cls=StaticFindObject(path)
    if not (cls and cls:IsValid()) then
        pcall(LoadAsset,(path:gsub("_C$","")))
        cls=StaticFindObject(path)
    end
    if not (cls and cls:IsValid() and cls:IsChildOf(StaticFindObject("/Script/Engine.Actor"))) then
        log("unavailable actor class %s",path)
        return
    end
    local pawn=pc().Pawn
    if spawn then
        local base=StaticFindObject("/Script/Voyage.VoyageNPCBaseCharacter")
        if not base or not base:IsValid() or not cls:IsChildOf(base) then return end
        return pawn:GetWorld():SpawnActor(cls,spawn,rot)
    end
    local l=pawn:K2_GetActorLocation()
    return pawn:GetWorld():SpawnActor(cls,{X=l.X,Y=l.Y,Z=l.Z+450},Rot(0,0,0))
end
local world={}
local ordered={}
for name in ("doors ladders questworld quests props drops power prog build boat weather ocean swarms npc boxes machines repair vehicles paint terminals"):gmatch("%S+") do
    world[name]=require(name)
    ordered[#ordered+1]=name
end
local inv=require("inv")
local recovery=require("recovery")
local function other()
    local p=focus and crew.peers[focus]
    if p and p.actor and p.actor:IsValid() then return p.actor end
    return crew.primary()
end
local problems,counts={},{}
local function run(name,fn,...)
    local before=now()
    local ok,err=pcall(fn,...)
    local elapsed=now()-before
    if elapsed>=.03 and before>=(S.nextSlowLog or 0) then
        S.nextSlowLog=before+2
        log("slow callback %s %.0f ms",name,elapsed*1000)
    end
    if not ok then
        local n=(problems[name] or 0)+1
        problems[name]=n
        if n<4 or n%200==0 then log("error %s #%d %s",name,n,tostring(err)) end
    end
end
local function dispatch(id,m)
    if m[1]=="ready" then world.swarms.catchup(id) end
    if m[1]=="joined" then
        log("joined slot %d",id)
        world.npc.rejoin(id)
        world.props.catchup(id)
        world.swarms.catchup(id)
        -- Existing peers still use their aliases when another player joins.
        return
    end
    if m[1]=="left" then
        world.props.depart(id)
        world.boat.releaseSlot(id)
        world.power.depart(id)
        world.vehicles.depart(id)
        world.boxes.releaseSlot(id)
        world.build.releaseSlot(id)
    end
    if crew.receive(id,m) then return end
    for _,name in ipairs(ordered) do
        if world[name].handle(m) then return end
    end
end
local function receive(id,m)
    counts[m[1]]=(counts[m[1]] or 0)+1
    focus=id
    net.sender=id
    run("receive "..m[1],dispatch,id,m)
    focus,net.sender=nil,nil
end
function S.start(profile,role,printer)
    slot=assert(tonumber(profile:match("([1-4])$")))
    host=slot==1
    assert(role==(host and "host" or "guest"))
    started,step,log=now(),0,printer
    nextSave=started+30
    net.init(profile)
    if not host and profile:match("^crew_%x+_[234]$") then
        restart="ue4ss/Mods/CaretakerCoop/io/"..profile.."/restart"
    end
    require("native").init(log)
    local guard=require("nullguard")
    guard.init(log)
    guard.arm()
    local w=world
    w.props.isHost=host
    w.props.slotTag=({"h","g","j","k"})[slot]
    w.doors.host=host
    w.doors.init(net,log)
    w.ladders.init(net,log)
    w.questworld.init(net,log)
    w.quests.init(net,log,pc)
    w.props.init(net,log,pc,now)
    w.drops.init(net,log,pc,now,w.props)
    w.power.init(net,log,pc,now,w.props,summon,host,other)
    w.boat.init(net,log,pc,now,host)
    w.boat.onJump=function() run("boat jump",w.power.boatJump) end
    w.vehicles.init(net,log,pc,now,w.boat)
    w.weather.init(net,log,pc,now,w.props,summon,host)
    w.ocean.init(net,log,pc,now,w.props,host)
    w.swarms.init(net,log,pc,now,host,other)
    w.npc.init(net,log,pc,now,summon,host)
    w.npc.peer=other
    w.npc.closest=function(loc)
        local id=crew.nearest(loc)
        if id then return id,crew.peers[id].actor end
    end
    w.npc.boats=w.boat.list
    w.boxes.init(net,log,pc,now,w.props,host)
    w.machines.init(net,log,pc,now,w.props,w.boxes,host)
    w.drops.machines=w.machines
    w.repair.init(net,log,pc,now,w.props,w.boxes)
    w.terminals.init(net,log,now,w.boxes,w.props)
    w.prog.init(net,log,pc,now)
    w.build.init(net,log,now,w.props,summon,pc)
    w.build.nearest=crew.nearest
    w.build.peerLocation=function() local a=other() return a and a:K2_GetActorLocation() end
    w.paint.init(net,log,now,function() return host end)
    require("alone").init(log,pc,function() return role end,other)
    local function key() return profile end
    inv.init(log,pc,{role=function() return role end,guestKey=key,guestNameKey=function() end,home=key,ownOrigin=function() end},profile,w.props)
    crew.init(slot,log,pc,w.boxes,summon)
    -- crew.init replaces the table, including on a map reload.
    w.npc.peers=crew.peers
    w.swarms.peers=crew.peers
    recovery.init(log,pc)
    w.props.ignoreActor=w.boxes.skip
    for _,name in ipairs({"npc","props","vehicles"}) do
        w.boat.addFrame(function() run(name.." frame",w[name].frame) end)
    end
    w.boat.addFrame(function() run("crew frame",crew.frame) end)
    w.boat.addFrame(function() run("power frame",w.power.frame) end)
    if host then
        require("lifetime").key(Key.F8,function() nextSave=0 end)
    end
    log("session active %s slot %d",role,slot)
end
local function save()
    for _,sub in ipairs(FindAllOf("VoyageGameStateSubsystem") or {}) do
        if sub:IsValid() and not sub:HasPendingSaveGame() then
            world.props.checkpoint()
            local ok=sub:RequestSaveGame("CC_Checkpoint")
            log("checkpoint request %s",tostring(ok))
            if ok then nextSave=now()+CHECKPOINT_INTERVAL return end
        end
    end
end
function S.fast()
    if quitting or recovery.dead then return end
    net.read(receive,log)
    run("movement",crew.fast)
    net.flush()
end
function S.tick()
    if quitting then return end
    step=step+1
    if restart and step%10==0 then
        local f=io.open(restart,"r")
        if f then
            f:close()
            if os.remove(restart) then
                -- The launcher only requests an orderly exit for this isolated guest.
                -- Allow the last backpack write to complete before the new profile starts.
                run("inventory",inv.tick,now()+10)
                log("Host migration: closing isolated guest")
                local controller=pc()
                U.GetKismetSystemLibrary():QuitGame(controller,controller,0,false)
                quitting=true
                return
            end
        end
    end
    local w=world
    run("recovery",recovery.tick)
    require("lifetime").paused=recovery.dead
    if recovery.dead then return end
    run("players",crew.tick)
    run("inventory",inv.tick,now())
    run("doors",w.doors.flush)
    for _,name in ipairs({"props","boat","build"}) do run(name.." hooks",w[name].arm) end
    for i,name in ipairs(ordered) do
        if name~="doors" and (name=="boat" or name=="props" or name=="power" or name=="vehicles" or name=="drops" or i%3==step%3) then
            run(name,w[name].tick,now())
        end
    end
    net.flush()
    if host and not recovery.dead and now()>nextSave then nextSave=now()+10 run("checkpoint",save) end
    if step%40==1 then
        local slots={}
        for id,p in pairs(crew.peers) do
            if p.actor and p.actor:IsValid() then slots[#slots+1]=id end
        end
        table.sort(slots)
        net.status(table.concat(slots,","),next(problems) or "")
    end
    if step%200==0 then
        local count=0
        for id,p in pairs(crew.peers) do
            if p.actor and p.actor:IsValid() then
                local l=p.actor:K2_GetActorLocation()
                log("remote %d at %.1f %.1f %.1f visible=%s anim=%s pack=%s",id,l.X,l.Y,l.Z,
                    tostring(p.actor.Mesh:IsVisible()),tostring(p.actor.Mesh:GetAnimInstance():IsValid()),p.inv.summary())
                count=count+1
            end
        end
        log("tick %d, %d remote actors",step,count)
        -- Read the Lua heap size without forcing a collection on the game thread.
        if step%1000==0 then
            local ok,kib=pcall(collectgarbage,"count")
            if ok and type(kib)=="number" then log("Lua heap %.1f MiB",kib/1024) end
        end
        local summary={}
        for k,v in pairs(counts) do summary[#summary+1]=k.."="..v end
        table.sort(summary)
        log("received %s",table.concat(summary," "))
    end
end
return S
