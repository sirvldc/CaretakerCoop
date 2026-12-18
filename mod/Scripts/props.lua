-- GPL-3.0, adapted for CaretakerCoop 2026-12-16. See THIRD_PARTY.md.
-- Carried objects: whatever the local player's PhysicsGrabComponent holds is
-- sent 20 times a second, and for a few seconds after release so the landing
-- matches. Objects are matched by their save id (VoyagePersistentActorComponent
-- .PersistentUniqueId), because the actors themselves get runtime names that
-- differ between the two games. The receiver places the object every frame
-- with physics off, eased between updates and relative to the boat it is on.
local M = {}

local native = require("native")

-- Dead objects answer false without a line in the report log (see alive.lua).
local alive = require("alive")

local GRAB_CLASS = "/Script/Voyage.PhysicsGrabComponent"
local PERSIST_CLASS = "/Script/Voyage.VoyagePersistentActorComponent"
local MISC = "/Script/Voyage.Default__VoyageMiscBlueprintFunctionLibrary"
local KML = "/Script/Engine.Default__KismetMathLibrary"
local REMOTE_TIMEOUT = 1.5

-- The class objects are looked up once, not by name each time: grabbed() and
-- stowed() run several times a tick, and every StaticFindObject searches all
-- objects in the game. An invalid one (world change) is looked up again.
local classCache = {}
local function cls(path)
    if not path then return nil end
    local c = classCache[path]
    if c and c:IsValid() then return c end
    c = StaticFindObject(path)
    classCache[path] = c
    return c
end

local net, log, localPC, now
local held, heldId, releasedAt = nil, nil, nil
local hiddenOnBack = {}   -- wired id -> true: the other player carries it on the back
local HELD_INTERVAL = 1 / 30
local lastHeldSent = -100
local weldSent = false
local remote = {}   -- id -> { comp, lastUpdate, from, to, span, boatKey }
local boxQuiet = {}  -- box root address -> until time: placed by a message, not moved here
local current, place, loosen
-- Crates the guest lets go of are settled by the host. On the guest's boat,
-- which the mod moves every frame, they bounced around, knocked other crates
-- loose and never welded. So the guest freezes its crate and follows the
-- host's copy, which falls on the host's steady boat and is welded there.
local FREEZE_GRACE = 0.15
local LIFT_ON_RELEASE = 40
local WATCH_SECONDS = 15
local REST_MOVE, REST_TICKS = 3, 10
local WELD_IGNORE = { 6, 22 }
local WELDED_TYPE, LOOSE_TYPE = 22, 5
M.isHost = false
M.sentDrops = {}    -- own ids drops.lua sent, so ocean.lua does not send them again
M.claimedPaths = {} -- actor paths drops.lua made as copies of the peer's drops
local missing = {}
-- Poses, rest and weld for a drop whose copy is not made here yet: the owner's
-- grinder output landed and rested before the copy existed, which then hung at
-- the outlet (2026-11-19). Replayed when drops.lua links the copy (M.claimed).
local early = {}    -- id -> { t, pose, rest, weld }
local EARLY_SECONDS = 30
local function noteEarly(id, field, value)
    local e = early[id]
    if not e or now() - e.t > EARLY_SECONDS then e = { t = now() } early[id] = e end
    if field=="pose" then
        e.rest,e.release,e.weld=nil,nil,nil
        e.sender=net.sender
    elseif field=="weld" then
        e.weldSender=net.sender
        e.t=now()
    end
    e[field] = value
end

-- Persistent components are looked up on demand. NotifyOnNewObject is not used
-- here: thousands of them are created on the streaming thread, and entering Lua
-- from there while the game thread runs the mod crashes UE4SS.
local persistComps, byId, lastScan = {}, {}, -100
local indexed = {}          -- component address -> true once in byId

local function scanPersistent()
    if now() - lastScan < 2 then return false end
    lastScan = now()
    -- 0x30: no class defaults or templates (see boxes.scan), a third fewer.
    local ok, found = pcall(native.all, "VoyagePersistentActorComponent", 0x30)
    if not ok or not found then
        ok, found = pcall(FindAllOf, "VoyagePersistentActorComponent")
    end
    persistComps = (ok and found) or {}
    log("sökte föremål: %d hittade", #persistComps)
    return true
end

-- Only the save id is shared; runtime ids differ between the two games.
-- Actors placed in the level (_UAID_ in the name) go by their path, the same
-- in both games: three quay solar panels shared one save id (2026-11-16), and
-- cables and repairs went to the wrong one.
local function idOf(pc)
    if not pc then return nil end
    local id = pc.PersistentUniqueId
    if not id or id == 0 then return nil end
    -- A merged-away actor keeps no owner: GetOwner() came back empty and the match
    -- threw into the log (0.2.44). The save id is still the answer.
    local okP, path = pcall(function()
        local owner = pc:GetOwner()
        if not alive.of(owner) then return nil end
        return owner:GetFullName():match("%S+%s+(%S+)")
    end)
    if okP and path and path:find("_UAID_", 1, true) then return path end
    return tostring(id)
end

local UTILS = "/Script/Voyage.Default__VoyageInventoryUtils"
local function itemName(actor)
    if not alive.of(actor) then return nil end
    local ok, it = pcall(function() return actor.CurrentVisualizeItem end)
    if not (ok and it and it:IsValid()) then
        ok, it = pcall(function() return StaticFindObject(UTILS):FindItemForActor(actor) end)
    end
    if ok and it and it:IsValid() then return it:GetFName():ToString() end
end

-- Loose items the game creates when an area loads for the first time get their
-- save ids in creation order, which differs between the two games: the same scrap
-- at the same spot had another id there, and its id named a book 76 m away (bench
-- 2026-12-15, DepotA; Gearpuller: looted rooms stayed full for the other). A bare id
-- goes with its class, item and place, and the receiver checks it (resolveIdent).
local function movingName(actor)
    local item=itemName(actor)
    if item then return item end
    local ok,mesh=pcall(function() return actor.RootComponent.StaticMesh:GetFName():ToString() end)
    if ok and mesh and mesh:match("^[%w_]+$") then return "mesh:"..mesh end
end
local beforeGrab={}
local function identOf(actor,moving)
    local item = moving and movingName(actor) or itemName(actor)
    if not item then return nil end
    local l = actor:K2_GetActorLocation()
    local prev=moving and beforeGrab[actor:GetAddress()]
    if prev and now()-prev.t<15 and prev.name==actor:GetFullName()
        and (prev.X-l.X)^2+(prev.Y-l.Y)^2+(prev.Z-l.Z)^2<350^2 then l=prev end
    return string.format("@%s@%s|%.0f|%.0f|%.0f", actor:GetClass():GetFName():ToString(), item, l.X, l.Y, l.Z)
end
local identLeft = {}   -- wired id -> { fp, n }: the first poses of a carry carry the ident
local identNone = {}   -- peer ids whose item is not here: our thing with that id is another one
-- A zero-ID pickup needs a stable address for the duration of a carry.
-- Key by both object name and address because UE reuses freed addresses.
local looseIds,looseSerial={},0
local function looseName(a)
    return tostring(a:GetAddress()).."@"..a:GetFullName()
end
local function looseId(a,pc)
    local k=looseName(a)
    if not looseIds[k] and movingName(a) then
        looseSerial=looseSerial+1
        local id="u"..(M.slotTag or "h")..tostring(looseSerial)
        looseIds[k]=id
        M.aliasLoose(id,pc)
    end
    return looseIds[k]
end
local removedZero = {}  -- addresses of items without a save id removed on the peer's word

local DOOR_CLASS = "/Game/Blueprints/Modules/Utility/Door/BP_DoorBase.BP_DoorBase_C"

-- Both games start from the same save, so they hand out the same new save
-- ids: the guest's copy of one host drop got the id of another host drop, and
-- the scan below let it answer for that one (2026-11-15). Paired ids win.
local aliased = {}          -- peer id -> our component
function M.aliasLoose(id,pc)
    M.retiredAlias[id]=nil
    aliased[id]=pc
    looseIds[looseName(pc:GetOwner())]=id
end
local pairedLocal = {}      -- our ids that are copies of a peer object

-- Things made during the session carry their maker on the wire: "h<id>" was
-- made by the host, "g<id>" by the guest. Both games hand out the same new
-- ids in step, so a bare new id named one thing here and another there: the
-- host's rubber and the guest's cloth shared one, and poses moved the wrong
-- copy (2026-11-19); a flamethrower the guest dropped vanished when the host
-- picked it up (2026-11-20). Ids from the save stay bare, the same in both.
local ownNew = {}           -- our ids made here this session
local function myTag() return M.slotTag or "h" end

-- A component found earlier may have been freed with its streamed-out cell and its
-- address taken by another object, which is valid and answered for the old id: a
-- gone message for scrap at Lazarus Complex removed two floodlights at the quay in
-- the guest's game, which crashed a second later (bench 2026-12-12). A hit counts only
-- while it still carries the id.
local function stillIs(pc, id)
    if not (pc and pc:IsValid()) then return false end
    if id:find("_UAID_", 1, true) then
        local ok, pid = pcall(idOf, pc)
        return ok and pid == id
    end
    local ok, raw = pcall(function() return tostring(pc.PersistentUniqueId) end)
    return ok and raw == id
end

local function findLocal(id)
    local hit = byId[id]
    if stillIs(hit, id) then return hit end
    byId[id] = nil
    -- Each component is indexed once it has its id, and only after a fresh
    -- scan: going through all of them on every miss took up to 28 ms, and a
    -- charge message with many unknown modules 19 ms (2026-11-17).
    for _, pc in ipairs(scanPersistent() and persistComps or {}) do
        -- Keyed by address and raw id together: a freed address is reused.
        local okA, addr, raw = pcall(function() return pc:IsValid() and pc:GetAddress(), pc.PersistentUniqueId end)
        if okA and addr and raw and raw ~= 0 and indexed[addr] ~= raw then
            local okId, pid = pcall(idOf, pc)
            if okId and pid then byId[pid] = pc indexed[addr] = raw end
        end
    end
    hit = byId[id]
    if stillIs(hit, id) then return hit end
    return nil
end

-- Levels of a portable module (barrel, battery): each game counts its resources
-- itself, and a half-full diesel barrel carried by one came out full or empty at
-- the other (user 2026-11-18). The one who let it go sends what it held, the
-- other sets its copy exactly. Resource types 0..31 with a capacity.
local MODULE_CLASS = "/Script/Voyage.VoyageModuleComponent"
local function levelsOf(actor)
    -- The game hands back null components too (a merged-away actor keeps one), and
    -- IsValid itself threw into the log on those (0.2.44).
    if not alive.of(actor) then return nil end
    local m = actor:GetComponentByClass(StaticFindObject(MODULE_CLASS))
    if not alive.of(m) then return nil end
    local out = {}
    for t = 0, 31 do
        local okM, max = pcall(function() return m:GetMaxResourceAmount(t) end)
        if okM and max and max > 0 then
            out[#out + 1] = string.format("%d=%.2f", t, m:GetTotalResourcesAmountForType(t))
        end
    end
    if #out > 0 then return table.concat(out, ",") end
end

local function sendLevels(comp, wiredId)
    local okL, lv = pcall(function() return levelsOf(comp:GetOwner()) end)
    if okL and lv then net.send("lvl", wiredId, lv) end
end

local function findById(id)
    -- Save ids are mostly large negative numbers.
    local tag, rest = id:match("^([hgjk])(%-?%d+)$")
    if tag then
        if tag == myTag() then return findLocal(rest) end
        local paired = aliased[id]
        if paired and paired:IsValid() then return paired end
        return nil
    end
    local paired = aliased[id]
    if paired and paired:IsValid() then return paired end
    if identNone[id] then return nil end
    -- Our copy of some other peer object that happens to carry this id. Checked
    -- before the index too: there the peer's pose for its own new item moved our
    -- unrelated copy, and the two games removed each other's items (2026-11-19).
    if pairedLocal[id] then return nil end
    -- Nor something we made this session: the peer names those "h"/"g". A bare
    -- id here is something the peer's game made unmarked; its removal took
    -- the guest's own fresh iron with the same id (2026-11-20).
    if ownNew[id] then return nil end
    return findLocal(id)
end

-- Objects that disappear for real (picked up into the inventory, demolished)
-- end play with reason Destroyed; streaming out uses other reasons. The other
-- game removes the same object. Ids removed on request are not echoed back.
local END_DESTROYED = 0
-- Creatures and things placed in the level (_UAID_ in the name: nests, cameras)
-- are shot from far away; a camera 63 m off and a nest 40 m off were thrown
-- away as unloads and stayed alive at the other player (bench 2026-12-10).
-- Streaming out does not end play with Destroyed, so this reach can be long.
M.FIXED_FAR = 20000
local removedByPeer = {}

-- Items dropped by one player get a different save id in each game; toPeer
-- translates our id to theirs when sending, byId maps theirs to our component.
local toPeer = {}
-- Only explicit destruction queues an alias for removal. A stream-out
-- or temporary invalid wrapper is not sufficient evidence on its own.
M.retiredAlias={}
local function wire(id)
    if toPeer[id] then return toPeer[id] end
    if ownNew[id] then return myTag() .. id end
    return id
end

M.wire = wire
-- Something made here this session (a drop, a module, a cable, ocean loot).
function M.markOwn(id) if id then ownNew[tostring(id)] = true end end
-- Our copy of something the peer made.
function M.isCopy(id) return toPeer[id] ~= nil end
function M.suppressGone(localId) removedByPeer[localId] = true end
-- Local clean-ups (the guest emptying its copy of the host's inventory) are
-- not removals the peer should mirror.
local muteUntil = 0
local goneQueue = {}
local reloadWait = {}
-- Junk taken apart with the dismantle tool spawns in each game with its own save id:
-- the gone message found nothing and the other player could take it apart again for
-- the same materials (Zanek31 2026-12-07, 136 and 274 misses in one evening). Its
-- class and place go along, and the nearest one of that class within PLACE_RADIUS goes.
-- Untested whether both games place it at the same spot: a miss logs the nearest distance.
local BY_PLACE = { BP_Actor_Recycler_C = true }
M.BY_PLACE = BY_PLACE
-- Tight: a wider radius took a neighbouring piece of the same class on the bench.
local PLACE_RADIUS = 50
function M.muteGone(seconds) muteUntil = os.time() + seconds end
M.findById = function(id) return findById(id) end

-- drops.lua: an own drop just sent. The index is refreshed only every 2 s, and the
-- other game's poses for it came first: "saknas här", and the grinder's output hung
-- at the outlet in this game (2026-11-19).
function M.registerOwn(id, pc)
    ownNew[id] = true
    byId[id] = pc
    local ok, addr, raw = pcall(function() return pc:GetAddress(), pc.PersistentUniqueId end)
    if ok then indexed[addr] = raw end
end

function M.alias(peerId, localId, pc)
    M.retiredAlias[peerId]=nil
    toPeer[localId] = peerId
    aliased[peerId] = pc
    if localId ~= peerId then pairedLocal[localId] = true end
end

-- The player character and what hangs on it (equipment, weapons, named after
-- the character) carry the same save id in both games, since both load one
-- save. The host leaving its world sent its character as gone, and the guest
-- removed its own (2026-11-21). Equipment is synced by gear.lua, never here.
-- Matched by name only: a crate stowed on the back hangs on the character too
-- and still counts when it goes.
local PLAYER_CLASS = "BP_FirstPersonCharacter_New_C"
local function onPlayerBody(actor)
    if not actor then return false end
    local ok, res = pcall(function() return actor:GetFName():ToString():find(PLAYER_CLASS, 1, true) ~= nil end)
    return ok and res
end

-- Checkpoint serialization and death can tear down transient actors. A
-- zero-ID teardown in that window cannot establish permanent removal.
local savingUntil,bodyKey=0,nil
function M.checkpoint() savingUntil=now()+2 end
function M.respawning()
    savingUntil=now()+5
    held,heldId,releasedAt=nil,nil,nil
    M.muteGone(5)
end
local function onEndPlay(ctx, reason)
    local okR, r = pcall(function() return reason:get() end)
    if not okR or r ~= END_DESTROYED then return end
    if os.time() < muteUntil then return end
    local actor = ctx:get()
    if onPlayerBody(actor) then return end
    if M.ignoreActor and M.ignoreActor(actor) then return end
    if now()>=savingUntil then pcall(require("drops").mineDestroyed,actor) end
    local pc = actor:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
    if not (pc and pc:IsValid()) then return end
    local id = idOf(pc)
    -- A component may receive its save ID after an early drop or grab.
    local temp=looseIds[looseName(actor)]
    if id and temp then M.alias(temp,id,pc) looseIds[looseName(actor)]=nil end
    -- Items the game spawned without a save id (0: a tower's loot, bench 2026-12-15,
    -- about half of 150 there in both games) go as "0" with their ident only.
    if not id then
        local addr = actor:GetAddress()
        if removedZero[addr] then removedZero[addr] = nil return end
        local key=looseName(actor)
        id=looseIds[key] or "0"
        looseIds[key]=nil
        if now()<savingUntil then return end
    end
    -- The wire name is taken before the id is freed below: the other game knows
    -- this object by it ("h"/"g" for something made this session).
    local wireId = wire(id)
    if aliased[wireId] then M.retiredAlias[wireId]={id=id,at=now()} end
    -- Our object with this id is gone, so the id belongs to the save again: both
    -- games hand out the same new save ids, and this tag kept the id ours for
    -- the rest of the session. A save object sharing the id stayed unreachable
    -- (the guest's barrel was not found at the host after the host's scraps with
    -- the same id went, and a throw of it did nothing, 2026-12-07).
    if ownNew[id] then ownNew[id] = nil end
    if byId[id] then
        if not alive.of(byId[id]) then byId[id] = nil end
    end
    if removedByPeer[id] then removedByPeer[id] = nil return end
    -- Two safety nets from Not The Last Caretaker: an actor destroyed more than
    -- 30 m from this player is the world unloading it, not a removal; and a tick
    -- with more than 25 removals is a mass unload, sent as nothing (flushGone).
    local far = false
    pcall(function()
        local pawn = localPC().Pawn
        local a, b = pawn:K2_GetActorLocation(), actor:K2_GetActorLocation()
        local dx, dy, dz = a.X - b.X, a.Y - b.Y, a.Z - b.Z
        local cls = actor:GetClass():GetFName():ToString()
        local placed = cls:find("^BP_NPC_") or actor:GetFName():ToString():find("_UAID_", 1, true)
        local limit = placed and M.FIXED_FAR or 3000
        far = dx * dx + dy * dy + dz * dz > limit * limit
    end)
    if far then
        log("borta långt bort, räknas som urladdning: %s (id %s)", actor:GetFullName(), id)
        return
    end
    local g = { id = id, wireId = wireId, address=actor:GetAddress(), saving=now()<savingUntil, name = actor:GetFullName() }
    local zero = id == "0" or id:match("^u[hgjk]%d+$")
    local cls = actor:GetClass():GetFName():ToString()
    if cls == "BP_Boat_Barge_PlaceHolder_C" then return end
    if BY_PLACE[cls] then
        local l = actor:K2_GetActorLocation()
        g.place = string.format("%s|%.0f|%.0f|%.0f", cls, l.X, l.Y, l.Z)
    elseif zero or wireId:match("^%-?%d+$") then
        local okI, fp = pcall(identOf, actor)
        if okI and fp then g.place = fp end
    end
    if zero and not g.place then return end
    -- The boat's level instance (its crates, furniture, modules) loads again under a
    -- new name when the player comes back from far away, and its actors end play as
    -- Destroyed right beside the player: the host sent two of the boat's crates as
    -- gone on each trip (bench 2026-12-12). Sent only if nothing with the id is
    -- back after 15 s (the crates came back after more than 5 s once).
    if not zero and (now()<savingUntil or g.name:find("_LevelInstance_", 1, true)) then
        g.at = now() + 5
        reloadWait[#reloadWait + 1] = g
        return
    end
    goneQueue[#goneQueue + 1] = g
end

local function flushGone()
    for i = #reloadWait, 1, -1 do
        local g = reloadWait[i]
        if now() >= g.at then
            table.remove(reloadWait, i)
            -- A destroyed actor stays valid and indexed a while; only another one
            -- (the reloaded level's, under a new instance name) counts.
            byId[g.id] = nil
            indexed={}
            if now() - lastScan >= 0.5 then lastScan = -100 end   -- a fresh scan, not a skipped one
            local pc = findLocal(g.id)
            local ok, back = pcall(function() return pc and alive.of(pc:GetOwner()) and
                (g.saving or pc:GetOwner():GetAddress()~=g.address or pc:GetOwner():GetFullName()~=g.name) end)
            if ok and back then
                log("borta men laddad igen (båtens nivå), skickas inte: %s", g.name)
            elseif (g.tries or 0) < 2 then
                g.tries, g.at = (g.tries or 0) + 1, now() + 5
                reloadWait[#reloadWait + 1] = g
            else
                goneQueue[#goneQueue + 1] = g
            end
        end
    end
    local q = goneQueue
    if #q == 0 then return end
    goneQueue = {}
    if #q > 25 then
        log("%d borttagningar på en gång skickas inte (urladdning), t.ex. %s", #q, q[1].name)
        return
    end
    for _, g in ipairs(q) do
        if g.place then
            if M.rememberCrate and (g.id=="0" or g.id:match("^u[hgjk]%d+$")) then
                local tag,x,y,z=g.place:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
                if tag then M.rememberCrate({[4]=tag,[5]=x,[6]=y,[7]=z}) end
            end
            net.send("gone", g.wireId or wire(g.id), g.place)
        else
            net.send("gone", g.wireId or wire(g.id))
        end
        log("borta: %s (id %s)", g.name, g.id)
    end
end

function M.init(netModule, logFn, localPCFn, nowFn)
    net, log, localPC, now = netModule, logFn, localPCFn, nowFn
end

-- Guest: bumping a welded crate on the boat unwelds it (the game detaches
-- crates on impact). Loose on the guest's boat it bounced or fell through,
-- and the host never knew; it is welded back where it was.
local DETACH_HOOK = "/Script/Voyage.VoyageLocatorSubsystem:OnActorDetached"
local detached = {}   -- { child = path, parent = path }, queued by the hook

-- Registered once the world has settled; during loading EndPlay runs for many
-- actors and entering Lua that often has crashed UE4SS.
-- The hooks stay registered when a world is left and the next one loads; they
-- only act while live (from arm in a settled world until pause/reset). Live
-- through a reload, the teardown and the load sent removals of the save's
-- own objects to the other game.
-- pause holds until the world is left (reset): main arms every tick, and
-- re-armed before the teardown ran, the host still sent its own pawn as gone.
local armed, live, paused = false, false, false
function M.pause() live, paused = false, true end
function M.arm()
    if not paused then live = true end
    if armed then return end
    armed = true
    local ok, err = pcall(require("lifetime").finish, function(ctx, reason)
        if not live then return end
        local okCb, errCb = pcall(onEndPlay, ctx, reason)
        if not okCb then log("endplay-fel: %s", tostring(errCb)) end
    end)
    log("borttagningssynk: %s", ok and "ok" or tostring(err))
    local okD, errD = pcall(require("lifetime").hook, DETACH_HOOK, function(_, child, parent)
        if not live then return end
        pcall(function()
            local c, p = child:get(), parent:get()
            if c and c:IsValid() and p and p:IsValid() and p:GetFName():ToString() == "VehicleMesh"
                and not M.ownsBoat(p:GetOwner()) then
                detached[#detached + 1] = { child = c:GetFullName():match("%S+%s+(%S+)"), parent = p:GetFullName():match("%S+%s+(%S+)") }
            end
        end)
    end)
    log("lossningskrok: %s", okD and "ok" or tostring(errD))
end

-- Returns the grabbed primitive component and the save id of its actor.
local function grabbed()
    local pawn = localPC().Pawn
    if not (pawn and pawn:IsValid()) then return nil end
    local grab = pawn:GetComponentByClass(cls(GRAB_CLASS))
    if not (grab and grab:IsValid()) then return nil end
    local ok, comp = pcall(function() return grab.GrabbedComponent:Get() end)
    if not ok or not (comp and comp:IsValid()) then return nil end
    local owner = comp:GetOwner()
    if not (owner and owner:IsValid()) then return nil end
    -- Doors are grabbed too, but they are synced by doors.lua.
    local door = cls(DOOR_CLASS)
    if door and door:IsValid() and owner:IsA(door) then return nil end
    -- Cables are synced by power.lua; moving the whole actor would tear them.
    local cable = StaticFindObject("/Script/Voyage.ModulesConnectCable")
    if cable and cable:IsValid() and owner:IsA(cable) then return nil end
    -- Levers (the wheel, the throttle) are grabbed to turn them; carried like
    -- a crate, the other game's wheel was turned 90 degrees (2026-11-18).
    -- boat.lua and power.lua sync their values.
    local lever = StaticFindObject("/Script/Voyage.VoyageModuleGenericSwitchActor")
    if lever and lever:IsValid() and owner:IsA(lever) then return nil end
    -- Vehicles (the gyro) are vehicles.lua's. Grabbed by 2an and handed over like
    -- a crate, the host's gyro got the crate's physics, flew 19 m in a second
    -- and was destroyed in both games (user 2026-12-01).
    local vehicle = StaticFindObject("/Script/Voyage.VoyageVehiclePawn")
    if vehicle and vehicle:IsValid() and owner:IsA(vehicle) then return nil end
    local pc = owner:GetComponentByClass(cls(PERSIST_CLASS))
    if not (pc and pc:IsValid()) then return comp, nil end
    local id=idOf(pc)
    local temp=looseIds[looseName(owner)]
    if id and temp then M.alias(temp,id,pc) end
    return comp,id or looseId(owner,pc)
end

-- What the game itself has on the player's back (PhysicsGrabComponent
-- .StowedComponent): anything grabbable under MaxMassStow and
-- MaxStowBoundsRadius, stowed from the hand or straight from the ground.
local function stowed()
    local pawn = localPC().Pawn
    if not (pawn and pawn:IsValid()) then return nil end
    local grab = pawn:GetComponentByClass(cls(GRAB_CLASS))
    if not (grab and grab:IsValid()) then return nil end
    local comp = grab.StowedComponent:Get()
    if not (comp and comp:IsValid()) then return nil end
    local owner = comp:GetOwner()
    if not (owner and owner:IsValid()) then return nil end
    local pc = owner:GetComponentByClass(cls(PERSIST_CLASS))
    if not (pc and pc:IsValid()) then return comp, nil end
    return comp, idOf(pc)
end

local function f1(v) return string.format("%.1f", v or 0) end

-- The game welds a crate to whatever it lands on (bAutoWeld). The welded
-- position is sent relative to the parent's component, both matched by save
-- id and component name, so the other game welds its copy the same way.
local function sendWeld(comp, id)
    local parent = comp:GetAttachParent()
    if not (parent and parent:IsValid()) then log("svetsad id %s men utan förälder", id) return end
    local owner = parent:GetOwner()
    -- Both characters have the same path, so a crate on the back sent as welded
    -- to the character was fastened in the other's own body there and threw them
    -- 100+ m about (player report 29/11). onback covers the back.
    if onPlayerBody(owner) then return end
    local ppc = owner and owner:IsValid() and owner:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
    local pid = ppc and ppc:IsValid() and idOf(ppc)
    -- A wall of the world has no save id; it goes by its path ("p" + path),
    -- or a crate hung on it fell in the other game (2026-11-24).
    local path = not pid and owner and owner:IsValid() and owner:GetFullName():match("%S+%s+(%S+)")
    if not pid and not path then log("svetsad id %s på %s utan spar-id, skickas inte", id, owner and owner:GetFullName() or "?") return end
    local rel = StaticFindObject(KML):MakeRelativeTransform(comp:K2_GetComponentToWorld(), parent:K2_GetComponentToWorld())
    local l = rel.Translation
    local r = StaticFindObject(KML):Quat_Rotator(rel.Rotation)
    net.send("weld", wire(id), pid and wire(pid) or "p" .. path, parent:GetFName():ToString(),
        f1(l.X), f1(l.Y), f1(l.Z), f1(RotP(r)), f1(r.Yaw), f1(r.Roll))
    log("svetsad id %s på %s/%s, skickad", id, owner:GetFullName(), parent:GetFName():ToString())
end

-- GetActorBounds has out parameters, which UE4SS 3.0.1 never frees (see
-- boat.moveActor), and it ran 30 times a second while a crate was carried:
-- each boat's bounds are kept for BOUNDS_SECONDS.
local BOUNDS_SECONDS = 1
local boundsCache = {}      -- actor address -> { at, c, x }

local function bounds(actor)
    local key = actor:GetAddress()
    local b = boundsCache[key]
    if b and now() - b.at < BOUNDS_SECONDS then return b.c, b.x end
    local o, e = {}, {}
    actor:GetActorBounds(true, o, e, false)
    local c, x = (o.X and o) or o.Origin, (e.X and e) or e.BoxExtent
    boundsCache[key] = { at = now(), c = { X = c.X, Y = c.Y, Z = c.Z }, x = { X = x.X, Y = x.Y, Z = x.Z } }
    return c, x
end

-- The boat whose bounds hold the location, and not under its deck: the bounds reach
-- 7 m below the root, and trash floating under the hull counted as on board and was
-- welded into it (2026-11-19). On the barge, crates on deck rest at -330.
local DECK_MIN_Z = -420
local function boatAt(l)
    for _, b in pairs(require("boat").list()) do
        local c, x = bounds(b)
        if math.abs(l.X - c.X) <= x.X and math.abs(l.Y - c.Y) <= x.Y and l.Z >= c.Z - x.Z and l.Z <= c.Z + x.Z + 200
            and StaticFindObject(KML):InverseTransformLocation(b:GetTransform(), l).Z >= DECK_MIN_Z then
            return b
        end
    end
end

-- boatAt with what is under the place: the bounds reach 200 cm over the boat, and a
-- battery set on a quay hanging over the deck was welded to the hull and swung with it
-- (user 2026-11-24). Something fixed under it that is not the boat (or fastened to it)
-- means the world; nothing under it keeps boatAt's answer. One trace with an out
-- parameter, so only for single decisions (a drop, the end of a watch), not per tick.
local UNDER_DEPTH = 300
local function partOfBoat(c, b)
    local ba = b:GetAddress()
    local owner = c:GetOwner()
    if owner:GetAddress() == ba then return true end
    if c:GetFullName():find(b:GetFName():ToString() .. "LevelInstance", 1, true) then return true end
    local p = owner:GetAttachParentActor()
    if p and p:IsValid() and p:GetAddress() == ba then return true end
    -- A loose crate resting on deck in the game that runs the boat's physics.
    return c:IsSimulatingPhysics(FName("None"))
end

local function deckBoat(l, ignore)
    local b = boatAt(l)
    if not b then return nil end
    local o = {}
    local col = { R = 0, G = 0, B = 0, A = 0 }
    local ok, hit = pcall(function()
        return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):LineTraceSingle(ignore or b, l,
            { X = l.X, Y = l.Y, Z = l.Z - UNDER_DEPTH }, 0, false, ignore and { ignore } or {}, 0, o, ignore ~= nil, col, col, 0)
    end)
    if not (ok and hit == true) then return b end
    local okC, own, what = pcall(function()
        local c = (o.OutHit or o).Component:get()
        return partOfBoat(c, b), c:GetFullName()
    end)
    if okC and own == false then
        log("över båten men står på %s, räknas som världen", tostring(what))
        return nil
    end
    return b
end
M.deckBoat = deckBoat

-- Physics on a boat runs in the game that moves the boat (whoever drives or
-- moored last, boat.lua); the other game places its boat every frame and
-- crates there bounce metres. Off a boat the host keeps it, as before.
-- (Was always the host until 2026-11-16; the boat can now be the guest's.)
local function ownsBoatPhysics(b)
    local boat = require("boat")
    local ok, mine = pcall(function() return not boat.peerControls(boat.keyOf(b)) end)
    if ok then return mine end
    return M.isHost
end

M.ownsBoat = ownsBoatPhysics

function M.ownsPhysicsAt(l)
    local b = boatAt(l)
    if b then return ownsBoatPhysics(b) end
    return M.isHost
end

local function ownsPhysicsForKey(key)
    local b = key and require("boat").find(key)
    if b then return ownsBoatPhysics(b) end
    return M.isHost
end

-- The game welds crates to the boat's VehicleMesh.
local function hullOf(b)
    local comps = b:K2_GetComponentsByClass(StaticFindObject("/Script/Engine.PrimitiveComponent"))
    for _, el in ipairs(comps or {}) do
        local cc = el
        pcall(function() cc = el:get() end)
        local okN, n = pcall(function() return cc:GetFName():ToString() end)
        if okN and n == "VehicleMesh" then return cc end
    end
end

-- Where a crate is, for the log: in the boat's frame when it is on one.
local function where(comp)
    if not alive.of(comp) then return "borta" end
    local l = comp:K2_GetComponentLocation()
    local b = boatAt(l)
    if not b then return string.format("världen %.0f %.0f %.0f, ingen båt", l.X, l.Y, l.Z) end
    local r = StaticFindObject(KML):InverseTransformLocation(b:GetTransform(), l)
    return string.format("på båten %.0f %.0f %.0f", r.X, r.Y, r.Z)
end
M.where = where

-- Collision and physics state, for the log: the host's copy of a crate the
-- guest let go of fell through the boat and the sea floor.
local function physState(comp)
    local parts = {}
    local function add(label, fn)
        local ok, v = pcall(fn)
        parts[#parts + 1] = label .. " " .. (ok and tostring(v) or "?")
    end
    add("aktörskollision", function() return comp:GetOwner():GetActorEnableCollision() end)
    add("kollision", function() return comp:GetCollisionEnabled() end)
    add("profil", function() return comp:GetCollisionProfileName():ToString() end)
    add("typ", function() return comp:GetCollisionObjectType() end)
    add("fysik", function() return comp:IsSimulatingPhysics(FName("None")) end)
    add("skala", function() local sc = comp:K2_GetComponentScale() return string.format("%.2f/%.2f/%.2f", sc.X, sc.Y, sc.Z) end)
    add("förälder", function() local pa = comp:GetAttachParent() return pa and pa:IsValid() and pa:GetFName():ToString() or "-" end)
    add("massa", function() return string.format("%.1f", comp:GetMass()) end)
    add("aktörsfysik", function() local o = comp:GetOwner() return tostring(o.bSimulatePhysics) .. "/" .. tostring(o.bAwake) end)
    -- Responses per channel (0 WorldStatic, 1 WorldDynamic, 2 Pawn,
    -- 3 Visibility, 4 Camera, 5 PhysicsBody, 6 Vehicle, 7 Destructible, then
    -- the game's own): 0 ignore, 1 overlap, 2 block.
    add("svar", function()
        local r = {}
        for ch = 0, 31 do r[#r + 1] = tostring(comp:GetCollisionResponseToChannel(ch)) end
        return table.concat(r)
    end)
    add("objekt", function() return comp:GetFName():ToString() end)
    return table.concat(parts, ", ")
end
M.physState = physState

-- Positions are sent relative to the boat the crate is on: the boats are a
-- little apart in the two games, and moving, world positions put the crate
-- inside the hull.
-- st: the frame time the pose belongs to (see boat.frameNow); by default the
-- latest frame's, which is right outside the frame hook.
local function sendProp(id, comp, st)
    st = string.format("%.3f", st or require("boat").frameNow())
    local l = comp:K2_GetComponentLocation()
    local b = boatAt(l)
    local ident = identLeft[id]
    if ident and (ident.n>0 or now()>=ident.next) then
        ident.n,ident.next=ident.n-1,now()+.65
        st = st .. "|" .. ident.fp
    end
    if b then
        local kml = StaticFindObject(KML)
        local rel = kml:MakeRelativeTransform(comp:K2_GetComponentToWorld(), b:GetTransform())
        local t, r = rel.Translation, kml:Quat_Rotator(rel.Rotation)
        net.send("prop", id, f1(t.X), f1(t.Y), f1(t.Z), f1(RotP(r)), f1(r.Yaw), f1(r.Roll), require("boat").keyOf(b), st)
    else
        local r = comp:K2_GetComponentRotation()
        net.send("prop", id, f1(l.X), f1(l.Y), f1(l.Z), f1(RotP(r)), f1(r.Yaw), f1(r.Roll), "", st)
    end
end
M.sendProp = sendProp

-- A welded crate differs from a loose one in its collision object type (the
-- game's welded type 22 instead of PhysicsBody 5) and in ignoring channels 6
-- (Vehicle, the hull) and 22; the game switches back when its own player
-- grabs the crate. Set loose as welded, the host's copy fell through the boat
-- and the sea floor. (The PhysicsActor profile also changed the game's other
-- channels, and the guest's crates could then be grabbed only once.)
-- The game's weld also tags the actor Detachable and WeldChain and its grab
-- removes them; without Detachable the grab refuses a welded crate
-- (GetGrabbableComponent gave nil), so a crate the mod welded went up only once.
local WELD_TAGS = { "Detachable", "WeldChain" }

local function setWeldTags(actor, welded)
    local keep, has = {}, {}
    actor.Tags:ForEach(function(_, e)
        local n = e:get():ToString()
        has[n] = true
        local isWeldTag = n == WELD_TAGS[1] or n == WELD_TAGS[2]
        if welded or not isWeldTag then keep[#keep + 1] = n end
    end)
    if welded then
        for _, t in ipairs(WELD_TAGS) do
            if not has[t] then actor.Tags[#actor.Tags + 1] = FName(t) end
        end
    elseif #keep < #actor.Tags then
        actor.Tags:Empty()
        for i, n in ipairs(keep) do actor.Tags[i] = FName(n) end
    end
end

local function setWelded(comp, welded)
    pcall(function() comp:SetCollisionObjectType(welded and WELDED_TYPE or LOOSE_TYPE) end)
    for _, ch in ipairs(WELD_IGNORE) do
        pcall(function() comp:SetCollisionResponseToChannel(ch, welded and 0 or 2) end)
    end
    local ok, err = pcall(setWeldTags, comp:GetOwner(), welded)
    if not ok then log("svetstaggar: %s", tostring(err)) end
end
M.setWelded = setWelded

loosen = function(comp)
    pcall(function() comp:GetOwner():SetActorEnableCollision(true) end)
    setWelded(comp, false)
    pcall(function() comp:SetCollisionEnabled(3) end)
end

-- Welded with the game's own function. Its second
-- argument is welded into the first: (crate, hull) welded the boat into the
-- crate and the guest fell through the whole boat.
local fastenWithoutWeld

-- Under way a weld changes the moving hull's body: a piece dropped on the deck at
-- full throttle was welded in, the boat jerked the same second and lay 27/22
-- degrees against the quay when the piece was taken away again (player report
-- 2026-12-02), like machine output at the outlet before (2026-11-27).
M.underwaySpeed = 50
local function underway(parent)
    local owner = alive.of(parent) and parent:GetOwner()
    if not alive.of(owner) then return false end
    local v = owner:GetVelocity()
    return math.sqrt(v.X * v.X + v.Y * v.Y) > M.underwaySpeed
end

local function weldInto(comp, parent)
    pcall(function() comp:GetOwner():SetActorEnableCollision(true) end)
    -- On a boat whose physics runs in the other game the hull is placed every
    -- frame; each piece welded in shifted its body and the whole boat shook
    -- until the piece was picked up (2026-11-18). Fastened without welding.
    local okO, foreign = pcall(function() return not ownsBoatPhysics(parent:GetOwner()) end)
    local okU, moving = pcall(underway, parent)
    -- Even an anchored hull can pitch when welded cargo changes its mass.
    -- Do not wake the vessel to replicate a loose dynamic mesh.
    local okCargo,cargo=pcall(function()
        return comp:GetOwner():GetClass():GetFName():ToString()=="BP_DynamicMeshActor_C"
            and require("boat").isBoat(parent:GetOwner())
    end)
    if okCargo and cargo then
        fastenWithoutWeld(comp,parent)
        local pa=comp:GetAttachParent()
        return alive.of(pa) and pa:GetAddress()==parent:GetAddress(),false
    end
    if okU and moving and not (okO and foreign) then
        fastenWithoutWeld(comp, parent)
        log("båten är under gång: fäst utan svetsning")
        local pa = comp:GetAttachParent()
        return alive.of(pa) and pa:GetAddress() == parent:GetAddress(), false
    end
    if okO and foreign then
        fastenWithoutWeld(comp, parent)
        local pa = comp:GetAttachParent()
        return alive.of(pa) and pa:GetAddress() == parent:GetAddress(), false
    end
    pcall(function() comp:SetCollisionEnabled(3) end)
    pcall(function() comp:SetSimulatePhysics(true) end)
    -- Ignoring the hull before the weld: a piece overlapping the deck pushed the
    -- hull it was welded into (GitHub #14).
    setWelded(comp, true)
    -- WeldPrimitive only welds into a hull with physics on; a moored boat's hull has
    -- it off, and the crate was only attached, without physics or the hull's body
    -- (13 435 of 13 559 welds in player logs). On just for the call: the weld stays
    -- when it goes off again, and the boat does not move (bench 2026-12-06).
    -- Only the hull itself: a built part on it would come loose with physics on.
    local hullOff = false
    pcall(function()
        local hp = parent:GetAttachParent()
        if parent:GetFName():ToString() == "VehicleMesh" and not (hp and hp:IsValid())
            and not parent:IsSimulatingPhysics(FName("None")) then
            parent:SetSimulatePhysics(true)
            hullOff = true
        end
    end)
    local ok, res = pcall(function() return StaticFindObject(MISC):WeldPrimitive(parent, comp) end)
    if hullOff then pcall(function() parent:SetSimulatePhysics(false) end) end
    local welded = StaticFindObject(MISC):IsPrimitiveWelded(comp)
    if not welded then
        log("WeldPrimitive gav %s, fäster med Unreals svetsning", ok and tostring(res) or tostring(res))
        pcall(function() comp:K2_AttachToComponent(parent, FName("None"), 1, 1, 1, true) end)
        welded = StaticFindObject(MISC):IsPrimitiveWelded(comp)
    end
    -- WeldPrimitive leaves the collision as it was.
    setWelded(comp, true)
    local pa = comp:GetAttachParent()
    local hp = parent:GetAttachParent()
    log("svetsning: lådans förälder %s, skrovets förälder %s", pa and pa:IsValid() and pa:GetFName():ToString() or "-",
        hp and hp:IsValid() and hp:GetFName():ToString() or "-")
    return alive.of(pa) and pa:GetAddress() == parent:GetAddress(), welded
end
M.weldInto = weldInto

-- b: the boat when the caller knows it (a built module hangs on it, at the bow
-- or on a wall outside boatAt's deck box).
function M.weldOnBoat(comp, l, b)
    b = b or deckBoat(l, comp:GetOwner())
    local hull = b and hullOf(b)
    if not hull then
        -- Frozen over the deck but resting on the quay: it lies there like any drop.
        pcall(function() comp:SetSimulatePhysics(true) end)
        return
    end
    local attached, welded = weldInto(comp, hull)
    log("fryst släpp svetsat direkt på båten (fäst %s, svetsad %s)", tostring(attached), tostring(welded))
end

-- This game's machine output on the boat the other game drives is not shown
-- until the other game's copy has fallen and come to rest; then it appears
-- where that one lies (user 2026-12-05). Frozen at the outlet, unattached pieces
-- wedged the hull and the boat stood still with full throttle (craftcore14).
-- Picked up or used over there first, the gone message removes it unseen.
local HIDDEN_SECONDS = 30
-- By path: a held reference to an actor destroyed meanwhile crashed the game
-- when touched 35 s later (bench 2026-12-05).
local hiddenOutput = {}  -- actor address -> { path, untilT }

function M.hideOutput(actor)
    pcall(function() actor:SetActorHiddenInGame(true) end)
    pcall(function() actor:SetActorEnableCollision(false) end)
    hiddenOutput[actor:GetAddress()] = { path = actor:GetFullName():match("%S+%s+(%S+)"), untilT = now() + HIDDEN_SECONDS }
end

local function revealOutput(actor, why)
    if not alive.of(actor) then return end
    local addr = actor:GetAddress()
    if not hiddenOutput[addr] then return end
    hiddenOutput[addr] = nil
    pcall(function() actor:SetActorHiddenInGame(false) end)
    log("maskinutmatning visas (%s): %s", why, actor:GetFName():ToString())
end
M.revealOutput = revealOutput

local function revealLateOutput()
    for addr, h in pairs(hiddenOutput) do
        if now() > h.untilT then
            hiddenOutput[addr] = nil
            local a = h.path and StaticFindObject(h.path)
            if a and a:IsValid() then
                hiddenOutput[addr] = h
                local root = a.RootComponent
                local pa = root:GetAttachParent()
                if pa and pa:IsValid() then pcall(function() a:SetActorEnableCollision(true) end)
                else M.weldOnBoat(root, root:K2_GetComponentLocation()) end
                revealOutput(a, "inget svar")
            end
        end
    end
end

-- Machine output under way: welded at the outlet it shoved the hull sideways
-- 6 m/s and stopped the boat (bench 2026-11-27), as on the guest 2026-11-18.
function M.fastenOnBoat(comp, b)
    local hull = b and b:IsValid() and hullOf(b)
    if not hull then return false end
    fastenWithoutWeld(comp, hull)
    log("maskinutmatning fäst utan svetsning på båten i fart: %s", physState(comp))
    return true
end

-- Follows the boat without becoming part of the hull's body and without
-- physics: loose on the guest's boat, which the mod places every frame, a
-- piece shook until picked up (2026-11-18).
fastenWithoutWeld = function(comp, hull)
    pcall(function() comp:GetOwner():SetActorEnableCollision(true) end)
    pcall(function() comp:SetSimulatePhysics(false) end)
    pcall(function() comp:K2_AttachToComponent(hull, FName("None"), 1, 1, 1, false) end)
    setWelded(comp, true)
    -- Query only: seen, aimed at and picked up, but it cannot push. With full
    -- collision, grinder output fastened at the outlet kept shoving the hull once
    -- this game moved the boat (2026-11-19).
    pcall(function() comp:SetCollisionEnabled(1) end)
end

-- Host: the other player's crate after they let go falls with physics on
-- the host's steady boat, its position streamed back to them, and once it
-- rests in the boat's frame it is welded there like the game does on release.
local watching = {}  -- id -> { comp, untilT, still, last }

-- Anything within SUPPORT_DEPTH under the piece (the piece itself ignored). A trace
-- that fails counts as supported, so the old behaviour stays.
local SUPPORT_DEPTH = 120
local function supported(comp)
    local ok, hit = pcall(function()
        local l = comp:K2_GetComponentLocation()
        local col = { R = 0, G = 0, B = 0, A = 0 }
        return StaticFindObject("/Script/Engine.Default__KismetSystemLibrary"):LineTraceSingle(comp:GetOwner(), l,
            { X = l.X, Y = l.Y, Z = l.Z - SUPPORT_DEPTH }, 0, false, {}, 0, {}, true, col, col, 0)
    end)
    return not ok or hit == true
end

local function watchTick(id, w)
    local comp = w.comp
    local okO, gone = pcall(function()
        local o = comp:GetOwner()
        return not comp:IsValid() or comp:IsBeingDestroyed() or not (o and o:IsValid())
    end)
    if not okO or gone then watching[id] = nil return end
    if StaticFindObject(MISC):IsPrimitiveWelded(comp) then
        watching[id] = nil
        sendWeld(comp, id)
        log("låda %s svetsad av spelet under bevakning", id)
        return
    end
    sendProp(id, comp)
    if not w.logAt or now() - w.logAt >= 1 then
        w.logAt = now()
        log("låda %s bevakas: %s, %s", id, where(comp), physState(comp))
    end
    local l = comp:K2_GetComponentLocation()
    local b = boatAt(l)
    local p = b and StaticFindObject(KML):InverseTransformLocation(b:GetTransform(), l) or l
    local moved = 1e9
    if w.last then
        local dx, dy, dz = p.X - w.last.X, p.Y - w.last.Y, p.Z - w.last.Z
        moved = math.sqrt(dx * dx + dy * dy + dz * dz)
    end
    w.last = { X = p.X, Y = p.Y, Z = p.Z }
    if moved < REST_MOVE then w.still = w.still + 1 else w.still = 0 end
    -- A crate that landed askew on others may keep trembling; at the end of
    -- the watch it is welded where it is.
    if w.still < REST_TICKS and now() <= w.untilT then return end
    -- Still with nothing under it is not at rest: thrown things were welded 8 m above
    -- the deck (2026-11-19). It gets woken and watched on; at the end it is left loose.
    local floating = not supported(comp)
    if floating and now() <= w.untilT then
        w.still = 0
        if not w.floatLogged then
            w.floatLogged = true
            log("låda %s står still i luften, väcks och bevakas vidare: %s, %s", id, where(comp), physState(comp))
        end
        pcall(function() comp:GetOwner():SetActorEnableCollision(true) end)
        pcall(function() comp:SetSimulatePhysics(true) end)
        pcall(function() comp:SetEnableGravity(true) end)
        pcall(function() comp:WakeAllRigidBodies() end)
        if not w.nudged and now()-w.logAt<.2 then
            w.nudged=true
            pcall(function() comp:SetPhysicsLinearVelocity({X=0,Y=0,Z=-45},false,FName("None")) end)
        end
        return
    end
    watching[id] = nil
    if floating then
        log("låda %s ligger fortfarande i luften efter bevakningen, svetsas inte: %s", id, where(comp))
        sendProp(id, comp)
        net.send("rest", id)
        return
    end
    log("låda %s slutar bevakas efter %s: %s", id, w.still >= REST_TICKS and "stilla" or "tiden", where(comp))
    -- Our own prop the game chose not to weld (askew against the deck) is left to
    -- the game: welding it here launched the anchored boat 5 m up onto the pier
    -- (GitHub #14, 0.2.55).
    if w.own then
        sendProp(id, comp)
        net.send("rest", id)
        log("egen låda %s ligger still, svetsas inte av oss", id)
        return
    end
    local hull = b and deckBoat(l, comp:GetOwner()) and hullOf(b)
    -- Attached with welding, like the game's own welded crates. WeldPrimitive
    -- welded its second argument into the first: the boat into the crate.
    if hull and weldInto(comp, hull) then
        sendWeld(comp, id)
        log("den andras låda %s ligger still och är svetsad", id)
    else
        sendProp(id, comp)
        net.send("rest", id)
        log("den andras låda %s ligger still %s", id, hull and "men svetsades inte" or "utanför båten")
    end
end

-- drops.lua: whether a place is on a boat, and (host) streaming a copy of the
-- guest's frozen drop until it rests and is welded.
function M.onBoat(l) return boatAt(l) ~= nil end
M.boatAt = boatAt
function M.watch(id, comp, own)
    watching[id] = { comp = comp, untilT = now() + WATCH_SECONDS, still = 0, own = own }
end

local flights={}
-- While simulating a throw, retain the freshest authoritative sample.
-- In particular, a short throw may land before prediction has ended.
local function predict(id)
    flights[id]={untilT=now()+.20}
end
function M.finishFlight(id,apply)
    local f=flights[id]
    flights[id]=nil
    if not (apply and f and f.pose) then return end
    local prev=net.sender
    net.sender=f.sender
    local ok,err=pcall(M.handle,f.pose)
    net.sender=prev
    if not ok then log("flight correction %s: %s",id,tostring(err)) end
end
local function isThrow(v)
    return v and v.X*v.X+v.Y*v.Y+v.Z*v.Z>150*150
end

-- Restore both actor and primitive collision before the first physics step.
-- A moving throw must never be treated as a supported deck placement.
-- Only recover a loose peer drop after its expected motion stream ends.
-- Never unfreeze a local grab, a stowed object, a weld or an active carry.
function M.recoverFloor(id,comp)
    if not alive.of(comp) or remote[id] or hiddenOnBack[id] or flights[id] or M.removed(id) then return false end
    if alive.of(held) and held:GetAddress()==comp:GetAddress() then return false end
    if alive.of(comp:GetAttachParent()) then return false end
    loosen(comp)
    comp:SetSimulatePhysics(true)
    comp:WakeAllRigidBodies()
    return true
end
local function freeFlight(comp,v)
    loosen(comp)
    comp:GetOwner():SetActorEnableCollision(true)
    comp:SetCollisionResponseToChannel(2,2)
    comp:SetSimulatePhysics(true)
    pcall(function() comp:SetEnableGravity(true) end)
    if isThrow(v) then
        pcall(function() comp:SetUseCCD(true) end)
        comp:SetPhysicsLinearVelocity(v,false,FName("None"))
    end
    comp:WakeAllRigidBodies()
end

local THROWN_SPEED = 150  -- cm/s; slower is set down, not thrown

-- The other player stopped carrying. On the host, a crate the guest let go
-- of is set down; otherwise physics comes back on.
function M.takeOver(id)
    local rem = remote[id]
    if not rem then return end
    remote[id] = nil
    -- The game merges piles of the same material; the merged-away one stays valid
    -- without an owner at the origin and was welded into the hull. It also keeps a
    -- null component, on which IsValid itself threw into the log (0.2.44).
    local comp = rem.comp
    local owner = alive.of(comp) and comp:GetOwner()
    if not (alive.of(owner) and not comp:IsBeingDestroyed()) then
        log("låda %s finns inte längre här, tas inte över", id)
        return
    end
    -- Shown RENDER_DELAY late; physics takes over from the newest pose.
    if rem.to then pcall(function() rem.buf, rem.from = nil, nil place(rem, now()) end) end
    if isThrow(rem.throw) then
        freeFlight(comp,rem.throw)
        log("throw %s from seat %s: %s",id,tostring(net.sender),physState(comp))
        if ownsPhysicsForKey(rem.boatKey) then M.watch(id,comp,false)
        else predict(id) end
        return
    end
    if ownsPhysicsForKey(rem.boatKey) then
        -- A moored hull has no physics and the mooring pull teleports it: a 200 kg
        -- crate set down on it with physics fell through the deck to the sea floor
        -- while the boat was turned in to the quay (report 20261207-234054). Set down
        -- on the deck, it is welded where the other player let go.
        local tv = rem.throw
        local thrown = tv and (tv.X * tv.X + tv.Y * tv.Y + tv.Z * tv.Z) > THROWN_SPEED * THROWN_SPEED
        local mb = rem.boatKey and not thrown and require("boat").find(rem.boatKey)
        local mhull = mb and hullOf(mb)
        local okS, hullStill = pcall(function() return mhull and not mhull:IsSimulatingPhysics(FName("None")) end)
        if okS and hullStill and supported(rem.comp) then
            loosen(rem.comp)
            local attached, welded = weldInto(rem.comp, mhull)
            if welded then sendWeld(rem.comp, id) else sendProp(id, rem.comp) net.send("rest", id) end
            log("den andras låda %s satt på förtöjd båt, svetsad direkt (fäst %s, svetsad %s), %s", id,
                tostring(attached), tostring(welded), physState(rem.comp))
            return
        end
        loosen(rem.comp)
        pcall(function() rem.comp:GetOwner():SetActorEnableCollision(true) end)
        pcall(function() rem.comp:SetSimulatePhysics(true) end)
        pcall(function() rem.comp:WakeAllRigidBodies() end)
        if rem.throw then pcall(function() rem.comp:SetPhysicsLinearVelocity(rem.throw, false, FName("None")) end) end
        watching[id] = { comp = rem.comp, untilT = now() + WATCH_SECONDS, still = 0 }
        log("tar över den andras låda %s: %s (senast %s), %s", id, where(rem.comp), rem.boatKey and "relativt båten" or "i världen", physState(rem.comp))
        return
    end
    -- On the guest's boat, which the mod places every frame, physics never
    -- settles (measured: crates kept bouncing and sliding metres while the
    -- host's came to rest in a second). The crate stays where the host's
    -- copy ended, fixed to the hull; on land it gets physics back.
    local b = rem.boatKey and require("boat").find(rem.boatKey)
    local hull = b and hullOf(b)
    pcall(function() rem.comp:GetOwner():SetActorEnableCollision(true) end)
    if hull and supported(rem.comp) then
        local attached, welded = weldInto(rem.comp, hull)
        log("låda %s: svetsad där värden lämnade den (fäst %s, svetsad %s), %s", id, tostring(attached), tostring(welded), physState(rem.comp))
        return
    end
    loosen(rem.comp)
    pcall(function()
        local l = rem.comp:K2_GetComponentLocation()
        rem.comp:K2_SetWorldLocation({ X = l.X, Y = l.Y, Z = l.Z + LIFT_ON_RELEASE }, false, {}, true)
    end)
    pcall(freeFlight,rem.comp)
end

-- The owner's copy came to rest (rest message after its last pose): this copy
-- is put exactly there and stays without physics, welded when on a boat. With
-- physics back on it fell again on its own and ended elsewhere, and on the
-- boat the mod moves every frame it bounced (2026-11-16).
function M.settle(id)
    local rem = remote[id]
    if not rem then return end
    remote[id] = nil
    -- Our copy is often gone by the time the owner's rest message arrives (the
    -- crate was merged away or taken here); calls on the null component threw
    -- (0.2.44).
    local comp = rem.comp
    if not alive.of(comp) then return end
    local owner = comp:GetOwner()
    pcall(function() boxQuiet[comp:GetAddress()] = now() + 2 end)
    pcall(function() rem.buf, rem.from = nil, nil place(rem, now()) end)
    if alive.of(owner) then pcall(function() owner:SetActorEnableCollision(true) end) end
    if not supported(comp) then
        pcall(freeFlight,comp)
        revealOutput(owner,"unsupported release")
        return
    end
    local b = rem.boatKey and require("boat").find(rem.boatKey)
    if b then
        -- The arguments are read before pcall runs the function, so they belong inside.
        local okD, d = pcall(function() return deckBoat(comp:K2_GetComponentLocation(), owner) end)
        if okD and not d then b = nil end
    end
    local hull = b and hullOf(b)
    -- At a machine's outlet a piece welded into the hull pushed against the
    -- machine: the guest's boat bounced, threw the guest off and tore the
    -- recycler loose (2026-11-18). Fastened without physics and without
    -- collision against the hull, it follows the boat but cannot push it.
    local atMachine = false
    pcall(function() atMachine = require("machines").nearMachine(rem.comp:K2_GetComponentLocation(), 400) ~= nil end)
    if hull and atMachine then
        fastenWithoutWeld(rem.comp, hull)
        log("föremål %s vilar hos ägaren vid en maskin, fäst utan svetsning: %s", id, physState(rem.comp))
        revealOutput(owner, "vilar hos den andra")
        return
    end
    if hull then
        local attached, welded = weldInto(rem.comp, hull)
        log("föremål %s vilar hos ägaren, svetsat här (fäst %s, svetsad %s)", id, tostring(attached), tostring(welded))
        revealOutput(owner, "vilar hos den andra")
        return
    end
    -- On land the copy keeps physics: frozen, the game's grab could not lift it
    -- (2026-11-17). Only the guest's boat is too unsteady for physics.
    loosen(rem.comp)
    pcall(function() rem.comp:SetSimulatePhysics(true) end)
    pcall(function() rem.comp:WakeAllRigidBodies() end)
    log("föremål %s vilar hos ägaren, ligger här med fysik: %s", id, where(rem.comp))
    revealOutput(owner, "vilar hos den andra")
end

local lastReweld = {}   -- id -> time
local REWELD_GAP = 5

local PICKUP_GRACE_MS = 4000
local function reweld(d, grabbedNow)
    local actor, parent = StaticFindObject(d.child), StaticFindObject(d.parent)
    if not (alive.of(actor) and alive.of(parent)) then return end
    -- A module the game detaches is being dismantled or moved; welded back,
    -- the recycler being dismantled shook the guest's boat (2026-11-16).
    local mod = actor:GetComponentByClass(StaticFindObject("/Script/Voyage.VoyageModuleComponent"))
    if alive.of(mod) then return end
    local root = actor.RootComponent
    if not alive.of(root) then return end
    local grabbedOwner = alive.of(grabbedNow) and grabbedNow:GetOwner()
    if alive.of(grabbedOwner) and grabbedOwner:GetAddress() == actor:GetAddress() then return end
    local pc = actor:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
    local id = alive.of(pc) and idOf(pc)
    if not id or remote[wire(id)] then return end
    local pa = root:GetAttachParent()
    if alive.of(pa) then return end
    -- Welded into the hull right where the guest stood picking it up, a
    -- material threw the guest hundreds of metres (2026-11-15). Things next
    -- to the own player are left loose.
    local near = false
    pcall(function()
        local p, l = localPC().Pawn:K2_GetActorLocation(), actor:K2_GetActorLocation()
        near = (p.X - l.X) ^ 2 + (p.Y - l.Y) ^ 2 + (p.Z - l.Z) ^ 2 < 250 ^ 2
    end)
    -- Picking a piece up detaches it first; fastened back at once, the pickup
    -- stalled until the game gave up and took it anyway, 3.2 s after each
    -- press on the guest (2026-11-20). A piece still here and loose after
    -- PICKUP_GRACE was knocked loose, not picked up.
    if near then
        local rootPath, parentPath = root:GetFullName():match("%S+%s+(%S+)"), d.parent
        require("lifetime").delay(PICKUP_GRACE_MS, function()
            pcall(function()
                local r, pa2 = StaticFindObject(rootPath), StaticFindObject(parentPath)
                if not (r and r:IsValid() and pa2 and pa2:IsValid()) then return end
                local cur = r:GetAttachParent()
                if cur and cur:IsValid() then return end
                fastenWithoutWeld(r, pa2)
                log("låda %s stöttes loss intill mig, fäst utan svetsning", id)
            end)
        end)
        return
    end
    -- Knocked loose again right after a weld: something overlaps it, and each
    -- weld shoved the boat (five in a second, 2026-11-16).
    if lastReweld[id] and now() - lastReweld[id] < REWELD_GAP then
        fastenWithoutWeld(root, parent)
        log("låda %s stöttes loss igen inom %d s, fäst utan svetsning", id, REWELD_GAP)
        return
    end
    lastReweld[id] = now()
    pcall(function() root:SetSimulatePhysics(false) end)
    local attached, welded = weldInto(root, parent)
    log("låda %s stöttes loss, svetsad tillbaka (fäst %s, svetsad %s)", id, tostring(attached), tostring(welded))
end

-- A crate put on the back (V while carrying) is let go by the grab and
-- fastened to the character a moment later. Handled as a drop it was welded
-- into the hull behind the player (2026-11-20). Release is judged after
-- RELEASE_WAIT, and a crate on the own body is only reported: the other game
-- hides its copy, the puppet shows it (gear.lua).
local RELEASE_WAIT = 0.065
local onBack = {}   -- wired id -> local id while it hangs on the own body

local function onMyBody(comp)
    local owner = comp:GetOwner()
    local att = owner and owner:IsValid() and owner:GetAttachParentActor()
    local pawn = localPC().Pawn
    return att and att:IsValid() and pawn and pawn:IsValid() and att:GetAddress() == pawn:GetAddress()
end

-- Taken off the back and put down, a crate is never in the hand, and the
-- other game's copy stayed hidden (2026-11-20). Off the body it is sent where
-- it is and then let go like a crate from the hand.
local function checkBack()
    for w, localId in pairs(onBack) do
        local pc = findById(w)
        local owner = alive.of(pc) and pc:GetOwner()
        local root = alive.of(owner) and owner.RootComponent
        if not alive.of(root) then
            onBack[w] = nil
        elseif not onMyBody(root) then
            onBack[w] = nil
            sendProp(w, root)
            held, heldId, weldSent = root, localId, false
            releasedAt = now()
            log("låda %s av ryggen", tostring(localId))
            return
        end
    end
end

-- F moves a placed player box as a blueprint and E twice puts it there, with no
-- grab, so nothing was sent (2026-11-24). The other game's box stayed put, and
-- on the guest's boat the copy, fastened without collision, got physics from the
-- placement and fell through the deck. The game offers F only on boxes tagged
-- Fabricated; boxes that came through the mod lacked the tags a built one has.
local BOX_CLASSES = { "BP_Inventory_PlayerBox_Small_C", "BP_Inventory_PlayerBox_C", "BP_Inventory_PlayerBox_Large_C" }
local FAB_TAGS = { "Fabricated", "ExcludeFromModuleGroups" }
local BOX_POLL, BOX_LIST, BOX_MOVE = 0.5, 5, 10
local boxes, boxListAt, boxPollAt = {}, -100, -100
local boxSeen = {}   -- root address -> { key = parent address, p = place }

local function refreshBoxes()
    local list = {}
    for _, cls in ipairs(BOX_CLASSES) do
        for _, a in ipairs(FindObjects(0, cls, "", 0, 0x30, false) or {}) do
            pcall(function()
                if not a:IsValid() or a.bHidden or a:GetFullName():find("Default__", 1, true) then return end
                if a:GetClass():GetFName():ToString() ~= cls then return end
                for _, t in ipairs(FAB_TAGS) do
                    if not a:ActorHasTag(FName(t)) then a.Tags[a.Tags:GetArrayNum() + 1] = FName(t) end
                end
                list[#list + 1] = { actor = a, root = a.RootComponent }
            end)
        end
    end
    boxes = list
end

local function boxPlace(root)
    -- A crate root that went null: say so with nil instead of throwing (0.2.44).
    if not alive.of(root) then return nil end
    local pa = root:GetAttachParent()
    local l = root:K2_GetComponentLocation()
    local b = boatAt(l)
    local p = b and StaticFindObject(KML):InverseTransformLocation(b:GetTransform(), l) or l
    return alive.of(pa) and pa:GetAddress() or 0, p
end

local function boxBusy(root)
    local addr = root:GetAddress()
    if alive.of(held) and held:GetAddress() == addr then return true end
    for _, r in pairs(remote) do
        if alive.of(r.comp) and r.comp:GetAddress() == addr then return true end
    end
    for _, w in pairs(watching) do
        if alive.of(w.comp) and w.comp:GetAddress() == addr then return true end
    end
    return false
end

local function pollBoxes()
    if now() - boxListAt > BOX_LIST then boxListAt = now() refreshBoxes() end
    if now() - boxPollAt < BOX_POLL then return end
    boxPollAt = now()
    for _, e in ipairs(boxes) do
        pcall(function()
            local root = e.root
            local key, p = boxPlace(root)
            if key == nil then return end
            local addr = root:GetAddress()
            local o = boxSeen[addr]
            boxSeen[addr] = { key = key, p = p }
            if not o or boxBusy(root) or (boxQuiet[addr] or 0) > now() then return end
            -- Stowed on a back it moves with the character: not an F move.
            local parent = root:GetAttachParent()
            if onPlayerBody(parent and parent:IsValid() and parent:GetOwner()) then return end
            local d = math.sqrt((p.X - o.p.X) ^ 2 + (p.Y - o.p.Y) ^ 2 + (p.Z - o.p.Z) ^ 2)
            if key == o.key and d < BOX_MOVE then return end
            -- A box that fell or was knocked is physics; F places it still.
            if root:IsSimulatingPhysics(FName("None")) then return end
            local pc = e.actor:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
            local id = pc and pc:IsValid() and idOf(pc)
            if not id then return end
            sendProp(wire(id), root)
            local pa = root:GetAttachParent()
            if pa and pa:IsValid() then sendWeld(root, id) else net.send("rest", wire(id)) end
            log("låda %s flyttad med F (%.0f cm), skickad: %s", id, d, where(root))
        end)
    end
end

-- The placement turns physics on; a copy fastened query-only (fastenWithoutWeld)
-- then falls through the boat at once, so it is caught in the same frame.
function M.catchBox(e,t)
    local root=e.root
    if not alive.of(root) or (e.retry or 0)>t then return end
    if root:GetCollisionEnabled()~=1 or not root:IsSimulatingPhysics(FName("None")) then
        e.attempts=nil
        return
    end
    -- A query-only component can report simulation through its parent.
    -- Never detach or reattach an already mounted box, a backpack, or a
    -- prop being manipulated by either player.
    if alive.of(root:GetAttachParent()) or boxBusy(root) then return end
    e.attempts=(e.attempts or 0)+1
    e.retry=t+math.min(4,.5*2^math.min(3,e.attempts-1))
    local b=boatAt(root:K2_GetComponentLocation())
    local hull=b and hullOf(b)
    if hull then fastenWithoutWeld(root,hull) else root:SetCollisionEnabled(3) end
    if e.attempts==1 then
        log("cargo: detached box %s, restoring %s",e.actor:GetFName():ToString(),hull and "deck attachment" or "collision")
    end
end
local function catchFallingBoxes()
    local t=now()
    for _,e in ipairs(boxes) do pcall(M.catchBox,e,t) end
end

-- A loose piece left frozen inside the boat (no physics, collision on, fastened to
-- nothing) is a fixed wall the hull runs into: fifteen pieces of scrap in the hold
-- held a player's boat still at full throttle, saved that way, even without the mod
-- (2026-12-05). The mod freezes pieces while it waits for the other game (a copy
-- being carried, a drop on the boat it only follows); a word that never came left
-- them so. One found frozen at the same place twice, STUCK_SECONDS apart, gets
-- physics back where this game moves the boat, else is fastened to the hull.
local STUCK_SECONDS, STUCK_PER_TICK, STUCK_NEAR = 10, 100, 3000
local stuckSeen, stuckPass, lastStuckScan = {}, nil, -100

-- World streaming and player inventories do not follow the ocean loot
-- generator. Never purge these as client-only flotsam.
function M.keepCargo(a,item)
    local n=item:GetFName():ToString()
    if n:match("^DA_Memory_") or n:match("^DA_Item_PlayerBox") or n:find("Container",1,true)
        or n:find("Crate",1,true) or looseIds[looseName(a)] then return true end
    local ok,b=pcall(function()
        local parent=a.RootComponent:GetAttachParent()
        return alive.of(parent) and require("boat").isBoat(parent:GetOwner())
    end)
    return ok and b
end

-- Fixed asset catalog only. Cross-check two successive host observations
-- before creating deck cargo absent from the guest's checkpoint.
M.cargoAssets={}
for _,size in ipairs({"Small","Medium","Large"}) do
    M.cargoAssets["DA_Item_PlayerBox"..size]="Items/"
end
for _,size in ipairs({"Small","Large","Large_Heavy"}) do
    M.cargoAssets["DA_ItemLoot_Crate"..size]="Loot/New/Metal/"
end
for _,model in ipairs({"A","B","C","D","A_Angle","B_Angle","C_Angle","D_Angle","A_Vert","B_Vert","C_Vert","D_Vert"}) do
    M.cargoAssets["DA_Item_Shipping_Container_"..model]="Loot/New/Metal/Shipping_Containers/"
end
M.cargoAssets.DA_Prop_LargeCrate="Props/"
M.cargoAt,M.absent={},{}
function M.offerCargo(a,id)
    if not M.isHost or not id or not alive.of(a) then return end
    local key=wire(id)
    if (M.cargoAt[key] or -100)+8>now() or watching[key] or remote[key] or onBack[key] then return end
    M.cargoAt[key]=now()
    local name=itemName(a)
    if not M.cargoAssets[name] then return end
    local comp=a.RootComponent
    local parent=comp:GetAttachParent()
    if not alive.of(parent) or a.bHidden or not a:GetActorEnableCollision() then return end
    local b=parent:GetOwner()
    local boat=require("boat")
    if not alive.of(b) or not boat.isBoat(b) then return end
    local kml=StaticFindObject(KML)
    local rel=kml:MakeRelativeTransform(comp:K2_GetComponentToWorld(),b:GetTransform())
    local t,r=rel.Translation,kml:Quat_Rotator(rel.Rotation)
    net.send("cargo",key,name,boat.keyOf(b),f1(t.X),f1(t.Y),f1(t.Z),f1(RotP(r)),f1(r.Yaw),f1(r.Roll))
end

function M.receiveCargo(m)
    local id,name,key=m[3],m[4],m[5]
    if M.isHost or net.sender~=1 or not id or not M.cargoAssets[name] or not key or
        M.removed(id) or hiddenOnBack[id] or remote[id] or early[id] or M.alreadyLinked(id) then return end
    for i=6,11 do
        local n=tonumber(m[i])
        if not n or n~=n or math.abs(n)>10000 then return end
    end
    local b=require("boat").find(key)
    if not alive.of(b) then return end
    local pc=findById(id)
    if alive.of(pc) then M.absent[id]=nil return end
    local last=M.absent[id]
    if not last or last.name~=name or last.key~=key or now()-last.t>35 then
        M.absent[id]={t=now(),key=key,name=name}
        return
    end
    if now()-last.t<5 then return end
    local kml=StaticFindObject(KML)
    local rel={X=tonumber(m[6]),Y=tonumber(m[7]),Z=tonumber(m[8])}
    local pos=kml:TransformLocation(b:GetTransform(),rel)
    -- Match by item and hull position when save IDs differ. Limit lookups
    -- to this class. Walking every persistent component stalls large bases.
    local cls=StaticFindObject(PERSIST_CLASS)
    local size=name:match("^DA_Item_PlayerBox(%a+)$")
    local class=size and "BP_Inventory_PlayerBox_"..size.."_C" or "BP_DynamicMeshActor_C"
    for _,actor in ipairs(FindAllOf(class) or {}) do
        local candidate=alive.of(actor) and actor:GetComponentByClass(cls)
        if alive.of(candidate) then
            local a=candidate:GetOwner()
            if alive.of(a) then
                local l=a:K2_GetActorLocation()
                if (l.X-pos.X)^2+(l.Y-pos.Y)^2+(l.Z-pos.Z)^2<55^2 and itemName(a)==name then
                    local own=idOf(candidate)
                    if own and not pairedLocal[own] and not ownNew[own] then M.alias(id,own,candidate) end
                    M.absent[id]=nil
                    return
                end
            end
        end
    end
    local r=kml:ComposeRotators(Rot(tonumber(m[9]),tonumber(m[10]),tonumber(m[11])),b:K2_GetActorRotation())
    local path="/Game/Data/Assets/"..M.cargoAssets[name]..name.."."..name
    M.absent[id]={name=name,key=key,t=now()+20}
    require("drops").handle({"drop","0",id,path,pos.X,pos.Y,pos.Z,RotP(r),r.Yaw,r.Roll,1,"f",key,rel.X,rel.Y,rel.Z})
    log("cargo: requested missing %s %s",name,id)
end

local function stuckCheck(a, pass)
    local l = a:K2_GetActorLocation()
    local root=a.RootComponent
    if alive.of(root) and not pass.busy[root:GetAddress()] and a:GetActorEnableCollision() then
        if M.isHost and alive.of(root:GetAttachParent()) then
            local pc=a:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
            if alive.of(pc) then pcall(M.offerCargo,a,idOf(pc)) end
        end
        pass.positions[a:GetAddress()]={X=l.X,Y=l.Y,Z=l.Z,t=now(),name=a:GetFullName()}
    end
    local near = false
    for _, c in ipairs(pass.boats) do
        if (c.X - l.X) ^ 2 + (c.Y - l.Y) ^ 2 < STUCK_NEAR ^ 2 then near = true break end
    end
    if not near then return end
    if not alive.of(root) or pass.busy[root:GetAddress()] or root:IsSimulatingPhysics(FName("None")) then return end
    local pa = root:GetAttachParent()
    if alive.of(pa) or not a:GetActorEnableCollision() then return end
    local b = boatAt(l)
    if not b then return end
    local key = a:GetAddress()
    local was = stuckSeen[key]
    if not (was and (was.X - l.X) ^ 2 + (was.Y - l.Y) ^ 2 + (was.Z - l.Z) ^ 2 < 25) then
        pass.seen[key] = { X = l.X, Y = l.Y, Z = l.Z }
        return
    end
    if ownsBoatPhysics(b) then
        root:SetSimulatePhysics(true)
        root:WakeAllRigidBodies()
        pass.freed = pass.freed + 1
    else
        local hull = hullOf(b)
        if hull then fastenWithoutWeld(root, hull) pass.fastened = pass.fastened + 1 end
    end
end

-- Spread over ticks: the whole list at once took 45 ms in a built-up world.
local function freeStuckOnBoat()
    if not stuckPass then
        if now() - lastStuckScan < STUCK_SECONDS then return end
        lastStuckScan = now()
        local boats = {}
        for _, b in pairs(require("boat").list()) do
            pcall(function() boats[#boats + 1] = b:K2_GetActorLocation() end)
        end
        local busy = {}
        for _, rem in pairs(remote) do pcall(function() busy[rem.comp:GetAddress()] = true end) end
        local grabbedComp = grabbed()
        if grabbedComp then busy[grabbedComp:GetAddress()] = true end
        stuckPass = { positions={}, list = FindAllOf("BP_DynamicMeshActor_C") or {}, i = 1, boats = boats, busy = busy, seen = {}, freed = 0, fastened = 0 }
        return
    end
    local pass = stuckPass
    local last = math.min(pass.i + STUCK_PER_TICK - 1, #pass.list)
    for i = pass.i, last do
        local a = pass.list[i]
        pcall(function() if a:IsValid() then stuckCheck(a, pass) end end)
    end
    pass.i = last + 1
    if pass.i <= #pass.list then return end
    beforeGrab=pass.positions
    stuckSeen, stuckPass = pass.seen, nil
    if pass.freed + pass.fastened > 0 then
        log("frusna bitar i båten: %d fick fysik, %d fästa i skrovet", pass.freed, pass.fastened)
    end
end

function M.tick()
    local pawn=localPC().Pawn
    if alive.of(pawn) and pawn:IsA(StaticFindObject("/Script/Engine.Character")) then
        local key=pawn:GetAddress()
        if bodyKey and key~=bodyKey then
            M.respawning()
        end
        bodyKey=key
    end
    if M.retryMoves then M.retryMoves() end
    if M.recheck then M.recheck() end
    local crew=require("crew")
    if crew.paused then
        -- The pause menu stops local physics. A stopped clock is not a
        -- landing, release or change of ownership. Keep the stream alive.
        if heldId and alive.of(held) then pcall(sendProp,wire(heldId),held) end
        for id,w in pairs(watching) do
            if alive.of(w.comp) then pcall(sendProp,id,w.comp) end
        end
        return
    end
    for id,f in pairs(flights) do if now()>=f.untilT then M.finishFlight(id,true) end end
    local okSt, errSt = pcall(freeStuckOnBoat)
    if not okSt then log("frusna bitar: %s", tostring(errSt)) end
    local okHo, errHo = pcall(revealLateOutput)
    if not okHo then log("dold utmatning: %s", tostring(errHo)) end
    local okG, errG = pcall(flushGone)
    if not okG then log("borta-fel: %s", tostring(errG)) end
    local okBx, errBx = pcall(pollBoxes)
    if not okBx then log("låd-fel: %s", tostring(errBx)) end
    local comp, id = grabbed()
    if comp then releasedAt = nil end
    -- Stowed straight from the ground it was never in the hand, and the other
    -- game's copy stayed where it lay. The game's own stowed slot is read.
    local okS, sComp, sId = pcall(stowed)
    if okS and sComp and sId and not onBack[wire(sId)]
        and not (comp and comp:GetAddress() == sComp:GetAddress()) and onMyBody(sComp) then
        onBack[wire(sId)] = sId
        net.send("onback", wire(sId))
        log("låda %s på ryggen (spelets ryggplats)", tostring(sId))
        if heldId == sId then held, heldId, releasedAt = nil, nil, nil end
    end
    if not comp and not held and next(onBack) then
        local okB, errB = pcall(checkBack)
        if not okB then log("rygg-fel: %s", tostring(errB)) end
    end
    if not comp and held then
        releasedAt = releasedAt or now()
        if now() - releasedAt < RELEASE_WAIT then return end
        releasedAt = nil
        local okB, back = pcall(onMyBody, held)
        if okB and back and heldId then
            if not onBack[wire(heldId)] then
                onBack[wire(heldId)] = heldId
                net.send("onback", wire(heldId))
                log("låda %s på ryggen", tostring(heldId))
            end
            held, heldId = nil, nil
            return
        end
    end
    if comp then
        if not held or held:GetAddress() ~= comp:GetAddress() then
            if id and onBack[wire(id)] then
                onBack[wire(id)] = nil
                log("låda %s tagen från ryggen till handen", tostring(id))
            end
            if id then
                local k=wire(id)
                watching[k],flights[k],remote[k]=nil,nil,nil
            end
            held, heldId, weldSent = comp, id, false
            if id and (wire(id):match("^%-?%d+$") or wire(id):match("^u[hgjk]%d+$") or wire(id):match("^[hgjk]%-?%d+$")) then
                local okI, fp = pcall(identOf, comp:GetOwner(), true)
                if okI and fp then identLeft[wire(id)] = { fp = fp, n = 5 } end
            end
            -- A crate the mod welded keeps the welded collision when grabbed
            -- (the game's grab restores what it saw at its own weld) and
            -- would pass through the hull in the hand.
            local okT, t = pcall(function() return comp:GetCollisionObjectType() end)
            if okT and t == WELDED_TYPE then setWelded(comp, false) end
            -- A piece fastened query-only (fastenWithoutWeld) gets full collision in the hand.
            pcall(function() comp:SetCollisionEnabled(3) end)
            local holder = alive.of(comp) and comp:GetOwner()
            log("håller %s (id %s), %s", alive.of(holder) and holder:GetFullName() or "utan ägare", tostring(id), physState(comp))
        end
    elseif held and not (function()
        local ok, mine = pcall(function() return M.ownsPhysicsAt(held:K2_GetComponentLocation()) end)
        return ok and mine
    end)() then
        -- Hung on a wall: the game welded it to what it touched when let go.
        -- Handed over loose, it fell in the other game and only the small box
        -- seemed to stay on a wall (2026-11-24); the weld is sent instead.
        local okF, fixed = pcall(function()
            local pa = held:GetAttachParent()
            return StaticFindObject(MISC):IsPrimitiveWelded(held) or (pa ~= nil and pa:IsValid())
        end)
        if heldId and held:IsValid() and okF and fixed then
            -- The game's weld keeps the loose collision of the hand (type 5); welded
            -- crates here are type 22, which ignores the hull (bench 2026-12-06).
            local okW, w = pcall(function() return StaticFindObject(MISC):IsPrimitiveWelded(held) end)
            if okW and w then setWelded(held, true) end
            sendProp(wire(heldId), held)
            local okS, errS = pcall(sendWeld, held, heldId)
            if not okS then log("svets-fel: %s", tostring(errS)) end
            log("släppt id %s, fast hos mig (%s), svetsen skickas", tostring(heldId), where(held))
        elseif heldId and alive.of(held) then
            -- Owner or root can be gone right here (a crate merged away this
            -- instant); the null root used to go into remote and every later call
            -- on it threw (0.2.44). The peer is told either way, with a zero throw.
            local owner = held:GetOwner()
            local root = alive.of(owner) and owner.RootComponent
            -- A throw: the speed goes along so the host's copy flies the same.
            local okV, v = pcall(function() return held:GetPhysicsLinearVelocity(FName("None")) end)
            v = okV and v or { X = 0, Y = 0, Z = 0 }
            if alive.of(root) and isThrow(v) then
                sendProp(wire(heldId),held)
                pcall(freeFlight,root,v)
                predict(wire(heldId))
            elseif alive.of(root) then
                pcall(function() root:SetSimulatePhysics(false) end)
                pcall(function() owner:SetActorEnableCollision(false) end)
                remote[wire(heldId)] = { comp = root, lastUpdate = now() + FREEZE_GRACE }
            end
            net.send("letgo", wire(heldId), f1(v.X), f1(v.Y), f1(v.Z))
            sendLevels(held, wire(heldId))
            log("släpper id %s: %s", tostring(heldId), where(root))
        end
        log("släppt id %s, den andra tar över fysiken", tostring(heldId))
        held, heldId = nil, nil
    elseif held then
        -- The host's own crate is streamed until it rests or the game welds
        -- it, so the guest's copy ends exactly where it lies here.
        if heldId and held:IsValid() and not weldSent then
            local okV,v=pcall(function() return held:GetPhysicsLinearVelocity(FName("None")) end)
            if okV and isThrow(v) then
                sendProp(wire(heldId),held)
                net.send("flight",wire(heldId),f1(v.X),f1(v.Y),f1(v.Z))
                pcall(freeFlight,held,v)
            end
            watching[wire(heldId)] = { comp = held, untilT = now() + WATCH_SECONDS, still = 0, own = true }
        end
        if heldId and held:IsValid() then sendLevels(held, wire(heldId)) end
        log("släppt id %s, svetsad %s", tostring(heldId), tostring(weldSent))
        held, heldId = nil, nil
    end
    if held and not comp and heldId and not weldSent and held:IsValid() then
        local okW, welded = pcall(function() return StaticFindObject(MISC):IsPrimitiveWelded(held) end)
        if okW and welded then
            weldSent = true
            local okS, errS = pcall(sendWeld, held, heldId)
            if not okS then log("svets-fel: %s", tostring(errS)) end
        end
    end
    -- Sent from the frame hook (M.frame); here only when that has stopped.
    if held and heldId and held:IsValid() and now() - lastHeldSent > 0.1 then
        lastHeldSent = now()
        sendProp(wire(heldId), held)
    end

    if #detached > 0 then
        local list = detached
        detached = {}
        for _, d in ipairs(list) do
            local okR, errR = pcall(reweld, d, comp)
            if not okR then log("återsvetsning: %s", tostring(errR)) end
        end
    end

    for id, rem in pairs(remote) do
        local seat=rem.sender and crew.peers[rem.sender]
        if now() - rem.lastUpdate > REMOTE_TIMEOUT and not (seat and seat.paused and seat.last and now()-seat.last<2) then
            M.takeOver(id)
        end
    end
    for id, w in pairs(watching) do
        local okW, err = pcall(watchTick, id, w)
        if not okW then watching[id] = nil log("bevakning %s: %s", id, tostring(err)) end
    end
end

-- Test bench helper: the item shown by some loaded dynamic mesh actor.
-- A pose that arrives after the item went at its owner found another item
-- with the same new save id here (both games hand out the same ones) and
-- moved that (2026-11-16).
local goneAt = {}
function M.removed(id) return goneAt[id] and now()-goneAt[id]<EARLY_SECONDS end
function M.alreadyLinked(id)
    local p=aliased[id]
    return alive.of(p) and alive.of(p:GetOwner())
end

local function nearestByPlace(cls, x, y, z)
    local best, bestD = nil, math.huge
    for _, a in ipairs(FindAllOf(cls) or {}) do
        if a:IsValid() then
            local l = a:K2_GetActorLocation()
            local d = (l.X - x) ^ 2 + (l.Y - y) ^ 2 + (l.Z - z) ^ 2
            if d < bestD then best, bestD = a, d end
        end
    end
    return best, math.sqrt(bestD)
end

-- The peer's item under a bare id: kept if ours with that id is the same item,
-- else the nearest actor of the class with that item within IDENT_RADIUS, paired
-- with the peer's id; nothing (nil) if there is none, so a wrong one is never used.
-- Physics moved a few pieces metres apart in the bench (median 3 m), most stayed
-- within centimetres.
local IDENT_RADIUS = 300
local function resolveIdent(id, pc, tag, x, y, z, moving)
    local className, item = (tag or ""):match("^@([^@]+)@(.+)$")
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    if not (className and item and x and y and z) then return nil end
    -- Anonymous map crates are often stacked side by side. A repeated
    -- removal must not fall through to a neighbour or a player drop.
    local matchName=moving and movingName or itemName
    local anonymous=id=="0" and item:match("^DA_")
    local radius=anonymous and (item:match("^DA_ItemLoot_Crate") and 20 or 35) or IDENT_RADIUS
    local owner = alive.of(pc) and pc:GetOwner()
    if moving and alive.of(owner) and aliased[id]==pc then return pc end
    if alive.of(owner) and owner:GetClass():GetFName():ToString()==className and matchName(owner)==item then
        local l=owner:K2_GetActorLocation()
        if aliased[id]==pc or (l.X-x)^2+(l.Y-y)^2+(l.Z-z)^2<=IDENT_RADIUS^2 then return pc end
    end
    local transient=id=="0" or id:match("^u[hgjk]%d+$")
    local best, bestD = nil, radius * radius
    local bulky=moving and className=="BP_DynamicMeshActor_C" and
        (item:find("Pallet",1,true) or item:find("Bed",1,true) or item:lower():find("mattress",1,true))
    local far,count=nil,0
    for _, a in ipairs(FindAllOf(className) or {}) do
        if alive.of(a) and not removedZero[a:GetAddress()] then
            local l = a:K2_GetActorLocation()
            local d = (l.X - x) ^ 2 + (l.Y - y) ^ 2 + (l.Z - z) ^ 2
            if d < bestD or (bulky and d<550^2) then
                local apc = a:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
                local aid = alive.of(apc) and idOf(apc)
                local free = aid and not pairedLocal[aid] and not ownNew[aid]
                local zero=not aid and (transient or moving) and not looseIds[looseName(a)]
                local busy=moving and held and alive.of(held) and held:GetOwner():GetAddress()==a:GetAddress()
                if not busy and alive.of(apc) and ((free and not anonymous) or zero) and matchName(a)==item then
                    if d<bestD then best,bestD=apc,d
                    else far,count={apc,d},count+1 end
                end
            end
        end
    end
    if not best and count==1 then best,bestD=far[1],far[2] end
    if not best then
        log("id %s: %s finns inte här inom %d cm (%s med id:t)", id, item, radius,
            alive.of(owner) and tostring(itemName(owner)) or "inget")
        if id ~= "0" then identNone[id] = true end
        return nil
    end
    local bid = idOf(best)
    if id~="0" and not bid and (transient or moving) then
        identNone[id]=nil
        M.aliasLoose(id,best)
    elseif id ~= "0" and bid then
        identNone[id] = nil
        M.alias(id, bid, best)
    end
    log("id %s: %s är %s här (%.0f cm från den andras plats)", id, item, tostring(bid), math.sqrt(bestD))
    return best
end

-- Remember anonymous scrapped loot in this loaded world. Retry when streaming
-- or respawn recreates the exact same item within 20 cm. Never remove new
-- drops, carried items or a merely similar object elsewhere.
local markers,scan,nextScan={},nil,0
local catchups={}
-- Never apply hull-relative coordinates in world space while the vessel
-- streams in. Keep one spawn, the newest pose and its release per object.
local waitingDeck={}
function M.waitDeck(msg)
    local kind,id=msg[1],msg[3]
    if not id then return false end
    if kind=="gone" then waitingDeck[id]=nil return false end
    local entry=waitingDeck[id]
    local key=kind=="prop" and msg[10] or kind=="drop" and msg[13]
    if not entry then
        if not key or key=="" or require("boat").find(key) then return false end
        local n=0
        for _ in pairs(waitingDeck) do n=n+1 if n>=128 then return true end end
        entry={t=now(),key=key}
        waitingDeck[id]=entry
    end
    if kind=="drop" then
        entry.drop,entry.source=msg,net.sender
    elseif kind=="prop" then
        entry.pose,entry.sender,entry.finish=msg,net.sender,nil
        entry.key=key
    elseif kind=="rest" or kind=="flight" or kind=="letgo" or kind=="weld" then
        entry.finish,entry.seat=msg,net.sender
    else return false end
    return true
end
function M.retryDeck()
    local budget=3
    for id,e in pairs(waitingDeck) do
        if now()-e.t>EARLY_SECONDS or M.removed(id) then
            waitingDeck[id]=nil
        elseif (not e.key or e.key=="" or require("boat").find(e.key))
            and (not e.drop or require("boat").find(e.drop[13])) then
            waitingDeck[id]=nil
            local prev=net.sender
            local ok,err=pcall(function()
                if e.drop then net.sender=e.source require("drops").handle(e.drop) end
                if e.pose then net.sender=e.sender M.handle(e.pose) end
                if e.finish then net.sender=e.seat M.handle(e.finish) end
            end)
            net.sender=prev
            if not ok then log("deck item %s: %s",id,tostring(err)) end
            budget=budget-1
            if budget==0 then break end
        end
    end
end
function M.catchup(seat)
    if M.isHost and seat~=1 then catchups[seat]=1 end
end
function M.depart(seat)
    catchups[seat]=nil
    for id,e in pairs(waitingDeck) do
        if e.source==seat or e.sender==seat or e.seat==seat then waitingDeck[id]=nil end
    end
end
local function rememberCrate(msg)
    local class,item=(msg[4] or ""):match("^@(BP_Dynamic[%w_]+_C)@(DA_[%w_]+)$")
    if not item or not (item:match("^DA_ItemLoot_") or item:match("_Scraps$")) then return end
    local x,y,z=tonumber(msg[5]),tonumber(msg[6]),tonumber(msg[7])
    if not (class and x and y and z) then return end
    local key=table.concat({class,item,x,y,z},"/")
    for _,m in ipairs(markers) do if m.key==key then return end end
    if #markers>=512 then table.remove(markers,1) end
    markers[#markers+1]={class=class,item=item,x=x,y=y,z=z,key=key}
end
function M.recheck()
    M.retryDeck()
    for seat,i in pairs(catchups) do
        for _=1,3 do
            local entry=markers[i]
            if not entry then catchups[seat]=nil break end
            if not net.to(seat,"gone","0","@"..entry.class.."@"..entry.item,entry.x,entry.y,entry.z,"history") then break end
            i=i+1
            catchups[seat]=i
        end
    end
    if not scan then
        if now()<nextScan or #markers==0 then return end
        nextScan=now()+4
        scan={i=1,list={},cells={}}
        local classes={}
        for _,m in ipairs(markers) do
            local bucket=math.floor(m.x/200)
            for x=bucket-1,bucket+1 do
                scan.cells[x]=scan.cells[x] or {}
                table.insert(scan.cells[x],m)
            end
            if not classes[m.class] then
                classes[m.class]=true
                for _,a in ipairs(FindAllOf(m.class) or {}) do table.insert(scan.list,a) end
            end
        end
    end
    for _=1,36 do
        local a=scan.list[scan.i]
        if not a then scan=nil return end
        scan.i=scan.i+1
        pcall(function()
            if not alive.of(a) or removedZero[a:GetAddress()] then return end
            local l=a:K2_GetActorLocation()
            for _,m in ipairs(scan.cells[math.floor(l.X/200)] or {}) do
                if (l.X-m.x)^2+(l.Y-m.y)^2+(l.Z-m.z)^2<=400
                    and a:GetClass():GetFName():ToString()==m.class and itemName(a)==m.item then
                    local pc=a:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
                    if not alive.of(pc) or idOf(pc) or looseIds[looseName(a)] then return end
                    local grab=grabbed()
                    if grab and grab:GetOwner():GetAddress()==a:GetAddress() then return end
                    removedZero[a:GetAddress()]=true
                    require("persist").destroy(a)
                    log("removed respawned loot %s",m.item)
                    return
                end
            end
        end)
    end
end
M.rememberCrate=rememberCrate

local function handleGone(id, msg)
    if msg and msg[8]=="minefx" then
        -- A cosmetic packet must never remove an actor or grant loot.
        require("drops").mineFX(msg)
        return
    end
    if not id then return end
    if msg and id=="0" and msg[8]=="history" then
        -- A late join can replay hundreds of markers. Use the bounded
        -- rescan instead of a synchronous FindAllOf for each one.
        if net.sender==1 then rememberCrate(msg) end
        return
    end
    if msg and (id=="0" or id:match("^u[hgjk]%d+$")) then rememberCrate(msg) end
    if id~="0" then
        goneAt[id]=now()
        flights[id],watching[id],early[id]=nil,nil,nil
    end
    local pc = id ~= "0" and findById(id) or nil
    if msg and (msg[4] or ""):sub(1, 1) == "@" then
        pc = resolveIdent(id, pc, msg[4], msg[5], msg[6], msg[7])
    end
    local owner = pc and pc:GetOwner()
    local cls = msg and msg[4]
    if not (owner and owner:IsValid()) and cls and BY_PLACE[cls] and tonumber(msg[7]) then
        local a, d = nearestByPlace(cls, tonumber(msg[5]), tonumber(msg[6]), tonumber(msg[7]))
        if a and d > PLACE_RADIUS then
            log("borta %s: ingen %s på platsen, närmaste %.0f cm bort", id, cls, d)
        elseif a then
            local apc = a:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
            local aid = apc and apc:IsValid() and idOf(apc)
            if aid then removedByPeer[aid] = true end
            log("tar bort %s på platsen (%.0f cm, id %s här, %s där)", a:GetFullName(), d, tostring(aid), id)
            require("persist").destroy(a)
            return
        end
    end
    if not (owner and owner:IsValid()) then
        if M.missingGoneHook and id ~= "0" then pcall(M.missingGoneHook, id) end
        log("borta-meddelande för %s, finns inte här", id)
        return
    end
    local okH, heldNow = pcall(function()
        local grab = localPC().Pawn:GetComponentByClass(StaticFindObject(GRAB_CLASS))
        local comp = grab.GrabbedComponent:Get()
        return comp and comp:IsValid() and comp:GetOwner():GetAddress() == owner:GetAddress()
    end)
    if okH and heldNow then
        log("borta-meddelande för %s ignoreras, jag håller den", id)
        if M.heldGoneHook then pcall(M.heldGoneHook, owner) end
        return
    end
    if onPlayerBody(owner) or (M.ignoreActor and M.ignoreActor(owner)) then return end
    if M.goneHook and M.goneHook(owner, id) then return end
    -- The bench world lost its boat on 2026-11-15 without a known cause.
    if owner:GetClass():GetFName():ToString():find("Boat", 1, true) then
        log("borta-meddelande för båten %s (id %s) ignoreras", owner:GetFullName(), id)
        return
    end
    local ownId = idOf(pc)
    if ownId then removedByPeer[ownId] = true else removedZero[owner:GetAddress()] = true end
    remote[id] = nil
    hiddenOutput[owner:GetAddress()] = nil
    log("tar bort %s (id %s): %s", owner:GetFullName(), id, require("persist").destroy(owner))
end

local function componentNamed(actor, name)
    local comps = actor:K2_GetComponentsByClass(StaticFindObject("/Script/Engine.PrimitiveComponent"))
    for _, e in ipairs(comps or {}) do
        local c = e
        pcall(function() c = e:get() end)
        local ok, n = pcall(function() return c:GetFName():ToString() end)
        if ok and n == name then return c end
    end
end

local function handleWeld(msg)
    local id, pid, compName = msg[3], msg[4], msg[5]
    local pc = findById(id)
    local owner = pc and pc:GetOwner()
    local root = owner and owner:IsValid() and owner.RootComponent
    local powner
    if pid:sub(1, 2) == "p/" then
        powner = StaticFindObject(pid:sub(2))
    else
        local ppc = findById(pid)
        powner = ppc and ppc:GetOwner()
    end
    if onPlayerBody(powner) then log("svetsning %s på en spelare, ignoreras", id) return end
    local parent = powner and powner:IsValid() and componentNamed(powner, compName)
    if not (alive.of(root) and alive.of(parent)) then
        if not alive.of(root) then noteEarly(id, "weld", msg) end
        log("svetsning %s på %s/%s: hittar inte %s", id, pid, compName, alive.of(root) and "föräldern" or "föremålet")
        return
    end
    local kml = StaticFindObject(KML)
    local loc = { X = tonumber(msg[6]), Y = tonumber(msg[7]), Z = tonumber(msg[8]) }
    local rot = Rot(tonumber(msg[9]), tonumber(msg[10]), tonumber(msg[11]))
    -- Never WeldPrimitive(crate, hull): it welded the boat into the crate and
    -- the guest fell through the whole boat.
    pcall(function() root:SetSimulatePhysics(false) end)
    root:K2_SetWorldLocationAndRotation(kml:TransformLocation(parent:K2_GetComponentToWorld(), loc),
        kml:ComposeRotators(rot, parent:K2_GetComponentRotation()), false, {}, true)
    boxQuiet[root:GetAddress()] = now() + 2
    local attached, welded = weldInto(root, parent)
    remote[id]=nil
    if not attached then pcall(M.recoverFloor,id,root) end
    log("svetsar %s på %s/%s: fäst %s, svetsad %s, %s", id, powner:GetFullName(), compName, tostring(attached), tostring(welded), physState(root))
    revealOutput(owner, "svetsad hos den andra")
end

local function lerp(a, b, k) return a + (b - a) * k end
local function lerpAngle(a, b, k) return a + ((b - a + 180) % 360 - 180) * k end

-- The pose to show at time t, in the boat's frame when it is on one.
current = function(rem, t)
    local to, from = rem.to, rem.from
    if not from then return to end
    local k = math.max(math.min((t - rem.lastUpdate) / rem.span, 1), 0)
    return {
        loc = { X = lerp(from.loc.X, to.loc.X, k), Y = lerp(from.loc.Y, to.loc.Y, k), Z = lerp(from.loc.Z, to.loc.Z, k) },
        rot = Rot(lerpAngle(RotP(from.rot), RotP(to.rot), k), lerpAngle(from.rot.Yaw, to.rot.Yaw, k), lerpAngle(from.rot.Roll, to.rot.Roll, k)),
    }
end

-- Poses stamped with the sender's clock are played back RENDER_DELAY late,
-- between the two around that time (like the puppet and the boat), so the
-- arrival jitter of the file queue and the network never shows. Messages
-- without a stamp (tests, drops.lua) use the eased pose above.
local RENDER_DELAY, MAX_EXTRAPOLATE = 0.060, 0.12
local stampOffset = {}

local function stamped(rem, t)
    local buf = rem.buf
    local n = buf and #buf or 0
    if n == 0 or not rem.offset then return nil end
    local renderT = t - rem.offset - RENDER_DELAY
    for i = n - 1, 1, -1 do
        local a, b = buf[i], buf[i + 1]
        if a.st <= renderT and renderT <= b.st then
            local k = (renderT - a.st) / math.max(b.st - a.st, 0.001)
            return {
                loc = { X = lerp(a.loc.X, b.loc.X, k), Y = lerp(a.loc.Y, b.loc.Y, k), Z = lerp(a.loc.Z, b.loc.Z, k) },
                rot = Rot(lerpAngle(RotP(a.rot), RotP(b.rot), k), lerpAngle(a.rot.Yaw, b.rot.Yaw, k), lerpAngle(a.rot.Roll, b.rot.Roll, k)),
            }
        end
    end
    local last = buf[n]
    if n >= 2 and renderT > last.st then
        local prev = buf[n - 1]
        local k = 1 + math.min(renderT - last.st, MAX_EXTRAPOLATE) / math.max(last.st - prev.st, 0.001)
        return { loc = { X = lerp(prev.loc.X, last.loc.X, k), Y = lerp(prev.loc.Y, last.loc.Y, k), Z = lerp(prev.loc.Z, last.loc.Z, k) },
            rot = last.rot }
    end
    return renderT < buf[1].st and buf[1] or last
end

place = function(rem, t)
    -- Stamped poses by the frame's time: a frame is drawn for its own time (2026-12-06).
    local p = stamped(rem, require("boat").frameNow()) or current(rem, t)
    local boat = require("boat")
    local b = rem.boatKey and boat.find(rem.boatKey)
    if rem.boatKey and not b then return end
    local loc, rot = p.loc, p.rot
    if b then
        local kml = StaticFindObject(KML)
        -- Location and rotation only: a whole transform built from Lua may
        -- carry a broken scale, and a crate scaled to nothing fell through.
        loc, rot = kml:TransformLocation(b:GetTransform(), p.loc), kml:ComposeRotators(p.rot, b:K2_GetActorRotation())
    end
    -- The comp is the crate's root, so moving the actor moves it (without the
    -- hit result out parameter that leaks in UE4SS, see boat.moveActor).
    rem.owner = rem.owner or rem.comp:GetOwner()
    boat.moveActor(rem.owner, loc, rot)
end

-- Every frame (from boat.lua, after the boat has been placed), so a crate
-- moves with the boat between updates instead of being left behind.
function M.frame()
    local t = now()
    catchFallingBoxes()
    if held and heldId and t - lastHeldSent >= HELD_INTERVAL then
        lastHeldSent = t
        -- In the frame hook the crate is where the previous frame left it, like the pawn.
        pcall(function() if held:IsValid() then sendProp(wire(heldId), held, require("boat").prevFrameNow()) end end)
    end
    for id, rem in pairs(remote) do
        if rem.to and t >= (rem.lastUpdate or 0) then
            local ok = pcall(function()
                if alive.of(rem.comp) then place(rem, t) else remote[id] = nil end
            end)
            if not ok then
                remote[id]=nil
                pcall(M.recoverFloor,id,rem.comp)
            end
        end
    end
end

-- drops.lua: the copy of the peer's drop is linked; what came before it is applied.
-- Keep the fingerprint separate from the most recent pose, since most
-- packets carry only coordinates. Limit scans when a level is unloaded.
-- If the level never provided this memory item, use the normal pickup
-- replication path once. The existing claim callback replays the latest
-- pose and any throw or landing. Never synthesize a removal or an inventory.
function M.restoreBall(id,e)
    if e.requested or M.isHost or e.sender~=1 or not e.pose or M.alreadyLinked(id) then return end
    local name=e.ident[12]:match("^@BP_DynamicMeshActor_C@(DA_Memory_BasketBall[%w_]*)$")
    if name~="DA_Memory_BasketBall" and name~="DA_Memory_BasketBall_Blue" then return end
    local m=e.pose
    local deck=m[10] or ""
    if deck~="" and not require("boat").find(deck) then return end
    local path="/Game/Data/Assets/HumanGrow/Memories/"..name.."."..name
    e.requested=true
    require("drops").handle({"drop","0",id,path,m[4],m[5],m[6],m[7],m[8],m[9],1,"w",deck,m[4],m[5],m[6]})
    log("memory: requested missing %s %s",name,id)
end

-- At a streamed dock some unsaved pallets have no actor on the guest.
-- Only recreate a host-confirmed deck weld after matching by the original
-- location has failed. A bare pickup or removal cannot create a pallet.
function M.restorePallet(id,e)
    if M.isHost or e.sender~=1 or e.weldSender~=1 or e.requested or not e.pose or not e.weld
        or not id:match("^uh%d+$") or M.removed(id) or M.alreadyLinked(id) then return end
    local name=(e.ident[12] or ""):match("^@BP_DynamicMeshActor_C@(DA_Prop_PlasticPalletB?)$")
    local w=e.weld
    if not name or w[3]~=id or w[5]~="VehicleMesh" or not w[4]:match("^%-?%d+$") then return end
    local key="id"..w[4]
    local boat=require("boat").find(key)
    if not alive.of(boat) then return end
    local x,y,z=tonumber(w[6]),tonumber(w[7]),tonumber(w[8])
    if not x or not y or not z or x*x+y*y+z*z>6000^2 then return end
    local l=StaticFindObject(KML):TransformLocation(boat:GetTransform(),{X=x,Y=y,Z=z})
    -- The level may have supplied the already-welded item under another ID.
    for _,a in ipairs(FindAllOf("BP_DynamicMeshActor_C") or {}) do
        if alive.of(a) then
            local p=a:K2_GetActorLocation()
            if (l.X-p.X)^2+(l.Y-p.Y)^2+(l.Z-p.Z)^2<40^2 and movingName(a)==name then return end
        end
    end
    e.requested=true
    local path="/Game/Data/Assets/Loot/New/TrashTrash/"..name.."."..name
    require("drops").handle({"drop","0",id,path,l.X,l.Y,l.Z,w[9],w[10],w[11],1,"f",key,x,y,z})
    log("cargo: requested welded pallet %s",id)
end

-- Keep the replay window, not a session-long history of every removed
-- actor. Never expire stable ID mappings on a timer (streamed-out cargo).
function M.pruneTransient(t)
    if M.nextPrune and t<M.nextPrune then return end
    M.nextPrune=t+5
    for peer,r in pairs(M.retiredAlias) do
        if t-r.at>=EARLY_SECONDS then
            if not alive.of(aliased[peer]) then
                aliased[peer]=nil
                if toPeer[r.id]==peer then toPeer[r.id],pairedLocal[r.id]=nil,nil end
                if not alive.of(byId[r.id]) then byId[r.id]=nil end
            end
            M.retiredAlias[peer]=nil
        end
    end
    for id,stamp in pairs(goneAt) do
        if t-stamp>=EARLY_SECONDS then goneAt[id]=nil end
    end
    for id,stamp in pairs(lastReweld) do
        if t-stamp>=REWELD_GAP then lastReweld[id]=nil end
    end
    for addr,b in pairs(boundsCache) do
        if t-b.at>=BOUNDS_SECONDS then boundsCache[addr]=nil end
    end
    for id,entry in pairs(identLeft) do
        if entry.next and t-entry.next>30 then identLeft[id]=nil end
    end
    for id in pairs(missing) do
        if not early[id] then missing[id]=nil end
    end
end

function M.retryMoves()
    local t=now()
    M.pruneTransient(t)
    for id,e in pairs(early) do
        if t-e.t>EARLY_SECONDS or M.removed(id) then early[id]=nil
        elseif e.ident and t>=e.retry then
            local m=e.ident
            e.retry=t+2
            if resolveIdent(id,findById(id),m[12],m[13],m[14],m[15],true) then M.claimed(id)
            else M.restoreBall(id,e) M.restorePallet(id,e) end
            return
        end
    end
end

function M.claimed(id)
    local e = early[id]
    early[id], missing[id] = nil, nil
    -- Gone before the copy existed: scraps from the guest's grinder were picked
    -- up in its game within a second, and the copies stayed here and came back
    -- to it as new loot (2026-11-24).
    if M.removed(id) then
        local pc = findById(id)
        local owner = pc and pc:GetOwner()
        if owner and owner:IsValid() then
            removedByPeer[idOf(pc) or id] = true
            log("föremål %s: borta hos den andra innan kopian fanns, tas bort", id)
            require("persist").destroy(owner)
        end
        return
    end
    if not e or now() - e.t > EARLY_SECONDS then return end
    log("föremål %s: tillämpar det som kom före kopian (%s%s%s)", id, e.pose and "läge " or "",
        e.rest and "vila " or "", e.weld and "svetsning" or "")
    local sender=net.sender
    net.sender=e.sender or sender
    local ok,err=pcall(function()
        if e.pose then M.handle(e.pose) end
        if e.release and not e.rest and not e.weld then M.handle(e.release) end
        if e.weld then handleWeld(e.weld) elseif e.rest then M.settle(id) end
    end)
    net.sender=sender
    if not ok then log("late object %s: %s",id,tostring(err)) end
end

function M.handle(msg)
    if msg[1]=="cargo" then M.receiveCargo(msg) return true end
    if msg[1]=="prop" or msg[1]=="weld" or msg[1]=="drop" then
        local first=msg[1]=="prop" and 4 or msg[1]=="drop" and 5 or 6
        for i=first,first+5 do
            local n=tonumber(msg[i])
            if not n or n~=n or math.abs(n)>1e8 then return true end
        end
    end
    if M.waitDeck(msg) then return true end
    if msg[1] == "gone" then handleGone(msg[3], msg) return true end
    if msg[1] == "weld" then
        M.finishFlight(msg[3],false)
        handleWeld(msg)
        return true
    end
    if msg[1] == "rest" then
        M.finishFlight(msg[3],true)
        if not remote[msg[3]] and not findById(msg[3]) then noteEarly(msg[3], "rest", true) end
        M.settle(msg[3])
        return true
    end
    if msg[1]=="letgo" or msg[1]=="flight" then
        local id=msg[3]
        local rem=remote[id]
        if not rem then
            if early[id] then noteEarly(id,"release",msg) end
            return true
        end
        if rem.sender and rem.sender~=net.sender then return true end
        local function speed(n) return math.max(-12000,math.min(12000,tonumber(n) or 0)) end
        rem.throw={X=speed(msg[4]),Y=speed(msg[5]),Z=speed(msg[6])}
        M.takeOver(id)
        return true
    end
    if msg[1] == "lvl" then
        local pc = findById(msg[3])
        local owner = pc and pc:GetOwner()
        local m = owner and owner:IsValid() and owner:GetComponentByClass(StaticFindObject(MODULE_CLASS))
        if not (m and m:IsValid()) then log("nivå för %s: ingen modul här", msg[3]) return true end
        local done = {}
        for ts, ws in (msg[4] or ""):gmatch("(%d+)=([%-%d%.]+)") do
            local t, want = tonumber(ts), tonumber(ws)
            local cur = m:GetTotalResourcesAmountForType(t)
            -- AddResource takes a negative amount exactly (RemoveResource lagged, arkiv).
            if math.abs(want - cur) > 0.01 then m:AddResource(t, want - cur) end
            done[#done + 1] = string.format("%d: %.1f -> %.1f", t, cur, m:GetTotalResourcesAmountForType(t))
        end
        log("nivå för %s satt (%s)", msg[3], table.concat(done, ", "))
        return true
    end
    if msg[1] == "onback" then
        local pc = findById(msg[3])
        local owner = pc and pc:GetOwner()
        if owner and owner:IsValid() then
            remote[msg[3]] = nil
            pcall(function() owner.RootComponent:SetSimulatePhysics(false) end)
            pcall(function() owner:SetActorEnableCollision(false) end)
            pcall(function() owner:SetActorHiddenInGame(true) end)
            hiddenOnBack[msg[3]] = true
            log("låda %s på den andras rygg, kopian dold", msg[3])
        end
        return true
    end
    if msg[1] ~= "prop" then return false end
    local id = msg[3]
    if not id then return true end
    local f=flights[id]
    if f and now()<f.untilT then
        f.pose,f.sender=msg,net.sender
        return true
    end
    flights[id]=nil
    if hiddenOnBack[id] then
        hiddenOnBack[id] = nil
        pcall(function()
            local owner = findById(id):GetOwner()
            owner:SetActorHiddenInGame(false)
        end)
        log("låda %s av den andras rygg, kopian syns igen", id)
    end
    if held and heldId and wire(heldId)==id then return true end
    watching[id]=nil
    local rem = remote[id]
    if not rem and M.removed(id) then return true end
    if not rem then
        local pc = findById(id)
        local fp=(msg[12] or ""):sub(1,1)=="@"
        if fp and not (early[id] and early[id].ident and not pc) then
            pc=resolveIdent(id,pc,msg[12],msg[13],msg[14],msg[15],true)
        end
        local owner = alive.of(pc) and pc:GetOwner()
        local root = alive.of(owner) and owner.RootComponent
        if not alive.of(root) then
            noteEarly(id, "pose", msg)
            if fp and not early[id].ident then early[id].ident,early[id].retry=msg,now()+.5 end
            if not missing[id] then missing[id] = true log("föremål %s saknas här", id) end
            return true
        end
        -- A welded crate is attached to what it sat on; lifting it unwelds.
        pcall(function()
            local pa = root:GetAttachParent()
            if pa and pa:IsValid() then root:K2_DetachFromComponent(1, 1, 1, false) end
        end)
        pcall(function() root:SetSimulatePhysics(false) end)
        -- Moved by teleport through the boat it shoved the boat; no collision
        -- while the other player carries it.
        pcall(function() owner:SetActorEnableCollision(false) end)
        rem = { comp = root, sender=net.sender }
        remote[id] = rem
        log("tar emot föremål %s: %s", id, owner:GetFullName())
    end
    local t = now()
    local loc = { X = tonumber(msg[4]), Y = tonumber(msg[5]), Z = tonumber(msg[6]) }
    local rot = Rot(tonumber(msg[7]), tonumber(msg[8]), tonumber(msg[9]))
    local key = msg[10] ~= "" and msg[10] or nil
    local st = tonumber(msg[11])
    if rem.sender~=net.sender then rem.buf=nil rem.sender=net.sender end
    if st then
        local off = t - st
        -- The smallest offset has the least delay; a much larger one means
        -- the other game restarted.
        local seat=net.sender or 0
        local base=stampOffset[seat]
        if not base or off<base or off-base>1 then stampOffset[seat]=off end
        rem.offset=stampOffset[seat]
        if not rem.buf or rem.boatKey ~= key then rem.buf = {} end
        rem.buf[#rem.buf + 1] = { st = st, loc = loc, rot = rot }
        if #rem.buf > 20 then table.remove(rem.buf, 1) end
    else
        rem.buf = nil
    end
    -- Eased from where it is shown now towards the new pose over the time
    -- between the last two updates.
    rem.from = rem.to and rem.boatKey == key and current(rem, t) or nil
    rem.span = math.min(math.max(t - (rem.lastUpdate or t), 0.02), 0.2)
    rem.to, rem.boatKey, rem.lastUpdate = { loc = loc, rot = rot }, key, t
    place(rem, t)
    return true
end

-- The host sends its world to a guest that joins (again): the guest's world is the
-- save just made, where every thing carries its plain save id. Marks of things made
-- here and pairings with the guest's ids from before the save named nothing in the
-- guest's new world: after the guest restarted, moved and scrapped things no longer
-- reached the other game in either direction (issue #4 point 5, 2026-12-05).
function M.peerJoined()
    local n = 0
    for _ in pairs(ownNew) do n = n + 1 end
    for _ in pairs(toPeer) do n = n + 1 end
    M.retiredAlias={}
    aliased, pairedLocal, ownNew, toPeer, removedByPeer = {}, {}, {}, {}, {}
    identLeft, identNone,beforeGrab = {}, {},{}
    remote, missing, early = {}, {}, {}
    log("föremål: gästen får världen, %d egna märken och parningar glömda", n)
end

-- A new world in the same game run (the guest following the host to another
-- world, a rejoin): ids, pairings and indexed components of the old world
-- must not carry over. A freed address with the same save id kept pointing at
-- the old, invalid component, and old pairings sent our ids as the peer's.
function M.reset()
    M.nextPrune=nil
    M.cargoAt,M.absent={},{}
    catchups,waitingDeck={},{}
    flights,looseIds,markers,scan,nextScan,savingUntil,bodyKey={},{},{},nil,0,0,nil
    held, heldId, releasedAt, weldSent, lastHeldSent = nil, nil, nil, false, -100
    hiddenOnBack, remote, missing, early = {}, {}, {}, {}
    M.sentDrops, M.claimedPaths = {}, {}
    persistComps, byId, indexed, lastScan = {}, {}, {}, -100
    M.retiredAlias={}
    aliased, pairedLocal, ownNew, toPeer, removedByPeer = {}, {}, {}, {}, {}
    detached, boundsCache, watching, lastReweld, onBack, goneAt = {}, {}, {}, {}, {}, {}
    hiddenOutput, identLeft, identNone, removedZero,beforeGrab = {}, {}, {}, {},{}
    muteUntil, stampOffset, goneQueue, reloadWait = 0, {}, {}, {}
    boxes, boxListAt, boxPollAt, boxSeen, boxQuiet = {}, -100, -100, {}, {}
    live, paused = false, false
end

return M

