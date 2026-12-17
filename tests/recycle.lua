-- Exercise the real synchronizer against a task whose completion call is a no-op.
local q = require("quests")
local id = "DA_Quest_Main_NEW_Rags_to_Riches"
local function valid() return true end
local function wrap(x) return {get=function() return x end} end
local name = {ToString=function() return id end}
local asset = {IsValid=valid, GetFName=function() return name end,
    GetFullName=function() return "VoyageQuest "..id end,
    TasksArray={ForEach=function() end}}
local owner="/Game/Maps/VoyageWorld2.VoyageWorld2:VoyageQuestSubsystem_1.VoyageQuestObject_3"
local function logic(i,path,count)
    return {TaskIndex=i, IsValid=valid, Required=10, TotalRecycled=count,
        GetFullName=function() return "BP_QuestLogic_Recycle_C "..path..".BP_QuestLogic_Recycle_C_99" end}
end
local iron,plastic,rubber,template=logic(0,owner,15),logic(1,owner,0),logic(2,owner,0),logic(1,"/Game/Asset",0)
local obj={IsValid=valid, GetFullName=function() return "VoyageQuestObject "..owner end,
    IsTaskCompleted=function(_,i) return i==0 end}
function FindObjects() return {asset} end
function FindAllOf() return {iron,plastic,rubber,template} end
function FindFirstOf()
    return {IsValid=valid, GetQuestObject=function() return obj end, CompleteTask=function() return true end}
end
local state={Status=4,TaskProgress={ForEach=function() end}}
local map={ForEach=function(_,f) f(wrap({PrimaryAssetName=name}),wrap(state)) end}
local pc={PlayerState={IsValid=valid,PlayerGameProgress={Quests={QuestState=map}}}}
local sent={}
q.init({send=function(kind,i,n)
    assert(kind=="recycle")
    sent[i]=n
    return true
end},function() end,function() return pc end)
q.tick(0)
assert(sent[0]==10 and iron.TotalRecycled==15 and sent[1]==0)
for _,n in ipairs({"4","2","4","99","-1","1.5","bad"}) do
    assert(q.handle({"recycle","1","1",n}))
end
q.tick(4)
assert(plastic.TotalRecycled==4 and sent[1]==4 and template.TotalRecycled==0)
sent={}
q.tick(20)
assert(sent[1]==4 and sent[2]==0)
q.handle({"questtask","2",id,"1"})
q.tick(24)
assert(plastic.TotalRecycled==10 and sent[1]==10 and rubber.TotalRecycled==0)
q.reset()
plastic.TotalRecycled=0
q.tick(28)
assert(plastic.TotalRecycled==0 and sent[1]==0)
