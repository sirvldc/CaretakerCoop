local life=require("lifetime")
local calls=0
local old=life.bind(function() calls=calls+1 end)
old()
life.paused=true
old()
life.retire()
old()
life.fresh()
old()
life.bind(function() calls=calls+1 end)()
assert(calls==2,"callback crossed death or world boundary")
local boat=require("boat")
local function pose(z,t) return {x=100,y=0,z=z,yaw=179,pitch=0,roll=0,st=t} end
for _,jump in ipairs({3869,-4610,2767,3797}) do
    local prev,p=pose(0,0),pose(jump,.01)
    p.x,p.yaw,p.roll=jump,-179,40
    boat.limitPose(prev,p,.01)
    assert(math.abs(p.x-prev.x)<=27 and math.abs(p.z)<=7 and math.abs(p.roll)<=.45)
    assert(p.yaw>179 and p.yaw<=179.75)
end
local buf={pose(0,1),pose(80,1.05)}
assert(boat.rawSample("k",buf,.8).z==0)
assert(math.abs(boat.rawSample("k",buf,1.025).z-40)<.001)
assert(boat.rawSample("k",buf,1.4).z<=140)
buf[2].st=1.001
assert(boat.rawSample("k",buf,1.3).z==80)
local net={slot=2,sender=1}
boat.init(net,function()end,function()end,function()return 100 end,false)
local function send(n,z)
    boat.handle({"boat",tostring(n),"id54","114000","86000",tostring(z),"0","0","0",
        "0","0","0","0","0","1",tostring(n*.05),"0","0"})
end
local remote
for i=1,80 do
    local k,v=debug.getupvalue(boat.handle,i)
    if k=="remote" then remote=v break end
end
assert(remote)
send(1,300)
send(2,4169)
send(3,325)
send(4,-4285)
send(5,350)
assert(#remote.id54.buf==3 and remote.id54.buf[3].z==350)
send(6,4030)
send(7,4040)
send(8,4050)
assert(#remote.id54.buf==1 and remote.id54.buf[1].z==4050)
