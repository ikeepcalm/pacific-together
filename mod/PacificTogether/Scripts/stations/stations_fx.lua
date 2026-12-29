-- Garage & World Stations v3 — Complete State, Animations, Real Gas Hose & Wwise Sync (stations_fx.lua):
--   1. BP_Garage_BatteryCharger (Зарядная станция):
--      * Host is authoritative for GetItemCurrentCharge -> streams charge/max/ready to Guest (g.st.chg) so
--        MID_ChargeBar, NS_BatteryCharger_Charged sparks, and PlayChargeLoop/StopChargeLoop match 100%.
--      * Bidirectional lever pull (g.st.chgpull) syncs exact pre-pull charge + runs native AnimTimeline,
--        ChargeFire, SwitchSpark, ChargeLightFlicker, and Wwise audio on both screens.
--   2. BP_Garage_PartIncubator_01 (Регенератор материи):
--      * Host is authoritative for (DoorOpen, HealingFxActive, DoneHealing) -> syncs door OpenTimeline/CloseTimeline,
--        green god-ray (SM_PartIncubatorGodRay), pulse strip, RECORDING red light, Wwise audio, and piano kicks!
--   3. BP_Garage_PartShredder (Расщепитель материи):
--      * Hooks ShredItem on Host (works for BOTH UI container AND throwing an item into the shredder mouth!) ->
--        replays the exact item mesh, 5 blue laser grab beams, NS_Dissolve_Mesh, spinning teeth, and audio on Guest
--        with stations.shredVisualOnly = true (zero duplicate scrap).
--   4. BP_Resource_GasPumpBase / BP_Garage_GasPump (Бензоколонка + пистолет со шлангом):
--      * Works for BOTH Garage Gas Pump AND Zone Gas Pumps!
--      * When either player picks up a pump handle, the remote screen grabs THAT pump's REAL world handle actor
--        (with its real stretching black rubber hose connected to BP_CableAttachmentBase!) and tracks it in the
--        partner's right hand (hand_r) at 60 Hz, plays engine + fueling machine Wwise audio, and returns it on drop.
--   5. BP_Garage_CarRepairer, BP_Garage_LuckyJunkHeap, BP_Garage_AutoStoreVacuum, BP_Garage_FirstAid_T1,
--      BP_Garage_InOutBox, BP_GarageTransferTube: full bidirectional animations & Wwise sounds!
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local ids = require("ids")

local M = { enabled = os.getenv("PT_MUTATE") ~= "nostationsfx" }
if not M.enabled then return M end

local function live(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function fpath(o) return (o:GetFullName():gsub("^%S+ ", "")) end
local function isTransient(o) return fpath(o):find("/Engine/Transient", 1, true) ~= nil end
local actorCache = {}
local function firstLive(cls)
    local c = actorCache[cls]
    if c ~= nil then
        if c == false then return nil end
        if live(c) then return c end
        actorCache[cls] = nil
    end
    for _, o in ipairs(FindAllOf(cls) or {}) do
        if live(o) and not isTransient(o) then actorCache[cls] = o; return o end
    end
    return nil
end

local replaying = false
local hooked = {}
local lastChgSent, lastChgAt = "", 0
local lastIncSent, lastIncAt = "", 0
local lastBenchSent, lastBenchAt = "", 0
local lastFaxSent, lastFaxAt = "", 0
local guestBenchAnimUntil = 0
local benchSfxCache = {}
local guestIncGraceUntil = 0
local activeNozzles = {} -- playerId -> { pump, handle, char, fueling }

RegisterLoadMapPreHook(function()
    actorCache = {}
    lastChgSent, lastChgAt = "", 0
    lastIncSent, lastIncAt = "", 0
    lastBenchSent, lastBenchAt = "", 0
    lastFaxSent, lastFaxAt = "", 0
    guestBenchAnimUntil = 0
    benchSfxCache = {}
    guestIncGraceUntil = 0
    guestThrowUntil = 0
    replayingShredThrow = false
    hostWasShredding = false
    activeNozzles = {}
end)
RegisterLoadMapPostHook(function() actorCache = {} end)

-- Helper: find remote player's character by PlayerId
local function charByPlayerId(pid)
    if not pid or pid < 0 then return nil end
    local pc = UEHelpers.GetPlayerController()
    local myPawn = live(pc) and pc.Pawn or nil
    local myAddr = live(myPawn) and myPawn:GetAddress() or 0
    for _, c in ipairs(FindAllOf("PDP_MainCharacter_C") or {}) do
        if live(c) and c:GetAddress() ~= myAddr and net.idOf(c) == pid then
            return c
        end
    end
    return nil
end

-- ====================================================================================================================
-- 1. BATTERY CHARGER (BP_Garage_BatteryCharger_C) — Authoritative Charge + Sparks + Lever Pull
-- ====================================================================================================================

local CHG_PATH = "/Game/Gameplay/CarGarage/Stations/BatteryCharger/BP_Garage_BatteryCharger.BP_Garage_BatteryCharger_C"
local CHG_USE = "BndEvt__Highlight_K2Node_ComponentBoundEvent_0_OnHighlightInteract__DelegateSignature"

local function readCharger(c)
    local cur, mx = {}, 100
    pcall(function() c:GetItemCurrentCharge(cur) end)
    local okM, m = pcall(function() return c:GetMaxCharge() end)
    if okM and type(m) == "number" and m > 0 then mx = m end
    local val = tonumber(cur.CurrentCharge) or 0
    return val, mx
end

local function hostSyncCharger(force)
    local c = firstLive("BP_Garage_BatteryCharger_C")
    if not live(c) then return end
    local val, mx = readCharger(c)
    local msg = string.format("%.1f|%.1f", val, mx)
    local now = os.clock()
    if force or msg ~= lastChgSent or now - lastChgAt > 3.0 then
        lastChgSent, lastChgAt = msg, now
        net.toGuests("g.st.chg", msg)
    end
end

net.on("g.st.chg", function(_, data)
    if not safety.guest() then return end
    local valStr, mxStr = data:match("^([%d%.%-]+)|([%d%.%-]+)$")
    local val, mx = tonumber(valStr), tonumber(mxStr)
    if not (val and mx and mx > 0) then return end
    local c = firstLive("BP_Garage_BatteryCharger_C")
    if not live(c) then return end
    pcall(function()
        local cur = {}
        c:GetItemCurrentCharge(cur)
        local curVal = tonumber(cur.CurrentCharge) or 0
        if math.abs(curVal - val) > 0.5 then
            c:SetItemCurrentCharge(val)
        end
        local ratio = math.max(0, math.min(1, val / mx))
        if live(c.MID_ChargeBar) then
            c.MID_ChargeBar:SetScalarParameterValue(FName("FillAmount"), ratio)
        end
        local ready = val >= mx - 0.5
        if live(c.NS_BatteryCharger_Charged) then
            if ready then c.NS_BatteryCharger_Charged:SetActive(true, false) else c.NS_BatteryCharger_Charged:Deactivate() end
        end
        if live(c.NS_BatteryCharger_ChargedBase) then
            if ready then c.NS_BatteryCharger_ChargedBase:SetActive(true, false) else c.NS_BatteryCharger_ChargedBase:Deactivate() end
        end
        if ready then pcall(function() c:PlayChargeLoop() end) else pcall(function() c:StopChargeLoop() end) end
    end)
end)

net.on("g.st.chgpull", function(pc, data)
    if not safety.active() then return end
    local c = firstLive("BP_Garage_BatteryCharger_C")
    if not live(c) then return end
    local preVal = tonumber(data)
    replaying = true
    pcall(function()
        if preVal and safety.guest() then c:SetItemCurrentCharge(preVal) end
        if live(c.Highlight) then
            c.Highlight:SetActive(true, false)
            c.Highlight:InteractPressed(nil)
            c.Highlight:InteractReleased(nil)
        end
    end)
    replaying = false
    if common.netMode() == "listen" then
        local val = readCharger(c)
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then
                pcall(net.toGuest, g, "g.st.chgpull", string.format("%.1f", val))
            end
        end
        common.defer(600, function() pcall(hostSyncCharger, true) end)
    end
end)

-- ====================================================================================================================
-- 2. MATTER REGENERATOR (BP_Garage_PartIncubator_01_C) — Door + Green Rays + RECORDING Sign + Piano Kicks
-- ====================================================================================================================

local INC_PATH = "/Game/Gameplay/CarGarage/Stations/PartIncubator/BP_Garage_PartIncubator_01.BP_Garage_PartIncubator_01_C"

local function readIncubator(inc)
    local dOpen, fxAct, done = false, false, true
    pcall(function()
        -- DoorOpen in BP_Garage_PartIncubator_01 only flips AFTER OpenTimeline/CloseTimeline finishes!
        -- Read playing timelines first so mid-animation syncs NEVER report the stale opposite door state.
        dOpen = inc.DoorOpen and true or false
        if live(inc.CloseTimeline) and inc.CloseTimeline:IsPlaying() then
            dOpen = false
        elseif live(inc.OpenTimeline) and inc.OpenTimeline:IsPlaying() then
            dOpen = true
        end
        fxAct = inc.HealingFxActive and true or false
        done = inc.DoneHealing and true or false
    end)
    return dOpen, fxAct, done
end

local function hostSyncIncubator(force, confirmed)
    local inc = firstLive("BP_Garage_PartIncubator_01_C")
    if not live(inc) then return end
    local dOpen, fxAct, done = readIncubator(inc)
    local base = string.format("%d|%d|%d", dOpen and 1 or 0, fxAct and 1 or 0, done and 1 or 0)
    local now = os.clock()
    if force or confirmed or base ~= lastIncSent or now - lastIncAt > 3.0 then
        lastIncSent, lastIncAt = base, now
        net.toGuests("g.st.inc", confirmed and (base .. "|1") or base)
    end
end

-- Called immediately by storage.lua when I:PartsLocker.Incubator.1 updates over the network (0 ms lag!)
function M.onIncubatorContainerChanged()
    if not safety.active() then return end
    local inc = firstLive("BP_Garage_PartIncubator_01_C")
    if not live(inc) then return end
    pcall(function() inc:CheckHealthState() end)
    if common.netMode() == "listen" and #net.guests() > 0 then
        pcall(hostSyncIncubator, true, true)
    end
end

net.on("g.st.inc", function(_, data)
    if not safety.guest() then return end
    local dStr, fStr, dnStr, confStr = data:match("^([01])|([01])|([01])|?([01]?)$")
    if not dStr then return end
    local confirmed = confStr == "1"
    -- While Guest just placed/removed an item in Matter Regenerator, ignore stale periodic Host snapshots
    -- until Host confirms CheckHealthState() (prevents door closing -> reopening -> closing bounce!)
    if not confirmed and os.clock() < guestIncGraceUntil then return end
    if confirmed then guestIncGraceUntil = 0 end
    local wantOpen, wantFx, wantDone = dStr == "1", fStr == "1", dnStr == "1"
    local inc = firstLive("BP_Garage_PartIncubator_01_C")
    if not live(inc) then return end
    replaying = true
    pcall(function()
        inc.DoneHealing = wantDone
        local curOpen, curFx = readIncubator(inc)
        local closing = live(inc.CloseTimeline) and inc.CloseTimeline:IsPlaying()
        local opening = live(inc.OpenTimeline) and inc.OpenTimeline:IsPlaying()
        if wantOpen ~= curOpen then
            if wantOpen and not opening then
                inc:OpenDoor()
            elseif not wantOpen and not closing then
                inc:CloseDoor()
            end
        end
        if wantFx ~= curFx then
            if wantFx then
                if not closing then inc:HealingFxStart() end
            else
                inc:HealingFxStop()
                inc:toggleRecordingLight(false)
            end
        else
            inc:toggleRecordingLight(wantFx)
        end
    end)
    replaying = false
end)

-- Electric piano kick sync on Matter Regenerator
net.on("g.st.incpiano", function(pc, data)
    if not safety.active() then return end
    local x, y, z = data:match("^([%-%.%d]+),([%-%.%d]+),([%-%.%d]+)$")
    if not x then return end
    local inc = firstLive("BP_Garage_PartIncubator_01_C")
    if live(inc) then
        replaying = true
        pcall(function()
            inc:ObjectKicked(nil, { X = tonumber(x), Y = tonumber(y), Z = tonumber(z) }, { X = 0, Y = 0, Z = 0 })
        end)
        replaying = false
    end
    if common.netMode() == "listen" then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.st.incpiano", data) end
        end
    end
end)

-- Guest closed Matter Regenerator UI after placing/removing items -> re-evaluate health & healing state on Host
net.on("g.st.inccheck", function()
    if not safety.active() or common.netMode() ~= "listen" then return end
    local function evalAndConfirm(confirmNow)
        if not safety.active() or common.netMode() ~= "listen" then return end
        local inc = firstLive("BP_Garage_PartIncubator_01_C")
        if live(inc) then
            pcall(function() inc:CheckHealthState() end)
            if confirmNow then pcall(hostSyncIncubator, true, true) end
        end
    end
    -- Wait for storage.lua's 50ms delta + RTT to land, then evaluate & confirm cleanly
    common.defer(160, function() evalAndConfirm(false) end)
    common.defer(420, function() evalAndConfirm(true) end)
end)

-- ====================================================================================================================
-- 3. MATTER DECONSTRUCTOR / PART SHREDDER (BP_Garage_PartShredder_C) — Full Native Visual Dissolve on Guest!
-- ====================================================================================================================

local SHRED_PATH = "/Game/Gameplay/CarGarage/Stations/PartShredder/BP_Garage_PartShredder.BP_Garage_PartShredder_C"
local SHRED_STOP_SFX = "/Game/WwiseAudio/Events/Garage/Stations/ItemBreaker/sfx_station_itemBreaker_lp_stop.sfx_station_itemBreaker_lp_stop"
local SHRED_SCAN_SFX = "/Game/WwiseAudio/Events/Garage/Stations/ItemBreaker/sfx_station_matterDeconstructorT2_scan.sfx_station_matterDeconstructorT2_scan"
local shredStopEv, shredScanEv = nil, nil
local hostWasShredding = false
local guestShredSeq = 0
local guestThrowUntil = 0
local replayingShredThrow = false

local function openShredderGate(sh)
    if not live(sh) then return end
    -- BP_Garage_PartShredder closes an internal Gate on OnTransactionEnd and ONLY re-opens it in OnDispenserEvent!
    -- On Guest (where SmashedProducts is emptied so no duplicate scrap spawns), OnDispenserEvent never fires unless we call it!
    pcall(function()
        sh:BndEvt__BP_Garage_PartShredder_ItemDispenser_K2Node_ComponentBoundEvent_0_OnDispenserEvent__DelegateSignature()
    end)
end

local function stopGuestShredder(sh)
    if not live(sh) then sh = firstLive("BP_Garage_PartShredder_C") end
    if not live(sh) then return end
    local stMod = package.loaded.stations
    pcall(function()
        if live(sh.NormalizedTime) then sh.NormalizedTime:Stop() end
        if live(sh.Timeline_1) then sh.Timeline_1:Stop() end
        for _, nm in ipairs({
            "NS_PartShedder_Activated_Loop", "NS_PartShedder_Activated_Loop1",
            "NS_PartShedder_Activated_Loop2", "NS_PartShedder_Activated_Loop3",
            "NS_PartShedder_Activated_Loop4", "NS_PartShedder_Activated_Loop5",
            "NS_PartShedder_Activated_Loop6", "NS_PartShedder_Activated_Loop7",
            "NS_PartShedder_Activated_Loop8", "NS_PartShedder_Activated_Loop9",
            "NS_Dissolve_Mesh",
        }) do
            local nc = sh[nm]
            if live(nc) then
                pcall(function() nc:DeactivateImmediate() end)
                pcall(function() nc:Deactivate() end)
            end
        end
        if live(sh.CoverMesh) then
            pcall(function() sh.CoverMesh:K2_DestroyComponent(sh) end)
            sh.CoverMesh = nil
        end
        if live(sh.ShreddedItemMesh) then
            sh.ShreddedItemMesh:SetStaticMesh(nil)
            sh.ShreddedItemMesh:SetVisibility(true, false)
        end
        if live(sh.EffectLight) then
            pcall(function() sh.EffectLight:SetIntensity(0.0) end)
            pcall(function() sh.EffectLight:SetIntensityScale(1.0) end)
        end
        local ak = sh["Ak Component"]
        if live(ak) then
            if not live(shredStopEv) then
                shredStopEv = StaticFindObject(SHRED_STOP_SFX)
                if not live(shredStopEv) then pcall(LoadAsset, SHRED_STOP_SFX); shredStopEv = StaticFindObject(SHRED_STOP_SFX) end
            end
            if live(shredStopEv) then pcall(function() ak:PostAkEvent(shredStopEv, 0, nil, "") end) end
            pcall(function() ak:Stop() end)
        end
        sh.IsShredding = false
        sh.thrown = false
        openShredderGate(sh)
    end)
    if stMod then stMod.shredVisualOnly = false end
end

local function findOrSpawnThrownActor(spec, x, y, z, pitch, yaw, roll)
    local archPath = spec:match("^[^:]+")
    -- Reuse an existing nearby world item of the same archetype (prevents stray item left on Host's floor!)
    local best, bestD2 = nil, 420 * 420
    for _, a in ipairs(FindAllOf("BP_WorldItem_C") or {}) do
        if live(a) and not isTransient(a) and live(a.Instance) and live(a.Instance.Archetype) then
            if ids.path(a.Instance.Archetype) == archPath then
                local okL, l = pcall(function() return a:K2_GetActorLocation() end)
                if okL and l then
                    local d2 = (l.X - x)^2 + (l.Y - y)^2 + (l.Z - z)^2
                    if d2 < bestD2 then best, bestD2 = a, d2 end
                end
            end
        end
    end
    if live(best) then
        pcall(function()
            best:K2_SetActorLocationAndRotation({ X = x, Y = y, Z = z }, { Pitch = pitch, Yaw = yaw, Roll = roll }, false, {}, true)
        end)
        return best
    end
    local lib = StaticFindObject("/Script/PenDriverInventory.Default__InventoryBlueprintLibrary")
    local arch = ids.archetype(archPath)
    local sys = ids.system()
    if not (live(lib) and live(arch) and live(sys)) then return nil end
    local inst = lib:CreateItemInstance(UEHelpers.GetWorld(), arch, 0)
    if not live(inst) then return nil end
    ids.setProps(inst, spec)
    local kml = UEHelpers.GetKismetMathLibrary()
    local xf = kml:MakeTransform({ X = x, Y = y, Z = z }, { Pitch = pitch, Yaw = yaw, Roll = roll }, { X = 1, Y = 1, Z = 1 })
    local okS, actor = pcall(function() return sys:SpawnItemInstanceActor(UEHelpers.GetWorld(), xf, inst, 0) end)
    return (okS and live(actor)) and actor or nil
end

-- T2 Matter Deconstructor Throw-into-Hoop native grab/levitation/hologram sync (BOTH Host->Guest AND Guest->Host!)
net.on("g.st.shredthrow", function(pc, data)
    if not safety.active() or type(data) ~= "string" then return end
    local spec, xS, yS, zS, pS, yawS, rS = data:match("^([^|]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)$")
    local x, y, z, p, yaw, r = tonumber(xS), tonumber(yS), tonumber(zS), tonumber(pS), tonumber(yawS), tonumber(rS)
    if not (spec and x and y and z and p and yaw and r) then return end
    local sh = firstLive("BP_Garage_PartShredder_C")
    local stMod = package.loaded.stations
    if not live(sh) then return end

    local isHost = common.netMode() == "listen"
    if not isHost and not safety.guest() then return end

    local worldActor = findOrSpawnThrownActor(spec, x, y, z, p, yaw, r)
    if not live(worldActor) then return end

    if isHost then
        if stMod then
            stMod.shredSourcePC = pc
            common.defer(9000, function() if stMod.shredSourcePC == pc then stMod.shredSourcePC = nil end end)
        end
        -- Relay native throw animation to any 3rd/4th guests immediately!
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then
                pcall(net.toGuest, g, "g.st.shredthrow", data)
            end
        end
    else
        guestShredSeq = guestShredSeq + 1
        guestThrowUntil = os.clock() + 4.0
        if sh.IsShredding then stopGuestShredder(sh) else openShredderGate(sh) end
        if stMod then stMod.shredVisualOnly = true end
    end

    replayingShredThrow = true
    pcall(function()
        if live(sh.ShreddedItemMesh) then sh.ShreddedItemMesh:SetVisibility(true, false) end
        if live(sh.EffectLight) then pcall(function() sh.EffectLight:SetIntensityScale(1.0) end) end
        sh.overlappedActor = worldActor
        sh.thrown = true
        sh:setupTempMeshDisolve()
        if live(sh.Timeline_1) then
            sh.Timeline_1:SetPlayRate(0.8)
            sh.Timeline_1:PlayFromStart()
        end
        if live(sh.SFXPosition) then
            local ak = StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics")
            if not live(shredScanEv) then
                shredScanEv = StaticFindObject(SHRED_SCAN_SFX)
                if not live(shredScanEv) then pcall(LoadAsset, SHRED_SCAN_SFX); shredScanEv = StaticFindObject(SHRED_SCAN_SFX) end
            end
            if live(ak) and live(shredScanEv) then
                ak:PostEventAtLocation(shredScanEv, sh.SFXPosition:K2_GetComponentLocation(), { Pitch = 0, Yaw = 0, Roll = 0 }, "", sh)
            end
        end
    end)
    replayingShredThrow = false
end)

net.on("g.st.shredfx", function(_, data)
    if not safety.guest() or not data or data == "" then return end
    local archPath, rateStr = data:match("^([^|]+)|?([%d%.eE%+%-]*)$")
    if not archPath or archPath == "" then return end
    local hostRate = tonumber(rateStr)
    local sh = firstLive("BP_Garage_PartShredder_C")
    local stMod = package.loaded.stations
    if not (live(sh) and live(sh.BP_InventoryContainerComponent) and stMod) then return end

    -- If Guest is ALREADY running the native T2 throw-catch animation from g.st.shredthrow, only sync dissolve playRate!
    if os.clock() < guestThrowUntil then
        if hostRate and hostRate > 0.02 and hostRate < 5.0 and live(sh.NormalizedTime) then
            pcall(function() sh.NormalizedTime:SetPlayRate(hostRate) end)
        end
        return
    end

    local lib = StaticFindObject("/Script/PenDriverInventory.Default__InventoryBlueprintLibrary")
    local arch = ids.asset(archPath)
    if not (live(lib) and live(arch)) then return end
    guestShredSeq = guestShredSeq + 1
    local mySeq = guestShredSeq
    pcall(function()
        if sh.IsShredding then stopGuestShredder(sh) else openShredderGate(sh) end
        -- Restore visibility & light scale in case a previous stop hid them
        if live(sh.ShreddedItemMesh) then sh.ShreddedItemMesh:SetVisibility(true, false) end
        if live(sh.EffectLight) then pcall(function() sh.EffectLight:SetIntensityScale(1.0) end) end
        stMod.shredVisualOnly = true
        sh.thrown = false
        local inst = lib:CreateItemInstance(UEHelpers.GetWorld(), arch, 0)
        if live(inst) then
            local r = {}
            sh.BP_InventoryContainerComponent:AddItem(inst, r)
            local cont = nil
            local bfl = ids.bfl()
            if live(bfl) and live(sh.Instance) then
                local o = {}
                pcall(function() bfl:GetInstanceContainer(sh.Instance, sh, o) end)
                cont = o.Container
            end
            sh:OnTransactionEnd(live(cont) and cont or sh.BP_InventoryContainerComponent)
            if hostRate and hostRate > 0.02 and hostRate < 5.0 and live(sh.NormalizedTime) then
                pcall(function() sh.NormalizedTime:SetPlayRate(hostRate) end)
            end
        end
        local durMs = (hostRate and hostRate > 0.02) and math.min(18000, math.floor((1.0 / hostRate) * 1000) + 1200) or 7000
        common.defer(durMs, function()
            if guestShredSeq == mySeq and safety.guest() then stopGuestShredder(sh) end
        end)
    end)
end)

-- Match Host's exact dissolve playRate on the Guest who threw/placed the item (since Guest's SmashedProducts was emptied!)
net.on("g.st.shredrate", function(_, data)
    if not safety.guest() then return end
    local hostRate = tonumber(data)
    if not (hostRate and hostRate > 0.02 and hostRate < 5.0) then return end
    local sh = firstLive("BP_Garage_PartShredder_C")
    if live(sh) and live(sh.NormalizedTime) then
        pcall(function() sh.NormalizedTime:SetPlayRate(hostRate) end)
    end
end)

net.on("g.st.shredend", function()
    if not safety.guest() then return end
    guestShredSeq = guestShredSeq + 1
    guestThrowUntil = 0
    stopGuestShredder(nil)
end)

-- ====================================================================================================================
-- 4. GAS PUMP + REAL STRETCHING HOSE NOZZLE (BP_Garage_GasPump_C & BP_Resource_GasPumpBase_C)
-- ====================================================================================================================

local PUMP_PATH = "/Game/Gameplay/Resources/GasPump/BP_Resource_GasPumpBase.BP_Resource_GasPumpBase_C"

local function pumpKey(p)
    local ok, loc = pcall(function() return p:K2_GetActorLocation() end)
    if not (ok and loc) then return nil end
    return string.format("%.0f,%.0f,%.0f", loc.X, loc.Y, loc.Z)
end

local function pumpHandleActor(pump)
    if not live(pump) then return nil end
    -- Garage pump stores its nozzle in SpawnedHandleInstance; Zone pump stores it in HandleInstance!
    local inst = nil
    pcall(function() if live(pump.SpawnedHandleInstance) then inst = pump.SpawnedHandleInstance end end)
    if not live(inst) then
        pcall(function() if live(pump.HandleInstance) then inst = pump.HandleInstance end end)
    end
    if not live(inst) then return nil end
    local ok, actor = pcall(function() return inst:GetActorManifestation() end)
    return (ok and live(actor)) and actor or nil
end

local function findPump(key)
    local x, y, z = key:match("^(%-?%d+),(%-?%d+),(%-?%d+)$")
    if not x then return nil end
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    local best, bestD2 = nil, 300 * 300
    for _, cls in ipairs({ "BP_Garage_GasPump_C", "BP_Resource_GasPumpBase_C" }) do
        for _, p in ipairs(FindAllOf(cls) or {}) do
            if live(p) and not isTransient(p) then
                local ok, loc = pcall(function() return p:K2_GetActorLocation() end)
                if ok and loc then
                    local d2 = (loc.X - x)^2 + (loc.Y - y)^2 + (loc.Z - z)^2
                    if d2 < bestD2 then best, bestD2 = p, d2 end
                end
            end
        end
    end
    return best
end

local function releaseNozzle(pid, returnToPump)
    local entry = activeNozzles[pid]
    if not entry then return end
    activeNozzles[pid] = nil
    pcall(function()
        if live(entry.pump) then
            entry.pump:TriggerFuelingSound(false)
            entry.pump:TriggerEngineSound(false)
            if returnToPump then
                replaying = true
                entry.pump["Return Handle"](entry.pump)
                replaying = false
            elseif live(entry.handle) then
                local root = entry.handle:K2_GetRootComponent()
                if live(root) then
                    pcall(function() root:SetCollisionEnabled(3) end)
                    pcall(function() root:SetSimulatePhysics(true) end)
                end
            end
        end
    end)
end

function M.hasActiveNozzle(pid)
    return activeNozzles[pid] ~= nil
end

net.on("g.pump.ev", function(pc, data)
    if not safety.active() then return end
    local pidStr, verb, key = data:match("^(%-?%d+)|(%w+)|(.+)$")
    local pid = tonumber(pidStr)
    if not (pid and verb and key) then return end
    local pump = findPump(key)
    if live(pump) then
        replaying = true
        pcall(function()
            if verb == "pick" then
                local ch = charByPlayerId(pid)
                local handle = pumpHandleActor(pump)
                if live(handle) then
                    local root = handle:K2_GetRootComponent()
                    if live(root) then
                        pcall(function() root:SetSimulatePhysics(false) end)
                        pcall(function() root:SetCollisionEnabled(0) end)
                    end
                    activeNozzles[pid] = { pump = pump, handle = handle, char = ch, fueling = false }
                end
                pump:TriggerEngineSound(true)
                pump:PlayHandlePickupSound(true)
            elseif verb == "drop" then
                releaseNozzle(pid, false)
            elseif verb == "ret" then
                releaseNozzle(pid, true)
            elseif verb == "fuel1" then
                pump:TriggerEngineSound(true)
                pump:TriggerFuelingSound(true)
                if activeNozzles[pid] then activeNozzles[pid].fueling = true end
            elseif verb == "fuel0" then
                pump:TriggerFuelingSound(false)
                if activeNozzles[pid] then activeNozzles[pid].fueling = false end
            end
        end)
        replaying = false
    end
    if common.netMode() == "listen" then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.pump.ev", data) end
        end
    end
end)

-- 60 Hz smooth tracking of every remote partner's real hose-connected gas pump nozzle in their right hand!
LoopInGameThreadWithDelay(16, function()
    if not safety.active() or not next(activeNozzles) then return end
    local kml = UEHelpers.GetKismetMathLibrary()
    for pid, e in pairs(activeNozzles) do
        local ok = pcall(function()
            if not live(e.pump) or not live(e.handle) then activeNozzles[pid] = nil; return end
            if not live(e.char) then e.char = charByPlayerId(pid) end
            if not live(e.char) or not live(e.char.Mesh) then return end
            local handLoc = e.char.Mesh:GetSocketLocation(FName("hand_r"))
            local aim = e.char:GetBaseAimRotation()
            local fwd = kml:GetForwardVector(aim)
            local pos = { X = handLoc.X + fwd.X * 14, Y = handLoc.Y + fwd.Y * 14, Z = handLoc.Z + fwd.Z * 14 }
            e.handle:K2_SetActorLocationAndRotation(pos, aim, false, {}, true)
        end)
        if not ok then activeNozzles[pid] = nil end
    end
end)

-- ====================================================================================================================
-- 5. OTHER GARAGE STATIONS (CarRepairer, LuckyJunkHeap, AutoStoreVacuum, FirstAid, InOutBox, TransferTube)
-- ====================================================================================================================

local SIMPLE_SPECS = {
    { cls = "BP_Garage_CarRepairer_C", path = "/Game/Gameplay/CarGarage/Stations/RepairStation/BP_Garage_CarRepairer.BP_Garage_CarRepairer_C",
      fns = { "Healing FX On", "Healing FX Off", "FadeInRaysSFX", "FadeOutRaysSFX" }, hostOnly = true },
    { cls = "BP_Garage_LuckyJunkHeap_C", path = "/Game/Gameplay/CarGarage/Stations/LuckHeap/BP_Garage_LuckyJunkHeap.BP_Garage_LuckyJunkHeap_C",
      fns = { "Start Chargeup", "SpawnItemFX", "FxWindDown" }, hasFloat = { ["Start Chargeup"] = true }, hostOnly = true },
    { cls = "BP_Garage_AutoStoreVacuum_C", path = "/Game/Gameplay/CarGarage/Stations/AutoStoreVacuum/BP_Garage_AutoStoreVacuum.BP_Garage_AutoStoreVacuum_C",
      fns = { "OpenDoor", "CloseDoor", "FX in use", "FX wind down" } },
    { cls = "BP_Garage_InOutBox_C", path = "/Game/Gameplay/CarGarage/Stations/InOutBox/BP_Garage_InOutBox.BP_Garage_InOutBox_C",
      fns = { "OpenInbox", "CloseInbox", "OpenOutbox", "CloseOutbox", "PlaySendOutboxSFX" } },
    { cls = "BP_GarageTransferTube_C", path = "/Game/Gameplay/CarGarage/Stations/GarageTransferTube/BP_GarageTransferTube.BP_GarageTransferTube_C",
      fns = { "DoorOpen", "DoorClose", "StartLaunching" } },
    { cls = "BP_Garage_RouteTuner_C", path = "/Game/Gameplay/CarGarage/Stations/RouteTuner/BP_Garage_RouteTuner.BP_Garage_RouteTuner_C",
      fns = { "OpenDoors", "CloseDoors", "RouteInsert", "RouteRemove" } },
}
local HOST_ONLY_STFX = {}
for _, sp in ipairs(SIMPLE_SPECS) do if sp.hostOnly then HOST_ONLY_STFX[sp.cls] = true end end

net.on("g.stfx", function(pc, data)
    if not safety.active() then return end
    local cls, fn, argStr = data:match("^([^|]+)|([^|]+)|(.*)$")
    if not (cls and fn) then return end
    -- Never let a guest trigger host-authoritative station FX (e.g. ceiling CarRepairer green lightning rays!)
    if common.netMode() == "listen" and HOST_ONLY_STFX[cls] then return end
    local a = firstLive(cls)
    if live(a) then
        replaying = true
        pcall(function()
            if argStr ~= "" then a[fn](a, tonumber(argStr) or 1.5) else a[fn](a) end
        end)
        replaying = false
    end
    if common.netMode() == "listen" then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.stfx", data) end
        end
    end
end)

-- ====================================================================================================================
-- 6. FABRICATION STATION / INVENTING BENCH (BP_Garage_InventingBench_C)
--    Full state sync (tube door open angle, crafted item inside tube, blueprint chute visibility, screen power) +
--    live native print/open/close/smoke/Wwise FX!
-- ====================================================================================================================

local BENCH_PATH = "/Game/Gameplay/CarGarage/Stations/ResearchStation/BP_Garage_InventingBench.BP_Garage_InventingBench_C"
local BENCH_SFX = {
    pipes  = "/Game/Audio/SFX/Props/Interactables/InventingBench/pro_int_inventing_tube_large_pipes.pro_int_inventing_tube_large_pipes",
    open   = "/Game/Audio/SFX/Props/Interactables/InventingBench/pro_int_inventing_tube_large_open.pro_int_inventing_tube_large_open",
    close  = "/Game/Audio/SFX/Props/Interactables/InventingBench/pro_int_inventing_tube_large_close.pro_int_inventing_tube_large_close",
    pstart = "/Game/Audio/SFX/Props/Interactables/InventingBench/pro_int_inventingBench_processing_start.pro_int_inventingBench_processing_start",
    pstop  = "/Game/Audio/SFX/Props/Interactables/InventingBench/pro_int_inventingBench_processing_stop.pro_int_inventingBench_processing_stop",
    rdrop  = "/Game/Audio/SFX/Props/Interactables/InventingBench/pro_int_inventingBench_recipeDrop.pro_int_inventingBench_recipeDrop",
}

local function loadBenchSfx(key)
    local ev = benchSfxCache[key]
    if live(ev) then return ev end
    local p = BENCH_SFX[key]
    if not p then return nil end
    ev = StaticFindObject(p)
    if not live(ev) then pcall(LoadAsset, p); ev = StaticFindObject(p) end
    if live(ev) then benchSfxCache[key] = ev; return ev end
    return nil
end

local function readBench(b)
    local yaw, bpVis, scrOn = 0, false, false
    pcall(function()
        if live(b.SM_ResearchStation_Door) then
            local r = b.SM_ResearchStation_Door.RelativeRotation
            yaw = r and r.Yaw or 0
        end
        if live(b.CreatedActor) and math.abs(yaw) < 5 then
            local amt = tonumber(b.DoorOpenAmount)
            if amt and math.abs(amt) > 5 then yaw = amt end
        end
        if live(b.SM_Blueprint_Item) then bpVis = b.SM_Blueprint_Item:IsVisible() == true end
        scrOn = live(b["Station Widget"])
    end)
    return yaw, bpVis, scrOn
end

local function hostSyncBench(force)
    if common.netMode() ~= "listen" or #net.guests() == 0 then return end
    local b = firstLive("BP_Garage_InventingBench_C")
    if not live(b) then return end
    local yaw, bpVis, scrOn = readBench(b)
    local msg = string.format("%.1f|%d|%d", yaw, bpVis and 1 or 0, scrOn and 1 or 0)
    local now = os.clock()
    if force or msg ~= lastBenchSent or now - lastBenchAt >= 3.0 then
        lastBenchSent, lastBenchAt = msg, now
        net.toGuests("g.st.bench", msg)
    end
end

net.on("g.st.bench", function(_, data)
    if not safety.guest() or type(data) ~= "string" then return end
    local yawS, bpS, scrS = data:match("^([%-%.%d]+)|([01])|([01])$")
    local wantYaw = tonumber(yawS)
    if not wantYaw then return end
    local wantBp, wantScr = bpS == "1", scrS == "1"
    local b = firstLive("BP_Garage_InventingBench_C")
    if not live(b) then return end
    local now = os.clock()
    if now >= guestBenchAnimUntil then
        pcall(function()
            if live(b.SM_ResearchStation_Door) then
                local r = b.SM_ResearchStation_Door.RelativeRotation
                if r and math.abs((r.Yaw or 0) - wantYaw) > 1.0 then
                    b.SM_ResearchStation_Door:K2_SetRelativeRotation({ Pitch = r.Pitch or 0, Yaw = wantYaw, Roll = r.Roll or 0 }, false, {}, false)
                end
            end
            if live(b.SM_Blueprint_Item) and b.SM_Blueprint_Item:IsVisible() ~= wantBp then
                b.SM_Blueprint_Item:SetVisibility(wantBp, false)
            end
        end)
    end
    -- Mirror Fabricator computer screen on/off only when Guest isn't personally using the screen
    pcall(function()
        if not live(b["Station Widget"]) and live(b.SM_ResearchStation_Computer) then
            local mat = wantScr and b.ScreenMID or b.ScreenOffMID
            if live(mat) then b.SM_ResearchStation_Computer:SetMaterial(2, mat) end
        end
    end)
end)

net.on("g.st.benchfx", function(_, data)
    if not safety.guest() then return end
    local b = firstLive("BP_Garage_InventingBench_C")
    if not live(b) then return end
    local ak = StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics")
    replaying = true
    pcall(function()
        if data == "up" then
            guestBenchAnimUntil = os.clock() + 3.2
            local evPipes = loadBenchSfx("pipes")
            if live(b.Ak_LargeItem) and live(evPipes) then
                pcall(function() b.Ak_LargeItem:PostAkEvent(evPipes, 0, nil, "") end)
            end
            if live(b.AkTimeline) then pcall(function() b.AkTimeline:PlayFromStart() end) end
            if live(b.NS_ResearchStation_LargeSmoke) then pcall(function() b.NS_ResearchStation_LargeSmoke:Activate(false) end) end
            local evOpen = loadBenchSfx("open")
            if live(ak) and live(evOpen) and live(b.SM_ResearchStation_Door) then
                pcall(function() ak:PostEventAtLocation(evOpen, b.SM_ResearchStation_Door:K2_GetComponentLocation(), { Pitch = 0, Yaw = 0, Roll = 0 }, "", b) end)
            end
            if live(b.GarageUpgradeTimeline) then pcall(function() b.GarageUpgradeTimeline:PlayFromStart() end) end
        elseif data == "close" then
            guestBenchAnimUntil = os.clock() + 2.0
            local evClose = loadBenchSfx("close")
            if live(ak) and live(evClose) and live(b.SM_ResearchStation_Door) then
                pcall(function() ak:PostEventAtLocation(evClose, b.SM_ResearchStation_Door:K2_GetComponentLocation(), { Pitch = 0, Yaw = 0, Roll = 0 }, "", b) end)
            end
            if live(b.GaragePickupClose) then pcall(function() b.GaragePickupClose:PlayFromStart() end) end
        elseif data == "bp" then
            guestBenchAnimUntil = os.clock() + 2.5
            local evStart = loadBenchSfx("pstart")
            if live(b.Ak_SmallItem) and live(evStart) then
                pcall(function() b.Ak_SmallItem:PostAkEvent(evStart, 0, nil, "") end)
            end
            common.defer(500, function()
                if not (safety.guest() and live(b)) then return end
                pcall(function()
                    if live(b.SM_Blueprint_Item) then b.SM_Blueprint_Item:SetVisibility(true, false) end
                    local evStop, evDrop = loadBenchSfx("pstop"), loadBenchSfx("rdrop")
                    if live(b.Ak_SmallItem) and live(evStop) then pcall(function() b.Ak_SmallItem:PostAkEvent(evStop, 0, nil, "") end) end
                    if live(b.Ak_SmallItem) and live(evDrop) then pcall(function() b.Ak_SmallItem:PostAkEvent(evDrop, 0, nil, "") end) end
                    if live(b.BlueprintAppear) then b.BlueprintAppear:PlayFromStart() end
                end)
            end)
        end
    end)
    replaying = false
end)

-- ====================================================================================================================
-- 7. FAX MACHINE (BP_Garage_Faxmachine_C — Друзья по факсу)
--    Host authoritative message text + FaxPending LED blink + Guest opening a pending fax advances Host's FaxMachineSeen
--    so BOTH players read the exact same narrative fax message!
-- ====================================================================================================================

local FAX_PATH = "/Game/Gameplay/CarGarage/Stations/FaxMachine/BP_Garage_Faxmachine.BP_Garage_Faxmachine_C"

local function readFax(fax)
    local pending, txt = false, ""
    pcall(function()
        pending = fax.FaxPending == true
        local t = fax.CurrentShownText
        if t ~= nil then
            local ok, s = pcall(function() return t:ToString() end)
            if ok and type(s) == "string" then txt = s end
        end
    end)
    return pending, txt
end

local function hostSyncFax(force)
    if common.netMode() ~= "listen" or #net.guests() == 0 then return end
    local fax = firstLive("BP_Garage_Faxmachine_C")
    if not live(fax) then return end
    local pending, txt = readFax(fax)
    local msg = (pending and "1|" or "0|") .. txt
    local now = os.clock()
    if force or msg ~= lastFaxSent or now - lastFaxAt >= 5.0 then
        lastFaxSent, lastFaxAt = msg, now
        net.toGuests("g.st.fax", msg)
    end
end

net.on("g.st.fax", function(_, data)
    if not safety.guest() or type(data) ~= "string" then return end
    local pendS, txt = data:match("^([01])|(.*)$")
    if not pendS then return end
    local wantPend = pendS == "1"
    local fax = firstLive("BP_Garage_Faxmachine_C")
    if not live(fax) then return end
    local curPend, curTxt = readFax(fax)
    replaying = true
    pcall(function()
        if txt ~= "" and txt ~= curTxt then
            fax.CurrentShownText = FText(txt)
            -- If Guest currently has the Fax screen open, live-update the displayed message too!
            if live(fax.BP_InteractCameraComponent) then
                local o = {}
                fax.BP_InteractCameraComponent:GetWidget(o)
                local w = o.ActiveWidget
                if live(w) and w:IsA(StaticFindObject("/Game/UI/Garage/FaxMachine/UMG_FaxMachine.UMG_FaxMachine_C")) then
                    w:ShowMessage(FText(txt), not wantPend, fax.Instance)
                end
            end
        end
        if wantPend ~= curPend then
            if wantPend then fax:FaxReady() else fax:NoFax() end
        end
    end)
    replaying = false
end)

net.on("g.st.faxopen", function(pc)
    if common.netMode() ~= "listen" or not safety.active() then return end
    local fax = firstLive("BP_Garage_Faxmachine_C")
    if not live(fax) then return end
    replaying = true
    pcall(function()
        if fax.FaxPending then
            local nm = FindFirstOf("BP_NarrativeManager_C")
            if live(nm) then
                local outT, outV = {}, {}
                nm:GetNewFaxLine(outT, outV)
                if outV.Valid and outT.Text ~= nil then
                    fax.CurrentShownText = outT.Text
                end
            end
            fax:NoFax()
        end
    end)
    replaying = false
    pcall(hostSyncFax, true)
end)

-- ====================================================================================================================
-- HOOK REGISTRATION & PERIODIC STATE SYNC
-- ====================================================================================================================

local function localPlayerId()
    local pc = UEHelpers.GetPlayerController()
    return (live(pc) and live(pc.Pawn)) and net.idOf(pc.Pawn) or -1
end

local function ensureHooks()
    -- 1. Battery Charger lever hook
    local chgFn = CHG_PATH .. ":" .. CHG_USE
    if not hooked[chgFn] and live(firstLive("BP_Garage_BatteryCharger_C")) and StaticFindObject(chgFn):IsValid() then
        hooked[chgFn] = true
        pcall(RegisterHook, chgFn, function(self)
            if not safety.active() or replaying then return end
            local c = self:get()
            if not live(c) then return end
            local val = readCharger(c)
            if common.netMode() == "listen" then
                if #net.guests() > 0 then net.toGuests("g.st.chgpull", string.format("%.1f", val)) end
                common.defer(600, function() pcall(hostSyncCharger, true) end)
            elseif safety.guest() then
                net.toHost("g.st.chgpull", string.format("%.1f", val))
            end
        end)
    end

    -- 2. Matter Regenerator hooks (Host authoritative + piano kicks bidirectional)
    if live(firstLive("BP_Garage_PartIncubator_01_C")) then
        for _, fn in ipairs({ "OpenDoor", "CloseDoor", "OpenTimeline__FinishedFunc", "CloseTimeline__FinishedFunc", "HealingFxStart", "HealingFxStop", "CheckHealthState" }) do
            local full = INC_PATH .. ":" .. fn
            if not hooked[full] and StaticFindObject(full):IsValid() then
                hooked[full] = true
                pcall(RegisterHook, full, function()
                    if not safety.active() or replaying or common.netMode() ~= "listen" or #net.guests() == 0 then return end
                    common.defer(50, function() pcall(hostSyncIncubator, true, false) end)
                end)
            end
        end
        local incTxFn = INC_PATH .. ":OnTransactionEnd"
        if not hooked[incTxFn] and StaticFindObject(incTxFn):IsValid() then
            hooked[incTxFn] = true
            pcall(RegisterHook, incTxFn, function()
                if not safety.guest() or replaying then return end
                guestIncGraceUntil = os.clock() + 1.8
                net.toHost("g.st.inccheck", "1")
            end)
        end
        local pkFn = INC_PATH .. ":ObjectKicked"
        if not hooked[pkFn] and StaticFindObject(pkFn):IsValid() then
            hooked[pkFn] = true
            pcall(RegisterHook, pkFn, function(_, _, locP)
                if not safety.active() or replaying then return end
                local ok, l = pcall(function() return locP:get() end)
                if not (ok and l) then return end
                local payload = string.format("%.1f,%.1f,%.1f", l.X, l.Y, l.Z)
                if common.netMode() == "listen" then
                    if #net.guests() > 0 then net.toGuests("g.st.incpiano", payload) end
                elseif safety.guest() then
                    net.toHost("g.st.incpiano", payload)
                end
            end)
        end
    end

    -- 3. Matter Deconstructor (Part Shredder): T2 Throw-into-Hoop grab sync (BOTH ways) + dissolve rate & clean end sync
    local shThrowFn = SHRED_PATH .. ":setupTempMeshDisolve"
    if not hooked[shThrowFn] and live(firstLive("BP_Garage_PartShredder_C")) and StaticFindObject(shThrowFn):IsValid() then
        hooked[shThrowFn] = true
        pcall(RegisterHook, shThrowFn, function(self)
            if not safety.active() or replayingShredThrow then return end
            local sh = self:get()
            if not live(sh) then return end
            local ovA = sh.overlappedActor
            if not (live(ovA) and live(ovA.Instance)) then return end
            local spec = ids.spec(ovA.Instance)
            if not spec or spec == "" then return end
            local loc, rot = nil, nil
            pcall(function()
                local smc = ovA:GetComponentByClass(StaticFindObject("/Script/Engine.StaticMeshComponent"))
                if live(smc) then
                    loc = smc:K2_GetComponentLocation()
                    rot = smc:K2_GetComponentRotation()
                else
                    loc = ovA:K2_GetActorLocation()
                    rot = ovA:K2_GetActorRotation()
                end
            end)
            if not (loc and rot) then return end
            local payload = string.format("%s|%.1f|%.1f|%.1f|%.1f|%.1f|%.1f", spec, loc.X, loc.Y, loc.Z, rot.Pitch, rot.Yaw, rot.Roll)
            local stMod = package.loaded.stations
            if common.netMode() == "listen" then
                if #net.guests() == 0 then return end
                local srcPC = stMod and stMod.shredSourcePC or nil
                for _, g in ipairs(net.guests()) do
                    if not srcPC or g:GetAddress() ~= srcPC:GetAddress() then
                        pcall(net.toGuest, g, "g.st.shredthrow", payload)
                    end
                end
            elseif safety.guest() then
                if stMod and stMod.shredVisualOnly then return end
                -- Tell Host immediately (0 ms) so Host catches & levitates the part in lockstep; suppress duplicate g.st.shred!
                if stMod then stMod.suppressThrowUntil = os.clock() + 4.5 end
                net.toHost("g.st.shredthrow", payload)
            end
        end)
    end
    local shFn = SHRED_PATH .. ":ShredItem"
    if not hooked[shFn] and live(firstLive("BP_Garage_PartShredder_C")) and StaticFindObject(shFn):IsValid() then
        hooked[shFn] = true
        local shredSendAt = 0
        pcall(RegisterHook, shFn, function(self, instP)
            if not safety.active() or common.netMode() ~= "listen" or #net.guests() == 0 then return end
            local now = os.clock()
            if now - shredSendAt < 0.25 then return end -- batch multiple items in one OnTransactionEnd into one visual dissolve
            local ok, inst = pcall(function() return instP:get() end)
            if not (ok and live(inst) and live(inst.Archetype)) then return end
            shredSendAt = now
            local sh = self:get()
            local archPath = fpath(inst.Archetype)
            local stMod = package.loaded.stations
            local srcPC = stMod and stMod.shredSourcePC or nil
            -- Defer 100ms so OnTransactionEnd finishes computing NormalizedTime's exact playRate!
            common.defer(100, function()
                if not safety.active() or common.netMode() ~= "listen" then return end
                local rate = 0.25
                if live(sh) and live(sh.NormalizedTime) then
                    local okR, r = pcall(function() return sh.NormalizedTime:GetPlayRate() end)
                    if okR and type(r) == "number" and r > 0.02 and r < 5.0 then rate = r end
                end
                local payload = string.format("%s|%.4f", archPath, rate)
                for _, g in ipairs(net.guests()) do
                    if srcPC and g:GetAddress() == srcPC:GetAddress() then
                        -- Sync exact dissolve speed back to the Guest who initiated the shred!
                        pcall(net.toGuest, g, "g.st.shredrate", string.format("%.4f", rate))
                    else
                        pcall(net.toGuest, g, "g.st.shredfx", payload)
                    end
                end
            end)
        end)
    end
    -- Also clean up Guest's own shredder when Guest puts items in themselves (since stations.lua empties SmashedProducts)
    local shFin = SHRED_PATH .. ":NormalizedTime__FinishedFunc"
    if not hooked[shFin] and live(firstLive("BP_Garage_PartShredder_C")) and StaticFindObject(shFin):IsValid() then
        hooked[shFin] = true
        pcall(RegisterHook, shFin, function(self)
            if not safety.guest() then return end
            local sh = self:get()
            common.defer(300, function()
                if safety.guest() and live(sh) and sh.IsShredding then stopGuestShredder(sh) end
            end)
        end)
    end

    -- 4. Gas Pump Handle & Fueling hooks (both BP_Resource_GasPumpBase AND overridden BP_Garage_GasPump!)
    local pumpDedup = {}
    for _, pumpPath in ipairs({
        PUMP_PATH,
        "/Game/Gameplay/CarGarage/Stations/GasPump/BP_Garage_GasPump.BP_Garage_GasPump_C",
    }) do
        for _, spec in ipairs({
            { fn = "OnHandlePickedUp",       verb = "pick" },
            { fn = "OnHandleDropped",        verb = "drop" },
            { fn = "Return Handle",          verb = "ret" },
            { fn = "OnHandle Start Fueling", verb = "fuel1" },
            { fn = "OnHandle Stop Fueling",  verb = "fuel0" },
        }) do
            local full = pumpPath .. ":" .. spec.fn
            if not hooked[full] and StaticFindObject(full):IsValid() then
                hooked[full] = true
                pcall(RegisterHook, full, function(self)
                    if not safety.active() or replaying then return end
                    local p = self:get()
                    if not live(p) or isTransient(p) then return end
                    local dedupKey = p:GetAddress() .. "|" .. spec.verb
                    local now = os.clock()
                    if (pumpDedup[dedupKey] or 0) > now then return end
                    pumpDedup[dedupKey] = now + 0.08
                    local key = pumpKey(p)
                    local pid = localPlayerId()
                    if not key or pid < 0 then return end
                    local payload = string.format("%d|%s|%s", pid, spec.verb, key)
                    if common.netMode() == "listen" then
                        if #net.guests() > 0 then net.toGuests("g.pump.ev", payload) end
                    elseif safety.guest() then
                        net.toHost("g.pump.ev", payload)
                    end
                end)
            end
        end
    end

    -- 5. Other Garage Stations
    for _, spec in ipairs(SIMPLE_SPECS) do
        if live(firstLive(spec.cls)) then
            for _, fn in ipairs(spec.fns) do
                local full = spec.path .. ":" .. fn
                if not hooked[full] and StaticFindObject(full):IsValid() then
                    hooked[full] = true
                    local isFloat = spec.hasFloat and spec.hasFloat[fn]
                    pcall(RegisterHook, full, function(self, p1)
                        if not safety.active() or replaying then return end
                        if spec.hostOnly and common.netMode() ~= "listen" then return end
                        local argStr = ""
                        if isFloat and p1 then
                            local ok, v = pcall(function() return p1:get() end)
                            if ok and type(v) == "number" then argStr = string.format("%.2f", v) end
                        end
                        local payload = string.format("%s|%s|%s", spec.cls, fn, argStr)
                        if common.netMode() == "listen" then
                            if #net.guests() > 0 then net.toGuests("g.stfx", payload) end
                        elseif safety.guest() then
                            net.toHost("g.stfx", payload)
                        end
                    end)
                end
            end
        end
    end
    -- 6. Fabrication Station / Inventing Bench live print, door close, and screen hooks (Host authoritative)
    if live(firstLive("BP_Garage_InventingBench_C")) then
        local function hookBench(fnName, cb)
            local full = BENCH_PATH .. ":" .. fnName
            if not hooked[full] and StaticFindObject(full):IsValid() then
                hooked[full] = true
                pcall(RegisterHook, full, function(...)
                    if not safety.active() or replaying or common.netMode() ~= "listen" or #net.guests() == 0 then return end
                    cb(...)
                end)
            end
        end
        hookBench("Spawn Upgrade", function()
            net.toGuests("g.st.benchfx", "up")
            common.defer(2200, function() pcall(hostSyncBench, true) end)
        end)
        hookBench("SpawnRecipeNode", function()
            net.toGuests("g.st.benchfx", "bp")
            common.defer(1800, function() pcall(hostSyncBench, true) end)
        end)
        hookBench("OnDestroyed_Event_0", function()
            net.toGuests("g.st.benchfx", "close")
            common.defer(1500, function() pcall(hostSyncBench, true) end)
        end)
        hookBench("ActivateScreen", function()
            common.defer(80, function() pcall(hostSyncBench, true) end)
        end)
        hookBench("Deactivate Screen", function()
            common.defer(80, function() pcall(hostSyncBench, true) end)
        end)
    end

    -- 7. Fax Machine hooks (Host authoritative message + Guest opening a pending fax forwards to Host!)
    if live(firstLive("BP_Garage_Faxmachine_C")) then
        local function hookFax(fnName, cb)
            local full = FAX_PATH .. ":" .. fnName
            if not hooked[full] and StaticFindObject(full):IsValid() then
                hooked[full] = true
                pcall(RegisterHook, full, function(...)
                    if not safety.active() or replaying then return end
                    cb(...)
                end)
            end
        end
        hookFax("FaxReady", function()
            if common.netMode() == "listen" and #net.guests() > 0 then
                common.defer(60, function() pcall(hostSyncFax, true) end)
            end
        end)
        hookFax("NoFax", function()
            if common.netMode() == "listen" and #net.guests() > 0 then
                common.defer(60, function() pcall(hostSyncFax, true) end)
            end
        end)
        hookFax("BndEvt__Highlight_K2Node_ComponentBoundEvent_1_OnHighlightInteract__DelegateSignature", function()
            if common.netMode() == "listen" and #net.guests() > 0 then
                common.defer(260, function() pcall(hostSyncFax, true) end)
            elseif safety.guest() then
                net.toHost("g.st.faxopen", "1")
            end
        end)
    end
end

LoopInGameThreadWithDelay(1000, function()
    if not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    pcall(ensureHooks)
    if mode == "listen" and #net.guests() > 0 then
        pcall(hostSyncCharger, false)
        pcall(hostSyncIncubator, false)
        pcall(hostSyncBench, false)
        pcall(hostSyncFax, false)
        -- Detect when Host's Part Shredder finishes dispensing -> notify Guests to turn off beams/particles/audio cleanly!
        local sh = firstLive("BP_Garage_PartShredder_C")
        if live(sh) then
            local cur = sh.IsShredding == true
            if hostWasShredding and not cur then net.toGuests("g.st.shredend", "1") end
            hostWasShredding = cur
        end
    end
end)

return M
