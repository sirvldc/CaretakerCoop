-- Exercise the shipped handlers with small reflected-object stand-ins.
local function valid() return true end
local function nothing() end
local sent={}
local net={send=function(...) sent[#sent+1]={...} end}
local function named(name,t)
    t=t or {}
    t.IsValid=valid
    t.GetFullName=function() return "Object "..name end
    t.GetFName=function() return {ToString=function()return name end} end
    return t
end
local item=named("/Game/I.I")
local counts=10
local inv=named("Box",{
    GetAllItems=function() return counts==0 and {} or {item} end,
    GetNumItems=function(_,i) assert(i==item) return counts end,
    GetTotalNumItems=function()return counts end,GetNumOccupiedSlots=function()return 1 end,
    AddItems=function(_,items)counts=counts+items[item] return items[item] end,
    RemoveItem=function(_,i,n)assert(i==item) local give=math.min(n,counts) counts=counts-give return give end,
    GetAddress=function()return 1 end,
})
local state=0
local module=named("Light",{GetDesiredModuleState=function()return state end,SetDesiredModuleState=function(_,s)state=s end})
local jobs=0
local list={ForEach=nothing,GetArrayNum=function()return 0 end}
local fab=named("Fabricator",{CurrentInventories=list,CurrentVaults=list,
    QueueItem=function(_,i,n) assert(i==item) jobs=jobs+n counts=counts-n end,
    GetQueueLength=function()return jobs end,
    RemoveAllFromQueue=function()jobs=0 end})
local persistent=named("Save",{PersistentUniqueId=22})
local owner=named("Crate",{
    GetComponentByClass=function(_,cls)
        if cls:find("InventoryComponent") then return inv end
        if cls:find("FabricatorComponent") then return fab end
        if cls:find("PersistentActorComponent") then return persistent end
        if cls:find("ModuleComponent") then return module end
    end
})
persistent.GetOwner=function()return owner end
local pc={Pawn={K2_GetComponentsByClass=function()return {inv} end},GetInventoryComponent=function()return inv end}
local props={findById=function(id)assert(id=="22")return persistent end,wire=function(id)return id end}
local function player()return pc end
function StaticFindObject(p) if p=="/Game/I.I" then return item end return p end

if seat then
    local link=require("bridge")
    link.init(profile)
    local host=seat==1
    local crew,boat=require("crew"),require("boat")
    local boxes,machines,power=require("boxes"),require("machines"),require("power")
    boxes.init(link,nothing,player,os.clock,props,host)
    machines.init(link,nothing,player,os.clock,props,boxes,host)
    power.init(link,nothing,player,os.clock,props,nothing,host,nothing)
    crew.init(seat,nothing,player,boxes,nothing)
    function emit(kind,...)
        assert(link.send(kind,...))
        link.flush()
    end
    function pull()
        link.read(function(id,m)
            if m[1]=="joined" then return end
            if m[1]=="left" then boat.releaseSlot(id) end
            if m[1]=="bclaim" then boat.fromSlot(id,m) return end
            assert(crew.receive(id,m) or boxes.handle(m) or machines.handle(m) or power.handle(m),m[1])
        end,function(fmt,...) error(string.format(fmt,...)) end)
        link.flush()
    end
    function snapshot()
        local n=0
        for id,p in pairs(crew.peers) do
            local q=p.history[#p.history]
            if q then
                assert(q.x==id*10 and q.deck=="boat1")
                n=n+1
            end
        end
        return n,counts,jobs,state,boat.ownerSlot.boat1
    end
    return
end

local boxes=require("boxes")
boxes.init(net,nothing,player,os.clock,props,true)
assert(boxes.handle({"boxd","1","22","/Game/I.I=-3"}))
assert(counts==7 and sent[1][1]=="boxs" and sent[1][3]=="/Game/I.I=7")
boxes.init(net,nothing,player,os.clock,props,false)
assert(boxes.handle({"boxs","2","22","/Game/I.I=4"}))
assert(counts==4)
local machines=require("machines")
machines.init(net,nothing,player,os.clock,props,boxes,false)
assert(machines.handle({"fabq","3","22","/Game/I.I","2"}))
assert(jobs==2 and counts==4,"craft mirror should not double spend")
assert(machines.handle({"fabx","4","22","all","0"}))
assert(jobs==0 and counts==4)

local power=require("power")
power.init(net,nothing,player,os.clock,props,nothing,false,nothing)
assert(power.handle({"mstate","5","i22","2"}) and state==2)
assert(power.handle({"mstates","6","i22=3"}) and state==3)
local build=require("build")
build.init(net,nothing,os.clock,props,nothing,player)
assert(build.handle({"givemat","7","blueprint","/Game/I.I=3"}) and counts==7)
local completed=0
local quest=named("Quest01")
function FindObjects(_,cls) if cls=="VoyageQuest" then return {quest} end return {} end
function FindFirstOf(cls)
    if cls=="VoyageQuestSubsystem" then
        return {IsValid=valid,CompleteQuest=function(_,controller,q) assert(controller==pc and q==quest) completed=completed+1 return true end}
    end
end
local quests=require("quests")
quests.init(net,nothing,player)
assert(quests.handle({"questdone","8","Quest01"}) and completed==1)
local boat=require("boat")
boat.fromSlot(2,{"bclaim","1","id10"})
boat.fromSlot(3,{"bclaim","1","id11"})
boat.releaseSlot(2)
assert(not boat.ownerSlot.id10 and boat.ownerSlot.id11==3)
