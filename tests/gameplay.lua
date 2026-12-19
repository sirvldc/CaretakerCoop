-- Exercise the shipped handlers with small reflected-object stand-ins.
local function valid() return true end
local function nothing() end
local sent={}
local net={slot=2,sender=1,send=function(...) sent[#sent+1]={...} return true end}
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
    GetClass=function() return named("BP_Inventory_Crate") end,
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

local function blueprint()
    local function loc()return {X=0,Y=0,Z=0} end
    function Rot() return {} end
    function RotP() return 0 end
    owner.K2_GetActorLocation,owner.K2_GetActorRotation=loc,loc
    owner.FabricationItemOrPattern=item
    owner.VoyageFabricator={CalculateFabricationRequirements=function(_,_,r)
        r.ItemsRequired={[item]=13}
    end}
    local find=StaticFindObject
    function StaticFindObject(path) if path=="Crate" then return owner end return find(path) end
    function FindObjects(_,cls) return cls=="BP_Location_Fabricator_C" and {owner} or {} end
    return loc
end

if regression then
    local t=10
    local function clock()return t end
    if regression=="crate" then
        local boxes=require("boxes")
        boxes.init(net,nothing,player,clock,props,false)
        boxes.handle({"boxs","1","22","/Game/I.I=10"})
        counts=7 -- withdrew three just as another player added two
        boxes.handle({"boxs","2","22","/Game/I.I=12"})
        assert(counts==9,"snapshot erased unpolled withdrawal")
        local req=sent[#sent]
        assert(req[1]=="boxd" and req[3]=="/Game/I.I=-3" and req[4])
        counts=10
        boxes.handle({"boxs","3","22","/Game/I.I=9",req[4]})
        assert(counts==10 and sent[#sent][3]=="/Game/I.I=1","lost second edit")
        boxes.handle({"boxs","4","22","/Game/I.I=10",sent[#sent][4]})
        boxes.handle({"boxs","3","22","/Game/I.I=9",req[4]})
        assert(counts==10,"stale reply")
        counts=9
        boxes.handle({"boxs","5","22","/Game/I.I=10"})
        local ack=sent[#sent][4]
        boxes.handle({"boxs","7","22","/Game/I.I=6","3:15"})
        boxes.handle({"boxs","6","22","/Game/I.I=9",ack})
        assert(counts==6,"lost newer host state while waiting for own receipt")
    elseif regression=="helm" then
        local boat=require("boat")
        boat.init(net,nothing,player,clock,true)
        local function drive(slot,seq,x,driving)
            net.sender=slot
            local m={"boat",tostring(seq),"id10",x,"1","2","0","30","0","1","0","0","0","0",driving or "1","12","0","0"}
            boat.handle(m)
            return boat.ownerSlot.id10
        end
        assert(drive(2,100,"5000")==2)
        assert(drive(3,1,"bad")==2,"invalid packet took helm")
        assert(drive(3,2,"5050")==2,"second driver displaced active driver")
        assert(drive(2,1,"5050","0")==2)
        assert(drive(3,3,"5100")==2,"stale idle packet cleared helm")
        t=t+2
        assert(drive(3,4,"5140")==3,"timed out helm")
        boat.reset()
        assert(not boat.ownerSlot.id10,"old world owner")
    elseif regression=="quest" then
        local q=require("quests")
        local done,ready=0,false
        local asset=named("Quest01")
        local function wrap(x)return {get=function()return x end} end
        local state={Status=4,TaskProgress={ForEach=nothing}}
        local map={ForEach=function(_,f)f(wrap({PrimaryAssetName=asset:GetFName()}),wrap(state))end}
        pc.PlayerState=named("P",{PlayerGameProgress={Quests={QuestState=map}}})
        function FindObjects()return ready and {asset} or {} end
        function FindFirstOf()
            return named("Sub",{CompleteQuest=function()
                done=done+1
                if done==1 then return false end
                state.Status=6
                return true
            end})
        end
        q.init(net,nothing,player)
        q.handle({"questdone","1","Quest01"})
        q.tick(0)
        ready=true
        for i=1,5 do q.tick(i*4) end
        assert(state.Status==6,"lost completion during streaming or failed call")
        q.handle({"questdone","2","Quest01"})
        assert(done==2,"awarded twice")
    elseif regression=="materials" then
        local b=require("build")
        b.init(net,nothing,clock,props,nothing,player)
        b.handle({"givemat","7","blueprint","/Game/I.I=3","9"})
        assert(counts==10,"unsolicited materials")
        local loc=blueprint()
        props.isHost=true
        net.to=function(...) sent[#sent+1]={...} return true end
        b.nearest=function(_,tried) return tried[2] and 3 or 2,100 end
        b.tick()
        local r=assert(sent[#sent])
        assert(r[1]==2 and r[2]=="needmat" and r[4]=="/Game/I.I=3")
        net.sender=2
        b.handle({"givemat","8","22","",r[6]})
        t=t+3
        b.tick()
        r=sent[#sent]
        assert(r[1]==3,"second helper starved")
        local answer={"givemat","9","22","/Game/I.I=3",r[6]}
        b.handle(answer)
        net.sender=3
        b.handle({"givemat","10","22","/Game/I.I=4",r[6]})
        assert(counts==10,"wrong donor or excess")
        local inventory=pc.GetInventoryComponent
        pc.GetInventoryComponent=function()return nil end
        b.handle(answer)
        b.handle(answer)
        assert(counts==10,"credited non-existent pack")
        pc.GetInventoryComponent=inventory
        local add=inv.AddItems
        inv.AddItems=function(_,items)counts=counts+math.min(1,items[item]) end
        t=t+2
        b.tick()
        b.tick()
        assert(counts==11,"partial pack or retry backoff")
        b.handle(answer)
        inv.AddItems=add
        t=t+2
        b.tick()
        b.handle(answer)
        assert(counts==13,"failed or replayed valid transfer")
        props.isHost=false
        pc.Pawn=named("Pawn",{K2_GetActorLocation=loc})
        net.to=function()return false end
        t=t+6
        b.handle({"needmat","11","22","/Game/I.I=3","","12"})
        assert(counts==13,"queue failure spent materials")
        t=t+6
        net.to=function()return true end
        b.handle({"needmat","12","22","/Game/I.I=3","","13"})
        t=t+6
        b.handle({"needmat","13","22","/Game/I.I=3","","13"})
        assert(counts==10,"replayed debit")
    else error(regression) end
    return
end

if seat then
    local link=require("bridge")
    link.init(profile)
    local host=seat==1
    local crew,boat=require("crew"),require("boat")
    local boxes,machines,power=require("boxes"),require("machines"),require("power")
    function LoopInGameThreadWithDelay() end
    local time=10
    local function clock()return time end
    local loc=blueprint()
    local build=require("build")
    props.isHost=host
    pc.Pawn.K2_GetActorLocation,pc.Pawn.IsValid=loc,valid
    owner.GetClass=function() return named("BP_Inventory_Crate") end
    inv.GetOwner=function()return owner end
    local find=StaticFindObject
    function StaticFindObject(path) if path=="Box" then return inv end return find(path) end
    require("native").all=function()return {inv} end
    boat.init(link,nothing,player,clock,host)
    boxes.init(link,nothing,player,clock,props,host)
    build.init(link,nothing,clock,props,nothing,player)
    build.nearest=crew.nearest
    replies,received=0,0
    carried,shortages=5,0
    local shortageTags={}
    local pack=named("Pack",{
        GetAllItems=function() return {item} end,
        GetNumItems=function()return carried end,
        RemoveItem=function(_,it,n)assert(it==item and n<=carried) carried=carried-n return n end
    })
    function withdrawing()
        pc.GetInventoryComponent=function()return pack end
        edit(0)
    end
    function receiptCount()
        local n=0
        for _ in pairs(crateReceipts or {}) do n=n+1 end
        return n
    end
    function stallReceipt()
        time=time+20
        boxes.tick()
        link.flush()
    end
    function take(n)
        assert(counts>=n)
        carried=carried+n
        edit(-n)
    end
    function edit(delta)
        counts=counts+delta
        time=time+1
        boxes.tick()
        link.flush()
    end
    function construct(initial)
        pc.GetInventoryComponent=function()return inv end
        if initial then
            counts=initial
            for id,p in pairs(crew.peers) do
                p.actor=named("Helper",{K2_GetActorLocation=function()return {X=id*100,Y=0,Z=0} end})
            end
        end
        time=time+3
        build.tick()
        link.flush()
    end
    machines.init(link,nothing,player,os.clock,props,boxes,host)
    power.init(link,nothing,player,os.clock,props,nothing,host,nothing)
    crew.init(seat,nothing,player,boxes,nothing)
    function emit(kind,...)
        assert(link.send(kind,...))
        link.flush()
    end
    function deliverCorrection()
        if not delayed then return end
        link.sender=1
        boxes.handle(delayed)
        delayed=nil
    end
    function pull()
        link.read(function(id,m)
            if m[1]=="joined" then return end
            if m[1]=="left" then boat.releaseSlot(id) end
            link.sender=id
            if m[1]=="boxshort" then
                -- A retry can repeat an earlier receipt while another
                -- player's withdrawal is still in flight.
                if not shortageTags[m[4]] then
                    shortageTags[m[4]]=true
                    shortages=shortages+1
                end
                if delayCorrection then delayed=m return end
            end
            if m[1]=="boxs" then
                received=received+1
                if m[5] and m[5]:match("^[234]:%d+$") then
                    crateReceipts=crateReceipts or {}
                    crateReceipts[m[5]]=true
                end
            end
            if m[1]=="givemat" then replies=replies+1 end
            if boat.handle(m) or build.handle(m) then return end
            assert(crew.receive(id,m) or boxes.handle(m) or machines.handle(m) or power.handle(m),m[1])
        end,function(fmt,...) error(string.format(fmt,...)) end)
        link.flush()
    end
    -- Inspect the samples consumed by the hull follower, without exposing
    -- an extra API in the mod or introducing test events on the wire.
    function hull()
        for i=1,100 do
            local name,tableRef=debug.getupvalue(boat.handle,i)
            if name=="remote" then
                local r=tableRef.boat1
                if not r then return end
                local q=r.buf[#r.buf]
                assert(#r.buf<=30)
                return q.x,q.y,q.yaw,r.v.X,r.throttle,r.steer,r.driving,r.anchors
            end
        end
        error("missing hull buffer")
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
do
    net.sender=2
    local take={"boxd","2","22","/Game/I.I=-1","2:1"}
    boxes.handle(take)
    boxes.handle(take)
    assert(counts==6,"duplicate withdrawal")
    net.sender=3
    boxes.handle({"boxd","3","22","/Game/I.I=-1","2:2"})
    assert(counts==6,"forged withdrawal")
    net.sender=1
    counts=7
    boxes.reset() -- new guest world, independent inventory baseline
end
boxes.init(net,nothing,player,os.clock,props,false)
assert(boxes.handle({"boxs","2","22","/Game/I.I=4"}))
assert(counts==4)
local machines=require("machines")
machines.init(net,nothing,player,os.clock,props,boxes,false)
assert(machines.handle({"fabq","3","22","/Game/I.I","2"}))
assert(jobs==2 and counts==4,"craft mirror should not double spend")
assert(machines.handle({"fabx","4","22","all","0"}))
assert(jobs==0 and counts==4)
do
    local q,material=fab.QueueItem,9
    local source=named("extra",{
        GetAddress=function()return 3 end,GetAllItems=function()return {item} end,
        GetNumItems=function()return material end,
        AddItems=function(_,items)material=material+items[item] return items[item] end})
    fab.CurrentInventories=setmetatable({[1]=inv,[3]=source,[4]=source,
        GetArrayNum=function()return 4 end},{__index=function()error("expired weak slot")end})
    fab.QueueItem=function(...) q(...) material=material-3 end
    assert(machines.handle({"fabq","5","22","/Game/I.I","1"}))
    assert(jobs==1 and material==9 and counts==4,"stale slot interrupted refund")
    fab.CurrentInventories,fab.QueueItem=list,q
    machines.handle({"fabx","6","22","all","0"})
end

local power=require("power")
power.init(net,nothing,player,os.clock,props,nothing,false,nothing)
assert(power.handle({"mstate","5","i22","2"}) and state==2)
assert(power.handle({"mstates","6","i22=3"}) and state==2) -- enum sentinel
assert(power.handle({"mstates","7","i22=0"}) and state==0)
local savedSetter=module.SetDesiredModuleState
local writes=0
module.SetDesiredModuleState=function(_,s) writes=writes+1 state=s end
local crate=owner.GetClass
owner.GetClass=function() return named("BP_Module_Fabricator_C") end
assert(power.handle({"mstates","8","i22=1"}) and state==2)
for i=1,229 do
    state=i%2+1
    assert(power.handle({"mstate",tostring(i+8),"i22",tostring(3-state)}))
end
assert(writes==1,"standby and running should not keep toggling the machine")
assert(power.handle({"mstate","238","i22","0"}) and state==0 and writes==2)
owner.GetClass=crate
module.SetDesiredModuleState=savedSetter
local originalClass=owner.GetClass
owner.GetClass=function() return named("BP_Equipment_Headlight_C") end
assert(power.handle({"mstate","239","i22","2"}) and state==0)
assert(power.handle({"mstates","240","i22=1"}) and state==0)
owner.GetClass=originalClass
local build=require("build")
build.init(net,nothing,os.clock,props,nothing,player)
assert(build.handle({"givemat","7","blueprint","/Game/I.I=3"}) and counts==4)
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
assert(quests.handle({"questdone","8","Quest01"}) and completed==0) -- wait for an active journal entry
local boat=require("boat")
boat.init(net,nothing,player,os.clock,true)
net.sender=2
boat.handle({"bclaim","1","id10"})
net.sender=3
boat.handle({"bclaim","1","id11"})
boat.releaseSlot(2)
assert(not boat.ownerSlot.id10 and boat.ownerSlot.id11==3)
