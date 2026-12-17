-- UE4SS can keep hooks and scheduled callbacks after Unreal unloads a world.
-- Never look up a field (including IsValid) on an actor from that world.
local M={epoch=1,paused=false,loading=false}
local keys,callbacks={},{}
function M.bind(fn)
    local generation,id=M.epoch,#callbacks+1
    callbacks[id]=fn
    return function(...)
        if M.epoch==generation and not M.loading and not M.paused then return callbacks[id](...) end
    end
end
function M.hook(name,before,after)
    if after then return RegisterHook(name,M.bind(before),M.bind(after)) end
    return RegisterHook(name,M.bind(before))
end
function M.delay(ms,fn)
    local generation=M.epoch
    return ExecuteInGameThreadWithDelay(ms,function(...)
        if generation==M.epoch and not M.loading and not M.paused then return fn(...) end
    end)
end
function M.loop(ms,fn) return LoopInGameThreadWithDelay(ms,M.bind(fn)) end
function M.begin(fn) return RegisterBeginPlayPostHook(M.bind(fn)) end
function M.finish(fn) return RegisterEndPlayPreHook(M.bind(fn)) end
function M.key(code,fn)
    if not keys[code] then
        RegisterKeyBind(code,function()
            local k=keys[code]
            if k.epoch==M.epoch and not M.loading then k.fn() end
        end)
    end
    keys[code]={fn=fn,epoch=M.epoch}
end
function M.retire()
    M.epoch=M.epoch+1
    callbacks={}
    M.loading=true
    M.paused=false
end
function M.fresh()
    -- Keep transport order, the profile and key bindings across map changes.
    for name in ("alone anim boat boxes build crew doors drops gear generator hud interact inv ladders machines npc ocean paint peerinv persist power prog props quests questworld recovery repair session swarms terminals vehicles weather"):gmatch("%S+") do
        package.loaded[name]=nil
    end
    M.loading=false
    M.paused=false
end
return M
