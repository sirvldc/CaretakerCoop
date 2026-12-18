-- Fixed generator runs are socket pairs, not ModulesConnectCable actors.
-- Only change a loaded, mutually connected pair. Missing actors are unknown.
local G={}
local power,net,log,now,host
local types={"BP_Module_WindTurbine_Large_C","BP_Module_WindTurbine_Small_C","BP_Module_WindTurbine_Medium_New_C",
    "BP_Module_Rotator_Solar_Panel_Level2_New_C","BP_Module_Rotator_Solar_Panel_C","BP_Module_Solar_Panel_C"}
local generators={}
for _,name in ipairs(types) do generators[name]=true end
local rows={}
local scan,due,index=0,0,0
local function valid(a) return a and a:IsValid() end
local function id(k)
    if type(k)~="string" or #k>512 then return false end
    local actor,port=k:match("^(.+)#VoyageModuleSocketView([%w_]*)$")
    if not actor or not (port:match("^%d*$") or port=="Input" or port=="Output") then return false end
    -- Dock generators use stable map paths. A barge attachment has a
    -- literal # in its normalized level name before the port delimiter.
    return actor:match("^i[hgjk]?%-?%d+$") or actor:match(
        "^p/Game/Maps/VoyageWorld2/_Generated_/[%w_]+%.VoyageWorld2:PersistentLevel%.BP_[%w_]+_UAID_[%w_]+$") or
        actor:match("^p/Game/Maps/Boats/TestBoat_LevelInstance_#%.TestBoat:PersistentLevel%.BP_Boat_Barge_C%d+LevelInstanceBP_AttachmentVirtualSocketActor_C_%d+$")
end
local function key(s)
    local k=power.keyOf(s:GetOwner()).."#"..s:GetFName():ToString()
    if id(k) then return k end
end
local function class(s) return s:GetOwner():GetClass():GetFName():ToString() end
local function wired(s)
    local lib=StaticFindObject("/Script/Voyage.Default__VoyageMiscBlueprintFunctionLibrary")
    return valid(lib:GetCableFromSocket(s))
end
local function hasMount(s)
    return valid(s) and s.MountedCable and valid(s.MountedCable:Get())
end
local function target(s)
    if not valid(s) or not generators[class(s)] or wired(s) then return end
    local b=s:GetConnectedSocket()
    if not valid(b) then
        -- The native connected-or-cabled query excludes MountedCable.
        -- While streaming or rebuilding, the peer socket can be missing.
        if not hasMount(s) and not s:IsSocketConnectedOrHasCable() then return "-" end
        return
    end
    if wired(b) then return end
    if hasMount(s) or hasMount(b) then
        local left=s.MountedCable and s.MountedCable:Get()
        local right=b.MountedCable and b.MountedCable:Get()
        if not valid(left) or not valid(right) or left:GetAddress()~=right:GetAddress()
            or left.bSectionBuilding or (left.BuiltSections or 0)<1 then return end
    end
    local back=b:GetConnectedSocket()
    if valid(back) and back:GetAddress()==s:GetAddress() then return key(b) end
end
local function row(k)
    rows[k]=rows[k] or {stamp=0,rev=0}
    return rows[k]
end
local function discover()
    index=index%#types+1
    local socket=StaticFindObject("/Script/Voyage.ModuleSocketComponent")
    for _,a in ipairs(FindAllOf(types[index]) or {}) do
        if valid(a) then
            for _,e in ipairs(a:K2_GetComponentsByClass(socket) or {}) do
                local s=e.get and e:get() or e
                local k=valid(s) and key(s)
                if k then row(k).seen=now() end
            end
        end
    end
end
local electric={BP_MountedCable_Electric_C=true,BP_MountedCable_Electric_Thick_C=true,
    BP_MountedCable_Electric_Thin_C=true}
local function mounted(s)
    local m=s.MountedCable and s.MountedCable:Get()
    if valid(m) and electric[m:GetClass():GetFName():ToString()] then return m end
end
local function apply(s,old,want)
    if old==want then return true end
    local b
    if want~="-" then
        b=power.findSocket(want)
        if not valid(b) or key(b)~=want or wired(b) or hasMount(b) or b:IsSocketConnectedOrHasCable() then return end
        local aPos,bPos=s:K2_GetComponentLocation(),b:K2_GetComponentLocation()
        if (aPos.X-bPos.X)^2+(aPos.Y-bPos.Y)^2+(aPos.Z-bPos.Z)^2>5000^2 then return end
        if not s:IsValidConnection(b) then return end
    end
    if old~="-" then
        local other=power.findSocket(old)
        local connected=s:GetConnectedSocket()
        if not valid(other) or not valid(connected) or other:GetAddress()~=connected:GetAddress() then return end
        local m=mounted(s)
        if m then
            local dest=mounted(s:GetConnectedSocket())
            if not dest or dest:GetAddress()~=m:GetAddress() or m.bSectionBuilding or m.BuiltSections<1 then return end
            -- The game ignores BreakConnection on fixed runs. Use its own
            -- removal only for a confirmed change, with no local refund.
            m:Remove(nil)
        elseif hasMount(s) or hasMount(s:GetConnectedSocket()) then
            return -- Unknown or partly streamed route. Never tear down one side.
        else
            s:BreakConnection(nil)
        end
        if target(s)~="-" then return end
    end
    if b then
        -- Removal can trigger callbacks that occupy either endpoint.
        if not valid(s) or not valid(b) or hasMount(s) or hasMount(b)
            or s:IsSocketConnectedOrHasCable() or b:IsSocketConnectedOrHasCable()
            or not s:IsValidConnection(b) then return end
        s:EstablishConnection(b,2)
    end
    return target(s)==want
end
-- The native wire can be gone after a rebuild. A presentation-only span
-- follows the two real sockets and cannot push the deck or carry power.
-- A simulated CableComponent can whip across the deck when its endpoints
-- move on different clocks. Render a single rigid, non-physical segment
-- between the current world points. Only load these fixed assets on tick.
local paths={
    cylinder="/Engine/BasicShapes/Cylinder.Cylinder",
    plug="/Game/AssetSets/Sockets/Electric_Socket_Free.Electric_Socket_Free",
    electric="/Game/Materials/Cables/MI_ConnectCable_Electric.MI_ConnectCable_Electric",
    rope="/Game/Materials/Cables/MI_AnchorCable.MI_AnchorCable"
}
local assets,wanted={},{}
local function asset(k)
    if not valid(assets[k]) then
        assets[k]=StaticFindObject(paths[k])
        if not valid(assets[k]) then wanted[k]=true return end
    end
    return assets[k]
end
local function remove(c)
    if valid(c) then
        pcall(function() c:SetVisibility(false,false) end)
        c:K2_DestroyComponent(c)
    end
end
local function clear(r)
    if r.tail then clear(r.tail) r.tail=nil end
    for _,part in ipairs(r.segments or {}) do clear(part) end
    r.segments,r.lastPath,r.lastDraw=nil,nil,nil
    remove(r.plug)
    remove(r.span)
    r.span,r.host,r.style,r.plug=nil,nil,nil,nil
end
local function component(owner,p,mesh,material)
    local c=owner:AddComponentByClass(StaticFindObject("/Script/Engine.StaticMeshComponent"),true,
        {Translation=p,Rotation={X=0,Y=0,Z=0,W=1},Scale3D={X=1,Y=1,Z=1}},false)
    if not valid(c) then return end
    c:SetVisibility(false,false)
    c:SetCollisionEnabled(0)
    c:SetGenerateOverlapEvents(false)
    c:SetStaticMesh(mesh)
    if material then c:SetMaterial(0,material) end
    c:SetHiddenInGame(false,false)
    return c
end
function G.render(r,owner,x,y,rope)
    local delta={X=y.X-x.X,Y=y.Y-x.Y,Z=y.Z-x.Z}
    local d=math.sqrt(delta.X^2+delta.Y^2+delta.Z^2)
    if not valid(owner) or not (d>=1 and d<=10000) then clear(r) return end
    local style=rope and "rope" or "electric"
    local center={X=(x.X+y.X)/2,Y=(x.Y+y.Y)/2,Z=(x.Z+y.Z)/2}
    local rotation=StaticFindObject("/Script/Engine.Default__KismetMathLibrary"):MakeRotFromZ(delta)
    local width=rope and .06 or .045
    if not valid(r.span) or r.host~=owner:GetAddress() or r.style~=style then
        clear(r)
        local mesh,material=asset("cylinder"),asset(style)
        if not mesh or not material then return end
        r.span=component(owner,center,mesh,material)
        if not r.span then return end
        r.host,r.style=owner:GetAddress(),style
    end
    r.span:K2_SetWorldLocationAndRotation(center,rotation,false,{},true)
    r.span:SetWorldScale3D({X=width,Y=width,Z=d/100})
    r.span:SetVisibility(true,false)
    return d
end
-- Only the sender simulates the cable. The follower has no rope
-- constraints against the boat and reuses a bounded pool of meshes.
function G.path(r,owner,a,b,rope)
    local shape=r.curve
    if not shape then
        if r.segments then clear(r) end
        return G.render(r,owner,a,b,rope)
    end
    local t=os.clock()
    if r.lastPath==shape and r.lastDraw and t-r.lastDraw<.033 and valid(r.span)
        and valid(owner) and r.host==owner:GetAddress() then return r.length end
    local n=#shape/3+1
    local prev=a
    local total=0
    local axes=r.axes
    for i=1,n do
        local p=b
        if i<n then
            local x,y,z=shape[3*i-2],shape[3*i-1],shape[3*i]
            local function coord(k,v)
                if axes then v=x*axes[1][k]+y*axes[2][k]+z*axes[3][k] end
                return a[k]+(b[k]-a[k])*i/n+v
            end
            p={X=coord("X",x),Y=coord("Y",y),Z=coord("Z",z)}
        end
        local part=r
        if i>1 then
            r.segments=r.segments or {}
            part=r.segments[i-1] or {}
            r.segments[i-1]=part
        end
        local d=G.render(part,owner,prev,p,rope)
        if i==1 and not d then clear(r) return G.render(r,owner,a,b,rope) end
        total=total+(d or 0)
        prev=p
    end
    for i=#r.segments,n,-1 do clear(r.segments[i]) r.segments[i]=nil end
    r.lastPath,r.lastDraw,r.length=shape,t,total
    return total
end
function G.loose(r,owner,a,b)
    local held=r.state:match("^hand") and not r.weapon and not r.rope
    local tip
    if held and (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2>45^2 then
        local first=r.state=="handA"
        tip=first and a or b
        local low=r.curve and tip or {X=tip.X,Y=tip.Y,Z=tip.Z-23}
        if first then a=low else b=low end
    end
    local d=G.path(r,owner,a,b,r.rope)
    if d and tip and not r.curve then
        r.tail=r.tail or {}
        G.render(r.tail,owner,tip,r.state=="handA" and a or b,false)
    elseif r.tail then clear(r.tail) r.tail=nil end
    if d and not r.rope and r.state=="ground" and r.side then tip=r.side=="A" and b or a end
    if d and tip then
        if not valid(r.plug) then
            local mesh=asset("plug")
            if mesh then r.plug=component(owner,tip,mesh) end
        end
        if valid(r.plug) then
            r.plug:K2_SetWorldLocationAndRotation(tip,Rot(90,0,0),false,{},true)
            r.plug:SetVisibility(true,false)
        end
    else remove(r.plug) r.plug=nil end
    return d
end
function G.span(r,s,b,v,rope)
    r.startSocket,r.endSocket=s,b
    local first=not valid(r.span)
    local d=G.path(r,s:GetOwner(),s:K2_GetComponentLocation(),b:K2_GetComponentLocation(),rope)
    if first and d then log("%s: replacement span %s length %.1f",rope and "mooring" or "generator",v,d) end
end
function G.follow(r,rope)
    if not r.span then return end
    local s,b=r.startSocket,r.endSocket
    if not valid(s) or not valid(b) then clear(r) return end
    G.path(r,s:GetOwner(),s:K2_GetComponentLocation(),b:K2_GetComponentLocation(),rope)
end
function G.frame()
    for _,r in pairs(rows) do if r.span then G.follow(r) end end
end
G.clear=clear
local function display(r,s,v)
    if v and v~="-" and not hasMount(s) and not hasMount(s:GetConnectedSocket()) then
        for _,pair in pairs(power.direct or {}) do
            if (pair.a==v and pair.b==key(s)) or (pair.b==v and pair.a==key(s)) then clear(r) return end
        end
        G.span(r,s,s:GetConnectedSocket(),v)
    else clear(r) end
end
local function publish(k,r,v)
    if v~=r.last then r.rev=r.rev+1 end
    r.last,r.stamp=v,now()
    net.send("glink",k,v,r.rev)
end
local function sample(k,r)
    local s=power.findSocket(k)
    local v=target(s)
    if not v or key(s)~=k then clear(r) r.stable=nil return end
    if r.stable~=v then r.stable,r.since=v,now() return end
    if v~="-" then r.fixed=mounted(s)~=nil end
    if v=="-" and r.fixed and now()-r.since<5 then
        -- Coalesce a quick rebuild on the same pair. Removing a mounted
        -- actor on the other machine would discard its hand-routed shape.
        if host or r.server==r.last then return end
    end
    if v=="-" then r.fixed=nil end
    local ok,err=pcall(display,r,s,v)
    if not ok and not r.drawError then r.drawError=true log("generator: span %s",tostring(err)) end
    if host then
        if v~=r.last or now()-r.stamp>5 then publish(k,r,v) end
    elseif r.server then
        if v==r.server then r.last=v
        elseif r.pending and now()-r.pending<2 then return
        elseif r.last==r.server and (v~="-" or valid(power.findSocket(r.last))) then
            r.pending,r.request=now(),v
            net.to(1,"glink",k,v,r.rev,r.last)
        elseif apply(s,v,r.server) then
            r.last,r.pending=r.server,nil
            log("generator: mirrored %s to %s",k,r.server)
        end
    end
end
function G.init(p,n,l,t,h) power,net,log,now,host=p,n,l,t,h end
function G.tick()
    if now()<due then return end
    due=now()+0.2
    for k in pairs(wanted) do
        if now()>=(G[k] or 0) then
            G[k],wanted[k]=now()+10,nil
            local ok,obj=pcall(LoadAsset,paths[k])
            if ok and valid(obj) then assets[k]=obj
            else log("line material or mesh unavailable %s",k) end
        end
    end
    if now()>=scan then scan=now()+0.8 pcall(discover) end
    for k,r in pairs(rows) do
        if now()-(r.seen or r.stamp)>16 then pcall(clear,r) rows[k]=nil
        else
            local ok,err=pcall(sample,k,r)
            if not ok and not r.error then r.error=true log("generator: %s",tostring(err)) end
        end
    end
end
function G.handle(msg)
    local k,want,rev,prev=msg[3],msg[4],tonumber(msg[5]),msg[6]
    if not id(k) or not (want=="-" or id(want)) or not rev or rev<1 then return end
    if host then
        local r=rows[k]
        if not r or not net.sender or net.sender==1 then return end
        local s=power.findSocket(k)
        local v=target(s)
        if not v or key(s)~=k then return end
        if rev==r.rev and prev==v and prev==r.last then
            local ok=apply(s,v,want)
            log("generator: seat %d %s %s -> %s confirmed=%s",net.sender,k,v,want,tostring(ok==true))
            v=target(s)
        end
        if v then publish(k,r,v) end
    elseif net.sender==1 then
        local r=row(k)
        if rev<r.rev and now()-r.stamp<12 then return end
        -- If the player reattached before the unlink acknowledgement,
        -- compare the new local pair against that acknowledgement. Applying
        -- the old unlink here used to destroy the freshly rebuilt route.
        if r.pending and rev==r.rev+1 and want==r.request then
            r.last,r.pending,r.request=want,nil,nil
        elseif rev~=r.rev or r.pending and now()-r.pending>=2 then
            r.last,r.pending,r.request=nil,nil,nil
        end
        r.rev,r.server,r.stamp=rev,want,now()
    end
end
return G
