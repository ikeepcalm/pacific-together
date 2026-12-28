-- Host starts a new game in isolated slot 6. Both wait, then Enter releases the credits.
-- The first E vote must not skip. The second vote ends both sequences.
-- -Mutate wall also fires the Q00 completion event and checks the guest after travel.
-- -Mutate fullintro / fullwall let the credits finish naturally.
return function(T)
    local L = require("scenarios.sessionlib")(T)
    local got = {}
    local function g(kind)
        while true do
            local k, d = PTNative_MsgPoll("t.")
            if not k then break end
            got[k] = d
        end
        return got[kind]
    end
    -- Map-loading smoke test. Opening the map directly does not exercise quest triggers.
    if T.MUTATE == "storymaps" then
        local maps = {
            "Narrative_Forest_MidZone_Ogre_05",
            "Narrative_Swamp_DeepFacility_Minotaur_06",
            "Narrative_Rocky_InnerWall_Cyclops_07",
        }
        local steps = { T.onMap("RB_MainMenu", 90) }
        local function add(step) steps[#steps + 1] = step end
        if T.ROLE == "host" then
            add({ run = function() T.console("open " .. T.GARAGE) end })
            add({ check = "guest_joined_garage", timeout = 100, cond = function()
                return T.map() == "RB_Garage" and L.guestChar() ~= nil
            end })
        end
        for i, map in ipairs(maps) do
            local message = "t.storymap." .. i
            if T.ROLE == "host" then
                add({ run = function() T.console("open /Game/Maps/Narrative/" .. map .. "/" .. map) end })
                add({ check = "host_loads_story_map_" .. i, timeout = 65, cond = function()
                    return T.map() == map and T.netMode() == "listen"
                end })
                add({ check = "both_on_story_map_" .. i, timeout = 70, cond = function()
                    return L.guestChar() ~= nil and g(message) == map
                end })
            else
                add({ check = "guest_loads_story_map_" .. i, timeout = 110, cond = function()
                    return T.map() == map and T.netMode() == "client" and T.cls(T.myPawn()) == T.CHAR
                end })
                add({ run = function() PTNative_MsgToHost(T.localPC():GetAddress(), message, map) end })
            end
        end
        add({ wait = 5 })
        return steps
    end

    local function introSeat(credits)
        local me = T.myPawn()
        if T.cls(me) ~= T.CHAR then return false end
        local car = me:GetAttachParentActor()
        if T.cls(car) ~= "BP_PlayerCar_Intro_C" then return false end
        local pc = T.localPC()
        local k = StaticFindObject("/Script/Engine.Default__KismetMathLibrary")
        local function side(loc) return k:InverseTransformLocation(car:GetTransform(), loc).Y end
        local y = side(me:K2_GetActorLocation())
        if T.ROLE == "host" then
            local guest = L.guestChar()
            if y > -30 or not guest or not guest:GetAttachParentActor():IsValid()
                or guest:GetAttachParentActor():GetAddress() ~= car:GetAddress()
                or side(guest:K2_GetActorLocation()) < 30 then return false end
        elseif y < 30 then return false end
        if credits then
            for _,a in ipairs(FindAllOf("LevelSequenceActor") or {}) do
                if T.inWorld(a) and a:GetFName():ToString():find("SEQ_OpeningCredits") then
                    return a:GetSequencePlayer():IsPaused()
                end
            end
            return false
        end
        if pc:GetViewTarget():GetAddress() ~= car:GetAddress() then return false end
        local camY = side(pc.PlayerCameraManager:GetCameraLocation())
        T.log("PT|intro seat %.1f camera %.1f", y, camY)
        return math.abs(camY - y) < 12
    end
    local function canSkip()
        for _, l in ipairs(FindAllOf("LevelScriptActor") or {}) do
            local ok, c = pcall(function() return l:IsValid() and l.CanSkip and not l:GetFullName():find("/Engine/Transient", 1, true) end)
            if ok and c == true then return true end
        end
        return false
    end

    local late = T.MUTATE == "latewall"
    local wall = late or T.MUTATE == "wall" or T.MUTATE == "fullwall"
    local full = T.MUTATE == "fullintro" or T.MUTATE == "fullwall"
    local function introCar()
        local p = T.myPawn()
        if T.cls(p) == T.CHAR then
            local car = p:GetAttachParentActor()
            if T.cls(car) == "BP_PlayerCar_Intro_C" then return car end
        end
    end
    local function controls()
        local car = introCar()
        local cm = FindFirstOf("BP_CarManager_C")
        if car and cm and cm:IsValid() then
            return string.format("%d%d%d",cm.CarLightsOn and 1 or 0,car.CarState_WiperBlades and 1 or 0,cm.HornOn and 1 or 0)
        end
    end
    if T.ROLE == "host" then
        local steps = {
            T.onMap("RB_MainMenu", 90),
            { wait = 5 },
            { run = function() T.console("open " .. T.GARAGE) end },
            { check = "host_listen_garage", timeout = 120, cond = function() return T.netMode() == "listen" and T.listening() and T.map() == "RB_Garage" end },
            { check = "host_guest_possessed", timeout = 240, cond = function() return L.guestChar() ~= nil end },
            { wait = 5 },
            { run = function() T.log("PT|info UserNewGame -> %s", tostring(T.saveMgr():UserNewGame(6, 1))) end },
            { check = "host_in_opening", timeout = 240, cond = function() return L.gameplay(T.map()) and T.map() ~= "RB_Garage" end },
            { check = "host_guest_back", timeout = 180, cond = function() return L.guestChar() ~= nil end },
            { check = "host_can_skip", timeout = 120, cond = canSkip },
            { check = "guest_can_skip", timeout = 120, cond = function() return g("t.can") == "1" end },
            { check = "separate_seats_during_credits", timeout = 15, cond = function()
                return introSeat(true) and g("t.seat") == "credits"
            end },
            { wait = 2 },
            { run = function() T.console("ptintrostart") end },
            { wait = 2 },
            { run = function() if not full then PTNative_MsgToGuest(L.remotePCs()[1]:GetAddress(), "t.press", "1") end end },
            { wait = 2 },
            { check = "one_vote_does_not_skip", timeout = 2, cond = canSkip },
            { run = function() if not full then T.console("ptskip") end end },
            { check = "host_opening_skipped", timeout = full and 150 or 20, cond = function() return not canSkip() end },
            { check = "guest_opening_skipped", timeout = 20, cond = function() return g("t.can") == "0" end },
            { check = "separate_cabin_views", timeout = 35, cond = function()
                return introSeat(false) and g("t.seat") == "cabin"
            end },
            { wait = 5 },
            { check = "passenger_stays_right", timeout = 5, cond = function()
                return introSeat(false) and g("t.seat") == "cabin"
            end },
        }
        if late then
            -- Start a new game directly while the guest process is still offline.
            for i=1,4 do table.remove(steps,3) end
            table.insert(steps,5,{check="waiting_before_guest",timeout=12,cond=function()
                if L.guestChar() then return false end
                for _,a in ipairs(FindAllOf("LevelSequenceActor") or {}) do
                    if T.inWorld(a) and a:GetFName():ToString():find("SEQ_OpeningCredits")
                        and a:GetSequencePlayer():IsPaused() then
                        for _,b in ipairs(FindAllOf("Border") or {}) do
                            if b:IsValid() and b:GetFName():ToString()=="PTCardFrame" and b:GetVisibility()==3 then return true end
                        end
                    end
                end
                return false
            end})
        end
        local function add(s) steps[#steps+1] = s end
        if wall then
            add({ run = function()
                local c = introCar()
                c:ToggleHeadlights()
                c:ToggleWiperBlades()
                FindFirstOf("BP_CarManager_C"):StartHornHonk(FName("Player"))
            end })
            add({ wait = 2 })
            add({ check = "guest_controls", timeout = 8, cond = function()
                T.log("PT|controls %s peer %s",tostring(controls()),tostring(g("t.ctl")))
                return controls() == g("t.ctl") and controls():sub(3) == "1"
            end })
            add({run=function()
                for _,name in ipairs({"intro_throttle","intro_brakes","SteerIntro","HeadlightsIntro","WipersIntro"}) do
                    T.first("BP_InputManager_C"):HideTutorialPrompt(FName(name))
                end
                PTNative_MsgToGuest(L.remotePCs()[1]:GetAddress(),"t.reverse",controls())
            end})
            add({check="guest_switches_reach_host",timeout=8,cond=function()
                return controls():sub(1,2)=="00" and g("t.ctl")==controls()
            end})
            add({wait=2})
            add({check="switches_stay_off",timeout=2,cond=function() return controls():sub(1,2)=="00" end})
            add({ run = function()
                FindFirstOf("BP_CarManager_C"):EndHornHonk(FName("Player"))
                for _,a in ipairs(FindAllOf("LevelScriptActor") or {}) do
                    if T.inWorld(a) and T.cls(a) == T.map() .. "_C" then
                        a:MissionBind_QD_Q00_Intro_Mission_A_Finished(nil,true)
                        return
                    end
                end
            end })
            add({ check = "guest_powerdown", timeout=10, cond=function() return g("t.power")=="1" end })
            add({ check = "guest_through_wall", timeout=15, cond=function() return g("t.wall")=="1" end })
            add({ check = "rejoined_after_wall", timeout=70, cond=function()
                return T.map() == "RB_Garage" and L.guestChar() ~= nil and g("t.back")=="1"
            end })
            add({wait=20})
            add({check="guest_visible_after_wakeup",timeout=15,cond=function()
                local a,b=T.myPawn():K2_GetActorLocation(),L.guestChar():K2_GetActorLocation()
                local x,y,z=(g("t.visible") or ""):match("^([%d%-]+),([%d%-]+),([%d%-]+)$")
                return x and (x-b.X)^2+(y-b.Y)^2+(z-b.Z)^2<150^2 and (a.X-b.X)^2+(a.Y-b.Y)^2+(a.Z-b.Z)^2<800^2
            end})
        end
        add({ run = function()
            local pc = L.remotePCs()[1]
            if pc then PTNative_MsgToGuest(pc:GetAddress(), "t.done", "1") end
        end })
        add({ wait = 3 })
        return steps
    end

    local mark, switched, walkAt, origin, yaw, garageAt
    LoopInGameThreadWithDelay(16,function()
        if not walkAt or os.clock()-walkAt>1.2 then return end
        local pc=T.localPC()
        pc["InpAxisEvt_Forward/Backward_K2Node_InputAxisEvent_5"](pc,1)
        pc["InpAxisEvt_LookLeft/Right_K2Node_InputAxisEvent_6"](pc,2)
    end)
    local pressed, sawCredits = false, false
    return {
        T.onMap("RB_MainMenu", 90),
        { check = late and "client_in_opening" or "client_in_garage", timeout = 400, cond = function() return T.netMode() == "client" and T.map() == (late and "Narrative_Forest_OlympicOpening_Sentry_01" or "RB_Garage") and T.cls(T.myPawn()) == T.CHAR end },
        { run = function() mark = L.mark() end },
        { check = "client_back_after_new_game", timeout = 300, cond = function() return (late or L.reloadedNoMenu(mark)) and T.netMode() == "client" end },
        { check = "guest_reports", timeout = 600, cond = function()
            if wall and sawCredits then
                local c = introCar()
                if c then
                    PTNative_MsgToHost(T.localPC():GetAddress(),"t.ctl",controls() or "-")
                    if g("t.reverse") and not switched then
                        switched=true
                        c:ToggleHeadlights()
                        c:ToggleWiperBlades()
                    end
                    if c.PowerDown:IsPlaying() and not FindFirstOf("BP_CarManager_C").HornOn then
                        local level=T.first(T.map().."_C")
                        if level and level.SuckTurnOffTimeline:GetPlaybackPosition()>0 then
                            PTNative_MsgToHost(T.localPC():GetAddress(),"t.power","1")
                        end
                    end
                    if c.ThroughWallCarAnim:IsPlaying() then PTNative_MsgToHost(T.localPC():GetAddress(),"t.wall","1") end
                elseif T.map()=="RB_Garage" and T.netMode()=="client" and T.cls(T.myPawn())==T.CHAR then
                    garageAt=garageAt or os.clock()
                    PTNative_MsgToHost(T.localPC():GetAddress(),"t.back","1")
                    local w=T.first("BP_Player_WakeupCameraActor_C")
                    local tod=T.first("BP_ToDManager_C")
                    if tod then
                        local white=w and w.PostProcess_FadeFromWhite.BlendWeight or 0
                        T.log("PT|wake white=%.2f global=%.2f",white,tod.PostProcessTransitionValue)
                        local clear=white<0.01 and tod.PostProcessTransitionValue<0.01 and T.localPC():GetViewTarget():GetAddress()==T.myPawn():GetAddress()
                        local v=T.myPawn():K2_GetActorLocation()
                        if clear and not walkAt and os.clock()-garageAt>17 and T.myPawn().ALS_MovementMode==1 and T.myPawn().CharacterMovement.MovementMode==1 then
                            walkAt,origin,yaw=os.clock(),v,T.localPC():GetControlRotation().Yaw
                        end
                        if walkAt and os.clock()-walkAt>1.2 then
                            local d=math.sqrt((v.X-origin.X)^2+(v.Y-origin.Y)^2)
                            local turn=math.abs(T.localPC():GetControlRotation().Yaw-yaw)
                            T.log("PT|walk d=%.1f turn=%.1f",d,turn)
                            clear=clear and d>10 and turn>1
                        else clear=false end
                        clear=clear and not T.myPawn():GetAttachParentActor():IsValid() and not T.localPC():IsMoveInputIgnored()
                            and not T.localPC():IsLookInputIgnored()
                        PTNative_MsgToHost(T.localPC():GetAddress(),"t.visible",clear and string.format("%.0f,%.0f,%.0f",v.X,v.Y,v.Z) or "0")
                    end
                end
                if not c then return g("t.done") ~= nil end
            end
            local credits = canSkip()
            sawCredits = sawCredits or credits
            PTNative_MsgToHost(T.localPC():GetAddress(), "t.can", credits and "1" or "0")
            local phase = credits and "credits" or "cabin"
            PTNative_MsgToHost(T.localPC():GetAddress(), "t.seat", sawCredits and introSeat(credits) and phase or "-")
            if g("t.press") and not pressed then pressed = true; T.console("ptskip") end
            return g("t.done") ~= nil
        end },
    }
end
