-- Exercise both records created for a removal before its actor arrived.
local props,power=require("props"),require("power")
local t=0
local function clock()return t end
local function noop()end
local net={sender=1}
props.init(net,noop,noop,clock)
power.init(net,noop,noop,clock,props)
local function state(fn)
    local result={}
    for i=1,130 do
        local name,tab=debug.getupvalue(fn,i)
        if not name then break end
        result[name]=tab
    end
    return result
end
local function count(tab)
    local n=0
    for _ in pairs(tab) do n=n+1 end
    return n
end
local items=state(props.pruneTransient)
local cables=state(power.pruneTransient)
local views=state(power.retireLead)
for i=1,600 do
    t=i
    local id="h-"..i
    items.goneAt[id]=t
    props.missingGoneHook(id)
    props.retryMoves()
    power.pruneTransient(t)
    assert(props.removed(id) and cables.goneEarly["i"..id]==t)
    if i>30 then assert(props.removed("h-"..(i-29))) end
end
assert(count(items.goneAt)<=35 and count(cables.goneEarly)<=35)
items.boundsCache[1]={at=t}
items.lastReweld.a=t
items.missing.a=true
cables.givenAway.a=t+5
cables.shapeSkip.a=t+60
cables.applyingCable.a=t+3
cables.shapeSent.a={at=t}
t=t+6
props.retryMoves()
power.pruneTransient(t)
assert(not items.boundsCache[1] and not items.lastReweld.a and not items.missing.a)
assert(not cables.applyingCable.a and not cables.givenAway.a)
assert(cables.shapeSkip.a and cables.shapeSent.a)
t=t+60
props.retryMoves()
power.pruneTransient(t)
assert(not next(items.goneAt) and not next(cables.goneEarly))
assert(not cables.shapeSkip.a and not cables.shapeSent.a)
views.shapeLast.wire={sender=1}
views.shapeBuilt.wire={}
views.shapeWanted.wire={pts=views.shapeLast.wire}
views.shapeLogged.wire=true
assert(power.advanceLead(1,"wire",10,"shape"))
power.retireLead("wire",2)
assert(views.shapeLast.wire and views.shapeWanted.wire)
power.retireLead("wire",1)
assert(not views.shapeLast.wire and not views.shapeBuilt.wire)
assert(not views.shapeWanted.wire and not views.shapeLogged.wire)
assert(not power.advanceLead(1,"wire",9,"shape"))

-- Heap alignment must not put every actor in the same frame.
local batch={slots={},assigned=0}
local actors,seen={},{}
local function cable(n)
    return {GetAddress=function()return n*1024 end,IsValid=function()return true end,
            GetFullName=function()return "lead"..n end}
end
for n=1,24 do actors[n]=cable(n) end
for slice=0,3 do
    local group=power.cableSlice(batch,actors,slice)
    assert(#group==6)
    for _,actor in ipairs(group) do assert(not seen[actor]) seen[actor]=true end
    table.insert(actors,1,table.remove(actors))
end
assert(count(seen)==24)
local fresh=cable(25)
assert(power.cableSlice({slots={},assigned=0},{fresh},3)[1]==fresh)

local missing={IsValid=function()return false end}
for i=1,1000 do
    local peer,id="h"..i,tostring(i)
    props.alias(peer,id,missing)
    props.retiredAlias[peer]={id=id,at=t}
end
props.alias("h57","57",{IsValid=function()return true end})
props.pruneTransient(t+31)
assert(props.isCopy("57") and not props.isCopy("56") and not next(props.retiredAlias))
