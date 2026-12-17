-- GPL-3.0. Body capture and revival adapted from Bemno death.lua, 2026-12-17.
-- Respawn in the live world only on a deliberate F6 press while dead.
local M={}
local boat=require("boat")
local props=require("props")
local valid=require("alive").of
local log,localPC,alive,aliveFor,requested,previous,deadSince,lastSample
local points={}
local SURV="/Script/Voyage.VoyageSurvivalComponent"
local WBL="/Script/UMG.Default__WidgetBlueprintLibrary"
local A={Oxygen=4,Radiation=5,Fever=6,Hypothermia=7,Health=8,Stamina=9,Nutrition=2,Hydration=3}
local ELECTRICITY,RESPAWN_SHARE=0,.10
local function vec(v) return {X=v.X,Y=v.Y,Z=v.Z} end
local function survival(p)
    local s = p:GetComponentByClass(StaticFindObject(SURV))
    if s and s:IsValid() then return s end
end

local function letGo(p, when)
    local ok, res = pcall(function()
        local g = p:GetComponentByClass(StaticFindObject("/Script/Voyage.PhysicsGrabComponent"))
        if not (g and g:IsValid() and g:IsGrabbing()) then return nil end
        return g:GrabRelease()
    end)
    if ok and res ~= nil then log("död: släppte det som hölls (%s): %s", when, tostring(res)) end
end

local function capture(p)
    local cap, mesh = p.CapsuleComponent, p.Mesh
    local s = {
        capEnabled = cap:GetCollisionEnabled(),
        capProfile = cap:GetCollisionProfileName():ToString(),
        capResp = {},
        meshProfile = mesh:GetCollisionProfileName():ToString(),
        meshLoc = vec(mesh.RelativeLocation),
    }
    local r = mesh.RelativeRotation
    s.meshRot = Rot(RotP(r), r.Yaw, r.Roll)
    for ch = 0, 31 do s.capResp[ch] = cap:GetCollisionResponseToChannel(ch) end
    pcall(function()
        local cyl = p.CollisionCylinderPhysical
        local c = { enabled = cyl:GetCollisionEnabled(), profile = cyl:GetCollisionProfileName():ToString(), resp = {} }
        for ch = 0, 31 do c.resp[ch] = cyl:GetCollisionResponseToChannel(ch) end
        s.cyl = c
    end)
    pcall(function() s.postEnabled = p.PlayerPostProcess.bEnabled end)
    return s
end

local function step(label, fn)
    local ok, err = pcall(fn)
    if not ok then log("död: %s misslyckades: %s", label, tostring(err)) end
end

local function setAttr(s, t, fn)
    local o = {}
    if not (s:HasAttribute(t) and s:GetAttributeMaxValue(t, o)) then return end
    local mx = o.OutValue
    local mn = (function() local m = {} s:GetAttributeMinValue(t, m) return m.OutValue end)()
    local cur = (function() local c = {} s:GetAttributeValue(t, c) return c.OutValue end)()
    local v = fn(cur, mn, mx)
    if v then s:SetAttributeValue(t, v, true) end
end

local function revive(p)
    local s = survival(p)
    if s then
        step("bIsDead", function() s.bIsDead = false end)
        step("värden", function()
            local full = function(_, _, mx) return mx end
            local none = function(_, mn) return mn end
            setAttr(s, A.Health, function(_, mn, mx) return mn + (mx - mn) * RESPAWN_SHARE end)
            setAttr(s, A.Oxygen, full)
            setAttr(s, A.Stamina, full)
            setAttr(s, A.Radiation, none)
            setAttr(s, A.Fever, none)
            setAttr(s, A.Hypothermia, none)
            local atLeast = function(cur, mn, mx) local f = mn + (mx - mn) * 0.25 if cur < f then return f end end
            setAttr(s, A.Nutrition, atLeast)
            setAttr(s, A.Hydration, atLeast)
        end)
    end
    step("batteri", function()
        local pm = p.PlayerModuleComponent
        local want = pm:GetMaxResourceAmount(ELECTRICITY) * RESPAWN_SHARE
        local cur = pm:GetResourceAmount(ELECTRICITY)
        if cur < want and pm:AddResource(ELECTRICITY, want - cur) <= 0 then
            pm:ForceAddResource(ELECTRICITY, want - cur)
        end
        log("död: batteri %.0f -> %.0f, modulläge %s", cur, pm:GetResourceAmount(ELECTRICITY), tostring(pm.ModuleState))
    end)
    -- Death adds warnings (red pulsing screen edge) that the revive leaves;
    -- the game adds them again if they still apply.
    step("varningar", function()
        for w = 1, 5 do
            if p:HasCharacterWarning(w) then p:RemoveCharacterWarning(w) end
        end
    end)
    -- The game's own undo: death runs SetRagdoll(true), which also changes the
    -- second collision cylinder ladders use, and plays the Audio_Death_Filter
    -- timeline, a low-pass that leaves footsteps, monsters and tools silent.
    step("ragdoll", function() p:SetRagdoll(false) end)
    step("vid liv", function() p:OnAliveChangedDelegate_Event(p, true) end)
    step("ljudfilter", function()
        p.Audio_Death_Filter:Stop()
        p.Audio_Death_Filter:SetPlaybackPosition(0, true, true)
        p.Audio_DeathFilter_Type:SetFilterCutoffFrequency(20000)
    end)
    local b = alive
    if not b then log("död: inget sparat kroppsläge") return end
    local cap, mesh = p.CapsuleComponent, p.Mesh
    step("fysik", function() mesh:SetSimulatePhysics(false) end)
    step("fäst", function() mesh:K2_AttachToComponent(p.MeshSmoother, FName("None"), 0, 0, 0, true) end)
    step("meshplats", function() mesh:K2_SetRelativeLocationAndRotation(b.meshLoc, b.meshRot, false, {}, false) end)
    step("meshprofil", function() mesh:SetCollisionProfileName(FName(b.meshProfile), true) end)
    step("kapselprofil", function() cap:SetCollisionProfileName(FName(b.capProfile), true) end)
    step("kapsel", function() cap:SetCollisionEnabled(b.capEnabled) end)
    step("kapselsvar", function() for ch = 0, 31 do cap:SetCollisionResponseToChannel(ch, b.capResp[ch]) end end)
    -- Ladders use the second cylinder; after a death it stayed as the ragdoll
    -- left it and ladders no longer worked.
    if b.cyl then
        local cyl = p.CollisionCylinderPhysical
        step("cylinderprofil", function() cyl:SetCollisionProfileName(FName(b.cyl.profile), true) end)
        step("cylinder", function() cyl:SetCollisionEnabled(b.cyl.enabled) end)
        step("cylindersvar", function() for ch = 0, 31 do cyl:SetCollisionResponseToChannel(ch, b.cyl.resp[ch]) end end)
    end
    -- Death turns on the damage glitch post process (the red around the
    -- screen); a living player has it off.
    if b.postEnabled ~= nil then step("efterbehandling", function() p.PlayerPostProcess.bEnabled = b.postEnabled end) end
    -- Death turns off the character's own tick, where ladder climbing runs.
    step("tick", function() p:SetActorTickEnabled(true) end)
    step("rörelse", function() p.CharacterMovement:Activate(false) p.CharacterMovement:SetMovementMode(1, 0) end)
    local pc = localPC()
    step("kamera", function()
        local r = pc:GetControlRotation()
        pc:SetControlRotation(Rot(0, r.Yaw, 0))
    end)
    step("mus", function() pc.bShowMouseCursor = false end)
    step("styrning", function() StaticFindObject(WBL):SetInputMode_GameOnly(pc, false) end)
end


local function deathScreen()
    for _,w in ipairs(FindAllOf("BP_VoyageDeathHud_C") or {}) do
        if valid(w) and not w:GetFullName():find("Default__") and w.LoadGame:IsVisible() then return w end
    end
end
local function mathlib() return StaticFindObject("/Script/Engine.Default__KismetMathLibrary") end
function M.resolve(point)
    if not point.key then return point.location end
    local b=boat.list()[point.key]
    if not valid(b) then return end
    local l=b:K2_GetActorLocation()
    if math.abs(l.X)<100 and math.abs(l.Y)<100 then return end
    return mathlib():TransformLocation(b:GetTransform(),point.location)
end
local function remember(p,t)
    if t-lastSample<1 or p.CharacterMovement.MovementMode~=1 then return end
    lastSample=t
    local b=boat.under(p)
    local l=p:K2_GetActorLocation()
    if math.abs(l.X)<100 and math.abs(l.Y)<100 then return end
    local entry={location=vec(l)}
    if b then
        entry.key=boat.keyOf(b)
        if not entry.key or not boat.list()[entry.key] then return end
        entry.location=vec(mathlib():InverseTransformLocation(b:GetTransform(),l))
    end
    local last=points[1]
    if last and last.key==entry.key then
        local a,c=last.location,entry.location
        if (a.X-c.X)^2+(a.Y-c.Y)^2+(a.Z-c.Z)^2<150^2 then return end
    end
    table.insert(points,1,entry)
    points[13]=nil
    if not last then log("recovery: recorded grounded %s position",b and "deck" or "land") end
end
-- Trace only at a position previously occupied while walking. A streamed
-- deck is located afresh on its current hull, never at the old coordinates.
function M.safe(p,v)
    if not v then return end
    local ksl=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    local h=p.CapsuleComponent:GetScaledCapsuleHalfHeight()
    local radius=p.CapsuleComponent:GetScaledCapsuleRadius()
    if not h or h<30 or not radius or radius<10 then return end
    local color={R=0,G=0,B=0,A=0}
    local hit={}
    if not ksl:LineTraceSingle(p,v,{X=v.X,Y=v.Y,Z=v.Z-h-40},0,false,{p},0,hit,true,color,color,0) then return end
    hit=hit.OutHit or hit
    if not hit.ImpactPoint or not hit.ImpactNormal or hit.ImpactNormal.Z<.70 then return end
    local loc={X=v.X,Y=v.Y,Z=hit.ImpactPoint.Z+h+6}
    if math.abs(loc.Z-v.Z)>45 then return end
    if ksl:CapsuleTraceSingle(p,loc,{X=v.X,Y=v.Y,Z=loc.Z+1},radius,h,0,false,{p},0,{},true,color,color,0) then return end
    return loc
end
function M.init(logger,pc)
    log,localPC=logger,pc
    points,lastSample,deadSince,previous,alive,aliveFor,requested={},-100,nil,nil,nil,nil,nil
    M.dead=false
    if Key and Key.F6 then require("lifetime").key(Key.F6,function() if M.dead then requested=true end end) end
end
function M.tick()
    local p=localPC().Pawn
    if not valid(p) or not p:IsA(StaticFindObject("/Script/Engine.Character")) then return end
    local s=survival(p)
    if not s then return end
    local t,addr=os.clock(),p:GetAddress()
    if not s:IsDead() then
        if M.dead or (previous and previous~=addr) then
            props.respawning()
            log("recovery: live character, preserving world")
        end
        previous=addr
        M.dead,boat.respawning,requested,deadSince=false,false,false,nil
        if aliveFor~=addr and p.CharacterMovement.MovementMode==1 and p.CapsuleComponent:GetCollisionEnabled()~=0 then
            alive=capture(p)
            aliveFor=addr
        end
        if aliveFor==addr then remember(p,t) end
        return
    end
    if not M.dead then
        M.dead,boat.respawning,deadSince=true,true,t
        props.respawning()
        letGo(p,"death")
        log("recovery: death, F6 to revive in this world")
    end
    if not requested or t-deadSince<1 then return end
    requested=false
    if not alive or aliveFor~=addr then log("recovery: no living capsule recorded") return end
    local hud=deathScreen()
    if not hud then log("recovery: wait for death screen") return end
    for _,point in ipairs(points) do
        local dest=M.safe(p,M.resolve(point))
        if dest and p:K2_TeleportTo(dest,Rot(0,p:K2_GetActorRotation().Yaw,0)) then
            props.respawning()
            revive(p)
            if not s:IsDead() then
                hud:RequestOverlayRemoval()
                letGo(p,"revival")
                log("recovery: revived on checked ground without reloading")
            end
            return
        end
    end
    log("recovery: no safe loaded floor, left death screen intact")
end
return M
