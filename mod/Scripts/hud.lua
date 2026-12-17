-- GPL-3.0. Screen-space crew compass using the game's floating text widget.
local M={}
local log,pc,enabled,last=nil,nil,true,-100
local widgetClass="/Game/UI/Game/HUD/BP_FloatingTextWidget_Default.BP_FloatingTextWidget_Default_C"
local function valid(x) return x and x:IsValid() end

function M.init(printer,controller)
    log,pc=printer,controller
    if Key and Key.F7 then RegisterKeyBind(Key.F7,function() enabled=not enabled end) end
end

function M.remove(p)
    if p.marker then pcall(function() p.marker:RemoveFromParent() end) end
    p.marker,p.caption=nil,nil
end

function M.bearing(origin,target,yaw)
    local x,y,z=target.X-origin.X,target.Y-origin.Y,target.Z-origin.Z
    local angle=(math.deg(math.atan(y,x))-yaw+180)%360-180
    local dir=math.abs(angle)<12 and "Ahead" or math.abs(angle)>158 and "Behind"
        or ((angle<0 and "Left " or "Right ")..math.floor(math.abs(angle)+.5).." deg")
    local height=math.abs(z)>=300 and string.format("  %+.0fm",z/100) or ""
    return string.format("%s   %.0fm%s",dir,math.sqrt(x*x+y*y+z*z)/100,height)
end

local function draw(controller,p,row)
    local camera=controller.PlayerCameraManager
    local location=camera:GetCameraLocation()
    local text=string.format("P%d  %s   /   %s",p.id,p.name,
        M.bearing(location,p.actor:K2_GetActorLocation(),camera:GetCameraRotation().Yaw))
    local w=p.marker
    if not valid(w) then
        local lib=StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        local cls=StaticFindObject(widgetClass)
        if not valid(cls) then return end
        w=lib:Create(controller,cls,controller)
        if not valid(w) then return end
        p.marker=w
        w.bAutoReveal,w.bAutoHide=false,false
        w:AddToViewport(20)
        w:StopAllAnimations()
        w:SetVisibility(3) -- visible, no hit testing
        w:SetRenderOpacity(1)
        w:SetAlignmentInViewport({X=.5,Y=0})
        w:SetDesiredSizeInViewport({X=560,Y=38})
        if valid(w.MainImage) then w.MainImage:SetVisibility(1) end
        if valid(w.SecondaryTextTB) then w.SecondaryTextTB:SetVisibility(1) end
        log("crew compass active for P%d",p.id)
    end
    if p.row~=row or not p.caption then
        -- SetPositionInViewport resets the anchors to top-left.
        w:SetPositionInViewport({X=0,Y=60+row*34},false)
        w:SetAnchorsInViewport({Minimum={X=.5,Y=0},Maximum={X=.5,Y=0}})
        p.row=row
    end
    if p.caption~=text then
        w:SetText(FText(text))
        p.caption=text
    end
end

function M.tick(t,peers)
    if t-last<.15 then return end
    last=t
    local row=0
    for i=1,4 do
        local p=peers[i]
        if p then
            if enabled and p.last and t-p.last<4 and valid(p.actor) then
                local ok,err=pcall(draw,pc(),p,row)
                if not ok and not p.hudError then
                    log("crew compass P%d: %s",i,tostring(err))
                    p.hudError=true
                end
                row=row+1
            else M.remove(p) end
        end
    end
end
return M
