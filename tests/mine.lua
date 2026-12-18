local drops,props=require("drops"),require("props")
local clock,tally,seen,sounds=0,0,0,0
local function yes()return true end
local function time()return clock end
local function noop()end
local loc={X=30,Y=40,Z=1}
local packet
local net={sender=1,send=function(kind,...)
    assert(kind=="gone")
    tally=tally+1
    packet={kind,tally,...}
end}
local function pc()return {Pawn={IsValid=yes,K2_GetActorLocation=function()return loc end},
    ClientPlaySoundAtLocation=function()sounds=sounds+1 end} end
function StaticFindObject(path)
    return {IsValid=yes,SpawnSystemAtLocation=function()seen=seen+1 return {IsValid=yes} end}
end
function Rot()return {}end
props.init(net,noop,pc,time)
drops.init(net,noop,pc,time,props)
local path="/Game/Data/Assets/Loot/Cardboard_Boxes/DA_SeamineCore.DA_SeamineCore"
drops.mineLoot(path,loc)
assert(tally==0)
clock=3
drops.mineEvidence("mine",loc)
assert(tally==0)
drops.mineLoot(path,loc)
assert(tally==1 and packet[8]=="minefx")
props.handle(packet)
props.handle(packet)
assert(seen==1 and sounds==1)
clock=9
packet[5]="nan"
props.handle(packet)
packet[5]="60000"
props.handle(packet)
assert(seen==1 and sounds==1)
drops.mineLoot(path,loc)
drops.mineEvidence("mine",loc)
props.handle(packet)
assert(tally==2 and seen==2 and sounds==2)
