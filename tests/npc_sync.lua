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
