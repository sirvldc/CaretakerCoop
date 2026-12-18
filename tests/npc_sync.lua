-- Exercise host roster updates arriving before and after the actor.
local t,n=0,0
local active
local actor={collision=true,ticking=true}
function actor:IsValid() return not self.gone end
function actor:GetFullName() return "NPC /Test.Shark" end
function actor:GetAddress() return 55 end
function actor:GetClass() return {GetFName=function() return {ToString=function() return "BP_NPC_Shark_C" end} end} end
function actor:IsActorTickEnabled() return self.ticking end
function actor:SetActorTickEnabled(on) self.ticking=on end
function actor:SetActorHiddenInGame(on) self.bHidden=on end
function actor:GetActorEnableCollision() return self.collision end
function actor:SetActorEnableCollision(on) self.collision=on end
function actor:K2_SetActorLocationAndRotation(l) self.location=l end
function actor:K2_DestroyActor() self.gone=true end
function actor:GetHealth(h,m) h.Health=25 m.MaxHealth=25 return true end
function StaticFindObject(p) if p=="/Test.Shark" then return active end end
function Rot() return {} end
package.loaded.alone={on=function() return false end}
package.loaded.native={all=function() return {} end}
package.loaded.npc=nil
local npc=require("npc")
local function spawn(cls,loc)
    assert(cls=="shark" and loc.Z==-500)
    n=n+1
    active=actor
    return actor
end
npc.init({sender=1},function()end,function()end,function()return t end,spawn,false)
local function pose(seq,h)
    npc.handle({"npc",seq,"id7","shark",10,20,-500,0,0,seq,h,0})
end
local function list(seq,k)
    npc.handle({"npcs",seq,k or "id7"})
    t=t+2
    npc.tick()
end
pose(1,0)
list(2)
assert(n==0,"a dead shark was spawned")
pose(3,25)
list(4)
assert(n==1 and not actor.ticking)
pose(6,0)
assert(actor.bHidden and not actor.collision)
pose(5,25)
list(3,"")
assert(actor.bHidden and not actor.gone)
pose(7,25)
assert(not actor.bHidden and actor.collision)
list(8,"")
assert(actor.gone)
pose(7,25)
list(9)
assert(n==1)
npc.rejoin(1)
actor.gone=false
pose(1,25)
list(2)
assert(n==2)

-- A native shark in the guest save can stream in before the host lists it.
-- Reuse it instead of creating a second healthless combatant.
npc.reset()
actor.gone,actor.ticking,actor.collision,actor.bHidden=false,true,true,false
actor.Controller={IsValid=function()return true end,SetActorTickEnabled=function()end}
function actor:GetComponentByClass()
    return {PersistentUniqueId=7,IsValid=function()return true end}
end
package.loaded.native.all=function(cls)
    if cls=="VoyageNPCBaseCharacter" then return {actor} end
    return {}
end
list(1,"")
assert(actor.bHidden and not actor.ticking)
pose(2,25)
list(3)
assert(n==2 and actor.collision and not actor.bHidden and not actor.ticking,
    "host listing must restore native shark without a duplicate or local torque")
list(4,"")
assert(actor.bHidden and not actor.collision and not actor.gone)
pose(5,25)
list(6)
assert(n==2 and not actor.bHidden and not actor.ticking)
package.loaded.native.all=function(cls)
    if cls=="VoyageNPCBaseCharacter" then error("transient enumeration failure") end
    return {}
end
pose(7,25)
list(8)
assert(n==2,"failed scan created duplicate shark")

-- Applying the same combat event twice would deal real damage twice.
local peer={sender=1}
local hits=0
local pawn={K2_GetActorLocation=function()return {X=0,Y=1,Z=0} end}
function FindFirstOf() return {DoDamage=function()hits=hits+1 end} end
npc.init(peer,function()end,function()return {Pawn=pawn}end,function()return t end,spawn,false)
local function bite(seq,dmg)
    npc.handle({"npcbite",seq,"id7",dmg,0,0,0})
end
bite(60,12)
bite(60,12)
bite(58,12)
bite(58,12)
bite(61,-100)
assert(hits==2,"duplicate or invalid damage applied, or a distinct late bite dropped")
-- A hidden Archangel used to keep firing until the next roster removal.
actor.ticking=true
actor.WantsToAttackRanged=true
actor.AttackingRanged=true
actor.WeaponAbilityActive=true
function actor:ActivateRangedAbility(v) self.ranged=v end
function actor:ActivateSpecialAbility(v) self.special=v end
function actor.Controller:SetSleeping(v) self.bSleeping=v end
function actor.Controller:SetAttackIntent(v) self.attack=v end
function actor.Controller:SetCurrentTarget(v) self.target=v end
actor.Controller.target=pawn
npc.followHealth("id7",actor,0)
assert(not actor.ticking and actor.bHidden and not actor.AttackingRanged and not actor.WeaponAbilityActive)
assert(actor.special==false and actor.ranged==false and actor.Controller.bSleeping)
assert(actor.Controller.attack==false and not actor.Controller.target)
bite(62,12)
assert(hits==2)
npc.followHealth("id7",actor,25)
assert(actor.ticking and not actor.bHidden and not actor.Controller.bSleeping)
npc.rejoin(1)
bite(1,12)
assert(hits==3,"damage clock survived reconnect")

-- Spent spawners near a distant third player and beyond the first batch
-- must eventually arrive, even while the first player stays put.
local seen={}
local function doll(x)
    return {IsValid=function()return true end,K2_GetActorLocation=function()return {X=x,Y=0} end}
end
local exhausted={}
for i=1,36 do
    local sp=doll(i==36 and 90000 or 0)
    sp.ToSpawn=0
    function sp:GetFullName() return "NPC /Test.Spawner"..i end
    exhausted[i]=sp
end
function FindAllOf() return exhausted end
npc.init({send=function(kind,paths)
    assert(kind=="npcspent")
    local count=0
    for p in paths:gmatch("[^;]+") do seen[p]=true count=count+1 end
    assert(count<=16)
    return true
end},function()end,function()end,function()return t end,spawn,true)
npc.peer=function()return doll(0)end
npc.peers={[2]={actor=doll(0)},[3]={actor=doll(90000)}}
npc.spentAt=-100
for i=1,3 do t=t+4 npc.sendSpent() end
for i=1,36 do assert(seen["/Test.Spawner"..i],"missing exhausted spawner "..i) end
