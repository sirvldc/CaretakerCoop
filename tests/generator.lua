local function scenario(host,fixed,dock,race)
    package.loaded.generator=nil
    local g=require("generator")
    local t,sent=0,{}
    local function send(...) sent[#sent+1]={...} end
    local net={sender=host and 2 or 1,send=send,to=send}
    local sockets={}
    local function socket(n,cls)
        local k="i-"..n.."#VoyageModuleSocketView"
        if dock=="barge" and n==2 then
            k="p/Game/Maps/Boats/TestBoat_LevelInstance_#.TestBoat:PersistentLevel."..
                "BP_Boat_Barge_C14LevelInstanceBP_AttachmentVirtualSocketActor_C_0#VoyageModuleSocketView"
        elseif dock then
            local name=n==1 and "BP_Module_Rotator_Solar_Panel_Level2_New_C" or "BP_Module_VirtualSockets_C"
            k="p/Game/Maps/VoyageWorld2/_Generated_/ABC.VoyageWorld2:PersistentLevel."..name..
                "_UAID_012345_ABC_"..n.."#VoyageModuleSocketView"..(n==1 and "" or "Input")
        end
        local s={k=k}
        function s:IsValid() return not self.unloaded end
        function s:GetAddress() return n end
        function s:GetOwner() return self end
        function s:GetClass() return {GetFName=function() return {ToString=function() return cls end} end} end
        function s:GetFName() return {ToString=function() return k:match("#([^#]+)$") end} end
        function s:K2_GetComponentsByClass() return {self} end
        function s:GetConnectedSocket() return self.other end
        function s:IsSocketConnectedOrHasCable() return self.other~=nil end
        function s:K2_GetComponentLocation() return {X=n,Y=0,Z=0} end
        function s:IsValidConnection(b) return b~=self end
        function s:BreakConnection() self.other.other=nil self.other=nil end
        function s:EstablishConnection(b,d) assert(d==2) self.other=b b.other=self end
        sockets[k]=s
        return s
    end
    local a=socket(1,dock and "BP_Module_Rotator_Solar_Panel_Level2_New_C" or "BP_Module_WindTurbine_Small_C")
    local b=socket(2,"BP_Cable_Extender_Socket_Electric_C")
    local c=socket(3,"BP_Cable_Extender_Socket_Electric_C")
    local lib={GetCableFromSocket=function(_,s) return s.lead end}
    StaticFindObject=function() return lib end
    FindAllOf=function() return {a} end
    local p={keyOf=function(s) return s.k:match("^(.*)#") end,findSocket=function(k) return sockets[k] end}
    local function tick() t=t+.3 g.tick() end
    local function recv(want,rev,old) g.handle({"glink","1",a.k,want,rev,old}) end
    g.init(p,net,function() end,function() return t end,host)
    a:EstablishConnection(b,2)
    if fixed then
        local wire=socket(4,type(fixed)=="string" and fixed or "BP_MountedCable_Electric_C")
        wire.BuiltSections=1
        function wire:Remove(who)
            assert(who==nil)
            a:BreakConnection()
            a.MountedCable,b.MountedCable=nil,nil
        end
        a.MountedCable={Get=function() return wire end}
        b.MountedCable=a.MountedCable
    end
    tick() tick()
    if host then
        assert(sent[1][3]==b.k)
        -- MountedCable can be valid before GetConnectedSocket resolves.
        -- Never sacrifice the current line to a partially loaded destination.
        local placeholder={IsValid=function()return true end}
        c.MountedCable={Get=function() return placeholder end}
        recv(c.k,1,b.k)
        assert(a.other==b,"must not remove the working wire for a mounted destination")
        c.MountedCable=nil
        local original=a.MountedCable
        a.MountedCable={Get=function() return placeholder end}
        a.other=nil
        local previous=#sent
        for i=1,23 do tick() end
        assert(#sent==previous,"mounted-only is unknown, not unplugged")
        a.other,a.MountedCable=b,original
        tick() tick()
        recv("-",1,b.k)
        assert(not a.other)
        recv(b.k,2,"-")
        assert(a.other==b)
        recv("-",1,b.k)
        assert(a.other==b,"stale unlink")
        c.other=b
        recv(c.k,3,b.k)
        assert(a.other==b,"occupied destination")
        a.lead=c
        recv("-",3,b.k)
        assert(a.other==b,"handheld lead")
    else
        recv(b.k,1)
        tick()
        if fixed then
            a.MountedCable:Get():Remove(nil)
            for i=1,12 do tick() end
            assert(#sent==0,"fast unplug should preserve the original route")
            a:EstablishConnection(b,2)
            tick() tick()
            assert(#sent==0,"rapid rebuild should not destroy the other wire")
            return
        end
        a:BreakConnection()
        b.unloaded=true
        tick() tick()
        assert(#sent==0)
        b.unloaded=false
        tick()
        assert(#sent==1 and sent[1][1]==1 and sent[1][4]=="-" and sent[1][6]==b.k)
        if race then
            a:EstablishConnection(c,2)
            tick() tick()
            recv("-",2)
            tick() tick()
            assert(a.other==c and #sent==2 and sent[2][4]==c.k and sent[2][6]=="-")
            recv(c.k,3)
            tick() tick()
            assert(a.other==c and #sent==2)
            return
        end
        recv("-",2)
        tick()
        recv(b.k,3)
        tick() tick()
        assert(a.other==b)
        recv("-",2)
        tick() tick()
        assert(a.other==b and #sent==1)
    end
end
scenario(true)
scenario(false)
scenario(true,true)
scenario(false,true)
scenario(true,true,true)
scenario(false,false,true)
scenario(true,true,"barge")
scenario(false,false,"barge")

scenario(true,"BP_MountedCable_Electric_Thick_C")
scenario(false,"BP_MountedCable_Electric_Thin_C")
scenario(false,false,true,true)
