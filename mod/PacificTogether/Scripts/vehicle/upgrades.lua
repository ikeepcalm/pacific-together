-- PT2 car upgrades: the host's ability parts play their effects (sound, particles, animation) on the guest's copy too (g.up.*).
--   capacity: batteries and tanks are car parts; car.lua's state message already installs them on the guest, so the guest's
--     aggregate capacity (dashboard battery bar, fuel gauge) follows. Nothing to do here, proven by scenario upgrades.
--   abilities (host -> guest): the physics run on the host. The part blueprints play their own sound and particles from
--     two kinds of calls, both seen on the host and replayed on the guest's matching part:
--       a  provider events (BP_AbilityProviderComponent:DoAbilityStarted/Ended): Boost, Juke, Power Grip, Spotlight. The guest
--          calls the same function on its provider with an ability object of the right class (a bare instance, never ticked).
--       f  the ability calls a function on the part directly (jump rack onJumpStart, shields and bubble OnAbilityStart/End,
--          anti-gravity OnStart/OnStop): the guest calls the same function on its part.
--   The Chrono Dilator is not replayed (safety.lua keeps its time dilation off).
--   guest: a press on the guest's own ability slot is dropped (abilities are the driver's).
-- Inert in single player: nothing runs without a listening host that has a guest, or a client.
local common = require("common")
local net = require("net")
local log = common.log

local M = {}
if os.getenv("PT_MUTATE") == "noupgrades" then
    log("PT|upgrades disabled (mutation noupgrades)")
    return M
end

local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function mode() return common.netMode() end
local function same(a, b) return valid(a) and valid(b) and a:GetFullName() == b:GetFullName() end
local function carCar()
    local ok, car = pcall(require, "car")
    return ok and type(car) == "table" and car.theCar and car.theCar(mode() == "listen") or nil
end

local ABIL = "/Game/Gameplay/Inventory/Items/Car/Abilities/"
local PROV = "/Game/Gameplay/Inventory/GenericItemProperties/Components/BP_AbilityProviderComponent.BP_AbilityProviderComponent_C:"
-- part classes whose effects come from provider events
local PROVIDER_PARTS = {
    BP_Attach_Util_Ability_Boost_Base_C = true, BP_Attach_Util_Ability_Juke_C = true, BP_Attach_Util_Ability_PowerGrip_C = true,
    BP_CarPart_Attach_SpotLight_01_C = true,
}
-- part functions the ability calls directly: asset, class, function
local DIRECT = {
    { ABIL .. "Abilities_Jump/BP_Attach_Util_Ability_Jump", "BP_Attach_Util_Ability_Jump_C", { "onJumpStart" } },
    { ABIL .. "Abilities_Shields/BP_Attach_Util_Ability_Shield_Base", "BP_Attach_Util_Ability_Shield_Base_C", { "OnAbilityStart", "OnAbilityEnd" } },
    { ABIL .. "Abilities_Shields/Bracer/BP_Attach_Util_Ability_Shield_Bracer", "BP_Attach_Util_Ability_Shield_Bracer_C", { "OnAbilityStart", "OnAbilityEnd" } },
    { ABIL .. "Abilities_Shields/Impact/BP_Attach_Util_Ability_Shield_Impact", "BP_Attach_Util_Ability_Shield_Impact_C", { "OnAbilityStart", "OnAbilityEnd" } },
    { ABIL .. "Abilities_BubbleShield_01/BP_Attach_Util_Ability_BubbleShield", "BP_Attach_Util_Ability_BubbleShield_C", { "OnAbilityStart", "OnAbilityEnd" } },
    { ABIL .. "Abilities_AntiGravity_01/BP_Attach_Util_Ability_AntiGravity", "BP_Attach_Util_Ability_AntiGravity_C", { "OnStart", "OnStop" } },
}
local SPOT = "/Game/Gameplay/Inventory/Items/Car/Lights/External/AimableSpotlight/BP_CarPart_Attach_SpotLight_01"

local function hosting() return mode() == "listen" and #net.guests() > 0 end

-- host: what the ability code does is sent ---------------------------------------------------------------------------------

local SCANNER_AB = "/Game/Gameplay/Inventory/Items/Car/Abilities/Abilities_ResourceScanner_01/AB_BPAbilityBaseTap_ResourceScanner.AB_BPAbilityBaseTap_ResourceScanner_C"
local SCANNER_RING = "/Game/Gameplay/Inventory/Items/Car/Abilities/Abilities_ResourceScanner_01/BP_Abilities_ResourceScanner_ScanningRing.BP_Abilities_ResourceScanner_ScanningRing_C"
local lastDriverPressPC, lastDriverPressAt = nil, 0

local recent = {}
local function sendOnce(kind, data)
    local t = os.clock()
    if recent[data] and t - recent[data] < 0.1 then return end -- the Impact shield calls its base class's function too
    recent[data] = t
    -- If this ability was just triggered locally by the driving Guest (who already ran it on their own car!),
    -- exclude them from VFX/scanner echo while still broadcasting to all other passengers!
    local skipAddr = (lastDriverPressPC and t - lastDriverPressAt < 0.8 and valid(lastDriverPressPC))
        and lastDriverPressPC:GetAddress() or nil
    if skipAddr then
        for _, g in ipairs(net.guests()) do
            if valid(g) and g:GetAddress() ~= skipAddr then net.toGuest(g, kind, data) end
        end
    else
        net.toGuests(kind, data)
    end
    log("PT|up sent %s %s", kind, data:gsub("\t", " "))
end

local function hookProvider(fn, flag)
    return pcall(RegisterHook, PROV .. fn, function(self)
        if not hosting() then return end
        local ok, err = pcall(function()
            local p = self:get()
            local own = p:GetOwner()
            local cls = valid(own) and own:GetClass():GetFName():ToString()
            if cls and PROVIDER_PARTS[cls] then sendOnce("g.up.a", cls .. "\t" .. flag) end
        end)
        if not ok then log("PT|error up provider hook %s", tostring(err)) end
    end, function() end)
end

local function hookDirect(asset, cls, fn)
    local name = asset:match("[^/]+$")
    return pcall(RegisterHook, asset .. "." .. name .. "_C:" .. fn, function(self)
        if not hosting() then return end
        local ok, err = pcall(function()
            local o = self:get()
            sendOnce("g.up.f", o:GetClass():GetFName():ToString() .. "\t" .. fn)
        end)
        if not ok then log("PT|error up direct hook %s", tostring(err)) end
    end, function() end)
end

local function hookScanner()
    return pcall(RegisterHook, SCANNER_AB .. ":OnActivated", function()
        if not hosting() then return end
        sendOnce("g.up.scan", "1")
    end)
end

local pending = nil
local function installHooks()
    if not pending then
        pending = { { "provider", "DoAbilityStarted", "1" }, { "provider", "DoAbilityEnded", "0" }, { "scanner", SCANNER_AB, "OnActivated" } }
        for _, d in ipairs(DIRECT) do for _, fn in ipairs(d[3]) do pending[#pending + 1] = { "direct", d[1], d[2], fn } end end
    end
    local left = {}
    for _, h in ipairs(pending) do
        -- only once the class is loaded: a RegisterHook on an unloaded part took ~240 ms and was retried every second while a
        -- guest was in, freezing both games every 1-2 s (local playtest 2026-10-22, PT|slow upgrades.lua)
        local cls = h[1] == "provider" and PROV:sub(1, -2)
            or (h[1] == "scanner" and h[2] or (h[2] .. "." .. h[2]:match("[^/]+$") .. "_C"))
        local ok = false
        if StaticFindObject(cls):IsValid() then
            if h[1] == "provider" then ok = hookProvider(h[2], h[3])
            elseif h[1] == "scanner" then ok = hookScanner()
            else ok = hookDirect(h[2], h[3], h[4]) end
        end
        if not ok then
            left[#left + 1] = h
            if not h.warned then h.warned = true; log("PT|up hook pending %s %s", tostring(h[2]), tostring(h[4])) end
        end
    end
    pending = left
    if #left == 0 and not M.hooked then M.hooked = true; log("PT|up hooks installed") end
end

-- guest: replay ---------------------------------------------------------------------------------------------------------

local function guestPart(cls)
    local car = carCar()
    if not car then return end
    for _, o in ipairs(FindAllOf(cls) or {}) do
        if valid(o) and same(o:GetAttachParentActor(), car) then return o end
    end
end

local abilities = {} -- provider address -> bare ability object of the part's ability class
local function abilityFor(p)
    local key = p:GetAddress()
    if valid(abilities[key]) then return abilities[key] end
    local t = { {}, {}, {}, {}, {}, {}, {}, {} }
    p:GetAbilityStatus(t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8])
    local c = t[1].MyAbility
    if not valid(c) then return end
    local a = StaticConstructObject(c, p)
    abilities[key] = a
    return a
end

net.on("g.up.a", function(_, data)
    if mode() ~= "client" then return end
    local cls, flag = data:match("^([^\t]+)\t(%d)$")
    local part = cls and guestPart(cls)
    if not part then log("PT|up no part %s", tostring(cls)); return end
    local ok, err = pcall(function()
        local p = part.BP_AbilityProviderComponent
        local a = abilityFor(p)
        if not a then error("no ability class") end
        if flag == "1" then p:DoAbilityStarted(a) else p:DoAbilityEnded(a) end
    end)
    log("PT|up replay %s %s %s", cls, flag, ok and "ok" or tostring(err))
end)

net.on("g.up.f", function(_, data)
    if mode() ~= "client" then return end
    local cls, fn = data:match("^([^\t]+)\t(.+)$")
    local part = cls and guestPart(cls)
    if not part then log("PT|up no part %s", tostring(cls)); return end
    local ok, err = pcall(function() part[fn](part) end)
    log("PT|up replay %s %s %s", cls, fn, ok and "ok" or tostring(err))
end)

-- Guest replays Resource Scanner sonar ring & 3D resource pings (exact mirror of AB_BPAbilityBaseTap_ResourceScanner:OnActivated!)
net.on("g.up.scan", function()
    if mode() ~= "client" then return end
    local car = carCar()
    if not valid(car) then return end
    local ok, err = pcall(function()
        local cls = StaticFindObject(SCANNER_RING)
        if not valid(cls) then pcall(LoadAsset, SCANNER_RING); cls = StaticFindObject(SCANNER_RING) end
        if not valid(cls) then error("missing scanning ring class") end
        local ueh = require("UEHelpers")
        local gs = ueh.GetGameplayStatics()
        local world = ueh.GetWorld()
        local xf = car:GetTransform()
        local a = gs:BeginDeferredActorSpawnFromClass(world, cls, xf, 0, nil)
        if valid(a) then gs:FinishSpawningActor(a, xf) end
    end)
    log("PT|up replay ResourceScanner %s", ok and "ok" or tostring(err))
end)

-- guest: sync 4-slot ability bar from host (g.up.slots) and forward seated ability presses to host (g.up.press)
local first = common.first
local function carMod()
    local ok, c = pcall(require, "car")
    return ok and type(c) == "table" and c or nil
end
local function getAbilityContainer(cm)
    if not valid(cm) then return nil end
    local ok, ac = pcall(function() return cm.AbilityContainer end)
    if ok and valid(ac) then return ac end
    local out = {}
    local ok2 = pcall(function() cm:GetAbilityContainer(out) end)
    if ok2 and valid(out.AbilityContainer) then return out.AbilityContainer end
    return nil
end

local function abilityClassPath(o)
    if not o then return nil end
    -- Try struct field .AbilityClass first in its own isolated pcall (indexing a missing field on a UObject throws in UE4SS!)
    local okField, fieldCls = pcall(function() return o.AbilityClass end)
    if okField and valid(fieldCls) then
        local okN, fn = pcall(function() return fieldCls:GetFullName() end)
        if okN and fn then return (fn:gsub("^%S+ ", "")) end
    end
    local okField2, fieldAb = pcall(function() return o.Ability end)
    if okField2 and valid(fieldAb) then o = fieldAb end
    if not valid(o) then return nil end
    local ok, cls = pcall(function()
        if o:IsA(StaticFindObject("/Script/CoreUObject.Class")) then return o end
        return o:GetClass()
    end)
    if not ok or not valid(cls) then return nil end
    return (cls:GetFullName():gsub("^%S+ ", ""))
end

-- Keep all dashboard screens (LimBox 4-slot ability screen, CarComputer CRT + HealthBar, StatusBox) powered & bound
-- even on clients and when nobody sits in the native driver seat (fixes MPC_Car DashOnOff=0, UMG_AbilityMain Hide, DoOnce & PartMats).
local screenState = {} -- actor address -> state table
local mpcCar, kmatLib, loggedCarScreens
RegisterLoadMapPreHook(function() screenState, mpcCar, loggedCarScreens = {}, nil, nil end)

local function eachArray(arr, fn)
    if not arr then return end
    if type(arr) == "table" then
        for i, elem in ipairs(arr) do
            local v = (type(elem) == "userdata" and elem.get) and elem:get() or elem
            fn(i, v)
        end
    elseif arr.ForEach then
        arr:ForEach(function(i, elem)
            local v = elem and elem.get and elem:get() or elem
            fn(i, v)
        end)
    end
end

local function wakeWidgetComp(comp, st, key, makeVisible)
    if not valid(comp) then return nil end
    local addr = comp:GetAddress()
    if st[key] ~= addr then
        if makeVisible then
            pcall(function() if not comp:IsVisible() then comp:SetVisibility(true, true) end end)
            pcall(function() if comp.bHiddenInGame then comp:SetHiddenInGame(false, true) end end)
        end
        -- UE4.27 ETickMode: 0 = Disabled, 1 = Enabled, 2 = Automatic!
        pcall(function() comp:SetTickMode(1) end)
        pcall(function() comp:SetComponentTickEnabled(true) end)
        pcall(function() comp:SetTickWhenOffscreen(true) end)
        pcall(function() comp.TickWhenOffscreen = true end)
        pcall(function() comp:SetManuallyRedraw(false) end)
        pcall(function() comp:RequestRedraw() end)
        st[key] = addr
    end
    local okRt, rt = pcall(function() return comp:GetRenderTarget() end)
    if okRt and valid(rt) then return rt end
    pcall(function() comp:RequestRedraw() end)
    return nil
end

local function calmElectricalHelper(eh)
    if not valid(eh) then return end
    pcall(function()
        if eh.CurrentAmbientImpactFeedback and eh.CurrentAmbientImpactFeedback > 0 then eh.CurrentAmbientImpactFeedback = 0 end
        if eh.CreepyFlickerDistanceAlpha and eh.CreepyFlickerDistanceAlpha > 0 then eh.CreepyFlickerDistanceAlpha = 0 end
    end)
end

local function powerCarMpc(car, force)
    pcall(function()
        if not valid(kmatLib) then kmatLib = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary") end
        if not (valid(mpcCar) and mpcCar:GetFName():ToString() == "MPC_Car") then
            mpcCar = StaticFindObject("/Game/Characters/PlayerCar/Art/MPC_Car.MPC_Car")
        end
        if valid(kmatLib) and valid(mpcCar) and valid(car) then
            -- Native CommandEnterCar never runs on clients, leaving MPC_Car DashOnOff=0 (which multiplies CRT & bars to black!).
            -- Only write when needed (or < 0.5) so we don't fight steady per-frame shader values or cause 1 Hz flicker.
            local cur = 0
            if not force then
                local okG, v = pcall(function() return kmatLib:GetScalarParameterValue(car, mpcCar, FName("DashOnOff")) end)
                cur = okG and tonumber(v) or 0
            end
            if force or cur < 0.5 then
                kmatLib:SetScalarParameterValue(car, mpcCar, FName("DashOnOff"), 1.0)
                kmatLib:SetScalarParameterValue(car, mpcCar, FName("LimBox"), 1.0)
                kmatLib:SetScalarParameterValue(car, mpcCar, FName("HealthBox"), 1.0)
                kmatLib:SetScalarParameterValue(car, mpcCar, FName("StatusBox"), 1.0)
            end
        end
    end)
end

local function wakeCarScreens(car, ac, slotsKey, cm)
    if not valid(car) then return end
    local isClient = mode() == "client"
    local carAddr = car:GetAddress()
    local carSt = screenState[carAddr]
    if not carSt then carSt = {}; screenState[carAddr] = carSt end
    if not carSt.mpcInit then
        pcall(function() car["Update Car MPC"](car) end)
        carSt.mpcInit = true
    end
    if isClient or (valid(cm) and cm.PlayerCarState == 0) then
        powerCarMpc(car, not carSt.powered)
        carSt.powered = true
    end
    if isClient then
        -- Client does not roll quirks: clear phantom screen flicker quirk on client FeedbackManager
        pcall(function()
            local fm = first("BP_FeedbackManager_C")
            if valid(fm) and fm.flickerAmt and fm.flickerAmt > 0 then fm.flickerAmt = 0 end
        end)
        -- Populate CarHealth & Battery once on initial screen wake (car.lua updates them whenever parts change)
        if valid(cm) and not carSt.aggInit then
            pcall(function() cm:UpdateAggregateHealth() end)
            pcall(function() cm:UpdateAggregateBattery() end)
            pcall(function() cm:UpdateAggregateFuel() end)
            carSt.aggInit = true
        end
    end
    local att = {}
    pcall(function() car:GetAttachedActors(att, true) end)
    local sawComp, sawLim, sawStat, sawRad = false, false, false, false
    local dbgComp, dbgLim, dbgStat = "", "", ""
    for _, e in ipairs(att) do
        pcall(function()
            local a = e:get()
            if not valid(a) then return end
            local addr = a:GetAddress()
            local st = screenState[addr]
            if not st then st = {}; screenState[addr] = st end
            local cname = a:GetClass():GetFName():ToString()
            if cname == "BP_PlayerCar_Computer_C" then
                sawComp = true
                if not st.tickOn then pcall(function() a:SetActorTickEnabled(true) end); st.tickOn = true end
                if isClient then calmElectricalHelper(a.AC_ElectricalHelper) end
                if not st.intensitySet then
                    pcall(function() if (a.screenIntensity or 0) < 0.99 then a.screenIntensity = 1.0 end end)
                    st.intensitySet = true
                end
                local pm = a.PartMats
                if (not pm or #pm == 0) and valid(a.MainMesh) and not st.initMats then
                    st.initMats = true
                    pcall(function() a:SetupPartMaterial(a.MainMesh) end)
                    pcall(function() a:K2_OnItemAttached(true) end)
                    pm = a.PartMats
                end
                local rtMain = wakeWidgetComp(a.Widget, st, "wMain", false)
                local rtBar = wakeWidgetComp(a.WidgetBar, st, "wBar", false)
                local pmAddr = (pm and #pm >= 1 and valid(pm[1])) and pm[1]:GetAddress() or 0
                -- Rebind ScreenMat ONLY when Widget RT becomes valid or SetupPartMaterial / paint replaced PartMats
                if rtMain then
                    local okSm, sm = pcall(function() return a.ScreenMat end)
                    if not (okSm and valid(sm)) or st.boundRt ~= rtMain:GetAddress() or st.pmAddr ~= pmAddr then
                        pcall(function() a:UpdateMaterialWithWidgetData() end)
                        pcall(function() if valid(a.ScreenMat) then a.ScreenMat:SetTextureParameterValue(FName("Texture"), rtMain) end end)
                        st.boundRt = rtMain:GetAddress()
                        st.pmAddr = pmAddr
                    end
                end
                -- Bind WidgetBar RT to PartMats[4] ONLY when rtBar or PartMats changes
                if rtBar and pm and #pm >= 4 and valid(pm[4]) and (st.boundBarRt ~= rtBar:GetAddress() or st.barPmAddr ~= pmAddr) then
                    pcall(function() pm[4]:SetTextureParameterValue(FName("Texture"), rtBar) end)
                    st.boundBarRt = rtBar:GetAddress()
                    st.barPmAddr = pmAddr
                end
                if not st.updatedParts then
                    pcall(function()
                        local w = a.Widget and a.Widget:GetUserWidgetObject()
                        if valid(w) then
                            w:UpdatePartStatus()
                            w:CheckOverallHealthStatus()
                            st.updatedParts = true
                        end
                    end)
                end
                dbgComp = string.format("pm=%d rt=%s bar=%s", pm and #pm or 0, tostring(rtMain ~= nil), tostring(rtBar ~= nil))
            elseif cname == "BP_CarPart_Internal_LimBox_C" then
                sawLim = true
                if not st.tickOn then pcall(function() a:SetActorTickEnabled(true) end); st.tickOn = true end
                if isClient then calmElectricalHelper(a.AC_FeedbackHelper_Electrical) end
                local pm = a.PartMats
                if (not pm or #pm == 0) and valid(a.MainMesh) and not st.initMats then
                    st.initMats = true
                    pcall(function() a:SetupPartMaterial(a.MainMesh) end)
                    pcall(function() a:K2_OnItemAttached(true) end)
                    pm = a.PartMats
                end
                local rtBat = wakeWidgetComp(a.BatteryWidget, st, "wBat", false)
                local pmAddr = (pm and #pm >= 1 and valid(pm[1])) and pm[1]:GetAddress() or 0
                if rtBat and pm and (st.boundBatRt ~= rtBat:GetAddress() or st.pmAddr ~= pmAddr) then
                    pcall(function()
                        for _, idx in ipairs({ 3, 14, 15 }) do -- UE4 0-based indices 2, 13, 14
                            if #pm >= idx and valid(pm[idx]) then pm[idx]:SetTextureParameterValue(FName("Texture"), rtBat) end
                        end
                        st.boundBatRt = rtBat:GetAddress()
                        st.pmAddr = pmAddr
                    end)
                end
                -- Keep headlight indicator LED synced on LimBox (PartMats[9], 0-based index 8)
                if valid(cm) and pm and #pm >= 9 and valid(pm[9]) and st.headlights ~= cm.CarLightsOn then
                    pcall(function() pm[9]:SetScalarParameterValue(FName("on"), cm.CarLightsOn and 1.0 or 0.0) end)
                    st.headlights = cm.CarLightsOn
                end
                local ic = a.BP_InteractCameraComponent
                if valid(ic) then
                    if not st.icInit or not valid(ic.ActiveWidget) then
                        pcall(function()
                            if not valid(ic.ActiveWidget) then ic:ActivateWidget() end
                            ic["Widget Tick Mode"] = 2
                            ic:SetComponentTickEnabled(true)
                            if valid(ic.ActiveWidgetRenderer) then ic.ActiveWidgetRenderer:RenderWidget(0.033) end
                            st.icInit = true
                        end)
                    end
                    -- UMG_AbilityMain hides itself on Construct when PlayerCarState ~= 1 (always 0 on clients!).
                    -- Call PlayerEnterCar() ONCE per widget instance (re-calling every 1 s replayed the Hide animation and caused 1 Hz blink!).
                    pcall(function()
                        local aw = ic.ActiveWidget
                        if valid(aw) then
                            local awAddr = aw:GetAddress()
                            if st.unhiddenAw ~= awAddr then
                                aw:PlayerEnterCar()
                                st.unhiddenAw = awAddr
                            end
                            if valid(ac) and st.boundSlots ~= slotsKey and valid(aw.UMG_AbilityActivator) then
                                aw.UMG_AbilityActivator.AbilityGrid:ClearChildren()
                                aw.UMG_AbilityActivator:SetAbilityContainer(ac)
                                st.boundSlots = slotsKey
                                st.activeMask = 0 -- force re-applying active slot highlight on rebuilt grid
                            end
                        end
                    end)
                    -- K2_OnItemAttached -> SetupPartMaterial wipes out MainMesh slot 1; SetupScreenMaterial restores MID_AbilityScreen
                    pcall(function()
                        local mid = a.MID_AbilityScreen
                        local curMat = valid(a.MainMesh) and a.MainMesh:GetMaterial(1) or nil
                        if not valid(mid) or not valid(curMat) or curMat:GetAddress() ~= mid:GetAddress() then
                            a:SetupScreenMaterial()
                            mid = a.MID_AbilityScreen
                            st.boundLimRt = nil
                        end
                        if valid(mid) then
                            local rtAb = ic:GetWidgetRenderTarget()
                            if valid(rtAb) and st.boundLimRt ~= rtAb:GetAddress() then
                                mid:SetTextureParameterValue(FName("SlateUI"), rtAb)
                                mid:SetScalarParameterValue(FName("OnOff"), 1.0)
                                mid:SetScalarParameterValue(FName("multAbility"), 1.0)
                                st.boundLimRt = rtAb:GetAddress()
                            end
                        end
                    end)
                end
                dbgLim = string.format("pm=%d bat=%s", pm and #pm or 0, tostring(rtBat ~= nil))
            elseif cname == "BP_Internal_Radbox_01_C" then
                sawRad = true
                if not st.tickOn then pcall(function() a:SetActorTickEnabled(true) end); st.tickOn = true end
                if isClient then calmElectricalHelper(a.AC_FeedbackHelper_Electrical) end
                pcall(function()
                    local mesh = a.SM_Gadget_RadiationMonitor_01
                    local mid = a.MID
                    local curMat = valid(mesh) and mesh:GetMaterial(1) or nil
                    if valid(mesh) and (not valid(mid) or not valid(curMat) or curMat:GetAddress() ~= mid:GetAddress()) then
                        local mat = StaticFindObject("/Game/Gameplay/Inventory/Items/Car/Internal/RadBox/M_Gadget_RadiatioMonitor_01_Detector.M_Gadget_RadiatioMonitor_01_Detector")
                        if valid(mat) then
                            mid = mesh:CreateDynamicMaterialInstance(1, mat, FName("None"))
                            if valid(mid) then a.MID = mid end
                        end
                        st.radColors = nil
                    end
                    if valid(a.MID) and not st.radColors then
                        pcall(function() a:InitializeMaterialColors() end)
                        pcall(function() a.MID:SetScalarParameterValue(FName("OnOff"), 1.0) end)
                        st.radColors = true
                    end
                end)
            elseif cname == "BP_CarPart_Internal_StatusBox_C" then
                sawStat = true
                if not st.tickOn then pcall(function() a:SetActorTickEnabled(true) end); st.tickOn = true end
                if isClient then calmElectricalHelper(a.AC_FeedbackHelper_Electrical) end
                local rtStat = wakeWidgetComp(a.Widget, st, "wStat", true)
                dbgStat = string.format("rt=%s", tostring(rtStat ~= nil))
            elseif cname == "BP_CarPart_Internal_Speedometer_C" or cname == "BP_PlayerCar_Compass_Simple_C" then
                if not st.tickOn then pcall(function() a:SetActorTickEnabled(true) end); st.tickOn = true end
                if isClient and cname == "BP_CarPart_Internal_Speedometer_C" then calmElectricalHelper(a.AC_ElectricalHelper) end
            elseif cname == "BP_Carpart_Internal_GobblerScreen_C" then
                pcall(function()
                    if not st.tickOn then a:SetActorTickEnabled(true); st.tickOn = true end
                    local ic = a.BP_InteractCameraComponent
                    if valid(ic) and (not st.icInit or not valid(ic.ActiveWidget)) then
                        if not valid(ic.ActiveWidget) then ic:ActivateWidget() end
                        ic["Widget Tick Mode"] = 2
                        ic:SetComponentTickEnabled(true)
                        if valid(ic.ActiveWidgetRenderer) then ic.ActiveWidgetRenderer:RenderWidget(0.033) end
                        st.icInit = true
                    end
                end)
            end
        end)
    end
    if sawComp and sawLim and loggedCarScreens ~= carAddr then
        loggedCarScreens = carAddr
        log("PT|up screens woke on %s: comp(%s) lim(%s) status(%s) rad=%s", mode(), dbgComp, dbgLim, dbgStat, tostring(sawRad))
    end
end

local function collectFromArray(arr, outList)
    eachArray(arr, function(_, a)
        local p = abilityClassPath(a)
        if p then outList[#outList + 1] = p end
    end)
end

local function readAbilitySlots(ac)
    local out = { "", "", "", "" }
    if not valid(ac) then return nil end
    local foundAny = false
    -- Primary: GetAbilitiesInSlot(slot) takes 1 int32 arg and returns TArray<UAbilityBase*> (Lua table in UE4SS!)
    for i = 0, 3 do
        local list = {}
        pcall(function()
            local ret = ac:GetAbilitiesInSlot(i)
            collectFromArray(ret, list)
        end)
        if #list == 0 then
            pcall(function()
                local o = {}
                ac:GetAbilitiesInSlot(i, o)
                for _, v in pairs(o) do collectFromArray(v, list) end
            end)
        end
        if #list > 0 then out[i + 1] = table.concat(list, ","); foundAny = true end
    end
    -- Fallback: GetAvailableAbilities() + GetAbilitySlotFromData(item, outSlot, outIndex) (exact 3-arg LimBox signature)
    if not foundAny then
        pcall(function()
            local bySlot = { {}, {}, {}, {} }
            local function scanAvailSlots(arr)
                eachArray(arr, function(_, entry)
                    local p = abilityClassPath(entry)
                    if p then
                        local oSlot, oIdx = {}, {}
                        local okS, assigned = pcall(function() return ac:GetAbilitySlotFromData(entry, oSlot, oIdx) end)
                        local sidx = okS and assigned and (oSlot.Slot or oSlot[1])
                        if type(sidx) == "number" and sidx >= 0 and sidx <= 3 then
                            bySlot[sidx + 1][#bySlot[sidx + 1] + 1] = p
                            foundAny = true
                        end
                    end
                end)
            end
            scanAvailSlots(ac:GetAvailableAbilities())
            if not foundAny then
                local o = {}
                ac:GetAvailableAbilities(o)
                for _, v in pairs(o) do scanAvailSlots(v) end
            end
            for i = 1, 4 do if #bySlot[i] > 0 then out[i] = table.concat(bySlot[i], ",") end end
        end)
    end
    return table.concat(out, "|")
end

local slotsSent, slotsHostAt, slotsWant, slotsApplied = nil, 0, nil, nil
RegisterLoadMapPreHook(function() slotsSent, slotsWant, slotsApplied = nil, nil, nil end)

local function syncAbilitySlotsHost()
    local cm = first("BP_CarManager_C")
    local ac = getAbilityContainer(cm)
    local car = carCar()
    if valid(car) then wakeCarScreens(car, ac, slotsSent, cm) end
    if not valid(ac) then return end
    local s = readAbilitySlots(ac)
    if not s then return end
    if s ~= slotsSent or os.clock() - slotsHostAt > 3 then
        if s ~= slotsSent then log("PT|up ability slots sent: %s", s) end
        net.toGuests("g.up.slots", s)
        slotsSent, slotsHostAt = s, os.clock()
    end
end

local function applyAbilitySlotsGuest()
    local cm = first("BP_CarManager_C")
    local ac = getAbilityContainer(cm)
    local car = carCar()
    if valid(car) then wakeCarScreens(car, ac, slotsApplied, cm) end
    if not valid(ac) then return end
    if not slotsWant or slotsWant == slotsApplied then return end
    local availByPath = {}
    local availCount = 0
    local function scanAvail(arr)
        eachArray(arr, function(_, entry)
            local p = abilityClassPath(entry)
            if p then availByPath[p] = entry; availCount = availCount + 1 end
        end)
    end
    pcall(function()
        local ret = ac:GetAvailableAbilities()
        scanAvail(ret)
        if availCount == 0 then
            local o = {}
            ac:GetAvailableAbilities(o)
            for _, v in pairs(o) do scanAvail(v) end
        end
    end)
    if availCount == 0 and slotsWant:find("[^|]") then return end -- wait until car parts install on guest
    local parts = {}
    for seg in (slotsWant .. "|"):gmatch("([^|]*)|") do parts[#parts + 1] = seg end
    local okAll = true
    for i = 1, 4 do
        local slotIdx = i - 1
        pcall(function() if ac.ClearAbilities then ac:ClearAbilities(slotIdx) end end)
        local seg = parts[i] or ""
        for clsPath in seg:gmatch("[^,]+") do
            local entry = availByPath[clsPath]
            if entry then
                pcall(function() ac:AddAbility(slotIdx, entry) end)
            else
                okAll = false
            end
        end
    end
    if okAll then
        slotsApplied = slotsWant
        if valid(car) then wakeCarScreens(car, ac, slotsApplied, cm) end
        log("PT|up guest ability slots applied (%d avail): %s", availCount, slotsWant)
    end
end

net.on("g.up.slots", function(_, data)
    if mode() ~= "client" then return end
    if data ~= slotsWant then slotsWant = data; slotsApplied = nil end
end)

-- Mirror active ability highlight (4-bit mask) on LimBox UMG_AbilitySlot from host -> guest
local actSent, actWant = nil, 0
RegisterLoadMapPreHook(function() actSent, actWant = nil, 0 end)
net.on("g.up.act", function(_, data)
    if mode() ~= "client" then return end
    local v = tonumber(data)
    if v and v >= 0 and v <= 15 then actWant = v end
end)
local function applyActiveSlotsGuest()
    local car = carCar()
    if not valid(car) then return end
    local att = {}
    pcall(function() car:GetAttachedActors(att, true) end)
    for _, e in ipairs(att) do
        pcall(function()
            local a = e:get()
            if not (valid(a) and a:GetClass():GetFName():ToString() == "BP_CarPart_Internal_LimBox_C") then return end
            local addr = a:GetAddress()
            local st = screenState[addr]
            if not st then st = {}; screenState[addr] = st end
            local prev = st.activeMask or 0
            if prev == actWant then return end
            local ic = a.BP_InteractCameraComponent
            local aw = valid(ic) and ic.ActiveWidget or nil
            local act = valid(aw) and aw.UMG_AbilityActivator or nil
            local grid = valid(act) and act.AbilityGrid or nil
            if not valid(grid) then return end
            for s = 0, 3 do
                local wasOn = ((prev >> s) & 1) == 1
                local isOn = ((actWant >> s) & 1) == 1
                if wasOn ~= isOn then
                    local slotW = grid:GetChildAt(s)
                    if valid(slotW) then
                        local ab = slotW.Ability
                        if isOn then
                            if valid(ab) then pcall(function() slotW:OnAbilityActivated(ab) end) end
                            pcall(function() if valid(slotW.TintBorder) then slotW.TintBorder:SetVisibility(2) end end)
                        else
                            if valid(ab) then pcall(function() slotW:OnAbilityDeactivated(ab) end) end
                            pcall(function() if valid(slotW.TintBorder) then slotW.TintBorder:SetVisibility(0) end end)
                        end
                    end
                end
            end
            st.activeMask = actWant
        end)
    end
end
LoopInGameThreadWithDelay(100, function()
    local m = mode()
    if m == "listen" and #net.guests() > 0 then
        pcall(function()
            local ac = getAbilityContainer(first("BP_CarManager_C"))
            if not valid(ac) then return end
            local mask = 0
            for s = 0, 3 do
                local active = false
                eachArray(ac:GetAbilitiesInSlot(s), function(_, ab)
                    if not active and valid(ab) then
                        local okA, on = pcall(function() return ab:IsActive() end)
                        if okA and on then active = true end
                    end
                end)
                if active then mask = mask | (1 << s) end
            end
            if mask ~= actSent then
                actSent = mask
                net.toGuests("g.up.act", tostring(mask))
            end
        end)
    elseif m == "client" then
        pcall(applyActiveSlotsGuest)
    end
end)

-- Host executes ability slot press/release forwarded by a seated guest
net.on("g.up.press", function(pc, data)
    if mode() ~= "listen" then return end
    local slotStr, stateStr, localRan = data:match("^(%d+)|([01])|?([01]?)$")
    local slot = tonumber(slotStr)
    if not slot or slot < 0 or slot > 3 then return end
    local car = carCar()
    local pawn = valid(pc) and pc.Pawn
    if not (car and valid(pawn) and same(pawn:GetAttachParentActor(), car)) then return end
    local cm = first("BP_CarManager_C")
    local ac = getAbilityContainer(cm)
    if not valid(ac) then return end
    local down = stateStr == "1"
    if localRan == "1" then
        lastDriverPressPC, lastDriverPressAt = pc, os.clock()
    end
    pcall(function() ac:SetAbilityPressed(slot, down) end)
    log("PT|up host applied guest ability slot=%d down=%s driverLocal=%s", slot, tostring(down), tostring(localRan == "1"))
end)

-- Guest: when driving (CarSync v3 owner / driver seat), run abilities NATIVELY on Guest's car so Shift Boost,
-- Jump Jacks, Juke, Power Grip, Anti-Gravity, Shields & Resource Scanner apply real 0 ms physics + radar pings,
-- AND forward g.up.press to Host for shared battery drain, damage immunity, and partner VFX!
-- When riding passenger (not driving), suppress local execution and forward to Host.
local dropHooked = false
local function hookDrop()
    if dropHooked then return end
    local ok = pcall(RegisterHook, "/Script/PenDriverPro.AbilityContainer:SetAbilityPressed", function(_, slot, pressed)
        if mode() ~= "client" then return end
        local wasDown = pressed:get()
        local s = slot:get()
        local c = carMod()
        local isDriver = c and ((c.ga and c.ga.mine) or (c.driverConfirmed and c.driverConfirmed())) or false
        if not isDriver then
            if wasDown then pressed:set(false) end
        end
        if c and c.isRiding and c.isRiding() then
            net.toHost("g.up.press", string.format("%d|%d|%d", s, wasDown and 1 or 0, isDriver and 1 or 0))
        elseif wasDown then
            log("PT|up guest ability press %d dropped (not seated)", s)
        end
    end)
    dropHooked = ok
end

local lastTry = -math.huge
LoopInGameThreadWithDelay(1000, function()
    local m = mode()
    local ok, err = pcall(function()
        -- a missing part class costs ~60 ms to look up even unhooked: the ones still pending are retried every 30 s
        if m == "listen" and #net.guests() > 0 then
            if not pending or (#pending > 0 and os.clock() - lastTry > 30) then
                lastTry = os.clock()
                installHooks()
            end
            syncAbilitySlotsHost()
        elseif m == "client" then
            hookDrop()
            applyAbilitySlotsGuest()
        end
    end)
    if not ok then log("PT|error up tick %s", tostring(err)) end
end)

-- car quirks ------------------------------------------------------------------------------------------------------------
-- Quirks are status effects on the host's car parts; their behaviours work the car manager (doors, lights, horn, wipers, radio,
-- engine, gearbox, dome light), and car.lua carries all of those states to the guest. The guest's own game must not roll quirks
-- of its own: its quirk effects are removed.
-- The quirk effects stations.lua mirrored from the host's list stay (the cure UI needs them); the guest's own rolls and every
-- SE_FAF_DoQuirkBehavior (what runs a behaviour) are removed.
local QUIRK_EFFECTS = { "SE_Quirk_MixAndMatch_C", "SE_FAF_DoQuirkBehavior_C" }
local function guestQuirkSweep()
    local sm = first("BP_StatusEffectManager_C")
    if not sm then return end
    local okS, stations = pcall(require, "stations")
    for _, class in ipairs(QUIRK_EFFECTS) do
        for _, e in ipairs(FindAllOf(class) or {}) do
            if valid(e) and not e:GetFullName():find("Default__", 1, true) and not e:GetFullName():find("_DIRECTOR_", 1, true)
                and not (class == "SE_Quirk_MixAndMatch_C" and okS and stations.mirrored and stations.mirrored(e)) then
                local name = e:GetFullName():sub(-70)
                pcall(function() sm:RemoveStatusEffect(e) end)
                log("PT|up guest quirk removed %s", name)
            end
        end
    end
end
LoopInGameThreadWithDelay(2000, function()
    if mode() ~= "client" then return end
    local ok, err = pcall(guestQuirkSweep)
    if not ok then log("PT|error up quirk sweep %s", tostring(err)) end
end)
return M
