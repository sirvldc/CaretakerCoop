-- Built-in battery lead travelling from hand to body to deck and socket.
local power=require("power")
local t,held=0,true
local function valid() return true end
local function sphere(x)
    return {K2_GetComponentLocation=function() return {X=x,Y=35,Z=25} end}
end
local c={GetAddress=function() return 7 end,IsValid=valid,SphereA=sphere(200),SphereB=sphere(250)}
local grab={IsValid=valid,IsGrabbing=function() return held end,
    GrabbedComponent={Get=function() return {IsValid=valid,GetOwner=function() return c end} end}}
local pawn={GetComponentByClass=function() return grab end}
package.loaded.boat={under=function() return {IsValid=valid,GetTransform=function() return 175 end} end,
    keyOf=function() return "id54" end}
function StaticFindObject() return {InverseTransformLocation=function(_,offset,p)
    return {X=p.X-offset,Y=p.Y,Z=p.Z}
end} end
local rows={}
local net={sender=3,send=function(kind,...) rows[#rows+1]={kind,"1",...} end}
power.init(net,function() end,function() return {Pawn=pawn} end,function() return t end,{})
local function sample(a,b,state)
    t=t+0.25
    local prev=#rows
    assert(power.trackLine(c,"lead",a,b))
    assert(#rows==prev+1 and rows[#rows][4]==state)
    power.lineMessage(rows[#rows])
    local view=power.lines["3|lead"]
    if state=="end" then assert(not view) return end
    assert(view.sender==3 and view.deck=="id54" and view.state==state)
    assert(view.left.X==25 and view.right.X==75)
end
sample("battery","-","handB")
held=false
sample("battery","@jag#chest","backB")
sample("battery","-","ground")
assert(not power.trackLine(c,"lead","battery","-") and #rows==3)
sample("battery","station","end")
assert(not power.outLines.lead)

local barge="p/Game/Maps/Boats/TestBoat_LevelInstance_#.TestBoat:PersistentLevel.BP_Boat_Barge_C14LevelInstanceBP_AttachmentVirtualSocketActor_C_0#VoyageModuleSocketView"
local gun="p/Game/Maps/VoyageWorld2.VoyageWorld2:PersistentLevel.BP_FirstPersonCharacter_New_C1-0-DA_Weapon_ElectricPistol-123#VoyageModuleSocketView"
sample("@rygg#VoyageModuleSocketView",barge,"backA")
sample(gun,barge,"handA")
local link=power.lines["3|lead"]
assert(link.anchor==barge and link.side=="B" and link.weapon=="A")
sample(barge,gun,"handB")
assert(link.anchor==barge and link.side=="A" and link.weapon=="B")
sample("@jag#ElectricSocket",gun,"backA")
assert(not link.anchor and link.weapon=="B")
sample(barge,"station","end")
sample(gun,barge,"handA")
sample(barge,"station","end")

-- An electrical panel lead is a saved actor. Keep its identity while a
-- battery or generator stays connected, including when a peer unplugs it.
local function electric()
    return {GetFName=function()return {ToString=function()return "BP_ModuleCable_Electric_C" end} end}
end
local lead={GetClass=electric}
for _,mount in ipairs({"solar","wind","battery"}) do
    assert(power.keepMount(lead,mount,"extender",mount,"-"))
    assert(power.keepMount(lead,"extender",mount,"-",mount))
end
lead.bMooringCable=true
assert(not power.keepMount(lead,"solar","extender","solar","-"))
local crew=require("crew")
local light={IsValid=valid,SetVisibility=function(self,on)self.enabled=on end,
    IsVisible=function(self) return self.enabled end,Intensity=6000,
    K2_SetWorldLocationAndRotation=function(self,at,rot) self.at,self.rot=at,rot end}
function Rot(p,y,r) return {Pitch=p,Yaw=y,Roll=r} end
local p={id=2,beam=light,aim=-15,lit=true}
crew.light(p,{X=1,Y=2,Z=3},90)
assert(math.abs(light.at.X-1)<.01 and light.at.Y==27 and light.rot.Pitch==-15)
p.aim=nil
crew.light(p,{X=1,Y=2,Z=3},90)
assert(light.enabled==false)

-- A new one-ended lead must be drawn without summoning a loose cable
-- that can collide with the boat. Replay the observed single-use battery.
local key="ih-321"
local source="i583#VoyageModuleSocketView"
local msg={"cable","43",key,"/Game/Blueprints/Cables/BP_ModuleCable_Electric.BP_ModuleCable_Electric_C",origin=3}
local socket={IsValid=valid,K2_GetComponentLocation=function() return {X=5,Y=4,Z=3} end}
power.findSocket=function(id) if id==source then return socket end end
assert(power.previewLoose(msg,source,"-",{held=true}))
local row=power.lines["3|"..key]
assert(row.anchor==source and row.side=="A" and row.state=="handB")
assert(not power.previewLoose(msg,source,"station",{held=false}))
power.lineMessage({"cline","44",key,"backA","",2,3,4,0,0,0,"@jag#ElectricSocket",source})
assert(row.anchor==source and row.side=="B" and row.state=="backA")
power.lineMessage({"cline","45",key,"end"})
assert(not power.lines["3|"..key])

p.aim,p.lookYaw,p.lit=-27,65,true
crew.light(p,{X=1,Y=2,Z=3},90)
assert(light.rot.Pitch==-27 and light.rot.Yaw==155)
local gear=require("gear")
gear.observeLight(true,1)
gear.observeLight(nil,1.25)
assert(gear.light)
gear.observeLight(false,1.26)
assert(not gear.light)
gear.observeLight(true,2)
gear.observeLight(nil,2.4)
assert(not gear.light)
local port="p/Game/Maps/Boats/x.BP_MooringCable_Socket_Male_C_1#VoyageModuleSocketView"
local dock="p/Game/Maps/VoyageWorld2/y.BP_MooringCable_Socket_Female_C_1#VoyageModuleSocketView"
local spanCount,removed=0,0
local gen=require("generator")
local draw,clear=gen.span,gen.clear
gen.span=function(row,a,b,id,rope)
    assert(a==socket and b==socket and id=="3|i-726" and rope)
    if not row.span then spanCount=spanCount+1 row.span=true end
end
gen.clear=function(row) if row.span then removed=removed+1 end end
power.resolve=function() return nil end
power.findSocket=function() return socket end
for i=1,5 do
    t=t+2
    power.lineMessage({"cline","46","i-726","moor",port,dock})
    power.refreshMoor()
end
assert(spanCount==1 and removed==0)
assert(not power.moorLine(3,"i-726",port,"-") and removed==1)
assert(power.moorLine(3,"i-726",port,dock))
power.refreshMoor()
t=t+9
power.refreshMoor()
assert(removed==2 and not next(power.moorViews))
gen.span,gen.clear=draw,clear

local a={IsValid=valid,GetAddress=function() return 1 end}
local b={IsValid=valid,GetAddress=function() return 2 end}
a.GetConnectedSocket=function() return b end
b.GetConnectedSocket=function() return a end
local unplugged=0
a.BreakConnection=function() unplugged=unplugged+1 end
local realCable
function StaticFindObject() return {GetCableFromSocket=function() return realCable end} end
power.findSocket=function(id) return id=="A" and a or b end
local function remember()
    power.direct.link={a="A",b="B",owner=3}
end
remember()
assert(power.directPair(a,b))
power.clearDirect("link",true)
assert(unplugged==1 and not power.direct.link)
remember()
realCable=socket
power.clearDirect("link",true)
assert(unplugged==1,"native cable was replaced")
remember()
realCable=nil
b.GetConnectedSocket=function() return b end
power.clearDirect("link",true)
assert(unplugged==1,"stale unlink removed newer pair")

-- Changing only a tool pose must preserve the attached component and
-- its animation. Socket changes and unequips must still retire it.
local model=gear.create()
local created,removed,moved=0,0,0
local tool={IsValid=valid,IsA=valid,SetSkeletalMeshAsset=valid,
    K2_AttachToComponent=valid,SetRelativeScale3D=valid,GetNumMaterials=function() return 1 end,
    GetFullName=function()return "Mesh /Game/Test.Tool" end,
    K2_SetRelativeLocationAndRotation=function(_,l) moved=moved+1 assert(l.X==moved) end,
    K2_DestroyComponent=function() removed=removed+1 end}
local bot={IsValid=valid,GetAddress=function()return 37 end,Mesh={},
    AddComponentByClass=function()created=created+1 return tool end}
function StaticFindObject() return tool end
function FName(n)return n end
model.init(net,function()end,nil,function()return t end,function()return bot end)
local function holding(n,bone)
    local e="K,/Game/Dismantler.Tool,"..bone..","..n..",2,3,4,5,6,1,1,1,-"
    model.handle({"gear","1",e})
    model.show()
end
for n=1,20 do holding(n,"hand_r") end
assert(created==1 and removed==0 and moved==20)
holding(21,"back")
assert(created==2 and removed==1 and moved==21)
model.handle({"gear","1","-"})
model.show()
assert(removed==2)
