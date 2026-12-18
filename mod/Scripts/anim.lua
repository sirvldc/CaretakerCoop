-- GPL-3.0, adapted for CaretakerCoop 2026-12-16. See THIRD_PARTY.md.
-- The other player's locomotion on the puppet. The sender reads the player anim
-- blueprint's variables off its own character; the puppet character runs the
-- same blueprint, and the states it cannot see without input are written over
-- it (applyPawn).
local interact=require("interact")
local function create()
local M = {}
local net, log
local gestures,gestureAt,puppetRef,fx=nil,-100,nil,{}

local DIR = "/Game/Characters/Mannequins/Animations/"
local equipment,equipmentClass,equipmentAddr
local function graph(scanner)
    local name=scanner and "ABP_Equipment_ScanTool" or "ABP_Equipment_Base"
    return DIR..name.."."..name.."_C"
end
function M.unpackEquipment(s)
    if type(s)~="string" or #s>64 then return end
    local pose,ads,scan,rest=s:match("^([0-6]),([%d%.]+),([01])(.*)$")
    ads=tonumber(ads)
    if not ads or ads>1 then return end
    local row={pose=tonumber(pose),ads=ads,scanner=scan=="1"}
    if rest~="" then
        local x,y,z=rest:match("^,([^,]+),([^,]+),([^,]+)$")
        x,y,z=tonumber(x),tonumber(y),tonumber(z)
        if not (x and y and z and math.abs(x*x+y*y+z*z-1)<.01) then return end
        row.shot={X=x,Y=y,Z=z}
    end
    return row
end
-- Read the values after the local equipment Blueprint has evaluated.
-- The mannequin alone has no sight alignment, left grip or recoil data.
local rigInputs={"Pitch","Yaw","DuckAmount","ControlRigAlpha","ControlRigInfluence",
    "LHandIKMultiplier","ChargeAmount","Right Handed Pose Alpha"}
local rigTransforms={"IKOffset","RecoilTransform"}
function M.rig(ai,data)
    if not data or data=="-" then return end
    local cls=StaticFindObject(graph(data:sub(1,12):match("^%d,[%d%.]+,1")~=nil))
    if not cls or not cls:IsValid() then return end
    local obj=ai:GetLinkedAnimLayerInstanceByClass(cls,true)
    if not obj or not obj:IsValid() then return end
    local out={}
    local function add(v) out[#out+1]=string.format("%.3f",v) end
    for _,key in ipairs(rigInputs) do add(obj[key] or 0) end
    local function vec(v) add(v.X) add(v.Y) add(v.Z) end
    vec(obj.EquipmentOffset)
    for _,key in ipairs(rigTransforms) do
        local tr=obj[key]
        vec(tr.Translation)
        vec(tr.Rotation)
        add(tr.Rotation.W)
    end
    return table.concat(out,",")
end
function M.parseRig(s)
    if type(s)~="string" or #s>260 then return end
    local v={}
    for token in (s..","):gmatch("(.-),") do
        local n=tonumber(token)
        local limit=(#v>=2 and #v<8) and 2 or 360
        if #v>=25 or not n or n~=n or math.abs(n)>limit then return end
        v[#v+1]=n
    end
    if #v~=25 then return end
    local function vec(i) return {X=v[i],Y=v[i+1],Z=v[i+2]} end
    local res={EquipmentOffset=vec(9)}
    for i,k in ipairs(rigInputs) do res[k]=v[i] end
    for i,key in ipairs(rigTransforms) do
        local j=12+(i-1)*7
        local q=vec(j+3)
        q.W=v[j+6]
        local n=math.sqrt(q.X^2+q.Y^2+q.Z^2+q.W^2)
        if math.abs(n-1)>.02 then return end
        for k,r in pairs(q) do q[k]=r/n end
        res[key]={Translation=vec(j),Rotation=q,Scale3D={X=1,Y=1,Z=1}}
    end
    return res
end
local ASSETS = {
    -- The game's seated idle (jet ski); the puppet stood upright in the gyro seat (user 2026-12-01).
    climb="/Game/Animations/UTA/AnimSeq_Traversal_Ladder_Climb_Up_Loop.AnimSeq_Traversal_Ladder_Climb_Up_Loop",
    seated = DIR .. "Manny/MM_Jetski_Idle.MM_Jetski_Idle",
}
-- Set by main: true while the other player sits in a vehicle (not the boat).
M.seated = function() return false end
-- The blueprint lays the crafting arms over the body by CraftWeight; one
-- sequence at a time can only show them standing still.
local CRAFT_WEIGHT = 0.3

function M.init(netModule, logFn)
    net, log = netModule, logFn
end

-- Sending: at most 10 times a second, and only when something changed
-- (or once a second, so a lost message does not leave the puppet wrong).
local SEND_EVERY, KEEPALIVE, SPEED_STEP = 0.05, 0.6, 5
local lastSent, lastSentAt = nil, 0

local function flagsOf(ai)
    local f = ""
    if ai.Sprinting then f = f .. "S" end
    if ai.IsCrouching then f = f .. "C" end
    if ai.IsFalling then f = f .. "F" end
    if ai.IsSwimming then f = f .. "W" end
    if ai.IsDiving then f = f .. "D" end
    -- Separate graph inputs. A mounted character can be stationary.
    if ai.IsUsingLadder or ai.IsClimbingLadder then f=f.."L" end
    if ai.IsUsingLadder then f=f.."U" end
    if ai.IsClimbingLadder then f=f.."K" end
    if not ai.IsAlive then f = f .. "X" end
    if (ai.CraftWeight or 0) > CRAFT_WEIGHT then f = f .. "B" end
    -- A weapon in the hand (gear.lua sees it at the hand bone).
    local okG, gear = pcall(require, "gear")
    if okG and gear.weaponInHand then f = f .. "G" end
    return f == "" and "-" or f
end

-- Actions (crowbar and fist swings, scanner, mantling) are montages on the
-- player's anim instance. Sent once per start; a swing repeated before the
-- last one ended shows as the position jumping back.
local lastMontage, lastMontagePos = nil, 0

local function sendMontage(ai)
    local m = ai:GetCurrentActiveMontage()
    if not (m and m:IsValid()) then
        lastMontage = nil
        return
    end
    local name = m:GetFullName():match("%S+%s+(%S+)")
    local pos = ai:Montage_GetPosition(m)
    if name ~= lastMontage or pos < lastMontagePos - 0.05 then
        net.send("amon", name)
    end
    lastMontage, lastMontagePos = name, pos
end

-- The same state for the pos message (30 a second, stamped with the sender's
-- clock), so the puppet changes gait with the body and not ahead of it.
function M.fields(pawn)
    local ai = pawn.Mesh:GetAnimInstance()
    if not (ai and ai:IsValid()) then return nil end
    return string.format("%.0f", ai.GroundSpeedForward or 0), string.format("%.0f", ai.GroundSpeedRight or 0),
        string.format("%.0f", ai.GroundSpeedUp or 0), flagsOf(ai), string.format("%.3f", ai.ClimbLadderSpeed or 0)
end

-- Keep the compact gait sample on the same timeline as its position.
function M.motion(text)
    if type(text)~="string" or #text>72 then return end
    local x,y,z,flags,speed=text:match("^([%d%-]+),([%d%-]+),([%d%-]+),([SCFWDULKXBG%-]+),([%d%.%-]+)$")
    x,y,z,speed=tonumber(x),tonumber(y),tonumber(z),tonumber(speed)
    if not (x and y and z and speed) or math.max(math.abs(x),math.abs(y),math.abs(z))>10000
        or math.abs(speed)>1000 then return end
    return {fwd=x,right=y,up=z,flags=flags,ladder=speed}
end

function M.send(pawn, now)
    local okM, ai0 = pcall(function() return pawn.Mesh:GetAnimInstance() end)
    if okM and ai0 and ai0:IsValid() then
        local ok, err = pcall(sendMontage, ai0)
        if not ok then log("montage-sändfel: %s", tostring(err)) end
    end
    if now - lastSentAt < SEND_EVERY then return end
    local ai = pawn.Mesh:GetAnimInstance()
    if not (ai and ai:IsValid()) then return end
    local s = {
        fwd = ai.GroundSpeedForward or 0, right = ai.GroundSpeedRight or 0, up = ai.GroundSpeedUp or 0,
        flags = flagsOf(ai), ladder = ai.ClimbLadderSpeed or 0,
    }
    local ok,frame=pcall(interact.sample,pawn,ai,now)
    if ok then s.frame=frame
    elseif not M.failed then M.failed=true log("gesture sample: %s",tostring(frame)) end
    local okGear,data,shot=pcall(require("gear").sampleEquipment,pawn)
    if okGear then
        s.equipment=data
        local good,rig=pcall(M.rig,ai,data)
        if good then s.rig=rig end
    elseif not M.equipErr then M.equipErr=true log("equipment pose: %s",tostring(data)) end
    local p = lastSent
    local changed = not p or shot or p.equipment~=s.equipment or p.rig~=s.rig or p.frame~=s.frame or p.flags ~= s.flags or math.abs(p.fwd - s.fwd) > SPEED_STEP
        or math.abs(p.right - s.right) > SPEED_STEP or math.abs(p.up - s.up) > SPEED_STEP
        or math.abs(p.ladder - s.ladder) > .05
    if not changed and now - lastSentAt < KEEPALIVE then return end
    lastSent, lastSentAt = s, now
    net.send("anim", string.format("%.0f", s.fwd), string.format("%.0f", s.right), string.format("%.0f", s.up), s.flags,
        string.format("%.3f", s.ladder),s.frame,s.equipment,s.rig)
end

-- Receiving and playing.
local want         -- latest received state
local cache = {}

-- Animations are played from the frame hook, and LoadAsset there flushes async
-- loading: "Loading is stuck, flush will never finish" took down the host and
-- the guest when the other player's dismantle montage was not loaded yet
-- (2026-12-01, since 0.2.26). The frame only finds what is loaded; the rest is
-- loaded by M.load from the mod loop.
local toLoad = {}   -- path -> cache key

local function find(cacheKey, path)
    local a = cache[cacheKey]
    if a and a:IsValid() then return a end
    a = StaticFindObject(path)
    if a and a:IsValid() then cache[cacheKey] = a return a end
    toLoad[path] = cacheKey
end

local function asset(key) return find(key, ASSETS[key]) end

function M.load()
    for path, cacheKey in pairs(toLoad) do
        toLoad[path] = nil
        local ok, loaded = pcall(LoadAsset, path)
        if ok and loaded and loaded:IsValid() then cache[cacheKey] = loaded
        else log("docka: kunde inte ladda %s", path) end
    end
end

local action        -- montage path waiting to be played on the puppet
local actionAt      -- when it arrived; played as late as the puppet is shown
local stampedAt,animSeq,actionSeq = -100,-1,-1

-- The state that came with the position the puppet is placed at this frame.
-- While these arrive, the separate anim message (sent ahead of the shown
-- body) is only for an older mod on the other side.
function M.stamped(state)
    want, stampedAt = state, os.clock()
end

function M.handle(msg)
    local seq=tonumber(msg[2])
    if msg[1] == "amon" then
        if not seq or seq<=actionSeq then return true end
        actionSeq=seq
        if msg[3] and msg[3]:find("^/Game/") then
            action, actionAt = msg[3], os.clock()
            find(action, action)
            M.load()
        end
        return true
    end
    if msg[1] ~= "anim" then return false end
    if not seq or seq<=animSeq then return true end
    animSeq=seq
    gestures,gestureAt=interact.parse(msg[8]),os.clock()
    equipment=M.unpackEquipment(msg[9])
    if equipment then equipment.rig=M.parseRig(msg[10]) end
    if equipment and equipment.shot and gestureAt>=(M.nextShot or 0) then
        M.pendingShot,M.nextShot=equipment.shot,gestureAt+.035
    end
    if os.clock() - stampedAt < 1 then return true end
    want = {
        fwd = tonumber(msg[3]) or 0, right = tonumber(msg[4]) or 0, up = tonumber(msg[5]) or 0,
        flags = msg[6] or "-", ladder = tonumber(msg[7]) or 0,
    }
    return true
end

local function montage(path) return find(path, path) end

local function has(flag) return want.flags:find(flag, 1, true) ~= nil end

-- The puppet is a second player character (main.lua PP): the game's
-- own anim blueprint runs on it. Its movement component does not tick and only
-- holds the velocity the legs read; the states the blueprint cannot see on a
-- character without input (sprint, crouch, swimming, ladder...) are written
-- over the blueprint's own right after its update (bench 2026-12-06, dockpawn5.lua).
function M.mesh(puppet) return puppet.Mesh end

local ABP_UPDATE = "/Game/Characters/Mannequins/Animations/ABP_Manny_New.ABP_Manny_New_C:BlueprintUpdateAnimation"
-- The ladder control rig consumes both transforms in world space.
-- Transmit them relative to the climber to follow the receiving hull.
function M.ladderPose(body,lib)
    local ai=body.Mesh:GetAnimInstance()
    local base=body:GetTransform()
    local data={}
    for _,tr in ipairs({ai.CurrentLadderTransform,ai.CurrentAttachmentTransform}) do
        local rel=lib:MakeRelativeTransform(tr,base)
        local p,q,s=rel.Translation,rel.Rotation,rel.Scale3D
        for _,n in ipairs({p.X,p.Y,p.Z,q.X,q.Y,q.Z,q.W,s.X,s.Y,s.Z}) do
            data[#data+1]=string.format("%.5f",n)
        end
    end
    local o=body.CurrentLadderOffset
    data[#data+1]=string.format("%.2f,%.2f,%.2f,%.2f,%.2f",body.CurrentLadderHeight,
        body.CurrentLadderSpeed,o.X,o.Y,o.Z)
    return table.concat(data,",")
end
function M.parseLadder(data)
    if type(data)~="string" or #data>384 then return end
    local f={}
    for item in data:gmatch("[^,]+") do
        local n=tonumber(item)
        if not n or n~=n or math.abs(n)>5000 then return end
        f[#f+1]=n
    end
    if #f~=20 and #f~=25 then return end
    local frames={}
    for i=1,11,10 do
        local x,y,z,w=f[i+3],f[i+4],f[i+5],f[i+6]
        local d=math.sqrt(x*x+y*y+z*z+w*w)
        if d<.98 or d>1.02 then return end
        for j=i+7,i+9 do if math.abs(f[j])<.01 or math.abs(f[j])>100 then return end end
        frames[#frames+1]={Translation={X=f[i],Y=f[i+1],Z=f[i+2]},
            Rotation={X=x/d,Y=y/d,Z=z/d,W=w/d},Scale3D={X=f[i+7],Y=f[i+8],Z=f[i+9]}}
    end
    if f[21] then
        frames.height,frames.speed=f[21],f[22]
        frames.offset={X=f[23],Y=f[24],Z=f[25]}
    end
    return frames
end
local pawnAi, override, overrideKey, hooked
local ladderWorld,vehicle,layer,detached,climbAnim
function M.bindLadder(puppet,frames,lib)
    if frames and frames.height then
        puppet.CurrentLadderHeight=frames.height
        puppet.CurrentLadderSpeed=frames.speed
        puppet.CurrentLadderOffset=frames.offset
    elseif ladderWorld then
        puppet.CurrentLadderHeight,puppet.CurrentLadderSpeed=0,0
        puppet.CurrentLadderOffset={X=0,Y=0,Z=0}
    end
    ladderWorld=nil
    if frames then
        local base=puppet:GetTransform()
        ladderWorld={lib:ComposeTransforms(frames[1],base),lib:ComposeTransforms(frames[2],base)}
    end
end
function M.bindDriver(puppet,a)
    if (not vehicle and not a) or (vehicle and vehicle:IsValid() and a and vehicle:GetAddress()==a:GetAddress()) then return end
    if layer then
        pcall(function() puppet.Mesh:UnlinkAnimClassLayers(layer) end)
        pcall(function() puppet.PossessedVehicle=nil end)
        layer=nil
    end
    vehicle=a
    if not a or a:GetClass():GetFName():ToString()~="BP_Forklift_Possesable_C" then return end
    local cls=StaticFindObject("/Game/Characters/Mannequins/Animations/ABP_Manny_ForkLift.ABP_Manny_ForkLift_C")
    if not (cls and cls:IsValid()) then return end
    local ok,err=pcall(function()
        puppet.PossessedVehicle=a
        puppet.Mesh:LinkAnimClassLayers(cls)
        layer=cls
        log("animation: linked remote forklift driver")
    end)
    if not ok then
        pcall(function() puppet.PossessedVehicle=nil end)
        log("driver layer: %s",tostring(err))
    end
end
local function writeEquipment(x)
    if not equipment or not equipmentAddr or x:GetAddress()~=equipmentAddr or os.clock()-gestureAt>1.6 then return end
    x.PoseType=equipment.pose
    x.ADSAmount=equipment.ads
    if gestures then x.Pitch=gestures.pitch end
    if equipment.rig then
        for k,v in pairs(equipment.rig) do x[k]=v end
    end
end
local function afterEquipment(ctx)
    if equipmentAddr then pcall(function() writeEquipment(ctx:get()) end) end
end
local function updateLayer(puppet,ai,enabled)
    local desired=enabled and equipment and os.clock()-gestureAt<1.6 and graph(equipment.scanner) or nil
    if desired~=M.layerName then
        if equipmentClass then puppet.Mesh:UnlinkAnimClassLayers(equipmentClass) end
        equipmentClass,equipmentAddr,M.layerName=nil,nil,desired
        if desired then
            local cls=StaticFindObject(desired)
            if cls and cls:IsValid() then
                puppet.Mesh:LinkAnimClassLayers(cls)
                equipmentClass=cls
            end
        end
    end
    if equipmentClass then
        local instance=ai:GetLinkedAnimLayerInstanceByClass(equipmentClass,true)
        if instance and instance:IsValid() then
            local changed=equipmentAddr~=instance:GetAddress()
            equipmentAddr=instance:GetAddress()
            local aiming=equipment.ads>=.5
            if (changed or M.lastPose~=equipment.pose or M.aiming~=aiming) and os.clock()>=(M.poseLogAt or 0) then
                M.lastPose,M.aiming,M.poseLogAt=equipment.pose,aiming,os.clock()+.2
                log("equipment: remote pose %d ADS %.2f",equipment.pose,equipment.ads)
            end
            writeEquipment(instance)
        end
    end
end
local function writeOverride(ctx)
    if not (pawnAi and override) then return end
    pcall(function()
        local x = ctx:get()
        if x:GetAddress() ~= pawnAi then return end
        if ladderWorld and override.IsUsingLadder then
            x.CurrentLadderTransform=ladderWorld[1]
            x.CurrentAttachmentTransform=ladderWorld[2]
        end
        for k,v in pairs(override) do x[k]=v end
        if override.IsUsingLadder and not M.ladderSeen and x.IsUsingLadder
            and x.IsClimbingLadder==override.IsClimbingLadder then
            M.ladderSeen=true
            log("animation: remote ladder inputs applied")
        end
        if gestures and puppetRef and os.clock()-gestureAt<1.6 then
            local ok,err=pcall(interact.apply,x,puppetRef,gestures)
            if ok and not M.confirmed and (gestures.hands[1] or gestures.hands[2]) then
                M.confirmed=true log("remote hand targets applied")
            end
            if not ok and not M.writeError then M.writeError=true log("gesture override: %s",tostring(err)) end
        end
    end)
end

local function hookPawn()
    if hooked then return end
    hooked = true
    pcall(require("lifetime").hook,graph(false)..":BlueprintUpdateAnimation",afterEquipment,afterEquipment)
    local ok, err = pcall(require("lifetime").hook, ABP_UPDATE, writeOverride, writeOverride)
    if not ok then log("docka: kroken på animationsblueprinten gick inte: %s", tostring(err)) end
end

local SEAT_SLOT = "DefaultSlot"
local seatedPlaying = false

-- Draw and holster montages carry the player's own raise/lower sound and the notifies that
-- move the tool to and from the hand. On the puppet the other player heard the sound as their
-- own (Zanek31 2026-12-07). The sequence inside has no notifies, so the puppet plays that in
-- the montage's slot instead. Path -> { seq, slot } or false.
local quiet = {}
local function quietPlay(m, path)
    local q = quiet[path]
    if q == nil then
        q = false
        pcall(function()
            local hand = false
            local arr = m.Notifies
            for i = 1, #arr do
                local o = arr[i].Notify
                local cls = o and o:IsValid() and o:GetClass():GetFName():ToString() or ""
                if cls:find("ToHand", 1, true) or cls:find("FromHand", 1, true) then hand = true end
            end
            local tr = hand and m.SlotAnimTracks[1]
            local seq = tr and tr.AnimTrack.AnimSegments[1].AnimReference
            if seq and seq:IsValid() then q = { seq = seq, slot = FName(tr.SlotName:ToString()) } end
        end)
        quiet[path] = q
    end
    return q
end

-- Every frame with the puppet character. vel is its shown movement in its own
-- frame (cm/s), delay how far behind the other player it is shown.
-- The rig uses a real attachment parent which a remote body may lack.
-- If the animated pelvis leaves the capsule, keep climbing in place
-- with the game's traversal sequence until the player steps off.
function M.guardClimb(puppet,climbing,frames)
    if not climbing then
        detached=nil
        if climbAnim then
            local ai=puppet.Mesh:GetAnimInstance()
            pcall(function() ai:Montage_Stop(.12,climbAnim) end)
            climbAnim=nil
        end
        return false
    end
    local mesh=puppet.Mesh
    if detached=="waiting" and frames then
        -- A missing first sample should not disable the rig for a whole climb.
        if climbAnim then
            local ai=mesh:GetAnimInstance()
            pcall(function() ai:Montage_Stop(.12,climbAnim) end)
            climbAnim=nil
        end
        detached=nil
    elseif not frames and not detached then
        detached="waiting"
    end
    if not detached and mesh:DoesSocketExist(FName("pelvis")) then
        local l,p=puppet:K2_GetActorLocation(),mesh:GetSocketLocation(FName("pelvis"))
        local d=(p.X-l.X)^2+(p.Y-l.Y)^2+(p.Z-l.Z)^2
        if d>75^2 then
            detached=true
            log("ladder: pelvis %.1f cm from capsule, using traversal animation",math.sqrt(d))
        end
    end
    if detached then
        local clip=asset("climb")
        if clip then
            local ai=mesh:GetAnimInstance()
            if not climbAnim then
                climbAnim=ai:PlaySlotAnimationAsDynamicMontage(clip,FName(SEAT_SLOT),.12,.12,1,100000,-1,0)
            end
            if climbAnim and climbAnim:IsValid() then
                local rate=frames and frames.speed
                if rate then ai:Montage_SetPlayRate(climbAnim,math.max(-2,math.min(2,rate/100))) end
            end
        end
    end
    return not not detached
end
function M.applyPawn(puppet, vel, delay, climbing)
    local ai = puppet.Mesh:GetAnimInstance()
    if not (ai and ai:IsValid()) then return end
    hookPawn()
    pawnAi,puppetRef=ai:GetAddress(),puppet
    if equipment or equipmentClass then
        local ok,err=pcall(updateLayer,puppet,ai,not vehicle and not climbing and not M.seated())
        if not ok and not M.layerError then M.layerError=true log("equipment layer: %s",tostring(err)) end
    end
    if M.pendingShot then
        local shot=M.pendingShot
        M.pendingShot=nil
        if os.clock()-gestureAt<.25 then
            local ok,err=pcall(interact.fire,fx,puppet,shot)
            if not ok and not M.fireErr then M.fireErr=true log("tracer error: %s",tostring(err)) end
            if ok and fx.trace and not M.traced then M.traced=true log("equipment: remote tracer active") end
        end
    end
    if fx.trace then pcall(interact.advance,fx) end
    if action and os.clock() - actionAt >= (delay or 0) then
        local m = montage(action)
        if m then
            local q = quietPlay(m, action)
            if q and q.seq:IsValid() then
                ai:PlaySlotAnimationAsDynamicMontage(q.seq, q.slot, 0.2, 0.2, 1.0, 1, -1.0, 0.0)
            else
                ai:Montage_Play(m, 1.0, 0, 0.0, true)
            end
            log("docka: %s%s", action:match("([^/.]+)$"), q and " (utan notiser)" or "")
        end
        action = nil
    end
    local v = vel or want or { fwd = 0, right = 0, up = 0 }
    local f, r = puppet:GetActorForwardVector(), puppet:GetActorRightVector()
    local world = { X = f.X * v.fwd + r.X * v.right, Y = f.Y * v.fwd + r.Y * v.right, Z = v.up }
    local cm = puppet.CharacterMovement
    cm.Velocity = world
    cm.Acceleration = world
    puppet.RootComponent.ComponentVelocity = world
    if not want and vehicle then want={flags="-",ladder=0,fwd=0,right=0,up=0} end
    if not want then override, overrideKey = nil, nil return end
    local seated = (vehicle~=nil or M.seated()) and layer==nil
    -- This runs every frame, so the table is only built when the states change:
    -- rebuilding it was seven string searches and a new table each frame.
    local key = tostring(climbing) .. want.flags .. "|" .. (want.ladder or 0) .. "|" .. (seated and "1" or "0")
    if key ~= overrideKey then
        local using=has("U")
        local moving=has("K")
        local legacy=(climbing or has("L")) and not (using or moving)
        overrideKey = key
        override = {
            Sprinting = has("S"), IsCrouching = has("C"), IsFalling = has("F"), IsSwimming = has("W"),
            IsDiving = has("D"), IsClimbingLadder = moving or legacy or false, IsUsingLadder = using or legacy or false, ClimbLadderSpeed = want.ladder,
            IsAlive = not has("X"), CraftWeight = has("B") and 1 or 0,
        }
    end
    if seated ~= seatedPlaying then
        seatedPlaying = seated
        if seated then
            local a = asset("seated")
            if a then pcall(function() ai:PlaySlotAnimationAsDynamicMontage(a, FName(SEAT_SLOT), 0.2, 0.2, 1.0, 100000, -1.0, 0.0) end)
            else seatedPlaying = false end
        else
            pcall(function() ai:StopSlotAnimation(0.2, FName(SEAT_SLOT)) end)
        end
    end
end

function M.effects(p)
    local current=gestures and os.clock()-gestureAt<1.6 and gestures or nil
    if current or fx.c then
        local before=fx.name
        interact.show(fx,p,current)
        if before~=fx.name then log("visual effect %s",fx.name or "stopped") end
    end
end

function M.resetPawn()
    if fx.trace then pcall(interact.stopTrace,fx) end
    equipmentClass,equipmentAddr,M.layerName,equipment,M.pendingShot,M.nextShot=nil,nil,nil,nil,nil,nil
    interact.clear(fx)
    M.ladderSeen=nil
    ladderWorld,vehicle,layer,detached,climbAnim=nil,nil,nil,nil,nil
    stampedAt,animSeq,actionSeq=-100,-1,-1
    gestures,puppetRef,want=nil,nil,nil
    pawnAi, override, overrideKey, seatedPlaying, action = nil, nil, nil, false, nil
end

return M
end
local default = create()
default.create = create
return default

