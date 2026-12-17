-- Exercise both Lua roles with independent simulated Unreal particle handlers.
local time,active,hook=0
local origin={X=1,Y=2,Z=3,W=1}
local function valid() return true end
local template={IsValid=valid,GetFullName=function() return "Template /Game/Foo.Foo" end}
local pc={Pawn={K2_GetActorLocation=function() return origin end},IsValid=valid,
    GetAddress=function() return 7 end,
    GetFName=function() return {ToString=function() return "PC" end} end}
local function handler(key)
    local h={IsValid=valid,key=key,attempts=0,spawns=0,
        GetFullName=function() return "Handler /Game/Test:PersistentLevel.Swarm" end}
    function h:GetParticlesInSphere(_,_,out)
        if self.failure then error("scan unavailable") end
        if self.alive then out[1]=key end
    end
    function h:GetParticle(k)
        assert(k==key)
        return {Location=origin,Velocity=origin,Rotation=origin,SwarmTemplate=template,
            Instigator={Get=function() if not self.ambient then return pc end end}}
    end
    function h:SpawnParticle(p)
        assert(p.SwarmTemplate==template)
        self.alive=true
        self.spawns=self.spawns+1
        return key
    end
    function h:KillParticle(k)
        assert(k==key)
        self.attempts=self.attempts+1
        if not self.refuse then self.alive=false end
    end
    return h
end
function RegisterHook(path,fn)
    if path:find("OnParticleDeath_Event") then hook=fn end
end
function FindObjects(_,class) if class=="VoyageSwarmHandler" then return {active} end end
function StaticFindObject(path) if path=="/Game/Foo.Foo" then return template end return active end
package.loaded.alone={on=function() return false end}
local function role(host,key)
    package.loaded.swarms=nil
    local mod=require("swarms")
    local h,events=handler(key),{}
    local function send(kind,...)
        local m={kind,"1",...}
        events[#events+1]=m
        events[kind]=m
    end
    mod.init({send=send,to=function(id,kind,...)
        assert(id==3)
        send(kind,...)
    end},function() end,function() return pc end,function() return time end,host)
    function h:tick()
        time=time+1
        active=self
        mod.tick()
    end
    function h:receive(m)
        active=self
        assert(mod.handle(m))
    end
    h.mod=mod
    return h,events
end
local host,out=role(true,243)
local guest,back=role(false,51)
host.alive=true
host:tick()
local hostDeath=hook
local first=out.swn
assert(first[3]=="243" and first[16])
host.mod.catchup(3)
host:tick()
assert(out.swn~=first and first[16]==out.swn[16])
guest:receive(out.swn)
guest:receive(first)
guest:tick()
assert(guest.spawns==1)
local function death()
    hook({get=function() return guest end},nil,{get=function() return 51 end})
end
guest.ambient=true
death()
guest:tick()
assert(not back.swk)
guest.ambient=false
death()
death()
guest.alive=false
guest:tick()
local kill=back.swk
assert(#back==1 and kill[3]=="243" and kill[4]==first[16])
host.refuse=true
host:receive(kill)
host:receive(kill)
assert(host.attempts==1 and not out.swd)
host.failure=true
host:tick()
assert(host.attempts==1 and not out.swd)
host.failure,host.refuse=false,false
host:tick()
assert(host.attempts==2 and not out.swd)
guest:receive(out.swp)
assert(guest.spawns==1)
host:tick()
local ack=out.swd
assert(ack[4]==first[16])
guest:receive(ack)
host.alive=true
host:tick()
local nextLife=out.swn
assert(nextLife[16]~=first[16])
host:receive(kill)
assert(host.attempts==2 and host.alive)
guest:receive(nextLife)
guest:receive(ack)
assert(guest.alive and guest.spawns==2)
-- If the engine refuses all three attempts, everyone gets a fresh copy.
host.refuse=true
host:receive({"swk","2","243",nextLife[16]})
for _=1,3 do host:tick() end
assert(host.attempts==5 and out.swd[4]==nextLife[16] and out.swn[16]~=nextLife[16])
guest:receive(out.swd)
guest:receive(out.swn)
assert(guest.spawns==3 and guest.alive)

-- The same slot can be occupied again before the host scans.
local original=out.swn[16]
function host:DamageParticle(k,amount)
    assert(k==243 and amount>0)
    hostDeath(nil,nil,{get=function() return k end})
    self.alive=true
end
host:receive({"swk","3","243",original})
host:tick()
assert(out.swd[4]==original and out.swn[16]~=original and host.attempts==5)
host:receive({"swk","4","243",original})
host:tick()
assert(host.attempts==5 and host.alive)

-- The same slot is now a different enemy. Replayed messages from
-- earlier lives must not move, kill or spawn a fresh replacement.
guest:receive(out.swn)
guest:tick()
local current=out.swn[16]
local before=guest.spawns
guest:receive(first)
assert(guest.spawns==before and guest.alive,"stale spawn replaced current swarm")
guest:receive({"swp","20","243=12000,0,0,"..original})
assert(guest.spawns==before,"drift correction from another lifetime")
guest:receive({"swp","22","243=1,2,3,"..current})
guest:receive({"swp","21","243=19000,2,3,"..current})
assert(guest.spawns==before,"same-life rewind moved a swarm")
guest:receive({"swd","23","243",current})
guest:receive(out.swn)
assert(not guest.alive and guest.spawns==before,"late catchup resurrected dead particle")
assert(out.swp[3]:find(","..current.."$",1),"movement has no lifetime")
