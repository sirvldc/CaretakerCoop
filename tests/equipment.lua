local gear,anim,interact=require("gear"),require("anim"),require("interact")
local t=1
os.clock=function()return t end
local function yes()return true end
local weapon={IsValid=yes,bEquipped=true,GetAddress=function()return 23 end,CurrentAmmoCount=21,
    IsA=yes,GetEquipmentItem=function()return {IsValid=yes,PoseType=1} end,
    IsReloading=function()return false end,GetInterpStateAmount=function()return .82 end,
    GetAim=function(_,origin,dir) dir.X,dir.Y,dir.Z=1,0,0 end}
local graph={IsValid=yes,GetAddress=function()return 13 end}
local ai={IsValid=yes,GetAddress=function()return 12 end,GetLinkedAnimLayerInstanceByClass=function(_,cls,children) assert(cls and children==true) return graph end}
local lib={InverseTransformDirection=function(_,tr,d)return d end}
function StaticFindObject(path)
    if path=="weapon" then return weapon end
    if path:find("Library") then return lib end
    return {IsValid=yes}
end
gear.activePath="weapon"
local mesh={GetAnimInstance=function()return ai end}
function mesh:LinkAnimClassLayers(cls) self.layer=cls end
function mesh:UnlinkAnimClassLayers(cls) assert(cls==self.layer) self.layer=nil end
local pawn={IsValid=yes,Mesh=mesh,GetTransform=yes,CharacterMovement={},RootComponent={},
    GetActorForwardVector=function()return {X=1,Y=0} end,
    GetActorRightVector=function()return {X=0,Y=1} end}
assert(not anim.unpackEquipment(gear.sampleEquipment(pawn)).shot)
weapon.CurrentAmmoCount=20
local s=gear.sampleEquipment(pawn)
local d=anim.unpackEquipment(s)
assert(d.pose==1 and d.ads==.82 and d.shot.X==1)
weapon.CurrentAmmoCount=30
assert(not anim.unpackEquipment(gear.sampleEquipment(pawn)).shot)
assert(not anim.unpackEquipment("1,1,1,1,1,0") and not anim.unpackEquipment("1,2,1"))
local copy=anim.create()
copy.init({},function()end)
local shots=0
interact.fire=function(_,p,v) assert(p==pawn and v.X==1) shots=shots+1 end
local function apply(seq,data)
    t=t+.1
    copy.handle({"anim",seq,0,0,0,"G",0,"-",data})
    copy.applyPawn(pawn,nil,0,false)
end
apply(1,s)
assert(mesh.layer and graph.PoseType==1 and graph.ADSAmount==.82 and shots==1)
apply(1,s)
assert(shots==1)
apply(2,"2,0,1")
assert(graph.PoseType==2 and graph.ADSAmount==0 and shots==1)
local tr={Translation={X=1,Y=2,Z=3},Rotation={X=0,Y=0,Z=0,W=1}}
graph.IKOffset,graph.RecoilTransform=tr,tr
graph.EquipmentOffset=tr.Translation
graph.LHandIKMultiplier=.75
local rig=anim.rig(ai,s)
local state=assert(anim.parseRig(rig))
assert(state.LHandIKMultiplier==.75 and state.RecoilTransform.Translation.Z==3)
assert(not anim.parseRig(rig..",0") and not anim.parseRig("nan,"..rig))
apply(3,"-")
assert(not mesh.layer)

local copyGear=gear.create()
local function noop()end
copyGear.init({},noop,noop,os.clock,function()return pawn end)
function Rot()return {}end
function FName(s)return s end
function pawn:GetAddress()return 700 end
local built,deleted=0,0
local pool={}
function pawn:AddComponentByClass()
    built=built+1
    local k="obj"..built
    pool[k]={GetFullName=function()return "Mesh "..k end,IsValid=yes,SetStaticMesh=noop,
        K2_AttachToComponent=noop,K2_SetRelativeLocationAndRotation=noop,SetRelativeScale3D=noop,
        SetCollisionEnabled=noop,SetComponentTickEnabled=noop,IsComponentTickEnabled=yes,
        SetVisibility=function(self,v) self.visible=v end,
        K2_DestroyComponent=function(self) deleted=deleted+1 end}
    return pool[k]
end
function StaticFindObject(path) return pool[path] or {IsValid=yes,IsA=yes} end
local item="S,/Game/Rifle.Rifle,hand_r,0,0,0,0,0,0,1,1,1,"
for n=1,500 do
    t=t+.1
    copyGear.handle({"gear",2*n,item})
    copyGear.show()
    assert(pool.obj1.visible~=false)
    copyGear.handle({"gear",2*n+1,"-"})
    copyGear.handle({"gear",2*n,item})
    copyGear.show()
    assert(pool.obj1.visible==false)
end
assert(built==1 and deleted==0)
t=t+12
copyGear.show()
assert(deleted==1)
