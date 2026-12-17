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
