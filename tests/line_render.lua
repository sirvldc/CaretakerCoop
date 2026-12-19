local power,gen=require("power"),require("generator")
local t=1
local function yes() return true end
local function at(x) return {X=x,Y=0,Z=0} end
local function point(x)
    return {IsValid=yes,GetAddress=function()return x end,K2_GetComponentLocation=function()return at(x) end}
end
local s,e=point(10),point(510)
local lead=point(42)
local lib={MakeRotFromZ=function(_,delta) return delta end,
    TransformLocation=function(_,b,p) return at(b+p.X) end,
    GetCableFromSocket=function(_,p)return p.lead end}
function StaticFindObject(path)
    if path:find("Library") then return lib end
    return {IsValid=yes,name=path}
end
function FName(s)return s end
function Rot(p,y,r)return {Pitch=p,Yaw=y,Roll=r} end
for _,p in ipairs({s,e}) do
    function p:GetConnectedSocket()return self.other end
    function p:IsSocketConnectedOrHasCable()return self.other or self.lead end
    function p:IsValidConnection()return true end
    function p:SetCableConnection(other,side)
        assert(self.lead==lead and not other.lead and side==(self==s and 2 or 1))
        other.lead=lead
    end
    function p:EstablishConnection(other)self.other,other.other=other,self end
end
s.lead=lead
e.lead=point(45)
assert(not power.completeMount(lead,s,e,false) and not s.other)
e.lead=nil
assert(power.completeMount(lead,s,e,false))
assert(s.other==e and e.other==s)
s.other,e.other=nil,nil
s.lead,e.lead=nil,lead
assert(power.completeMount(lead,s,e,true))
s.other,e.other=nil,nil
s.MountedCable={Get=function() return point(77) end}
assert(not power.completeMount(lead,s,e,true))
s.MountedCable=nil

local count,destroyed=0,0
local owner=point(5)
function owner:AddComponentByClass(c)
    assert(c.name:find("StaticMeshComponent"))
    count=count+1
    return {IsValid=yes,SetVisibility=function(self,v)self.visible=v end,
        SetGenerateOverlapEvents=function(_,v)assert(not v) end,
        SetCollisionEnabled=function(_,v)assert(v==0) end,
        SetStaticMesh=function(_,mesh)assert(mesh.name:find("Cylinder") or mesh.name:find("Electric_Socket_Free")) end,
        SetMaterial=function(self,i,mat)self.material=mat.name end,SetHiddenInGame=function()end,
        K2_SetWorldLocationAndRotation=function(self,at,delta)self.center,self.delta=at.X,delta.X end,
        SetWorldScale3D=function(self,v)self.size=v.Z*100 end,
        K2_DestroyComponent=function(self)assert(not self.visible)destroyed=destroyed+1 end}
end
function s:GetOwner()return owner end
function e:GetOwner()return owner end
local net={sender=3}
local function now()return t end
local function noop()end
power.init(net,noop,function() return {Pawn={GetComponentByClass=noop}} end,now,{findById=noop,slotTag="g"})
gen.init(power,net,noop,now,false)
local deck=point(6)
local dz=100
function deck:GetTransform()return dz end
package.loaded.boat={find=function()return deck end}
local bot=point(8)
bot.AddComponentByClass=owner.AddComponentByClass
bot.Mesh={IsValid=yes,DoesSocketExist=yes,GetSocketLocation=function()return at(230) end}
function bot:K2_GetActorLocation() return at(-500) end
require("crew").peers[3]={actor=bot}
local fixed="i123#VoyageModuleSocketView"
local dock="i567#VoyageModuleSocketViewInput"
power.findSocket=function(k) if k==fixed then return s elseif k==dock then return e end end
local key="ih-29"
local function receive(n,state,tip)
    power.lineMessage({"cline",n,key,state,"ship",1,0,0,tip,0,0,fixed,"-","wire"})
    local row=power.lines["3|"..key]
    if row then power.drawLine(row) return row.span end
end
local c=receive(6,"handB",50)
assert(c.material:find("Electric") and c.center==120 and c.delta==220 and c.visible)
local held=power.lines["3|"..key]
assert(held.plug.center==230 and held.tail.span.size==23)
assert(receive(7,"ground",150)==c)
assert(c.center==130 and c.size==240 and held.plug.center==250 and not held.tail)
dz=300
assert(receive(5,"handB",30)==c and c.center==230 and math.abs(c.size-440)<1e-6)
receive(8,"end")
assert(count==3 and destroyed==3)
power.resolve=function()return lead end -- actor present but retracted
power.lineMessage({"cline",10,key,"moor",fixed,dock})
power.refreshMoor()
assert(power.moorViews["3|"..key].span.material:find("AnchorCable"))
receive(11,"end")
assert(destroyed==4 and not next(power.moorViews))
power.pairView(3,key,fixed,dock)
power.refreshMoor()
assert(power.pairsPending[key].span.material:find("Electric"))
receive(12,"handB",1)
assert(not power.pairsPending[key] and destroyed==5)
power.depart(3)
assert(count==destroyed)

-- A reissued rope id must retire the old view on this cleat.
power.lineMessage({"cline",20,"old","moor",fixed,dock})
power.refreshMoor()
power.lineMessage({"cline",21,"new","moor",fixed,dock})
power.refreshMoor()
assert(not power.moorViews["3|old"] and power.moorViews["3|new"].span)
power.lineMessage({"cline",22,"old","end"})
assert(power.moorViews["3|new"].span)
power.depart(3)
assert(count==destroyed)

assert(power.wired("/Game/Blueprints/Cables/BP_ModuleCable_Data.BP_ModuleCable_Data_C"))
assert(not power.wired("/Game/Blueprints/Cables/BP_ModuleCable_Mooring.BP_ModuleCable_Mooring_C"))
assert(not power.transferLead("i-123",{}))
assert(not power.transferLead("ig-123",{bIntegratedCable=true}))
assert(power.transferLead("ig-123",{}))
assert(not power.transferLead("ih-123",{}))
s.lead,e.lead,s.other,e.other=nil,nil,nil,nil
function s:BreakConnection()s.other,e.other=nil,nil end
assert(power.linkSockets(key,fixed,dock,3))
receive(33,"handB",50)
assert(not s.other and not e.other and not power.direct[key])
power.depart(3)
assert(count==destroyed)

-- An unconfirmed pair may have two valid sockets but no actual link.
power.pairView(3,key,fixed,dock)
power.refreshMoor()
assert(power.pairsPending[key].span)
t=t+16
power.refreshMoor()
assert(not power.pairsPending[key] and count==destroyed)

-- A release and a new connection can occur during one sampling interval.
local packets={}
function net.send(...) packets[#packets+1]={...} end
local rope={bMooringCable=true,SphereA=s,SphereB=e}
power.outLines[key]={state="handB",a=fixed,b="-"}
assert(power.trackLine(rope,key,fixed,dock))
power.sendMoor(rope,key,fixed,dock)
assert(#packets==1 and packets[1][3]=="moor")

-- Bent particle geometry, reversed order, repeat updates and destruction.
rope.Cable={GetCableParticleLocations=function(_,out)
    out[0]=at(510) out[1]={X=260,Y=15,Z=-90} out[2]=at(10)
end}
local curve=power.curve(rope)
assert(curve=="0,15,-90")
assert(not power.readCurve("0,0,nan") and not power.readCurve("1,2"))
assert(not power.readCurve(string.rep("1,2,3,",7).."0,0,0"))
local r={curve=power.readCurve(curve),rope=true,state="handA"}
gen.loose(r,owner,at(10),at(510))
assert(r.span and r.segments[1].span and r.span.size>250)
local before=count
for i=1,1000 do r.curve=power.readCurve(curve) gen.loose(r,owner,at(i),at(i+500)) end
assert(count==before)
gen.clear(r)
assert(count==destroyed)

local grab={IsValid=yes,IsGrabbing=function()return false end}
local pawn={GetComponentByClass=function()return grab end}
power.init(net,noop,function()return {Pawn=pawn}end,now,{findById=noop,slotTag="g"})
local sphere=point(0)
function sphere:GetCollisionEnabled()return 0 end
function sphere:SetCollisionEnabled(v)self.query=v end
function sphere:K2_SetWorldLocation(v)self.tip=v end
function sphere:GetAttachParent()end
function sphere:IsGravityEnabled()return true end
function sphere:SetEnableGravity(v) self.gravity=v end
function sphere:SetSimulatePhysics(v) self.sim=v end
local loose={SphereB=sphere,GetFullName=function()return "Cable /Game/Cable" end}
local row={key="i9",state="ground",anchor=fixed,side="A"}
assert(not power.groundTip(row,loose,fixed,dock,at(10),at(225)))
assert(power.groundTip(row,loose,fixed,"-",at(10),at(225)))
assert(sphere.query==3 and sphere.sim and not sphere.gravity and sphere.tip.X==225)
power.outLines.i9={state="handB"}
assert(not power.groundTip(row,loose,fixed,"-",at(10),at(100)))
assert(sphere.tip.X==225)


-- Replay a host-created loose lead using the native spawn return value.
local spawned,alias=0
local saved={IsValid=yes,PersistentUniqueId=788}
local copy={IsValid=yes,SphereA=sphere,SphereB=sphere,
    GetComponentByClass=function()return saved end,GetFullName=loose.GetFullName,
    GetClass=function()return {GetFName=function()return {ToString=function()return "BP_ModuleCable_Electric_C" end} end} end}
function lib:SpawnRuntimeActorFromClass() spawned=spawned+1 return copy end
pawn.IsValid=yes
function pawn:GetWorld()return self end
local findOld=StaticFindObject
function StaticFindObject(p)
    local found=findOld(p)
    found.IsChildOf=yes
    return found
end
package.loaded.UEHelpers={GetGameplayStatics=function()return {IsGamePaused=function()return false end}end}
power.init(net,noop,function()return {Pawn=pawn}end,now,{alias=function(key,id)
    assert(key=="h-123" and id=="788") alias=true end,findById=noop,slotTag="g"})
local function actorAt(x)return {IsValid=yes,K2_GetActorLocation=function()return at(x) end}end
local key="ih-123"
local sample={key=key,state="ground",sender=1}
local spec={class="/Game/Blueprints/Cables/BP_ModuleCable_Electric.BP_ModuleCable_Electric_C",a="-",b="-",max=0,len=220,count=2}
power.leadClocks[1]={[key]={release=spec}}
assert(not power.materialize(sample,at(100),at(300),actorAt(9000)))
assert(power.materialize(sample,at(100),at(300),actorAt(222))==copy)
assert(not power.materialize(sample,at(100),at(300),actorAt(222)))
assert(alias and spawned==1 and copy.ItemsConsumed==2)
assert(power.groundTip(sample,copy,"-","-",at(100),at(300)))
assert(sample.ready and sample.ends[1].ready and sample.ends[2].ready)

-- On the barge a replica may use its B plug for the sender's A socket.
local swapped={key=key,state="ground",anchor=fixed,side="A"}
assert(power.groundTip(swapped,copy,"-",fixed,at(210),at(10)))
assert(sphere.tip.X==210 and swapped.tip.side=="SphereA")
