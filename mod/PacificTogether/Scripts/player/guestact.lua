-- The guest works on the car and uses the ARC (C5, W11, D13, D22). The guest's own game runs the interaction (tool in hand,
-- ARC screen); what it does to the car is turned into an intent, the HOST applies it to its real car with the game's own
-- functions, and car.lua's state message shows the result on both sides. Item consumption stays in the guest's backpack.
--   g.act.heal  slot amount        repair putty on a part (BP_Tool_Target_Consumable_PatchKit:PatchPart)
--   g.act.fuel  slot class amount  fuel can into / out of the car (BP_FuelableComponent:TransferFuel), amount < 0 = siphoned
--   g.act.bat   slot amount        battery charger on a part (BP_Tool_Target_Consumable_ChargeBattery_Base:ChargeBattery)
--   g.act.gate  portal             gateway summon at the ARC (screen part OnExitUseComplete)
--   g.act.anchor archetype         anchor deposited into the ARC (Gobbler AddingAnchorCompleteLogic)
-- Part install/remove is the same container the state message mirrors; the guest's own changes are overwritten by the host's state.
-- Inert outside a session (Q7).
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local car = require("car")
local log = common.log
local ov = require("overlay")

local M = {}
if os.getenv("PT_MUTATE") == "noguestact" or not car.theCar then
    log("PT|guestact disabled")
    return M
end

local COMP = "/Game/Gameplay/Inventory/GenericItemProperties/Components/"
local TOOLS = "/Game/Gameplay/Inventory/Items/Tools/"
local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function same(a, b) return valid(a) and valid(b) and a:GetFullName() == b:GetFullName() end
local function try(what, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("PT|error guestact %s %s", what, tostring(err)) end
end
local function now() return os.clock() end

local function slotOf(actor)
    local cm, cont = car.carManager(), car.equipped()
    if not (valid(actor) and cm and cont) then return end
    local found
    cont.Slots:ForEach(function(_, e)
        local slot = e:get()
        if not found and car.itemOf(slot) then
            local name = car.slotName(slot)
            if same(car.manifestation(cm, name), actor) then found = name end
        end
    end)
    return found
end
local function fuelComps(m) -- every fuelable component of a part (the gas cap passes fuel on to the tanks)
    local r = {}
    for _, x in ipairs(m:K2_GetComponentsByClass(StaticFindObject(COMP .. "BP_FuelableComponent.BP_FuelableComponent_C"))) do r[#r + 1] = x:get() end
    return r
end
local function fuelOf(c)
    local t = { {}, {}, {}, {}, {}, {}, {} }
    c:GetFuelStatus(t[1], t[2], t[3], t[4], t[5], t[6], t[7])
    return t[1].Fuel
end
-- the car part (slot name) a component belongs to, nil for a component that is not on the car (the can in the backpack)
local function carSlotOf(comp)
    local owner = comp:GetOwner()
    return valid(owner) and slotOf(owner) or nil
end

-- host: apply intents -----------------------------------------------------------------------------------------------------

local function split(s) local t = {} for x in (s .. "\t"):gmatch("([^\t]*)\t") do t[#t + 1] = x end return t end
local function hostCar() return common.netMode() == "listen" and safety.active() end

local function partComps(slot)
    local cm = car.carManager()
    local m = cm and car.manifestation(cm, slot)
    return m, m and car.propComps(m)
end

net.on("g.act.heal", function(pc, data)
    if not hostCar() then return end
    local f = split(data)
    local m, c = partComps(f[1])
    local amount = tonumber(f[2])
    if c and c.h and amount and amount > 0 and amount < 1000 then
        c.h:HealDamage(amount, false, {}, {}, {})
        log("PT|act heal %s %.2f", f[1], amount)
        ov.post(ov.nameOf(pc) .. " repaired " .. f[1]:match("[^%.]+$"), "good", "act.heal")
    end
end)

net.on("g.act.fuel", function(pc, data)
    if not hostCar() then return end
    local f = split(data)
    local cm = car.carManager()
    local m = cm and car.manifestation(cm, f[1])
    local amount = tonumber(f[3])
    if not (m and amount and math.abs(amount) < 1000) then return end
    for _, c in ipairs(fuelComps(m)) do
        if c:GetClass():GetFName():ToString() == f[2] then
            if amount > 0 then c["Give Fuel"](c, amount, {}, {}) else c["Take Fuel"](c, -amount, {}, {}) end
            log("PT|act fuel %s %.2f", f[1], amount)
            ov.post(ov.nameOf(pc) .. (amount > 0 and " refuelled " or " siphoned fuel from ") .. f[1]:match("[^%.]+$"), "good", "act.fuel")
            return
        end
    end
end)

net.on("g.act.bat", function(pc, data)
    if not hostCar() then return end
    local f = split(data)
    local m, c = partComps(f[1])
    local amount = tonumber(f[2])
    if c and c.b and amount and amount > 0 and amount < 1000 then
        local t = { {}, {}, {}, {}, {} }
        c.b:GetBatteryStatus(t[1], t[2], t[3], t[4], t[5])
        -- Set Battery does not clamp
        c.b["Set Battery"](c.b, math.min(t[1].BATTERY + amount, t[2]["Battery Capacity"] or math.huge))
        pcall(function() car.carManager():UpdateAggregateBattery() end)
        log("PT|act battery %s %.2f", f[1], amount)
        ov.post(ov.nameOf(pc) .. " charged " .. f[1]:match("[^%.]+$"), "good", "act.bat")
    elseif m and amount and amount > 0 and amount < 1000 and f[1]:find("ChargePort", 1, true) and os.getenv("PT_MUTATE") ~= "nojumper" then
        -- the charge port owns no battery: the game's ModifyBattery charges every battery through the car manager
        car.carManager():ChargeAllBatteries(amount, {}, {})
        log("PT|act battery %s %.2f (all batteries)", f[1], amount)
        ov.post(ov.nameOf(pc) .. " charged the car", "good", "act.bat")
    else
        log("PT|act battery refused %s %s (no battery part)", tostring(f[1]), tostring(f[2]))
    end
end)

-- the gateway: the ARC screen's own gate (charged, able to choose) is checked here because the guest's UI is not trusted
net.on("g.act.gate", function(pc, data)
    if not hostCar() then return end
    local screen, sm
    for _, o in ipairs(FindAllOf("BP_Carpart_Internal_GobblerScreen_C") or {}) do if valid(o) then screen = o break end end
    for _, o in ipairs(FindAllOf("BP_StormManager_C") or {}) do if valid(o) then sm = o break end end
    if not (screen and sm) then log("PT|act gate: no ARC screen or storm manager"); return end
    if not screen.AbleToChooseExit then log("PT|act gate refused (ARC not charged or exit already chosen)"); return end
    local p = common.findPortal(data)
    if not p then log("PT|act gate: no portal at %s", data) return end
    sm["Select Exit Portal Actor"](sm, p)
    log("PT|act gate selected %s (%s)", data, p:GetFName():ToString())
    ov.post(ov.nameOf(pc) .. " summoned the gateway", "good")
end)

local anchorAt = {} -- guest controller address -> os.clock() of its last deposit
local arcReplaying = false
local guestArcReplayUntil = 0
local lastGuestAnchorSent = -99
local guest, arcHost
RegisterLoadMapPreHook(function() anchorAt, arcReplaying, guestArcReplayUntil, lastGuestAnchorSent = {}, false, 0, -99 end)

net.on("g.act.anchor", function(pc, data)
    if not hostCar() then return end
    -- the item goes into the bank (permanent energy): only anchor items, one deposit per guest per 2 s
    if type(data) ~= "string" or #data > 300 or not data:find("^/Game/Gameplay/Inventory/Items/Resources/Anchor/[%w_/]+%.IA_Resource_Anchor[%w_]*$") then
        log("PT|act anchor refused %s", tostring(data):sub(1, 120)); return
    end
    local who = pc and pc:GetAddress() or 0
    if os.clock() - (anchorAt[who] or -10) < 2 then log("PT|act anchor refused (too soon)"); return end
    anchorAt[who] = os.clock()
    local gob
    for _, o in ipairs(FindAllOf("BP_Carpart_Internal_Gobbler_C") or {}) do if valid(o) then gob = o break end end
    local arch = StaticFindObject(data)
    if not valid(arch) then pcall(LoadAsset, data); arch = StaticFindObject(data) end
    if not (gob and valid(arch)) then log("PT|act anchor: no gobbler or archetype %s", data); return end
    local okInst, inst = pcall(function() return arch:CreateInstance(UEHelpers.GetWorldContextObject(), 0) end)
    if not (okInst and inst) then log("PT|act anchor: no instance of %s", data); return end
    -- the game's own deposit: the anchor item goes into the ARC's anchor inventory (OnSlotItemAdded -> AnchorAdded immediately!),
    -- where the post-run deposit banks it as garage energy. Suppress echo to the sending guest; relay visual FX to other guests!
    local banked = false
    arcReplaying = true
    if os.getenv("PT_MUTATE") ~= "noanchorbank" then
        banked = pcall(function()
            local o = {}
            FindFirstOf("BP_InventoryManager_C"):GetAnchorInventories(o)
            if not o.GobblerInventory:AddItem(inst, true) then error("full") end
        end)
    end
    if not banked then pcall(gob.AnchorAdded, gob, nil, inst) end
    arcReplaying = false
    for _, g in ipairs(net.guests()) do
        if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.act.arcfx", data) end
    end
    common.defer(250, function() if hostCar() then pcall(arcHost) end end)
    common.defer(3200, function() if hostCar() then pcall(arcHost) end end)
    log("PT|act anchor %s banked=%s (0 ms)", data, tostring(banked))
    ov.post(ov.nameOf(pc) .. " deposited an anchor", "good")
end)

-- Guest replays the exact native ARC insertion animation (gears, glowing sphere dissolve, VFX, light, audio) when Host or another guest deposits!
net.on("g.act.arcfx", function(_, data)
    if not guest() then return end
    if type(data) ~= "string" or not data:find("^/Game/Gameplay/Inventory/Items/Resources/Anchor/") then return end
    local gob
    for _, o in ipairs(FindAllOf("BP_Carpart_Internal_Gobbler_C") or {}) do if valid(o) then gob = o break end end
    local arch = StaticFindObject(data)
    if not valid(arch) then pcall(LoadAsset, data); arch = StaticFindObject(data) end
    if not (valid(gob) and valid(arch)) then return end
    local okInst, inst = pcall(function() return arch:CreateInstance(UEHelpers.GetWorldContextObject(), 0) end)
    if not (okInst and valid(inst)) then return end
    arcReplaying = true
    guestArcReplayUntil = os.clock() + 5.0
    pcall(gob.AnchorAdded, gob, nil, inst)
    arcReplaying = false
    log("PT|act guest replayed ARC anchor dissolve %s", data:match("[^.]+$") or data)
end)

-- ARC energy: the host's charge (Gobbler item properties) and the screen's "charged" flag are mirrored once a second, so the guest's
-- screen shows the energy and lets the guest pick a gateway; deposits are intents (g.act.anchor)
local IP_GOBBLER = "/Game/Gameplay/Inventory/Items/Car/Internal/Gobbler/IP_Gobbler.IP_Gobbler"
local function bits(x) return (string.unpack("<i4", string.pack("<f", x))) end -- SetItemProperty takes the float's raw bits
local function arcState()
    local cm, screen = car.carManager(), nil
    for _, o in ipairs(FindAllOf("BP_Carpart_Internal_GobblerScreen_C") or {}) do if valid(o) then screen = o break end end
    local widget
    for _, o in ipairs(FindAllOf("UMG_GobblerScreen_C") or {}) do if valid(o) then widget = o break end end
    if not (cm and screen) then return end
    local has, item, man = {}, {}, {}
    cm:GetGobblerItem(has, item, man)
    return screen, widget, has.HasItem and item.Item or nil
end
local lastArc, arcAt = nil, 0
arcHost = function()
    local screen, widget = arcState()
    if not screen then return end
    local c, m = {}, {}
    screen:GetAnchorCharge(c, m)
    local s = string.format("%.3f\t%.3f\t%d", c.CurrentCharge, m.MaxCharge, (widget and widget.Charged) and 1 or 0)
    if s ~= lastArc or os.clock() - arcAt > 3 then
        lastArc, arcAt = s, os.clock()
        net.toGuests("g.act.arc", s)
    end
end
net.on("g.act.arc", function(_, data)
    if common.netMode() ~= "client" then return end
    local f = split(data)
    local screen, widget, inst = arcState()
    if not (screen and inst) then return end
    local lib = StaticFindObject("/Script/PenDriverInventory.Default__InventoryBlueprintLibrary")
    local ip = StaticFindObject(IP_GOBBLER)
    local c, m = {}, {}
    screen:GetAnchorCharge(c, m)
    if math.abs(c.CurrentCharge - tonumber(f[1])) > 0.01 then lib:SetItemProperty(ip, inst, FName("CurrentCharge"), bits(tonumber(f[1]))) end
    if math.abs(m.MaxCharge - tonumber(f[2])) > 0.01 then lib:SetItemProperty(ip, inst, FName("MaxCharge"), bits(tonumber(f[2]))) end
    if widget and (widget.Charged and 1 or 0) ~= tonumber(f[3]) then widget.Charged = f[3] == "1" end
end)

-- guest: hooks on the game's effect points -------------------------------------------------------------------------------------

guest = function() return common.netMode() == "client" and safety.active() end

-- UE4SS runs these hooks after the Blueprint function has returned, so out parameters hold the result. A heal or charge is
-- first noted by the component's own function and sent only when the tool that does it confirms (the guest's own car systems
-- and garage stations call the same functions and are not the guest's work).
local noted = {}
local function note(kind, comp, amount)
    local slot = carSlotOf(comp)
    if slot and amount and amount > 0.005 then noted[#noted + 1] = { kind = kind, slot = slot, amount = amount, at = now() } end
end
local function confirm(kind, actor)
    local slot = slotOf(actor)
    local keep, t = {}, now()
    for _, n in ipairs(noted) do
        if n.kind == kind and n.slot == slot and t - n.at < 0.5 then
            log("PT|act send %s %s %.3f", kind, slot, n.amount)
            net.toHost("g.act." .. kind, slot .. "\t" .. n.amount)
        elseif t - n.at < 0.5 then
            keep[#keep + 1] = n
        end
    end
    noted = keep
end

-- the real repair putty spawns a paste actor that heals its target over time (HealthComp.HealDamage); PatchPart is not on that path
-- the blowtorch (BP_Tool_Target_Healer_Basic) and the repair tools of the cure family heal their TargetedActor the same way
local function healsWith(comp)
    for _, p in ipairs(FindAllOf("BP_ToolSpawn_PatchKitPaste_C") or {}) do
        if valid(p) and same(p.HealthComp, comp) then return p, "HealthComp", comp end
    end
    local owner = comp:GetOwner()
    for _, class in ipairs({ "BP_Tool_Target_Healer_Basic_C", "BP_BaseStatusEffectCureManifestation_C" }) do
        for _, t in ipairs(FindAllOf(class) or {}) do
            if valid(t) and same(t.TargetedActor, owner) then return t, "TargetedActor", owner end
        end
    end
end
-- the lookups cost three object scans: cached per component for 0.5 s; the heals of a tool tick are summed per target and sent every 200 ms
local healCache, healPend = {}, {} -- comp address -> { ok, slot, id, at }; "slot|id" key -> { msg, data key, amount }
local function pasteHeal(comp, amount)
    local addr, t = comp:GetAddress(), now()
    local c = healCache[addr]
    if not c or t - c.at > 0.5 then
        local tool, field, target = healsWith(comp)
        c = { ok = tool ~= nil, tool = tool, field = field, target = target, at = t }
        if c.ok then
            c.slot = carSlotOf(comp)
            if not c.slot then c.id = require("loot").idOf(comp:GetOwner()) end
        end
        healCache[addr] = c
    end
    -- the lookup is cached, but the tool must still be aimed at the component now (a heal by anything else does not count)
    if not c.ok or not (valid(c.tool) and same(c.tool[c.field], c.target)) then return end
    if not (c.slot or c.id) then return end -- neither a car part nor a wreck part: the old note path decides
    if amount and amount > 0.005 then
        local key = c.slot or c.id
        local e = healPend[key] or { slot = c.slot, id = c.id, amount = 0 }
        e.amount, healPend[key] = e.amount + amount, e
    end
    return true
end
local function flushHeals()
    for key, e in pairs(healPend) do
        if e.slot then
            log("PT|act send heal %s %.3f (tool)", e.slot, e.amount)
            -- the intent waits for the zone baseline (net.lua held): until the host has applied it, its state would undo the repair here
            if os.getenv("PT_MUTATE") ~= "healholdoff" then car.healHold[e.slot] = os.clock() + 4 + (net.lifecycle() == "active" and 0 or 60) end
            net.toHost("g.act.heal", e.slot .. "	" .. e.amount)
        else
            log("PT|act send heal wreck %s %.3f", e.id, e.amount)
            net.toHost("g.parts.heal", e.id .. "	" .. e.amount)
        end
    end
    healPend = {}
    for addr, c in pairs(healCache) do if now() - c.at > 2 then healCache[addr] = nil end end
end
local function healNote(self, _, _, healed)
    if not guest() then return end
    local comp, amount = self:get(), healed:get()
    if os.getenv("PT_MUTATE") == "noguestparts" or not pasteHeal(comp, amount) then note("heal", comp, amount) end
end
local function chargeNote(self, _, charged)
    if guest() then note("bat", self:get(), charged:get()) end
end
local function healHook(self)
    if guest() then confirm("heal", self:get().TargetedActor) end
end
local function batHook(self)
    if not guest() then return end
    local t = self:get()
    local actor = t.TargetedActor
    -- the jumper on the charge port: on the guest the charge never reaches a battery component (no chargeNote, guestact port
    -- check failed 2026-11-17), so the jumper's own charge amount goes to the host's g.act.bat (ChargeAllBatteries there)
    -- by the actor's class: the guest's slot lookup (car.equipped) missed the port now and then
    if os.getenv("PT_MUTATE") ~= "noportask" and valid(actor) and actor:GetClass():GetFName():ToString():find("ChargePort", 1, true) then
        local o = {}
        local ok = pcall(function() t.BP_BatteryChargerComponent:GetChargeAmount(o) end)
        local amount = tonumber(o.Amount) or 0
        log("PT|act send bat Internal.ChargePort %.3f (port, read=%s)", amount, tostring(ok))
        if amount > 0.005 then net.toHost("g.act.bat", "Internal.ChargePort\t" .. amount) end
        return
    end
    confirm("bat", actor)
end

local function fuelHook(self, src, dst, _, moved)
    if not guest() then return end
    local s, d, amount = src:get(), dst:get(), moved:get()
    local ss, ds = carSlotOf(s), carSlotOf(d)
    -- exactly one side is the car; the other one is the can the guest carries
    if (ss == nil) == (ds == nil) or not amount or amount <= 0.0001 then return end
    local slot, cc, sign = ds, d, 1 -- from the can into the car
    if ss then slot, cc, sign = ss, s, -1 end -- siphoned out of the car
    log("PT|act send fuel %s %.3f", slot, sign * amount)
    net.toHost("g.act.fuel", slot .. "\t" .. cc:GetClass():GetFName():ToString() .. "\t" .. sign * amount)
end

-- the hook runs after OnExitUseComplete, which would already have summoned locally: the guest's screen never may choose on its own
local function holdGate()
    for _, o in ipairs(FindAllOf("BP_Carpart_Internal_GobblerScreen_C") or {}) do
        if valid(o) and not o.ExitSelected and o.AbleToChooseExit then o.AbleToChooseExit = false end
    end
end
local function gateHook(self, portal)
    if not guest() then return end
    local name = common.portalKey(portal:get())
    log("PT|act gate intent %s", name)
    net.toHost("g.act.gate", name)
end

local function anchorArchPath(inst)
    if not valid(inst) or not valid(inst.Archetype) then return nil end
    local p = inst.Archetype:GetFullName():match("^%S+ ([^%.]+)")
    if not p then return nil end
    return p .. "." .. p:match("([^/]+)$")
end

-- Frame-0 ARC anchor insertion hook (BOTH Host and Guest!): eliminates the 3 s delay Guest -> Host and plays full animation Host -> Guest!
local function anchorStartHook(self, _, inst)
    if arcReplaying then return end
    local p = anchorArchPath(inst:get())
    if not p then return end
    if guest() then
        if os.clock() < guestArcReplayUntil then return end
        lastGuestAnchorSent = os.clock()
        log("PT|act anchor start intent (0 ms) %s", p)
        net.toHost("g.act.anchor", p)
    elseif hostCar() and #net.guests() > 0 then
        log("PT|act host anchor start broadcast (0 ms) %s", p)
        net.toGuests("g.act.arcfx", p)
        common.defer(3200, function() if hostCar() then pcall(arcHost) end end)
    end
end

local function anchorHook(self, inst)
    if not guest() or arcReplaying or os.clock() < guestArcReplayUntil then return end
    if os.clock() - lastGuestAnchorSent < 6.0 then return end -- already sent on AnchorAdded (frame 0)
    local p = anchorArchPath(inst:get())
    if not p then return end
    lastGuestAnchorSent = os.clock()
    log("PT|act anchor fallback intent %s", p)
    net.toHost("g.act.anchor", p)
end

-- story pickups (Q01 radio bits, scanned by grabbing): the guest's grab is an intent, the host's copy runs the game's own grab so its quest counts
local BITS = "/Game/Gameplay/Inventory/Items/Narrative/RadioStation/BP_Resource_Narrative_Q01_RadioBitsGrabbable.BP_Resource_Narrative_Q01_RadioBitsGrabbable_C"
local function grabHook(self)
    if not guest() then return end
    local name = self:get():GetFName():ToString()
    log("PT|act grab intent %s", name)
    net.toHost("g.act.grab", name)
end
net.on("g.act.grab", function(pc, data)
    if not hostCar() then return end
    for _, o in ipairs(FindAllOf("BP_Resource_Narrative_Q01_RadioBitsGrabbable_C") or {}) do
        if valid(o) and o:GetFName():ToString() == data then
            local first = not o.SuccessfullyGrabbed -- both grab hooks may send: one toast
            if first then pcall(o.ShortGrabComplete, o, {}) end
            log("PT|act grab %s grabbed=%s", data, tostring(o.SuccessfullyGrabbed))
            if first then ov.post(ov.nameOf(pc) .. " picked up a story item", "good") end
            return
        end
    end
    log("PT|act grab: no pickup %s", data)
end)

local HOOKS = {
    { BITS .. ":ShortGrabComplete", grabHook },
    { BITS .. ":Long Grab Complete", grabHook },
    { TOOLS .. "PatchKit/BP_Tool_Target_Consumable_PatchKit.BP_Tool_Target_Consumable_PatchKit_C:PatchPart", healHook },
    { TOOLS .. "BatteryCharger/Consumable/BP_Tool_Target_Consumable_ChargeBattery_Base.BP_Tool_Target_Consumable_ChargeBattery_Base_C:ChargeBattery", batHook },
    { COMP .. "BP_FuelableComponent.BP_FuelableComponent_C:TransferFuel", fuelHook },
    { COMP .. "BP_HealthComponent.BP_HealthComponent_C:HealDamage", healNote },
    { COMP .. "BP_BatteryComponent.BP_BatteryComponent_C:ChargeBattery", chargeNote },
    { "/Game/Gameplay/Inventory/Items/Car/Internal/Gobbler/BP_Carpart_Internal_GobblerScreen.BP_Carpart_Internal_GobblerScreen_C:OnExitUseComplete", gateHook },
    { "/Game/Gameplay/Inventory/Items/Car/Internal/Gobbler/BP_Carpart_Internal_Gobbler.BP_Carpart_Internal_Gobbler_C:AnchorAdded", anchorStartHook },
    { "/Game/Gameplay/Inventory/Items/Car/Internal/Gobbler/BP_Carpart_Internal_Gobbler.BP_Carpart_Internal_Gobbler_C:AddingAnchorCompleteLogic", anchorHook },
}
local done = {}
local function hookAll()
    for i, h in ipairs(HOOKS) do
        if not done[i] then
            local fn = h[2]
            -- the Blueprint may not be loaded yet: retried every tick
            local ok = pcall(RegisterHook, h[1], function(...)
                local ok2, err = pcall(fn, ...)
                if not ok2 then log("PT|error guestact hook %d %s", i, tostring(err)) end
            end)
            if ok then done[i] = true; log("PT|guestact hooked %d", i) end
        end
    end
end

-- Re-evaluate the native insert interaction after the guest's hand or
-- receiver changes. Leave aim, reach, door checks and deposit to the game.
local arcFocus
local function refreshAnchor()
    local pc=UEHelpers.GetPlayerController()
    local pawn=valid(pc) and pc.Pawn
    if not valid(pawn) or pawn:GetClass():GetFName():ToString()~="PDP_MainCharacter_C" then arcFocus=nil;return end
    local hand={}
    pawn:GetActiveHandItem(false,hand)
    local item=hand["Hand Item"]
    if not valid(item) or not valid(item.Instance) or not valid(item.Instance.Archetype)
        or not item.Instance.Archetype:GetFName():ToString():match("^IA_Resource_Anchor_") then
        arcFocus=nil
        return
    end
    local arc=common.first("BP_Carpart_Internal_Gobbler_C")
    if not arc or arc.Gobbling or not valid(arc.Highlight) then arcFocus=nil;return end
    local key=common.identity(arc)..":"..common.identity(item)
    local highlight=arc.Highlight
    if arcFocus==key and highlight:IsActive() then return end
    local inventory=common.first("BP_InventoryManager_C")
    local hm=common.first("BP_HighlightManager_C")
    if not inventory or not hm then return end
    local out={}
    inventory:GetAnchorInventories(out)
    if not valid(out.GobblerInventory) then return end
    local external=arc.BP_InventoryContainerComponent_ExternalInventory
    if valid(external) and not same(external.Container,out.GobblerInventory) then
        external.Container=out.GobblerInventory
    end
    if not arc:K2_ShouldHighlight(highlight) then return end
    if not highlight:IsActive() then highlight:SetActive(true,false) end
    hm["Refresh Highlight"](hm,highlight)
    arcFocus=key
end
RegisterLoadMapPreHook(function() arcFocus=nil end)

-- slow on purpose: every call here walks the object array, and the guest's camera in a moving car notices a hitch
local beat = 0
LoopInGameThreadWithDelay(1000, function()
    if not safety.active() then noted = {}; return end
    beat = beat + 1
    if guest() then
        try("gate", holdGate)
    else
        noted = {}
    end
    if beat % 2 == 0 then try("hook", hookAll) end
end)

LoopInGameThreadWithDelay(200, function()
    if not guest() then healPend = {}; arcFocus=nil; return end
    try("anchor hint",refreshAnchor)
    try("heals", flushHeals)
end)

LoopInGameThreadWithDelay(1000, function()
    if hostCar() then try("arc", arcHost) end
end)

M.slotOf = slotOf
return M
