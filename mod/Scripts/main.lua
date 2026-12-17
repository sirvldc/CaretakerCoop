local U = require("UEHelpers")
local system = U.GetKismetSystemLibrary()
local cmd = system:GetCommandLine():ToString()
local function log(fmt,...) print("[CaretakerCoop] "..string.format(fmt,...).."\n") end
local profile = cmd:match("%-ccProfile=([%w_]+)")
if not profile then log("Inactive in standard launch") return end
local role = cmd:match("%-ccRole=(%a+)")
local probe = cmd:find("-ccProbe",1,true)
-- Steam can restart Voyage with the previous command line after a
-- crash. The bridge has already exited and stale mailbox data must not
-- open a disconnected copy. Launcher.prepare clears stop for a new run.
if not probe then
    local stopped=io.open("ue4ss/Mods/CaretakerCoop/io/"..profile.."/stop","rb")
    if stopped then
        stopped:close()
        log("Session ended. Exit Voyage and rejoin through CaretakerCoop.")
        return
    end
end
local t, travel, seen, world, session = 0,false,false,nil,nil
local life=require("lifetime")
local map,loading,needsFresh
local function leave()
    if not session then return end
    life.retire()
    session,world,map,needsFresh=nil,nil,nil,true
    log("world unloading, callbacks suspended")
end
if RegisterLoadMapPreHook and RegisterLoadMapPostHook then
    RegisterLoadMapPreHook(function() loading=true leave() end)
    RegisterLoadMapPostHook(function() loading=false end)
    log("map transition guards armed")
end
local function tick()
    if loading then return end
    t=t+1
    if not seen then
        local saved = system:GetProjectSavedDirectory():ToString():gsub("\\","/")
        if not saved:lower():find("/caretakercoop/"..profile:lower().."/saved/",1,true) then
            log("Refusing non-isolated directory %s",saved)
            return true
        end
        log("engine %s, saved %s",system:GetEngineVersion():ToString(),saved)
        seen=true
        local lib=StaticFindObject("/Script/Voyage.Default__VoyageBlueprintLibrary")
        local v=lib:GameGameVersion()
        log("game %d.%d.%d.%d",v.MajorVersion,v.MinorVersion,v.PatchVersion,lib:GetBuildNumber())
    end
    local pc=U.GetPlayerController()
    if not pc or not pc:IsValid() then return end
    local level=U.GetGameplayStatics():GetCurrentLevelName(pc,true):ToString()
    if t%600==0 then log("level %s, tick %d",level,t) end
    if level=="Empty" and t>=100 and not travel then
        travel=true
        local slot="CC_World"
        local save=U.GetGameplayStatics():LoadGameFromSlot(slot,0)
        if not save or not save:IsValid() then log("No CC_World save") return true end
        local ok=U.GetGameInstance():TravelToWorldWithSaveGame("VoyageWorld2",save,slot,{InternalId=0})
        log("travel requested %s",tostring(ok))
    end
    if level~="VoyageWorld2" then
        if world then leave() world=nil end
        return
    end
    local pawn=pc.Pawn
    if not pawn or not pawn:IsValid() then return end
    local current=pc:GetWorld():GetAddress()
    if map and current~=map then leave() end
    map=current
    world=world or os.clock()
    if os.clock()-world<8 then return end
    if probe then
        log("pawn %s",pawn:GetFullName())
        local p=pawn:K2_GetActorLocation()
        log("location %.1f %.1f %.1f",p.X,p.Y,p.Z)
        DumpAllObjects()
        GenerateSDK()
        log("World diagnostics complete")
        return true
    end
    if not session then
        if needsFresh then life.fresh() needsFresh=nil end
        session=require("session")
        session.start(profile,role,log)
    end
    session.tick()
end
-- Keep world scans at their original cadence. Service the mailbox and
-- send movement independently so a frame need not wait for the next scan.
local errors,done=0,false
LoopInGameThreadWithDelay(8,function()
    if session and not done then
        local ok,err=pcall(session.fast)
        if not ok and not session.fastError then log("movement error %s",tostring(err)) session.fastError=true end
    end
end)
LoopInGameThreadWithDelay(50,function()
    if done then return end
    local ok,result=pcall(tick)
    if ok then done=result==true return end
    errors=errors+1
    if errors<=8 or errors%200==0 then log("error %s",tostring(result)) end
end)

