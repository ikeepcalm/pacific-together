-- PacificTogether.pak runs the local seat, door timelines, view and dashboard. The host
-- arbitrates seats, mirrors remote bodies and owns the shared vehicle state.
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local log = common.log
local ov = require("overlay")

local M = {}
-- PlayerCarState as the HOST's own state: 0 while we hold it at 1 for a guest driver (M.lift, see the junction lift below)
M.lift = false
local hostRiding = false
function M.hs(cm) return (M.lift or hostRiding) and 0 or cm.PlayerCarState end
-- guestauth.lua's state (this chunk is at Lua's 200-locals limit): mine = the guest simulates the car it drives; host = the
-- host's car follows that guest's stream
M.ga = { mine = false, host = false }
function M.physicalProxyActive() return false end
if os.getenv("PT_MUTATE") == "nocarsync" then
    log("PT|car disabled (mutation nocarsync)")
    return M
end

local NONE = FName("None")
local PREFIX = "/Game/Gameplay/Inventory/Items/"
local COMP = "/Game/Gameplay/Inventory/GenericItemProperties/Components/"
local SPOTS = { D = { X = 46.2, Y = -45.8, Z = -12.3 }, P = { X = 46.2, Y = 45.8, Z = -12.3 }, R = { X = -45, Y = -43, Z = -12.3 } }

-- helpers -------------------------------------------------------------------------------------------------------------

local function valid(o) return o ~= nil and type(o) ~= "boolean" and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function fname(o) return valid(o) and o:GetFullName() or "none" end
local function same(a, b) return valid(a) and valid(b) and a:GetFullName() == b:GetFullName() end
local function world() return UEHelpers.GetWorld() end
local function inWorld(o) return valid(o) and valid(o:GetWorld()) and same(o:GetWorld(), world()) end
local function now()
    local s, p = {}, {}
    UEHelpers.GetGameplayStatics():GetAccurateRealTime(s, p)
    return s.Seconds + p.PartialSeconds
end
local function vec(x, y, z) return { X = x, Y = y, Z = z } end
local function dist(a, b) return math.sqrt((a.X - b.X) ^ 2 + (a.Y - b.Y) ^ 2 + (a.Z - b.Z) ^ 2) end
local function kml() return StaticFindObject("/Script/Engine.Default__KismetMathLibrary") end
local function toLocal(car, p) return kml():InverseTransformLocation(car:GetTransform(), p) end
local function toWorld(car, p) return kml():TransformLocation(car:GetTransform(), p) end
local first = common.first
local function localPC()
    local c = UEHelpers.GetPlayerController() -- cached (common.lua): this ran FindAllOf per frame, 1.2 s a minute (playtest 2026-10-31)
    if inWorld(c) and c:IsLocalController() then return c end
    for _, pc in ipairs(FindAllOf("PlayerController") or {}) do
        if inWorld(pc) and pc:IsLocalController() then return pc end
    end
end

-- a destroyed car stays IsValid until GC and then sits at exactly 0,0,0 (X7)
local function gone(c)
    if not valid(c) or not valid(c.RootComponent) then return true end
    local p = c:K2_GetActorLocation()
    return p.X == 0 and p.Y == 0 and p.Z == 0
end
-- read several times per tick by several modules (665 lookups a minute on a guest, PT|perf 2026-10-22): reused for 100 ms,
-- each car is still checked on every call. 100 ms was still ~550 lookups a minute (rendered host 2026-11-12): 500 ms, sooner
-- when no live car is in the list (a car that just arrived)
local carList, carAt = {}, -1
RegisterLoadMapPreHook(function() carList, carAt = {}, -1 end)
local function cars()
    for pass = 1, 2 do
        if os.clock() - carAt > (pass == 1 and 0.5 or 0.1) then carList, carAt = FindAllOf("BP_PlayerCarNew_C") or {}, os.clock() end
        local r = {}
        for _, c in ipairs(carList) do
            if inWorld(c) and not gone(c) then r[#r + 1] = c end
        end
        if #r > 0 or pass == 2 then return r end
    end
end
-- the host's car: on the host its only car; on the guest the replicated one (Role 3 = the guest's own copy)
local function theCar(isHost)
    for _, c in ipairs(cars()) do
        if isHost or c.Role ~= 3 then return c end
    end
end
local function localCopies()
    local r = {}
    for _, c in ipairs(cars()) do if c.Role == 3 then r[#r + 1] = c end end
    return r
end
local function carManager() return first("BP_CarManager_C") end

-- the car's equipped container: one slot per car slot tag, one ItemInstance per installed part
local function equipped()
    local im = first("BP_InventoryManager_C")
    if not im then return end
    local box = {}
    im:GetCarEquippedContainer(box)
    local c = box.Inventory_CarEquipped
    return valid(c) and c or nil
end
local function itemOf(slot)
    local it
    slot.Items:ForEach(function(_, e) it = e:get() end)
    return valid(it) and it or nil
end
local function slotName(slot) return (slot.SlotName:ToString():gsub("^Car%.Equip%.", "")) end
local function archPath(it)
    local p = it.Archetype:GetFullName():match("^%S+ ([^%.]+)")
    return p and (p:sub(1, #PREFIX) == PREFIX and p:sub(#PREFIX + 1) or p) or "?"
end
local function archObject(p)
    if p:sub(1, 1) ~= "/" then p = PREFIX .. p end
    M.archCache = M.archCache or {}
    local cached = M.archCache[p]
    if valid(cached) then return cached end
    local full = p .. "." .. p:match("([^/]+)$")
    local o = StaticFindObject(full)
    if not valid(o) then o = LoadAsset(full) end
    if valid(o) then M.archCache[p] = o; return o end
    return nil
end
local function manifestation(cm, name)
    local r, r2 = {}, {}
    cm:GetItemManifestationEquippedInSlot({ TagName = FName("Car.Equip." .. name) }, r, r2)
    local m = r.Manifestation
    return valid(m) and m or nil
end

-- property components of a part (health, fuel, battery), cached per manifestation
local classes, compCache = nil, {}
RegisterLoadMapPreHook(function() classes, compCache, M.archCache, M.lastPartsSig, M.lastPartsCar, M.lastPartsMap, M.lastPartsAt = nil, {}, {}, nil, nil, nil, nil end)
local function propComps(m)
    classes = classes or {
        h = StaticFindObject(COMP .. "BP_HealthComponent.BP_HealthComponent_C"),
        f = StaticFindObject(COMP .. "BP_FuelableComponent.BP_FuelableComponent_C"),
        b = StaticFindObject(COMP .. "BP_BatteryComponent.BP_BatteryComponent_C"),
    }
    local key = m:GetAddress()
    local c = compCache[key]
    if c and common.resolve(c.lease) then
        local live = true
        for _, lease in pairs(c.components) do if not common.resolve(lease) then live = false; break end end
        if live then return c end
    end
    c = { owner = m:GetFullName(), lease = common.lease(m), components = {} }
    for k, cls in pairs(classes) do
        for _, x in ipairs(m:K2_GetComponentsByClass(cls)) do
            local comp = x:get()
            -- the gas cap and the charge port pass fuel and charge through; the tanks and batteries own it
            local n = comp:GetClass():GetFName():ToString()
            if not n:find("GasCap", 1, true) and not n:find("ChargePort", 1, true) then c[k], c.components[k] = comp, common.lease(comp); break end
        end
    end
    compCache[key] = c
    return c
end
local function readPart(c)
    local h, f, b
    if c.h and valid(c.h) then
        local t = { {}, {}, {}, {}, {}, {}, {}, {} }
        c.h:GetHealth(t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8])
        h = t[1].Health
    end
    if c.f and valid(c.f) then
        local t = { {}, {}, {}, {}, {}, {}, {} }
        c.f:GetFuelStatus(t[1], t[2], t[3], t[4], t[5], t[6], t[7])
        f = t[1].Fuel
    end
    if c.b and valid(c.b) then
        local t = { {}, {}, {}, {}, {} }
        c.b:GetBatteryStatus(t[1], t[2], t[3], t[4], t[5])
        b = t[1].BATTERY
    end
    return h, f, b
end
local VD_BURN = "Burn_2_859FDB90451C36BA2BE1468D46D216D4"
local VD_IMP  = "Impact_4_B885BEAA4EC53C0160CA52B674EFDAE2"
local VD_RAD  = "Radiation_6_C36787CB450DBA31C89F229816150CE4"
local function readVisDmg(hc)
    if not valid(hc) then return nil end
    local ok, out = pcall(function()
        local t = {}
        hc:GetVisualDamageValues(t)
        return t.VisDamage
    end)
    if not (ok and out) then return nil end
    local b, i, r = tonumber(out[VD_BURN]) or 0, tonumber(out[VD_IMP]) or 0, tonumber(out[VD_RAD]) or 0
    return b, i, r
end
local function writeVisDmg(hc, b, i, r)
    if not valid(hc) then return false end
    local cb, ci, cr = readVisDmg(hc)
    if cb and math.abs(cb - b) <= 0.01 and math.abs(ci - i) <= 0.01 and math.abs(cr - r) <= 0.01 then return false end
    local ok = pcall(function()
        hc:SetVisualDamageValues({ [VD_BURN] = b, [VD_IMP] = i, [VD_RAD] = r })
        hc:UpdateDamageVisuals()
    end)
    return ok
end
local function parseVisDmg(s)
    if not s or s == "" or s == "-" then return 0, 0, 0 end
    local b, i, r = s:match("^([%d%.%-]+),([%d%.%-]+),([%d%.%-]+)$")
    if not b then return 0, 0, 0 end
    return tonumber(b) or 0, tonumber(i) or 0, tonumber(r) or 0
end
local function num(v) return v and string.format("%.1f", v) or "-" end

function M.readInstProps(it)
    if not valid(it) then return nil, nil, nil end
    local ok, s = pcall(require("ids").spec, it)
    if not (ok and type(s) == "string") then return nil, nil, nil end
    return tonumber(s:match(":h(-?[%d%.e+-]+)")), tonumber(s:match(":f(-?[%d%.e+-]+)")), tonumber(s:match(":b(-?[%d%.e+-]+)"))
end

function M.writeInstProps(it, h, f, b)
    if not valid(it) or (h == nil and f == nil and b == nil) then return end
    pcall(function()
        local ids = require("ids")
        local s = ids.path(it.Archetype)
        if h ~= nil then s = s .. string.format(":h%.5g", h) end
        if f ~= nil then s = s .. string.format(":f%.5g", f) end
        if b ~= nil then s = s .. string.format(":b%.5g", b) end
        ids.setProps(it, s)
    end)
end

-- Passenger seat, ARC, and map screen are baked natively in PacificTogether.pak.

-- doors and the rear hatch (BP_CarPart_Door_Base on SLOT_*Door / Slot_Trunk): slot name -> part
-- Opening only unlatches one; its mesh then swings on physics. The guest's copy stayed shut (no physics there), and the
-- host's door-state sync closed the guest's own opening 1-2 s later (hand playtest 2026-10-23).
local DOOR = "BP_CarPart_Door_Base_C"
local HOOD = "BP_Panel_Base_C"
local function doorParts(car)
    local r, list = {}, {}
    pcall(function() car:GetAttachedActors(list, true) end)
    for _, e in ipairs(list) do
        local a = e:get()
        if valid(a) and (a:GetClass():GetFName():ToString() == DOOR or a:GetClass():GetFName():ToString() == HOOD) then
            local ok, slot = pcall(function() return a.RootComponent.AttachParent:GetFName():ToString() end)
            if ok and (a:GetClass():GetFName():ToString() == DOOR or slot == "SLOT_Hood") then r[slot] = a end
        end
    end
    return r
end
local doorHold = 0 -- guest: until then its own door move (sent to the host) is not overridden

local doorHeld -- guest: the host's last state during the hold, applied when it ends (else a shut showed only 3 s later)
local doorRest, doorSwung = {}, {} -- guest: part address -> the mesh's shut pose on its part; parts we posed open
M.dw = { ret = {}, last = {} } -- guest: ret = part address -> a door tweening back to its shut pose; sound() below
-- guest: the game's own door sounds, played on the door's audio component (the host's physics play them on its side only)
function M.dw.sound(part, slot, opened)
    if os.getenv("PT_MUTATE") == "nodoorvisual" then return end
    local k = tostring(slot) .. tostring(opened)
    if os.clock() - (M.dw.last[k] or -9) < 1.5 then return end -- a pose reset that repeats must not repeat the thud
    M.dw.last[k] = os.clock()
    local ok, err = pcall(function()
        -- no LoadAsset: loading a Wwise event here crashed the client (0x18); the trunk events are not always in memory, the side ones are
        local ev, n
        for _, kind in ipairs((slot:find("Trunk", 1, true) or slot == "SLOT_Hood") and { "trunk", "side" } or { "side" }) do
            n = "sfx_car_door_" .. kind .. (opened and "_opened_fully" or "_close_start")
            ev = StaticFindObject("/Game/WwiseAudio/Events/Vehicle/veh_incidentals/" .. n .. "." .. n)
            if valid(ev) then break end
        end
        local lib = StaticFindObject("/Game/Sound/Blueprints/BPFL_AudioFunctions.Default__BPFL_AudioFunctions_C")
        log("PT|car door sound %s ev=%s lib=%s", n, tostring(valid(ev)), tostring(valid(lib)))
        local at = valid(part.MainMesh) and part.MainMesh or part.RootComponent -- a hood panel has no MainMesh: a nil attach point crashed the client
        if valid(ev) and valid(lib) and valid(at) then lib:SpawnAndAttachOneShotAkComponent(at, ev, part, {}, {}) end
    end)
    if not ok then log("PT|error car door sound %s", tostring(err)) end
end

-- host -------------------------------------------------------------------------------------------------------------------

-- the car's door parts, kept 2 s (the 50 ms swing loop and every 250 ms sample walked its attached actors)
local doorCache, doorCacheAt, doorCacheCar = {}, -10, nil
local function doorsOf(car)
    local addr = car:GetAddress()
    local ok = doorCacheCar == addr and os.clock() - doorCacheAt < 2
    if ok then for _, d in pairs(doorCache) do if not valid(d) then ok = false; break end end end
    if not ok then doorCache, doorCacheAt, doorCacheCar = doorParts(car), os.clock(), addr end
    return doorCache
end
-- host: the parts lines of the last sample (see sample); the list of doors shut or open last time starts the swing watcher
local partLines, partCount, partsAt, partsCar = {}, 0, -1, nil
local swingUntil, lastDoorBits = 0, nil
local function swingFor(s) swingUntil = os.clock() + (s or 6) end
RegisterLoadMapPreHook(function() doorCache, doorCacheCar, partsAt, partsCar = {}, nil, -1, nil end)
-- a guest's part work (heal, damage, swap, fuel ...) is applied on the host first: a cached line would send the old state back
-- for up to 1 s and the guest's repair flickered away (guestparts "door stays repaired" broke)
net.tap = function(kind) if kind:find("^g%.parts%.") or kind:find("^g%.act%.") or kind:find("^g%.swap%.") then partsAt = -1 end end

-- the car's per-slot interaction actors (BP_CarPart_Interactive_C), slot scene name -> actor, kept 5 s
local interCache, interAt, interCar = {}, -10, nil
local function interactives(car)
    if interCar == car:GetAddress() and os.clock() - interAt < 5 then return interCache end
    interCache, interAt, interCar = {}, os.clock(), car:GetAddress()
    for _, a in ipairs(FindAllOf("BP_CarPart_Interactive_C") or {}) do
        pcall(function()
            if not same(a:GetAttachParentActor(), car) then return end
            local s = {}; a:GetSlotComponent(s)
            if valid(s.SlotSceneComponent) and valid(a.Box) then interCache[s.SlotSceneComponent:GetFName():ToString()] = a end
        end)
    end
    return interCache
end
RegisterLoadMapPreHook(function() interCache, interCar = {}, nil end)

local function sample(car, cm)
    local cont = equipped()
    if not cont then return end
    local ign = cm.CarIgnitionState
    local doors = 0
    for d = 0, 5 do
        local o = {}
        cm:GetDoorState(d, o)
        if o.Open then doors = doors | (1 << d) end
    end
    if doors ~= lastDoorBits then lastDoorBits = doors; swingFor() end
    local hb = false
    pcall(function() hb = car.VehicleController:GetParkingBrakeActive() end)
    local tl = M.getTopLight(cm)
    local wip = cm.WiperBladesOnOff and 1 or 0
    local lines = { string.format("H\t%d\t%d\t%d\t%d\t%d\t%d\t%d", ign, cm.MyCarGearBox, cm.CarLightsOn and 1 or 0, hb and 1 or 0, doors, tl and 1 or 0, wip) }
    lines[#lines + 1] = "C\t" .. car:GetFName():ToString()
    -- the part lines (about 30 slots, ~100 UE calls) are rebuilt at 0.5 Hz when idle, or at once after UpdatedCarEquip / health / status effect change;
    -- the H and R lines stay at the tick's rate (fuel/battery drift slowly)
    if partsAt < 0 or os.clock() - partsAt > 2 or partsCar ~= car:GetAddress() then
        local n = 0
        local pl = {}
        local sm = first("BP_StatusEffectManager_C")
        cont.Slots:ForEach(function(_, e)
            local slot = e:get()
            local it = itemOf(slot)
            if it then
                local name = slotName(slot)
                local h, f, b, vdStr
                local m = manifestation(cm, name)
                if m then
                    local comps = propComps(m)
                    h, f, b = readPart(comps)
                    if comps and valid(comps.h) then
                        local vb, vi, vr = readVisDmg(comps.h)
                        if vb and (vb > 0.005 or vi > 0.005 or vr > 0.005) then
                            vdStr = string.format("%.2f,%.2f,%.2f", vb, vi, vr)
                        end
                    end
                end
                if h == nil or f == nil or b == nil then
                    local ih, ifl, ib = M.readInstProps(it)
                    if h == nil then h = ih end
                    if f == nil then f = ifl end
                    if b == nil then b = ib end
                end
                local seStr = ""
                if valid(sm) then
                    local okSe, list = pcall(function() return sm:GetStatusEffects(it) end)
                    if okSe and list and #list > 0 then
                        local clsList = {}
                        for i = 1, #list do
                            local ef = list[i]:get()
                            if valid(ef) then
                                local cp = ef:GetClass():GetFullName():gsub("^%S+ ", "")
                                if not cp:find("/Quirks/", 1, true) then clsList[#clsList + 1] = cp end
                            end
                        end
                        if #clsList > 0 then
                            table.sort(clsList)
                            seStr = table.concat(clsList, ",")
                        end
                    end
                end
                n = n + 1
                pl[#pl + 1] = string.format("P\t%s\t%s\t%s\t%s\t%s\t%s\t%s", name, archPath(it), num(h), num(f), num(b), seStr, vdStr or "-")
            end
        end)
        -- B: the slot boxes the host's game switched on. A rack attachment the host installed in the garage stayed without one
        -- on the guest (no outline, live 2026-11-09; the guest's game does not switch it on, also after a re-install)
        local on = {}
        for slot, a in pairs(interactives(car)) do
            pcall(function() local c = a.Box:GetCollisionEnabled(); if c ~= 0 then on[#on + 1] = slot .. "=" .. c end end)
        end
        table.sort(on)
        pl[#pl + 1] = "B\t" .. table.concat(on, ",")
        partLines, partCount, partsAt, partsCar = pl, n, os.clock(), car:GetAddress()
    end
    for _, l in ipairs(partLines) do lines[#lines + 1] = l end
    local n = partCount
    -- an open door's mesh simulates physics, which detaches it (its "relative" transform is then the world's): its pose
    -- goes in the car's own space. When every guest supports door-motion, car_doors.lua already streams 60 FPS door poses,
    -- so emit a constant presence marker to avoid resending the full 6 KB g.car.s state twice a second while a door sways.
    local allDoorMotion = true
    for _, g in ipairs(net.guests()) do
        if not net.peerSupports(g, "door-motion") then allDoorMotion = false; break end
    end
    local ct = not allDoorMotion and car:GetTransform() or nil
    for slot, d in pairs(doorsOf(car)) do
        pcall(function()
            local m = d.MainMesh
            if not m:IsSimulatingPhysics(FName("None")) then return end
            if allDoorMotion then
                lines[#lines + 1] = "R\t" .. slot .. "\t0\t0\t0\t0\t0\t0"
            else
                local l = kml():InverseTransformLocation(ct, m:K2_GetComponentLocation())
                local r = kml():InverseTransformRotation(ct, m:K2_GetComponentRotation())
                lines[#lines + 1] = string.format("R\t%s\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f", slot, l.X, l.Y, l.Z, r.Pitch, r.Yaw, r.Roll)
            end
        end)
    end
    lines[#lines + 1] = "E\t" .. n
    return table.concat(lines, "\n")
end

-- host hooks (listen only): a door verb or knock starts the swing watcher, a changed car loadout rebuilds the part lines.
-- Each keeps its slow timer fallback (the 2 s swing pass, the 1 s part lines); first fires are logged as PT|probe.
local DOORBP = "/Game/Gameplay/Inventory/Items/Car/Doors/BP_CarPart_Door_Base.BP_CarPart_Door_Base_C:"
local HOODBP = "/Game/Gameplay/Inventory/Items/Car/Panels/BP_Panel_Base.BP_Panel_Base_C:"
local hostHooked, probeN = false, {}
local healthDirty=false
local probeOk, probeLogged = {}, {} -- hook name -> registered; -> failure logged once
local function probe(name, fn)
    if probeOk[name] then return true end
    local ok, err = pcall(RegisterHook, name, function(self, ...)
        if common.netMode() ~= "listen" then return end
        probeN[name] = (probeN[name] or 0) + 1
        if probeN[name] <= 3 then log("PT|probe car hook %s n=%d", name:match("[^:/%.]+$"), probeN[name]) end
        fn(self, ...)
    end)
    if not ok and not probeLogged[name] then
        probeLogged[name] = true
        log("PT|probe car hook %s not registered: %s", name:match("[^:/%.]+$"), tostring(err))
    end
    probeOk[name] = ok
    return ok
end
local function hostHooks()
    if hostHooked then return end
    -- retried until all register: on the first listen tick the Blueprint classes may not be loaded yet
    local all = true
    for _, fn in ipairs({ "AttemptOpen", "AttemptShut", "ObjectKicked", "OnConstraintBroken_Event_0" }) do
        all = probe(DOORBP .. fn, function(self)
            swingFor()
            if not M.localDoorAction then
                if fn == "AttemptOpen" and M.onHostDoorAction then M.onHostDoorAction(self, false)
                elseif fn == "AttemptShut" and M.onHostDoorAction then M.onHostDoorAction(self, true) end
            end
        end) and all
    end
    for _, fn in ipairs({ "AttemptOpen", "AttemptShut", "OnConstraintBroken_Event_0" }) do
        all = probe(HOODBP .. fn, function() swingFor() end) and all
    end
    all = probe("/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:UpdatedCarEquip", function() partsAt = -1 end) and all
    for _, fn in ipairs({ "AddItemStatusEffect", "RemoveStatusEffect" }) do
        pcall(probe, "/Script/PenDriverPro.StatusEffectManager:" .. fn, function()
            partsAt = -1; healthDirty = true
        end)
    end
    for _, fn in ipairs({ "SetCarLightsOn", "SetWipersOnOffVariable" }) do
        all = probe("/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:" .. fn, function()
            if #net.guests() > 0 then
                healthDirty = true; lastH = nil
                common.defer(0, function() lastH = nil; pcall(hostTick) end)
            end
        end) and all
    end
    all = probe("/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:SetCarTopLightVariable", function(self, arg)
        if M.animApplying or #net.guests() == 0 then return end
        local cm = carManager()
        if not (valid(cm) and same(self:get(), cm)) then return end
        local want = (arg ~= nil) and (arg:get() == true) or M.getTopLight(cm)
        if want ~= M.lastObservedTopLight then
            M.lastObservedTopLight = want
            healthDirty = true; lastH = nil
            net.toGuests("g.car.anim", "toplight=" .. (want and "1" or "0"))
            common.defer(0, function() lastH = nil; pcall(hostTick) end)
        end
    end) and all
    all = probe("/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:StartHornHonk", function()
        if #net.guests() > 0 then net.toGuests("g.car.horn", "1") end
    end) and all
    all = probe("/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:EndHornHonk", function()
        if #net.guests() > 0 then net.toGuests("g.car.horn", "0") end
    end) and all
    for _,fn in ipairs({'SetHealth','ModifyHealth','SetVisualDamageValues','IncrementVisualDamageValues'})do
        all=probe(COMP..'BP_HealthComponent.BP_HealthComponent_C:'..fn,function(self)
            if common.netMode()~='listen' then return end
            local owner=self:get():GetOwner()
            if valid(owner) and same(owner:GetAttachParentActor(),theCar(true))then partsAt=-1;healthDirty=true end
        end) and all
    end
    local CARBP = "/Game/Characters/PlayerCar/BP_PlayerCarNew.BP_PlayerCarNew_C:"
    all = probe("/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:SetCarGearBoxState", function(self, arg)
        if M.animApplying or #net.guests() == 0 then return end
        local cm = carManager()
        if not (valid(cm) and same(self:get(), cm)) then return end
        -- UE4SS Blueprint hooks fire POST-execution (cm.MyCarGearBox is ALREADY updated to arg:get()!).
        -- Compare against M.lastObservedGear instead of cm.MyCarGearBox so host gear shifts ALWAYS broadcast!
        local target = arg and arg:get() or cm.MyCarGearBox
        if (target == 0 or target == 1) and target ~= M.lastObservedGear then
            M.lastObservedGear = target
            M.hostGearTarget, M.hostGearAnimUntil = target, now() + 1.4
            lastH = nil
            net.toGuests("g.car.anim", "gear=" .. tostring(target))
        end
    end) and all
    all = probe(CARBP .. "BndEvt__Highlight_Key_K2Node_ComponentBoundEvent_9_OnHighlightInteract__DelegateSignature", function(self)
        if M.animApplying or #net.guests() == 0 then return end
        local car, cm = theCar(true), carManager()
        if not (car and cm and same(self:get(), car)) then return end
        -- UE4SS Blueprint hooks fire POST-execution: inspect TL_KeyTurnStart direction after the event ran!
        local tl = car.TL_KeyTurnStart
        local rev = valid(tl) and tl:IsReversing()
        local playing = valid(tl) and tl:IsPlaying()
        if rev then
            M.keyStarting = false
            net.toGuests("g.car.anim", "key=off")
        elseif playing then
            M.keyStarting = true
            net.toGuests("g.car.anim", "key=start")
        end
    end) and all
    all = probe(CARBP .. "BndEvt__Highlight_Key_K2Node_ComponentBoundEvent_10_OnHighlightInteract__DelegateSignature", function(self)
        if M.animApplying or #net.guests() == 0 then return end
        local car, cm = theCar(true), carManager()
        if not (car and cm and same(self:get(), car)) then return end
        if M.keyStarting and cm.CarIgnitionState == 0 then
            M.keyStarting = false
            net.toGuests("g.car.anim", "key=cancel")
        end
    end) and all
    all = probe(CARBP .. "IgnitionTurningOn", function(self)
        if M.animApplying or #net.guests() == 0 then return end
        local car = theCar(true)
        if car and same(self:get(), car) then
            M.keyStarting = true
            net.toGuests("g.car.anim", "key=rev")
        end
    end) and all
    all = probe(CARBP .. "IgnitionStarted", function(self)
        if M.animApplying or #net.guests() == 0 then return end
        local car = theCar(true)
        if car and same(self:get(), car) then
            M.keyStarting = false
            net.toGuests("g.car.anim", "key=on")
        end
    end) and all
    hostHooked = all
end

function M.getTopLight(cm)
    if not valid(cm) then return false end
    local ok, v = pcall(function() return cm.CarTopLightOnOff == true end)
    return ok and v == true
end

function M.setTopLight(car, cm, want)
    if not (valid(car) and valid(cm)) then return end
    M.animApplying = true
    M.lastObservedTopLight = want == true
    pcall(function()
        cm:SetCarTopLightVariable(want == true)
        -- FromLoad=true applies CarTopLightOnOff (light, icon, text, ElectronicUpdate_TopLight) idempotently without toggling!
        car:TopLightUpdate(true)
    end)
    M.animApplying = false
end

function M.applySeatSideSockets(car, me, seat)
    if not valid(car) or (seat ~= "D" and seat ~= "P") then return end
    local sign = seat == "P" and 1 or -1
    pcall(function()
        if valid(car.TempSocket_Seat) then car.TempSocket_Seat:K2_SetRelativeLocation(vec(26.63, sign * 45.81, -15.56), false, {}, true) end
        if valid(car.TempExitLocation) then car.TempExitLocation:K2_SetRelativeLocation(vec(-49.29, sign * 168.16, 13.83), false, {}, true) end
        if valid(car.TempExitLocation_StartTrace) then car.TempExitLocation_StartTrace:K2_SetRelativeLocation(vec(-49.29, sign * 168.16, 86.22), false, {}, true) end
        if valid(car.UICollision_ExitHandle) then car.UICollision_ExitHandle:K2_SetRelativeLocation(vec(58.0023, sign * 90.7942, 12.1959), false, {}, true) end
        if valid(car.UICollision_ExitHandle2) then car.UICollision_ExitHandle2:K2_SetRelativeLocation(vec(54.7166, sign * 90.7943, 44.0970), false, {}, true) end
        if valid(car.DoorInteriorHighlightMesh) then
            car.DoorInteriorHighlightMesh:K2_SetRelativeLocation(vec(0.0, sign == 1 and 188.236 or 0.0, -20.0), false, {}, true)
            car.DoorInteriorHighlightMesh:SetRelativeScale3D(vec(1.0, sign == 1 and -1.0 or 1.0, 1.0))
        end
        if valid(me) then
            local door = doorParts(car)[seat == "D" and "SLOT_FrontLeftDoor" or "SLOT_FrontRightDoor"]
            if valid(door) then me.OptionalTriggeringDoorRef = door end
        end
    end)
end

M.doorLocalUntil = {}
function M.isDoorClosingLocally(slot)
    return slot ~= nil and M.doorLocalUntil ~= nil and (M.doorLocalUntil[slot] or 0) > now()
end

function M.playGearAnim(car, targetState)
    if not valid(car) then return end
    M.animApplying = true
    M.lastObservedGear = targetState
    M.ctlApplyUntil = M.ctlApplyUntil or {}
    M.ctlApplyUntil.gear = now() + 1.5
    pcall(function()
        -- TL_GearBox: 0.0 = Park (1), Length = Drive (0). Play() -> Drive (0), Reverse() -> Park (1).
        -- If playback pos is already at the target end (e.g. after ManualActivate_Gearbox or interrupted shift),
        -- PlayFromStart / ReverseFromEnd guarantees TL_GearBox__FinishedFunc actually fires and updates MyCarGearBox!
        local tl = car.TL_GearBox
        if valid(tl) then
            local pos = tl:GetPlaybackPosition() or 0
            local len = tl:GetTimelineLength() or 0.5
            if targetState == 0 then
                if pos >= len - 0.02 then tl:PlayFromStart() else tl:Play() end
            else
                if pos <= 0.02 then tl:ReverseFromEnd() else tl:Reverse() end
            end
        else
            car:ManualActivate_Gearbox(targetState, true)
        end
        local evName = targetState == 0 and "veh_shiftStick_drive" or "veh_shiftStick_park"
        local ev = StaticFindObject("/Game/WwiseAudio/Events/Vehicle/veh_incidentals/" .. evName .. "." .. evName)
        local lib = StaticFindObject("/Game/Sound/Blueprints/BPFL_AudioFunctions.Default__BPFL_AudioFunctions_C")
        if valid(ev) and valid(lib) and valid(car.GearShiftSFXPosition) then
            lib:SpawnAndAttachOneShotAkComponent(car.GearShiftSFXPosition, ev, car, {}, {})
        end
    end)
    M.animApplying = false
    -- Safety net: if TL_GearBox was interrupted before FinishedFunc, converge MyCarGearBox + parking brake cleanly!
    common.defer(700, function()
        local c = theCar(common.netMode() == "listen")
        local cm = carManager()
        if valid(c) and valid(cm) and M.lastObservedGear == targetState and cm.MyCarGearBox ~= targetState then
            M.animApplying = true
            M.ctlApplyUntil.gear = now() + 0.8
            pcall(function() c:ManualActivate_Gearbox(targetState, true) end)
            pcall(function() c.VehicleController:SetParkingBrakeActive(targetState == 1) end)
            M.animApplying = false
            if common.netMode() == "listen" then lastH = nil end
        end
    end)
end

function M.playKeyAnim(car, cm, phase)
    if not (valid(car) and valid(cm)) then return end
    M.animApplying = true
    pcall(function()
        if phase == "start" then
            car:ToggleKeyExtraJiggle(true)
            if valid(car.AC_CarAudio) then car.AC_CarAudio:PlayKeysSFX(true) end
            if valid(car.TL_KeyTurnStart) then car.TL_KeyTurnStart:Play() end
        elseif phase == "rev" then
            cm:SetCarIgnitionState(1)
            if valid(car.AC_CarAudio) then car.AC_CarAudio:Call_StartupRev(true) end
        elseif phase == "cancel" then
            car:ToggleKeyExtraJiggle(false)
            if valid(car.AC_CarAudio) then
                car.AC_CarAudio:Call_StartupRev(false)
                car.AC_CarAudio:PlayKeysSFX(false)
            end
            cm:SetCarIgnitionState(0)
            if valid(car.TL_KeyTurnStart) then car.TL_KeyTurnStart:Reverse() end
        elseif phase == "on" then
            -- Never call TL_KeyTurnStart:Play() here: its FinishedFunc calls IgnitionTurningOn() and resets state 2 -> 1!
            if valid(car.TL_KeyTurnStart) then
                car.TL_KeyTurnStart:Stop()
                car.TL_KeyTurnStart:SetPlaybackPosition(car.TL_KeyTurnStart:GetTimelineLength(), false, true)
            end
            car:ToggleKeyExtraJiggle(false)
            if valid(car.AC_CarAudio) then car.AC_CarAudio:Call_StartupRev(false) end
            cm:SetCarIgnitionState(2)
            if valid(car.Highlight_Key) then car.Highlight_Key.CustomLongDuration = 0.0 end
        elseif phase == "off" then
            car:ToggleKeyExtraJiggle(false)
            if valid(car.AC_CarAudio) then
                car.AC_CarAudio:Call_StartupRev(false)
                car.AC_CarAudio:PlayKeysSFX(false)
            end
            cm:SetCarIgnitionState(0)
            if valid(car.TL_KeyTurnStart) then car.TL_KeyTurnStart:Reverse() end
        end
    end)
    M.animApplying = false
end

local protectCarDoors, softenCarInteraction -- defined below with collision helpers
local seated = {} -- host: guest character full name -> its spot ("D", "P", "R")
local driverGuest, riding, seatMutedAddr
local entryBlockedAddr, remoteOcc, lastOccSent = nil, "", {}
local guestExitingNative, guestExitStartedAt = false, 0
local exits, lastNativeSeat, helloFor = {}, "", nil
function M.isGuestDriver(char)
    return valid(char) and driverGuest == char:GetFullName() and seated[driverGuest] == "D"
end
-- The native camera takes its vertical position from this spring arm's
-- socket. Keep its lag within the cabin when the guest's chassis is corrected.
local guestCameraLag
local function limitGuestCameraLag(arm, driverCar)
    local previous = guestCameraLag
    if previous then
        local oldArm = common.resolve(previous.lease)
        local oldCar = previous.car and common.resolve(previous.car)
        if same(oldArm,arm) and ((not driverCar and not oldCar) or same(oldCar,driverCar)) then return end
        if valid(oldArm) then
            oldArm.CameraLagMaxDistance = previous.distance
            oldArm.bEnableCameraLag = previous.lag
            oldArm.bDoCollisionTest = previous.probe
        end
        if valid(oldCar) then
            oldCar["CarActor Rotation Update Speed"] = previous.speed
            oldCar.PredictiveTurnAmount_HighSpeed = previous.turn
        end
        guestCameraLag = nil
    end
    if not valid(arm) then return end
    local lease = common.lease(arm)
    if not lease then return end
    local distance = arm.CameraLagMaxDistance
    guestCameraLag = {lease=lease, distance=distance, lag=arm.bEnableCameraLag, probe=arm.bDoCollisionTest}
    -- A spring-arm collision sweep runs after lag clamping. In the driver's
    -- enclosed cabin its socket must stay on the chassis even on a hard turn.
    if driverCar then
        arm.bDoCollisionTest = false
        arm.bEnableCameraLag = false
    elseif arm.bEnableCameraLag and (distance <= 0 or distance > 5) then
        arm.CameraLagMaxDistance = 5
    end
    -- The wagon adds delayed chassis yaw and steering anticipation independently
    -- of vertical spring lag. Keep free look intact during high-speed steering.
    if driverCar then
        local speed,turn = driverCar["CarActor Rotation Update Speed"],driverCar.PredictiveTurnAmount_HighSpeed
        local carLease = common.lease(driverCar)
        if carLease and type(speed)=="number" and type(turn)=="number" then
            guestCameraLag.speed,guestCameraLag.turn,guestCameraLag.car = speed,turn,carLease
            driverCar["CarActor Rotation Update Speed"] = math.max(speed,60)
            driverCar.PredictiveTurnAmount_HighSpeed = math.max(-3,math.min(3,turn))
            log("PT|car driver camera rotation speed %.1f high-speed turn %.1f",speed,turn)
        end
    end
end
RegisterLoadMapPreHook(function() limitGuestCameraLag(nil) end)

function M.recoverPassengerLook(pc, me, car, cm)
    if not (M.isRiding() and riding.seat == "P" and cm and cm.PlayerCarState == 1)
        or pc.bShowMouseCursor or not same(pc:GetViewTarget(), car)
        or riding.lookReady or not same(me:GetAttachParentActor(), car) then return end
    riding.lookReady = true
    if pc:IsLookInputIgnored() then
        pc:ResetIgnoreLookInput()
        log("PT|car cleared stale passenger look lock after entry")
    end
end

function M.driverConfirmed()
    return riding and riding.seat == "D" and riding.confirmed and not guestExitingNative
end
-- Teleport entry on garage load has no triggering door. The baked seat
-- selection reads the spawn side, so remember who was driving before teardown.
local returnDriver, returnSeatUntil = false, 0
local function hostCharacter(car)
    local pc = localPC()
    local pawn = pc and pc.Pawn
    if same(pawn, car) then
        local manager = first("BP_MainCharacterManager_C")
        return manager and manager.CharacterActor
    end
    return pawn
end

RegisterLoadMapPostHook(function()
    returnSeatUntil = now() + 15
end)

local function restoreDriverOnGarageReturn()
    if not returnDriver then return end
    local w = world()
    if not valid(w) or w:GetFName():ToString() ~= "RB_Garage" or now() > returnSeatUntil then
        returnDriver = false
        return
    end
    local car, cm = theCar(true), carManager()
    local me = car and hostCharacter(car)
    if not (valid(me) and cm and cm.PlayerCarState == 1 and same(me:GetAttachParentActor(), car)) then return end
    returnDriver = false
    local where = toLocal(car, me:K2_GetActorLocation())
    if where.Y <= 0 then return end
    me:K2_SetActorRelativeLocation(vec(where.X, SPOTS.D.Y, where.Z), false, {}, true)
    M.applySeatSideSockets(car, me, "D")
    -- Recompute seat, camera and the exit handle from the corrected side.
    local resolved = {}
    me:GetCarAttachTransformForCharacter(resolved)
    if resolved.Transform then me:K2_HandleSetCharacterLocation(resolved.Transform, false, true) end
    M.applySeatSideSockets(car, me, "D")
    log("PT|car restored driver after garage return")
end

RegisterLoadMapPreHook(function()
    returnDriver = false
    M.prevHostSeat, M.prevHadGuestDriver = nil, false
    if common.netMode() == "listen" then
        local car = theCar(true)
        local me = car and hostCharacter(car)
        local attached = valid(me) and same(me:GetAttachParentActor(), car)
        if attached then
            local locY = toLocal(car, me:K2_GetActorLocation()).Y
            returnDriver = locY < 0
            M.prevHostSeat = locY > 0 and "P" or "D"
        end
        M.prevHadGuestDriver = driverGuest ~= nil
    elseif common.netMode() == "client" then
        M.prevGuestSeat = riding and riding.seat or nil
    end
    M.zoneHostSeatApplied, M.pendingReenter, M.carCtrlLease, M.carCtrlScanAt = false, nil, nil, 0
    M.enterTimelineUntil = 0
    M.hostLights, M.hostWipers, M.wiperPendingUntil, M.hostTopLight = nil, nil, nil, nil
    M.gearAnimUntil, M.ignAnimUntil, M.carBaselineDone, M.topLightHold = 0, 0, false, 0
    M.hostGearTarget, M.hostGearAnimUntil, M.animApplying, M.lastObservedGear = nil, 0, false, nil
    M.lastObservedTopLight, M.doorLocalUntil = nil, {}
    seated, exits, lastOccSent = {}, {}, {}
    driverGuest, riding, seatMutedAddr, entryBlockedAddr, helloFor = nil, nil, nil, nil, nil
    remoteOcc, lastNativeSeat, guestExitingNative, guestExitStartedAt = "", "", false, 0
    hostRiding, M.lift, doorHeld, doorHold = false, false, nil, 0
end)

-- Block entering an occupied seat by muting CommandEnterCar on our own pawn whenever we stand on the occupied side.
-- Unlike muting the door (whose Ubergraph jumps to EnterCar internally), muting CommandEnterCar on PDP_MainCharacter
-- intercepts 100% of entry paths (closed door, open doorway, and doorless EmptyDoor) while keeping door open/shut/remove working!
local function syncOccupiedEntry(car, me, blockD, blockP)
    if not (valid(car) and valid(me) and PTNative_Mute) then return end
    local onFoot = not same(me:GetAttachParentActor(), car) and not guestExitingNative
    local wantBlock = false
    if onFoot and (blockD or blockP) then
        local ok, l = pcall(toLocal, car, me:K2_GetActorLocation())
        if ok and l and math.abs(l.X) < 350 and math.abs(l.Y) < 320 then
            wantBlock = (l.Y > 0 and blockP) or (l.Y < 0 and blockD)
        end
    end
    local addr = me:GetAddress()
    if wantBlock and entryBlockedAddr ~= addr then
        entryBlockedAddr = addr
        pcall(PTNative_Mute, addr, "CommandEnterCar")
    elseif not wantBlock and entryBlockedAddr == addr then
        entryBlockedAddr = nil
        if not riding and not guestExitingNative and PTNative_Unmute then
            pcall(PTNative_Unmute, addr)
        end
    end
end
net.on("g.car.occ", function(_, data)
    if common.netMode() ~= "client" then return end
    remoteOcc = data or ""
end)
function M.remoteOcc() return remoteOcc end


local lastSent, lastAt, lastGuests, lastH = nil, 0, 0, nil
local function hostTick()
    restoreDriverOnGarageReturn()
    hostHooks()
    local guests = net.guests()
    if #guests == 0 then
        if entryBlockedAddr then
            local pc = localPC()
            syncOccupiedEntry(theCar(true), pc and pc.Pawn, false, false)
        end
        lastSent, lastGuests, lastOccSent, driverGuest, hostRiding = nil, 0, {}, nil, false
        seated, exits = {}, {}
        return
    end
    local car, cm = theCar(true), carManager()
    if not car or not cm then return end
    protectCarDoors(car)
    local hpc = localPC()
    local hme = hpc and hpc.Pawn
    if same(hme, car) then
        local mgr = first("BP_MainCharacterManager_C")
        hme = mgr and mgr.CharacterActor
    end
    local attached = valid(hme) and same(hme:GetAttachParentActor(), car)
    -- If host was passenger before transitioning into a zone, the engine spawns the host in the driver's seat.
    -- Mirror the host back onto the passenger seat natively so the driver's seat stays free for the guest!
    if M.prevHostSeat == "P" and not M.zoneHostSeatApplied and attached and valid(hme) and cm.PlayerCarState == 1 then
        local where = toLocal(car, hme:K2_GetActorLocation())
        if where.Y < 0 then
            M.zoneHostSeatApplied = true
            pcall(function()
                hme:K2_SetActorRelativeLocation(vec(where.X, SPOTS.P.Y, where.Z), false, {}, true)
                M.applySeatSideSockets(car, hme, "P")
                local resolved = {}
                hme:GetCarAttachTransformForCharacter(resolved)
                if resolved.Transform then hme:K2_HandleSetCharacterLocation(resolved.Transform, false, true) end
                M.applySeatSideSockets(car, hme, "P")
                hostRiding = true
                log("PT|car zone transition: restored host to passenger seat")
            end)
        else
            M.zoneHostSeatApplied = true
        end
    end
    local nativePass = not same(hpc and hpc.Pawn, car) and attached and (toLocal(car, hme:K2_GetActorLocation()).Y > 0)
    if nativePass ~= hostRiding then
        hostRiding = nativePass
        log("PT|car host seat -> %s", hostRiding and "passenger" or "none/driver")
    end
    local hostInD = (attached and not hostRiding) or M.hs(cm) ~= 0
    local hostInP = hostRiding
    local guestInD, guestInP = false, false
    for _, gpc in ipairs(guests) do
        local gc = valid(gpc) and gpc.Pawn
        if valid(gc) then
            softenCarInteraction(gc, car)
            local s = seated[gc:GetFullName()]
            if s == "D" then guestInD = true elseif s == "P" then guestInP = true end
        end
    end
    if not guestInD then driverGuest = nil end
    syncOccupiedEntry(car, hme, guestInD, guestInP)
    for _, gpc in ipairs(guests) do
        local gc = valid(gpc) and gpc.Pawn
        local gSeat = valid(gc) and seated[gc:GetFullName()] or nil
        local occ = ""
        if hostInD or (guestInD and gSeat ~= "D") then occ = occ .. "D" end
        if hostInP or (guestInP and gSeat ~= "P") then occ = occ .. "P" end
        local key = gpc:GetAddress()
        if not lastOccSent[key] or lastOccSent[key].value ~= occ or now() - lastOccSent[key].at > 5 then
            lastOccSent[key] = {value = occ, at = now()}
            pcall(net.toGuest, gpc, "g.car.occ", occ)
        end
    end
    -- past the default 150 m net cull (from the guest's camera, which rides the guest's copy) the car stopped replicating: frozen in
    -- the garage while the host drove off, and in a zone the guest's world never streamed in around the real car (fell through)
    if os.getenv("PT_MUTATE") ~= "norelevant" and not car.bAlwaysRelevant then
        car.bAlwaysRelevant = true
        log("PT|car always relevant for the guest")
    end
    local s = sample(car, cm)
    if not s then return end
    local t = now()
    -- the whole state (~5 KB: every part with its asset path) went out whenever a number drifted: 52 KB/s of the guest's 100 KB/s
    -- while driving, and the guest's own pawn waited minutes for room (hand play 2026-10-24). Ignition, gear, lights, handbrake and
    -- doors (the H line) still go at once; the rest at most twice a second.
    local h = s:match("^[^\n]*")
    if #guests ~= lastGuests or h ~= lastH or (s ~= lastSent and (healthDirty or t - lastAt >= 0.5)) or t - lastAt > 8 then
        net.toGuests("g.car.s", s)
        lastSent, lastAt, lastGuests, lastH = s, t, #guests, h
        healthDirty=false
    end
end

-- CarSync v3 keeps all 4 wheels simulating natively inside IWCarPhysics (no Lua wheel loop).
local wheels = { setHostKey = function() end, hostKey = function() return nil end, step = function() end }

-- C1: seat the guest at the mirrored seat and attach it (movement and collision off on both sides)
-- Steam playtest #12: a seated guest body stands at seat height, its legs hang under the car. The game has no sitting pose (its own
-- driver's body is never shown; ALS_MovementMode 5 changes nothing visible), so the legs are hidden while the guest sits.
local LEG_BONES = { "thigh_l", "thigh_r" }
local function sitPose(char, on)
    if os.getenv("PT_MUTATE") == "nosit" then return end
    local ok, sv = pcall(require, "survivor")
    if ok then sv.sit(char, on) end
    pcall(function()
        for _, b in ipairs(LEG_BONES) do
            if on then char.Mesh:HideBoneByName(FName(b), 0) else char.Mesh:UnHideBoneByName(FName(b)) end
        end
    end)
end
local function seat(char, car, spot)
    local driver = spot == "D"
    seated[char:GetFullName()], exits[char:GetFullName()] = spot, nil
    if driver then driverGuest = char:GetFullName() elseif driverGuest == char:GetFullName() then driverGuest = nil end
    local lp = SPOTS[spot]
    pcall(function() char:K2_DetachFromActor(1, 1, 1) end) -- a re-seat (the host took the wheel) attaches anew at the new spot
    pcall(function() char.CharacterMovement:DisableMovement() end)
    char:SetActorEnableCollision(false)
    char:K2_AttachToActor(car, NONE, 1, 1, 1, false)
    char:K2_SetActorRelativeLocation(lp, false, {}, true)
    char:K2_SetActorRelativeRotation({Pitch=0, Yaw=0, Roll=0}, false, {}, true)
    sitPose(char, true)
    log("PT|car seated %s at %.1f,%.1f,%.1f", char:GetFullName(), lp.X, lp.Y, lp.Z)
end

-- host: the seat a guest gets: the wanted one when free, else the passenger seat, else the rear one; nil when the car is full
function SPOTS.free(char, want)
    local here, taken, me = {}, {}, char:GetFullName()
    for _, g in ipairs(net.guests()) do local c = g.Pawn; if valid(c) then here[c:GetFullName()] = true end end
    for name, spot in pairs(seated) do if name ~= me and here[name] then taken[spot] = true end end
    if hostRiding then taken.P = true end
    local cm = carManager()
    if cm and M.hs(cm) ~= 0 then taken.D = true end
    for _, spot in ipairs({ want, "P", "R" }) do if spot and not taken[spot] then return spot end end
end

local function guestChar(pc)
    local c = pc.Pawn
    return valid(c) and c:IsA(StaticFindObject("/Script/PenDriverPro.BaseCharacter")) and c or nil
end

M.gliding = function(char)
    if not valid(char) then return false end
    return exits[char:GetFullName()] ~= nil or (guestExitingNative and char:GetAddress() == seatMutedAddr)
end
-- Prevent pawns from physically shoving the simulating car chassis on foot while KEEPING full solid collision!
-- Never disable CapsuleComponent vs car channels on the host: UE4's server-authoritative CharacterMovement would
-- simulate the guest walking straight through the car and send ClientAdjustPosition, pulling the guest through the car.
local softPhysicsAt = {}
softenCarInteraction = function(char, car)
    if not valid(char) then return end
    local addr = char:GetAddress()
    local nowT = os.clock()
    if softPhysicsAt[addr] and nowT - softPhysicsAt[addr] < 0.5 then return end
    softPhysicsAt[addr] = nowT
    pcall(function()
        local cm = char.CharacterMovement
        if valid(cm) then
            cm.bEnablePhysicsInteraction = false
            cm.PushForceFactor = 0
            cm.InitialPushForceFactor = 0
            cm.TouchForceFactor = 0
            cm.StandingDownwardForceScale = 0
            cm.PushForcePointZOffsetFactor = 0
            cm.bPushForceUsingZOffset = false
            cm.bImpartBaseVelocityX = false
            cm.bImpartBaseVelocityY = false
            cm.bImpartBaseVelocityZ = false
        end
    end)
end
-- Keep doors and the hood solid (vanilla collision), while preventing client-side hinge breaks.
-- Also hide BP_Attach_GoldenGobbler (SM_CarPart_Internal_GoldenGobbler_01), whose twin-antenna grey box/shelf/cable
-- sits right on the passenger seat headrest in vanilla when the ARC Device was mounted on the passenger seat.
local protectedDoors, hiddenClutter, clutterScanAt = {}, {}, 0
RegisterLoadMapPreHook(function() protectedDoors, hiddenClutter, clutterScanAt = {}, {}, 0 end)
local function hidePassengerClutter(car)
    if not valid(car) then return end
    local t = now()
    if t - clutterScanAt < 1.5 then return end
    clutterScanAt = t
    pcall(function()
        local list = FindAllOf("BP_Attach_GoldenGobbler_C") or {}
        for _, a in ipairs(list) do
            if valid(a) and same(a:GetAttachParentActor(), car) then
                local addr = a:GetAddress()
                if not hiddenClutter[addr] then
                    hiddenClutter[addr] = true
                    pcall(function() a:SetActorHiddenInGame(true) end)
                    pcall(function() a:SetActorEnableCollision(false) end)
                    local smCls = StaticFindObject("/Script/Engine.StaticMeshComponent")
                    if valid(smCls) then
                        for _, w in ipairs(a:K2_GetComponentsByClass(smCls) or {}) do
                            local c = w:get()
                            if valid(c) then
                                pcall(function() c:SetVisibility(false, true) end)
                                pcall(function() c:SetHiddenInGame(true, true) end)
                                pcall(function() c:SetCollisionEnabled(0) end)
                            end
                        end
                    end
                    log("PT|car hid passenger-seat GoldenGobbler clutter %s", a:GetFName():ToString())
                end
            end
        end
    end)
end
protectCarDoors = function(car)
    if not valid(car) then return end
    hidePassengerClutter(car)
    local client = common.netMode() == "client" and os.getenv("PT_MUTATE") ~= "localdoorbreak"
    for _, door in pairs(doorsOf(car)) do
        if valid(door) then
            local addr = door:GetAddress()
            if not protectedDoors[addr] then
                protectedDoors[addr] = true
                if client and PTNative_Mute then pcall(PTNative_Mute, addr, "OnConstraintBroken_Event_0|BreakEvent") end
                if client and valid(door.PhysicsConstraint) then
                    door.PhysicsConstraint:SetAngularBreakable(false, 0)
                    door.PhysicsConstraint:SetLinearBreakable(false, 0)
                end
            end
            if not M.ga.mine and valid(door.MainMesh) and door.MainMesh:GetCollisionResponseToChannel(2) ~= 2 then
                door.MainMesh:SetCollisionResponseToChannel(2, 2)
            end
        end
    end
end

function M.pushOpenParts(car, char, cachedDoors)
    if not valid(char) or same(char:GetAttachParentActor(), car) then return end
    local movement = char.CharacterMovement
    if not valid(movement) or movement.MovementMode ~= 1 then return end
    local p = char:K2_GetActorLocation()
    if dist(p, car:K2_GetActorLocation()) > 380 then return end
    local v = movement:GetCurrentAcceleration()
    local speed = math.sqrt(v.X^2 + v.Y^2)
    if speed < 50 then
        v = char:GetVelocity()
        speed = math.sqrt(v.X^2 + v.Y^2)
    end
    if speed < 50 then return end
    local direction = vec(v.X/speed,v.Y/speed,0)
    for slot, part in pairs(cachedDoors or doorsOf(car)) do
        local mesh, hinge = part.MainMesh, part.PhysicsConstraint
        if slot ~= "SLOT_Hood" and valid(mesh) and valid(hinge) and not hinge:IsBroken() and mesh:IsSimulatingPhysics(NONE) then
            local contact = {}
            local distance = mesh:GetClosestPointOnCollision(p, contact, NONE)
            local point = contact.OutPointOnBody or (contact.X and contact)
            if type(distance) == "number" and distance >= 0 and distance < 45 and point then
                local toward = (point.X-p.X)*direction.X + (point.Y-p.Y)*direction.Y
                if toward > 2 then
                    local impulse = math.min(1800, mesh:GetMass() * 35)
                    mesh:AddImpulseAtLocation(vec(direction.X*impulse,direction.Y*impulse,0),point,NONE)
                end
            end
        end
    end
end

LoopInGameThreadWithDelay(100, function()
    if common.netMode() ~= "listen" or M.ga.host then return end
    local peers = net.guests()
    if #peers == 0 then return end
    local car = theCar(true)
    if not car then return end
    local v = car:GetVelocity()
    if v.X^2 + v.Y^2 + v.Z^2 > 80^2 then return end
    local cp = car:K2_GetActorLocation()
    local candidates = {}
    local hc = hostCharacter(car)
    if valid(hc) and not same(hc:GetAttachParentActor(), car) and dist(hc:K2_GetActorLocation(), cp) <= 380 then
        candidates[#candidates + 1] = hc
    end
    for _, pc in ipairs(peers) do
        local p = valid(pc) and pc.Pawn or nil
        if valid(p) and not same(p:GetAttachParentActor(), car) and dist(p:K2_GetActorLocation(), cp) <= 380 then
            candidates[#candidates + 1] = p
        end
    end
    if #candidates == 0 then return end
    local cachedDoors = doorsOf(car)
    for i = 1, #candidates do
        pcall(M.pushOpenParts, car, candidates[i], cachedDoors)
    end
end)
-- The local player runs the native timeline. Only its remote representative
-- is attached here; never run the host's character manager for another pawn.
local function finishExit(char, car, target)
    local id = char:GetFullName()
    local state = exits[id]
    if not state then return end
    local fallback = toWorld(car, vec(-30, state.side*190, 60))
    local rel = target and toLocal(car, target)
    if not rel or math.abs(rel.X) > 400 or math.abs(rel.Y) > 450 or math.abs(rel.Z) > 300
        or (math.abs(rel.X) < 200 and math.abs(rel.Y) < 110) then target = fallback end
    char:K2_SetActorLocation(target, false, {}, true)
    char:SetActorEnableCollision(true)
    char.CharacterMovement:SetComponentTickEnabled(true)
    char.CharacterMovement:SetMovementMode(1, 0)
    exits[id] = nil
    log("PT|car guest landed after native exit")
end

local function beginExit(char, car)
    local id = char:GetFullName()
    local spot = seated[id]
    if not spot then return end
    local state = {side = spot == "D" and -1 or 1, at = now()}
    seated[id], exits[id] = nil, state
    if driverGuest == id then driverGuest = nil end
    char:SetActorEnableCollision(false)
    char.CharacterMovement:DisableMovement()
    char:K2_DetachFromActor(1, 1, 1)
    char:K2_SetActorLocation(toWorld(car, vec(-45, state.side*185, 15)), false, {}, true)
    sitPose(char, false)
end

net.on("g.car.nativeSeat", function(pc, data)
    if common.netMode() ~= "listen" then return end
    local char, car = guestChar(pc), theCar(true)
    if not (char and car) then return end
    local id = char:GetFullName()
    if data == "D" or data == "P" then
        if seated[id] ~= data then
            local l = toLocal(car, char:K2_GetActorLocation())
            if SPOTS.free(char, data) ~= data or math.abs(l.X)>450 or math.abs(l.Y)>420 or math.abs(l.Z)>300 then
                net.toGuest(pc, "g.car.seatAck", "!" .. data)
                return
            end
            seat(char, car, data)
        end
        net.toGuest(pc, "g.car.seatAck", data)
    elseif data == "exit" then
        beginExit(char, car)
    else
        local x,y,z = data:match("^|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)$")
        x,y,z = tonumber(x),tonumber(y),tonumber(z)
        if not (x and y and z) then return end
        beginExit(char, car)
        finishExit(char, car, vec(x,y,z))
    end
end)

-- the car radio (its power button is the driver's highlight too) and the shifter: the parts attached to the car, looked up every 2 s
local parts, partsAt = {}, -99
local function carPart(car, class)
    if os.clock() - partsAt > 2 then parts, partsAt = {}, os.clock() end
    if parts[class] == nil then
        parts[class] = false
        for _, r in ipairs(FindAllOf(class) or {}) do
            if valid(r) and same(r:GetAttachParentActor(), car) then parts[class] = common.lease(r); break end
        end
    end
    local part = common.resolve(parts[class] or nil)
    return part and same(part:GetAttachParentActor(), car) and part or nil
end
local function carRadio(car) return carPart(car, "BP_CarPart_Internal_Radio_C") end

-- the seated guest turned the key or moved the shifter (P <-> D; P holds the parking brake): the host's own setters, then
-- the H line shows it on both sides. No key animation or failed-start chance (ManualSetIgnition_NoAnim: 0 off, 2 running).
net.on("g.car.ctl", function(pc, what)
    if common.netMode() ~= "listen" or os.getenv("PT_MUTATE") == "noguestctl" then return end
    local char, car, cm = guestChar(pc), theCar(true), carManager()
    if not (char and car and cm) then return end
    local isSeated = seated[char:GetFullName()] and same(char:GetAttachParentActor(), car)
    -- Dome light can be clicked from inside or while standing right next to an open door
    local tlVal, tlSeq = what:match("^toplight=([01])@?(%d*)$")
    if tlVal then
        if not isSeated and dist(char:K2_GetActorLocation(), car:K2_GetActorLocation()) > 550 then return end
        local seq = tonumber(tlSeq) or 0
        M.hostCtlSeq = M.hostCtlSeq or {}
        local sk = tostring(pc:GetAddress()) .. ":toplight"
        if seq > 0 and seq <= (M.hostCtlSeq[sk] or 0) then return end
        if seq > 0 then M.hostCtlSeq[sk] = seq end
        local want = tlVal == "1"
        if M.getTopLight(cm) ~= want then
            M.setTopLight(car, cm, want)
            for _, g in ipairs(net.guests()) do
                if g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.car.anim", "toplight=" .. tlVal) end
            end
            log("PT|car dashboard toplight=%s", tlVal)
            lastH = nil
            pcall(hostTick)
        end
        return
    end
    if not isSeated then return end
    -- Smooth real-time key & gearbox animations forwarded during the interaction
    local keyPhase = what:match("^key=(%a+)$")
    if keyPhase and (keyPhase == "start" or keyPhase == "rev" or keyPhase == "cancel" or keyPhase == "on" or keyPhase == "off") then
        M.playKeyAnim(car, cm, keyPhase)
        for _, g in ipairs(net.guests()) do
            if g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.car.anim", "key=" .. keyPhase) end
        end
        log("PT|car dashboard key=%s", keyPhase)
        return
    end
    local gearAnim = what:match("^gear_anim=([01])$") or what:match("^gear_done=([01])$")
    if gearAnim then
        local n = tonumber(gearAnim)
        if cm.MyCarGearBox ~= n and not (M.hostGearTarget == n and now() < (M.hostGearAnimUntil or 0)) then
            M.hostGearTarget, M.hostGearAnimUntil = n, now() + 1.4
            M.playGearAnim(car, n)
            pcall(function() car.VehicleController:SetParkingBrakeActive(n == 1) end)
            lastH = nil
            for _, g in ipairs(net.guests()) do
                if g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.car.anim", "gear=" .. gearAnim) end
            end
            log("PT|car dashboard gear_done=%d", n)
        end
        return
    end
    -- Send final state, not another toggle. Sequence-guarded & target-tracked so rapid spamming converges cleanly!
    local action, value, seqStr = what:match("^(%a+)=([012])@?(%d*)$")
    if action then
        local seq = tonumber(seqStr) or 0
        M.hostCtlSeq = M.hostCtlSeq or {}
        M.hostCtlTarget = M.hostCtlTarget or {}
        local sk = tostring(pc:GetAddress()) .. ":" .. action
        if seq > 0 and seq <= (M.hostCtlSeq[sk] or 0) then return end
        if seq > 0 then M.hostCtlSeq[sk] = seq end
        local n = tonumber(value)
        log("PT|car dashboard %s=%d", action, n)
        if action == "ign" and n ~= 1 and cm.CarIgnitionState ~= n then
            M.playKeyAnim(car, cm, n == 2 and "on" or "off")
        elseif action == "gear" and n < 2 and cm.MyCarGearBox ~= n then
            if not (M.hostGearTarget == n and now() < (M.hostGearAnimUntil or 0)) then
                M.hostGearTarget, M.hostGearAnimUntil = n, now() + 1.4
                M.playGearAnim(car, n)
                pcall(function() car.VehicleController:SetParkingBrakeActive(n == 1) end)
            end
        elseif action == "lights" and n < 2 then
            local cur = cm.CarLightsOn == true
            local ht = M.hostCtlTarget.lights
            if cur ~= (n == 1) and not (ht and ht.val == n and now() - ht.at < 0.6) then
                M.hostCtlTarget.lights = { val = n, at = now() }
                car:ToggleHeadlights()
                lastH = nil
            end
        elseif action == "wipers" and n < 2 then
            local cur = cm.WiperBladesOnOff == true
            local ht = M.hostCtlTarget.wipers
            if cur ~= (n == 1) and not (ht and ht.val == n and now() - ht.at < 0.6) then
                M.hostCtlTarget.wipers = { val = n, at = now() }
                car:ToggleWiperBlades()
                lastH = nil
            end
        end
        return
    end
    if what == "ign" then
        -- 0 off, 1 starting, 2 running: a press while it is starting finishes the start (it read as running and switched the engine off:
        -- "Starting engine" stuck, friend session 2026-11-15)
        local to = cm.CarIgnitionState == 2 and 0 or 2
        M.playKeyAnim(car, cm, to == 2 and "on" or "off")
        log("PT|car ctl ign -> %d now %d", to, cm.CarIgnitionState)
    elseif what == "radio" then
        local r = carRadio(car)
        pcall(function() r.BP_RadioComponent:TogglePlayback() end)
        log("PT|car ctl radio toggled")
    elseif what == "radio_next" or what == "radio_prev" or what == "radio_louder" or what == "radio_quieter" then
        local r = carRadio(car)
        if not r then return end
        local rc = r.BP_RadioComponent
        if what == "radio_next" then rc:ChangeChannel(1)
        elseif what == "radio_prev" then rc:ChangeChannel(-1)
        elseif what == "radio_louder" then rc:VolUp()
        else rc:VolDown() end
    elseif what == "gear" then
        local to = cm.MyCarGearBox == 1 and 0 or 1 -- 0 = Drive, 1 = Park
        M.hostGearTarget, M.hostGearAnimUntil = to, now() + 1.4
        M.playGearAnim(car, to)
        pcall(function() car.VehicleController:SetParkingBrakeActive(to == 1) end)
        log("PT|car ctl gear -> %d now %d", to, cm.MyCarGearBox)
    elseif what == "lights" then
        pcall(function() car:ToggleHeadlights() end)
        log("PT|car ctl lights now %s", tostring(cm.CarLightsOn))
    elseif what == "wipers" then
        pcall(function() car:ToggleWiperBlades() end)
        log("PT|car ctl wipers toggled")
    elseif what == "horn" then
        -- the controller's quick honk: start, end after 0.5 s (a key release is not sent)
        pcall(function() cm:StartHornHonk(FName("Player")) end)
        common.defer(500, function() pcall(function() cm:EndHornHonk(FName("Player")) end) end)
    end
end)

net.on("g.car.hello", function() lastSent = nil end)

-- A character spawned while the host drives is attached by the game to the DRIVER's seat (stuck there, X dropped it through the
-- ground, once launched the car; Steam playtest 2026-10-23 #3, #17). Not seated by us: move it to the passenger seat. Checked every
-- frame: within the old 250 ms a guest respawned into the car body tore off doors, a panel and a wheel (hand play 2026-10-24).
LoopInGameThreadWithDelay(16, function()
    if not safety.active() or common.netMode() ~= "listen" or os.getenv("PT_MUTATE") == "nozonefix" then return end
    pcall(function()
        local car = theCar(true)
        if not car then return end
        for _, pc in ipairs(net.guests()) do
            local char = guestChar(pc)
            local on = char and same(char:GetAttachParentActor(), car)
            if char and exits[char:GetFullName()] and now() - exits[char:GetFullName()].at > 6 then
                finishExit(char, car)
            end
            if char and not on then
                seated[char:GetFullName()] = nil -- left by any path (death, unstick, the game's exit)
                if driverGuest == char:GetFullName() then driverGuest = nil end
            end
            if on and not seated[char:GetFullName()] and not exits[char:GetFullName()] then
                -- Guest was spawned inside the car by the game on zone load: assign the proper free seat immediately
                -- (if host took P to preserve a guest driver, give D; otherwise P) without ejecting the guest.
                local want = (M.prevHostSeat == "P" and M.prevHadGuestDriver) and "D" or "P"
                local free = SPOTS.free(char, want)
                if free then
                    seat(char, car, free)
                    net.toGuest(pc, "g.car.reenter", free)
                    log("PT|car guest attached by game on zone load -> assigned %s", free)
                end
            end
        end
    end)
end)

-- guest ------------------------------------------------------------------------------------------------------------------

-- CarSync v3 runs Dual-Physics Co-Simulation natively inside C++ car_sync.cpp (Frame 10).
-- Chassis + VehicleController + 4 wheels + doors + cosmetics stay simulating real PhysX on BOTH Host and Client!
local function wrap(a) return (a + 180) % 360 - 180 end

-- Cosmetics (bobblehead tap sync + constraint binding) live in car_cosmetics.lua.
local cosmetics = require("car_cosmetics")({
    common = common, net = net, valid = valid, same = same,
    vec = vec, kml = kml, wrap = wrap, theCar = theCar, NONE = NONE,
})

local followed = nil
local function follow(car)
    if not valid(car) then return end
    followed = car:GetFullName()
    M.zoneGraceUntil = now() + 25
    pcall(function()
        if valid(car.Chassis) and not car.Chassis:IsSimulatingPhysics(NONE) then car.Chassis:SetSimulatePhysics(true) end
        if valid(car.VehicleController) then
            car.VehicleController:SetComponentTickEnabled(true)
            car.VehicleController:Wake()
        end
    end)
end

function M.unfollow(car)
    if not valid(car) then return end
    pcall(function()
        if valid(car.Chassis) and not car.Chassis:IsSimulatingPhysics(NONE) then car.Chassis:SetSimulatePhysics(true) end
        if valid(car.VehicleController) then
            car.VehicleController:SetComponentTickEnabled(true)
            car.VehicleController:Wake()
        end
    end)
end
M.follow = function(car) if valid(car) and followed ~= car:GetFullName() then follow(car) end end

-- the guest's own copy of the car and its part actors
local function dedupe(car)
    for _, c in ipairs(localCopies()) do
        local n, att = 0, {}
        pcall(function() c:GetAttachedActors(att, true) end)
        for _, e in ipairs(att) do
            local a = e:get()
            if valid(a) then a:K2_DestroyActor(); n = n + 1 end
        end
        log("PT|car destroying local copy %s (%d parts)", c:GetFullName(), n)
        c:K2_DestroyActor()
    end
    local cm = carManager()
    if cm and not same(cm.NewCarActor, car) then
        cm.NewCarActor = car
        M.lastPartsSig, M.lastPartsCar, M.lastPartsMap, M.lastPartsAt = nil, nil, nil, nil
        pcall(function() car["Update Car MPC"](car) end)
    end
    -- Always rebind BP_Controller_PlayerCar to the host's replicated car after dedupe destroys the local copy!
    -- Otherwise BP_Controller_PlayerCar.PlayerCarReference points to the destroyed copy and LookLeftRight/LookUpDown do nothing.
    local ctrl = first("BP_Controller_PlayerCar_C")
    if valid(ctrl) and not same(ctrl.PlayerCarReference, car) then
        pcall(function()
            ctrl.PlayerCarReference = car
            ctrl:InitializeController()
        end)
        log("PT|car rebound BP_Controller_PlayerCar to host car")
    end
end

-- X8: once the host attached us, hold the replicated offset; the pawn arrives attached but far off its seat
riding = nil
RegisterLoadMapPreHook(function() riding = nil end)

-- Keep a short-lived target while the installed part's component is being created.
local healthTargets = {}
RegisterLoadMapPreHook(function() healthTargets = {} end)
local function retryHealth(name, arch, value, vd)
    local target = { arch = arch, value = value, vd = vd, tries = 0 }
    healthTargets[name] = target
    local function retry()
        if healthTargets[name] ~= target or common.netMode() ~= "client" then return end
        target.tries = target.tries + 1
        local cm, cont = carManager(), equipped()
        local item
        if cont then cont.Slots:ForEach(function(_, e)
            local slot = e:get()
            if slotName(slot) == name then item = itemOf(slot) end
        end) end
        if item and archPath(item) ~= arch then healthTargets[name] = nil; return end
        if not M.slotHeld(name) and item and cm then
            if value ~= nil then M.writeInstProps(item, value, nil, nil) end
            local m = manifestation(cm, name)
            local c = m and propComps(m)
            if m and not (c and valid(c.h)) then
                compCache[m:GetAddress()] = nil
                c = propComps(m)
            end
            if c and valid(c.h) then
                local h = readPart(c)
                if value ~= nil and (not h or math.abs(h - value) > 0.05) then
                    pcall(function() c.h:SetHealth(value) end)
                end
                if vd then
                    writeVisDmg(c.h, vd[1], vd[2], vd[3])
                else
                    pcall(function() c.h:UpdateDamageVisuals() end)
                end
                pcall(function() cm:UpdateAggregateHealth() end)
                local hNow = readPart(c)
                if value == nil or (hNow and math.abs(hNow - value) <= 0.05) then
                    healthTargets[name] = nil
                    return
                end
            end
        end
        if target.tries < 16 then common.defer(250, retry) else healthTargets[name] = nil end
    end
    common.defer(250, retry)
end

-- guest trunk: the grid is the Tier 2/3 upgrade logic's container (OnInstall -> SetNewInventoryTrunk). A fresh map leaves the guest's
-- Inventory_Trunk nil (the part sits in its slot, nothing installs it again: no cells until a rejoin, playtest 2026-11-15), and a swap
-- rebuilds the container under a fill in flight (half the items lost): both rebuild it with the game's call and refill from the host's last state.
do
    local at, tries = -math.huge, 0 -- at most 5 rebuilds per map (a trunk that stays nil for a reason is not rebuilt every 3 s forever)
    RegisterLoadMapPreHook(function() tries = 0 end)
    function M.trunkFix(cm, parts)
        local tier = parts["Internal.InventoryStorageTierThree"] and 3 or parts["Internal.InventoryStorageTierTwo"] and 2
        if not tier or tries >= 5 or os.clock() - at < 3 or os.getenv("PT_MUTATE") == "notrunkfix" then return end
        local im = FindFirstOf("BP_InventoryManager_C")
        local t = im and im.Inventory_Trunk
        if t and t:IsValid() then return end
        at, tries = os.clock(), tries + 1
        local ok, err = pcall(function() cm:UpgradeCarStorageTrunk(tier) end)
        log("PT|car trunk missing: storage tier %d %s", tier, ok and "applied" or tostring(err))
        require("loot").reapply("I:Inventory_Trunk")
    end
end

-- guest: slots whose state the host's message must not overwrite yet: a swap (holdSlot, guestswap.lua) or a repair (healHold, guestact.lua)
M.healHold = {}
function M.slotHeld(name) return (M.holdSlot and M.holdSlot(name)) or (M.healHold[name] ~= nil and M.healHold[name] > os.clock()) end

-- apply the host's state to our own car inventory (the manifestations on the replicated car follow it)
local applyingState = false
local function applyState(data)
    local cm, cont = carManager(), equipped()
    if not cm or not cont then return end
    local car = theCar(false)
    local head, parts, count, n, swing, hostKey, boxes = nil, {}, 0, nil, {}, nil, nil
    local pbLines = {}
    for line in data:gmatch("[^\n]+") do
        local tag = line:sub(1, 2)
        if tag == "P\t" then
            count = count + 1
            pbLines[#pbLines + 1] = line
        elseif tag == "B\t" then
            pbLines[#pbLines + 1] = line
        else
            local f = {}
            for x in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = x end
            if f[1] == "H" then head = f
            elseif f[1] == "C" then hostKey = f[2]
            elseif f[1] == "R" then swing[f[2]] = { vec(tonumber(f[3]), tonumber(f[4]), tonumber(f[5])), { Pitch = tonumber(f[6]), Yaw = tonumber(f[7]), Roll = tonumber(f[8]) } }
            elseif f[1] == "E" then n = tonumber(f[2]) end
        end
    end
    -- a truncated message must never look like "the host has no parts"
    if not head or n ~= count then log("PT|error car state message incomplete"); return end
    wheels.setHostKey(hostKey)
    local carAddr = car and car:GetAddress() or 0
    local partsSig = table.concat(pbLines, "\n")
    local partsSkip = carAddr ~= 0 and partsSig == M.lastPartsSig and carAddr == M.lastPartsCar
        and not next(healthTargets) and (os.clock() - (M.lastPartsAt or 0) < 10)
    if not partsSkip then
        for i = 1, #pbLines do
            local f = {}
            for x in (pbLines[i] .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = x end
            if f[1] == "P" then
                local vb, vi, vr = parseVisDmg(f[8])
                parts[f[2]] = { arch = f[3], h = tonumber(f[4]), f = tonumber(f[5]), b = tonumber(f[6]), se = f[7] or "", vd = { vb, vi, vr } }
            elseif f[1] == "B" then
                boxes = {}
                for slot, c in (f[2] or ""):gmatch("([^,=]+)=(%d+)") do boxes[slot] = tonumber(c) end
            end
        end
        M.seClassCache = M.seClassCache or {}
        local sm = first("BP_StatusEffectManager_C")
        local changed, anyHeld = 0, false
        cont.Slots:ForEach(function(_, e)
            local slot = e:get()
            local name = slotName(slot)
            local want, it = parts[name], itemOf(slot)
            if M.slotHeld(name) then anyHeld = true; return end -- the guest just swapped or repaired this part itself (guestswap.lua, guestact.lua)
            if not want then
                healthTargets[name] = nil
                if it then slot:RemoveAllItems({}); changed = changed + 1; log("PT|car part removed %s", name); if ov.settled() then ov.post("%d car part{s} changed by the host", "info", "carpart") end end
                return
            end
            local curMan = car and manifestation(cm, name) or nil
            if not it or archPath(it) ~= want.arch or (car and not (curMan and same(curMan:GetAttachParentActor(), car))) then
                local arch = archObject(want.arch)
                if not arch then log("PT|error car archetype not found %s", want.arch); return end
                if it then slot:RemoveAllItems({}) end
                local inst = arch:CreateInstance(UEHelpers.GetWorldContextObject(), 0)
                if valid(inst) then M.writeInstProps(inst, want.h, want.f, want.b) end
                slot:SetItem(inst, {})
                it = itemOf(slot)
                changed = changed + 1
                log("PT|car part installed %s %s", name, want.arch)
                -- the part swap alone leaves the old trunk grid; the game's upgrade call rebuilds it
                local tier = tonumber(want.arch:match("IA_Trunk_Storage_Tier(%d)"))
                if tier then
                    local ok, err = pcall(function() cm:UpgradeCarStorageTrunk(tier) end)
                    log("PT|car trunk storage tier %d %s", tier, ok and "applied" or tostring(err))
                    if os.getenv("PT_MUTATE") ~= "notrunkfix" then require("loot").reapply("I:Inventory_Trunk") end
                end
                if ov.settled() then ov.post("%d car part{s} changed by the host", "info", "carpart") end
            end
            if want.h or want.f or want.b then
                local m = manifestation(cm, name)
                local c = m and propComps(m) or nil
                if m and want.h and not (c and valid(c.h)) then
                    compCache[m:GetAddress()] = nil
                    c = propComps(m)
                end
                local h, f, b
                if c then h, f, b = readPart(c) end
                local ih = valid(it) and M.readInstProps(it) or nil
                local needH = want.h and (not h or math.abs(h - want.h) > 0.05 or (ih and math.abs(ih - want.h) > 0.05))
                local needVd = false
                if want.vd then
                    if c and valid(c.h) then
                        if writeVisDmg(c.h, want.vd[1], want.vd[2], want.vd[3]) then changed = changed + 1 end
                    elseif want.vd[1] > 0.005 or want.vd[2] > 0.005 or want.vd[3] > 0.005 then
                        needVd = true
                    end
                end
                if needH or needVd then
                    if want.h and valid(it) then M.writeInstProps(it, want.h, nil, nil) end
                    if want.h and c and valid(c.h) and os.getenv("PT_MUTATE") ~= "healthretryonly" then
                        pcall(function() c.h:SetHealth(want.h) end)
                        pcall(function() c.h:UpdateDamageVisuals() end)
                        changed = changed + 1
                    end
                    retryHealth(name, want.arch, want.h, want.vd)
                else
                    healthTargets[name] = nil
                end
                if want.f and c and valid(c.f) and f and math.abs(f - want.f) > 0.05 then c.f["Set Fuel"](c.f, want.f); changed = changed + 1 end
                if want.b and c and valid(c.b) and b and math.abs(b - want.b) > 0.05 then c.b["Set Battery"](c.b, want.b); changed = changed + 1 end
            else healthTargets[name] = nil end
            -- Sync ALL car part status effects (cracked windshield SE_Cracked, busted/smoking engine,
            -- broken/shorted lights, flat/blown/loose tires, disabled attachments, leaky fuel/battery, etc.).
            if valid(sm) and valid(it) and want.se ~= nil then
                pcall(function()
                    local wantSet = {}
                    for cp in want.se:gmatch("[^,]+") do
                        if cp ~= "" and not cp:find("/Quirks/", 1, true) then wantSet[cp] = true end
                    end
                    local haveSet = {}
                    local curList = sm:GetStatusEffects(it)
                    if curList then
                        for i = 1, #curList do
                            local ef = curList[i]:get()
                            if valid(ef) then
                                local cp = ef:GetClass():GetFullName():gsub("^%S+ ", "")
                                if not cp:find("/Quirks/", 1, true) then
                                    if wantSet[cp] and not haveSet[cp] then
                                        haveSet[cp] = true
                                    else
                                        pcall(function() sm:RemoveStatusEffect(ef) end)
                                        changed = changed + 1
                                        log("PT|car status removed %s %s", name, cp:match("[^/.]+$") or cp)
                                    end
                                end
                            end
                        end
                    end
                    for cp in pairs(wantSet) do
                        if not haveSet[cp] then
                            local cls = M.seClassCache[cp]
                            if not valid(cls) then
                                cls = StaticFindObject(cp)
                                if not valid(cls) then pcall(LoadAsset, cp); cls = StaticFindObject(cp) end
                                if valid(cls) then M.seClassCache[cp] = cls end
                            end
                            if valid(cls) then
                                pcall(function() sm:AddItemStatusEffect(it, cls) end)
                                changed = changed + 1
                                log("PT|car status added %s %s", name, cp:match("[^/.]+$") or cp)
                            end
                        end
                    end
                end)
            end
        end)
        M.lastPartsMap = parts
        M.trunkFix(cm, parts)
        if changed > 0 then
            pcall(function() cm:UpdateAggregateFuel() end)
            pcall(function() cm:UpdateAggregateBattery() end)
            pcall(function() cm:UpdateAggregateHealth() end)
        end
        -- the host's slot boxes (B line; an older host sends none: leave the guest's game alone)
        if boxes and car and os.getenv("PT_MUTATE") ~= "noslotbox" then
            for slot, a in pairs(interactives(car)) do
                pcall(function()
                    local want, c = boxes[slot] or 0, a.Box:GetCollisionEnabled()
                    if c ~= want then a.Box:SetCollisionEnabled(want); log("PT|car slot box %s %d -> %d", slot, c, want) end
                end)
            end
        end
        if carAddr ~= 0 and not anyHeld and not next(healthTargets) then
            M.lastPartsSig, M.lastPartsCar, M.lastPartsAt = partsSig, carAddr, os.clock()
        else
            M.lastPartsSig, M.lastPartsCar, M.lastPartsAt = nil, nil, nil
        end
    elseif M.lastPartsMap then
        M.trunkFix(cm, M.lastPartsMap)
    end
    -- car-level state (respect per-control local hold windows & set echo-proof apply guards for timelines)
    M.ctlHold = M.ctlHold or {}
    M.ctlApplyUntil = M.ctlApplyUntil or {}
    local ign, gear, lights, hb, doors = tonumber(head[2]), tonumber(head[3]), head[4] == "1", head[5] == "1", tonumber(head[6])
    local topLight = head[7] ~= nil and (head[7] == "1") or nil
    local wipers
    if head[8] ~= nil then wipers = head[8] == "1" end
    if car then
        if cm.CarIgnitionState ~= ign and now() > (M.ignAnimUntil or 0) and now() > (M.ctlHold.ign or 0) then
            M.ctlApplyUntil.ign = now() + 0.8
            if M.carBaselineDone then
                M.playKeyAnim(car, cm, ign == 2 and "on" or (ign == 1 and "rev" or "off"))
            else
                pcall(function() car:ManualSetIgnition_NoAnim(ign) end)
            end
        end
        if cm.MyCarGearBox ~= gear and now() > (M.gearAnimUntil or 0) and now() > (M.ctlHold.gear or 0) then
            M.ctlApplyUntil.gear = now() + 0.8
            M.lastObservedGear = gear
            pcall(function() car:ManualActivate_Gearbox(gear, true) end)
            pcall(function() car.VehicleController:SetParkingBrakeActive(gear == 1) end)
        elseif M.lastObservedGear == nil then
            M.lastObservedGear = cm.MyCarGearBox
        end
        if not M.ga.mine then
            pcall(function()
                if car.VehicleController:GetParkingBrakeActive() ~= hb then car.VehicleController:SetParkingBrakeActive(hb) end
            end)
        end
        if topLight ~= nil then
            M.hostTopLight = topLight and 1 or 0
            if M.lastObservedTopLight == nil then M.lastObservedTopLight = M.getTopLight(cm) end
            if now() > (M.ctlHold.toplight or 0) and M.getTopLight(cm) ~= topLight then
                M.ctlApplyUntil.toplight = now() + 1.0
                M.lastObservedTopLight = topLight
                local prevA = applyingState
                applyingState = true
                M.setTopLight(car, cm, topLight)
                applyingState = prevA
            end
        end
        if wipers ~= nil then
            M.hostWipers = wipers and 1 or 0
            if now() > (M.ctlHold.wipers or 0) and (cm.WiperBladesOnOff == true) ~= wipers then
                M.ctlApplyUntil.wipers = now() + 0.9
                M.applyWipers(car)
            end
        end
    end
    M.hostLights = lights and 1 or 0
    if now() > (M.ctlHold.lights or 0) and (cm.CarLightsOn == true) ~= lights then
        M.ctlApplyUntil.lights = now() + 0.9
        if car and M.carBaselineDone then
            local prevA = applyingState
            applyingState = true
            pcall(function() car:ToggleHeadlights() end)
            applyingState = prevA
        end
        if (cm.CarLightsOn == true) ~= lights then
            local prevA = applyingState
            applyingState = true
            pcall(function() cm:SetCarLightsOn(lights) end)
            applyingState = prevA
        end
    end
    M.carBaselineDone = true
    if now() < doorHold then doorHeld = data; return end
    doorHeld = nil
    -- CarSync v3: open doors simulate natively on their PhysX hinges; closed doors swing shut smoothly via AttemptShut
    -- and only fall back to hard re-weld (bWeld=true) if PhysX failed to latch after 750 ms (zero mid-close snaps!).
    local SLOT_BY_IDX = { [0] = "SLOT_FrontLeftDoor", [1] = "SLOT_FrontRightDoor", [2] = "SLOT_RearLeftDoor", [3] = "SLOT_RearRightDoor", [4] = "SLOT_Hood", [5] = "SLOT_Trunk" }
    local dmap = car and doorParts(car) or {}
    for d = 0, 5 do
        local o = {}
        cm:GetDoorState(d, o)
        local want = (doors >> d) & 1 == 1
        local slot = SLOT_BY_IDX[d]
        local part = slot and dmap[slot] or nil
        if o.Open ~= want and not (slot and M.isDoorClosingLocally(slot)) then
            pcall(function()
                local dm = package.loaded.doors
                if dm and dm.setCarDoorApplying then dm.setCarDoorApplying(true) end
                M.localDoorAction = true
                if valid(part) then
                    if want then
                        pcall(function() part:AttemptOpen() end)
                    else
                        pcall(function() part:AttemptShut() end)
                    end
                end
                M.localDoorAction = false
                if dm and dm.setCarDoorApplying then dm.setCarDoorApplying(false) end
                if not want and valid(part) then
                    -- Let ShutImpulse swing and latch smoothly over ~0.3-0.6 s; only force-weld if still simulating after 750 ms.
                    local pLease = common.lease(part)
                    local dIdx = d
                    local dSlot = slot
                    common.defer(750, function()
                        if common.netMode() ~= "client" or M.isDoorClosingLocally(dSlot) then return end
                        local p = common.resolve(pLease)
                        local c2 = carManager()
                        if not (valid(p) and valid(c2)) then return end
                        local o2 = {}
                        c2:GetDoorState(dIdx, o2)
                        if not o2.Open and valid(p.MainMesh) and p.MainMesh:IsSimulatingPhysics(NONE) then
                            pcall(function()
                                local root = valid(p.DefaultSceneRoot) and p.DefaultSceneRoot or p.RootComponent
                                p.MainMesh:SetSimulatePhysics(false)
                                if valid(p.PhysicsConstraint) then pcall(function() p.PhysicsConstraint:BreakConstraint() end) end
                                if valid(root) then pcall(function() p.MainMesh:K2_AttachToComponent(root, NONE, 2, 2, 2, true) end) end
                            end)
                        end
                    end)
                end
                cm:SetDoorState(d, want)
                if want and valid(part) and valid(part.MainMesh) then
                    local k, m = part.PhysicsConstraint, part.MainMesh
                    if valid(k) then k:SetLinearBreakable(false, 0); k:SetAngularBreakable(false, 0) end
                    m:SetCollisionResponseToChannel(2, 0)
                    if not m:IsSimulatingPhysics(NONE) then pcall(function() part:InitializePhysicsConstraint() end) end
                end
            end)
        end
    end
    return
    net.baselineComplete("car")
end

-- guest: its own open/close of the host's car door goes to the host, which runs the same AttemptOpen on its part;
-- the result comes back with the car state
net.on("g.car.door", function(pc, data)
    if common.netMode() ~= "listen" then return end
    local slot, verb = data:match("^([^|]*)|?(.*)$")
    local pawn = valid(pc) and pc.Pawn
    if slot == "SLOT_Hood" and valid(pawn) and same(pawn:GetAttachParentActor(), theCar(true)) then return end
    local shut = verb == "shut"
    local car = theCar(true)
    local part = car and doorParts(car)[slot]
    if not valid(pawn) or not car or dist(pawn:K2_GetActorLocation(), car:K2_GetActorLocation()) > 600 then return end
    if verb ~= "" and verb ~= "shut" then return end
    if not valid(part) then log("PT|car door intent: no door at %s", tostring(slot)); return end
    M.localDoorAction = true
    if shut then
        pcall(function() part:AttemptShut() end)
    else
        pcall(function() part:AttemptOpen() end)
    end
    M.localDoorAction = false
    log("PT|car door intent %s %s applied", slot, shut and "shut" or "open")
end)

net.on("g.car.s", function(_, data)
    if common.netMode() ~= "client" then return end
    applyingState = true
    local ok, err = pcall(applyState, data)
    applyingState = false
    if not ok then log("PT|error car apply %s", tostring(err)) end
end)

net.on("g.car.anim", function(_, data)
    if common.netMode() ~= "client" then return end
    local car, cm = theCar(false), carManager()
    if not (car and cm) then return end
    local tlVal = data:match("^toplight=([01])$")
    if tlVal then
        local want = tlVal == "1"
        M.ctlApplyUntil = M.ctlApplyUntil or {}
        M.ctlApplyUntil.toplight = now() + 1.0
        M.hostTopLight = want and 1 or 0
        M.lastObservedTopLight = want
        if M.getTopLight(cm) ~= want then
            applyingState = true
            M.setTopLight(car, cm, want)
            applyingState = false
        end
        return
    end
    local gVal = data:match("^gear=([01])$")
    if gVal then
        local n = tonumber(gVal)
        if cm.MyCarGearBox ~= n then
            M.gearAnimUntil = now() + 1.4
            applyingState = true
            M.playGearAnim(car, n)
            applyingState = false
        end
        return
    end
    local kPhase = data:match("^key=(%a+)$")
    if kPhase then
        M.ignAnimUntil = now() + ((kPhase == "start" or kPhase == "rev") and 3.0 or 1.2)
        applyingState = true
        M.playKeyAnim(car, cm, kPhase)
        applyingState = false
    end
end)

function M.unlockCamera(pc, me)
    if valid(pc) then
        pcall(function() pc:ResetIgnoreInputFlags() end)
        pcall(function() pc:SetIgnoreLookInput(false) end)
        pcall(function() pc:SetIgnoreMoveInput(false) end)
        pcall(function() pc.bShowMouseCursor = false end)
        pcall(function() StaticFindObject("/Script/UMG.Default__WidgetBlueprintLibrary"):SetInputMode_GameOnly(pc) end)
    end
    if valid(me) and valid(pc) then pcall(function() me:EnableInput(pc) end) end
end

net.on("g.car.reenter", function(_, seat)
    if common.netMode() ~= "client" then return end
    if seat ~= "D" and seat ~= "P" then return end
    M.pendingReenter = seat
    log("PT|car queued native zone reenter -> %s", seat)
end)

local function sendExit()
    local pc = localPC()
    if not (riding and not guestExitingNative and pc and valid(pc.Pawn)) then return end
    local me = pc.Pawn
    local fn = StaticFindObject("/Game/Characters/Player/PDP_MainCharacter.PDP_MainCharacter_C:Exit Car")
    if valid(fn) then fn(me, false, false) end
end

function M.ensureCarCamera(pc, me, car, cm)
    if not (valid(pc) and valid(car)) then return end
    pcall(function()
        if valid(cm) and not same(cm.NewCarActor, car) then cm.NewCarActor = car end
        local ctrls = FindAllOf("BP_Controller_PlayerCar_C") or {}
        if #ctrls == 0 and common.netMode() == "client" then
            -- In wilderness zones BP_Controller_PlayerCar_C is server-only or destroyed with the local car copy; spawn one locally.
            local cls = StaticFindObject("/Game/Systems/Controller/BP_Controller_PlayerCar.BP_Controller_PlayerCar_C")
            if not valid(cls) then pcall(function() cls = LoadAsset("/Game/Systems/Controller/BP_Controller_PlayerCar.BP_Controller_PlayerCar_C") end) end
            if valid(cls) then
                local w = world()
                local gs = UEHelpers.GetGameplayStatics()
                local xf = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
                local sp = gs:FinishSpawningActor(gs:BeginDeferredActorSpawnFromClass(w, cls, xf, 1, nil), xf)
                if valid(sp) then ctrls = { sp } end
            end
        end
        for _, c in ipairs(ctrls) do
            if valid(c) then
                if not M.carCtrlLease or not common.resolve(M.carCtrlLease) then M.carCtrlLease = common.lease(c) end
                c.PlayerCarReference = car
                pcall(function() c:InitializeController() end)
                c.PlayerCarReference = car
                pcall(function() c:SetControllerInput(true) end)
                pcall(function() c:EnableInput(pc) end)
            end
        end
        for _, mc in ipairs(FindAllOf("BP_Controller_MainCharacter_C") or {}) do
            if valid(mc) then pcall(function() mc:SetControllerInput(false) end) end
        end
        if valid(cm) then
            if not same(cm.NewCarActor, car) then cm.NewCarActor = car end
            if cm.PlayerCarState ~= 1 then
                local ok = pcall(function() cm["Set PlayerCarState"](cm, 1) end)
                if not ok then cm.PlayerCarState = 1 end
            end
        end
        car.ViewSnapping = false
        pcall(function() car:AutoControlCameraRelease() end)
        car.IsAutoControlling = false
        car.Camera_AutoControlAmount_target = 0.0
        car.Camera_AutoControlAmount_current = 0.0
        if valid(car.FirstPersonCamera) then pcall(function() car.FirstPersonCamera:SetActive(true, false) end) end
        pcall(function() pc:SetViewTargetWithBlend(car, 0.0, 1, 0.0, false) end)
        M.unlockCamera(pc, me)
        log("PT|car ensureCarCamera (seat=%s ctrls=%d)", tostring(riding and riding.seat or "?"), #ctrls)
    end)
end

function M.onTransitionGo()
    if common.netMode() ~= "client" then return end
    local function reapply()
        if common.netMode() ~= "client" or guestExitingNative then return end
        local pc, car, cm = localPC(), theCar(false), carManager()
        local me = pc and pc.Pawn
        if valid(pc) and valid(me) and valid(car) and same(me:GetAttachParentActor(), car) then
            M.ensureCarCamera(pc, me, car, cm)
            if riding then riding.camReady = true end
        end
    end
    reapply()
    common.defer(350, reapply)
end

net.on("g.car.seatAck", function(_, data)
    if common.netMode() ~= "client" or not riding then return end
    if riding.confirmed or guestExitingNative then return end
    if data == riding.seat then
        riding.confirmed = true
    elseif data == "!" .. riding.seat then
        -- During zone load the engine spawns the guest in D even when the host is in D:
        -- shift seamlessly inside the cabin to the free front seat instead of playing Exit Car!
        local alt = riding.seat == "D" and "P" or "D"
        if now() < (M.zoneGraceUntil or 0) and not remoteOcc:find(alt, 1, true) then
            M.pendingReenter = alt
            log("PT|car seat %s occupied on zone load -> shifting seamlessly to %s", riding.seat, alt)
            return
        end
        ov.post("Seat occupied", "warn", "car.full")
        sendExit()
    end
end)

local hooked = false
M.hookedBP = {}
local function hookAll()
    if hooked then return end
    local allHooked = true
    -- Hook CommandEnterCar on guest so we mute OnRep_ReplicatedMovement|OnRep_AttachmentReplication BEFORE
    -- EnterCarTimeline begins (prevents server replication from snapping the pawn/camera while the car rolls slightly!)
    -- and mark M.enterTimelineUntil so guestTick never aborts the smooth fly-in animation with ensureCarCamera/pendingReenter.
    if not M.hookedBP.enterCar then
        local oken = pcall(RegisterHook, "/Game/Characters/Player/PDP_MainCharacter.PDP_MainCharacter_C:CommandEnterCar", function(self, tp)
            pcall(function()
                if common.netMode() ~= "client" then return end
                local pc = localPC()
                local me = pc and pc.Pawn
                if not (valid(me) and same(self:get(), me)) then return end
                local isTp = tp and tp:get() == true
                if not isTp then
                    M.enterTimelineUntil = now() + 1.25
                    doorHold = math.max(doorHold, now() + 2.5)
                    M.doorLocalUntil = M.doorLocalUntil or {}
                    M.doorLocalUntil["SLOT_FrontLeftDoor"] = math.max(M.doorLocalUntil["SLOT_FrontLeftDoor"] or 0, now() + 2.5)
                    M.doorLocalUntil["SLOT_FrontRightDoor"] = math.max(M.doorLocalUntil["SLOT_FrontRightDoor"] or 0, now() + 2.5)
                end
                if PTNative_Mute then
                    seatMutedAddr = me:GetAddress()
                    pcall(PTNative_Mute, seatMutedAddr, "OnRep_ReplicatedMovement|OnRep_AttachmentReplication")
                end
            end)
        end)
        M.hookedBP.enterCar = oken
        if not oken then allHooked = false end
    end
    -- Hook Exit Car on guest so host detaches immediately BEFORE OnRep_AttachmentReplication can yank the guest back in,
    -- AND hold door sync (doorHold) so car_doors.lua never freezes the exit door shut while AttemptDoorExit() swings it open!
    if not M.hookedBP.exitCar then
        local oke = pcall(RegisterHook, "/Game/Characters/Player/PDP_MainCharacter.PDP_MainCharacter_C:Exit Car", function(self)
            pcall(function()
                if common.netMode() ~= "client" then return end
                local pc = localPC()
                if not (pc and riding and not guestExitingNative and same(self:get(), pc.Pawn)) then return end
                guestExitingNative = true
                guestExitStartedAt = now()
                doorHold = now() + 4.2
                local car = theCar(false)
                if car then
                    -- Guarantee TempSocket_Seat / TempExitLocation / OptionalTriggeringDoorRef match our seat side
                    -- (prevents post-transition first exit through passenger seat from clipping the closed passenger door!)
                    M.applySeatSideSockets(car, pc.Pawn, riding.seat)
                    local slot = (riding and riding.seat == "D") and "SLOT_FrontLeftDoor" or "SLOT_FrontRightDoor"
                    M.doorLocalUntil = M.doorLocalUntil or {}
                    M.doorLocalUntil[slot] = math.max(M.doorLocalUntil[slot] or 0, now() + 4.2)
                    if M.dw.markOpen then M.dw.markOpen(slot) end
                    -- AttemptOpen itself sends the door intent exactly once.
                end
                if PTNative_Mute then
                    seatMutedAddr = pc.Pawn:GetAddress()
                    pcall(PTNative_Mute, seatMutedAddr, "OnRep_ReplicatedMovement|OnRep_AttachmentReplication")
                end
                net.toHost("g.car.nativeSeat", "exit")
                log("PT|car guest native Exit Car started")
            end)
        end)
        M.hookedBP.exitCar = oke
        if not oke then allHooked = false end
    end
    -- Spam-proof cabin switch coalescer: clicking a switch 300x/3s extends local hold immediately
    -- and sends only the final authoritative state (with monotonic seq) at <= 12 Hz, zero echo loops!
    M.ctlHold = M.ctlHold or {}
    M.ctlApplyUntil = M.ctlApplyUntil or {}
    M.ctlQueue = M.ctlQueue or {}
    M.ctlLastSentAt = M.ctlLastSentAt or {}
    M.ctlSeq = M.ctlSeq or 0
    function M.queueCabinCtl(kind, val, holdSec)
        local t = now()
        M.ctlHold[kind] = t + (holdSec or 1.6)
        M.ctlQueue[kind] = val
        if t - (M.ctlLastSentAt[kind] or 0) >= 0.08 then
            M.ctlLastSentAt[kind] = t
            M.ctlQueue[kind] = nil
            M.ctlSeq = M.ctlSeq + 1
            if kind == "gear_done" then
                net.toHost("g.car.ctl", "gear_done=" .. tostring(val))
            else
                net.toHost("g.car.ctl", string.format("%s=%s@%d", kind, tostring(val), M.ctlSeq))
            end
        end
    end
    if not M.ctlFlushLoop then
        M.ctlFlushLoop = true
        LoopInGameThreadWithDelay(80, function()
            if common.netMode() ~= "client" then return end
            local t = now()
            for kind, val in pairs(M.ctlQueue) do
                if t - (M.ctlLastSentAt[kind] or 0) >= 0.08 then
                    M.ctlLastSentAt[kind] = t
                    M.ctlQueue[kind] = nil
                    M.ctlSeq = M.ctlSeq + 1
                    if kind == "gear_done" then
                        net.toHost("g.car.ctl", "gear_done=" .. tostring(val))
                    else
                        net.toHost("g.car.ctl", string.format("%s=%s@%d", kind, tostring(val), M.ctlSeq))
                    end
                end
            end
        end)
    end
    -- Both dashboard interactions and bound keys end in the manager setters (ONLY fire when completed!).
    -- IMPORTANT: UE4SS RegisterHook fires PRE-execution on Blueprint setters, so read arg:get() (the NEW value),
    -- NEVER self:get().Prop (which still holds the OLD value before the setter body runs!).
    for method, action in pairs({
        SetCarLightsOn = "lights", SetWipersOnOffVariable = "wipers",
        SetCarGearBoxState = "gear", SetCarIgnitionState = "ign",
    }) do
        local key = "ctl:" .. action
        if not M.hookedBP[key] then
            M.hookedBP[key] = pcall(RegisterHook, "/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:" .. method, function(self, arg)
                if applyingState or common.netMode() ~= "client" or not M.isRiding() then return end
                if now() < (M.ctlApplyUntil[action] or 0) then return end
                if not same(self:get(), carManager()) then return end
                local value
                if action == "lights" then
                    value = (arg:get() == true) and 1 or 0
                    M.hostLights = value
                elseif action == "wipers" then
                    value = (arg:get() == true) and 1 or 0
                    M.hostWipers = value
                elseif action == "gear" then
                    -- SetCarGearBoxState is a Blueprint function -> UE4SS fires POST-hook (MyCarGearBox is ALREADY updated!).
                    -- Compare against M.lastObservedGear (NEVER self:get().MyCarGearBox, which always equals value here!).
                    value = arg and arg:get() or self:get().MyCarGearBox
                    if value ~= 0 and value ~= 1 then return end
                    if value == M.lastObservedGear then return end
                    M.lastObservedGear = value
                    M.gearAnimUntil = now() + 1.5
                    M.ctlHold.gear = now() + 2.0
                    M.queueCabinCtl("gear_done", value, 2.0)
                    return
                else
                    value = arg:get()
                    if value == 1 or now() < (M.ignAnimUntil or 0) then return end
                end
                M.queueCabinCtl(action, value, 1.6)
            end)
            if not M.hookedBP[key] then allHooked = false end
        end
    end
    if not M.hookedBP.TopLightUpdate then
        -- SetCarTopLightVariable is a Blueprint function (POST-hook in UE4SS, just like SetCarGearBoxState).
        -- Compare against M.lastObservedTopLight so every real toggle broadcasts cleanly with zero echo loops!
        M.hookedBP.TopLightUpdate = pcall(RegisterHook, "/Game/Systems/Managers/BP_CarManager.BP_CarManager_C:SetCarTopLightVariable", function(self, arg)
            if applyingState or M.animApplying or common.netMode() ~= "client" then return end
            if now() < (M.ctlApplyUntil.toplight or 0) then return end
            local cm = carManager()
            if not (valid(cm) and same(self:get(), cm)) then return end
            local ok, want = pcall(function() return (arg ~= nil) and (arg:get() == true) or M.getTopLight(cm) end)
            if not ok then return end
            if want == M.lastObservedTopLight then return end
            M.lastObservedTopLight = want
            M.hostTopLight = want and 1 or 0
            M.queueCabinCtl("toplight", want and 1 or 0, 2.0)
        end)
        if not M.hookedBP.TopLightUpdate then allHooked = false end
    end
    for method, phaseFn in pairs({
        BndEvt__Highlight_Key_K2Node_ComponentBoundEvent_9_OnHighlightInteract__DelegateSignature = function(car)
            -- Post-hook: TL_KeyTurnStart is already reversing on 2->0 (off) or playing forward on 0->start!
            local tl = car.TL_KeyTurnStart
            if valid(tl) and tl:IsReversing() then
                M.keyStarting = false
                return "off"
            elseif valid(tl) and tl:IsPlaying() then
                M.keyStarting = true
                return "start"
            end
        end,
        BndEvt__Highlight_Key_K2Node_ComponentBoundEvent_10_OnHighlightInteract__DelegateSignature = function(_, cm)
            if M.keyStarting and cm.CarIgnitionState == 0 then
                M.keyStarting = false
                return "cancel"
            end
        end,
        IgnitionTurningOn = function() M.keyStarting = true; return "rev" end,
        IgnitionStarted = function() M.keyStarting = false; return "on" end,
    }) do
        if not M.hookedBP[method] then
            M.hookedBP[method] = pcall(RegisterHook, "/Game/Characters/PlayerCar/BP_PlayerCarNew.BP_PlayerCarNew_C:" .. method, function(self)
                if applyingState or common.netMode() ~= "client" or not M.isRiding() then return end
                local car, cm = theCar(false), carManager()
                if not (car and cm and same(self:get(), car)) then return end
                local phase = phaseFn(car, cm)
                if phase then
                    M.ignAnimUntil = now() + ((phase == "start" or phase == "rev") and 3.0 or 1.2)
                    net.toHost("g.car.ctl", "key=" .. phase)
                end
            end)
            if not M.hookedBP[method] then allHooked = false end
        end
    end
    -- Sync manual door/hood/trunk open & shut intents to the host; entry/exit runs 100% natively via PacificTogether.pak!
    for fn, suffix in pairs({ AttemptOpen = "", AttemptShut = "|shut" }) do
        for _, path in ipairs({ DOORBP, HOODBP }) do
            local okd, errd = M.hookedBP[path .. fn], nil
            if not okd then okd, errd = pcall(RegisterHook, path .. fn, function(self)
                pcall(function()
                    if common.netMode() ~= "client" then return end
                    local part, car = self:get(), theCar(false)
                    if not (valid(part) and car and same(part:GetAttachParentActor(), car)) then return end
                    local slot = part.RootComponent.AttachParent:GetFName():ToString()
                    if path == HOODBP and slot ~= "SLOT_Hood" then return end
                    if slot == "SLOT_Hood" and riding then return end
                    local m = part.MainMesh
                    local key = part:GetAddress()
                    if valid(m) and not doorRest[key] and not m:IsSimulatingPhysics(FName("None")) then
                        local l, r = m.RelativeLocation, m.RelativeRotation
                        doorRest[key] = { parent = m.AttachParent, loc = vec(l.X, l.Y, l.Z), rot = { Pitch = r.Pitch, Yaw = r.Yaw, Roll = r.Roll } }
                    end
                    if suffix == "" and M.dw.markOpen then M.dw.markOpen(slot) end
                    if M.localDoorAction or applyingState then return end
                    M.doorLocalUntil = M.doorLocalUntil or {}
                    M.doorLocalUntil[slot] = math.max(M.doorLocalUntil[slot] or 0, now() + 2.0)
                    if suffix == "" or (valid(m) and m:IsSimulatingPhysics(FName("None"))) then doorHold = math.max(doorHold, now() + 1.8) end
                    net.toHost("g.car.door", slot .. suffix)
                end)
            end) end
            M.hookedBP[path .. fn] = okd
            if not okd then allHooked = false; if not M.hookedBP.warned then M.hookedBP.warned = true; log("PT|probe car hook %s not registered yet: %s", fn, tostring(errd)) end end
        end
    end
    hooked = allHooked
end

-- Guest driving (keyboard + analog gamepad), seated hotkeys, junction lift, and steering wheel mirror live in car_drive.lua.
net.on("g.car.horn", function(_, data)
    if common.netMode() ~= "client" then return end
    local cm = carManager()
    if not valid(cm) then return end
    if data == "1" then pcall(function() cm:StartHornHonk(FName("Player")) end)
    else pcall(function() cm:EndHornHonk(FName("Player")) end) end
end)

M.isRiding = function() return riding ~= nil and riding.confirmed and not guestExitingNative end
function M.applyWipers(car)
    local previous = applyingState
    applyingState = true
    pcall(function() car:ToggleWiperBlades() end)
    applyingState = previous
end
require("car_drive")({
    common = common, net = net, M = M, log = log, valid = valid, same = same, first = first,
    localPC = localPC, theCar = theCar, carManager = carManager, toLocal = toLocal, guestChar = guestChar, probe = probe,
    isRiding = M.isRiding,
    getDriverGuest = function() return driverGuest end,
})

local unstickWanted = false
common.onKeybind("unstick", function() unstickWanted = true end)
local function unstick()
    local pc = localPC()
    local me = pc and pc.Pawn
    if not (pc and valid(me)) then return end
    local car, cm = theCar(common.netMode() == "listen"), carManager()
    if valid(car) and same(me:GetAttachParentActor(), car) then
        M.ensureCarCamera(pc, me, car, cm)
    else
        M.unlockCamera(pc, me)
    end
    log("PT|car unstick controls reset")
end

-- ReceiveHit uses the impact normal even on a horizontal run into a
-- stationary windshield. Suppress that event only while supported by our car.
local supportGuard
local function clearSupportGuard()
    if not supportGuard then return end
    local previous = common.resolve(supportGuard)
    if previous and previous.SuppressNextFall then previous.SuppressNextFall = false end
    supportGuard = nil
end
RegisterLoadMapPreHook(function() supportGuard = nil end)
LoopInGameThreadWithDelay(16, function()
    if common.netMode() ~= "client" then clearSupportGuard(); return end
    local pc = localPC()
    local me = pc and pc.Pawn
    local car = theCar(false)
    if not (valid(me) and valid(car)) or riding or guestExitingNative then clearSupportGuard(); return end
    local ok, supported = pcall(function()
        local base = me.BasedMovement.MovementBase
        if not valid(base) or me.CharacterMovement.MovementMode ~= 1 then return false end
        local owner = base:GetOwner()
        if not valid(owner) or not (same(owner, car) or same(owner:GetAttachParentActor(), car)) then return false end
        local bodySpeed = me:GetVelocity()
        local carSpeed = car:GetVelocity()
        return math.abs(bodySpeed.Z) < 70 and carSpeed.X^2 + carSpeed.Y^2 + carSpeed.Z^2 < 50^2
    end)
    if not ok or not supported then clearSupportGuard(); return end
    if not supportGuard and me.SuppressNextFall then return end -- a vanilla suppression already owns this flag
    supportGuard = supportGuard or common.lease(me)
    if supportGuard then me.SuppressNextFall = true end
end)

local function guestTick()
    if doorHeld and now() >= doorHold then
        local held = doorHeld
        doorHeld = nil
        applyingState = true
        local ok, err = pcall(applyState, held)
        applyingState = false
        if not ok then log("PT|error car apply %s", tostring(err)) end
    end
    if unstickWanted then
        unstickWanted = false
        pcall(unstick)
        ov.post("Controls reset", "info", "unstick")
    end
    local car = theCar(false)
    if not car then limitGuestCameraLag(nil); return end
    hookAll()
    local c0 = #localCopies()
    if c0 > 0 then dedupe(car) end
    local cm = carManager()
    if cm and not same(cm.NewCarActor, car) then cm.NewCarActor = car end
    -- Keep BP_Controller_PlayerCar bound to the host's replicated car (cached to avoid 4 Hz FindFirstOf overhead)
    local ctrl = M.carCtrlLease and common.resolve(M.carCtrlLease) or nil
    if not valid(ctrl) and now() - (M.carCtrlScanAt or 0) > 2.0 then
        M.carCtrlScanAt = now()
        ctrl = first("BP_Controller_PlayerCar_C")
        if valid(ctrl) then M.carCtrlLease = common.lease(ctrl) end
    end
    if valid(ctrl) and not same(ctrl.PlayerCarReference, car) then
        pcall(function()
            ctrl.PlayerCarReference = car
            ctrl:InitializeController()
        end)
        log("PT|car rebound BP_Controller_PlayerCar to host car")
    end
    if followed ~= car:GetFullName() then
        follow(car)
    elseif valid(car.Chassis) and not car.Chassis:IsSimulatingPhysics(NONE) then
        -- CarSync v3 keeps Chassis + VehicleController simulating real PhysX at all times!
        pcall(function()
            car.Chassis:SetSimulatePhysics(true)
            if valid(car.VehicleController) then
                car.VehicleController:SetComponentTickEnabled(true)
                car.VehicleController:Wake()
            end
        end)
    end
    local pc = localPC()
    local me = pc and pc.Pawn
    local guestCameraArm
    if valid(me) then
        -- Q00 ends on foot. The guest's local garage load can put its pawn
        -- in the wagon before the replicated spawn reaches the crash site.
        local story = package.loaded.cutscene
        if story and story.wakingOnFoot and story.wakingOnFoot() then
            M.prevGuestSeat, M.pendingReenter = nil,nil
            if same(me:GetAttachParentActor(),car) then
                -- Use the teleport exit (DipToBlack=false, Teleport=true) so
                -- the game also restores the on-foot input stack and ALS state.
                me["Exit Car"](me,false,true)
                if same(me:GetAttachParentActor(),car) then me:K2_DetachFromActor(1,1,1) end
                if valid(cm) and cm.PlayerCarState == 1 then cm["Set PlayerCarState"](cm,0) end
                me:SetActorEnableCollision(true)
                me.CharacterMovement:SetMovementMode(3,0)
                pc:SetViewTargetWithBlend(me,0,0,0,false)
                M.unlockCamera(pc,me)
                log("PT|car discarded Q00 garage seat")
            end
            return
        end
        -- If guest was seated before a map transition (including returning from a run to Garage!) and spawned on foot, re-enter natively
        if M.prevGuestSeat and not M.pendingReenter and not guestExitingNative and not same(me:GetAttachParentActor(), car) then
            local w = world()
            local wn = valid(w) and w:GetFName():ToString() or ""
            if wn ~= "" and wn ~= "RB_MainMenu" then
                local want = M.prevGuestSeat
                local dBusy = remoteOcc:find("D", 1, true) ~= nil
                local pBusy = remoteOcc:find("P", 1, true) ~= nil
                local pick = (want == "D" and not dBusy) and "D" or ((want == "P" and not pBusy) and "P" or (not pBusy and "P" or (not dBusy and "D" or nil)))
                if pick then
                    M.prevGuestSeat = nil
                    M.pendingReenter = pick
                    log("PT|car zone transition: auto-reenter %s (was %s, map=%s)", pick, want, wn)
                end
            end
        end
        -- Seamless seat placement after zone transition (no exit/re-enter animation!)
        if M.pendingReenter and not guestExitingNative then
            local seat = M.pendingReenter
            M.pendingReenter = nil
            M.prevGuestSeat = nil
            pcall(function()
                M.unlockCamera(pc, me)
                local door = doorParts(car)[seat == "D" and "SLOT_FrontLeftDoor" or "SLOT_FrontRightDoor"]
                if same(me:GetAttachParentActor(), car) and valid(cm) and cm.PlayerCarState == 1 then
                    -- Already in native car mode (PlayerCarState == 1): shift seat/camera/exit-handle/sockets in-place!
                    local where = toLocal(car, me:K2_GetActorLocation())
                    me:K2_SetActorRelativeLocation(vec(where.X, SPOTS[seat].Y, where.Z), false, {}, true)
                    M.applySeatSideSockets(car, me, seat)
                    local resolved = {}
                    me:GetCarAttachTransformForCharacter(resolved)
                    if resolved.Transform then me:K2_HandleSetCharacterLocation(resolved.Transform, false, true) end
                    M.applySeatSideSockets(car, me, seat)
                    M.ensureCarCamera(pc, me, car, cm)
                    riding = { car = car:GetFullName(), seat = seat, at = now() }
                    lastNativeSeat = seat
                    net.toHost("g.car.nativeSeat", seat)
                    log("PT|car shifted guest seamlessly in cabin -> %s", seat)
                else
                    -- Pawn is on foot OR raw-attached by replication with PlayerCarState == 0: run native teleport CommandEnterCar!
                    if same(me:GetAttachParentActor(), car) then me:K2_DetachFromActor(1, 1, 1) end
                    local side = seat == "D" and -1 or 1
                    if entryBlockedAddr == me:GetAddress() and PTNative_Unmute then
                        entryBlockedAddr = nil
                        pcall(PTNative_Unmute, me:GetAddress())
                    end
                    M.applySeatSideSockets(car, me, seat)
                    me:K2_SetActorLocation(toWorld(car, vec(0, side * 165, 20)), false, {}, true)
                    me:CommandEnterCar(true, door, false)
                    M.applySeatSideSockets(car, me, seat)
                    M.ensureCarCamera(pc, me, car, cm)
                    common.defer(150, function()
                        local c2, pc2 = theCar(false), localPC()
                        local me2 = pc2 and pc2.Pawn
                        if valid(c2) and valid(me2) and riding and riding.seat == seat then
                            M.applySeatSideSockets(c2, me2, seat)
                        end
                    end)
                    log("PT|car teleport-entered guest on zone load -> %s", seat)
                end
            end)
        end
        softenCarInteraction(me, car)
        protectCarDoors(car)
        syncOccupiedEntry(car, me, remoteOcc:find("D", 1, true) ~= nil, remoteOcc:find("P", 1, true) ~= nil)
        -- Native PacificTogether.pak seating: never mute CommandEnterCar / Exit Car (unless seat is occupied)!
        -- Mute OnRep_ReplicatedMovement + OnRep_AttachmentReplication while seated & exiting so server pawn replication
        -- cannot jitter the camera or teleport the guest back into the car during ExitCarTimeline.
        local attached = same(me:GetAttachParentActor(), car)
        local enteringSmooth = false
        pcall(function() enteringSmooth = valid(me.EnterCarTimeline) and me.EnterCarTimeline:IsPlaying() end)
        local curSeat = ""
        if attached and not guestExitingNative then
            -- The role stays fixed through bumps and pose corrections until the pawn exits.
            curSeat = riding and riding.car == car:GetFullName() and riding.seat
                or (toLocal(car, me:K2_GetActorLocation()).Y > 0 and "P" or "D")
        end
        if curSeat ~= lastNativeSeat then
            lastNativeSeat = curSeat
            if curSeat ~= "" then
                guestExitingNative = false
                riding = { car = car:GetFullName(), seat = curSeat, at = now() }
                if PTNative_Mute then
                    seatMutedAddr = me:GetAddress()
                    pcall(PTNative_Mute, seatMutedAddr, "OnRep_ReplicatedMovement|OnRep_AttachmentReplication")
                end
                net.toHost("g.car.nativeSeat", curSeat)
                log("PT|car guest native seat -> %s", curSeat)
                -- Only recover camera / PlayerCarState=0 when NOT playing a smooth EnterCarTimeline fly-in!
                -- Calling ensureCarCamera or CommandEnterCar(true) during EnterCarTimeline abruptly snaps the camera into the car.
                if not enteringSmooth and now() > (M.enterTimelineUntil or 0) then
                    if valid(cm) and cm.PlayerCarState == 0 and not M.pendingReenter then
                        M.pendingReenter = curSeat
                        log("PT|car attached with PlayerCarState=0 -> triggering native CommandEnterCar(%s)", curSeat)
                    elseif now() < (M.zoneGraceUntil or 0) or not valid(ctrl) or not same(ctrl.PlayerCarReference, car) then
                        M.ensureCarCamera(pc, me, car, cm)
                        riding.camReady = true
                    end
                end
            else
                riding = nil
                if not guestExitingNative then
                    guestExitStartedAt = now()
                    net.toHost("g.car.nativeSeat", "exit")
                end
                guestExitingNative = true
            end
        end
        if riding and not guestExitingNative and attached and not enteringSmooth and now() > (M.enterTimelineUntil or 0) then
            -- Self-heal missing/unbound car camera controller in wilderness zones (e.g. Host=D, Guest=P zone travel).
            -- IMPORTANT: only restore ViewTarget if it's invalid or stuck on the on-foot pawn (me) — NEVER yank the camera
            -- away from BP_Carpart_Internal_GobblerScreen (map zoom), Radio, Computer, or Photo Mode!
            local vt = pc:GetViewTarget()
            local stuckOnPawn = (not valid(vt)) or same(vt, me)
            if (not valid(ctrl) or not same(ctrl.PlayerCarReference, car) or (valid(cm) and cm.PlayerCarState == 1 and stuckOnPawn))
                and (not riding.camHealAt or now() - riding.camHealAt > 1.0) then
                riding.camHealAt = now()
                M.ensureCarCamera(pc, me, car, cm)
            end
        end
        if riding and not riding.confirmed and now() - riding.at > 1 then
            riding.at = now()
            net.toHost("g.car.nativeSeat", riding.seat)
        end
        M.recoverPassengerLook(pc, me, car, cm)
        if (curSeat == "P" or curSeat == "D") and not enteringSmooth and now() > (M.enterTimelineUntil or 0)
            and same(pc:GetViewTarget(), car) and valid(car.FirstPersonCamera) and car.FirstPersonCamera:IsActive() then
            guestCameraArm = car.SpringArm_CameraCalc
        end
        -- Finish native exit once ExitCarTimeline completes (detached AND Walking mode 1), or safety timeout after 4s
        if guestExitingNative then
            if not attached then
                local mode = 0
                pcall(function() mode = me.CharacterMovement.MovementMode end)
                -- Mode 1 = Walking, Mode 3 = Falling (stepping onto floor) — both mean ExitCarTimeline finished!
                if mode == 1 or mode == 3 or now() - guestExitStartedAt > 2.2 then
                    guestExitingNative = false
                    local loc = me:K2_GetActorLocation()
                    net.toHost("g.car.nativeSeat", string.format("|%.1f|%.1f|%.1f", loc.X, loc.Y, loc.Z))
                    local addr = seatMutedAddr
                    seatMutedAddr = nil
                    if addr and PTNative_Unmute then
                        common.defer(500, function()
                            if not riding and not guestExitingNative and entryBlockedAddr ~= addr and valid(me) and me:GetAddress() == addr then pcall(PTNative_Unmute, addr) end
                        end)
                    end
                    log("PT|car guest native exit landed at %.0f,%.0f,%.0f", loc.X, loc.Y, loc.Z)
                end
            elseif now() - guestExitStartedAt > 4.0 then
                guestExitingNative = false
            end
        end
    end
    limitGuestCameraLag(guestCameraArm, guestCameraArm and riding and riding.seat == "D" and car or nil)
    if helloFor ~= car:GetFullName() then
        helloFor = car:GetFullName()
        net.toHost("g.car.hello")
    end
end

LoopInGameThreadWithDelay(250, function()
    local mode = common.netMode()
    local ok, err
    if mode ~= "client" and guestCameraLag then limitGuestCameraLag(nil) end
    if mode == "client" then ok, err = pcall(guestTick)
    elseif mode == "listen" then ok, err = pcall(hostTick)
    else
        riding, helloFor, followed = nil, nil, nil
        return
    end
    if not ok then log("PT|error car tick %s", tostring(err)) end
end)
-- Car doors, hood and trunk physics swing replication live in car_doors.lua.
require("car_doors")({
    common = common, net = net, M = M, log = log, valid = valid, vec = vec, kml = kml, now = now,
    theCar = theCar, doorsOf = doorsOf, doorSwung = doorSwung,
    hostKey = wheels.hostKey,
    getDoorHold = function() return doorHold end,
    getSwingUntil = function() return swingUntil end,
    swingFor = swingFor, hostTick = hostTick,
})

M.exit = sendExit
M.unstick = function() unstickWanted = true end -- guestui.lua: second key and console command
-- for guestact.lua / guestauth.lua (the guest's car work, doors, and ARC)
M.theCar, M.carManager, M.equipped, M.itemOf, M.slotName, M.doorsOf = theCar, carManager, equipped, itemOf, slotName, doorsOf
M.manifestation, M.propComps, M.readPart = manifestation, propComps, readPart
return M
