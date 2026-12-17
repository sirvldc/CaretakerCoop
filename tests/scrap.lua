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
props.init({send=function(...) sent[#sent+1]={...} end},function(fmt,...)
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
