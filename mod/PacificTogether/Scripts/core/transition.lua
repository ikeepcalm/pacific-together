-- Map transitions as a co-op game does them (immersion lane, 2026-10-25). Hand play: the guest's car drove on past the point where
-- the host faded out, then "Paused by host" over a driving car, then the new map seen from under its textures until the host had
-- placed the guest. Now:
--   host   tells the guest when its level-transition fade starts (junction exit, exit portal, garage gate) and when the junction
--          route menu opens; after its own map load it keeps the game's loading screen up until the guest reports its character
--          (g.net.ready), 60 s at most, then both fade in together ("go").
--   guest  fades to black with the host, shows the game's own LoadingScreen widget from the moment its connection drops until the
--          host says "go" (the engine shows it itself during the guest's own map load; we add it again around that).
-- The loading screen is DrivingGameInstance.LoadingScreenUserWidget: the engine adds and removes its Slate widget directly, so
-- AddToViewport/RemoveFromParent of ours never collide with it as long as ours is gone before the engine's LoadMap (pre-hook).
-- The host's hold: K2_OnLevelReady sets FadeGoal 0 and the widget's own tick fades StatusBox to it, then fires
-- SpawningManager.LoadScreenFinishedFadingOut; FadeGoal 1 / FadeDirection true after that event keeps it up without firing.
local UEHelpers = require("UEHelpers")
local common = require("common")
local net = require("net")
local safety = require("safety")
local overlay = require("overlay")
local log = common.log

local M = {}
local OFF = os.getenv("PT_MUTATE") == "notransition" -- tests only
local NOMAP = os.getenv("PT_MUTATE") == "noroutemap" -- tests only: the guest does not open the route map
local MENU, Z, HOLD_MAX = "RB_MainMenu", 20000, 60
local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function screen()
    local gi = common.first("DrivingGameInstance")
    local ls = gi and gi.LoadingScreenUserWidget
    return valid(ls) and ls or nil
end
local function mapName()
    local w = UEHelpers.GetWorld()
    return valid(w) and UEHelpers.GetGameplayStatics():GetCurrentLevelName(w, true):ToString() or "none"
end

-- host ----------------------------------------------------------------------------------------------------------------------

local expectGuest, holdSince, routeAt, hadGuestsAt = false, nil, nil, -100
local clock=require("worldclock")
local clocks = {} -- guest controller address -> { lease, since, done }: its world-clock handshake (3-4 players: one per guest)
local function startClock(pc)
    if clocks[pc:GetAddress()] then return end
    clock.begin(pc); clocks[pc:GetAddress()] = { lease = common.lease(pc), since = os.clock() }
end
-- the hold ends once every guest has its spawned character and its clock (or its clock timed out)
local function allReady()
    local list = net.guests()
    if #list == 0 then return false end -- after the load the guests reconnect: none yet is not "all ready" (dayclock 2026-11-14)
    for _, g in ipairs(list) do
        local life = net.lifecycle(g)
        if life ~= "baseline" and life ~= "active" then return false end
        -- Wait until the guest's pawn is actually spawned (keeps garage returns & zone entries in lockstep!)
        if not valid(g.Pawn) then return false end
        if not net.peerSupports(g, 'world-clock') then return false end
        local c = clocks[g:GetAddress()]
        if not clock.ready(g) and not (c and c.done) then startClock(g); return false end
    end
    return true
end
local function dismissStuckJunctionBanner()
    -- Holding LoadingScreen on the host can leave Run_JunctionConditions or UMG_Missions_Main.WelcomeBanner stuck on screen.
    for _, cls in ipairs({ "Run_JunctionConditions_C" }) do
        for _, w in ipairs(FindAllOf(cls) or {}) do
            if valid(w) and w:IsInViewport() then
                pcall(function() w:SetVisibility(1); w:RemoveFromParent() end)
                log("PT|trans cleared stuck junction banner %s", cls)
            end
        end
    end
    for _, w in ipairs(FindAllOf("UMG_Missions_Main_C") or {}) do
        if valid(w) and valid(w.WelcomeBanner) then
            local ok, op = pcall(function() return w.WelcomeBanner:GetRenderOpacity() end)
            if ok and type(op) == "number" and op > 0.01 then
                pcall(function() w.WelcomeBanner:SetRenderOpacity(0.0) end)
                log("PT|trans cleared stuck WelcomeBanner (opacity=%.2f)", op)
            end
        end
    end
end
local function others() return #net.guests() > 1 and "the others" or overlay.other() end
local function release(why,force)
    if not holdSince then return end
    if not force and not allReady() then return end
    local clocked, synced = false, true
    for _, g in ipairs(net.guests()) do
        if net.peerSupports(g, 'world-clock') then clocked, synced = true, synced and clock.ready(g) end
    end
    if clocked then why = why .. (synced and ' (guest clock ready)' or ' (clock timeout)') end
    local ls = screen()
    if ls then ls.FadeGoal = 0.0; ls.FadeDirection = false end
    log("PT|trans host release after %.1f s: %s", os.clock() - holdSince, why)
    holdSince, expectGuest = nil, false
    net.toGuests("g.trans", "go")
    -- If the welcome banner or junction conditions toast got stuck, dismiss them after their normal display window.
    common.defer(11000, function() pcall(dismissStuckJunctionBanner) end)
end
local hooked = {}
local function hook(path, fn)
    if hooked[path] then return end
    hooked[path] = pcall(RegisterHook, path, function(...)
        local ok, err = pcall(fn, ...)
        if not ok then log("PT|error trans %s %s", path, tostring(err)) end
    end)
end
-- the first call of a timeline's update function within 5 s is the start of that fade
local function onFirst(fn)
    local last = -10
    return function(...)
        if os.clock() - last > 5 then fn(...) end
        last = os.clock()
    end
end
local function tell(what)
    if OFF or common.netMode() ~= "listen" then return end
    if what == "route" or what == "routeend" then
        for _, pc in ipairs(net.guests()) do
            local kind = net.peerSupports(pc, "route-map-state") and "g.prog.route" or "g.trans"
            net.toGuest(pc, kind, what)
        end
    else
        net.toGuests("g.trans", what)
    end
    log("PT|trans host %s", what)
end
-- Copy the road checkpoint's lamps independently of travel and gameplay triggers.
local CHECKPOINT = "/Game/Gameplay/LevelTransitions/BP_LevelTransition_EnterExit.BP_LevelTransition_EnterExit_C"
local gateColors, gateObjects, gateHooked, cachedGates = {}, {}, false, {}
local lastLampPacket, lastLampAt = nil, -math.huge
local fadeAt, prevCarPos, gateTriggeredAt, guestGateSentAt = -999, nil, {}, -999
RegisterLoadMapPreHook(function()
    gateColors, gateObjects, cachedGates, lastLampPacket, lastLampAt = {}, {}, {}, nil, -math.huge
    fadeAt, prevCarPos, gateTriggeredAt, guestGateSentAt = -999, nil, {}, -999
end)

local function lampState(gate)
    local material = gate["Gate Lock Mat"]
    if not valid(material) then return end
    local color = material:K2_GetVectorParameterValue(FName("Color"))
    return color.R > color.G and color.R > color.B and "0" or "1"
end

-- Check whether a 3D line segment (a -> b) intersects an axis-aligned box [-ex..ex, -ey..ey, -ez..ez] (slab test)
local function segHitsAABB(ax, ay, az, bx, by, bz, ex, ey, ez)
    local tmin, tmax = 0.0, 1.0
    local function slab(a, b, e)
        local d = b - a
        if math.abs(d) < 1e-4 then return math.abs(a) <= e end
        local t1, t2 = (-e - a) / d, (e - a) / d
        if t1 > t2 then t1, t2 = t2, t1 end
        if t1 > tmin then tmin = t1 end
        if t2 < tmax then tmax = t2 end
        return tmin <= tmax
    end
    return slab(ax, bx, ex) and slab(ay, by, ey) and slab(az, bz, ez)
end

-- Exact trigger-volume hit test using the gate's real ExitVolume BoxExtent in its local space (no false fires when parked nearby!)
local function carCrossedGateVol(gate, prevPos, curPos)
    local vol = nil
    pcall(function()
        if valid(gate.ExitVolume) then vol = gate.ExitVolume
        elseif valid(gate.Box) then vol = gate.Box end
    end)
    local kml = UEHelpers.GetKismetMathLibrary()
    if valid(vol) and valid(kml) then
        local ok, hit = pcall(function()
            local xf = vol:K2_GetComponentToWorld()
            local ext = vol:GetScaledBoxExtent()
            local pA = kml:InverseTransformLocation(xf, prevPos)
            local pB = kml:InverseTransformLocation(xf, curPos)
            return segHitsAABB(pA.X, pA.Y, pA.Z, pB.X, pB.Y, pB.Z, ext.X + 80, ext.Y + 80, ext.Z + 120)
        end)
        if ok then return hit end
    end
    local okG, gl = pcall(function() return gate:K2_GetActorLocation() end)
    if not (okG and gl) then return false end
    return segHitsAABB(prevPos.X - gl.X, prevPos.Y - gl.Y, prevPos.Z - gl.Z, curPos.X - gl.X, curPos.Y - gl.Y, curPos.Z - gl.Z, 320, 320, 350)
end

local function triggerOpenGate(gate, key, why)
    local now = os.clock()
    if now - fadeAt < 8 or now - (gateTriggeredAt[key] or -999) < 10 then return end
    gateTriggeredAt[key] = now
    common.defer(180, function()
        if common.netMode() ~= "listen" or os.clock() - fadeAt < 8 or not valid(gate) then return end
        if not (gate.ExitActive and lampState(gate) == "1") then return end
        local ok = pcall(function() gate:CarEnteredExitVol_Event() end)
        if not ok then pcall(function() gate:DoLevelTransition() end) end
        log("PT|trans host gate-crossing safeguard (%s) key=%s", why, tostring(key))
    end)
end

net.on("g.trans.gate", function(_, key)
    if OFF or common.netMode() ~= "listen" or not key or key == "" then return end
    if os.clock() - fadeAt < 8 then return end
    local car = common.first("BP_PlayerCarNew_C")
    if not valid(car) then return end
    local cl = car:K2_GetActorLocation()
    for _, gate in ipairs(cachedGates) do
        if valid(gate) and gate.ExitActive and lampState(gate) == "1" and common.portalKey(gate) == key then
            local okG, gl = pcall(function() return gate:K2_GetActorLocation() end)
            if okG and gl and math.abs(cl.Z - gl.Z) < 600 and ((cl.X - gl.X) ^ 2 + (cl.Y - gl.Y) ^ 2) < 1800 ^ 2 then
                triggerOpenGate(gate, key, "guest-report")
                return
            end
        end
    end
end)

local function checkFastGateCrossing(mode)
    if os.clock() - fadeAt < 8 or #cachedGates == 0 then prevCarPos = nil; return end
    local car = common.first("BP_PlayerCarNew_C")
    if not valid(car) then prevCarPos = nil; return end
    local cl = car:K2_GetActorLocation()
    local prev = prevCarPos or cl
    prevCarPos = { X = cl.X, Y = cl.Y, Z = cl.Z }
    -- Require actual vehicle motion (> 15 uu per 100 ms = 150 uu/s) and ignore teleports (> 6000 uu in 100 ms)
    local d2Move = (cl.X - prev.X) ^ 2 + (cl.Y - prev.Y) ^ 2
    if d2Move < 15 ^ 2 or d2Move > 6000 ^ 2 then return end
    for _, gate in ipairs(cachedGates) do
        if valid(gate) then
            local key = common.portalKey(gate)
            local isOpen = (mode == "listen") and (gate.ExitActive == true and lampState(gate) == "1")
                or (mode == "client" and gateColors[key] == "1")
            if isOpen and carCrossedGateVol(gate, prev, cl) then
                if mode == "listen" then
                    triggerOpenGate(gate, key, "host-sweep")
                elseif os.clock() - guestGateSentAt > 3 then
                    guestGateSentAt = os.clock()
                    net.toHost("g.trans.gate", key)
                end
            end
        end
    end
end
local function hookGateLights()
    if gateHooked then return end
    gateHooked = pcall(RegisterHook, CHECKPOINT .. ":UpdateLightColor", function(self, open)
        if common.netMode() ~= "listen" then return end
        gateColors[common.portalKey(self:get())] = open:get() and "1" or "0"
    end)
end
net.on("g.trans.lamps", function(_, data)
    if common.netMode() ~= "client" then return end
    local epoch, rows = data:match("^([^|]+)|(.+)$")
    if epoch ~= net.worldToken() then return end
    for key, open in rows:gmatch("([%d,%-]+)=([01])") do gateColors[key] = open end
end)
LoopInGameThreadWithDelay(1000, function()
    if OFF then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    if mode == "listen" then hookGateLights() end
    if mode == "listen" and #net.guests() == 0 then return end
    local found = {}
    for _, gate in ipairs(FindAllOf("BP_LevelTransition_EnterExit_C") or {}) do
        if valid(gate) then
            found[#found + 1] = gate
            if valid(gate.SM_Barricade) then
                local key = common.portalKey(gate)
                if mode == "listen" then
                    gateColors[key] = lampState(gate) or gateColors[key]
                elseif gateColors[key] ~= nil then
                    local previous = gateObjects[key]
                    if not previous or previous.addr ~= gate:GetAddress() or previous.open ~= gateColors[key] or lampState(gate) ~= gateColors[key] then
                        local ok = pcall(function() gate:UpdateLightColor(gateColors[key] == "1") end)
                        if ok then gateObjects[key] = { addr = gate:GetAddress(), open = gateColors[key] } end
                    end
                end
            end
        end
    end
    cachedGates = found
    if mode == "listen" and next(gateColors) then
        local rows = {}
        for key, open in pairs(gateColors) do rows[#rows + 1] = key .. "=" .. open end
        table.sort(rows)
        local payload = net.worldToken() .. "|" .. table.concat(rows, ";")
        if payload ~= lastLampPacket or os.clock() - lastLampAt > 5 then
            lastLampPacket, lastLampAt = payload, os.clock()
            net.toGuests("g.trans.lamps", payload)
        end
    end
end)

local function hookAll()
    hook("/Game/Gameplay/LevelTransitions/BP_LevelTransition_EnterExit.BP_LevelTransition_EnterExit_C:Fadeout__UpdateFunc", onFirst(function() fadeAt = os.clock(); tell("fade") end))
    hook("/Game/Gameplay/LevelTransitions/BP_LevelTransition_ExitPortal.BP_LevelTransition_ExitPortal_C:Final Transition Fade In Timeline__UpdateFunc", onFirst(function() fadeAt = os.clock(); tell("fade") end))
    hook("/Game/Systems/Managers/BP_ProgressionManager.BP_ProgressionManager_C:Open Map UI", function()
        if OFF then return end
        if common.netMode() == "client" then
            net.toHost("g.prog.map", "")
            return
        end
        if common.netMode() ~= "listen" then return end
        local pr = package.loaded.progression
        if pr and pr.pushRoute then pr.pushRoute(true) end
        routeAt = os.clock(); tell("route")
    end)
    -- the route menu closes (travel confirmed, or backed out); Open Map UI itself closes a menu first, hence the 0.5 s
    hook("/Game/Systems/Managers/BP_InventoryManager.BP_InventoryManager_C:RequestPlayerMenuClose", function()
        if routeAt and os.clock() - routeAt > 0.5 then routeAt = nil; tell("routeend") end
    end)
    -- UE4SS RegisterHook fires PRE-execution: defer 0 ms so our hold runs AFTER K2_OnLevelReady sets FadeGoal=0,
    -- preventing a premature first LoadScreenFinishedFadingOut (which triggered DisplayWelcomeBanner twice and left it stuck!).
    hook("/Game/UI/System/LoadingScreen.LoadingScreen_C:K2_OnLevelReady", function(self)
        if OFF or not expectGuest or common.netMode() ~= "listen" then return end
        holdSince = os.clock()
        overlay.post("Waiting for " .. others() .. " to load\226\128\166")
        log("PT|trans host hold")
        local function applyHold()
            if not holdSince then return end
            local ls = screen()
            if not ls then return end
            ls.FadeGoal = 1.0
            ls.FadeDirection = true
            pcall(function() ls.StatusBox:SetRenderOpacity(1.0) end)
            pcall(function() ls.CurrentStatusSwitcher:SetActiveWidgetIndex(0) end)
            pcall(function() ls.CurrentStateText:SetText(FText("WAITING FOR " .. others():upper() .. "...")) end)
            pcall(function() ls.StatusBorder.Slot:SetAutoSize(true) end)
        end
        applyHold()
        common.defer(0, applyHold)
    end)
end

-- the guest's character is there (net.lua): let go, or tell a guest that joined mid-map to show the world
net.ready = function(pc)
    if OFF then return end
    if not clock.ready(pc) then
        startClock(pc)
    elseif holdSince then release("guest ready") else net.toGuest(pc, "g.trans", "go") end
end

RegisterLoadMapPreHook(function()
    clocks = {}
    pcall(function()
        -- On garage returns (ExitPortal / BaseSaveGameManager), remote pawns can be cleaned up just before LoadMapPreHook.
        -- Check hadGuestsAt as well so the host still holds its loading screen until the guest finishes loading the garage!
        if common.netMode() == "listen" and (#net.guests() > 0 or os.clock() - hadGuestsAt < 25) then
            expectGuest = true
            tell("load")
        end
    end)
end)

-- guest ---------------------------------------------------------------------------------------------------------------------

local phase, phaseAt, clientWorld, hostMap, charSince, hostLoadAt = nil, 0, nil, "", nil, -999 -- phase: "fade" (black), "load" (loading screen up), nil
local function fadeCamera(from, to, secs, hold)
    local pc = UEHelpers.GetPlayerController()
    local cm = valid(pc) and pc.PlayerCameraManager
    if valid(cm) then cm:StartCameraFade(from, to, secs, { R = 0, G = 0, B = 0, A = 1 }, false, hold) end
end
local function showScreen()
    local ls = screen()
    if not ls then return end
    if not ls:IsInViewport() then ls:K2_OnBeginLoad(hostMap); ls:AddToViewport(Z) end
    ls.CurrentStatusSwitcher:SetActiveWidgetIndex(0)
    ls.StatusBox:SetRenderOpacity(1.0)
    ls.CurrentStateText:SetText(FText(mapName() == MENU and "TRAVELING..." or "WAITING FOR HOST..."))
    pcall(function() ls.StatusBorder.Slot:SetAutoSize(true) end) -- grows to the left (right-aligned), not off the screen
end
local function hideScreen()
    local ls = screen()
    if ls and ls:IsInViewport() then ls:RemoveFromParent() end
end
-- the host's route menu: the game's own player menu on its drive page, opened with empty parameters (AllowRouteSelection false =
-- read-only) over the route state the guest already has. shortcut: the host's hovered leg is not mirrored
local routeOpen, routePending = false, false
local function closeRoute()
    routePending = false
    if not routeOpen then return end
    routeOpen = false
    local im = common.first("BP_InventoryManager_C")
    if valid(im) then pcall(function() im:RequestPlayerMenuClose() end) end
end
local function openRoute()
    if NOMAP or routeOpen then return end
    local im = common.first("BP_InventoryManager_C")
    if not valid(im) then return end
    routeOpen = pcall(function() im:OpenPlayerMenu(FName("drive"), {}) end)
    log("PT|trans guest route map %s", tostring(routeOpen))
end
local function setPhase(p, why)
    if phase == p then return end
    log("PT|trans guest %s -> %s (%s)", tostring(phase), tostring(p), why)
    phase, phaseAt = p, os.clock()
    overlay.transition(p ~= nil)
    if p == "load" then showScreen()
    elseif p == nil then
        hideScreen()
        fadeCamera(1, 0, 0.8, false)
        -- Ensure camera look/input is never left locked after route menu + map load
        pcall(function()
            local pc = UEHelpers.GetPlayerController()
            if valid(pc) then
                pc:ResetIgnoreInputFlags()
                pc:SetIgnoreLookInput(false)
                pc:SetIgnoreMoveInput(false)
                pc.bShowMouseCursor = false
                if valid(pc.Pawn) then pc.Pawn:EnableInput(pc) end
                StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):SetInputMode_GameOnly(pc)
            end
        end)
        local carMod = package.loaded.car
        if carMod and carMod.onTransitionGo then pcall(carMod.onTransitionGo) end
        if routePending then M.route("route") end
    end
end

function M.route(data)
    if OFF or common.netMode() ~= "client" then return end
    if data == "routeend" then closeRoute()
    elseif data == "route" then
        routePending = phase ~= nil
        if routePending then return end
        overlay.post("Host is choosing a route")
        openRoute()
    end
end

net.on("g.trans", function(_, data)
    if OFF or common.netMode() ~= "client" then return end
    if data == "route" or data == "routeend" then M.route(data)
    elseif data == "fade" then
        closeRoute()
        if phase == nil then fadeCamera(0, 1, 1.2, true); overlay.post("Host is travelling\226\128\166") end
        if phase ~= "load" then setPhase("fade", "host fades") end
    elseif data == "load" then hostLoadAt = os.clock(); closeRoute(); setPhase("load", "host loads")
    elseif data == "go" then hostLoadAt = -999; setPhase(nil, "host says go")
    end
end)

-- ours must be out before the engine adds its own for the map load; the engine takes it down again when the map is up,
-- while we still wait for the host to place us
RegisterLoadMapPreHook(function()
    routeAt = nil
    pcall(function() closeRoute(); hideScreen(); fadeCamera(0, 0, 0, false) end)
end)
RegisterLoadMapPostHook(function()
    pcall(function()
        if mapName() == MENU then setPhase(nil, "menu"); return end
        local s = package.loaded["session"]
        if OFF or common.netMode() ~= "client" or not (s and s.wanted()) then return end
        -- a moment later: the engine takes its own copy down around here, ours must not sit in the viewport beside it
        common.defer(1000, function()
            pcall(function()
                if common.netMode() ~= "client" then return end
                if phase == "load" then showScreen() else setPhase("load", "map loaded, waiting for the host") end
            end)
        end)
    end)
end)

LoopInGameThreadWithDelay(100, function()
    if OFF then return end
    local mode = common.netMode()
    if mode == "listen" then
        if #net.guests() > 0 then hadGuestsAt = os.clock() end
        for a, c in pairs(clocks) do
            local pc = common.resolve(c.lease)
            if not pc then clocks[a] = nil
            elseif not c.done and (clock.ready(pc) or os.clock() - c.since > 5) then
                c.done = true
                if holdSince then release(clock.ready(pc) and "guest clock ready" or "clock timeout") else net.toGuest(pc,"g.trans","go") end
            end
        end
        hookAll()
        if #net.guests() > 0 and not holdSince then pcall(checkFastGateCrossing, "listen") end
        if holdSince then
            local ls = screen()
            if ls then
                ls.FadeGoal = 1.0
                ls.FadeDirection = true
                pcall(function() ls.StatusBox:SetRenderOpacity(1.0) end)
            end
            release("guests here")
        end -- lets go once allReady() holds (or starts their clocks)
        if holdSince and os.clock() - holdSince > HOLD_MAX then
            overlay.post(others() .. " did not load in time", "warn")
            release("timeout", true)
        end
        return
    end
    local s = package.loaded["session"]
    local w = UEHelpers.GetWorld()
    -- the host's close takes the guest world's NetDriver away (probe 2026-10-25: driver invalid 60 ms after the close, GameState
    -- and the world stay); the same world without its driver is a dropped connection, a new world is a load
    local client = valid(w) and valid(w.NetDriver) and valid(w.NetDriver.ServerConnection)
    -- The intermediate level schedules OpenLevel(RB_Garage) four seconds
    -- after BeginPlay. On a client this opens a standalone garage just before
    -- the host's network travel, then UE cannot reload the same package.
    -- This level script's only latent action is that delay. Leave the host
    -- and the loading widget alone, including during network disconnect.
    if PTNative_Mute and valid(w) and (client or (s and s.wanted())) and w:GetFName():ToString() == "Transition_EmptyToGarage" then
        for _,level in ipairs(FindAllOf("Transition_EmptyToGarage_C") or {}) do
            if valid(level) and level:GetFullName():find("/Game/Maps/Transition_EmptyToGarage.",1,true) then
                PTNative_Mute(level:GetAddress(), "ExecuteUbergraph_Transition_EmptyToGarage")
            end
        end
    end
    if client then clientWorld, hostMap = w:GetFullName(), mapName() end
    if client and not phase then pcall(checkFastGateCrossing, "client") end
    if clientWorld and not client and valid(w) and w:GetFullName() == clientWorld and s and s.wanted() and mapName() ~= MENU then
        clientWorld = nil
        setPhase("load", "connection dropped")
    end
    if phase and os.clock() - phaseAt > 85 then
        local wasLoad = phase == "load"
        setPhase(nil, "timeout")
        if wasLoad and not client and s and s.cancelConnect then
            s.cancelConnect("Превышено время ожидания хоста")
        end
    end
    -- the host's transition was called off (nobody in the car at the portal): no drop followed the fade
    if phase == "fade" and os.clock() - phaseAt > 15 then setPhase(nil, "no travel followed") end
    -- no "go" within 3 s of having our own character: the host's word is what makes both fade in together, but it must not
    -- keep a guest on the screen when it does not come (an older host, a lost message)
    local p = client and UEHelpers.GetPlayerController().Pawn or nil
    local char = valid(p) and p:IsA(StaticFindObject("/Script/PenDriverPro.BaseCharacter"))
    charSince = char and (charSince or os.clock()) or nil
    if phase == "load" and charSince and os.clock() - charSince > 3
        and (not net.hostSupports("intents") or net.lifecycle() == "active") then setPhase(nil, "own character, no go") end
end)

function M.hostLoadPending() return os.clock() - hostLoadAt < 90 end
function M.cancel()
    hostLoadAt = -999
    closeRoute()
    setPhase(nil, "cancelled")
end
function M.state() return { phase = phase, holding = holdSince ~= nil } end
M._segHitsAABB = segHitsAABB
return M
