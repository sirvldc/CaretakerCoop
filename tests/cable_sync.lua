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
