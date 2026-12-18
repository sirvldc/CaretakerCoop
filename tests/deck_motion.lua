local cars=require("vehicles")
local t,deckZ=0,100
local function yes() return true end
function FName(s) return s end
function Rot(p,y,r) return {Pitch=p,Yaw=y,Roll=r} end
function RotP(r) return r.Pitch end
local function point(x,y,z) return {X=x,Y=y,Z=z} end
local function part(sim)
    return {IsValid=yes,sim=sim,IsSimulatingPhysics=function(self)return self.sim end,
        SetSimulatePhysics=function(self,on)self.sim=on end,WakeAllRigidBodies=function()end}
end
local actor={IsValid=yes,GetAddress=function()return 3 end,IsPossessed=false,collision=true,
    GetClass=function()return {GetFName=function()return {ToString=function()return "BP_Forklift_Possesable_C" end} end}end,
    GetActorEnableCollision=function(self)return self.collision end,
    SetActorEnableCollision=function(self,x)self.collision=x end,
    InteractiveObject={SetInteractiveState=function(self,on)self.on=on end},
    IsA=function(_,cls)return cls=="vehicle" end,GetFullName=function()return "Actor /test" end,
    RootComponent=part(true),Fork=part(false),SteeringWheel=part(false),
    FrontWheelRight={IsValid=yes,bWheelEnabled=true},RearWheelLeft={IsValid=yes,bWheelEnabled=false},
    GetComponentByClass=function(_,cls) if cls=="save" then return {IsValid=yes,PersistentUniqueId=-4} end end}
function actor:K2_SetActorLocationAndRotation(l,r) self.l,self.r=l,r end
function actor:GetTransform() return self.l end
function actor.Fork:K2_SetWorldLocationAndRotation(l,r) self.l,self.r=l,r end
function actor.SteeringWheel:K2_SetRelativeRotation(r) self.r=r end
local boat={IsValid=yes,GetTransform=function()return point(10,0,deckZ) end,
    K2_GetActorRotation=function()return Rot(0,0,0) end}
local lib={TransformLocation=function(_,b,p)return point(b.X+p.X,b.Y+p.Y,b.Z+p.Z) end,
    ComposeRotators=function(_,r)return r end}
function StaticFindObject(path)
    if path=="/test" then return actor end
    if path:find("PersistentActor") then return "save" end
    if path:find("Kismet") then return lib end
    return {IsValid=yes}
end
package.loaded.native.all=function()return {actor} end
local net={sender=3}
cars.init(net,function()end,function()return {} end,function()return t end,
    {find=function(k) if k=="deck" then return boat end end})
cars.tick()
local function send(n,x,drive)
    local m={"veh",n,"v-4",3000,0,1000,0,0,0,drive or "1",10+n*.1,"deck",x,0,20,0,
        n==1 and 179 or -179,0,50,0,30,0,0,0,0,0,28}
    cars.handle(m)
    cars.frame()
end
send(1,0)
assert(cars.driver(3)==actor and not cars.driver(2))
assert(actor.IsPossessed and not actor.collision and not actor.RootComponent.sim and not actor.FrontWheelRight.bWheelEnabled)
assert(actor.l.Z==120 and actor.Fork.l.Z==150 and actor.SteeringWheel.r.Roll==28)
t=.1
send(2,20)
deckZ=480
t=.15
send(1,888)
assert(math.abs(actor.l.X-20)<.01 and actor.l.Z==500 and math.abs(actor.r.Yaw-180)<.01)
net.sender=4
send(3,999)
assert(cars.driver(3)==actor and not cars.driver(4))
net.sender=3
send(3,"nan")
assert(cars.driver(3)==actor)
send(3,30,"0")
assert(actor.collision and not actor.IsPossessed and not cars.driver(3))
send(4,40)
cars.depart(3)
assert(actor.collision and actor.RootComponent.sim and not actor.Fork.sim and actor.FrontWheelRight.bWheelEnabled)
assert(not actor.RearWheelLeft.bWheelEnabled and not actor.IsPossessed)
send(5,55)
t=3
cars.frame()
assert(actor.collision and not actor.IsPossessed and actor.RootComponent.sim)
cars.handle({"veh","8","v-4","7","5","8","0","0","0","1","88"})
cars.frame()
assert(actor.l.Z==8,"legacy world coordinates")
cars.reset()
assert(actor.collision and actor.RootComponent.sim)

local engine={IsValid=yes,started=0,stopped=0}
function engine:IsPlaying() return self.started>self.stopped end
function engine:Play() self.started=self.started+1 end
function engine:Stop() self.stopped=self.stopped+1 end
function engine:SetFloatParameter(_,v) self.throttle=v end
actor.AudioEmitterEngine=engine
local wheelNames="SM_Forklift_A_SM_Forklift_A_01_Wheel"
for _,name in ipairs({"","1","2","3"}) do
    actor[wheelNames..name]={IsValid=yes,K2_SetWorldLocationAndRotation=actor.Fork.K2_SetWorldLocationAndRotation}
end
cars.tick()
local function drive(n,roll)
    local rig="10000,0.65"..string.rep(",5,10,20,0,15,"..roll,4)
    cars.handle({"veh",n,"v-4",3000,0,1000,0,0,0,"1",n*.1,"deck",0,0,20,0,0,0,50,0,30,0,0,0,0,0,28,rig})
    cars.frame()
end
drive(20,170)
assert(actor[wheelNames.."3"].r.Roll==170 and engine.started==1 and engine.throttle==.65)
t=t+.1
drive(21,-170)
t=t+.05
cars.frame()
assert(math.abs(actor[wheelNames].r.Roll-180)<.01 and engine.started==1)
cars.depart(3)
assert(engine.stopped==1)
