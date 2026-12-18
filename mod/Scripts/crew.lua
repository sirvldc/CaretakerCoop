-- GPL-3.0. Character setup adapted from Bemno's Caretakers Multiplayer.
local U=require("UEHelpers")
local boat=require("boat")
local net=require("bridge")
local anim=require("anim")
local gear=require("gear")
local vehicles=require("vehicles")
local hud=require("hud")
local M={peers={}}
local pc,log,mine,boxes,body,lastPoseSent,passenger
local function valid(a) return a and a:IsValid() end
local function spawn()
    local body=pc().Pawn
    local cls=StaticFindObject("/Game/Blueprints/BP_FirstPersonCharacter_New.BP_FirstPersonCharacter_New_C")
    if not valid(body) or not valid(cls) then return end
    local l=body:K2_GetActorLocation()
    local a=body:GetWorld():SpawnActor(cls,{X=l.X,Y=l.Y,Z=l.Z+400},Rot(0,0,0))
    if not valid(a) then return end
    for _,component in ipairs({"Voyage.VoyagePersistentActorComponent","Engine.WorldPartitionStreamingSourceComponent",
           "AIModule.AIPerceptionStimuliSourceComponent","Engine.PostProcessComponent"}) do
        pcall(function()
            local c=a:GetComponentByClass(StaticFindObject("/Script/"..component))
            if valid(c) then c:K2_DestroyComponent(c) end
        end)
    end
    a.bCanBeDamaged=false
    pcall(function() a.SurvivalComponent:SetComponentTickEnabled(false) end)
    a.CharacterMovement:SetComponentTickEnabled(false)
    a.CharacterMovement:SetMovementMode(1,0)
    a.RootComponent:SetCollisionResponseToAllChannels(0)
    -- Only the capsule blocks pawns and physics bodies. Ignore vehicles,
    -- world geometry and gameplay triggers while interpolating a passenger.
    a.RootComponent:SetCollisionEnabled(3)
    a.RootComponent:SetCollisionResponseToChannel(2,2)
    a.RootComponent:SetCollisionResponseToChannel(5,2)
    a.RootComponent:SetGenerateOverlapEvents(false)
    a.Mesh:SetCollisionEnabled(0)
    -- Only the root represents the peer. The extra climbing cylinder can
    -- otherwise push against a hull even when the mesh ignores it.
    pcall(function() a.CollisionCylinderPhysical:SetCollisionEnabled(0) end)
    pcall(function() a.Mesh:SetOwnerNoSee(false) a.Mesh:SetOnlyOwnerSee(false) end)
    return a
end
function M.init(slot,printer,controller,containers,console)
    mine,log,pc,boxes=slot,printer,controller,containers
    anim.init(net,log)
    gear.init(net,log,pc,os.clock)
    gear.body=function() return valid(body) and body or pc().Pawn end
    hud.init(log,pc)
    M.name=net.nickname or ("Caretaker "..slot)
    M.peers={}
    body,lastPoseSent,M.paused,passenger=nil,nil,false,nil
    for i=1,4 do
        if i~=mine then
            local p={id=i,anim=anim.create(),inv=require("peerinv").create(),history={}}
            p.anim.init(net,log)
            p.gear=gear.create()
            p.gear.init(net,log,pc,os.clock,function()return p.actor end)
            p.name="Caretaker "..i
            p.inv.init({send=function(kind,...) return net.to(i,kind,...) end},
              log,pc,os.clock,boxes,console,function() return p.actor end)
            p.inv.setName("Caretaker "..i)
            M.peers[i]=p
        end
    end
    boxes.skip=function(a)
        for _,p in pairs(M.peers) do if p.inv.isPuppetBox(a) then return true end end
        return false
    end
end
function M.primary()
    if M.peers[1] and valid(M.peers[1].actor) then return M.peers[1].actor end
    for _,p in pairs(M.peers) do if valid(p.actor) then return p.actor end end
end
function M.nearest(location,excluded)
    local best,distance
    for id,p in pairs(M.peers) do
        if valid(p.actor) and not (excluded and excluded[id]) then
            local l=p.actor:K2_GetActorLocation()
            local d=(l.X-location.X)^2+(l.Y-location.Y)^2+(l.Z-location.Z)^2
            if not distance or d<distance then best,distance=id,d end
        end
    end
    return best,distance and math.sqrt(distance)
end
local function remove(p)
    p.inv.reset()
    p.beam,p.aim,p.beamError,p.lit=nil,nil,nil,nil
    if valid(p.actor) then p.anim.bindDriver(p.actor,nil) end
    p.riding,p.visibilityAt=nil,nil
    p.anim.resetPawn()
    p.gear.reset()
    hud.remove(p)
    p.pending,p.rtt,p.jitter,p.rate,p.updates,p.lastPing=nil,nil,nil,nil,nil,nil
    p.name="Caretaker "..p.id
    if valid(p.actor) then p.actor:K2_DestroyActor() end
    p.actor,p.history,p.last=nil,{},nil
    p.shown,p.offset,p.stamp,p.playhead,p.paused,p.ladder,p.drawn=nil,nil,nil,nil,nil,nil,nil
end
function M.receive(id,m)
    local p=M.peers[id]
    if not p then return true end
    if m[1]=="left" then remove(p) return true end
    if m[1]=="ping" or m[1]=="pong" then
        local name=m[4]
        if name and #name<=16 and name:match("^[%w_ %-]+$") and name~=p.name then
            p.name=name
            p.inv.setName(name)
        end
        local token=m[3]
        if m[1]=="ping" and token and #token<=16 and token:match("^%d+$") then
            net.to(id,"pong",token,M.name)
        elseif m[1]=="pong" and p.pending and token==p.pending then
            local sample=math.floor(1000*(os.clock()-p.lastPing)+0.5)
            p.pending=nil
            p.jitter=math.floor((p.jitter or 0)*.75+.25*math.abs(sample-(p.rtt or sample))+.5)
            p.rtt,p.reply=sample,os.clock()
        end
        return true
    end
    if p.gear.handle(m) then return true end
    if m[1]=="pos" then
        local t=os.clock()
        local h=p.history
        local q={x=tonumber(m[3]),y=tonumber(m[4]),z=tonumber(m[5]),yaw=tonumber(m[6]),
                 t=t,seq=tonumber(m[2]),deck=m[7]}
        if not (q.x and q.y and q.z and q.yaw and q.seq) then return true end
        if h[#h] and h[#h].seq>=q.seq then return true end
        for _,n in ipairs({q.x,q.y,q.z,q.yaw}) do if n~=n or math.abs(n)>1e8 then return true end end
        local stamp=tonumber(m[8])
        local flags=m[9] or ""
        local pitch=tonumber(m[10]) or 0
        local turn=tonumber(m[11]) or 0
        q.turn=(turn==turn and math.abs(turn)<=180) and turn or 0
        q.aim=flags:find("T",1,true) and pitch==pitch and math.abs(pitch)<=90 and pitch or nil
        q.motion=anim.motion(m[12])
        q.water=flags:find("W",1,true)~=nil
        q.ladder=flags:find("L",1,true)~=nil
        if q.ladder then q.frames=anim.parseLadder(m[13]) end
        q.paused=flags:find("P",1,true)~=nil
        if stamp and stamp>=0 and stamp<1e8 then
            local offset=t-stamp
            if not p.stamp or stamp<p.stamp or stamp-p.stamp>1 or math.abs(offset-p.offset)>1 then
                p.offset,p.shown,p.playhead,p.climb=offset,nil,nil,nil
                h={} p.history=h
            end
            p.offset=math.min(offset,p.offset+.0001)
            p.stamp=stamp
            q.t=stamp
        end
        if p.paused~=q.paused and (q.paused or p.paused) then
            log("seat %d menu %s",id,q.paused and "open" or "closed")
        end
        p.paused=q.paused
        p.last=t
        p.updates=(p.updates or 0)+1
        h[#h+1]=q
        if #h>14 then table.remove(h,1) end
        return true
    end
    return p.anim.handle(m) or p.inv.handle(m)
end
function M.sample(h,t)
    while #h>2 and h[2].t<=t do table.remove(h,1) end
    local a,b=h[1],h[2]
    if not b then return a end
    if a.deck~=b.deck or b.t-a.t>0.5 or math.abs(b.x-a.x)+math.abs(b.y-a.y)+math.abs(b.z-a.z)>2000 then
        return t>=b.t and b or a
    end
    local f=math.max(0,math.min(1,(t-a.t)/math.max(.001,b.t-a.t)))
    -- Aim and the interpolated body must come from the same clock.
    local at=f>=1 and b or a
    local aim,turn=at.aim,at.turn or 0
    if a.aim and b.aim then
        aim=a.aim+(b.aim-a.aim)*f
        turn=(a.turn or 0)+(((b.turn or 0)-(a.turn or 0)+180)%360-180)*f
    end
    local motion=at.motion
    if a.motion and b.motion and not a.paused then
        local u,v=a.motion,b.motion
        motion={fwd=u.fwd+(v.fwd-u.fwd)*f,right=u.right+(v.right-u.right)*f,
            up=u.up+(v.up-u.up)*f,flags=at.motion.flags,ladder=at.motion.ladder}
    end
    return {motion=motion,aim=aim,turn=turn,x=a.x+(b.x-a.x)*f,y=a.y+(b.y-a.y)*f,z=a.z+(b.z-a.z)*f,
        yaw=a.yaw+((b.yaw-a.yaw+180)%360-180)*f,deck=a.deck,
        water=at.water,ladder=at.ladder,frames=at.frames,paused=at.paused}
end
function M.smooth(p,q,t)
    local prev=p.shown
    local dt=t-(p.drawn or t)
    p.drawn=t
    local out={x=q.x,y=q.y,z=q.z,yaw=q.yaw,deck=q.deck}
    if prev and prev.deck==q.deck and dt>=0 and dt<.25 and
        (q.x-prev.x)^2+(q.y-prev.y)^2+(q.z-prev.z)^2<400^2 then
        local blend=1-math.exp(-dt/.026)
        out.x=prev.x+(q.x-prev.x)*blend
        out.y=prev.y+(q.y-prev.y)*blend
        local vertical=q.water and not q.ladder and math.abs(q.z-prev.z)<60 and .085 or .026
        out.z=prev.z+(q.z-prev.z)*(1-math.exp(-dt/vertical))
        out.yaw=prev.yaw+((q.yaw-prev.yaw+180)%360-180)*blend
    end
    p.shown=out
    return out
end
-- A real, non-shadowing spot light per remote helmet. A peer can only
-- toggle its own beam and supply an aim angle, never arbitrary light settings.
function M.light(p,loc,yaw)
    local c=p.beam
    if p.aim==nil then
        if valid(c) then c:SetVisibility(false,false) end
        p.lit=false
        return
    end
    if not valid(c) then
        local cls=StaticFindObject("/Script/Engine.SpotLightComponent")
        if not valid(cls) then return end
        c=p.actor:AddComponentByClass(cls,true,{Translation=loc,Rotation={X=0,Y=0,Z=0,W=1},
            Scale3D={X=1,Y=1,Z=1}},false)
        if not valid(c) then return end
        p.beam=c
        p.lit=false
        c:SetHiddenInGame(false,false)
        c:SetCastShadows(false)
        c:SetAttenuationRadius(2400)
        c:SetInnerConeAngle(13)
        c:SetOuterConeAngle(28)
        c:SetIntensity(6000)
    end
    local angle=math.rad(yaw)
    local origin={X=loc.X+25*math.cos(angle),Y=loc.Y+25*math.sin(angle),Z=loc.Z+65}
    c:K2_SetWorldLocationAndRotation(origin,Rot(p.aim,yaw+(p.lookYaw or 0),0),false,{},true)
    if c.bHiddenInGame then c:SetHiddenInGame(false,false) end
    if p.lit and not c:IsVisible() then
        c:SetVisibility(true,false)
    elseif not p.lit then
        c:SetVisibility(true,false)
        p.lit=true
        log("torch: seat %d visible=%s intensity=%.0f",p.id,tostring(c:IsVisible()),c.Intensity)
    end
end
-- Hold the latest usable pose across short gaps in the sender's ladder
-- flags. Do not edit the interpolation history or hold a seat transition.
function M.climbSample(p,q,t,riding)
    local last=p.climb
    if riding or q.paused or q.water then
        p.climb=nil
        return q
    end
    if last and (t-last.t>.28 or q.deck~=last.deck
        or (q.x-last.x)^2+(q.y-last.y)^2+(q.z-last.z)^2>120^2) then
        p.climb=nil
        last=nil
    end
    if q.ladder and q.frames then
        p.climb={t=t,frames=q.frames,motion=q.motion,x=q.x,y=q.y,z=q.z,deck=q.deck}
    elseif last then
        local out={}
        for k,v in pairs(q) do out[k]=v end
        out.ladder,out.frames,out.motion=true,last.frames,last.motion
        return out
    end
    return q
end
local function place(p,t)
    local delay=math.min(.112,.052+(p.jitter or 0)*.00075)
    p.playhead=math.max(p.playhead or -math.huge,t-(p.offset or 0)-delay)
    local q=M.sample(p.history,p.playhead)
    local driver=vehicles.driver(p.id)
    q=M.climbSample(p,q,t,driver~=nil)
    local shown=M.smooth(p,q,t)
    local loc,rot={X=shown.x,Y=shown.y,Z=shown.z},Rot(0,shown.yaw,0)
    if driver and valid(driver.CharacterLocation) then
        loc=driver.CharacterLocation:K2_GetComponentLocation()
        rot=driver.CharacterLocation:K2_GetComponentRotation()
    elseif q.deck and q.deck~="" then
        local a=boat.find(q.deck)
        if not valid(a) then return end
        local mathlib=U.GetKismetMathLibrary()
        loc=mathlib:TransformLocation(a:GetTransform(),loc)
        rot=mathlib:ComposeRotators(rot,a:K2_GetActorRotation())
    end
    local riding=driver~=nil
    if q.ladder or riding then
        -- A collision-adjusted teleport can place the remote capsule
        -- inside the hull, away from the rung or seat.
        p.actor:K2_SetActorLocationAndRotation(loc,rot,false,{},true)
    else boat.moveActor(p.actor,loc,rot) end
    p.anim.bindLadder(p.actor,q.frames,U.GetKismetMathLibrary())
    p.aim,p.lookYaw=q.aim,q.turn
    if p.aim or p.lit then
        local ok,err=pcall(M.light,p,loc,rot.Yaw)
        if not ok and not p.beamError then log("torch error %s",tostring(err)) p.beamError=true end
    end
    if p.ladder~=q.ladder or p.riding~=riding or t-(p.visibilityAt or -100)>(q.ladder and .1 or 1) then
        p.visibilityAt=t
        p.actor:SetActorHiddenInGame(false)
        p.actor.Mesh:SetVisibility(true,false)
        p.actor.Mesh:SetHiddenInGame(false,false)
        p.actor.Mesh:SetOnlyOwnerSee(false)
        p.actor.Mesh:SetOwnerNoSee(false)
        if p.ladder~=q.ladder or p.riding~=riding then
            if q.ladder or p.ladder then log("seat %d ladder %s",p.id,tostring(q.ladder)) end
            p.ladder,p.riding=q.ladder,riding
            p.actor.RootComponent:SetCollisionEnabled((q.ladder or riding) and 1 or 3)
            if q.ladder then log("seat %d ladder transforms=%s",p.id,tostring(q.frames~=nil)) end
        end
    end
    local fallback=p.anim.guardClimb(p.actor,q.ladder and not riding,q.frames)
    if q.motion then
        local state=q.motion
        if q.paused then
            state={fwd=0,right=0,up=0,flags=state.flags:gsub("S",""),ladder=0}
        end
        -- Older senders lack the two rig anchors. Keep a visible body
        -- on the ladder instead of solving IK against the world origin.
        if fallback or riding then
            state={fwd=0,right=0,up=0,flags="-",ladder=0}
        end
        p.anim.stamped(state)
    end
    p.anim.applyPawn(p.actor,q.paused and {fwd=0,right=0,up=0} or nil,delay,q.ladder and not fallback and not riding)
    if q.ladder and t>=(p.climbLog or 0) then
        p.climbLog=t+.5
        log("ladder seat %d visible=%s fallback=%s frames=%s",p.id,tostring(p.actor.Mesh:IsVisible()),tostring(fallback),tostring(q.frames~=nil))
    end
end
-- Unreal stops based movement during Escape while the host still sails.
-- Apply the saved deck offset to the actual pawn, never the menu camera,
-- a possessed vehicle or a replacement body after death.
function M.followPaused()
    local s=lastPoseSent
    if not M.paused or not passenger or not s or s[5]=="" then return end
    local pawn=pc().Pawn
    if not valid(pawn) or pawn:GetAddress()~=passenger or boat.respawning then passenger=nil return end
    local b=boat.find(s[5])
    if not valid(b) then return end
    local dest=U.GetKismetMathLibrary():TransformLocation(b:GetTransform(),
        {X=tonumber(s[1]),Y=tonumber(s[2]),Z=tonumber(s[3])})
    local at=pawn:K2_GetActorLocation()
    local d=(at.X-dest.X)^2+(at.Y-dest.Y)^2+(at.Z-dest.Z)^2
    if d>3000^2 then passenger=nil return end
    if d>.25 then
        pawn:K2_SetActorLocation(dest,false,{},true)
        local pos=pawn:K2_GetActorLocation()
        local err=math.sqrt((pos.X-dest.X)^2+(pos.Y-dest.Y)^2+(pos.Z-dest.Z)^2)
        M.carried=(M.carried or 0)+math.sqrt(d)
        M.deckError=math.max(M.deckError or 0,err)
    end
end
function M.frame()
    if M.paused then M.followPaused() end
    local t=boat.frameNow()
    for _,p in pairs(M.peers) do
        if p.last and valid(p.actor) then place(p,t) end
    end
    hud.tick(t,M.peers)
end
local function send()
    local controller=pc()
    local a=controller.Pawn
    local okPause,paused=pcall(function() return U.GetGameplayStatics():IsGamePaused(controller) end)
    local t=os.clock()
    if okPause and paused then
        if not M.paused then
            M.carried,M.deckError=0,0
            log("menu open, holding last pose")
            if passenger and lastPoseSent then
                local b=boat.find(lastPoseSent[5])
                if valid(b) then
                    local l,r=b:K2_GetActorLocation(),b:K2_GetActorRotation()
                    log("menu deck %s %.1f %.1f %.1f %.2f %.2f %.2f",lastPoseSent[5],l.X,l.Y,l.Z,RotP(r),r.Yaw,r.Roll)
                end
            end
        end
        M.paused=true
        M.resumeAt=t+.15
    elseif M.paused and t>=M.resumeAt then
        M.paused=false
        log("menu closed, resuming movement, deck motion %.1f cm, error %.1f cm",M.carried or 0,M.deckError or 0)
    end
    if M.paused then
        M.followPaused()
        local s=lastPoseSent
        if s then net.send("pos",s[1],s[2],s[3],s[4],s[5],string.format("%.3f",t),s[6].."P",s[7],s[8],s[9],s[10]) end
        return
    end
    if not valid(a) then return end
    if a:IsA(StaticFindObject("/Script/Engine.Character")) then body=a end
    if not valid(body) then body=a end
    local loc,r=body:K2_GetActorLocation(),body:K2_GetActorRotation()
    local facing=r.Yaw
    local flags,motion="",nil
    local read,x,y,z,gait,rate=pcall(anim.fields,body)
    if read and gait then
        if gait:find("[WD]") then flags="W" end
        if gait:find("[UL]") then flags="L" end
        motion=table.concat({x,y,z,gait,rate},",")
    end
    local deck=""
    local ok,key,rel,rot=pcall(function()
        -- A passenger may be standing on a build attached to the deck.
        local b=boat.under(body)
        if not valid(b) and flags=="L" then
            local parent=body:GetAttachParentActor()
            for _=1,5 do
                if not valid(parent) then break end
                if boat.isBoat(parent) then b=parent break end
                parent=parent:GetAttachParentActor()
            end
        end
        if not valid(b) then return end
        local key=boat.keyOf(b)
        local listed=boat.find(key)
        if valid(listed) and listed:GetAddress()==b:GetAddress() then
            return key,U.GetKismetMathLibrary():InverseTransformLocation(b:GetTransform(),loc),r.Yaw-b:K2_GetActorRotation().Yaw
        end
    end)
    if ok and key then deck,loc,r=key,rel,{Yaw=rot} end
    local s={string.format("%.1f",loc.X),string.format("%.1f",loc.Y),string.format("%.1f",loc.Z),string.format("%.2f",r.Yaw),deck,flags}
    if gear.light then
        local ok,pitch,turn=pcall(function()
            local view=controller:GetControlRotation()
            return RotP(view),(view.Yaw-facing+180)%360-180
        end)
        -- The receiving pawn uses deck-relative yaw. Send the look offset
        -- so the peer can aim independently of the character and the hull.
        s[8]=math.floor(ok and turn or 0)
        s[6]=flags.."T"
        s[7]=math.floor(math.max(-90,math.min(90,((ok and pitch or 0)+180)%360-180)))
    end
    passenger=deck~="" and a:GetAddress()==body:GetAddress() and body:GetAddress() or nil
    s[9]=motion
    if flags=="L" then
        local okL,data=pcall(anim.ladderPose,body,U.GetKismetMathLibrary())
        if okL then s[10]=data end
    end
    lastPoseSent=s
    net.send("pos",s[1],s[2],s[3],s[4],s[5],string.format("%.3f",t),s[6],s[7],s[8],s[9],s[10])
    if body:IsA(StaticFindObject("/Script/Engine.Character")) then anim.send(body,os.clock()) end
end
local lastStats,serial,lastPose=-100,0,-100
function M.fast()
    local t=os.clock()
    if t-lastPose>=0.028 then
        lastPose=t
        send()
    end
end
function M.tick()
    local t=os.clock()
    local interval=t-lastStats
    local stats={}
    local ok,err=pcall(gear.tick)
    if not ok and not M.gearErr then log("gear read: %s",tostring(err)) M.gearErr=true end
    for id,p in pairs(M.peers) do
        if p.last and os.clock()-p.last>12 then remove(p)
        elseif p.last then
            if not valid(p.actor) then
                p.actor=spawn()
                if valid(p.actor) then log("spawned slot %d %s",id,p.actor:GetFullName()) end
            end
            if valid(p.actor) then
                p.anim.bindDriver(p.actor,vehicles.driver(id))
                p.anim.load()
                p.inv.tick()
                local done,err=pcall(p.anim.effects,p.actor)
                if not done and not p.effectError then p.effectError=true log("gesture effect: %s",tostring(err)) end
                local shown,why=pcall(p.gear.show)
                if not shown and not p.gearErr then log("gear display: %s",tostring(why)) p.gearErr=true end
            end
            if not p.lastPing or t-p.lastPing>=(p.pending and 4 or 1) then
                serial=serial+1
                p.pending,p.lastPing=tostring(serial),t
                net.to(p.id,"ping",p.pending,M.name)
            end
            if interval>=1 then
                p.rate=math.floor((p.updates or 0)/interval+.5)
                p.updates=0
                local recent=p.reply and p.rtt and t-p.reply<4
                stats[#stats+1]=table.concat({p.id,p.name,recent and p.rtt or -1,
                    recent and p.jitter or -1,p.rate,math.floor((t-p.last)*1000)}, "|")
            end
        end
    end
    if interval>=1 then
        lastStats=t
        net.stats(stats)
    end
    M.frame()
end
return M

