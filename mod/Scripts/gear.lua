-- GPL-3.0, adapted from Bemno for separate crew slots, 2026-12-17. See THIRD_PARTY.md.
local function create()
-- What the player wears on the body (the backpack: a skeletal mesh following
-- the character's skeleton, added to the pawn at run time). The sender lists
-- the pawn's visible meshes beyond the fixed ones and sends them when they
-- change; the other game puts the same meshes on the puppet, skeletal ones
-- driven by the puppet's own skeleton.
local M = {}
local anim = require("anim")
-- Dead objects answer false without a line in the report log (see alive.lua).
local alive = require("alive")
local net, log, localPC, now, puppetFn

local POLL_SECONDS, KEEPALIVE = 0.12, 2
-- The crowbar is always there but hidden until held; visible it is sent.
local FIXED = { CharacterMesh0 = true, SK_Head = true, SK_LeftArm = true, SK_RightArm = true, SK_Foot = true }
local KML = "/Script/Engine.Default__KismetMathLibrary"
local weaponPaths = {}
local MESH_CLASS = "/Script/Engine.MeshComponent"
local SKEL_CLASS = "/Script/Engine.SkeletalMeshComponent"
local STATIC_CLASS = "/Script/Engine.StaticMeshComponent"

local lastPoll, lastSent, sent = -100, -100, nil
local wanted, shownFor, shownList = nil, nil, nil
local added = {}        -- entry -> path of the component added to the puppet for it

local function pathOf(o) return o:GetFullName():match("%S+%s+(%S+)") end
-- "-0" and "0" flip while the hand moves, and the list was sent anew each second.
local function noNegZero(s) return (s:gsub("^%-(0%.?0*)$", "%1")) end
local function f1(v) return noNegZero(string.format("%.1f", v or 0)) end
local function f0(v) return noNegZero(string.format("%.0f", v or 0)) end

function M.init(netModule, logFn, localPCFn, nowFn, puppetFunction)
    net, log, localPC, now, puppetFn = netModule, logFn, localPCFn, nowFn, puppetFunction
end

-- The mesh's materials, so a painted or skinned weapon looks the same (the
-- copies came out in the default colours, 2026-11-18). A material made at
-- run time is not an asset; its parent is sent.
local function matsOf(c)
    local parts = {}
    for i = 0, c:GetNumMaterials() - 1 do
        local m = c:GetMaterial(i)
        if m and m:IsValid() and m:GetClass():GetFName():ToString() == "MaterialInstanceDynamic" then m = m.Parent end
        parts[#parts + 1] = (m and m:IsValid()) and pathOf(m) or "-"
    end
    return table.concat(parts, "+")
end

local function entryOf(c)
    if FIXED[c:GetFName():ToString()] or not c:IsVisible() then return nil end
    local parent = c:GetAttachParent()
    if not (parent and parent:IsValid() and parent:GetFName():ToString() == "CharacterMesh0") then return nil end
    local kind, asset
    if c:IsA(StaticFindObject(SKEL_CLASS)) then
        kind, asset = "K", c:GetSkinnedAsset()
    elseif c:IsA(StaticFindObject(STATIC_CLASS)) then
        kind, asset = "S", c.StaticMesh
    end
    if not (kind and asset and asset:IsValid()) then return nil end
    local l, r, s = c.RelativeLocation, c.RelativeRotation, c.RelativeScale3D
    return table.concat({ kind, pathOf(asset), c:GetAttachSocketName():ToString(), f1(l.X), f1(l.Y), f1(l.Z),
        f1(RotP(r)), f1(r.Yaw), f1(r.Roll), f1(s.X), f1(s.Y), f1(s.Z), matsOf(c) }, ",")
end

-- Everything fastened to the character, at any depth: weapons and tools at
-- a hand or holster bone, the backpack at PowerSocket, modules on the
-- backpack's socket, a scope on a weapon. Each actor's meshes are placed
-- relative to the bone its chain hangs on. Cables are power.lua's.
local EQUIP_CLASS = "/Script/Voyage.VoyageEquipmentActor"

local function anchorSocket(a, body)
    -- The attached actor itself can be gone by now: every call on it threw.
    if not alive.of(a) then return nil end
    local c = a.RootComponent
    for _ = 1, 12 do
        -- A piece whose actor is gone keeps a null root, on which the call below
        -- threw into the log (0.2.44); it hangs on nothing.
        if not alive.of(c) then return nil end
        local parent = c:GetAttachParent()
        if not alive.of(parent) then return nil end
        if parent:GetAddress() == body:GetAddress() then return c:GetAttachSocketName():ToString() end
        c = parent
    end
end

M.weaponInHand = false
-- Respect a deliberate off immediately. Allow two scans for a missing
-- attachment to reappear while equipping or climbing.
function M.observeLight(enabled,t)
    if enabled~=nil then M.light,M.observedAt=enabled,t
    elseif not M.observedAt or t-M.observedAt>.35 then M.light=false end
end
-- The helmet Blueprint drives intensity. The handheld light has a
-- separate visibility path (ToggleLightFunc bypasses bLightEnabled).
function M.lampState(a,name)
    if name:find("headlight",1,true) then
        if not a.bLightEnabled or a.bHidden then return false end
        -- The helmet Blueprint drives each light's intensity. A request
        -- to turn it on can precede usable power or a visible component.
        local seen=false
        if a.K2_GetComponentsByClass then
            local cls=StaticFindObject("/Script/Engine.LightComponent")
            if cls then
                for _,entry in ipairs(a:K2_GetComponentsByClass(cls) or {}) do
                    local light=entry.get and entry:get() or entry
                    if light and light:IsValid() and tonumber(light.Intensity) then
                        seen=true
                        if light.Intensity>0 and light:IsVisible() and not light.bHiddenInGame then return true end
                    end
                end
            end
        end
        return not seen
    end
    if name~="bp_equipment_flashlight_c" then return nil end
    if a.bHidden then return false end
    local spot=a.SpotLight
    if spot and spot:IsValid() then return spot:IsVisible() and not spot.bHiddenInGame and (tonumber(spot.Intensity) or 1)>0 end
    return a.bLightEnabled==true
end
local function weaponEntries(pawn, out)
    local inHand = false
    M.activePath=nil
    local body = pawn.Mesh
    local kml = StaticFindObject(KML)
    local equipCls = StaticFindObject(EQUIP_CLASS)
    local cableCls = StaticFindObject("/Script/Voyage.ModulesConnectCable")
    local attached = {}
    pawn:GetAttachedActors(attached, true, true)
    weaponPaths = {}
    local enabled
    for _, x in ipairs(attached) do
        pcall(function()
            local a = x.get and x:get() or x
            if not a:IsValid() then return end
            local light=M.lampState(a,a:GetClass():GetFName():ToString():lower())
            if light~=nil then enabled=enabled or light end
            if a.bHidden then return end
            -- Only cables themselves: a stowed cable reel is shown like any crate.
            local cable = cableCls and cableCls:IsValid() and a:IsA(cableCls)
            local socket = anchorSocket(a, body)
            if not socket or (cable and not socket:lower():find("hand",1,true)) then return end
            local isEquip = equipCls and a:IsA(equipCls)
            if isEquip then weaponPaths[#weaponPaths + 1] = pathOf(a) end
            if isEquip and (a.bEquipped or socket:lower():find("hand",1,true)) then
                inHand,M.activePath=true,pathOf(a)
            end
            local st = body:GetSocketTransform(FName(socket), 0)
            for _, e in ipairs(a:K2_GetComponentsByClass(StaticFindObject(MESH_CLASS)) or {}) do
                pcall(function()
                    local c = e.get and e:get() or e
                    if not c:IsVisible() or c:GetClass():GetFName():ToString():find("Spline", 1, true) then return end
                    local kind, asset
                    if c:IsA(StaticFindObject(SKEL_CLASS)) then
                        kind, asset = "K", c:GetSkinnedAsset()
                    elseif c:IsA(StaticFindObject(STATIC_CLASS)) then
                        kind, asset = "S", c.StaticMesh
                    end
                    if not (kind and asset and asset:IsValid()) then return end
                    local l = kml:InverseTransformLocation(st, c:K2_GetComponentLocation())
                    local r = kml:InverseTransformRotation(st, c:K2_GetComponentRotation())
                    -- Scale relative to the bone: the badge's world scale sat
                    -- at 1.25 and flipped between 1.2 and 1.3 each second.
                    local s, bs = c:K2_GetComponentScale(), st.Scale3D
                    local function rs(v, b0) return string.format("%.2f", v / ((b0 and b0 ~= 0) and b0 or 1)) end
                    -- Whole cm and degrees: read while the hand moves, tenths
                    -- changed every second and the list was sent anew each time.
                    out[#out + 1] = table.concat({ kind, pathOf(asset), socket, f0(l.X), f0(l.Y), f0(l.Z),
                        f0(RotP(r)), f0(r.Yaw), f0(r.Roll), rs(s.X, bs.X), rs(s.Y, bs.Y), rs(s.Z, bs.Z), matsOf(c) }, ",")
                end)
            end
        end)
    end
    M.weaponPaths = weaponPaths
    M.weaponInHand = inHand
    M.observeLight(enabled,now())
end

-- The body to read: main.lua sets it (the character, also while a drone is flown).
M.body = function() return localPC().Pawn end

local function ownList()
    local pawn = M.body()
    if not (pawn and pawn:IsValid()) then return nil end
    local out = {}
    for _, e in ipairs(pawn:K2_GetComponentsByClass(StaticFindObject(MESH_CLASS)) or {}) do
        local c = e.get and e:get() or e
        local ok, entry = pcall(entryOf, c)
        if ok and entry then out[#out + 1] = entry end
    end
    local okW, errW = pcall(weaponEntries, pawn, out)
    if not okW then log("utrustning: vapen-fel %s", tostring(errW)) end
    table.sort(out)
    return table.concat(out, ";")
end

local nextRetry=0
local function removeAdded(path)
    local c = StaticFindObject(path)
    if c and c:IsValid() then pcall(function() c:K2_DestroyComponent(c) end) end
end

local IDENTITY = { Translation = { X = 0, Y = 0, Z = 0 }, Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Scale3D = { X = 1, Y = 1, Z = 1 } }

-- Only mesh references already understood by the game. Never allow a remote
-- filename, class, transform or material to be passed unchecked to the engine.
local function pathOK(path)
    return path and #path<240 and path:match("^/Game/[%w_/]+%.[%w_]+$")
end
local function parse(entry)
    local f={}
    for v in (entry..","):gmatch("(.-),") do f[#f+1]=v end
    if #f~=13 or (f[1]~="K" and f[1]~="S") or not pathOK(f[2]) then return end
    if #f[3]>80 or not f[3]:match("^[%w_%.%- ]+$") then return end
    for i=4,12 do
        local n=tonumber(f[i])
        if not n or math.abs(n)>(i<10 and 500 or 20) then return end
    end
    return table.unpack(f)
end

local function pose(c,lx,ly,lz,rp,ry,rr,sx,sy,sz)
    c:K2_SetRelativeLocationAndRotation({ X = tonumber(lx), Y = tonumber(ly), Z = tonumber(lz) },
        Rot(tonumber(rp), tonumber(ry), tonumber(rr)), false, {}, true)
    c:SetRelativeScale3D({ X = tonumber(sx), Y = tonumber(sy), Z = tonumber(sz) })
end

local function identity(entry)
    local kind,asset,socket,_,_,_,_,_,_,_,_,_,mats=parse(entry)
    if kind then return table.concat({kind,asset,socket,mats},",") end
end
local function move(path,entry)
    local c=StaticFindObject(path)
    if not alive.of(c) then return false end
    local _,_,_,lx,ly,lz,rp,ry,rr,sx,sy,sz=parse(entry)
    pose(c,lx,ly,lz,rp,ry,rr,sx,sy,sz)
    return true
end
local function addOne(puppet,entry)
    local kind,asset,socket,lx,ly,lz,rp,ry,rr,sx,sy,sz,mats=parse(entry)
    if not kind then return end
    local mesh = StaticFindObject(asset)
    if not (mesh and mesh:IsValid()) then
        local ok, loaded = pcall(LoadAsset, asset)
        mesh = ok and loaded or nil
    end
    if not (mesh and mesh:IsValid()) then log("utrustning: hittar inte %s", asset) return end
    local expected=StaticFindObject(kind=="K" and "/Script/Engine.SkeletalMesh" or "/Script/Engine.StaticMesh")
    if not alive.of(expected) or not mesh:IsA(expected) then return end
    local body = anim.mesh(puppet)
    local c = puppet:AddComponentByClass(StaticFindObject(kind == "K" and SKEL_CLASS or STATIC_CLASS), true, IDENTITY, false)
    if kind == "K" then c:SetSkeletalMeshAsset(mesh) else c:SetStaticMesh(mesh) end
    c:K2_AttachToComponent(body, FName(socket), 0, 0, 0, false)
    pose(c,lx,ly,lz,rp,ry,rr,sx,sy,sz)
    pcall(function() c:SetCollisionEnabled(0) end)
    local slot = 0
    for mp in (mats or ""):gmatch("[^+]+") do
        if slot>=math.min(c:GetNumMaterials(),12) then break end
        if pathOK(mp) then
            local m = StaticFindObject(mp)
            if not (m and m:IsValid()) then
                local ok, loaded = pcall(LoadAsset, mp)
                m = ok and loaded or nil
            end
            if alive.of(m) and m:IsA(StaticFindObject("/Script/Engine.MaterialInterface")) then
                pcall(function() c:SetMaterial(slot,m) end)
            end
        end
        slot = slot + 1
    end
    -- Worn meshes share the body's skeleton; a weapon at a bone has its own.
    if kind == "K" and socket == "None" then pcall(function() c:SetLeaderPoseComponent(body, false, false) end) end
    log("utrustning: %s på dockan", asset:match("[^.]+$"))
    return pathOf(c)
end

-- Repeated equip/holster transitions can create hundreds of components.
-- Reuse only the same mesh/materials on this actor and socket. Never keep
-- UObject references between ticks or leave hidden meshes ticking.
local parked={}
local function park(entry,path)
    if #parked>=12 then removeAdded(table.remove(parked,1).path) end
    local ok=pcall(function()
        local c=StaticFindObject(path)
        if not alive.of(c) then return end
        local tick=c:IsComponentTickEnabled()
        c:SetVisibility(false,false)
        c:SetComponentTickEnabled(false)
        parked[#parked+1]={key=identity(entry),path=path,tick=tick,untilT=now()+8}
    end)
    if not ok then removeAdded(path) end
end
local function reuse(entry)
    local k=identity(entry)
    for i=#parked,1,-1 do
        if parked[i].key==k then
            local item=table.remove(parked,i)
            local ok,done=pcall(function()
                if not move(item.path,entry) then return false end
                local c=StaticFindObject(item.path)
                c:SetComponentTickEnabled(item.tick)
                c:SetVisibility(true,false)
                return true
            end)
            if ok and done then return item.path end
            removeAdded(item.path)
        end
    end
end
function M.show()
    local puppet = puppetFn()
    if not (wanted and puppet and puppet:IsValid()) then return end
    local addr = puppet:GetAddress()
    if shownFor == addr and shownList == wanted then
        if now()<nextRetry then return end
        for key,path in pairs(added) do
            if path and not alive.of(StaticFindObject(path)) then added[key]=false end
        end
    end
    nextRetry=now()+2
    if shownFor ~= addr then added,parked={},{} end
    for i=#parked,1,-1 do
        if now()>=parked[i].untilT then removeAdded(table.remove(parked,i).path) end
    end
    shownFor, shownList = addr, wanted
    -- Only what changed is swapped: rebuilding everything each time flickered.
    local want = {}
    for entry in wanted:gmatch("[^;]+") do want[entry] = true end
    -- Each movement of the dismantler changes its bone-relative pose.
    -- Reuse a disappearing component only on the same actor, bone, mesh
    -- and materials. Each old path may satisfy just one new entry.
    local spare={}
    for entry,path in pairs(added) do
        if path and not want[entry] then
            local k=identity(entry)
            spare[k]=spare[k] or {}
            table.insert(spare[k],entry)
        end
    end
    for entry in pairs(want) do
        if not added[entry] then
            local matches=spare[identity(entry)]
            local old=matches and table.remove(matches)
            if old then
                local ok,moved=pcall(move,added[old],entry)
                if ok and moved then added[entry],added[old]=added[old],nil end
            end
        end
    end
    for entry, path in pairs(added) do
        if not want[entry] then if path then park(entry,path) end added[entry] = nil end
    end
    for entry in pairs(want) do
        if not added[entry] then
            local ok, res = pcall(function() return reuse(entry) or addOne(puppet,entry) end)
            if not ok then log("utrustning-fel: %s", tostring(res)) end
            added[entry] = (ok and res) or false
        end
    end
end

function M.tick()
    if now()-lastPoll<POLL_SECONDS then return end
    lastPoll=now()
    local list=ownList()
    if M.lastLight~=M.light then
        M.lastLight=M.light
        log("equipment: local torch %s",tostring(M.light))
    end
    if list and (list~=sent or now()-lastSent>=KEEPALIVE) then
        if net.send("gear",list=="" and "-" or list) then sent,lastSent=list,now() end
    end
end

-- Only the locally equipped weapon supplies a shot. A held button,
-- empty magazine or cycling a tool never creates a remote projectile.
function M.sampleEquipment(pawn)
    local holster=pawn.WeaponHolsterComponent
    local a
    if alive.of(holster) then
        if holster:HasActiveSlotActor() then a=holster:GetActiveSlotActor(false) end
    elseif M.activePath then a=StaticFindObject(M.activePath) end
    if not a or not a:IsValid() or a.bHidden or not a.bEquipped then
        M.lastWeapon,M.rounds=nil,nil
        return "-"
    end
    local item=a:GetEquipmentItem()
    local pose=item and item:IsValid() and tonumber(item.PoseType) or nil
    local ballistic=a:IsA(StaticFindObject("/Script/Voyage.VoyageWeaponBallistic"))
    local rounds=ballistic and tonumber(a.CurrentAmmoCount) or nil
    local addr=a:GetAddress()
    local shot=M.lastWeapon==addr and rounds and M.rounds and rounds>=0
        and M.rounds>rounds and M.rounds-rounds<=4
    M.lastWeapon,M.rounds=addr,rounds
    local ads=math.min(1,math.max(0,tonumber(a:GetInterpStateAmount(0)) or 0))
    local model=a.EquipmentAnimationBlueprint
    local scanner=model and model:IsValid() and model:GetFName():ToString()=="ABP_Equipment_ScanTool_C"
    local data=string.format("%d,%.2f,%d",pose or (ballistic and 1 or 2),ads,scanner and 1 or 0)
    if shot and not a:IsReloading() then
        local v,dir={},{}
        a:GetAim(v,dir)
        local tr=pawn:GetTransform()
        local lib=StaticFindObject(KML)
        local localDir=lib:InverseTransformDirection(tr,dir)
        local length=math.sqrt(localDir.X^2+localDir.Y^2+localDir.Z^2)
        if length>.9 and length<1.1 then
            data=data..string.format(",%.4f,%.4f,%.4f",localDir.X,localDir.Y,localDir.Z)
        end
    end
    return data,shot
end
function M.weaponSocketPoint(puppet)
    for entry, path in pairs(added) do
        if path and entry:find("Socket_Electrical", 1, true) and entry:find("hand", 1, true) then
            local c = StaticFindObject(path)
            if c and c:IsValid() then return c:K2_GetComponentLocation() end
        end
    end
    local ok, l = pcall(function() return anim.mesh(puppet):GetSocketLocation(FName("hand_r")) end)
    if ok then return l end
end

function M.handle(msg)
    if msg[1] ~= "gear" then return false end
    local seq=tonumber(msg[2])
    if not seq or seq~=seq or seq<0 or seq>1e16 or seq<=(M.gearSeq or -1) then return true end
    M.gearSeq=seq
    local raw=msg[3] or "-"
    if raw==M.raw then return true end
    if #raw>16384 then return true end
    M.raw=raw
    local entries={}
    for entry in raw:gmatch("[^;]+") do
        if #entries>=24 then break end
        if parse(entry) then entries[#entries+1]=entry end
    end
    local nextList=table.concat(entries,";")
    if nextList~=wanted then log("equipment update: %d meshes",#entries) end
    wanted=nextList
    return true
end

function M.reset()
    M.raw,M.gearSeq=nil,nil
    M.observedAt,M.lastLight,M.light=nil,nil,false
    parked={}
    M.activePath,M.lastWeapon,M.rounds=nil,nil,nil
    wanted=nil
    lastPoll, lastSent, sent, shownFor, shownList, added = -100, -100, nil, nil, nil, {}
end

return M
end
local sender=create()
sender.create=create
return sender
