local anim=require("anim")
local crew=require("crew")
local ai={IsAlive=true,IsUsingLadder=true,IsClimbingLadder=false,
    GroundSpeedUp=120,GroundSpeedForward=30,ClimbLadderSpeed=.65,IsSwimming=false,
    IsValid=function()return true end}
local body={Mesh={GetAnimInstance=function()return ai end}}
local _,_,_,f=anim.fields(body)
ai.IsClimbingLadder=true
local _,_,_,g=anim.fields(body)
assert(f~=g,"using the ladder and climbing collapsed into one flag")
local a=anim.motion("30,0,120,"..f..",0.650")
local b=anim.motion("10,0,180,"..g..",0.800")
assert(a and b and a.flags==f)
assert(not anim.motion("nan,0,0,S,1") and not anim.motion("0,0,1e50,S,1"))
local h={{t=1,x=0,y=0,z=10,yaw=0,deck="b",motion=a,ladder=true},
         {t=1.1,x=0,y=0,z=25,yaw=0,deck="b",motion=b,ladder=true,paused=true}}
local mid=crew.sample(h,1.05)
assert(not mid.paused and mid.motion.flags==f and math.abs(mid.motion.up-150)<.001)
assert(crew.sample(h,1.1).paused)
local capture
package.loaded.lifetime={hook=function(_,_,post)capture=post end}
local copy=anim.create()
copy.init({},function()end)
local actor={Mesh=body.Mesh,CharacterMovement={},RootComponent={},
    GetActorForwardVector=function()return {X=1,Y=0} end,
    GetActorRightVector=function()return {X=0,Y=1} end}
function ai:GetAddress()return 7 end
local function apply(data)
    copy.stamped(data)
    copy.applyPawn(actor,nil,.08,true)
    capture({get=function()return ai end})
end
apply(a)
assert(ai.IsUsingLadder and not ai.IsClimbingLadder)
apply(b)
assert(ai.IsUsingLadder and ai.IsClimbingLadder and ai.ClimbLadderSpeed==.8)
assert(actor.CharacterMovement.Velocity.Z==180)
copy.resetPawn()
copy.handle({"anim","12","77","0","0","S","0"})
copy.handle({"anim","11","0","0","0","-","0"})
copy.applyPawn(actor,nil,0,false)
assert(actor.CharacterMovement.Velocity.X==77,"late animation rewound a newer sample")

local packed="25,0,-80,0,0,0,1,1,1,1,25,0,120,0,0,0,1,1,1,1,80,70,0,0,0"
local frames=assert(anim.parseLadder(packed))
assert(frames.height==80 and frames.speed==70 and frames[2].Translation.Z==120)
assert(not anim.parseLadder(packed:gsub("^25","nan")))
assert(not anim.parseLadder(packed:gsub("0,0,0,1","0,0,0,0")))
local lib={ComposeTransforms=function(_,x,base) return {z=x.Translation.Z+base} end}
function actor:GetTransform()return 100 end
copy.bindLadder(actor,frames,lib)
apply(b)
assert(ai.CurrentLadderTransform.z==20 and ai.CurrentAttachmentTransform.z==220 and actor.CurrentLadderHeight==80)
copy.bindLadder(actor,nil,lib)
assert(actor.CurrentLadderHeight==0)
function FName(s)return s end
function actor:K2_GetActorLocation()return {X=5,Y=4,Z=3}end
function actor.Mesh:DoesSocketExist(n)return n=="pelvis" end
function actor.Mesh:GetSocketLocation()return {X=5,Y=4,Z=80}end
assert(copy.guardClimb(actor,true,frames),"detached ladder mesh")
assert(not copy.guardClimb(actor,false,nil))

-- A missing first sample should recover without a new climb.
function actor.Mesh:GetSocketLocation()return {X=5,Y=4,Z=5}end
assert(copy.guardClimb(actor,true,nil))
assert(not copy.guardClimb(actor,true,frames))
local rider={}
local on={x=0,y=0,z=10,ladder=true,frames=frames,deck="h",motion=b}
local gap={x=0,y=0,z=13,ladder=false,deck="h"}
assert(crew.climbSample(rider,on,1,false)==on)
assert(crew.climbSample(rider,gap,1.261,false).frames==frames and not gap.ladder)
assert(crew.climbSample(rider,gap,1.3,false)==gap)
for _,mode in ipairs({"riding","water","paused","jump","other"}) do
    crew.climbSample(rider,on,2,false)
    local q={x=0,y=0,z=mode=="jump" and 200 or 0,deck=mode=="other" and "b" or "h"}
    q[mode]=true
    assert(not crew.climbSample(rider,q,2.1,mode=="riding").ladder)
end
