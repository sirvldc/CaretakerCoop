-- GPL-3.0, adapted for CaretakerCoop 2026-12-16. See THIRD_PARTY.md.
-- Vehicles other than the boat: forklift, gyrocopter, jet ski and any other
-- VoyageVehiclePawn (the crane too if it is one). The one who handles owns
-- (arkiv.md pattern 4): whoever drives a vehicle owns it, its physics run in
-- their game and the position is sent (veh) every frame while driving and
-- until it comes to rest. The other game turns its copy's physics off and
-- places it where the owner's is, 0.1 s late and eased. A vehicle nobody has
-- driven is left to each game.
local M = {}

local native = require("native")

local VEHICLE_CLASS = "/Script/Voyage.VoyageVehiclePawn"
local BOAT_CLASS = "/Script/Voyage.VoyageBoatPawn"
local DRONE_CLASS = "/Script/Voyage.VoyageVehicleCameraDronePawn"
local PERSIST_CLASS = "/Script/Voyage.VoyagePersistentActorComponent"
local SCAN_EVERY = 5
local SEND_EVERY = 0.045
local REST_SPEED = 5        -- cm/s
local REST_SECONDS = 2
local DELAY = 0.1

local net, log, localPC, now, boat
local vehicles = {}         -- key -> path
local owner = {}            -- key -> "me" | "peer"
local sent = {}             -- key -> { t, l, still }
local remote = {}           -- key -> { buf = { {t, l, r} } }
local physicsOff = {}       -- key -> true while this game's copy follows
local lastScan = -100
local driving               -- key of the vehicle this player drives
local peerDrives = {}       -- key -> time of the last veh saying the other player drives it

local function pathOf(obj)
    return obj:GetFullName():match("%S+%s+(%S+)")
end

local function keyOf(a)
    local pc = a:GetComponentByClass(StaticFindObject(PERSIST_CLASS))
    local id = pc and pc:IsValid() and pc.PersistentUniqueId
    if id and id ~= 0 then return "v" .. tostring(id) end
end

local function scan()
    lastScan = now()
    local fresh = {}
    local boatCls, droneCls = StaticFindObject(BOAT_CLASS), StaticFindObject(DRONE_CLASS)
    local ok, found = pcall(native.all, "VoyageVehiclePawn", 0x10)
    for _, a in ipairs((ok and found) or {}) do
        pcall(function()
            if not a:IsValid() then return end
            local p = pathOf(a)
            if p:find("Default__", 1, true) or p:find("_GEN_VARIABLE", 1, true) then return end
            if boatCls and boatCls:IsValid() and a:IsA(boatCls) then return end
            if droneCls and droneCls:IsValid() and a:IsA(droneCls) then return end
            local key = keyOf(a)
            if key then
                if not vehicles[key] then log("fordon: %s (%s)", key, a:GetClass():GetFName():ToString()) end
                fresh[key] = p
            end
        end)
    end
    vehicles = fresh
end

local function actorOf(key)
    local p = vehicles[key]
    local a = p and StaticFindObject(p)
    if a and a:IsValid() then return a end
end

local function valid(a) return a and a:IsValid() end
local function forklift(a)
    return a:GetClass():GetFName():ToString()=="BP_Forklift_Possesable_C"
end
local function kml() return StaticFindObject("/Script/Engine.Default__KismetMathLibrary") end
local wheels={"FrontWheelLeft","FrontWheelRight","RearWheelLeft","RearWheelRight"}
-- Sample the visible meshes, including suspension and rear steering.
-- Wheel forces must stay disabled while following another player's hull.
local rim="SM_Forklift_A_SM_Forklift_A_01_Wheel"
local sounds={"AudioEmitterEngine","AudioEmitterForkOffset","AudioEmitterForkTilt","AudioEmitterHorn","AudioEmitterPower"}
local function rig(a,lib,tr)
    local channels={}
    for i,name in ipairs(sounds) do
        local c=a[name]
        channels[i]=valid(c) and c:IsPlaying() and "1" or "0"
    end
    local out={table.concat(channels),string.format("%.2f",a.ThrottleInput or 0)}
    for _,suffix in ipairs({"","1","2","3"}) do
        local w=a[rim..suffix]
        if not valid(w) then return out[1]..","..out[2] end
        local p=lib:InverseTransformLocation(tr,w:K2_GetComponentLocation())
        local r=lib:InverseTransformRotation(tr,w:K2_GetComponentRotation())
        for _,n in ipairs({p.X,p.Y,p.Z,RotP(r),r.Yaw,r.Roll}) do out[#out+1]=string.format("%.1f",n) end
    end
    return table.concat(out,",")
end
local function readRig(s)
    if not s or #s>256 then return end
    local mask,rest=s:match("^([01][01][01][01][01]),(.+)$")
    if not mask or rest:find(",,",1,true) then return end
    local ns={}
    for str in rest:gmatch("[^,]+") do
        local n=tonumber(str)
        if not n or n~=n or math.abs(n)>500 then return end
        ns[#ns+1]=n
    end
    if (#ns~=1 and #ns~=25) or math.abs(ns[1])>1 then return end
    local res={mask=mask,throttle=ns[1]}
    for j=2,#ns,6 do
        res[#res+1]={l={X=ns[j],Y=ns[j+1],Z=ns[j+2]},r=Rot(ns[j+3],ns[j+4],ns[j+5])}
    end
    return res
end
local function audio(f,state)
    local a=f.actor
    local mask=state and state.mask or "00000"
    f.started=f.started or {}
    for i,name in ipairs(sounds) do
        local on=mask:sub(i,i)=="1"
        if not f.mask or on~=(f.mask:sub(i,i)=="1") then
            pcall(function()
                local c=a[name]
                if not valid(c) then return end
                if on and not c:IsPlaying() then c:Play(0) f.started[i]=true
                elseif not on and f.started[i] then c:Stop() f.started[i]=nil end
                if i==1 and f.started[i] then c:SetTriggerParameter(a.EngineStartupAudioTrigger) end
            end)
        end
    end
    f.mask=mask
    if state and state.throttle~=f.throttle and mask:sub(1,1)=="1" then
        f.throttle=state.throttle
        pcall(function() a.AudioEmitterEngine:SetFloatParameter(a.EngineThrottleAudioParameter,math.abs(state.throttle)) end)
    elseif mask:sub(1,1)=="0" then f.throttle=nil end
end
local function restore(key)
    local f=physicsOff[key]
    physicsOff[key]=nil
    if not f or not valid(f.actor) then return end
    if f.taken then
        pcall(function() f.actor.IsPossessed=f.possessed end)
        pcall(function() f.actor.InteractiveObject:SetInteractiveState(true) end)
    end
    if f.fork then
        audio(f,nil)
        pcall(function() f.actor:SetActorEnableCollision(f.collision) end)
        for w,on in pairs(f.wheels) do
            if valid(w) then pcall(function() w.bWheelEnabled=on end) end
        end
    end
    for part,sim in pairs(f.parts) do
        if valid(part) and sim then pcall(function() part:SetSimulatePhysics(true) part:WakeAllRigidBodies() end) end
    end
end
local function follow(key,a,taken)
    local f=physicsOff[key]
    if f and (not valid(f.actor) or f.actor:GetAddress()~=a:GetAddress()) then restore(key) f=nil end
    if not f then
        f={actor=a,parts={},wheels={},fork=forklift(a),taken=false,possessed=a.IsPossessed}
        physicsOff[key]=f
        local function freeze(part)
            if not valid(part) then return end
            local sim=part:IsSimulatingPhysics(FName("None"))
            f.parts[part]=sim
            if sim then part:SetSimulatePhysics(false) end
        end
        freeze(a.RootComponent)
        if f.fork then
            f.collision=a:GetActorEnableCollision()
            freeze(a.Fork)
            for _,name in ipairs(wheels) do
                local w=a[name]
                if valid(w) then f.wheels[w]=w.bWheelEnabled w.bWheelEnabled=false end
            end
        end
    end
    if f.taken~=taken then
        f.taken=taken
        if f.fork then
            a:SetActorEnableCollision(not taken and f.collision)
            log("forklift %s driver=%s collision=%s",key,tostring(taken),tostring(a:GetActorEnableCollision()))
        end
        pcall(function() a.IsPossessed=taken or f.possessed end)
        pcall(function() a.InteractiveObject:SetInteractiveState(not taken) end)
    end
end
local function release(key)
    restore(key)
    remote[key],peerDrives[key],owner[key]=nil,nil,nil
end
function M.depart(slot)
    for key,r in pairs(remote) do if r.slot==slot then release(key) end end
end

local function f1(v) return string.format("%.1f", v or 0) end

local function send(key, a)
    local l, r = a:K2_GetActorLocation(), a:K2_GetActorRotation()
    local t = now()
    local s = sent[key]
    if s and t - s.t < SEND_EVERY then return end
    local seat=driving==key
    local deck,localPos,localRot,parts="",l,r,{}
    local nextTrace,b=s and s.nextTrace,s and s.boat
    if forklift(a) then
        -- Forklifts use wheel traces, not Character.BasedMovement.
        if not nextTrace or t>=nextTrace then
            b=require("props").deckBoat(l,a)
            nextTrace=t+.2
        end
        local mathlib=kml()
        if valid(b) then
            deck=boat.keyOf(b) or ""
            localPos=mathlib:InverseTransformLocation(b:GetTransform(),l)
            localRot=mathlib:InverseTransformRotation(b:GetTransform(),r)
        end
        local function add(v,rot)
            for _,x in ipairs({v.X,v.Y,v.Z,RotP(rot),rot.Yaw,rot.Roll}) do parts[#parts+1]=f1(x) end
        end
        add(localPos,localRot)
        if valid(a.Fork) and valid(a.SteeringWheel) then
            local tr=a:GetTransform()
            add(mathlib:InverseTransformLocation(tr,a.Fork:K2_GetComponentLocation()),
                mathlib:InverseTransformRotation(tr,a.Fork:K2_GetComponentRotation()))
            local sw=a.SteeringWheel.RelativeRotation
            parts[13],parts[14],parts[15]=f1(RotP(sw)),f1(sw.Yaw),f1(sw.Roll)
            local ok,data=pcall(rig,a,mathlib,tr)
            if ok then parts[16]=data end
        end
    end
    local still=0
    if s and s.deck==deck and seat==s.seat then
        local d=math.sqrt((localPos.X-s.l.X)^2+(localPos.Y-s.l.Y)^2+(localPos.Z-s.l.Z)^2)
        if d/math.max(t-s.t,.001)<REST_SPEED then still=s.still+(t-s.t) end
    end
    sent[key]={t=t,l={X=localPos.X,Y=localPos.Y,Z=localPos.Z},still=still,
        seat=seat,deck=deck,boat=b,nextTrace=nextTrace}
    net.send("veh",key,f1(l.X),f1(l.Y),f1(l.Z),f1(RotP(r)),f1(r.Yaw),f1(r.Roll),seat and "1" or "0",
        string.format("%.3f",t),deck,table.unpack(parts))
end

-- Condition: the gyro was "all broken" in one game only (user 2026-12-01). A vehicle's
-- condition is its module's durability. The owner (driver) sends every change (repairs
-- by the other player reach the owner through repair.lua); the other game repairs up
-- with Repair or, lower, takes ApplyDamage (bench 2026-12-02: 10 damage took 20 off the
-- gyro) and repairs any overshoot. The game then cuts the gyro's petrol to 0.8 per
-- durability, as it did in the driver's game.
local DUR_EVERY, DUR_STEP = 1, 0.5
local durSeen, durSet, durAt = {}, {}, -100

local function moduleOf(a)
    local m = a:GetComponentByClass(StaticFindObject("/Script/Voyage.VoyageModuleComponent"))
    if m and m:IsValid() then return m end
end

local function sendDurability()
    if now() - durAt < DUR_EVERY then return end
    durAt = now()
    for key in pairs(vehicles) do
        local a = actorOf(key)
        local m = a and moduleOf(a)
        if m then
            local d = m:GetDurability()
            local last = durSeen[key]
            durSeen[key] = d
            local echo = durSet[key] and math.abs(d - durSet[key]) < DUR_STEP
            if last and math.abs(d - last) >= DUR_STEP and not echo and owner[key] == "me" then
                durSet[key] = nil
                net.send("vdur", key, f1(d))
            end
        end
    end
end

local function setDurability(key, want)
    local a = actorOf(key)
    local m = a and moduleOf(a)
    if not (m and want) then return end
    local cur = m:GetDurability()
    if cur > want + DUR_STEP then
        StaticFindObject("/Script/Engine.Default__GameplayStatics"):ApplyDamage(a, cur - want, nil, nil, nil)
        cur = m:GetDurability()
    end
    if cur < want - DUR_STEP then m:Repair(want - cur) end
    durSet[key] = want
    durSeen[key] = m:GetDurability()
    log("fordon %s: skick %.1f från den andra, här nu %.1f", key, want, durSeen[key])
end

local function wrap(a) return (a + 180) % 360 - 180 end

local function lerp(a, b, k) return a + (b - a) * k end

local function blend(x,y,f) return x+wrap(y-x)*f end
local function rotation(a,b,k)
    return Rot(blend(RotP(a),RotP(b),k),blend(a.Yaw,b.Yaw,k),blend(a.Roll,b.Roll,k))
end
local function point(a,b,k)
    return {X=lerp(a.X,b.X,k),Y=lerp(a.Y,b.Y,k),Z=lerp(a.Z,b.Z,k)}
end
local function place(key,rem,a,t)
    local show=math.max(rem.shown or -math.huge,t-rem.offset-DELAY)
    rem.shown=show
    local buf=rem.buf
    while #buf>2 and buf[2].st<=show do table.remove(buf,1) end
    local p,q=buf[1],buf[2] or buf[1]
    local k=q.st>p.st and math.max(0,math.min(1,(show-p.st)/(q.st-p.st))) or 1
    local l,r=point(p.l,q.l,k),rotation(p.r,q.r,k)
    if rem.deck~="" then
        local b=boat.find(rem.deck)
        if not valid(b) then return end
        l=kml():TransformLocation(b:GetTransform(),l)
        r=kml():ComposeRotators(r,b:K2_GetActorRotation())
    end
    follow(key,a,rem.drives)
    a:K2_SetActorLocationAndRotation(l,r,false,{},true)
    if p.fork and q.fork and forklift(a) and valid(a.Fork) and valid(a.SteeringWheel) then
        local lib=kml()
        a.Fork:K2_SetWorldLocationAndRotation(lib:TransformLocation(a:GetTransform(),point(p.fork,q.fork,k)),
            lib:ComposeRotators(rotation(p.tilt,q.tilt,k),r),false,{},true)
        a.SteeringWheel:K2_SetRelativeRotation(rotation(p.steer,q.steer,k),false,{},true)
        if p.rig and q.rig and #p.rig==4 and #q.rig==4 then
            local tr=a:GetTransform()
            for i=1,4 do
                local w=a[rim..(i==1 and "" or tostring(i-1))]
                local m,n=p.rig[i],q.rig[i]
                if valid(w) then
                    w:K2_SetWorldLocationAndRotation(lib:TransformLocation(tr,point(m.l,n.l,k)),
                        lib:ComposeRotators(rotation(m.r,n.r,k),r),false,{},true)
                end
            end
        end
    end
    local f=physicsOff[key]
    if f and f.fork then
        local state=k<.5 and p or q
        audio(f,rem.drives and state.rig or nil)
        if rem.drives and state.rig and t>=(f.nextLog or 0) then
            f.nextLog=t+2
            pcall(function()
                local wheel=a[rim]:K2_GetComponentRotation()
                log("forklift telemetry %s wheels=%d roll=%.1f pitch=%.1f engine=%s requested=%s",
                    key,#state.rig,wheel.Roll,wheel.Pitch,tostring(a.AudioEmitterEngine:IsPlaying()),state.rig.mask:sub(1,1))
            end)
        end
    end
end
function M.frame()
    local t=now()
    for key,rem in pairs(remote) do
        if t-rem.at>2.5 then release(key)
        elseif owner[key]=="peer" then
            local a=actorOf(key)
            if a then
                local ok,err=pcall(place,key,rem,a,t)
                if not ok and not rem.error then rem.error=true log("vehicle pose %s: %s",key,tostring(err)) end
            end
        end
    end
end
function M.driver(slot)
    for key,r in pairs(remote) do
        if r.slot==slot and r.drives and now()-r.at<1 then return actorOf(key) end
    end
end
function M.peerSeated(slot) return M.driver(slot)~=nil end

function M.init(netModule, logFn, localPCFn, nowFn, boatModule)
    net, log, localPC, now, boat = netModule, logFn, localPCFn, nowFn, boatModule
end

function M.reset()
    for key in pairs(physicsOff) do restore(key) end
    vehicles, owner, sent, remote, physicsOff, lastScan, driving, peerDrives = {}, {}, {}, {}, {}, -100, nil, {}
    durSeen, durSet, durAt = {}, {}, -100
end

function M.tick()
    if now() - lastScan >= SCAN_EVERY then scan() end
    local pawn = localPC().Pawn
    local mine
    if pawn and pawn:IsValid() then
        local vc = StaticFindObject(VEHICLE_CLASS)
        if vc and vc:IsValid() and pawn:IsA(vc) and not boat.isBoat(pawn) and not pawn:IsA(StaticFindObject(DRONE_CLASS)) then mine = keyOf(pawn) end
        if mine and not vehicles[mine] then vehicles[mine] = pathOf(pawn) end
    end
    if mine ~= driving then
        log("fordon: %s", mine and ("jag kör " .. mine) or ("lämnade " .. tostring(driving)))
        if mine and peerDrives[mine] and now() - peerDrives[mine] < 2 then log("fordon %s: jag satte mig fast den andra sitter i den", mine) end
        if driving then sent[driving]=nil end
        driving = mine
    end
    if mine and owner[mine] ~= "me" then
        owner[mine] = "me"
        remote[mine] = nil
        peerDrives[mine]=nil
        restore(mine)
        log("fordon %s: jag kör, jag äger", mine)
    end
    local okD, errD = pcall(sendDurability)
    if not okD then log("fordon-skick: %s", tostring(errD)) end
    for key, who in pairs(owner) do
        if who == "me" then
            local a = actorOf(key)
            if a then
                local s = sent[key]
                if key==driving or not s or s.still<REST_SECONDS or (s.deck~="" and now()-s.t>.5) then
                    local ok,err=pcall(send,key,a)
                    if not ok and not M.sendError then M.sendError=true log("vehicle send: %s",tostring(err)) end
                end
            end
        end
    end
end

function M.handle(msg)
    if msg[1] == "vdur" then
        local ok, err = pcall(setDurability, msg[3], tonumber(msg[4]))
        if not ok then log("fordon-skick: %s", tostring(err)) end
        return true
    end
    if msg[1] ~= "veh" then return false end
    local key = msg[3]
    local slot=net.sender
    if not slot or not key or not key:match("^v%-?%d+$") or key==driving then return true end
    local drives=msg[10]=="1"
    if not drives and (msg[10]~="0" or owner[key]=="me") then return true end
    local t,st,seq=now(),tonumber(msg[11]),tonumber(msg[2])
    if not (st and st>=0 and st<1e8 and seq and seq>=0 and seq<1e16) then return true end
    local rem=remote[key]
    if rem and rem.slot~=slot then
        if not drives or (rem.drives and t-rem.at<2) then return true end
        rem=nil
    end
    if rem and seq<=rem.seq then return true end
    local deck=msg[12] or ""
    if #deck>512 then return true end
    local function read(i,n,limit)
        local fields={}
        for j=i,i+n-1 do
            local v=tonumber(msg[j])
            if not v or v~=v or math.abs(v)>limit then return end
            fields[#fields+1]=v
        end
        return table.unpack(fields)
    end
    local function pose(i,limit)
        local x,y,z=read(i,3,limit)
        local p,h,r=read(i+3,3,360)
        if x and p then return {X=x,Y=y,Z=z},Rot(p,h,r) end
    end
    local row={st=st}
    row.l,row.r=pose(4,1e8)
    if not row.l then return true end
    if deck~="" then
        row.l,row.r=pose(13,10000)
        if not row.l then return true end
    end
    if msg[19] then
        row.fork,row.tilt=pose(19,1500)
        local p,h,r=read(25,3,360)
        if not p or not row.fork then return true end
        row.steer=Rot(p,h,r)
        row.rig=readRig(msg[28])
    end
    if rem and st<=rem.st then return true end
    if not rem or rem.deck~=deck or st-rem.st>1 then
        rem={slot=slot,deck=deck,buf={},offset=t-st}
        log("vehicle %s seat %d deck %s",key,slot,deck)
    end
    rem.offset=math.min(rem.offset+.0001,t-st)
    rem.at,rem.st,rem.seq,rem.drives=t,st,seq,drives
    rem.buf[#rem.buf+1]=row
    while #rem.buf>20 do table.remove(rem.buf,1) end
    peerDrives[key]=drives and t or nil
    owner[key],sent[key],remote[key]="peer",nil,rem
    return true
end

return M
