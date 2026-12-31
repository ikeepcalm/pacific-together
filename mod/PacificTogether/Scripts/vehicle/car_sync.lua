-- CarSync v3: Event-driven epoch ownership controller for Dual-Physics Co-Simulation.
-- Pairs with native C++ car_sync.cpp (UDP Frame 10, 84 bytes packed) and PacificTogether.pak.
--   * Both Host and Client ALWAYS keep Chassis simulating real PhysX + IWCarPhysics (zero kinematic flips!).
--   * Host is the single arbiter of monotonic `epoch` and vehicle owner (`g.carsync.req` -> `g.carsync.own`).
--   * Guest claims ownership immediately when seated in driver seat `D` (and in Drive with ignition ON while in Garage).
--   * C++ car_sync.cpp runs 60 Hz TX, strict epoch RX filtering, 3-4P relay, driver-input mirroring,
--     and critically-damped PhysX velocity servo directly inside BP_PlayerCarNew:ReceiveTick.
local common = require("common")
local net = require("net")
local car = require("car")
local log = common.log

local ga = car.ga
if not ga or not PTNative_CarSyncBind then
    return {}
end

local NONE = FName("None")
local TIMEOUT = 2.5
local DOOR_SLOT_IDX = {
    SLOT_FrontLeftDoor = 0, SLOT_FrontRightDoor = 1,
    SLOT_RearLeftDoor = 2, SLOT_RearRightDoor = 3,
    SLOT_Hood = 4, SLOT_Trunk = 5,
}

local function valid(o) return o ~= nil and o:IsValid() end
local function same(a, b) return valid(a) and valid(b) and a:GetFullName() == b:GetFullName() end
local function localPC()
    local pc = require("UEHelpers").GetPlayerController()
    return valid(pc) and pc:IsLocalController() and pc or nil
end
local function inGarage()
    local w = require("UEHelpers").GetWorld()
    local ok, name = pcall(function() return require("UEHelpers").GetGameplayStatics():GetCurrentLevelName(w, true):ToString() end)
    return ok and name:find("Garage", 1, true) ~= nil
end

local M = { off = false }
function M.toggle()
    M.off = not M.off
    local lang = require("lang")
    return lang.t(M.off and "carsync.toggle_off" or "carsync.toggle_on")
end

local function v3Active()
    local mode = common.netMode()
    if mode == "client" then
        return net.hostSupports("car-sync-v3")
    elseif mode == "listen" then
        local guests = net.guests()
        if #guests == 0 then return false end
        for _, pc in ipairs(guests) do
            if not net.peerSupports(pc, "car-sync-v3") then return false end
        end
        return true
    end
    return false
end
car.v3Active = v3Active

-- Bind BP_PlayerCarNew + Chassis + VehicleController once per car instance and ensure real PhysX stays alive.
local boundCarAddr = nil
local function ensureBound(c)
    if not (valid(c) and valid(c.Chassis)) then return false end
    local addr = c:GetAddress()
    if boundCarAddr == addr then return true end
    local vcAddr = valid(c.VehicleController) and c.VehicleController:GetAddress() or 0
    if PTNative_CarSyncBind(addr, c.Chassis:GetAddress(), vcAddr) then
        boundCarAddr = addr
        pcall(function()
            if not c.Chassis:IsSimulatingPhysics(NONE) then c.Chassis:SetSimulatePhysics(true) end
            if valid(c.VehicleController) then
                c.VehicleController:SetComponentTickEnabled(true)
                c.VehicleController:Wake()
            end
        end)
        return true
    end
    return false
end

-- Ensure closed doors stay welded (bWeld=true), open doors stay on unbreakable hinges,
-- and interior cosmetics stay physical (never pinned kinematic).
local function ensureCarBodiesHealthy(c)
    local cm = car.carManager and car.carManager()
    local doors = car.doorsOf and car.doorsOf(c) or {}
    local chassisCh = valid(c.Chassis) and c.Chassis:GetCollisionObjectType() or nil
    for slot, part in pairs(doors) do
        pcall(function()
            if not valid(part) then return end
            local k, m = part.PhysicsConstraint, part.MainMesh
            if valid(k) then
                k:SetLinearBreakable(false, 0)
                k:SetAngularBreakable(false, 0)
            end
            if not valid(m) then return end
            m:SetCollisionResponseToChannel(2, 0) -- ECC_Pawn: never snag seated/nearby players
            if chassisCh then m:SetCollisionResponseToChannel(chassisCh, 0) end
            local idx = DOOR_SLOT_IDX[slot]
            local isOpen = false
            if valid(cm) and idx ~= nil then
                local o = {}
                cm:GetDoorState(idx, o)
                isOpen = o.Open == true
            end
            -- Entry and exit own the hinge even while the manager still reports Open.
            if car.isDoorClosingLocally and car.isDoorClosingLocally(slot) then return end
            if isOpen then
                if not m:IsSimulatingPhysics(NONE) then
                    pcall(function() part:InitializePhysicsConstraint() end)
                end
            else
                local root = valid(part.DefaultSceneRoot) and part.DefaultSceneRoot or part.RootComponent
                if m:IsSimulatingPhysics(NONE) then m:SetSimulatePhysics(false) end
                if valid(k) then pcall(function() k:BreakConstraint() end) end
                if valid(root) then
                    pcall(function() m:K2_AttachToComponent(root, NONE, 2, 2, 2, true) end)
                end
            end
        end)
    end
    pcall(function()
        if valid(c.SM_Wagon_01_KeyPhysics) and not c.SM_Wagon_01_KeyPhysics:IsSimulatingPhysics(NONE) then
            c.SM_Wagon_01_KeyPhysics:SetSimulatePhysics(true)
        end
    end)
end

-- Keep OnRep_ReplicatedMovement suppressed on seated remote passengers inside C++ car_sync.cpp.
local mutedPax = {}
local function syncPassengerMutes(c, me)
    if not valid(c) then
        for addr in pairs(mutedPax) do
            if PTNative_CarSyncSetPassengerMute then pcall(PTNative_CarSyncSetPassengerMute, addr, false) end
            mutedPax[addr] = nil
        end
        return
    end
    local seen = {}
    for _, ch in ipairs(FindAllOf("BaseCharacter") or {}) do
        if valid(ch) and not same(ch, me) and same(ch:GetAttachParentActor(), c) then
            local addr = ch:GetAddress()
            seen[addr] = true
            if not mutedPax[addr] and PTNative_CarSyncSetPassengerMute then
                pcall(PTNative_CarSyncSetPassengerMute, addr, true)
                mutedPax[addr] = true
            end
        end
    end
    for addr in pairs(mutedPax) do
        if not seen[addr] then
            if PTNative_CarSyncSetPassengerMute then pcall(PTNative_CarSyncSetPassengerMute, addr, false) end
            mutedPax[addr] = nil
        end
    end
end

-- Shared epoch state (cleanly reset on every map load)
local hostEpoch, hostOwnerAddr, hostOwnerSlot, hostGrantAt = 0, nil, 0, 0
local hostSentTo = {}
local cliEpoch, cliMode, cliOwnerSlot, cliClaimAt, cliHooked = 0, 0, 0, 0, false
local paxSyncAt = 0

RegisterLoadMapPreHook(function()
    boundCarAddr = nil
    hostEpoch, hostOwnerAddr, hostOwnerSlot, hostGrantAt = 0, nil, 0, 0
    hostSentTo = {}
    cliEpoch, cliMode, cliOwnerSlot, cliClaimAt = 0, 0, 0, 0
    ga.mine, ga.host, ga.axis, ga.steer, ga.hb, ga.pc = false, false, nil, nil, nil, nil
    syncPassengerMutes(nil, nil)
    if PTNative_CarSyncClear then pcall(PTNative_CarSyncClear) end
end)

-- =================================================================================================
-- HOST ARBITER
-- =================================================================================================
local function hostBroadcastGrant()
    local tok = net.worldToken() or ""
    if tok == "" then return end
    for _, pc in ipairs(net.guests()) do
        local who = (hostOwnerAddr ~= nil and pc:GetAddress() == hostOwnerAddr) and "ME"
            or (hostOwnerAddr ~= nil and "OTHER" or "HOST")
        net.toGuest(pc, "g.carsync.own", string.format("%s|%d|%d|%s", tok, hostEpoch, hostOwnerSlot, who))
        hostSentTo[pc:GetAddress()] = hostEpoch
    end
end

local function hostSetOwner(c, pc, slot)
    local tok = net.worldToken() or ""
    if tok == "" or not ensureBound(c) then return end
    hostEpoch = hostEpoch + 1
    hostGrantAt = os.clock()
    if pc and valid(pc) and valid(pc.Pawn) then
        hostOwnerAddr = pc:GetAddress()
        hostOwnerSlot = slot
        ga.host, ga.pc = true, hostOwnerAddr
        PTNative_CarSyncSetAuthority(tok, hostEpoch, 1, hostOwnerSlot, true)
        log("PT|carsync host GRANT epoch=%d -> guest slot=%d (%s)", hostEpoch, hostOwnerSlot, PTNative_CarSyncStats())
    else
        hostOwnerAddr, hostOwnerSlot = nil, 0
        ga.host, ga.pc = false, nil
        PTNative_CarSyncSetAuthority(tok, hostEpoch, 2, 0, true)
        log("PT|carsync host GRANT epoch=%d -> HOST (%s)", hostEpoch, PTNative_CarSyncStats())
    end
    hostBroadcastGrant()
end

local function guestSlotOf(pc)
    local addr = pc:GetAddress()
    for i, g in ipairs(net.guests()) do
        if g:GetAddress() == addr then return i end
    end
    return 1
end

net.on("g.carsync.req", function(pc, data)
    if common.netMode() ~= "listen" or not v3Active() then return end
    local c = car.theCar(true)
    local cm = car.carManager and car.carManager()
    if not (valid(c) and valid(cm) and valid(pc) and valid(pc.Pawn)) then return end
    local cmd = (data or ""):match("^([^|]+)")
    if cmd == "claim" then
        if car.hs(cm) ~= 0 or not car.isGuestDriver(pc.Pawn) then return end
        if inGarage() and not (cm.CarIgnitionState == 2 and cm.MyCarGearBox == 0) then return end
        if hostOwnerAddr == pc:GetAddress() then
            net.toGuest(pc, "g.carsync.own", string.format("%s|%d|%d|ME", net.worldToken() or "", hostEpoch, hostOwnerSlot))
            return
        end
        if hostOwnerAddr ~= nil then return end
        hostSetOwner(c, pc, guestSlotOf(pc))
    elseif cmd == "release" then
        if hostOwnerAddr ~= pc:GetAddress() then return end
        hostSetOwner(c, nil, 0)
    end
end)

LoopInGameThreadWithDelay(100, function()
    if common.netMode() ~= "listen" or not v3Active() then return end
    local c = car.theCar(true)
    local cm = car.carManager and car.carManager()
    if not (valid(c) and valid(cm)) then return end
    if not ensureBound(c) then return end
    local tok = net.worldToken() or ""
    if tok == "" then return end

    if hostEpoch == 0 then
        hostEpoch = 1
        hostOwnerAddr, hostOwnerSlot = nil, 0
        ga.host, ga.pc = false, nil
        PTNative_CarSyncSetAuthority(tok, hostEpoch, 2, 0, true)
        hostBroadcastGrant()
        log("PT|carsync host init epoch=1 owner=HOST")
        return
    end

    for _, pc in ipairs(net.guests()) do
        if hostSentTo[pc:GetAddress()] ~= hostEpoch then
            hostSentTo[pc:GetAddress()] = hostEpoch
            local who = (hostOwnerAddr ~= nil and pc:GetAddress() == hostOwnerAddr) and "ME"
                or (hostOwnerAddr ~= nil and "OTHER" or "HOST")
            net.toGuest(pc, "g.carsync.own", string.format("%s|%d|%d|%s", tok, hostEpoch, hostOwnerSlot, who))
        end
    end

    if hostOwnerAddr ~= nil then
        local driver = nil
        for _, g in ipairs(net.guests()) do
            if g:GetAddress() == hostOwnerAddr then driver = g; break end
        end
        local age = PTNative_CarSyncLastRx()
        local timedOut = (os.clock() - hostGrantAt > 1.5) and (age == nil or age > TIMEOUT)
        local parkedGarage = inGarage() and (cm.CarIgnitionState ~= 2 or cm.MyCarGearBox ~= 0)
        local why = (not driver) and "guest gone"
            or (car.hs(cm) ~= 0) and "host drives"
            or (not car.isGuestDriver(driver.Pawn)) and "driver changed"
            or parkedGarage and "parked in garage"
            or timedOut and "no Frame10 for 2.5s"
            or nil
        if why then
            log("PT|carsync host reclaiming (%s)", why)
            hostSetOwner(c, nil, 0)
        end
    end
end)

-- =================================================================================================
-- CLIENT (GUEST)
-- =================================================================================================
net.on("g.carsync.own", function(_, data)
    if common.netMode() ~= "client" or not v3Active() then return end
    local tok, epStr, slotStr, ownerName = (data or ""):match("^([^|]+)|(%d+)|(%d+)|(.*)$")
    local ep, slot = tonumber(epStr), tonumber(slotStr)
    if not (tok and ep and slot and tok == net.worldToken()) then return end
    if ep < cliEpoch then return end

    local c, pc = car.theCar(false), localPC()
    local me = pc and pc.Pawn
    if not (valid(c) and ensureBound(c)) then return end

    local isMe = (ownerName == "ME")
    local newMode = isMe and 2 or 1
    if ep == cliEpoch and newMode == cliMode then return end

    cliEpoch, cliOwnerSlot, cliMode = ep, slot, newMode
    if isMe then
        ensureCarBodiesHealthy(c)
        syncPassengerMutes(c, me)
        ga.mine = true
        PTNative_CarSyncSetAuthority(tok, ep, 2, slot, false)
        pcall(function()
            local sock = c.TempSocket_Seat
            if valid(sock) and sock.RelativeLocation.Y > 0 then sock.RelativeLocation.Y = -sock.RelativeLocation.Y end
            local cm = car.carManager and car.carManager()
            if valid(cm) and cm.MyCarGearBox == 0 and valid(c.VehicleController) then
                c.VehicleController:SetParkingBrakeActive(false)
                c.VehicleController:Wake()
            end
        end)
        log("PT|carsync guest OWNER epoch=%d slot=%d (%s)", ep, slot, PTNative_CarSyncStats())
    else
        ga.mine, ga.axis, ga.steer, ga.hb = false, nil, nil, nil
        PTNative_CarSyncSetAuthority(tok, ep, 1, slot, false)
        log("PT|carsync guest FOLLOWER epoch=%d owner=%s (%s)", ep, ownerName, PTNative_CarSyncStats())
    end
end)

-- Lightweight 100 ms ownership & seated-passenger monitor (ZERO 16 ms Lua physics loops!).
LoopInGameThreadWithDelay(100, function()
    if common.netMode() ~= "client" or not v3Active() then return end
    local ok, err = pcall(function()
        local c, pc = car.theCar(false), localPC()
        local me = pc and pc.Pawn
        if not (valid(c) and valid(pc)) then return end
        ensureBound(c)

        if cliMode == 0 then
            cliMode, cliEpoch = 1, 1
            ensureCarBodiesHealthy(c)
            PTNative_CarSyncSetAuthority(net.worldToken() or "", 1, 1, 0, false)
        end

        if os.clock() - paxSyncAt > 0.25 then
            paxSyncAt = os.clock()
            syncPassengerMutes(c, me)
        end

        local cm = car.carManager and car.carManager()
        local garageOk = not inGarage() or (valid(cm) and cm.CarIgnitionState == 2 and cm.MyCarGearBox == 0)
        local wantDrive = not M.off and valid(me) and car.driverConfirmed() and same(me:GetAttachParentActor(), c) and garageOk

        if wantDrive and cliMode ~= 2 then
            if os.clock() - cliClaimAt > 0.20 then
                cliClaimAt = os.clock()
                net.toHost("g.carsync.req", "claim")
            end
        elseif not wantDrive and cliMode == 2 then
            cliMode = 1
            ga.mine, ga.axis, ga.steer, ga.hb = false, nil, nil, nil
            PTNative_CarSyncSetAuthority(net.worldToken() or "", cliEpoch, 1, 0, false)
            net.toHost("g.carsync.req", "release")
            log("PT|carsync guest released epoch=%d", cliEpoch)
        elseif cliMode == 2 then
            -- Keep driver socket on the left so PacificTogether.pak passenger guard never drops WASD
            local sock = c.TempSocket_Seat
            if valid(sock) and sock.RelativeLocation.Y > 0 then sock.RelativeLocation.Y = -sock.RelativeLocation.Y end
        end
    end)
    if not ok then log("PT|error carsync client %s", tostring(err)) end
end)

-- Collect peaks rather than logging each frame (a single bad frame can be
-- shorter than a log interval). Never cancel story or damage fades.
local turn = { nextAt=0, peak=0, minFov=180, maxRoll=0, maxRelY=0, maxFade=0 }
local function observeTurn(c, pc, steer)
    local now=os.clock()
    if now < turn.nextAt then return end
    local v=c.Chassis:GetPhysicsLinearVelocity(NONE)
    local speed=math.sqrt(v.X*v.X+v.Y*v.Y)
    if speed<1500 then turn.nextAt=now+0.1; return end
    local cm=pc.PlayerCameraManager
    if not valid(cm) or not valid(c.FirstPersonCamera) then return end
    local fpc = c.FirstPersonCamera
    local rl, rr = fpc.RelativeLocation, fpc.RelativeRotation
    local relDist = math.sqrt(rl.X*rl.X + rl.Y*rl.Y + rl.Z*rl.Z)
    turn.peak = math.max(turn.peak, relDist)
    turn.maxRelY = math.max(turn.maxRelY, math.abs(rl.Y))
    turn.maxRoll = math.max(turn.maxRoll, math.abs((rr.Roll + 180) % 360 - 180))
    local okFa, fa = pcall(function() return cm.FadeAmount end)
    if okFa and type(fa) == "number" then turn.maxFade = math.max(turn.maxFade, fa) end
    turn.minFov=math.min(turn.minFov,cm:GetFOVAngle())
    if not same(pc:GetViewTarget(),c) then turn.changed=true end
    if now >= (turn.reportAt or 0) then
        local sy = valid(c.TempSocket_Seat) and c.TempSocket_Seat.RelativeLocation.Y or 0
        log("PT|turn kmh=%.0f steer=%.2f relCm=%.1f relY=%.1f roll=%.1f seatY=%.1f fade=%.2f minFov=%.1f targetChanged=%s",
            speed*0.036,steer,turn.peak,turn.maxRelY,turn.maxRoll,sy,turn.maxFade,turn.minFov,tostring(turn.changed or false))
        turn.peak,turn.maxRelY,turn.maxRoll,turn.maxFade,turn.minFov,turn.changed,turn.reportAt=0,0,0,0,180,false,now+0.5
    end
end
for _,name in ipairs({"StartCameraFade","SetManualCameraFade"}) do
    pcall(RegisterHook,"/Script/Engine.PlayerCameraManager:"..name,function()
        if cliMode==2 and os.clock() >= (turn.fadeAt or 0) then
            turn.fadeAt=os.clock()+0.25
            log("PT|turn camera %s",name)
        end
    end)
end

-- Active guest driver input (ONLY runs while cliMode == 2): overrides BP_Controller_PlayerCar's
-- zeroed throttle/steer/handbrake axes on the client so W/S/A/D/Space + gamepad ALWAYS drive with 0 ms latency
-- and never oscillate 0 <-> 1 between BP_Controller_PlayerCar ticks and our 16 ms loop.
LoopInGameThreadWithDelay(16, function()
    if cliMode ~= 2 or common.netMode() ~= "client" then return end
    local ok, err = pcall(function()
        local c, pc = car.theCar(false), localPC()
        if not (valid(c) and valid(pc)) then return end
        if not cliHooked then
            cliHooked = pcall(RegisterHook, "/Game/Systems/Controller/BP_Controller_PlayerCar.BP_Controller_PlayerCar_C:Input Car Throttle Brake", function()
                local cc = (cliMode == 2) and ga.axis ~= nil and car.theCar(false)
                if cc then pcall(function() cc:AccelerateBrake(ga.axis) end) end
            end)
            pcall(RegisterHook, "/Game/Systems/Controller/BP_Controller_PlayerCar.BP_Controller_PlayerCar_C:Input Car Steer", function()
                local cc = (cliMode == 2) and ga.steer ~= nil and car.theCar(false)
                if cc then pcall(function() cc:SteerLeftRight(ga.steer) end) end
            end)
            pcall(RegisterHook, "/Game/Systems/Controller/BP_Controller_PlayerCar.BP_Controller_PlayerCar_C:Input Car Handbrake", function()
                local cc = (cliMode == 2) and ga.hb ~= nil and car.theCar(false)
                if cc then pcall(function() cc:Handbrake(ga.hb) end) end
            end)
        end
        local th, br, st, hb = 0, 0, 0, 0
        if car.readDriveInput then th, br, st, hb = car.readDriveInput(pc) end
        ga.axis, ga.steer, ga.hb = th - br, st, hb
        local sock = c.TempSocket_Seat
        if valid(sock) and sock.RelativeLocation.Y > 0 then sock.RelativeLocation.Y = -sock.RelativeLocation.Y end
        c:AccelerateBrake(ga.axis)
        c:SteerLeftRight(st)
        c:Handbrake(hb)
        if math.abs(st)>0.45 then observeTurn(c,pc,st) end
    end)
    if not ok then log("PT|error carsync drive %s", tostring(err)) end
end)

return M
