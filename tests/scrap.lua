-- Anonymous loot can reappear with a new address when a pawn respawns.
local t, sent, actors, callback = 1, {}, {}
local function obj(label)
    return {
        IsValid=function(self) return not self.dead end,
        GetFullName=function() return "Object "..label end,
        GetFName=function() return {ToString=function() return label end} end
    }
end
local class="BP_DynamicMeshActor_C"
local item="DA_ItemLoot_CrateSmall"
local function crate(x,id)
    local address=#actors+1
    local actor,pc=obj("crate"..address),obj("persistent")
    pc.GetOwner=function()return actor end
    pc.PersistentUniqueId=id or 0
    actor.GetComponentByClass=function() return pc end
    actor.GetClass=function() return obj(class) end
    actor.GetAddress=function() return address end
    actor.K2_GetActorLocation=function() return {X=x,Y=0,Z=0} end
    actor.CurrentVisualizeItem=obj(item)
    actors[address]=actor
    return actor
end
local pawn=obj("me")
pawn.GetComponentByClass=function()end
pawn.K2_GetActorLocation=function()return {X=0,Y=0,Z=0} end
function StaticFindObject(path) return obj(path) end
function FindAllOf(name) if name==class then return actors end return {} end
function RegisterEndPlayPreHook(fn) callback=fn end
package.loaded.persist={destroy=function(a) a.dead=true return "test" end}
local props=require("props")
local delivered={}
local net={send=function(...) sent[#sent+1]={...} end,
    to=function(...)delivered[#delivered+1]={...}return true end}
props.init(net,function(fmt,...)
    assert(not fmt:find("endplay%-fel"),tostring(...))
end,function()return {Pawn=pawn}end,function()return t end)
props.arm()
local original,neighbour,dropped=crate(0),crate(55),crate(4,22)
local msg={"gone","1","0","@"..class.."@"..item,"0","0","0"}
props.handle(msg)
props.handle(msg)
assert(original.dead and not neighbour.dead and not dropped.dead)
local replacement=crate(8)
t=t+6
props.recheck()
assert(replacement.dead and not neighbour.dead and not dropped.dead)
local function flush()
    for i=1,100 do
        local k,f=debug.getupvalue(props.tick,i)
        if k=="flushGone" then return f() end
    end
    error("missing removal queue")
end
local function teardown(a)
    callback({get=function()return a end},{get=function()return 0 end})
    flush()
end
props.checkpoint()
teardown(crate(120))
assert(#sent==0,"F8 teardown escaped")
t=t+5
teardown(crate(190))
assert(#sent==1 and sent[1][1]=="gone" and sent[1][2]=="0")
local reloaded=crate(191)
t=t+5
props.recheck()
assert(reloaded.dead and not neighbour.dead and not dropped.dead)

local scrap="DA_ItemLoot_Trash_Metal_Cylinder_03"
local m={"gone","3","0","@"..class.."@"..scrap,"500","0","0"}
props.handle(m)
local metal=crate(504)
metal.CurrentVisualizeItem=obj(scrap)
local other=crate(500)
props.respawning()
teardown(other)
assert(#sent==1,"death cleanup sent as scrap")
t=t+6
props.isHost=true
props.catchup(4)
props.recheck()
assert(metal.dead and not other.dead)
assert(#delivered==3 and delivered[3][1]==4 and delivered[3][4]==m[4],"late guest did not receive markers")

assert(delivered[3][8]=="history")
local history=crate(905)
local record={"gone","4","0","@"..class.."@"..item,"900","0","0","history"}
net.sender=3
props.handle(record)
t=t+5
props.recheck()
assert(not history.dead)
net.sender=1
props.handle(record)
assert(not history.dead,"history performed immediate world scan")
t=t+5
props.recheck()
assert(history.dead and not dropped.dead)

-- Motion can precede streaming and can cross between transient and saved IDs.
local function up(fn,key)
    for i=1,130 do
        local k,f=debug.getupvalue(fn,i)
        if k==key then return f end
    end
    error(key)
end
local resolve=up(props.handle,"resolveIdent")
local pallet="DA_Prop_PlasticPallet"
local function loose(x,label,id)
    local a=crate(x,id)
    a.CurrentVisualizeItem=obj(label)
    return a
end
local tag="@"..class.."@"..pallet
local wood=loose(7000,"DA_Prop_WoodPallet")
local near=loose(7060,pallet)
local function match(id,fp,x)
    return resolve(id,nil,fp,x,0,0,true)
end
assert(match("71",tag,7000):GetOwner()==near and props.alreadyLinked("71"))
assert(not match("ug8",tag,7000),"double claimed a pallet")
local bed=loose(8500,"DA_ItemLoot_Trash_BunkBed_01",123)
assert(match("ug9","@"..class.."@DA_ItemLoot_Trash_BunkBed_01",8500):GetOwner()==bed)
local f=loose(10400,pallet)
local g=loose(10410,pallet)
assert(not match("ug10",tag,10000),"ambiguous distant pile")
local note=up(props.handle,"noteEarly")
net.sender=3
note("ug11","pose",{"prop",1,"ug11",11,12,13,0,0,0,"",.1,tag,12100,0,0})
local e=up(props.retryMoves,"early").ug11
e.ident,e.retry=e.pose,t
note("ug11","pose",{"prop",2,"ug11",42,22,32,0,0,0,"",.2})
note("ug11","release",{"letgo",3,"ug11",400,0,0})
props.retryMoves()
local late=loose(12105,pallet)
local seen={}
net.sender=1
props.handle=function(m)
    assert(net.sender==3)
    seen[m[1]]=m[4]
end
t=t+3
props.retryMoves()
assert(props.alreadyLinked("ug11") and seen.prop==42 and seen.letgo==400 and net.sender==1)
assert(not wood.dead and not near.dead and not late.dead)

local cargo=loose(13000,pallet,301)
local root=obj("root")
local barge,hull=obj("barge"),obj("hull")
cargo.SetActorEnableCollision=function(self,value) self.collision=value end
cargo.RootComponent=root
root.GetOwner=function()return cargo end
root.GetAttachParent=function(self)return self.parent end
root.K2_AttachToComponent=function(self,target)self.parent=target end
root.SetCollisionEnabled=function(self,value)self.collision=value end
root.SetSimulatePhysics=function(self,value)self.sim=value end
root.WakeAllRigidBodies=function(self) self.awake=true end
hull.GetOwner=function()return barge end
hull.GetAddress=function()return 4321 end
hull.SetSimulatePhysics=function()hull.woken=true end
require("boat").isBoat=function(x)return x==barge end
function FName(x)return x end
local attached,welded=props.weldInto(root,hull)
assert(attached and not welded and not hull.woken and cargo.collision and root.collision==1 and not root.sim)
assert(not props.recoverFloor("301",root),"deck cargo was released")
root.parent,cargo.collision=nil,false
assert(props.recoverFloor("301",root))
assert(cargo.collision and root.collision==3 and root.sim and root.awake)

local calls=0
local oldFind,oldStatic,oldAll=require("boat").find,StaticFindObject,FindAllOf
local oldDrop=require("drops").handle
require("boat").find=function(key) assert(key=="id54") return barge end
barge.GetTransform=function() return 1 end
function StaticFindObject() return {TransformLocation=function(_,_,l) return l end} end
function FindAllOf() return {} end
require("drops").handle=function(m)
    assert(m[3]=="uh7" and m[4]:match("/TrashTrash/DA_Prop_PlasticPallet%.DA_Prop_PlasticPallet$"))
    assert(m[13]=="id54" and m[14]==25)
    calls=calls+1
end
props.isHost=false
local lost={sender=1,pose={},ident={[12]=tag}}
props.restorePallet("uh7",lost)
lost.weld={"weld","2","uh7","54","VehicleMesh","25","50","80","0","0","0"}
lost.weldSender=3
props.restorePallet("uh7",lost)
assert(calls==0)
lost.weldSender=1
props.restorePallet("uh7",lost)
props.restorePallet("uh7",lost)
assert(calls==1,"one copy per confirmed weld")
require("boat").find,StaticFindObject,FindAllOf=oldFind,oldStatic,oldAll
require("drops").handle=oldDrop

-- The 0.4.8 log showed 571 repeated repair attempts on one box.
local box={actor=cargo,root=root}
root.GetAddress=function()return 6501 end
root.GetCollisionEnabled=function()return 1 end
root.IsSimulatingPhysics=function()return true end
root.parent=hull
for i=1,571 do props.catchBox(box,i/90) end
assert(not box.attempts,"already attached box was fastened again")
root.parent=nil
root.K2_GetComponentLocation=function()return {X=0,Y=0,Z=0} end
local repairs=0
root.SetCollisionEnabled=function()repairs=repairs+1 end
for i=1,571 do props.catchBox(box,7+i/90) end
assert(repairs>=1 and repairs<=4,"unresponsive physics must back off")
