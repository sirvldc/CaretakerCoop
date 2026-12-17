local M={}
local path,seq,queue,bytes=nil,0,{},0
function M.init(profile)
    M.slot=tonumber(profile:match("([1-4])$"))
    path="ue4ss/Mods/CaretakerCoop/io/"..profile.."/"
    local f=io.open(path.."nickname.txt","rb")
    local name=f and f:read(16)
    if f then f:close() end
    M.nickname=name and name:match("^[%w_ %-]+$") or nil
end
function M.stats(lines)
    local f=io.open(path.."crew.status","wb")
    if f then f:write(table.concat(lines,"\n")) f:close() end
end
function M.status(slots,problem)
    local f=io.open(path.."game.status","wb")
    if f then f:write(slots,"|",problem) f:close() end
end
function M.to(dst,kind,...)
    seq=seq+1
    local parts={dst,kind,seq}
    local n=select("#",...)
    while n>0 and select(n,...)==nil do n=n-1 end
    for i=1,n do
        local v=select(i,...)
        parts[#parts+1]=v==nil and "" or tostring(v)
    end
    local s=table.concat(parts,"|")
    if s:find("[\r\n]") or #s>56002 or bytes+#s>4000000 then return false end
    queue[#queue+1]=s.."\n"
    bytes=bytes+#s+1
    return true
end
function M.send(kind,...)
    if kind=="boxq" or kind=="boxd" or kind=="chargeback" or kind=="npcdone"
        or kind=="npchit" or kind=="swg" or kind=="swk" or kind=="swe" then
        return M.to(1,kind,...)
    end
    return M.to(0,kind,...)
end
function M.flush()
    if bytes==0 then return end
    local previous=io.open(path.."out.msg","rb")
    if previous then previous:close() return end
    local file=assert(io.open(path.."out.tmp","wb"))
    assert(file:write(table.concat(queue)))
    assert(file:close())
    if os.rename(path.."out.tmp",path.."out.msg") then queue,bytes={},0 end
end
local pending={}
local index=1
-- A world load can leave tens of seconds of old movement in one file.
-- Keep enough history for interpolation without replaying every old pose.
-- Never compact inventory, effects, control changes or other transactions.
function M.recentMotion(batch)
    if #batch<64 then return batch end
    local poses,boats,skip={},{},{}
    for i=#batch,1,-1 do
        local s=batch[i]
        local seat,kind=s:match("^([1234])|(%w+)|")
        if kind=="pos" then
            poses[seat]=(poses[seat] or 0)+1
            if poses[seat]>6 then skip[i]=true end
        elseif kind=="boat" then
            local key=s:match("^%d|boat|%d+|([^|]+)|")
            -- The final seven fields contain anchor/driver, timestamp,
            -- throttle, steering, mooring and module state.
            local anchor,driver,held,modules=s:match("|([01])|([01])|[^|]*|[^|]*|[^|]*|([01])|([^|]*)$")
            if key and driver then
                local owner=seat..anchor..driver..held..modules
                local row=boats[key]
                if not row or row.owner~=owner then
                    row={owner=owner,n=0}
                    boats[key]=row
                end
                row.n=row.n+1
                if row.n>14 then skip[i]=true end
            end
        elseif kind=="joined" or kind=="left" or kind=="bctl" then
            poses,boats={},{}
        end
    end
    local keep={}
    for i,s in ipairs(batch) do if not skip[i] then keep[#keep+1]=s end end
    return keep
end
function M.read(handle,log)
    if index>#pending then
        local file=io.open(path.."in.msg","rb")
        if not file then return end
        local data=file:read("*a")
        file:close()
        if not os.remove(path.."in.msg") then return end
        pending,index={},1
        for line in data:gmatch("[^\r\n]+") do pending[#pending+1]=line end
        pending=M.recentMotion(pending)
    end
    local start=os.clock()
    while index<=#pending do
        local line=pending[index]
        index=index+1
        local id,body=line:match("^([1234])|(.+)$")
        if id then
            local msg={}
            for part in (body.."|"):gmatch("(.-)|") do msg[#msg+1]=part end
            local ok,err=pcall(handle,tonumber(id),msg)
            if not ok then log("receive error %s %s",msg[1],tostring(err)) end
        end
        if os.clock()-start>0.005 then return end
    end
end
return M
