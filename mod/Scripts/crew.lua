-- GPL-3.0. Character setup adapted from Bemno's Caretakers Multiplayer.
local U=require("UEHelpers")
local boat=require("boat")
local net=require("bridge")
local anim=require("anim")
local gear=require("gear")
local hud=require("hud")
local M={peers={}}
local pc,log,mine,boxes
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
    return a
end
function M.init(slot,printer,controller,containers,console)
    mine,log,pc,boxes=slot,printer,controller,containers
    anim.init(net,log)
    gear.init(net,log,pc,os.clock)
    hud.init(log,pc)
    M.name=net.nickname or ("Caretaker "..slot)
    M.peers={}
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
    p.anim.resetPawn()
    p.gear.reset()
    hud.remove(p)
    p.pending,p.rtt,p.jitter,p.rate,p.updates,p.lastPing=nil,nil,nil,nil,nil,nil
    p.name="Caretaker "..p.id
    if valid(p.actor) then p.actor:K2_DestroyActor() end
    p.actor,p.history,p.last=nil,{},nil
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
        p.last=t
        p.updates=(p.updates or 0)+1
        h[#h+1]=q
        if #h>8 then table.remove(h,1) end
        return true
    end
    return p.anim.handle(m) or p.inv.handle(m)
end
function M.sample(h,t)
    while #h>2 and h[2].t<=t do table.remove(h,1) end
    local a,b=h[1],h[2]
    if not b or a.deck~=b.deck or b.t-a.t>0.5 or math.abs(b.x-a.x)+math.abs(b.y-a.y)+math.abs(b.z-a.z)>2000 then return b or a end
    local f=math.max(0,math.min(1,(t-a.t)/math.max(.001,b.t-a.t)))
    return {x=a.x+(b.x-a.x)*f,y=a.y+(b.y-a.y)*f,z=a.z+(b.z-a.z)*f,
        yaw=a.yaw+((b.yaw-a.yaw+180)%360-180)*f,deck=a.deck}
end
local function place(p,t)
    local delay=math.min(.10,.038+(p.jitter or 0)/1000)
    local q=M.sample(p.history,t-delay)
    local loc,rot={X=q.x,Y=q.y,Z=q.z},Rot(0,q.yaw,0)
    if q.deck and q.deck~="" then
        local a=boat.find(q.deck)
        if not valid(a) then return end
        local mathlib=U.GetKismetMathLibrary()
        loc=mathlib:TransformLocation(a:GetTransform(),loc)
        rot=mathlib:ComposeRotators(rot,a:K2_GetActorRotation())
    end
    boat.moveActor(p.actor,loc,rot)
    p.anim.applyPawn(p.actor,nil,delay)
end
function M.frame()
    local t=os.clock()
    for _,p in pairs(M.peers) do
        if p.last and valid(p.actor) then place(p,t) end
    end
end
local body
local function send()
    local a=pc().Pawn
    if not valid(a) then return end
    if a:IsA(StaticFindObject("/Script/Engine.Character")) then body=a end
    if not valid(body) then body=a end
    local loc,r=body:K2_GetActorLocation(),body:K2_GetActorRotation()
    local deck=""
    local ok,key,rel,rot=pcall(function()
        -- A passenger may be standing on a build attached to the deck.
        local b=boat.under(body)
        if not valid(b) then return end
        local key=boat.keyOf(b)
        local listed=boat.find(key)
        if valid(listed) and listed:GetAddress()==b:GetAddress() then
            return key,U.GetKismetMathLibrary():InverseTransformLocation(b:GetTransform(),loc),r.Yaw-b:K2_GetActorRotation().Yaw
        end
    end)
    if ok and key then deck,loc,r=key,rel,{Yaw=rot} end
    net.send("pos",string.format("%.1f",loc.X),string.format("%.1f",loc.Y),string.format("%.1f",loc.Z),string.format("%.2f",r.Yaw),deck)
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
    hud.tick(t,M.peers)
end
return M

