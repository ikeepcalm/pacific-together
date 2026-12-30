-- Drive the actual PacificTogether.pak entry path on both peers. No synthetic seat RPC.
return function(T)
    local C = require("scenarios.carlib")(T)
    local S = require("scenarios.sessionlib")(T)
    local host = T.ROLE == "host"
    local zone = os.getenv("PT_CAR_ZONE") == "1"
    local function inZone()
        return S.gameplay(T.map()) and T.map() ~= "RB_Garage"
    end
    local function doors()
        local c = C.car()
        local parts = {}
        for _, name in ipairs({"SLOT_FrontLeftDoor","SLOT_FrontRightDoor","SLOT_RearLeftDoor","SLOT_RearRightDoor","SLOT_Hood"}) do
            local ok, part = pcall(function() return c[name]:GetItemActor({}) end)
            if ok and part and part:IsValid() then parts[name] = part end
        end
        return parts
    end
    local steps = {}
    local function add(s) steps[#steps+1] = s end
    local function check(name, cond, timeout)
        add({check=name, cond=cond, timeout=timeout or 25})
    end
    local got = {}
    local function moved(origin)
        local pos=C.car():K2_GetActorLocation()
        return (pos.X-origin.X)^2+(pos.Y-origin.Y)^2 > 10^2
    end
    local function has(k)
        while true do
            local key, data = PTNative_MsgPoll("t.")
            if not key then break end
            got[key] = data
        end
        return got[k] ~= nil
    end
    local function send(key)
        if host then PTNative_MsgToGuest(S.remotePCs()[1]:GetAddress(),key,"")
        else PTNative_MsgToHost(T.localPC():GetAddress(),key,"") end
    end
    local function seated(p,side)
        local c = C.car()
        return p and c and p:GetAttachParentActor():IsValid() and p:GetAttachParentActor():GetAddress()==c:GetAddress()
            and C.toLocal(c,p:K2_GetActorLocation()).Y*side > 15
    end
    local function outside(p)
        return p and not p:GetAttachParentActor():IsValid() and p:GetActorEnableCollision() and p.CharacterMovement.MovementMode==1
    end
    local function enter(side,tag)
        add({run=function()
            local gs=require("UEHelpers").GetGameplayStatics()
            if host and gs:IsGamePaused(T.world()) then gs:SetGamePaused(T.world(),false) end
            local c = C.car()
            local at = C.toWorld(c,C.v(56,side*175,50))
            T.myPawn():K2_SetActorLocation(at,false,{},true)
        end})
        add({wait=1})
        add({run=function()
            local c=C.car()
            local slot=side>0 and c.SLOT_FrontRightDoor or c.SLOT_FrontLeftDoor
            T.log("PT|info native entry %s at %s",tag,C.fmt(C.toLocal(c,T.myPawn():K2_GetActorLocation())))
            slot:GetItemActor({}):StartEntry(false)
        end})
        check(tag,function() return seated(T.myPawn(),side) and T.first("BP_CarManager_C").PlayerCarState==1 end,10)
        add({wait=2})
        add({run=function()
            local pc=T.localPC()
            local gs=require("UEHelpers").GetGameplayStatics()
            T.log("PT|info native time=%s paused=%s",tostring(gs:GetTimeSeconds(T.world())),tostring(gs:IsGamePaused(T.world())))
            T.log("PT|info native view %s target=%s camera=%s pawn=%s state=%s",tag,T.name(pc:GetViewTarget()),
                C.fmt(C.toLocal(C.car(),pc.PlayerCameraManager:GetCameraLocation())),
                C.fmt(C.toLocal(C.car(),T.myPawn():K2_GetActorLocation())),tostring(T.first("BP_CarManager_C").PlayerCarState))
        end})
        check(tag.."_view",function()
            if T.localPC():IsLookInputIgnored() then return false end
            local v=C.toLocal(C.car(),T.localPC().PlayerCameraManager:GetCameraLocation())
            return math.abs(v.Y-side*45.8)<10 and math.abs(v.Z-62)<12 and math.abs(v.X-44.7)<15
        end,4)
    end
    local function leave(tag)
        add({run=function() C.callBP(T.myPawn(),"Exit Car",false,false) end})
        check(tag,function() return outside(T.myPawn()) end)
        add({wait=1})
    end
    if host then
        for _,s in ipairs(T.loadFixture("garage")) do add(s) end
        if zone then
            add({run=function()
                require("UEHelpers").GetGameplayStatics():SetGamePaused(T.world(),false)
                StaticFindObject("/Game/Systems/ScriptingLibraries/BFL_ProgressionHelpers.Default__BFL_ProgressionHelpers_C"):TravelToNextLeg(T.world())
            end})
            check("zone_loaded",function() return inZone() and C.car() ~= nil end,240)
        end
        check("guest_ready",function() return S.guestChar() and has("t.ready") end,160)
    else
        add(T.onMap("RB_MainMenu",90))
        check("joined",function() return (not zone or inZone()) and T.netMode()=="client" and C.car() and T.cls(T.myPawn())==T.CHAR end,200)
        add({run=function() T.intent("g.net.testready","") end})
        check("baseline",function() return has("t.baseline") end,100)
        add({run=function() send("t.ready") end})
    end
    if zone then
        local function gate() return T.first("BP_LevelTransition_EnterExit_C") end
        local function red()
            local g=gate()
            local c=g and g["Gate Lock Mat"]:K2_GetVectorParameterValue(FName("Color"))
            return c and c.R > c.G and c.R > c.B or false
        end
        if host then
            check("zone_guest_name",function()
                local pc=S.remotePCs()[1]
                return pc and #pc.PlayerState:GetPlayerName():ToString()<64 or false
            end,10)
            add({run=function()
                local g=gate()
                if g then g:UpdateLightColor(false) end
                send("t.red")
            end})
        else
            check("spawn_camera_and_movement",function()
                local pc, pawn=T.localPC(), T.myPawn()
                return pc and pawn and not pc:IsLookInputIgnored() and not pc:IsMoveInputIgnored()
                    and (pawn.CharacterMovement.MovementMode==1 or pawn.CharacterMovement.MovementMode==3) or false
            end,12)
            check("guest_sees_red_gate",function() return has("t.red") and red() end,15)
        end
    end
    local function approach(direction)
        add({run=function()
            local c=C.car()
            local w=C.toWorld(c,C.v(56,direction*175,10))
            S.guestChar():K2_HandleSetCharacterLocation({Rotation={X=0,Y=0,Z=0,W=1},
                Translation={X=w.X,Y=w.Y,Z=c:K2_GetActorLocation().Z+10},Scale3D={X=1,Y=1,Z=1}},false,false)
        end})
        add({wait=2})
    end
    for i,side in ipairs({1,-1}) do
        if host then
            enter(-side,"host_"..i)
            if i==1 then
                approach(-1)
                add({run=function() send("t.occupied") end})
                check("driver_keeps_seat",function()
                    return has("t.blocked") and seated(T.myPawn(),-1) and outside(S.guestChar())
                end,25)
            end
            approach(side)
            add({run=function() send("t.enter"..i) end})
            check("both_"..i,function()
                return has("t.in"..i) and seated(S.guestChar(),side) and seated(T.myPawn(),-side)
            end,45)
            if i==2 then
                check("guest_started_engine",function()
                    local cm=T.first("BP_CarManager_C")
                    return cm.CarIgnitionState==2 and cm.MyCarGearBox==0
                end,12)
                local origin
                add({run=function()
                    origin=C.car():K2_GetActorLocation()
                    send("t.drive")
                end})
                check("host_sees_motion",function() return moved(origin) end,7)
                add({run=function() send("t.park") end})
                check("guest_parked",function()
                    local cm=T.first("BP_CarManager_C")
                    return cm.CarIgnitionState==0 and cm.MyCarGearBox==1
                end,10)
            else
                local lights,wipers
                add({run=function()
                    local cm=T.first("BP_CarManager_C")
                    lights,wipers=cm.CarLightsOn,cm.WiperBladesOnOff
                    send("t.controls")
                end})
                check("passenger_controls",function()
                    local cm=T.first("BP_CarManager_C")
                    return cm.CarLightsOn~=lights and cm.WiperBladesOnOff~=wipers
                end,10)
                add({wait=2})
                add({run=function()
                    local cm=T.first("BP_CarManager_C")
                    T.log("PT|info native lights %s -> %s wipers %s -> %s",tostring(lights),tostring(cm.CarLightsOn),tostring(wipers),tostring(cm.WiperBladesOnOff))
                end})
                check("no_toggle_echo",function()
                    local cm=T.first("BP_CarManager_C")
                    return cm.CarLightsOn~=lights and cm.WiperBladesOnOff~=wipers
                end,1)
            end
            add({run=function() send("t.leave"..i) end})
            check("guest_walks_"..i,function() return has("t.out"..i) and outside(S.guestChar()) end,40)
            leave("host_walks_"..i)
        else
            if i==1 then
                check("near_occupied_door",function()
                    return has("t.occupied") and C.toLocal(C.car(),T.myPawn():K2_GetActorLocation()).Y < -100
                end,60)
                add({run=function() C.car().SLOT_FrontLeftDoor:GetItemActor({}):StartEntry(false) end})
                add({wait=1})
                check("occupied_door_blocked",function()
                    return outside(T.myPawn()) and T.first("BP_CarManager_C").PlayerCarState==0
                end,1)
                add({run=function() send("t.blocked") end})
            end
            check("host_ready_"..i,function() return has("t.enter"..i) end,90)
            enter(side,"guest_"..i)
            add({run=function() send("t.in"..i) end})
            if i==2 then
                local initialDoors
                add({run=function()
                    initialDoors=doors()
                    C.car():ManualSetIgnition_NoAnim(2)
                    C.car():ManualActivate_Gearbox(0,true)
                end})
                check("client_parts_stable_at_start",function()
                    local c=C.car()
                    if not c.Chassis:IsSimulatingPhysics(FName("None")) or not next(initialDoors) then return false end
                    local current=doors()
                    for name,part in pairs(initialDoors) do
                        if not part:IsValid() or not current[name] or part:GetAddress()~=current[name]:GetAddress() then return false end
                        local l=C.toLocal(c,part.MainMesh:K2_GetComponentLocation())
                        if math.abs(l.X)>300 or math.abs(l.Y)>150 or math.abs(l.Z)>200 then return false end
                    end
                    return true
                end,6)
                check("driver_camera_lag_limited",function()
                    local arm = C.car().SpringArm_CameraCalc
                    return arm.bEnableCameraLag == false and arm.bDoCollisionTest == false
                        and C.car()["CarActor Rotation Update Speed"] >= 60
                        and math.abs(C.car().PredictiveTurnAmount_HighSpeed) <= 3
                end,4)
                check("drive_requested",function() return has("t.drive") end,20)
                local origin
                local turning, samples, worst = false,0,0
                LoopInGameThreadWithDelay(16,function()
                    if not turning then return end
                    local c=C.car()
                    local v=C.toLocal(c,c.FirstPersonCamera:K2_GetComponentLocation())
                    worst=math.max(worst,math.abs(v.Y+45.8),math.abs(v.Z-62))
                    samples=samples+1
                    if T.MUTATE=="turnview" and samples<=10 then
                        local eye=C.toLocal(c,T.localPC().PlayerCameraManager:GetCameraLocation())
                        local nearest=999
                        for _,ch in ipairs(FindAllOf("PDP_MainCharacter_C") or {}) do
                            if T.inWorld(ch) and ch:GetAddress()~=T.myPawn():GetAddress() then
                                local h=C.toLocal(c,ch.Mesh:GetSocketLocation(FName("head")))
                                nearest=math.min(nearest,math.sqrt((h.X-v.X)^2+(h.Y-v.Y)^2+(h.Z-v.Z)^2))
                            end
                        end
                        T.log("PT|eyes frame=%d eye=%.1f,%.1f,%.1f head=%.1f",samples,eye.X,eye.Y,eye.Z,nearest)
                        T.console("Shot showui")
                    end
                    if samples==2 then
                        c.Chassis:SetPhysicsLinearVelocity(C.v(0,0,0),false,FName("None"))
                        c.Chassis:SetPhysicsAngularVelocityInDegrees(C.v(0,0,0),false,FName("None"))
                    end
                end)
                add({run=function()
                    origin=C.car():K2_GetActorLocation()
                    -- CarSync v3 takes motion from the guest's simulated chassis.
                    local c = C.car()
                    local f = c:GetActorForwardVector()
                    turning=true
                    c.Chassis:SetPhysicsLinearVelocity(C.v(f.X*2400,f.Y*2400,0),false,FName("None"))
                    c.Chassis:SetPhysicsAngularVelocityInDegrees(C.v(0,0,125),false,FName("None"))
                end})
                check("guest_sees_motion",function() return moved(origin) end,6)
                add({run=function()
                    local c = C.car()
                    c.Chassis:SetPhysicsLinearVelocity(C.v(0,0,0),false,FName("None"))
                    c.Chassis:SetPhysicsAngularVelocityInDegrees(C.v(0,0,0),false,FName("None"))
                end})
                check("driver_view_after_right_turn",function()
                    turning=false
                    if T.localPC().PlayerCameraManager:GetFOVAngle()<=1 then return false end
                    T.log("PT|turn camera samples=%d worst=%.1f",samples,worst)
                    if samples<2 or worst>12 then return false end
                    local v=C.toLocal(C.car(),T.localPC().PlayerCameraManager:GetCameraLocation())
                    return math.abs(v.Y+45.8)<10 and math.abs(v.Z-62)<12
                end,3)
                check("park_requested",function() return has("t.park") end,25)
                add({run=function()
                    C.car():ManualActivate_Gearbox(1,true)
                    C.car():ManualSetIgnition_NoAnim(0)
                end})
            else
                check("controls_requested",function() return has("t.controls") end,15)
                add({run=function()
                    C.car():ToggleHeadlights()
                    C.car():ToggleWiperBlades()
                end})
            end
            check("leave_"..i,function() return has("t.leave"..i) end)
            leave("guest_walks_"..i)
            add({run=function() send("t.out"..i) end})
        end
    end
    if zone then
        if host then
            enter(-1,"host_before_return")
            add({run=function()
                send("t.return")
                T.first("BP_ProgressionManager_C"):TravelToGarage(2,false,false,false,1,{})
            end})
            check("host_returned_to_garage",function() return T.map()=="RB_Garage" and C.car()~=nil end,120)
            check("guest_rejoined_garage",function() return S.guestChar()~=nil and has("t.back") end,120)
            check("host_not_moved_to_passenger",function() return not seated(T.myPawn(),1) end,5)
        else
            check("client_rejoined_garage",function()
                return T.map()=="RB_Garage" and T.netMode()=="client" and T.cls(T.myPawn())==T.CHAR
            end,180)
            add({run=function() send("t.back") end})
        end
    end
    if host then add({run=function() send("t.done") end})
    else check("host_done",function() return has("t.done") end,40) end
    return steps
end
