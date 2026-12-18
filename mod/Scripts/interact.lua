-- GPL-3.0. Relay visual targets only. Never invoke any use, damage or pickup
-- functions on behalf of the other player.
local M={}
local alive=require("alive")
local kml="/Script/Engine.Default__KismetMathLibrary"
local fxRoot="/Game/ModulesAnimations/MultiTool/"
local systems={NS_Dismantle_Grind_Sparks=true,NS_Scan_Beam=true}
for _,suffix in ipairs({"Plastic","Fabric","Rubber","BoltsAndNuts"}) do
    systems["NS_Grind_"..suffix]=true
    systems["NS_Dismantled_"..suffix.."Pieces"]=true
    systems["NS_Dismantle_Grind_"..suffix]=true
end
local copies={}
local function num(s,limit)
    local n=tonumber(s)
    if n and n==n and math.abs(n)<=limit then return n end
end
local function unit(x) return math.max(0,math.min(1,tonumber(x) or 0)) end
local function origin(pawn) return pawn:K2_GetActorLocation() end
local function distance2(a,b)
    return (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2
end
-- Some blueprint targets are in component space and others in world space.
-- Resolve the latter relative to the sender so a moving deck stays aligned.
local function vector(p,v,world)
    if not v then return "-" end
    local mode="l"
    if world or distance2(origin(p),v)<550^2 then
        v=StaticFindObject(kml):InverseTransformLocation(p:GetTransform(),v)
        mode="w"
    end
    if not (num(v.X,600) and num(v.Y,600) and num(v.Z,600)) then return "-" end
    return string.format("%s,%.1f,%.1f,%.1f",mode,v.X,v.Y,v.Z)
end
local function transform(p,t)
    if not t then return "-" end
    local xyz=vector(p,t.Translation)
    if xyz=="-" then return "-" end
    local q=t.Rotation
    return string.format("%s,%.4f,%.4f,%.4f,%.4f",xyz,q.X,q.Y,q.Z,q.W)
end
local function hand(ai,p,i)
    if #ai.UseHand>=i and #ai.HandTransform>=i and ai.UseHand[i] then return transform(p,ai.HandTransform[i]) end
    return "-"
end
local lastProbe,source=-100,nil
local function effect(p,now)
    local function active(c)
        if not alive.of(c) or copies[c:GetAddress()] or not c:IsActive() then return end
        local asset=c:GetAsset()
        if not alive.of(asset) then return end
        local name=asset:GetFName():ToString()
        if not systems[name] then return end
        if distance2(c:K2_GetComponentLocation(),origin(p))<=500^2 then
            source=c
            return name
        end
    end
    local name=active(source)
    if not name and now-lastProbe>.25 then
        lastProbe,source=now,nil
        name=active(p.HandRNiagara) or active(p.HandLNiagara)
        if not name then
            for _,c in ipairs(FindAllOf("NiagaraComponent") or {}) do
                name=active(c)
                if name then break end
            end
        end
    end
    if name then return name,vector(p,source:K2_GetComponentLocation(),true) end
    return "-","-"
end
function M.sample(p,ai,t)
    local ok,fx,where=pcall(effect,p,t)
    if not ok then fx,where="-","-" end
    local function read(fn,...)
        local good,value=pcall(fn,...)
        return good and value or "-"
    end
    local a,b=read(hand,ai,p,1),read(hand,ai,p,2)
    local grab,reach=unit(ai.GrabWeight),unit(ai.ReachAlpha)
    local pitch=math.max(-90,math.min(90,tonumber(ai.Pitch) or 0))
    local ladder,height="-","-"
    if ai.IsClimbingLadder or ai.IsUsingLadder then
        ladder=read(transform,p,ai.CurrentLadderTransform)
        if ladder:sub(1,1)~="w" then ladder="-" end
        local z=tonumber(ai.HeightAtLadderStart)
        if z and math.abs(z-origin(p).Z)<1500 then height=string.format("%.1f",z-origin(p).Z) end
    end
    return table.concat({string.format("%.2f,%.2f,%.2f,%.0f,%d",unit(ai.CraftWeight),grab,reach,pitch,ai.bHasActiveSlotActor and 1 or 0),
        a,b,grab>.01 and read(transform,p,ai.GrabbedTransformLeft) or "-",
        grab>.01 and read(transform,p,ai.GrabbedTransformRight) or "-",
        reach>.01 and read(vector,p,ai.ReachTarget) or "-",fx,where,ladder,height},";")
end
local function decode(s,rotation)
    local mode,x,y,z,q=s:match("^([wl]),([^,]+),([^,]+),([^,]+)(.*)$")
    if not (num(x,600) and num(y,600) and num(z,600)) then return end
    local v={v={X=tonumber(x),Y=tonumber(y),Z=tonumber(z)},world=mode=="w"}
    if rotation then
        local a,b,c,d=q:match("^,([^,]+),([^,]+),([^,]+),([^,]+)$")
        if not (num(a,1) and num(b,1) and num(c,1) and num(d,1)) then return end
        local norm=math.sqrt(a*a+b*b+c*c+d*d)
        if math.abs(norm-1)>.02 then return end
        v.q={X=a/norm,Y=b/norm,Z=c/norm,W=d/norm}
    end
    return v
end
function M.parse(s)
    if type(s)~="string" or #s>640 then return end
    local base,ladder,h=s:match("^(.+);(w,[^;]+);([^;]+)$")
    if base and select(2,base:gsub(";",""))==7 then s=base else
        ladder,h=nil,nil
        if select(2,s:gsub(";",""))==9 then s=s:match("^(.+);%-;[^;]+$") end
        if not s then return end
    end
    local w,a,b,l,r,x,fx,v=s:match("^([^;]+);([^;]+);([^;]+);([^;]+);([^;]+);([^;]+);([^;]+);([^;]+)$")
    if not w then return end
    local craft,grab,reach,pitch,slot=w:match("^([^,]+),([^,]+),([^,]+),([^,]+),([01])$")
    if not (num(craft,1) and num(grab,1) and num(reach,1) and num(pitch,90)) then return end
    return {craft=unit(craft),grab=unit(grab),reach=unit(reach),pitch=tonumber(pitch),slot=slot=="1",
        hands={decode(a,true),decode(b,true)},left=decode(l,true),right=decode(r,true),target=decode(x),
        ladder=ladder and decode(ladder,true),height=num(h,1500) and tonumber(h),
        fx=systems[fx] and fx or nil,point=decode(v)}
end
local function position(p,d)
    if d.world then return StaticFindObject(kml):TransformLocation(p:GetTransform(),d.v) end
    return d.v
end
local function pose(p,d)
    return {Translation=position(p,d),Rotation=d.q,Scale3D={X=1,Y=1,Z=1}}
end
function M.apply(ai,p,d)
    if d.ladder then
        ai.CurrentLadderTransform=pose(p,d.ladder)
        if d.height then ai.HeightAtLadderStart=origin(p).Z+d.height end
    end
    ai.CraftWeight=d.craft
    ai.Pitch=d.pitch
    ai.bHasActiveSlotActor=d.slot
    if d.left and d.right then
        ai.GrabbedTransformLeft=pose(p,d.left)
        ai.GrabbedTransformRight=pose(p,d.right)
        ai.GrabWeight=d.grab
    else ai.GrabWeight=0 end
    if d.target then ai.ReachTarget=position(p,d.target) end
    ai.ReachAlpha=d.target and d.reach or 0
    for i=1,2 do
        if #ai.UseHand>=i and #ai.HandTransform>=i then
            local h=d.hands[i]
            if h then ai.HandTransform[i]=pose(p,h) end
            ai.UseHand[i]=h~=nil
        end
    end
end
-- Tracer is cosmetic. Trace locally to stop at the receiving world's
-- first surface. Never spawn a projectile actor, consume ammo or deal damage.
function M.stopTrace(fx)
    local tr=fx.trace
    fx.trace=nil
    if tr and alive.of(tr.c) then
        tr.c:Deactivate()
        tr.c:K2_DestroyComponent(tr.c)
    end
end
function M.advance(fx)
    local tr=fx.trace
    local dist=(os.clock()-tr.start)*64000
    if not alive.of(tr.c) or dist>=tr.limit then M.stopTrace(fx) return end
    tr.c:K2_SetWorldLocation(tr.point(dist),false,{},true)
end
function M.fire(fx,p,shot)
    local lib=StaticFindObject(kml)
    local v=lib:TransformDirection(p:GetTransform(),shot)
    local h=p.Mesh:GetSocketLocation(FName("hand_r"))
    local x,y,z=h.X,h.Y,h.Z
    local dx,dy,dz=v.X,v.Y,v.Z
    local function point(d) return {X=x+dx*d,Y=y+dy*d,Z=z+dz*d} end
    local limit=16000
    local hit,color={},{R=0,G=0,B=0,A=0}
    local ksl=StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
    if ksl:LineTraceSingle(p,point(0),point(limit),0,false,{p},0,hit,true,color,color,0) then
        limit=math.min(limit,math.sqrt(distance2(h,hit.ImpactPoint)))
    end
    M.stopTrace(fx)
    if limit<5 then return end
    local rot=lib:MakeRotFromX(v)
    local niagara=StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary")
    local function spawn(path,auto)
        path="/Game/VFX/Weapons/"..path.."."..path:match("[^/]+$")
        local asset=StaticFindObject(path)
        if not alive.of(asset) and not M[path] then
            M[path]=true
            pcall(function() asset=LoadAsset(path) end)
        end
        if not alive.of(asset) then return end
        return niagara:SpawnSystemAtLocation(p,asset,point(math.min(35,limit)),rot,
            {X=1,Y=1,Z=1},auto,true,0,false)
    end
    spawn("Shared/NiagaraSystem/NS_Weapon_MuzzleFlash_Bolt_Trace",true)
    local c=spawn("Bolt_Rifle/NS_Weapon_Projectile_Bolt_Rifle_Trace",false)
    if alive.of(c) then fx.trace={c=c,point=point,limit=limit,start=os.clock()-math.min(35,limit)/64000} end
end
function M.clear(state)
    if state.addr then copies[state.addr]=nil end
    if alive.of(state.c) then pcall(function() state.c:Deactivate() state.c:K2_DestroyComponent(state.c) end) end
    state.addr,state.c,state.name=nil,nil,nil
end
function M.show(state,p,d)
    local name=d and d.fx and d.point and d.point.world and d.fx
    if state.name~=name then M.clear(state) end
    if not name then return end
    local loc=position(p,d.point)
    if not alive.of(state.c) then
        local path=fxRoot..(name=="NS_Scan_Beam" and "Scan/" or "")..name.."."..name
        local asset=StaticFindObject(path)
        if not alive.of(asset) and systems[name] and not M[name] then
            M[name]=true
            pcall(function() asset=LoadAsset(path) end)
        end
        if not alive.of(asset) then return end
        local lib=StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary")
        local c=lib:SpawnSystemAtLocation(p,asset,loc,Rot(0,0,0),{X=1,Y=1,Z=1},false,true,0,false)
        if not alive.of(c) then return end
        state.addr,state.c,state.name=c:GetAddress(),c,name
        copies[state.addr]=true
    end
    state.c:K2_SetWorldLocation(loc,false,{},true)
end
return M
