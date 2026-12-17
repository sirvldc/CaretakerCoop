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

-- Measured missing-pose intervals during the live 0.4.8 checkpoint bursts.
for _,delay in ipairs({1.651,2.210,3.136,2.818,3.738,4.433}) do
    local a,b=pose(0,0),pose(350,delay)
    b.x=a.x+584.75
    assert(delay<boat.ownerGrace)
    boat.limitFollow(a,b,delay,{b})
    assert(math.abs(b.x-a.x)<44 and b.z<=11.21)
end
local a,b=pose(0,0),pose(18000,1)
boat.limitFollow(a,b,.01,{a,a,b})
assert(b.z<=7,"one bad sample must not authorize long-distance travel")

-- A real Steam run caught up by 59.4 cm on a 22 ms frame with the
-- engine idle. Limit that extra motion without slowing a sailing boat.
for _,speed in ipairs({0,850,1950}) do
    local deck=pose(0,0)
    for i=1,70 do
        local nextPose=pose(0,.022*i)
        local target=100+673+speed*nextPose.st
        nextPose.x=target
        boat.limitFollow(deck,nextPose,.022,{nextPose},{X=speed,Y=0})
        assert(nextPose.x-deck.x<=speed*.022+13.751)
        if i==70 then assert(math.abs(target-nextPose.x)<.01) end
        deck=nextPose
    end
end

local bridge=require("bridge")
local batch={"2|joined|0"}
for n=1,130 do
    batch[#batch+1]="2|pos|"..n.."|10|20|30|4||9|T"
    batch[#batch+1]="1|boat|"..n.."|id54|1|1|1|0|0|0|0|0|0|0|0|1|22|1|0|0|"
    if n==12 or n==55 then batch[#batch+1]="2|boxd|"..n.."|crate|metal" end
end
batch[#batch+1]="2|left|0"
batch[#batch+1]="2|joined|0"
batch[#batch+1]="2|pos|1|100|100|20|1||1|"
local after=bridge.recentMotion(batch)
assert(#after==26 and after[1]=="2|joined|0")
assert(after[2]=="2|boxd|12|crate|metal" and after[3]=="2|boxd|55|crate|metal")
assert(after[23]:match("^1|boat|130|") and after[24]=="2|left|0")
assert(after[26]==batch[#batch])

-- An interruption doesn't validate a single airborne pose. Repeated
-- delivery of that same datagram must not count as three observations.
for i=1,3 do send(102,41100) end
assert(remote.id54.buf[#remote.id54.buf].z==4050)
send(103,4055)
assert(remote.id54.buf[#remote.id54.buf].z==4055)
boat.handle({"boat","104","id54","114000","86000","4050","-78","0","72",
    "0","0","0","0","0","1","5.20","0","0"})
assert(remote.id54.seq==103)
send(105,4052)
assert(remote.id54.seq==105 and remote.id54.buf[#remote.id54.buf].roll==0)

-- Position outliers must not leak into the velocity used at helm handoff.
local good={X=1200,Y=400,Z=-155,W=-31}
local function speed(x,y,z,w,prev,held)
    return boat.safeMotion({X=x,Y=y,Z=z,W=w},prev,held)
end
local v=speed(100000,-55000,31000,5000,good)
assert(v.X==1200 and v.Y==400 and v.Z==0 and v.W==0)
v=speed(900,200,81000,24,good)
assert(v.X==900 and v.Y==200 and v.Z==0 and v.W==24)
v=speed(100,200,43,23,good,true)
assert(v.X==0 and v.Y==0 and v.Z==0 and v.W==0)
v=speed(99000,0,-99000,-200)
assert(v.X==0 and v.Y==0 and v.Z==0 and v.W==0)
local waves={pose(0,0),pose(20,.05)}
waves[1].roll,waves[2].roll=179,-179
waves[1].pitch,waves[2].pitch=0,1.5
local late=boat.rawSample("k",waves,.10)
assert(math.abs(late.roll+177)<.01 and math.abs(late.pitch-3)<.01)
assert(boat.rawSample("k",waves,.50).pitch<=4.51)
assert(boat.passengerImpulse(3500,420,.15)==420)
assert(not boat.passengerImpulse(520,420,.02) and not boat.passengerImpulse(4000,420,1.5))

-- A mooring or a severed line ends prediction. A release must have
-- two free samples before inheriting the moving boat's wave slope.
local endPull={pose(100,0),pose(120,.05)}
endPull[1].x,endPull[2].x=0,30
endPull[2].held=true
assert(boat.rawSample("k",endPull,.12).x==30)
endPull[1].held,endPull[2].held=true,false
assert(boat.rawSample("k",endPull,.12).z==120)
endPull[1].held=false
assert(boat.rawSample("k",endPull,.12).x>30)

-- Wave-induced yaw glitches need the same confirmation as pitch and roll.
local function turn(seq,yaw,anchor)
    boat.handle({"boat",seq,"id55",110000,85000,300,0,yaw,0,350,0,0,0,anchor or "0","0",seq*.05,0,0,"0"})
end
turn(1,179)
turn(2,-179)
turn(3,0)
assert(remote.id55.seq==2,"single heading flip reached the deck")
turn(4,-178,"1")
turn(5,-176,"0")
local path=remote.id55.buf
assert(boat.rawSample("id55",path,.29).yaw==-176,"inherited angular prediction through anchor release")
turn(6,-174)
assert(boat.rawSample("id55",remote.id55.buf,.35).yaw>-174)

-- Rejected samples must not renew the driver's lease during a stall.
boat.lastOwnerUpdate.id55=88
turn(7,5)
assert(boat.lastOwnerUpdate.id55==88,"bad yaw kept helm alive")
turn(8,-172)
assert(boat.lastOwnerUpdate.id55==100)
