-- GPL-3.0. Viewport nameplates use no depth test or visibility trace.
local M={}
local log,pc,enabled,last=nil,nil,true,-100
local layout,refreshAt,width,height=nil,-1,nil,nil
local widgetClass="/Game/UI/Game/HUD/BP_FloatingTextWidget_Default.BP_FloatingTextWidget_Default_C"
local function valid(x) return x and x:IsValid() end

function M.init(printer,controller)
    layout,refreshAt=nil,-1
    log,pc,enabled,last=printer,controller,true,-100
    if Key and Key.F7 then require("lifetime").key(Key.F7,function() enabled=not enabled end) end
end

function M.remove(p)
    if p.marker then pcall(function() p.marker:RemoveFromParent() end) end
    p.marker,p.caption,p.x,p.y,p.anchor,p.meters=nil,nil,nil,nil,nil,nil
end

function M.bearing(origin,target,yaw)
    local x,y,z=target.X-origin.X,target.Y-origin.Y,target.Z-origin.Z
    local angle=(math.deg(math.atan(y,x))-yaw+180)%360-180
    local dir=math.abs(angle)<12 and "Ahead" or math.abs(angle)>158 and "Behind"
        or ((angle<0 and "Left " or "Right ")..math.floor(math.abs(angle)+.5).." deg")
    local height=math.abs(z)>=300 and string.format("  %+.0fm",z/100) or ""
    return string.format("%s   %.0fm%s",dir,math.sqrt(x*x+y*y+z*z)/100,height)
end

-- Project in logical UMG coordinates so resolution scaling is applied once.
-- Return a compass row for a teammate behind the camera or outside the view.
function M.project(controller,target)
    local now=os.clock()
    if not layout or now>=refreshAt then
        local lib=StaticFindObject("/Script/UMG.Default__WidgetLayoutLibrary")
        local size=lib:GetViewportSize(controller)
        local scale=lib:GetViewportScale(controller)
        if not size or not scale or scale<=0 then return end
        width,height=size.X/scale,size.Y/scale
        layout,refreshAt=lib,now+.25
    end
    local lib=layout
    local out={}
    local visible=lib:ProjectWorldLocationToWidgetPosition(controller,
        {X=target.X,Y=target.Y,Z=target.Z+115},out,true)
    if not visible then return end
    local point=out.ScreenPosition or out
    if not point.X or not point.Y then error("missing UMG screen position") end
    if point.X<0 or point.X>width or point.Y>height then return end
    if point.Y<0 then
        -- A nearby head can be just above the viewport. Keep its label
        -- pinned above the torso while the teammate is still on-screen.
        local body={}
        if not lib:ProjectWorldLocationToWidgetPosition(controller,target,body,true) then return end
        body=body.ScreenPosition or body
        if not body.Y or body.Y<0 then return end
    end
    return math.max(150,math.min(width-150,point.X)),math.max(52,math.min(height-60,point.Y-38)),height
end

local function draw(controller,p,row,placed)
    local camera=controller.PlayerCameraManager
    local location=camera:GetCameraLocation()
    local target=p.actor:K2_GetActorLocation()
    local ok,x,y,height=pcall(M.project,controller,target)
    local text
    if not ok then
        if not p.projectionError then log("marker projection: %s",tostring(x)) p.projectionError=true end
        x=nil
    end
    if x then
        local d=math.sqrt((target.X-location.X)^2+(target.Y-location.Y)^2+(target.Z-location.Z)^2)
        if not p.meters or math.abs(p.meters-d/100)>.62 then p.meters=math.floor(d/100+.5) end
        text=string.format("P%d   %s   /   %d m",p.id,p.name,p.meters)
        if not p.projected then log("crew nameplate P%d projected",p.id) p.projected=true end
    else
        x,y=0,58+row*36
        text=string.format("P%d   %s   /   %s",p.id,p.name,M.bearing(location,target,camera:GetCameraRotation().Yaw))
    end
    local centered=x==0
    for _=1,3 do
        local conflict=false
        for _,pt in ipairs(placed) do
            if (centered or pt.centered or math.abs(pt.x-x)<260) and math.abs(pt.y-y)<35 then
                conflict=true
                break
            end
        end
        if not conflict then break end
        y=y+((height and y>height-126) and -36 or 36)
    end
    placed[#placed+1]={x=x,y=y,centered=centered}
    local w=p.marker
    if not valid(w) then
        local lib=StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary")
        local cls=StaticFindObject(widgetClass)
        if not valid(cls) then return end
        w=lib:Create(controller,cls,controller)
        if not valid(w) then return end
        p.marker,p.x,p.y,p.caption=w,nil,nil,nil
        w.bAutoReveal,w.bAutoHide=false,false
        w:AddToViewport(90)
        w:StopAllAnimations()
        w:SetVisibility(3) -- visible, no hit testing
        w:SetRenderOpacity(1)
        w:SetAlignmentInViewport({X=.5,Y=0})
        w:SetDesiredSizeInViewport({X=560,Y=38})
        if valid(w.MainImage) then w.MainImage:SetVisibility(1) end
        if valid(w.SecondaryTextTB) then w.SecondaryTextTB:SetVisibility(1) end
        log("crew marker active for P%d",p.id)
    end
    x,y=math.floor(x+.5),math.floor(y+.5)
    if p.x~=x or p.y~=y then
        w:SetPositionInViewport({X=x,Y=y},false)
        if centered or p.anchor then
            local ax=centered and .5 or 0
            w:SetAnchorsInViewport({Minimum={X=ax,Y=0},Maximum={X=ax,Y=0}})
        end
        p.anchor=centered
        p.x,p.y=x,y
    end
    if p.caption~=text then
        w:SetText(FText(text))
        p.caption=text
    end
end

function M.tick(t,peers)
    if t-last<.006 then return end
    last=t
    local row,placed=0,{}
    for i=1,4 do
        local p=peers[i]
        if p then
            if enabled and p.last and t-p.last<4 and valid(p.actor) then
                local ok,err=pcall(draw,pc(),p,row,placed)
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
