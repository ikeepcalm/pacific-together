-- MEGA Route Planner Map Sync v3 (world/routemap.lua):
--   Car v3 / Doors v3 tier native synchronization for the Garage & Zone Route Planner:
--     1. Full authoritative Route State (`g.rmap.state`):
--        - Syncs MaxRevealDepth, per-leg rolled DestinationRoute (URouteProfile asset via K2_OverrideDestinationRoute),
--          TombstoneAge, and active Expedition Chart mode so every junction's biome, name, preview, and route match 100%.
--        - 0 ms event-driven Host hooks on BP_RouteStateBase, BP_LegStateBase, and BP_ProgressionManager push
--          progression.pushRoute(true) + g.rmap.state immediately on every scan, reroll, chart swap, or route refresh.
--     2. Bidirectional interactive planning (`g.rmap.act` & `g.rmap.fx`):
--        - Guest scanning (reveal) or rerolling (destabilizer) a junction on the Route Planner forwards the exact intent
--          to Host -> Host validates & consumes reveal charges on authoritative WorldState -> broadcasts updated state
--          and plays PlayRevealAnimation + native Wwise sound on every player's map board!
--     3. Physical Wall Map Board (`BP_RunPlanner_MapTable_2_C`) live mirror (`g.rmap.tbl` & `g.rmap.hover`):
--        - Syncs unfurl/activate state, projector light & screen power, details monitor category tab (Features / Details),
--          and live hovered junction preview on the big garage side monitor while a teammate browses the map!
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local ov = require("overlay")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "noroutemapv3" }
if not M.enabled then return M end

local function live(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function fpath(o) return o:GetFullName():match("^%S+ (.+)$") end
local function short(o) return o:GetFName():ToString() end
local function isTransient(o) return o:GetFullName():find("/Engine/Transient", 1, true) ~= nil end
local function isHost() return common.netMode() == "listen" and safety.active() end
local function isGuest() return common.netMode() == "client" and safety.active() end

local function pm()
    local m = FindFirstOf("BP_ProgressionManager_C")
    return live(m) and m or nil
end

local function worldState()
    local m = pm()
    local rs = m and m.WorldState
    return live(rs) and rs or nil
end

local function mapTable()
    for _, t in ipairs(FindAllOf("BP_RunPlanner_MapTable_2_C") or {}) do
        if live(t) and not isTransient(t) then return t end
    end
    return nil
end

local function detailsWidget(tbl)
    if not live(tbl) then return nil end
    local ok, w = pcall(function()
        if live(tbl.DetailsWidget) then
            local inner = tbl.DetailsWidget:GetWidget()
            if live(inner) then return inner end
        end
        return nil
    end)
    if ok and live(w) then return w end
    for _, dw in ipairs(FindAllOf("UMG_RunPlanner_DetailsWorld_C") or {}) do
        if live(dw) then return dw end
    end
    return nil
end

local assetCache = {}
local function loadAsset(p)
    if not p or p == "" or p == "-" then return nil end
    local c = assetCache[p]
    if live(c) then return c end
    local o = StaticFindObject(p)
    if not live(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
    if live(o) then assetCache[p] = o; return o end
    return nil
end

local function legMap(rs)
    local byName = {}
    if not live(rs) then return byName end
    pcall(function()
        rs.LegStates:ForEach(function(k, v)
            local leg = v:get()
            local sk = k:get()
            if live(leg) and live(sk) then byName[short(sk)] = leg end
        end)
    end)
    return byName
end

local function legShortName(leg)
    if not live(leg) then return nil end
    local ok, s = pcall(function()
        if live(leg.ShapeLeg) then return short(leg.ShapeLeg) end
        return nil
    end)
    if ok and s then return s end
    local rs = worldState()
    if rs then
        for name, l in pairs(legMap(rs)) do
            if l:GetAddress() == leg:GetAddress() then return name end
        end
    end
    return nil
end

local function refreshAllRouteWidgets(rs)
    if live(rs) then
        pcall(function() rs.OnInstabilityUpdated:Broadcast() end)
        pcall(function() rs.OnRoutesRefreshed:Broadcast() end)
    end
    for _, d in ipairs(FindAllOf("UMG_RouteDisplay_Base_C") or {}) do
        if live(d) then
            pcall(function() d:OnRoutePlannerRefreshed() end)
            pcall(function() d:UpdateVisuals() end)
        end
    end
    for _, w in ipairs(FindAllOf("UMG_RouteShape_Static_Instability_C") or {}) do
        if live(w) then pcall(function() w:UpdateInstabilityMaterial() end) end
    end
    for _, w in ipairs(FindAllOf("UMG_RouteShape_Leg_C") or {}) do
        if live(w) then
            pcall(function() w["Cache Leg Info"](w) end)
            pcall(function() w:UpdateModsList() end)
            pcall(function() w:UpdateVisuals() end)
            pcall(function() w:RefreshVisuals() end)
        end
    end
    for _, w in ipairs(FindAllOf("UMG_LegInfo_SwapCover_C") or {}) do
        if live(w) then
            pcall(function() if live(w.CurrentLegState) then w:SetLegState(w.CurrentLegState) end end)
            pcall(function() w:UpdateViewState() end)
        end
    end
    for _, w in ipairs(FindAllOf("UMG_LegInfo_LegStatus_C") or {}) do
        if live(w) then pcall(function() w:RefreshData() end) end
    end
    for _, w in ipairs(FindAllOf("UMG_LegInfo_NoDataCover_C") or {}) do
        if live(w) then pcall(function() if live(w.Leg) then w:SetLegState(w.Leg) end end) end
    end
end

-- ====================================================================================================================
-- 1. FULL ROUTE STATE SYNC (MaxRevealDepth, DestinationRoute per leg, Tombstones)
-- ====================================================================================================================

local lastStateSent, lastStateAt = "", 0
local lastTblSent, lastTblAt = "", 0
local lastHoverSent, lastHoverAt = "", 0
local appliedRp = {}
local pushQueued = false
local replayingAct = false
local replayingTbl = false
local hooked = {}

RegisterLoadMapPreHook(function()
    assetCache = {}
    appliedRp = {}
    lastStateSent, lastStateAt = "", 0
    lastTblSent, lastTblAt = "", 0
    lastHoverSent, lastHoverAt = "", 0
    pushQueued = false
    replayingAct = false
    replayingTbl = false
end)

local function buildStatePayload()
    local rs = worldState()
    if not rs then return nil end
    local rows = {}
    local okDepth, depth = pcall(function() return rs:GetMaxRevealDepth() end)
    rows[#rows + 1] = "D|" .. tostring((okDepth and type(depth) == "number") and depth or -1)
    pcall(function()
        rs.LegStates:ForEach(function(k, v)
            local leg = v:get()
            local sk = k:get()
            if not (live(leg) and live(sk)) then return end
            local name = short(sk)
            local rp = "-"
            pcall(function()
                if live(leg.DestinationRoute) then rp = fpath(leg.DestinationRoute) or "-" end
            end)
            local tomb = -1
            pcall(function()
                local ta = leg.TombstoneAge
                if type(ta) == "number" and ta >= 0 then tomb = math.floor(ta) end
            end)
            rows[#rows + 1] = string.format("R|%s|%s|%d", name, rp, tomb)
        end)
    end)
    table.sort(rows)
    return table.concat(rows, ";")
end

local function hostPushState(force, to)
    if not isHost() or (not to and #net.guests() == 0) then return end
    local payload = buildStatePayload()
    if not payload or payload == "" then return end
    local now = os.clock()
    if not to and not force and payload == lastStateSent and now - lastStateAt < 12.0 then return end
    if not to then lastStateSent, lastStateAt = payload, now end
    -- Chunk cleanly under 28 KB cap
    local CHUNK = 26000
    if #payload <= CHUNK then
        if to then net.toGuest(to, "g.rmap.state", payload) else net.toGuests("g.rmap.state", payload) end
        return
    end
    local buf, len = {}, 0
    for row in payload:gmatch("[^;]+") do
        if len + #row + 1 > CHUNK and #buf > 0 then
            local msg = table.concat(buf, ";")
            if to then net.toGuest(to, "g.rmap.state", msg) else net.toGuests("g.rmap.state", msg) end
            buf, len = {}, 0
        end
        buf[#buf + 1] = row
        len = len + #row + 1
    end
    if #buf > 0 then
        local msg = table.concat(buf, ";")
        if to then net.toGuest(to, "g.rmap.state", msg) else net.toGuests("g.rmap.state", msg) end
    end
end

local function triggerHostFullRoutePush()
    if not isHost() or #net.guests() == 0 or pushQueued then return end
    pushQueued = true
    common.defer(60, function()
        pushQueued = false
        if not isHost() or #net.guests() == 0 then return end
        local prog = package.loaded.progression
        if prog and prog.pushRoute then pcall(prog.pushRoute, true) end
        pcall(hostPushState, true, nil)
    end)
end

net.on("g.rmap.state", function(_, data)
    if not isGuest() or type(data) ~= "string" then return end
    local rs = worldState()
    if not rs then return end
    local byName = legMap(rs)
    local changed = 0
    for row in data:gmatch("[^;]+") do
        local kind = row:sub(1, 2)
        if kind == "D|" then
            local depth = tonumber(row:sub(3))
            if depth and depth >= 0 then
                pcall(function()
                    local cur = rs:GetMaxRevealDepth()
                    if cur ~= depth then
                        rs:SetMaxRevealDepth(depth)
                        changed = changed + 1
                    end
                end)
            end
        elseif kind == "R|" then
            local name, rp, tombS = row:match("^R|([^|]+)|([^|]+)|(%-?%d+)$")
            local leg = name and byName[name]
            if live(leg) then
                if rp and rp ~= "-" and rp:find("^/Game/") and appliedRp[name] ~= rp then
                    pcall(function()
                        local curRp = live(leg.DestinationRoute) and fpath(leg.DestinationRoute) or nil
                        appliedRp[name] = rp
                        if curRp ~= rp then
                            local asset = loadAsset(rp)
                            if live(asset) then
                                leg:K2_OverrideDestinationRoute(asset)
                                pcall(function() rs.OnLegRerolled:Broadcast(leg) end)
                                changed = changed + 1
                            end
                        end
                    end)
                end
                local tomb = tonumber(tombS)
                if tomb and tomb >= 0 then
                    pcall(function()
                        if leg.TombstoneAge ~= tomb then
                            leg.TombstoneAge = tomb
                            changed = changed + 1
                        end
                    end)
                end
            end
        end
    end
    if changed > 0 then
        refreshAllRouteWidgets(rs)
        log("PT|rmap guest applied route state (%d updates)", changed)
    end
end)

-- ====================================================================================================================
-- 2. BIDIRECTIONAL INTERACTIVE PLANNING (Guest Reveal/Scan & Reroll -> Host -> All Guests + Live FX)
-- ====================================================================================================================

local sfxCache = {}
local SFX_MAP = {
    rev = "/Game/Audio/SFX/UI/Map/ui_map_confirmed.ui_map_confirmed",
    rer = "/Game/Audio/SFX/Stations/Destabilizer/sfx_station_destabilizer_hud_reroll_complete.sfx_station_destabilizer_hud_reroll_complete",
}

local function playMapSfx(kind)
    local p = SFX_MAP[kind]
    if not p then return end
    local ev = sfxCache[kind]
    if not live(ev) then
        ev = StaticFindObject(p)
        if not live(ev) then pcall(LoadAsset, p); ev = StaticFindObject(p) end
        if live(ev) then sfxCache[kind] = ev end
    end
    if not live(ev) then return end
    pcall(function()
        local ak = StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics")
        local pc = UEHelpers.GetPlayerController()
        local actor = (live(pc) and live(pc.Pawn)) and pc.Pawn or mapTable()
        if live(ak) and live(actor) then ak:PostEvent(ev, actor, 0, nil, false) end
    end)
end

local function playLegRevealFx(kind, legName)
    for _, w in ipairs(FindAllOf("UMG_RouteShape_Leg_C") or {}) do
        if live(w) and live(w.LegState) and legShortName(w.LegState) == legName then
            pcall(function() w:PlayRevealAnimation() end)
        end
    end
    playMapSfx(kind)
end

net.on("g.rmap.fx", function(_, data)
    if not isGuest() or type(data) ~= "string" then return end
    local kind, legName = data:match("^(%w+)|([%w_]+)$")
    if not (kind and legName) then return end
    playLegRevealFx(kind, legName)
end)

local guestActAt = {}
RegisterLoadMapPreHook(function() guestActAt = {} end)

net.on("g.rmap.act", function(pc, data)
    if not isHost() or type(data) ~= "string" then return end
    local who = pc and pc:GetAddress() or 0
    local now = os.clock()
    if now - (guestActAt[who] or -10) < 0.35 then return end
    guestActAt[who] = now

    local kind, legName = data:match("^(%w+)|([%w_]+)$")
    if not (kind and legName) then return end
    local m = pm()
    local rs = worldState()
    if not (m and rs) then return end
    local leg = legMap(rs)[legName]
    if not live(leg) then return end

    local did = false
    replayingAct = true
    pcall(function()
        if kind == "rev" then
            local out = {}
            m:ConsumeRevealCharge(out)
            if out.Revealed then
                leg:RevealLeg(2, true)
                did = true
            end
        elseif kind == "rer" then
            local out = {}
            m:ConsumeRevealCharge(out)
            if out.Revealed then
                leg["Re Roll Leg from Station"](leg)
                did = true
            end
        end
    end)
    replayingAct = false

    if did then
        playLegRevealFx(kind, legName)
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then
                pcall(net.toGuest, g, "g.rmap.fx", data)
            end
        end
        triggerHostFullRoutePush()
        log("PT|rmap host executed guest %s on %s", kind, legName)
        ov.post(ov.nameOf(pc) .. (kind == "rev" and " scanned a junction" or " rerolled a junction"), "good", "rmap")
    else
        -- Guest had stale reveal charges: immediately push authoritative charges & route state back!
        triggerHostFullRoutePush()
    end
end)

-- ====================================================================================================================
-- 3. PHYSICAL MAP BOARD & LIVE PARTNER HOVER MIRROR (g.rmap.tbl & g.rmap.hover)
-- ====================================================================================================================

local function hostPushTableState(force)
    if not isHost() or #net.guests() == 0 then return end
    local tbl = mapTable()
    if not live(tbl) then return end
    local active = tbl.HasBeenActivated == true
    local interacting = tbl.interacting == true
    local msg = string.format("%d|%d", active and 1 or 0, interacting and 1 or 0)
    local now = os.clock()
    if force or msg ~= lastTblSent or now - lastTblAt >= 6.0 then
        lastTblSent, lastTblAt = msg, now
        net.toGuests("g.rmap.tbl", "st|" .. msg)
    end
end

net.on("g.rmap.tbl", function(pc, data)
    if not safety.active() or type(data) ~= "string" then return end
    local tbl = mapTable()
    local kind, arg = data:match("^(%w+)|(.*)$")
    if not (kind and arg) then return end

    replayingTbl = true
    pcall(function()
        if kind == "st" and isGuest() and live(tbl) then
            -- Light up the wall map projector & screen WITHOUT calling tbl:Activate() (which steals camera via Focus Player()!)
            -- Also keep tbl.HasBeenActivated untouched so pressing E locally still binds RequestExit cleanly!
            local actS, interS = arg:match("^([01])|([01])$")
            if (actS == "1" or interS == "1") and not tbl.interacting then
                pcall(function() tbl:ScreenOn() end)
                pcall(function() tbl:projectorMatOn() end)
            end
        elseif kind == "cat" then
            local idx = tonumber(arg)
            if idx and live(tbl) and not tbl.interacting then
                local dw = detailsWidget(tbl)
                if live(dw) then pcall(function() dw["Set Category"](dw, idx) end) end
            end
        elseif kind == "catdir" then
            local right = arg == "1"
            if live(tbl) and not tbl.interacting then
                pcall(function() tbl:OnCategorySwitched(right) end)
            end
        elseif kind == "scr" then
            if live(tbl) and not tbl.interacting then
                if arg == "1" then
                    pcall(function() tbl:ScreenOn() end)
                    pcall(function() tbl:projectorMatOn() end)
                elseif arg == "0" then
                    pcall(function() tbl:ScreenOff() end)
                    pcall(function() tbl:projectorMatOff() end)
                end
            end
        end
    end)
    replayingTbl = false

    -- Relay guest category / screen events to other guests
    if isHost() and kind ~= "st" then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then
                pcall(net.toGuest, g, "g.rmap.tbl", data)
            end
        end
    end
end)

net.on("g.rmap.hover", function(pc, data)
    if not safety.active() or type(data) ~= "string" then return end
    local tbl = mapTable()
    if live(tbl) and not tbl.interacting then
        local dw = detailsWidget(tbl)
        if live(dw) then
            local leg = nil
            if data ~= "-" then
                local rs = worldState()
                if rs then leg = legMap(rs)[data] end
            end
            pcall(function() dw["Set Hovered Leg"](dw, leg) end)
        end
    end
    if isHost() then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then
                pcall(net.toGuest, g, "g.rmap.hover", data)
            end
        end
    end
end)

-- ====================================================================================================================
-- HOOK REGISTRATION & PERIODIC RECONCILE
-- ====================================================================================================================

local function addHook(path, fn)
    if hooked[path] then return end
    if not StaticFindObject(path):IsValid() then return end
    hooked[path] = true
    pcall(RegisterHook, path, function(...)
        local ok, err = pcall(fn, ...)
        if not ok then log("PT|error rmap hook %s: %s", path:match("[^:]+$") or path, tostring(err)) end
    end)
end

local function ensureHooks()
    local RS  = "/Game/Systems/Routes/States/BP_RouteStateBase.BP_RouteStateBase_C"
    local LEG = "/Game/Systems/Routes/States/BP_LegStateBase.BP_LegStateBase_C"
    local PM  = "/Game/Systems/Managers/BP_ProgressionManager.BP_ProgressionManager_C"
    local DSP = "/Game/UI/RunUI/Planner/RouteDisplay/UMG_RouteDisplay_Base.UMG_RouteDisplay_Base_C"
    local TBL = "/Game/Gameplay/CarGarage/Stations/RunPlanner/BP_RunPlanner_MapTable_2.BP_RunPlanner_MapTable_2_C"

    -- Host 0 ms route-mutation hooks
    if pm() then
        for _, full in ipairs({
            RS  .. ":K2_OnLegRevealed",
            RS  .. ":DiscoverLeg",
            RS  .. ":SetMaxRevealDepth",
            RS  .. ":TravelTo",
            LEG .. ":Re Roll Leg from Station",
            PM  .. ":ConsumeRevealCharge",
            PM  .. ":RechargeReveals",
            PM  .. ":ChartChanged",
        }) do
            addHook(full, function()
                if isHost() and not replayingAct then triggerHostFullRoutePush() end
            end)
        end
    end

    -- Bidirectional scan/reroll hooks on UMG_RouteDisplay_Base
    addHook(DSP .. ":OnLegRevealTriggered", function(_, widgetP)
        if not safety.active() or replayingAct then return end
        local w = widgetP and widgetP:get()
        local leg = live(w) and w.LegState
        local name = legShortName(leg)
        if not name then return end
        if isGuest() then
            net.toHost("g.rmap.act", "rev|" .. name)
        elseif isHost() and #net.guests() > 0 then
            net.toGuests("g.rmap.fx", "rev|" .. name)
            triggerHostFullRoutePush()
        end
    end)

    addHook(DSP .. ":OnLegRerollTriggered", function(_, widgetP)
        if not safety.active() or replayingAct then return end
        local w = widgetP and widgetP:get()
        local leg = live(w) and w.LegState
        local name = legShortName(leg)
        if not name then return end
        if isGuest() then
            net.toHost("g.rmap.act", "rer|" .. name)
        elseif isHost() and #net.guests() > 0 then
            net.toGuests("g.rmap.fx", "rer|" .. name)
            triggerHostFullRoutePush()
        end
    end)

    -- Physical map table hooks (Garage): live hover mirror + category tab + screen power
    if mapTable() then
        addHook(TBL .. ":WidgetLegHighlighted", function(_, legWidgetP)
            if not safety.active() or replayingTbl then return end
            local now = os.clock()
            local w = legWidgetP and legWidgetP:get()
            local name = (live(w) and live(w.LegState)) and legShortName(w.LegState) or "-"
            if name == lastHoverSent and now - lastHoverAt < 0.8 then return end
            if now - lastHoverAt < 0.10 then return end
            lastHoverSent, lastHoverAt = name, now
            if isHost() then
                if #net.guests() > 0 then net.toGuests("g.rmap.hover", name) end
            elseif isGuest() then
                net.toHost("g.rmap.hover", name)
            end
        end)

        addHook(TBL .. ":OnCategorySet", function(_, idxP)
            if not safety.active() or replayingTbl then return end
            local idx = idxP and idxP:get()
            if type(idx) ~= "number" then return end
            local msg = "cat|" .. tostring(idx)
            if isHost() then
                if #net.guests() > 0 then net.toGuests("g.rmap.tbl", msg) end
            elseif isGuest() then
                net.toHost("g.rmap.tbl", msg)
            end
        end)

        addHook(TBL .. ":OnCategorySwitched", function(_, rightP)
            if not safety.active() or replayingTbl then return end
            local right = rightP and rightP:get()
            local msg = "catdir|" .. (right and "1" or "0")
            if isHost() then
                if #net.guests() > 0 then net.toGuests("g.rmap.tbl", msg) end
            elseif isGuest() then
                net.toHost("g.rmap.tbl", msg)
            end
        end)

        addHook(TBL .. ":ScreenOn", function()
            if not safety.active() or replayingTbl then return end
            if isHost() and #net.guests() > 0 then net.toGuests("g.rmap.tbl", "scr|1")
            elseif isGuest() then net.toHost("g.rmap.tbl", "scr|1") end
        end)

        addHook(TBL .. ":ScreenOff", function()
            if not safety.active() or replayingTbl then return end
            if isHost() and #net.guests() > 0 then net.toGuests("g.rmap.tbl", "scr|0")
            elseif isGuest() then net.toHost("g.rmap.tbl", "scr|0") end
        end)
    end
end

-- Sync on guest join / map request
net.on("g.prog.hi_rmap", function(pc)
    if isHost() and pc then
        pcall(hostPushState, true, pc)
        pcall(hostPushTableState, true)
    end
end)

local guestAsked = false
RegisterLoadMapPostHook(function() guestAsked = false end)

LoopInGameThreadWithDelay(1000, function()
    if not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    pcall(ensureHooks)
    if isHost() and #net.guests() > 0 then
        pcall(hostPushState, false, nil)
        pcall(hostPushTableState, false)
    elseif isGuest() and not guestAsked and worldState() then
        guestAsked = true
        net.toHost("g.prog.hi_rmap", "1")
    end
end)

return M
