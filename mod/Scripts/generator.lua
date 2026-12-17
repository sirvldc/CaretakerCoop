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
local function clear(r)
    if valid(r.span) then r.span:K2_DestroyComponent(r.span) end
    r.span,r.other=nil,nil
end
function G.span(r,s,b,v,rope)
    if valid(r.span) and r.start==s:GetAddress() and r.other==b:GetAddress() then return end
    clear(r)
    local cls=StaticFindObject("/Script/CableComponent.CableComponent")
    if not valid(cls) then return end
    local x,y=s:K2_GetComponentLocation(),b:K2_GetComponentLocation()
    local d=math.sqrt((x.X-y.X)^2+(x.Y-y.Y)^2+(x.Z-y.Z)^2)
    if d<1 or d>5000 then return end
    local c=s:GetOwner():AddComponentByClass(cls,true,{Translation=x,
        Rotation={X=0,Y=0,Z=0,W=1},Scale3D={X=1,Y=1,Z=1}},false)
    if not valid(c) then return end
    r.span=c
    c:SetCollisionEnabled(0)
    c.bEnableCollision=false
    c.CableWidth,c.CableLength,c.CableGravityScale=3.5,d,0
    if rope then c.CableWidth,c.CableLength,c.CableGravityScale=6,d*1.03,0.2 end
    c.bAttachStart,c.bAttachEnd=true,true
    c:K2_AttachToComponent(s,FName("None"),2,2,1,false)
    c.EndLocation={X=0,Y=0,Z=0}
    c:SetAttachEndToComponent(b,FName("None"))
    c:SetHiddenInGame(false,false)
    c:SetVisibility(true,false)
    r.start,r.other=s:GetAddress(),b:GetAddress()
    log("%s: replacement span %s length %.1f",rope and "mooring" or "generator",v,d)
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
