-- The new-game opening (the story title cards) is skipped with E, for both players at once (from PDCoopNet's cutscene.lua, MIT,
-- BroZYTnikkkk). The intro map's level script skips it itself on Interact while its CanSkip is set (it moves the opening sequence to
-- its end), but the player controller binds Interact too, consumes the key and comes first in the input stack: in co-op nobody could
-- skip it (PDCoopNet owner's playtest; calling the level's Interact event directly skipped at once, their exp232).
-- Opening credits use a host start and unanimous skip. Other scenes keep the shared skip.
-- Inert outside a session (Q7).
local UEHelpers = require("UEHelpers")
local common = require("common")
local net = require("net")
local safety = require("safety")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "nocutscene" }
local INTERACT = "InpActEvt_Interact_K2Node_InputActionEvent_0"

-- the intro's level scripts that can skip now; a stale copy in /Engine/Transient keeps CanSkip true for good (seen on a host,
-- 2026-10-28): pressing it does nothing, and the live one in the PersistentLevel stayed unskipped
-- garage level scripts have a CanSkip too but no Interact event: every E logged an error (hand test 2026-11-01); skipped after one try
local bad, pendingSkip = {}, nil
local function currentMap()
    local world = UEHelpers.GetWorld()
    if world and world:IsValid() then return world:GetFName():ToString() end
end

-- The opening uses a different car from the wagon. Its native script places
-- every local player on the left when the credits end. Keep the sequence's
-- view target intact and mirror only the passenger's cabin anchors.
local OPENING = "Narrative_Forest_OlympicOpening_Sentry_01"
local INTRO_CAR = "BP_PlayerCar_Intro_C"
local function isCar(a)
    return a and a:IsValid() and a:GetClass():GetFName():ToString() == INTRO_CAR
end
-- Offsets from the measured driver anchor. Additional guests use the rear bench.
local spots = {{51,45.8}, {-45,45.8}, {-45,-45.8}}
local assigned, mySeat = {}, 1
local function resetIntro()
    return {completed={},hidden={},last={},hold={},request={},ready={}, votes={}, stage=0, applied=0, nextSend=0}
end
local intro = resetIntro()
-- Q00 crosses a loading map. Retain only this handoff, never actor references.
local arrival
function M.wakingOnFoot()
    return arrival and arrival.guest and arrival.loaded and not arrival.placed and os.clock()-arrival.loaded < 45
end
RegisterLoadMapPostHook(function()
    if arrival and currentMap() ~= "Transition_EmptyToGarage" then
        if currentMap() == "RB_Garage" and not arrival.loaded then
            arrival.loaded = os.clock()
        else arrival = nil end
    end
end)
local function arrive()
    if not arrival or not arrival.loaded then return end
    local age = os.clock()-arrival.loaded
    if age > 65 then arrival=nil; return end
    local pc = UEHelpers.GetPlayerController()
    local me = pc and pc:IsValid() and pc.Pawn
    if not (me and me:IsValid() and me:GetClass():GetFName():ToString()=="PDP_MainCharacter_C") then return end
    local wake = common.first("BP_Player_WakeupCameraActor_C")
    if arrival.guest then
        if not safety.guest() then return end
        local tod = common.first("BP_ToDManager_C")
        if age<12 and tod and tod.PostProcessTransitionValue > 0 then tod:SetTransitionPostProcessValue(0) end
        if wake and not wake.WakeupTimeline:IsPlaying() and age > 4 then
            -- SkipWakeup broadcasts mission completion. Clear only the stuck
            -- local effects so the guest cannot advance the host's mission.
            wake.PostProcess_FadeFromWhite.BlendWeight = 0
            wake.PostProcess_WakeupBlur.BlendWeight = 0
            if pc:GetViewTarget():GetAddress()==wake:GetAddress() then
                pc:SetViewTargetWithBlend(me,0.3,0,0,false)
                pc:ResetIgnoreInputFlags()
                me:EnableInput(pc)
            end
        end
        if arrival.pos and not arrival.placed and not me:GetAttachParentActor():IsValid() then
            local v=arrival.pos
            me:K2_SetActorLocation(v,false,{},true)
            me:SetActorEnableCollision(true)
            me.CharacterMovement:SetMovementMode(3,0)
            pc:SetViewTargetWithBlend(me,0,0,0,false)
            pc:ResetIgnoreInputFlags()
            me:EnableInput(pc)
            -- The player controller itself owns the on-foot axis bindings.
            -- Enabling only the pawn leaves all of them disabled after Q00.
            local ctrl=common.first("BP_Controller_PlayerCar_C")
            if ctrl then ctrl:SetControllerInput(false) end
            pc:SetControllerInput(true)
            me.CapsuleComponent:SetCollisionEnabled(3)
            me["Set ALS_MovementMode Event"](me,1)
            local cm=common.first("BP_CarManager_C")
            if cm and cm.PlayerCarState~=0 then cm["Set PlayerCarState"](cm,0) end
            require("car").unlockCamera(pc,me)
            arrival.placed=true
            log("PT|intro wake guest aligned")
        end
        if arrival.placed and age>25 then arrival=nil end
    elseif common.netMode()=="listen" then
        if age<5 or (wake and wake.WakeupTimeline:IsPlaying()) or me.CharacterMovement.MovementMode~=1 then return end
        local p,r=me:K2_GetActorLocation(),me:GetActorRightVector()
        for i,g in ipairs(net.guests()) do
            local ch=g.Pawn
            local id=g:GetAddress()
            if ch and ch:IsValid() and not arrival[id] then
                local v=ch:K2_GetActorLocation()
                if (v.X-p.X)^2+(v.Y-p.Y)^2+(v.Z-p.Z)^2>800^2 then
                    local d=({150,-150,300})[i] or 150
                    ch:K2_TeleportTo({X=p.X+r.X*d,Y=p.Y+r.Y*d,Z=p.Z+15},me:K2_GetActorRotation())
                    v=ch:K2_GetActorLocation()
                end
                net.toGuest(g,"g.cut.wake",string.format("%s|%.2f|%.2f|%.2f",net.worldToken(),v.X,v.Y,v.Z))
                arrival[id]=true
            end
        end
    end
end
net.on("g.cut.wake",function(_,data)
    if not (arrival and arrival.guest and safety.guest() and currentMap()=="RB_Garage") then return end
    local token,x,y,z=data:match("^([^|]+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)$")
    if token and token==net.worldToken() and tonumber(x) and tonumber(y) and tonumber(z) then
        arrival.pos={X=tonumber(x),Y=tonumber(y),Z=tonumber(z)}
    end
end)
LoopInGameThreadWithDelay(250,arrive)

net.on("g.cut.seat", function(_, data)
    local idx = tonumber(data)
    if safety.guest() and currentMap() == OPENING and spots[idx] then mySeat = idx end
end)
local function passenger(pawn, car, spot)
    if not (pawn and pawn:IsValid() and pawn:GetClass():GetFName():ToString() == "PDP_MainCharacter_C") then return end
    local parent = pawn:GetAttachParentActor()
    if not parent:IsValid() or parent:GetAddress() ~= car:GetAddress() then
        if parent:IsValid() and not isCar(parent) then return end
        pawn.CharacterMovement:DisableMovement()
        pawn:SetActorEnableCollision(false)
        pawn:K2_AttachToActor(car, FName("None"), 1, 1, 1, false)
        if not isCar(pawn:GetAttachParentActor()) then return end
        pawn:K2_SetActorRelativeRotation({Pitch=0,Yaw=0,Roll=0}, false, {}, true)
    end
    local r = pawn.RootComponent.RelativeLocation
    if math.abs(r.Y - spot[2]) > 1 or math.abs(r.X - spot[1]) > 1 then
        pawn:K2_SetActorRelativeLocation({X=spot[1],Y=spot[2],Z=15.4}, false, {}, true)
        log("PT|intro passenger attached")
    end
end
local function openingSeats()
    if intro.stage > 0 or not M.enabled or currentMap() ~= OPENING or not safety.active() then return end
    local pc = UEHelpers.GetPlayerController()
    local me = pc and pc:IsValid() and pc.Pawn
    if not (me and me:IsValid()) then return end
    local car = me:GetAttachParentActor()
    if safety.guest() then
        if isCar(pc:GetViewTarget()) then car = pc:GetViewTarget() end
        if not isCar(car) then return end
        local spot = spots[mySeat]
        passenger(me, car, spot)
        local seat = car.TempSocket_Seat
        if seat and seat:IsValid() then
            local v = seat.RelativeLocation
            local x = 26.63 + spot[1] - 51
            if math.abs(v.X - x) > 1 or math.abs(v.Y - spot[2]) > 1 then
                seat:K2_SetRelativeLocation({X=x,Y=spot[2],Z=v.Z}, false, {}, true)
            end
        end
    elseif isCar(car) then
        local guests, used, nextSeats = net.guests(), {}, {}
        for _, guest in ipairs(guests) do
            local idx = assigned[guest:GetAddress()]
            if idx then used[idx] = true end
        end
        for _, guest in ipairs(guests) do
            local addr = guest:GetAddress()
            local idx = assigned[addr]
            if not idx then
                for i in ipairs(spots) do
                    if not used[i] then idx = i; break end
                end
                if idx then net.toGuest(guest, "g.cut.seat", tostring(idx)) end
            end
            if idx then
                used[idx], nextSeats[addr] = true, idx
                passenger(guest.Pawn, car, spots[idx])
            end
        end
        assigned = nextSeats
    end
end
LoopInGameThreadWithDelay(100, function()
    local ok, err = pcall(openingSeats)
    if not ok then log("PT|error intro seat %s", tostring(err)) end
end)

RegisterLoadMapPreHook(function()
    if intro.stage>0 then arrival={guest=intro.applied>0} end
    if intro.panel then require("overlay").panel(nil) end
    if intro.tally then require("overlay").introVote(nil) end
    intro = resetIntro()
    assigned, mySeat = {}, 1
    bad, pendingSkip = {}, nil
end)
local function levels()
    local r = {}
    for _, l in ipairs(FindAllOf("LevelScriptActor") or {}) do
        local ok, can = pcall(function() return l:IsValid() and l.CanSkip == true and not l:GetFullName():find("/Engine/Transient", 1, true)
            and not bad[l:GetFullName()] end)
        if ok and can == true then r[#r + 1] = l end
    end
    return r
end

local function skipHere(why)
    local any = false
    for _, l in ipairs(levels()) do
        local ok, err = pcall(function() l[INTERACT](l, { KeyName = FName("E") }) end)
        log("PT|cutscene opening skipped (%s) ok=%s %s", why, tostring(ok), ok and "" or tostring(err))
        if not ok then pcall(function() bad[l:GetFullName()] = true end) end
        any = any or ok
    end
    return any
end

local function openingPlayer()
    for _, a in ipairs(FindAllOf("LevelSequenceActor") or {}) do
        if a:IsValid() and a:GetFullName():find(OPENING,1,true) and not a:GetFullName():find("/Engine/Transient",1,true) then
            local seq = a:GetSequence()
            if seq and seq:IsValid() and seq:GetFName():ToString() == "SEQ_OpeningCredits" then
                local pl = a:GetSequencePlayer()
                if pl and pl:IsValid() then return pl end
            end
        end
    end
end
local function panel(text)
    if intro.panel ~= text then
        intro.panel = text
        require("overlay").panel(text)
    end
end
local function onOpening()
    return M.enabled and currentMap() == OPENING
end
local function requestedLobby()
    local session = package.loaded.session
    return common.netMode() == "listen" or (session and session.lobbySettings and session.lobbySettings().armed)
end
local function start()
    if onOpening() and not safety.guest() and intro.waiting then intro.start = true end
end
common.onKey("Enter", start)
pcall(RegisterConsoleCommandHandler, "ptintrostart", function() intro.key = true return true end)
net.on("g.cut.ready", function(pc,data)
    if not onOpening() or safety.guest() or not pc or not pc:IsValid() then return end
    local token, vote = data:match("^([^|]+)|([01])$")
    if not token or token ~= net.worldToken() then return end
    if intro.done then
        -- A late join during the drive must not stay paused at frame zero.
        net.toGuest(pc,"g.cut.state",token .. "|2|0|0|0")
        return
    end
    intro.ready[pc:GetAddress()] = true
    if vote == "1" and intro.started then intro.votes[pc:GetAddress()] = true end
end)
net.on("g.cut.state", function(_,data)
    if not onOpening() or not safety.guest() then return end
    local epoch,state,ready,count,votes = data:match("^([^|]+)|([012])|(%d+)|(%d+)|(%d+)$")
    if not epoch or epoch ~= net.worldToken() then return end
    intro.count, intro.nready, intro.nvotes = tonumber(count), tonumber(ready), tonumber(votes)
    if state ~= "0" then intro.started = true end
    if state == "2" then intro.skip = true end
end)
local function credits()
    if intro.done then return end
    local guest = safety.guest()
    if not safety.active() and not (requestedLobby() or intro.waiting or intro.paused or intro.started) then return end
    local pl = openingPlayer()
    if not pl then return end
    local can = #levels() > 0
    if not intro.started and pl:IsPlaying() then
        pl:Pause()
        intro.paused, intro.waiting = true, true
        log("PT|intro credits held")
    end
    if not intro.waiting and not intro.started then return end
    local now, epoch = os.clock(), net.worldToken()
    if guest then
        if epoch and can and now >= intro.nextSend then
            net.toHost("g.cut.ready",epoch .. "|" .. (intro.vote and "1" or "0"))
            intro.nextSend = now + 0.5
        end
    else
        local peers = net.guests()
        local n, ready, votes = #peers+1, can and 1 or 0, intro.vote and 1 or 0
        for _,pc in ipairs(peers) do
            local id = pc:GetAddress()
            if intro.ready[id] and pc.Pawn and pc.Pawn:IsValid() then ready = ready + 1 end
            if intro.votes[id] then votes = votes + 1 end
        end
        intro.count, intro.nready, intro.nvotes = n, ready, votes
        if intro.start then
            if ready == n then intro.started = true end
            intro.start = false
        end
        if intro.started and votes == n then intro.skip = true end
        local state = table.concat({epoch, intro.skip and 2 or intro.started and 1 or 0, ready,n,votes}, "|")
        if state ~= intro.sent or now >= intro.nextSend then
            net.toGuests("g.cut.state", state)
            intro.sent, intro.nextSend = state, now+1
        end
    end
    if not intro.started then
        local names = {}
        if not guest then
            local ov = require("overlay")
            for _,pc in ipairs(net.guests()) do names[#names+1] = ov.nameOf(pc.Pawn) end
        end
        panel(("ПРОЛОГ\nГотовы  %d / %d\n%s\n%s"):format(intro.nready or 0,intro.count or 1,
            table.concat(names, "    "),guest and "Ожидание старта от хоста" or "[Enter]  Начать с подключившимися"))
        return
    end
    panel(nil)
    intro.waiting = false
    if intro.paused then pl:Play(); intro.paused = false; log("PT|intro credits resumed") end
    if can then
        intro.sawCredits = true
        if intro.skip and skipHere("unanimous vote") then
            require("overlay").introVote(nil)
            intro.done = true
            return
        end
        local tally = ("%d/%d"):format(intro.nvotes or 0, intro.count or 1)
        if tally ~= intro.tally then
            require("overlay").introVote("[E]  Пропустить вступление  " .. tally)
            intro.tally = tally
        end
    elseif intro.sawCredits then require("overlay").introVote(nil); intro.done = true end
end

-- Q00 is driven by two timelines on BP_PlayerCar_Intro, not LevelSequence.
-- The level drives the vacuum, streetlights, sound and the seven second
-- shutdown. Suppress only its final travel callback on the guest.
local function startWall()
    if not PTNative_Mute then return false end
    for _,a in ipairs(FindAllOf(OPENING .. "_C") or {}) do
        if a:IsValid() and a:GetFullName():find("/Game/Maps/",1,true)
            and PTNative_Mute(a:GetAddress(),"TransitionComplete, Exit out of level") then
            a:MissionBind_QD_Q00_Intro_Mission_A_Finished(nil,true)
            log("PT|intro level vacuum started")
            return true
        end
    end
    return false
end
net.on("g.cut.car", function(_,data)
    if not onOpening() or not safety.guest() then return end
    local epoch,stage,l,w,h = data:match("^([^|]+)|([012])|([01])([01])([01])$")
    if not epoch or epoch ~= net.worldToken() then return end
    intro.stage = math.max(intro.stage,tonumber(stage))
    intro.controls = {lights=l=="1",wipers=w=="1",horn=h=="1"}
end)
-- Mirror completion by prompt ID, including prompts shown late by streamed triggers.
local prompts={"intro_throttle","intro_brakes","SteerIntro","HeadlightsIntro","WipersIntro"}
local promptHooks={}
local function hookPrompts()
    for _,event in ipairs({"HideTutorialPrompt","ShowTutorialPrompt"}) do
        if not promptHooks[event] then
            local ok,err=pcall(RegisterHook,"/Script/PenDriverPro.BaseInputManager:"..event,function(_,key)
                if not onOpening() then return end
                local id=key:get():ToString()
                for i,name in ipairs(prompts) do
                    if name==id then
                        if event=="HideTutorialPrompt" and not safety.guest() then
                            intro.completed[i]=true
                        elseif event=="ShowTutorialPrompt" and safety.guest() then
                            intro.hidden[i]=nil
                        end
                        break
                    end
                end
            end)
            promptHooks[event]=ok
            if not ok then log("PT|error prompt hook %s",tostring(err)) end
        end
    end
end
local function syncPrompts()
    hookPrompts()
    if safety.guest() then
        for i,name in ipairs(prompts) do
            if intro.completed[i] and not intro.hidden[i] then
                local input=common.first("BP_InputManager_C")
                if input then
                    input:HideTutorialPrompt(FName(name))
                    intro.hidden[i]=true
                    log("PT|intro prompt cleared %s",name)
                end
            end
        end
    elseif safety.active() then
        local mask=0
        for i in ipairs(prompts) do if intro.completed[i] then mask=mask | (1 << (i-1)) end end
        if mask~=0 and (mask~=intro.mask or os.clock()>=intro.promptAt) then
            net.toGuests("g.cut.prompts",net.worldToken().."|"..mask)
            intro.mask,intro.promptAt=mask,os.clock()+1
        end
    end
end
net.on("g.cut.prompts",function(_,data)
    if not onOpening() or not safety.guest() then return end
    local token,mask=data:match("^([^|]+)|(%d%d?)$")
    if not token or token~=net.worldToken() then return end
    for i in ipairs(prompts) do if tonumber(mask) & (1 << (i-1)) ~=0 then intro.completed[i]=true end end
end)

local switches={
    lights={timeline="TL_Lights_Main",toggle="ToggleHeadlights"},
    wipers={timeline="TL_WiperBladeHandle",toggle="ToggleWiperBlades"}
}
net.on("g.cut.switch",function(pc,data)
    if safety.guest() or not onOpening() or intro.stage~=0 or not pc or not pc:IsValid() then return end
    local token,key,val=data:match("^([^|]+)|(%a+)|([01])$")
    if token~=net.worldToken() or not switches[key] or not assigned[pc:GetAddress()] then return end
    intro.request[key]=val=="1"
end)
-- Compare settled switches only. A remotely started timeline must never
-- generate another request when its handle reaches the end.
local function syncSwitches(car,cm,guest)
    for key,spec in pairs(switches) do
        if not car[spec.timeline]:IsPlaying() then
            local value=car.CarState_WiperBlades==true
            if key=="lights" then value=cm.CarLightsOn==true end
            if guest then
                local target=intro.controls[key]
                if intro.last[key]~=nil and intro.last[key]~=value and value~=target then
                    net.toHost("g.cut.switch",net.worldToken().."|"..key.."|"..(value and "1" or "0"))
                    intro.hold[key]=os.clock()+1.5
                end
                intro.last[key]=value
                if value==target then intro.hold[key]=nil
                elseif os.clock()>=(intro.hold[key] or 0) then
                    car[spec.toggle](car)
                    intro.last[key]=target
                    intro.hold[key]=os.clock()+0.5
                end
            elseif intro.request[key]~=nil then
                if value~=intro.request[key] then car[spec.toggle](car) end
                intro.request[key]=nil
            end
        end
    end
end
local function cabin()
    if not safety.active() then return end
    local pc = UEHelpers.GetPlayerController()
    local me = pc and pc:IsValid() and pc.Pawn
    local car = me and me:IsValid() and me:GetAttachParentActor()
    if not isCar(car) and pc and pc:IsValid() then car = pc:GetViewTarget() end
    if not isCar(car) then return end
    local cm = common.first("BP_CarManager_C")
    if not cm then return end
    local power,wall = car.PowerDown,car.ThroughWallCarAnim
    if not safety.guest() then
        if wall:IsPlaying() then intro.stage = 2
        elseif power:IsPlaying() then intro.stage = math.max(1,intro.stage) end
        if intro.stage==0 then syncSwitches(car,cm,false) end
        local data = string.format("%s|%d|%d%d%d",net.worldToken(),intro.stage,cm.CarLightsOn and 1 or 0,
            car.CarState_WiperBlades and 1 or 0,cm.HornOn and 1 or 0)
        if data ~= intro.sentCar or os.clock() >= (intro.refresh or 0) then
            net.toGuests("g.cut.car",data)
            intro.sentCar,intro.refresh = data, os.clock()+1
        end
        return
    end
    local ctl = intro.controls
    if not ctl then return end
    if intro.stage > intro.applied then
        if cm.HornOn then cm:EndHornHonk(FName("Player")) end
        if intro.applied == 0 and not power:IsPlaying() and not wall:IsPlaying() then
            intro.nativeWall = intro.stage == 1 and startWall()
            if not intro.nativeWall then car:TriggerQ00TransitionStart() end
        end
        if intro.stage == 2 and not intro.nativeWall and not wall:IsPlaying() then car:TriggerQ00TransitionEnd() end
        intro.applied = intro.stage
        log("PT|intro transition stage %d",intro.applied)
    end
    if intro.stage > 0 or os.clock() < (intro.controlAt or 0) then return end
    syncSwitches(car,cm,true)
    if (cm.HornOn == true) ~= ctl.horn then
        if ctl.horn then cm:StartHornHonk(FName("Player")) else cm:EndHornHonk(FName("Player")) end
    end
    intro.controlAt = os.clock()+0.25
end
LoopInGameThreadWithDelay(125,function()
    if not onOpening() then return end
    if intro.key then intro.key = nil; start() end
    for _,fn in ipairs({credits,cabin,syncPrompts}) do
        local ok,err = pcall(fn)
        if not ok and err ~= intro.err then intro.err = err; log("PT|error intro %s",tostring(err)) end
    end
end)

local function skip(why)
    if not M.enabled or not (safety.active() or intro.started) then return end
    local map, epoch = currentMap(), net.worldToken()
    if map == OPENING then
        if intro.started and not intro.done and #levels() > 0 then intro.vote = true; intro.nextSend = 0 end
        return
    end
    if not skipHere(why) then return end
    local context = map and epoch and epoch ~= "" and (epoch .. "|" .. map) or ""
    net.send("g.cut.skip", context)
end
common.onKey("E", function() skip("E") end)
-- the test mod is another Lua state: its scenario presses E through the console ("ptskip"), same handler, on the game thread
local wanted = false
pcall(RegisterConsoleCommandHandler, "ptskip", function() wanted = true return true end)
LoopInGameThreadWithDelay(200, function()
    if wanted then wanted = false; skip("ptskip") end
    if not pendingSkip then return end
    if not safety.active() or os.clock() >= pendingSkip.expires or net.worldToken() ~= pendingSkip.epoch
        or currentMap() ~= pendingSkip.map or skipHere("peer's skip after load") then
        pendingSkip = nil
    end
end)

net.share("g.cut.skip", function(_, data)
    if not (M.enabled and safety.active()) then return end
    if onOpening() then return end
    -- Older peers send an empty event. Only apply it if the current scene can already skip.
    if data == "" then skipHere("peer's skip"); return end
    local epoch, map = data:match("^([^|]+)|([^|]+)$")
    if epoch ~= net.worldToken() or not map or map ~= currentMap() then return end
    if not skipHere("peer's skip") then
        pendingSkip = { epoch = epoch, map = map, expires = os.clock() + 8 }
    end
end, true)

return M
