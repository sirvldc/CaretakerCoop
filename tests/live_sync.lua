-- Reflected actor stand-ins. Exercise visual state, flight, deck safety and death handling.
local function vector(x,y,z) return {X=x,Y=y,Z=z} end
local function actor(x,y,z,id)
    local pos=vector(x,y,z)
    return {
        GetAddress=function()return id end,
        K2_GetActorLocation=function()return pos end,
        GetTransform=function()return pos end,
        IsValid=function()return true end
    }
end
local function basis(loc,offset) return vector(loc.X+offset.X,loc.Y+offset.Y,loc.Z+offset.Z) end
local function inverse(loc,world) return vector(world.X-loc.X,world.Y-loc.Y,world.Z-loc.Z) end
local kml={TransformLocation=function(_,...)return basis(...)end,
    InverseTransformLocation=function(_,...)return inverse(...)end}
local floor,occupied=true,false
local ksl={
    LineTraceSingle=function(_,p,v,finish,ch,complex,ignore,draw,hit)
        hit.OutHit={ImpactNormal=vector(0,0,1),ImpactPoint=vector(v.X,v.Y,v.Z-90)}
        return floor
    end,
    CapsuleTraceSingle=function()return occupied end
}
local made=0
local niagara={SpawnSystemAtLocation=function()
    made=made+1
    local c=actor(0,0,0,97)
    c.K2_SetWorldLocation=function(self,pos)self.target=pos end
    c.Deactivate=function(self) self.off=true end
    c.K2_DestroyComponent=function(self) self.done=true end
    return c
end}
function StaticFindObject(path)
    if path:find("KismetMathLibrary") then return kml end
    if path:find("KismetSystemLibrary") then return ksl end
    if path:find("NiagaraFunctionLibrary") then return niagara end
    if path:find("NS_Dismantle_Grind_Sparks") then return actor(0,0,0,88) end
end
function Rot(p,y,r) return {Pitch=p,Yaw=y,Roll=r} end
function RotP(r) return r.Pitch end
local a=actor(3400,2000,240,1)
local b=actor(4000,2100,250,2)
if case=="marker" then
    local hud=require("hud")
    local hotkey,visible=nil,true
    local marker=actor(0,0,0,55)
    local lib={
        GetViewportSize=function()return {X=1920,Y=1080} end,
        GetViewportScale=function()return 1.5 end,
        ProjectWorldLocationToWidgetPosition=function(_,pc,v,out)
            out.ScreenPosition={X=700,Y=300}
            return visible
        end,
        Create=function()return marker end
    }
    function StaticFindObject(path)
        if path:find("Default__") then return lib end
        return a
    end
    function FText(text)return text end
    function RegisterKeyBind(key,cb)hotkey=cb end
    Key.F7=7
    local function noop()end
    for _,k in ipairs({"AddToViewport","StopAllAnimations","SetVisibility","SetRenderOpacity",
            "SetAlignmentInViewport","SetDesiredSizeInViewport","SetAnchorsInViewport"}) do marker[k]=noop end
    marker.SetText=function(_,text)marker.text=text end
    marker.SetPositionInViewport=function(_,point) marker.pos=point end
    marker.RemoveFromParent=function()marker.removed=true end
    local camera={GetCameraLocation=a.K2_GetActorLocation,GetCameraRotation=function()return {Yaw=90} end}
    local p={id=2,name="Crewmate",actor=b,last=100}
    local pc=function()return {PlayerCameraManager=camera}end
    hud.init(noop,pc)
    hud.tick(100,{[2]=p})
    assert(marker.text:find("Crewmate") and marker.pos.X==700 and marker.pos.Y==262)
    visible=false
    hud.tick(101,{[2]=p})
    assert(marker.text:find("Crewmate") and marker.pos.X==0)
    hotkey()
    hud.tick(102,{[2]=p})
    assert(marker.removed and not p.marker)
    hud.init(noop,pc)
    hud.tick(103,{[2]=p})
    assert(p.marker)
    hud.tick(105,{[2]=p})
    assert(not p.marker)
    return
end
if case=="movement" then
    local crew=require("crew")
    local state={}
    local function step(z,t,water,deck,x,yaw)
        return crew.smooth(state,{x=x or 0,y=0,z=z,deck=deck or "",water=water,yaw=yaw or 179},t)
    end
    step(100,1,true)
    local wet=step(110,1.016,true,nil,10,-179)
    assert(wet.z>100 and wet.z<102 and wet.x>4 and wet.x<5 and wet.yaw>179)
    assert(step(110,1.032,true,"boat").z==110)
    assert(step(900,1.048,false,"boat").z==900)
    local p=require("power")
    local left,right,body=p.cableEnds({[5]="@jag#ElectricSocket",[6]="-"})
    assert(body and left=="-" and right=="-")
    left,right,body=p.cableEnds({[5]="-",[6]="@du#VoyageModuleSocketView"})
    assert(body and left=="-" and right=="-")
    return
end
if case=="passenger" then
    local boat,crew=require("boat"),require("crew")
    local platform=actor(0,0,0,3)
    platform.GetAttachParentActor=function()return b end
    a.BasedMovement={MovementBase={IsValid=function()return true end,GetOwner=function()return platform end}}
    a.K2_GetActorRotation=function()return Rot(0,80,0)end
    a.IsA=function()return false end
    b.K2_GetActorRotation=function()return Rot(0,50,0)end
    boat.isBoat=function(c)return c==b end
    boat.keyOf=function(c)assert(c==b)return "id54" end
    boat.find=function(k)assert(k=="id54")return b end
    require("UEHelpers").GetKismetMathLibrary=function()return kml end
    local sent
    require("bridge").send=function(...)sent={...}end
    crew.init(2,print,function()return {Pawn=a} end,{},function()end)
    crew.fast()
    assert(sent[1]=="pos" and sent[6]=="id54" and tonumber(sent[5])==30)
    assert(tonumber(sent[2])==-600 and tonumber(sent[3])==-100 and tonumber(sent[4])==-10)
    local paused,t=true,500
    os.clock=function()return t end
    require("UEHelpers").GetGameplayStatics=function()return {IsGamePaused=function()return paused end} end
    a.K2_GetActorLocation=function()return vector(9999,8888,7777) end
    crew.fast()
    assert(sent[8]=="P" and tonumber(sent[2])==-600 and tonumber(sent[7])==500)
    paused,t=false,500.10
    crew.fast()
    assert(crew.paused and tonumber(sent[2])==-600)
    t=501
    crew.fast()
    assert(not crew.paused and tonumber(sent[2])==5999)
    return
end
if case=="hands" then
    local interactions=require("interact")
    local c=actor(0,0,0,41)
    c.GetAsset=function()return {IsValid=function()return true end,
        GetFName=function()return {ToString=function()return "NS_Dismantle_Grind_Sparks" end}end}end
    c.IsActive=function()return true end
    c.K2_GetComponentLocation=function()return vector(3490,2010,276)end
    a.HandRNiagara=c
    local t={Translation=vector(3460,2007,299),Rotation={X=0,Y=0,Z=0,W=1}}
    local ai={UseHand={true,false},HandTransform={t,t},GrabWeight=.72,ReachAlpha=.83,
        GrabbedTransformLeft=t,GrabbedTransformRight=t,ReachTarget=vector(3493,1995,260),
        Pitch=-43,CraftWeight=.5,bHasActiveSlotActor=true,IsAlive=true,IsValid=function()return true end}
    ai.IsUsingLadder,ai.CurrentLadderTransform,ai.HeightAtLadderStart,ai.ClimbLadderSpeed=true,t,212,.75
    a.Mesh={GetAnimInstance=function()return ai end}
    local packet
    local anim=require("anim").create()
    anim.init({send=function(...)packet={...}end},function()end)
    anim.send(a,10)
    assert(packet[1]=="anim")
    local d=assert(interactions.parse(packet[7]))
    assert(d.fx=="NS_Dismantle_Grind_Sparks" and not d.hands[2])
    local other={UseHand={false,false},HandTransform={t,t}}
    interactions.apply(other,b,d)
    assert(packet[5]:find("L") and tonumber(packet[6])==.75)
    assert(other.CurrentLadderTransform.Translation.X==4060 and other.HeightAtLadderStart==222)
    assert(other.UseHand[1] and other.HandTransform[1].Translation.X==4060)
    assert(other.ReachTarget.X==4093 and other.Pitch==-43 and other.GrabWeight==.72)
    local state={}
    interactions.show(state,b,d)
    interactions.show(state,b,d)
    local effect=state.c
    assert(made==1 and effect.target.X==4090)
    interactions.show(state,b,nil)
    assert(effect.done and effect.off)
    assert(not interactions.parse("bad"))
    assert(not interactions.parse((packet[7]:gsub("NS_Dismantle_Grind_Sparks","/Game/Invalid"))).fx)
    assert(not interactions.parse((packet[7]:gsub("w,60.0","w,9900"))).hands[1])
    return
end
if case=="deck" then
    local props,boat=require("props"),require("boat")
    local link={sender=3}
    local loaded,t=false,4
    boat.find=function(key)if loaded and key=="id23" then return b end end
    props.init(link,print,function()return {Pawn=a} end,function()return t end)
    local order={}
    package.loaded.drops={handle=function(m)assert(link.sender==3) table.insert(order,m)end}
    local direct=props.handle
    props.handle=function(m)assert(link.sender==2) table.insert(order,m)end
    assert(direct({"drop","1","g22","/Game/Item.Item",5,6,7,0,0,0,1,"w","id23",1,2,3}))
    link.sender=2
    for i=2,12 do assert(direct({"prop",i,"g22",i,60,30,0,0,0,"id23"})) end
    assert(direct({"rest",13,"g22"}))
    assert(direct({"prop",14,"g23","bad",60,30,0,0,0,"id23"}))
    assert(direct({"prop",15,"g24",12,60,30,0,0,0,"id23"}))
    assert(not props.waitDeck({"gone",16,"g24"}))
    link.sender=nil
    props.retryDeck()
    assert(#order==0)
    loaded=true
    props.retryDeck()
    props.retryDeck()
    assert(#order==3 and order[1][1]=="drop" and order[2][4]==12 and order[3][1]=="rest")
    assert(link.sender==nil)
    return
end
if case=="flight" then
    local props=require("props")
    local link={sender=3}
    local function up(fn,name)
        for i=1,130 do local n,value=debug.getupvalue(fn,i) if n==name then return value end end
        error(name)
    end
    props.init(link,print,function()return {Pawn=a} end,function()return 4 end)
    local flights=up(props.handle,"flights")
    flights.ug2={untilT=4.2}
    props.handle({"prop","2","ug2",100,1,1,0,0,0,""})
    props.handle({"prop","3","ug2",120,1,1,0,0,0,""})
    link.sender=1
    local orig=props.handle
    local corrected,settled=0,false
    props.handle=function(m)
        assert(link.sender==3 and m[4]==120)
        corrected=corrected+1
    end
    props.settle=function(id)assert(id=="ug2" and corrected==1) settled=true end
    props.findById=function()return nil end
    up(orig,"remote").ug2={}
    orig({"rest","4","ug2"})
    assert(link.sender==1 and not flights.ug2 and settled and corrected==1)
    return
end
local function noop()end
local boat=require("boat")
local recovery=require("recovery")
local deck=actor(4000,2100,100,21)
boat.list=function()return {id42=deck}end
boat.keyOf=function()return "id42" end
boat.under=function()return deck end
local target={key="id42",location=vector(12,13,150)}
local profile={ToString=function()return "profile" end}
a.CapsuleComponent={
    GetScaledCapsuleHalfHeight=function()return 90 end,
    GetScaledCapsuleRadius=function()return 32 end,
    GetCollisionEnabled=function()return 3 end,GetCollisionProfileName=function()return profile end,
    GetCollisionResponseToChannel=function()return 2 end,
    SetCollisionEnabled=noop,SetCollisionProfileName=noop,
    SetCollisionResponseToChannel=function(self,ch,r) assert(r==2) self[ch]=r end
}
local pt=recovery.resolve(target)
assert(pt.X==4012 and recovery.safe(a,pt).Z==256)
occupied=true
assert(not recovery.safe(a,pt))
occupied,floor=false,false
assert(not recovery.safe(a,pt))
floor=true
assert(not recovery.resolve({key="idUnknown",location=pt}))
deck=actor(0,0,100,42)
assert(not recovery.resolve(target))
deck=actor(3400,2000,100,61)
local s={IsValid=function()return true end,HasAttribute=function()return false end,
    IsDead=function(self)return self.bIsDead end,bIsDead=false}
a.GetComponentByClass=function()return s end
a.IsA=function()return true end
a.Mesh={GetCollisionProfileName=function()return profile end,RelativeLocation=pt,RelativeRotation=Rot(0,0,0)}
a.CharacterMovement={MovementMode=1,Activate=noop,SetMovementMode=noop}
a.K2_GetActorRotation=function()return Rot(0,0,0)end
a.K2_TeleportTo=function(self,d) self.dest=d return true end
local hud=actor(0,0,0,71)
hud.GetFullName=function()return "Death screen" end
hud.LoadGame={IsVisible=function()return true end}
hud.RequestOverlayRemoval=function(self) self.removed=true end
function FindAllOf(name)if name=="BP_VoyageDeathHud_C" then return {hud} end return {} end
local hotkey
Key.F6=6
function RegisterKeyBind(k,f) hotkey=f end
local time=10
os.clock=function()return time end
require("props").init({},noop,function()return {Pawn=a} end,os.clock)
recovery.init(noop,function()return {Pawn=a}end)
recovery.tick()
hotkey()
s.bIsDead=true
recovery.tick()
assert(recovery.dead and boat.respawning)
time=12
recovery.tick()
assert(not a.dest)
deck=actor(4250,2300,160,61)
occupied=true
hotkey()
recovery.tick()
assert(not a.dest and s.bIsDead)
occupied=false
hotkey()
recovery.tick()
assert(a.dest.X==4250 and a.dest.Z==306 and hud.removed and not s.bIsDead)
assert(a.CapsuleComponent[0]==2 and a.CapsuleComponent[31]==2)
recovery.tick()
assert(not recovery.dead and not boat.respawning)
