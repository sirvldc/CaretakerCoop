local t,manual,requests,pending,ok=1,nil,0,false,true
os.clock=function()return t end
function RegisterKeyBind(key,fn) if key==8 then manual=fn end end
local session=require("session")
local bridge=require("bridge")
local function noop()end
session.start("test1","host",noop)
bridge.status,bridge.flush=noop,noop
require("recovery").tick=noop
require("props").checkpoint=noop
local svc={IsValid=function()return true end,HasPendingSaveGame=function()return pending end}
function svc:RequestSaveGame(key)
    assert(key=="CC_Checkpoint")
    requests=requests+1
    return ok
end
function FindAllOf(k) if k=="VoyageGameStateSubsystem" then return {svc} end return {} end
local function check(time,count)
    t=time
    session.tick()
    assert(requests==count,t.." requests "..requests)
end
check(30,0)
check(32,1)
check(93,1)
check(331,1)
check(333,2)
manual()
check(345,3)
check(634,3)
pending=true
check(647,3)
pending=false
ok=false
check(659,4)
ok=true
check(671,5)
check(970,5)
check(972,6)
