-- M5 progression: the guest never loads a save, so its managers hold fresh-game state. The host sends its progression
-- (global whiteboard: garage upgrades, stations, story flags; research/recipe unlock graph; ARC route legs; logbook) and the
-- guest writes it into its own managers, in memory only (S7: the guest's saves stay blocked). Sent on join and whenever it
-- changes. D6: the host's run-failure item penalty (ProgressionManager:RemoveItemsPenalty) is applied to the guest's backpack too.
-- Messages (net.lua): g.prog.hi guest asks; g.prog.wb / .un / .rt / .lb host's sections ("a;b;c", chunked under the 32 KB cap);
-- g.prog.pen host's resolved penalty mode. Inert in single player (Q7). Notes: docs/spikes/M5-progression.md.
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local log = common.log
local ov = require("overlay")

local M = {}
if os.getenv("PT_MUTATE") == "noprog" then return M end

local CHUNK = 28000
local SKIP = { ["WB.WorldState.TimeOfDay"] = true, ["WB.Statistics.Fuel.Spent"] = true } -- change every frame while driving; world.lua owns time and weather; WB.Quests/Missions belong to story.lua

-- WB.Quests/WB.Missions tags are the guest's own mirror of the active story (story.lua); finished flags and world/station
-- state tags (Expeditions/Z.E.T.I. install, BoughtScanner, HardDriveSent, QueuedItem, CuredQuirk, etc.) must travel!
local STORYDONE = os.getenv("PT_MUTATE") ~= "nostoryprog"
local function keepStoryTag(tag)
    if not STORYDONE then return false end
    if tag:find("^WB%.Missions%.Expeditions%.") then return true end
    if tag:find("%.Completed$") or tag:find("Installed$") or tag:find("Unlocked$") or tag:find("Enabled$")
        or tag:find("Activated$") or tag:find("Opened$") or tag:find("%.BoughtScanner$")
        or tag:find("%.HardDriveSent$") or tag:find("%.QueuedItem$") or tag:find("%.GetReusableChecklist$")
        or tag:find("%.CuredQuirk$") or tag:find("%.UsedInventingStation$") or tag:find("%.OpenedRoutePlanner$") then
        return true
    end
    return false
end
local function skipTag(tag)
    if SKIP[tag] or tag:find("^WB%.Statistics%.") then return true end -- the guest counts its own statistics (playtest #4: mileage and radiation damage rewritten every 2 s)
    if tag:find("^WB%.Quests%.") or tag:find("^WB%.Missions%.") then return not keepStoryTag(tag) end
    return false
end

local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function pm() local m = FindFirstOf("BP_ProgressionManager_C"); return valid(m) and m or nil end
local function gstate()
    local im = FindFirstOf("BP_InventoryManager_C")
    local g = valid(im) and im.UnlockState
    return valid(g) and g or nil
end
local function mcm() local m = FindFirstOf("BP_MainCharacterManager_C"); return valid(m) and m or nil end
local function path(o) return o:GetFullName():match("^%S+ (.+)$") end
local function short(o) return o:GetFName():ToString() end
local function split(s) local r = {}; for p in s:gmatch("[^;]+") do r[#r + 1] = p end; return r end

-- host: the four sections as arrays of strings ------------------------------------------------------------------------

local lastSent, lastCount = {}, {}
local assetCache = {}
RegisterLoadMapPreHook(function() assetCache, lastSent, lastCount = {}, {}, {} end)
local function loadAsset(p)
    if not p or p == "-" then return nil end
    local c = assetCache[p]
    if valid(c) then return c end
    local o = StaticFindObject(p)
    if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
    if valid(o) then assetCache[p] = o; return o end
    return nil
end
local function wbOf(obj, prop, fn)
    local ok, w = pcall(function() return obj[prop] end)
    if ok and valid(w) then return w end
    if fn then
        ok, w = pcall(function() return obj[fn](obj) end)
        if ok and valid(w) then return w end
    end
    return nil
end
local function readWb(w)
    if not valid(w) then return {} end
    local out = {}
    pcall(function()
        w.Entries:ForEach(function(k, v)
            local tag = k:get().TagName:ToString()
            if not skipTag(tag) then out[#out + 1] = string.format("%s=%.4g", tag, v:get()) end
        end)
    end)
    table.sort(out)
    return out
end
local function writeWb(w, wantMap)
    if not valid(w) then return 0 end
    local have, n = {}, 0
    pcall(function()
        w.Entries:ForEach(function(k, v)
            local tag = k:get().TagName:ToString()
            if not skipTag(tag) then have[tag] = v:get() end
        end)
    end)
    for tag in pairs(have) do
        if wantMap[tag] == nil then
            if pcall(function() w:ClearTag({ TagName = FName(tag) }) end) then n = n + 1 end
        end
    end
    for tag, v in pairs(wantMap) do
        if have[tag] == nil or math.abs(have[tag] - v) > 0.001 then
            if pcall(function() w:SetTagFloat({ TagName = FName(tag) }, v) end) then n = n + 1 end
        end
    end
    return n
end
local function countOf(t)
    local ok, n = pcall(function() return t:GetArrayNum() end)
    if ok and type(n) == "number" then return n end
    ok, n = pcall(function() return #t end)
    if ok and type(n) == "number" then return n end
    return nil
end
local function snapSection(sec, force)
    local m = pm()
    if not m then return nil end
    local list = {}
    if sec == "pu" then
        -- player upgrades (backpack size, hotbar, insulated gloves, radiation curve)
        local c = mcm()
        if not c then return nil end
        local n = countOf(c.PlayerUpgradesUnlocked)
        if not force and n and lastCount.pu == n and lastSent.pu then return nil end
        c.PlayerUpgradesUnlocked:ForEach(function(_, o) local a = o:get(); if valid(a) then list[#list + 1] = path(a) end end)
        if n then lastCount.pu = n end
    elseif sec == "wb" then
        m.GlobalWhiteboard.Entries:ForEach(function(k, v)
            local tag = k:get().TagName:ToString()
            if not skipTag(tag) then list[#list + 1] = string.format("%s=%.4f", tag, v:get()) end
        end)
    elseif sec == "un" then
        local g = gstate()
        if not g then return nil end
        local nu, np = countOf(g.UnlockedNodes), countOf(g.PurchasedNodes)
        local key = (nu and np) and (nu .. ":" .. np) or nil
        if not force and key and lastCount.un == key and lastSent.un then return nil end
        g.UnlockedNodes:ForEach(function(n) list[#list + 1] = "U" .. path(n:get()) end)
        g.PurchasedNodes:ForEach(function(n) list[#list + 1] = "P" .. path(n:get()) end)
        if key then lastCount.un = key end
    elseif sec == "rt" then
        local rs = m.WorldState
        if not valid(rs) then return nil end
        local cur = valid(rs.CurrentLeg) and short(rs.CurrentLeg.ShapeLeg) or "-"
        list[1] = string.format("@%d,%s", rs.CurrentPhase, cur)
        pcall(function()
            local out = {}
            m:GetRevealsConsumed(out)
            if type(out.RevealsConsumed) == "number" then
                list[#list + 1] = string.format("S|%d|%d", m.MaxRevealCharges, out.RevealsConsumed)
            end
        end)
        rs.LegStates:ForEach(function(k, v)
            local l = v:get()
            if valid(l) then
                list[#list + 1] = string.format("%s:%d%d%d%d", short(k:get()), l.RevealState, l.Visited and 1 or 0, l.Discovered and 1 or 0, l.Active and 1 or 0)
            end
        end)
    elseif sec == "rtm" then
        -- Rich Route Planner map state: junction modifiers (condition icons), per-leg & route whiteboards
        -- (red instability clouds, anchor counts, and biome/feature tags).
        local rs = m.WorldState
        if not valid(rs) then return nil end
        local rwb = wbOf(rs, "RouteWhiteboard", "GetRouteWhiteboard")
        local rtags = readWb(rwb)
        if valid(rwb) then list[#list + 1] = "W|" .. table.concat(rtags, ",") end
        rs.LegStates:ForEach(function(k, v)
            local l = v:get()
            if not valid(l) then return end
            local name = short(k:get())
            local mods = {}
            pcall(function()
                l.AppliedModifiers:ForEach(function(_, e)
                    local a = e:get()
                    if valid(a) then mods[#mods + 1] = path(a) end
                end)
            end)
            table.sort(mods)
            local ltags = readWb(wbOf(l, "LegWhiteboard", "GetLegWhiteboard"))
            local okRev, rev = pcall(function() return l.Revealable end)
            local okIns, ins = pcall(function() return l.Instability end)
            local okAnc, anc = pcall(function() return l.AnchorRequirement end)
            local revS = okRev and type(rev) == "boolean" and (rev and "1" or "0") or "-"
            local insS = (okIns and type(ins) == "number") and string.format("%.3g", ins) or "-"
            local ancS = (okAnc and type(anc) == "number") and string.format("%.3g", anc) or "-"
            list[#list + 1] = string.format("L|%s|%s|%s|%s|%s|%s",
                name, revS, insS, ancS, table.concat(mods, ","), table.concat(ltags, ","))
        end)
    elseif sec == "lb" then
        local lb = m.LogBook
        if not valid(lb) then return nil end
        local n = #lb.Entries
        if not force and lastCount.lb == n and lastSent.lb then return nil end
        for i = 1, n do
            local o = lb.Entries[i].DataObject
            if valid(o) then list[#list + 1] = path(o) end
        end
        lastCount.lb = n
    end
    table.sort(list)
    return list
end

local wbGen = 0
local function send(sec, list, to)
    local chunks, i, n = {}, 1, #list
    repeat
        local buf, len = {}, 0
        while i <= n and len + #list[i] + 1 <= CHUNK do buf[#buf + 1] = list[i]; len = len + #list[i] + 1; i = i + 1 end
        if #buf == 0 and i <= n then i = i + 1 end -- one entry larger than a chunk cannot happen with paths; skip rather than loop
        chunks[#chunks + 1] = table.concat(buf, ";")
    until i > n
    if sec == "wb" or sec == "un" or sec == "lb" then wbGen = wbGen + 1 end
    local total = #chunks
    for idx = 1, total do
        local data = chunks[idx]
        if sec == "wb" or sec == "un" or sec == "lb" then data = string.format("@%d:%d/%d;%s", wbGen, idx, total, data) end
        if to then net.toGuest(to, "g.prog." .. sec, data) else net.toGuests("g.prog." .. sec, data) end
    end
end

local SECTIONS = { "wb", "rt", "un", "pu", "lb" }
local ALL_SECTIONS = { "wb", "rt", "rtm", "un", "pu", "lb" }
local function broadcastSec(sec, force, to)
    local list = snapSection(sec, force)
    if not list then return false end
    local h = table.concat(list, ";")
    if force or lastSent[sec] ~= h then
        if not to then lastSent[sec] = h end
        send(sec, list, to)
        return true
    end
    return false
end
local function broadcast(force, to)
    for _, sec in ipairs(ALL_SECTIONS) do broadcastSec(sec, force, to) end
end
function M.pushRoute(force)
    if safety.guest() or #net.guests() == 0 then return end
    for _, sec in ipairs({ "rt", "rtm" }) do
        local ok, err = pcall(broadcastSec, sec, force == true)
        if not ok then log("PT|error prog route %s %s", sec, tostring(err)) end
    end
end

net.on("g.prog.hi", function(pc)
    log("PT|prog host answers %s", pc:GetFullName():sub(1, 40))
    broadcast(true, pc)
end)

-- Bidirectional LogBook: Guest scans (C), lore pickups & audio tapes are forwarded to Host's authoritative LogBook
net.on("g.prog.lbadd", function(pc, data)
    if common.netMode() ~= "listen" or type(data) ~= "string" or #data < 6 or #data > 300 then return end
    if data:find("..", 1, true) or data:find("/Engine/", 1, true) or not data:match("^/[%w_-]+/[%w_/%.-]+$") then return end
    local m = pm()
    local lb = m and m.LogBook
    if not valid(lb) then return end
    local exists = false
    for i = 1, #lb.Entries do
        local o = lb.Entries[i].DataObject
        if valid(o) and path(o) == data then exists = true; break end
    end
    if exists then return end
    local obj = loadAsset(data)
    if not valid(obj) then
        log("PT|prog host lbadd asset not found: %s", data)
        return
    end
    local ok, err = pcall(function() lb:AddEntry(obj) end)
    if ok then
        lastCount.lb = nil
        log("PT|prog host added guest logbook entry %s (from %s)", data:match("[^.]+$") or data, ov.nameOf(pc))
        common.defer(80, function() pcall(broadcastSec, "lb", false) end)
    else
        log("PT|error prog host lbadd %s %s", data, tostring(err))
    end
end)

-- D6: the host's penalty hits the guest's backpack too. The mode is resolved here (-1 = the setting), the guest rolls its own items.
local penaltyHooked = false
local function hookPenalty()
    penaltyHooked = pcall(RegisterHook, "/Game/Systems/Managers/BP_ProgressionManager.BP_ProgressionManager_C:RemoveItemsPenalty", function(self, mode)
        if safety.guest() or #net.guests() == 0 then return end -- host only: on the guest the local game's own penalty must not be broadcast
        local x = mode:get()
        if x == -1 then
            local st = FindFirstOf("DrivingGameUserSettings")
            x = valid(st) and st.HardcoreMode or 0
        end
        log("PT|prog host penalty mode=%d", x)
        net.toGuests("g.prog.pen", tostring(x))
    end)
    if penaltyHooked then log("PT|prog penalty hook registered") end
end

local routeRequestAt = {}
RegisterLoadMapPreHook(function() routeRequestAt = {} end)
net.on("g.prog.map", function(pc)
    if common.netMode() ~= "listen" or net.lifecycle(pc) ~= "active" then return end
    local key, now = pc:GetAddress(), os.clock()
    if now - (routeRequestAt[key] or -math.huge) < 1 then return end
    routeRequestAt[key] = now
    broadcastSec("rt", true, pc)
    broadcastSec("rtm", true, pc)
end)

-- host hooks: push route map immediately when host scans/reveals a junction or rerolls instability
local routeHooked = false
local function hookRoute()
    local any = false
    for _, p in ipairs({
        "/Game/Systems/Routes/States/BP_LegStateBase.BP_LegStateBase_C:RevealLeg",
        "/Game/Systems/Routes/States/BP_LegStateBase.BP_LegStateBase_C:K2_OnRevealed",
        "/Game/Systems/Routes/States/BP_RouteStateBase.BP_RouteStateBase_C:DiscoverLeg",
        "/Game/Systems/Routes/States/BP_RouteState.BP_RouteState_C:RollZoneWideInstability",
    }) do
        if pcall(RegisterHook, p, function()
            if safety.guest() or #net.guests() == 0 then return end
            common.defer(150, function() M.pushRoute(false) end)
        end) then any = true end
    end
    if any then routeHooked = true end
end

-- host loop: push one lightweight section per tick round-robin; rtm pushes on join, map open, route hooks, or when rt changes
local secIdx, rtmAt = 0, 0
LoopInGameThreadWithDelay(1000, function()
    if not penaltyHooked and pm() then hookPenalty() end -- the Blueprint class loads after the main menu
    if not routeHooked and pm() then hookRoute() end
    if safety.guest() or #net.guests() == 0 then lastSent, lastCount = {}, {}; return end
    secIdx = (secIdx % #SECTIONS) + 1
    local sec = SECTIONS[secIdx]
    local ok, changed = pcall(broadcastSec, sec, false)
    if not ok then
        log("PT|error prog host %s", tostring(changed))
    elseif sec == "rt" and (changed or os.clock() - rtmAt >= 30) then
        rtmAt = os.clock()
        pcall(broadcastSec, "rtm", false)
    end
end)

-- guest: write into our own managers -----------------------------------------------------------------------------------

local got = false

-- the host's tags as last received (a section comes in several chunks): garage.lua's InstallSpecificUpgrade on the guest counts
-- its installs on top of the copied WB.GarageUpgrades.* values (Inventory.InstallCount 8 vs the host's 4), so they are written again
local hostWb, wbBatch = {}, nil
RegisterLoadMapPreHook(function() hostWb, wbBatch = {}, nil end)
local function applyWb(data)
    local m = pm()
    if not m then return end
    local prune = false
    local raw = data or ""
    local gen, idx, tot, body = raw:match("^@(%d+):(%d+)/(%d+);(.*)$")
    if gen then
        gen, idx, tot = tonumber(gen), tonumber(idx), tonumber(tot)
        if not wbBatch or wbBatch.gen ~= gen then
            wbBatch = { gen = gen, tot = tot, seen = {}, got = 0, map = {} }
        end
        if not wbBatch.seen[idx] then
            wbBatch.seen[idx] = true
            wbBatch.got = wbBatch.got + 1
            for _, e in ipairs(split(body)) do
                local tag, v = e:match("^([%w_%.]+)=(%-?[%d%.]+)$")
                if tag and tonumber(v) then wbBatch.map[tag] = tonumber(v) end
            end
        end
        if wbBatch.got < wbBatch.tot then return end
        hostWb = wbBatch.map
        wbBatch = nil
        prune = true
    else
        for _, e in ipairs(split(raw)) do
            local tag, v = e:match("^([%w_%.]+)=(%-?[%d%.]+)$")
            if tag and tonumber(v) then hostWb[tag] = tonumber(v) end
        end
    end
    local w, have = m.GlobalWhiteboard, {}
    w.Entries:ForEach(function(k, v) have[k:get().TagName:ToString()] = v:get() end)
    local n, cleared = 0, 0
    for tag, v in pairs(hostWb) do
        if not skipTag(tag) and (have[tag] == nil or math.abs(have[tag] - v) > 0.001) then
            w:SetTagFloat({ TagName = FName(tag) }, v)
            n = n + 1
            if n <= 3 then log("PT|prog guest tag %s %s -> %.2f", tag, tostring(have[tag]), v) end
        end
    end
    if prune then
        for tag in pairs(have) do
            if not skipTag(tag) and hostWb[tag] == nil then
                pcall(w.ClearTag, w, { TagName = FName(tag) })
                cleared = cleared + 1
            end
        end
    end
    if n > 0 or cleared > 0 then log("PT|prog guest whiteboard %d tags set, %d stale cleared", n, cleared) end
end

local unFirst, unBatch -- os.clock() of the first graph chunk since the map load: the join's full graph stays quiet
RegisterLoadMapPreHook(function() unBatch = nil end)
RegisterLoadMapPostHook(function() unFirst, unBatch = nil, nil end)
local function applyUn(data)
    local g = gstate()
    if not g then return end
    local raw = data or ""
    local prune, entries = false, nil
    local gen, idx, tot, body = raw:match("^@(%d+):(%d+)/(%d+);(.*)$")
    if gen then
        gen, idx, tot = tonumber(gen), tonumber(idx), tonumber(tot)
        if not unBatch or unBatch.gen ~= gen then
            unBatch = { gen = gen, tot = tot, seen = {}, got = 0, list = {} }
        end
        if not unBatch.seen[idx] then
            unBatch.seen[idx] = true
            unBatch.got = unBatch.got + 1
            for _, e in ipairs(split(body)) do unBatch.list[#unBatch.list + 1] = e end
        end
        if unBatch.got < unBatch.tot then return end
        entries = unBatch.list
        unBatch = nil
        prune = true
    else
        entries = split(raw)
    end
    unFirst = unFirst or os.clock()
    local loud = os.clock() - unFirst > 5
    local have = { U = {}, P = {} }
    g.UnlockedNodes:ForEach(function(n) have.U[path(n:get())] = true end)
    g.PurchasedNodes:ForEach(function(n) have.P[path(n:get())] = true end)
    local resetDone = false
    if prune then
        local want = { U = {}, P = {} }
        for _, e in ipairs(entries) do
            local kind, p = e:sub(1, 1), e:sub(2)
            if want[kind] then want[kind][p] = true end
        end
        local hasExtra = false
        for p in pairs(have.U) do if not want.U[p] then hasExtra = true; break end end
        if not hasExtra then
            for p in pairs(have.P) do if not want.P[p] then hasExtra = true; break end end
        end
        if hasExtra then
            pcall(function() g:Reset() end)
            pcall(function() g.UnlockedNodes:Empty() end)
            pcall(function() g.PurchasedNodes:Empty() end)
            have = { U = {}, P = {} }
            g.UnlockedNodes:ForEach(function(n) have.U[path(n:get())] = true end)
            g.PurchasedNodes:ForEach(function(n) have.P[path(n:get())] = true end)
            loud = false
            resetDone = true
        end
    end
    local nu, miss = 0, 0
    for _, e in ipairs(entries) do
        local kind, p = e:sub(1, 1), e:sub(2)
        if have[kind] and not have[kind][p] then
            local node = StaticFindObject(p)
            if not valid(node) then pcall(LoadAsset, p); node = StaticFindObject(p) end -- a node asset not loaded yet was skipped for good
            if valid(node) then
                -- after the first sync the game's own events run, like the host's unlock: the guest's benches and crafting
                -- lists refresh (playtest 2026-11-01: new blueprints only showed after a rejoin)
                if kind == "U" then g:UnlockNode(node, not loud) else g:MarkAsPurchased(node) end
                have[kind][p] = true
                nu = nu + 1
            else
                miss = miss + 1
            end
        end
    end
    if resetDone then
        local im = FindFirstOf("BP_InventoryManager_C")
        if valid(im) then pcall(function() im:ClearRecipeCache() end) end
        log("PT|prog guest reset stale unlock graph -> %d nodes set, %d not found", nu, miss)
    elseif nu > 0 or miss > 0 then
        log("PT|prog guest unlock graph %d nodes set, %d not found", nu, miss)
    end
end

local function refreshRouteUI(rs)
    if valid(rs) then
        pcall(function() rs.OnInstabilityUpdated:Broadcast() end)
        pcall(function() rs.OnRoutesRefreshed:Broadcast() end)
    end
    for _, w in ipairs(FindAllOf("UMG_RouteShape_Static_Instability_C") or {}) do
        if valid(w) then pcall(function() w:UpdateInstabilityMaterial() end) end
    end
    for _, w in ipairs(FindAllOf("UMG_RouteShape_Leg_C") or {}) do
        if valid(w) then
            pcall(function() w:UpdateModsList() end)
            pcall(function() if valid(w.LegState) then w:SetLegState(w.LegState) end end)
        end
    end
    for _, w in ipairs(FindAllOf("UMG_LegInfo_SwapCover_C") or {}) do
        if valid(w) then
            pcall(function() if valid(w.CurrentLegState) then w:SetLegState(w.CurrentLegState) end end)
            pcall(function() w:UpdateViewState() end)
        end
    end
    for _, w in ipairs(FindAllOf("UMG_LegInfo_LegStatus_C") or {}) do
        if valid(w) then pcall(function() w:RefreshData() end) end
    end
    for _, w in ipairs(FindAllOf("UMG_LegInfo_NoDataCover_C") or {}) do
        if valid(w) then pcall(function() if valid(w.Leg) then w:SetLegState(w.Leg) end end) end
    end
end

-- Quest icons are evaluated locally from chart-instance properties as well
-- as story flags. Mirror the actual host board result when those widgets exist.
local hostIcons, markerSent, markerAt = {}, nil, -math.huge
RegisterLoadMapPreHook(function() hostIcons, markerSent, markerAt = {}, nil, -math.huge end)
local function questIconKey(widget)
    local leg = widget.LegState
    if valid(leg) and valid(leg.ShapeLeg) and valid(widget.QuestIcon) then return short(leg.ShapeLeg) end
end
net.on("g.prog.questicons", function(_, data)
    if not safety.guest() then return end
    local epoch, rows = data:match("^([^|]+)|(.+)$")
    if epoch ~= net.worldToken() then return end
    local nextIcons = {}
    for key, shown in rows:gmatch("([%w_]+)=([01])") do nextIcons[key] = shown == "1" end
    hostIcons = nextIcons
end)
LoopInGameThreadWithDelay(1000, function()
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    local world = UEHelpers.GetWorld()
    if not valid(world) or world:GetFName():ToString() ~= "RB_Garage" then return end
    if mode == "client" and not next(hostIcons) then return end
    if mode == "listen" and #net.guests() == 0 then return end
    local rows, recorded = {}, {}
    for _, widget in ipairs(FindAllOf("UMG_RouteShape_Leg_C") or {}) do
        if valid(widget) then
            local key = questIconKey(widget)
            if key then
                if mode == "listen" then
                    local shown = widget.QuestIcon:IsVisible()
                    recorded[key] = shown or recorded[key] == true
                elseif hostIcons[key] ~= nil and widget.QuestIcon:IsVisible() ~= hostIcons[key] then
                    widget.QuestIcon:SetVisibility(hostIcons[key] and 0 or 1)
                end
            end
        end
    end
    if mode == "listen" then
        for key, shown in pairs(recorded) do rows[#rows + 1] = key .. "=" .. (shown and "1" or "0") end
        table.sort(rows)
        local data = table.concat(rows, ";")
        if data ~= "" and (data ~= markerSent or os.clock() - markerAt > 3) then
            markerSent, markerAt = data, os.clock()
            net.toGuests("g.prog.questicons", net.worldToken() .. "|" .. data)
        end
    end
end)

local function applyRt(data)
    local m = pm()
    local rs = m and m.WorldState
    if not valid(rs) then return end
    local byName = {}
    rs.LegStates:ForEach(function(k, v) byName[short(k:get())] = v:get() end)
    local changed = false
    for _, e in ipairs(split(data)) do
        local ph, cur = e:match("^@(%d+),(.+)$")
        local maxCharge, used = e:match("^S|(%d+)|(%d+)$")
        if maxCharge then
            pcall(function()
                local out = {}
                m:GetRevealsConsumed(out)
                maxCharge, used = tonumber(maxCharge), tonumber(used)
                if m.MaxRevealCharges ~= maxCharge then m.MaxRevealCharges = maxCharge; changed = true end
                if out.RevealsConsumed ~= used then m:SetRevealsConsumed(used); changed = true end
            end)
        elseif ph then
            if rs.CurrentPhase ~= tonumber(ph) then rs.CurrentPhase = tonumber(ph); changed = true end
            if cur ~= "-" and byName[cur] and rs.CurrentLeg ~= byName[cur] then rs.CurrentLeg = byName[cur]; changed = true end
        else
            -- RevealState is an ELegRevealState bitmask (can be >= 10 when scanned/revealed), so match %d+!
            local name, a, b, c, d = e:match("^(.-):(%d+)([01])([01])([01])$")
            local l = byName[name or ""]
            if l then
                local ra, vb, dc, ad = tonumber(a), b == "1", c == "1", d == "1"
                if l.RevealState ~= ra or l.Visited ~= vb or l.Discovered ~= dc or l.Active ~= ad then
                    local oldRev = l.RevealState
                    l.RevealState, l.Visited, l.Discovered, l.Active = ra, vb, dc, ad
                    if oldRev ~= ra then
                        pcall(function() l.OnLegStateChanged:Broadcast(l) end)
                        pcall(function() rs.OnLegRevealed:Broadcast(l) end)
                    end
                    changed = true
                end
            end
        end
    end
    if changed then refreshRouteUI(rs) end
    return next(byName) ~= nil
end

local modErrLogged = false
local function applyRtm(data)
    local m = pm()
    local rs = m and m.WorldState
    if not valid(rs) then return end
    local byName = {}
    rs.LegStates:ForEach(function(k, v) byName[short(k:get())] = v:get() end)
    local changed = 0
    for _, row in ipairs(split(data)) do
        local kind = row:sub(1, 2)
        if kind == "W|" then
            local want = {}
            for tag, v in row:sub(3):gmatch("([^,=]+)=([^,]+)") do
                local n = tonumber(v)
                if n then want[tag] = n end
            end
            changed = changed + writeWb(wbOf(rs, "RouteWhiteboard", "GetRouteWhiteboard"), want)
        elseif kind == "L|" then
            local f = {}
            for x in (row .. "|"):gmatch("([^|]*)|") do f[#f + 1] = x end
            -- f: kind, leg, revealable, instability, anchor requirement, modifiers, whiteboard
            local l = byName[f[2] or ""]
            if #f == 7 and valid(l) then
                -- 1) Sync AppliedModifiers first so any whiteboard side-effects are then overridden by exact LegWhiteboard
                local wantMods, haveMods = {}, {}
                if f[6] and f[6] ~= "" then
                    for mp in f[6]:gmatch("[^,]+") do wantMods[mp] = true end
                end
                pcall(function()
                    l.AppliedModifiers:ForEach(function(_, e)
                        local a = e:get()
                        if valid(a) then haveMods[path(a)] = a end
                    end)
                end)
                for mp, obj in pairs(haveMods) do
                    if not wantMods[mp] then
                        local okR, errR = pcall(function() l:RemoveModifier(obj) end)
                        if okR then
                            changed = changed + 1
                        elseif not modErrLogged then
                            modErrLogged = true
                            log("PT|prog guest RemoveModifier failed: %s", tostring(errR))
                        end
                    end
                end
                for mp in pairs(wantMods) do
                    if not haveMods[mp] then
                        local asset = loadAsset(mp)
                        if asset then
                            local okA, errA = pcall(function() l:ApplyModifier(asset, true) end)
                            if okA then
                                changed = changed + 1
                            elseif not modErrLogged then
                                modErrLogged = true
                                log("PT|prog guest ApplyModifier failed: %s", tostring(errA))
                            end
                        end
                    end
                end
                -- 2) Sync scalar leg properties
                if f[3] == "0" or f[3] == "1" then
                    local wantRev = f[3] == "1"
                    pcall(function() if l.Revealable ~= wantRev then l.Revealable = wantRev; changed = changed + 1 end end)
                end
                local ins = tonumber(f[4])
                if ins then
                    pcall(function() if math.abs((l.Instability or 0) - ins) > 0.001 then l.Instability = ins; changed = changed + 1 end end)
                end
                local anc = tonumber(f[5])
                if anc then
                    pcall(function() if math.abs((l.AnchorRequirement or 0) - anc) > 0.001 then l.AnchorRequirement = anc; changed = changed + 1 end end)
                end
                -- 3) Sync LegWhiteboard last (instability clouds, anchor counts, biome/feature tags)
                local wantWb = {}
                if f[7] and f[7] ~= "" then
                    for tag, v in f[7]:gmatch("([^,=]+)=([^,]+)") do
                        local n = tonumber(v)
                        if n then wantWb[tag] = n end
                    end
                end
                changed = changed + writeWb(wbOf(l, "LegWhiteboard", "GetLegWhiteboard"), wantWb)
            end
        end
    end
    if changed > 0 then
        refreshRouteUI(rs)
        log("PT|prog guest route map synced (%d updates)", changed)
    end
    return next(byName) ~= nil
end

local lbSeen, lbCount, lbExpected, lbReady, lbBatch = {}, 0, nil, false, nil
local lbKnown, lbSentUp, applyingLb = {}, {}, false
local hadGuestSession = false
local function resetGuestSaveState()
    local wiped = {}
    local sm = FindFirstOf("BP_StatusEffectManager_C")
    local im = FindFirstOf("BP_InventoryManager_C")
    if valid(im) then
        -- 1) Wipe ALL garage station upgrades + their status effects (prevents CarRepairer/Incubator/Shredder leaking into next save!)
        pcall(function()
            local gs = im.Inventory_GarageStations
            if valid(gs) then
                if valid(sm) then
                    for i = 0, gs:GetNumSlots() - 1 do
                        local sl = gs:GetSlot(i)
                        local it = valid(sl) and sl:GetItem(0)
                        if valid(it) then
                            local efList = sm:GetStatusEffects(it)
                            if efList then
                                for j = 1, #efList do
                                    local ef = efList[j]:get()
                                    if valid(ef) then pcall(sm.RemoveStatusEffect, sm, ef) end
                                end
                            end
                        end
                    end
                end
                gs:Empty()
                wiped[#wiped + 1] = "garageStations"
            end
        end)
        -- 2) Wipe player/hand/trunk/garage containers
        for _, cname in ipairs({ "Inventory_Player", "Inventory_PlayerHand", "Inventory_Trunk", "Inventory_GarageTransfer" }) do
            pcall(function()
                local c = im[cname]
                if valid(c) then c:Empty() end
            end)
        end
        pcall(function()
            im.Inventories_Garage:ForEach(function(_, v)
                local c = v:get()
                if valid(c) then pcall(c.Empty, c) end
            end)
        end)
        -- 3) Wipe car equipped items & their status effects (paint, decals, damaged/upgraded parts)
        pcall(function()
            local ce = im.Inventory_CarEquip
            if valid(ce) then
                ce.Slots:ForEach(function(_, e)
                    local sl = e:get()
                    if valid(sl) then
                        local it = sl:GetItem(0)
                        if valid(it) and valid(sm) then
                            local efList = sm:GetStatusEffects(it)
                            if efList then
                                for j = 1, #efList do
                                    local ef = efList[j]:get()
                                    if valid(ef) then pcall(sm.RemoveStatusEffect, sm, ef) end
                                end
                            end
                        end
                        pcall(sl.RemoveAllItems, sl, {})
                    end
                end)
                wiped[#wiped + 1] = "carEquip"
            end
        end)
        -- 4) Wipe research/recipe unlock graph & currencies
        pcall(function()
            local g = im.UnlockState
            if valid(g) then
                pcall(g.Reset, g)
                pcall(function() g.UnlockedNodes:Empty() end)
                pcall(function() g.PurchasedNodes:Empty() end)
                wiped[#wiped + 1] = "unlocks"
            end
            pcall(im.ClearRecipeCache, im)
            pcall(function() im.CurrencyTable:Empty() end)
        end)
    end
    -- 5) Wipe character upgrades (8-slot hotbar -> 4, T3 backpack -> T1, armor/gloves)
    local c = mcm()
    if c then
        pcall(function()
            c.PlayerUpgradesUnlocked:Empty()
            c:RebuildPlayerUpgrades()
            wiped[#wiped + 1] = "playerUpgrades"
        end)
    end
    -- 6) Wipe GlobalWhiteboard & LogBook
    local m = pm()
    if m then
        pcall(function()
            local wb = m.GlobalWhiteboard
            if valid(wb) then
                local tags = {}
                wb.Entries:ForEach(function(k) tags[#tags + 1] = k:get().TagName:ToString() end)
                for _, tag in ipairs(tags) do pcall(wb.ClearTag, wb, { TagName = FName(tag) }) end
                if #tags > 0 then wiped[#wiped + 1] = "wb(" .. #tags .. ")" end
            end
        end)
        pcall(function()
            local lb = m.LogBook
            if valid(lb) then
                pcall(lb.Reset, lb)
                pcall(lb.Clear, lb)
                pcall(function() lb.Entries:Empty() end)
                wiped[#wiped + 1] = "logbook"
            end
        end)
    end
    -- 7) Wipe QuestManager active + completed objectives/missions (prevents Q00 objectives from immediately completing!)
    local qm = FindFirstOf("BP_QuestManager_C")
    if valid(qm) then
        pcall(function()
            local drop = {}
            local a = qm.ActiveObjectives
            for i = 1, a:GetArrayNum() do
                local s = a[i]
                if valid(s.Objective) then drop[#drop + 1] = s.Objective end
            end
            for _, o in ipairs(drop) do pcall(qm.StopObjective, qm, o, false) end
            pcall(function() qm.CompletedObjectives:Empty() end)
            pcall(function() qm.CompletedMissions:Empty() end)
            wiped[#wiped + 1] = "quests"
        end)
    end
    log("PT|prog guest full save-state reset on RB_MainMenu (%s)", table.concat(wiped, ","))
end
RegisterLoadMapPreHook(function()
    if safety.guest() then hadGuestSession = true end
    lbBatch, applyingLb = nil, false
end)
RegisterLoadMapPostHook(function()
    lbSeen, lbCount, lbExpected, lbReady, lbBatch = {}, 0, nil, false, nil
    lbKnown, lbSentUp, applyingLb = {}, {}, false
    -- Full clean-slate reset when Guest returns to Main Menu so two saves NEVER bleed into each other!
    local w = UEHelpers.GetWorld()
    if hadGuestSession and valid(w) and w:GetFName():ToString() == "RB_MainMenu" then
        hadGuestSession = false
        pcall(resetGuestSaveState)
    end
end)
local function applyLb(data)
    local m = pm()
    local lb = m and m.LogBook
    if not valid(lb) then return end
    hadGuestSession = true
    local raw = data or ""
    local prune, entries = false, nil
    local gen, idx, tot, body = raw:match("^@(%d+):(%d+)/(%d+);(.*)$")
    if gen then
        gen, idx, tot = tonumber(gen), tonumber(idx), tonumber(tot)
        if not lbBatch or lbBatch.gen ~= gen then
            lbBatch = { gen = gen, tot = tot, seen = {}, got = 0, list = {} }
        end
        if not lbBatch.seen[idx] then
            lbBatch.seen[idx] = true
            lbBatch.got = lbBatch.got + 1
            for _, e in ipairs(split(body)) do lbBatch.list[#lbBatch.list + 1] = e end
        end
        if lbBatch.got < lbBatch.tot then return end
        entries = lbBatch.list
        lbBatch = nil
        prune = true
    else
        entries = split(raw)
        local expected = tonumber((entries[1] or ""):match("^@(%d+)$"))
        if expected then lbExpected = expected end
    end
    local have, haveCount = {}, 0
    for i = 1, #lb.Entries do
        local o = lb.Entries[i].DataObject
        if valid(o) then have[path(o)] = true; haveCount = haveCount + 1 end
    end
    local hasExtra = false
    local nowT = os.clock()
    if prune then
        local want = {}
        for _, p in ipairs(entries) do
            want[p] = true
            if lbSentUp[p] then lbSentUp[p] = nil end
        end
        for p in pairs(have) do
            if not want[p] and not (lbSentUp[p] and nowT - lbSentUp[p] < 15.0) then
                hasExtra = true
                break
            end
        end
    end
    local muted = {}
    if (hasExtra or not lbReady) and os.getenv("PT_MUTATE") ~= "noprogressquiet" and PTNative_Mute then
        -- Native AddEntry broadcasts this widget delegate; restored history must not look like hundreds of new discoveries.
        for _, w in ipairs(FindAllOf("UMG_LogBook_NotifMain_C") or {}) do
            if valid(w) and PTNative_Mute(w:GetAddress(), "OnLogbookEntryAdded") then muted[#muted + 1] = w end
        end
    end
    applyingLb = true
    local ok, err = pcall(function()
        if hasExtra then
            pcall(function() lb:Reset() end)
            pcall(function() lb:Clear() end)
            pcall(function() lb.Entries:Empty() end)
            have, lbKnown = {}, {}
            local added = 0
            for _, p in ipairs(entries) do
                local o = StaticFindObject(p)
                if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
                if valid(o) then
                    if pcall(function() lb:AddEntry(o) end) then have[p] = true; lbKnown[p] = true; added = added + 1 end
                end
            end
            log("PT|prog guest reset stale logbook (%d -> %d)", haveCount, added)
            lbReady = true
            return
        end
        for _, p in ipairs(entries) do
            if p:sub(1, 1) ~= "@" then
                if not lbSeen[p] then lbSeen[p], lbCount = true, lbCount + 1 end
                lbKnown[p] = true
                if not have[p] then
                    local o = StaticFindObject(p)
                    if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
                    if valid(o) then
                        local added = pcall(function() lb:AddEntry(o) end)
                        if added then have[p] = true end
                    end
                end
            end
        end
    end)
    applyingLb = false
    for _, w in ipairs(muted) do PTNative_Unmute(w:GetAddress()) end
    if not ok then error(err) end
    if prune or (lbExpected and lbCount >= lbExpected) then
        lbReady = true
        for p in pairs(have) do lbKnown[p] = true end
    end
end

local function applyPu(data)
    local c = mcm()
    if not c then return end
    local wantList, wantSet = split(data or ""), {}
    for _, p in ipairs(wantList) do wantSet[p] = true end
    local have, haveCount, hasExtra = {}, 0, false
    c.PlayerUpgradesUnlocked:ForEach(function(_, o)
        local a = o:get()
        if valid(a) then
            local p = path(a)
            have[p] = true
            haveCount = haveCount + 1
            if not wantSet[p] then hasExtra = true end
        end
    end)
    if hasExtra then
        -- Prune stale character upgrades (8-slot hotbar, large backpack, gloves/armor/rad curves) from a previous save!
        pcall(function() c.PlayerUpgradesUnlocked:Empty() end)
        have = {}
        local added = 0
        for _, p in ipairs(wantList) do
            local o = StaticFindObject(p)
            if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
            if valid(o) then
                pcall(c["Add Player Upgrade"], c, o)
                have[p] = true
                added = added + 1
            end
        end
        if added == 0 then
            pcall(function() c:RebuildPlayerUpgrades() end)
        end
        log("PT|prog guest reset stale player upgrades (%d -> %d)", haveCount, added)
        return
    end
    for _, p in ipairs(wantList) do
        if not have[p] then
            local o = StaticFindObject(p)
            if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
            if valid(o) then
                c["Add Player Upgrade"](c, o) -- the game's own: adds it and rebuilds pack layout, hotbar and damage curves
                log("PT|prog guest player upgrade %s", p:match("[^.]+$"))
            end
        end
    end
end

function M.reapplyWb() if safety.guest() and next(hostWb) then pcall(applyWb, nil) end end

-- The guest's work is queued and done a few ms a frame: a long save's logbook and whiteboard came as three 28 KB messages each and
-- one message held a rendered guest's frame 300-500 ms (AddEntry and SetTagFloat notify the game's listeners each time, 2026-10-24)
local work, head = {}, 1
local routeApplied, routeAskAt = {}, -math.huge
local pending = {} -- section and chunk queued and not done yet: the host's resend of the same chunk does not queue it twice
LoopInGameThreadWithDelay(16, function()
    if head > #work then return end
    local t = os.clock()
    while head <= #work and os.clock() - t < 0.004 do
        local w = work[head]
        head = head + 1 -- the slot stays: # of a table with a nil front is no border (queued work was dropped under lag)
        if w.key then pending[w.key] = nil end
        local ok, err = pcall(w.fn, w.data)
        if not ok then log("PT|error prog apply %s %s", w.sec, tostring(err))
        elseif (w.sec == "rt" or w.sec == "rtm") and err == true then routeApplied[w.sec] = true end
    end
    if head > #work then work, head = {}, 1 end
end)
RegisterLoadMapPostHook(function() work, head, pending, routeApplied, routeAskAt = {}, 1, {}, {}, -math.huge end)

for sec, fn in pairs({ wb = applyWb, un = applyUn, rt = applyRt, rtm = applyRtm, lb = applyLb, pu = applyPu }) do
    net.on("g.prog." .. sec, function(_, data)
        if not safety.guest() then return end
        if not got then ov.post("Host progress applied", "good") end
        got = true
        local key
        if sec ~= "rt" and sec ~= "rtm" then
            key = sec .. "|" .. data
            if pending[key] then return end
            pending[key] = true
        end
        work[#work + 1] = { sec = sec, fn = fn, data = data, key = key }
    end)
end

net.on("g.prog.route", function(_, data)
    if not safety.guest() or not net.hostSupports("route-map-state") then return end
    local transition = package.loaded.transition
    if transition and transition.route then
        work[#work + 1] = { sec = "route", fn = transition.route, data = data }
    end
end)

-- the penalty, as the game rolls it for the host (RemoveItemsPenalty, PenaltyMode switch): 1 and 3 keep crafted items, 3 rolls as 0
net.on("g.prog.pen", function(_, data)
    if not safety.guest() then return end
    local m, im = pm(), FindFirstOf("BP_InventoryManager_C")
    local bfl = FindObject("BFL_ItemPropertyUtilityFns_C", "Default__BFL_ItemPropertyUtilityFns_C")
    local lib = StaticFindObject("/Script/PenDriverUtils.Default__TuningFloatLibrary")
    if not (m and valid(im) and valid(bfl) and valid(lib)) then return end
    local mode = tonumber(data) or 0
    local keep = mode == 1 or mode == 3
    if mode == 3 then mode = 0 end
    local ret = lib:Conv_TuningFloatToFloat(m.RetentionPlayerInv)
    local world = UEHelpers.GetWorld()
    for _, c in ipairs({ im.Inventory_Player, im.Inventory_PlayerHand }) do
        local before = c:GetNumItems()
        bfl:RemoveRandomItems(c, ret, keep, mode, world, {})
        log("PT|prog guest penalty mode=%d retention=%.2f %d -> %d items", mode, ret, before, c:GetNumItems())
        ov.post("Failed run: some of your items were lost", "warn", "pen")
    end
    local bp = package.loaded["backpack"]
    if bp and bp.flush then bp.flush() end -- the host keeps the record: tell it now, a travel may follow within the second
end)

-- The host may send the first route snapshot before the local save-less
-- route model exists. Ask independently of the rest of the progress baseline.
LoopInGameThreadWithDelay(1000, function()
    if not safety.guest() or (routeApplied.rt and routeApplied.rtm) then return end
    local manager = pm()
    if not manager or not valid(manager.WorldState) then return end
    if os.clock() - routeAskAt < 5 then return end
    routeAskAt = os.clock()
    net.toHost("g.prog.map", "")
end)

-- ask until the host answers; again after every map change (the host's travel, ours)
-- Also watch Guest's LogBook for local discoveries (C scans, lore pickups, audio tapes) and forward them to Host!
local lastAsk = 0
LoopInGameThreadWithDelay(1000, function()
    if not safety.guest() then got = false; return end
    local pc = UEHelpers.GetPlayerController()
    local pawn = valid(pc) and pc.Pawn
    if not (pawn and valid(pawn) and pm() and gstate()) then return end
    if not got and os.time() - lastAsk >= 3 then lastAsk = os.time(); net.toHost("g.prog.hi", "") end
    if lbReady and not applyingLb and net.lifecycle() == "active" then
        local m = pm()
        local lb = m and m.LogBook
        if valid(lb) then
            local n = #lb.Entries
            local nowT = os.clock()
            local sent = 0
            for i = 1, n do
                local o = lb.Entries[i].DataObject
                if valid(o) then
                    local p = path(o)
                    if p and not lbKnown[p] and not lbSentUp[p] then
                        if net.toHost("g.prog.lbadd", p) then
                            lbKnown[p] = true
                            lbSentUp[p] = nowT
                            log("PT|prog guest -> host logbook entry %s", p:match("[^.]+$") or p)
                            sent = sent + 1
                            if sent >= 8 then break end
                        end
                    end
                end
            end
        end
    end
end)
RegisterLoadMapPostHook(function() got = false end)

return M
