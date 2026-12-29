-- PT1 garage: doors for both players (docs/spikes/PT1-garage.md).
--   The garage doors' Logic Driver state machines never leave Closed in a listen/client session (playtest 1: no door ever moved),
--   so in a session the door position is driven here from the door's global switch. The guest's own directors would decide the
--   switches from the guest's fresh game, so they are stopped there and the host's three switches ("g.garage.sw") are applied.
-- Inert in single player (Q7): only runs as a listening host or a guest.
local common = require("common")
local safety = require("safety")
local net = require("net")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "nogarage" }

local function live(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function try(what, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("PT|error garage %s %s", what, tostring(err)) end
end

-- switch asset, the state name the game itself uses for it, the guest's director that writes it
local SW = {
    { "GSS_Garage_FrontDoorOpened", "LegSelectedAndEmbark", "BP_Director_GSS_GarageFrontDoor_C" },
    { "GSS_Garage_RearDoorOpened", "ButtonToggle" },
    { "GSS_Garage_ExitGateOpened", "GarageFrontDoor", "BP_Director_GSS_GarageExitGate_C" },
    { "GSS_Garage_DoorToLobbyEnabled", "GarageDoorToLobby" },
    { "GSS_RoutePlanner_Enabled", "RoutePlanner" },
    { "GSS_ZETI_Enabled", "ZetiDevice", "BP_Director_GSS_ZetiDevice_C" },
    { "GSS_FigEnabled", "FigEnabled", "BP_Director_GSS_FigEnabled_C" },
    { "GSS_PartShredderAllowed", "PartShredder" },
    { "GSS_Junction_ExitGatesClosed", "JunctionGates" },
    { "GSS_AbandonRunEnabled", "AbandonRun", "BP_Director_GSS_AbandonRunEnabled_C" },
    { "GSS_MainQuestsDormancy", "MainQuestsDormancy" },
}
local swCache = {}
RegisterLoadMapPreHook(function() swCache = {} end)
local function asset(n)
    local a = swCache[n]
    if a and a:IsValid() then return a end
    local p = "/Game/Systems/GlobalStateSwitches/" .. n .. "." .. n
    a = StaticFindObject(p)
    if not (a and a:IsValid()) then pcall(LoadAsset, p); a = StaticFindObject(p) end
    if a and a:IsValid() then swCache[n] = a end
    return a
end
local function gi() local g = FindFirstOf("DrivingGameInstance"); return live(g) and g or nil end

local function netted() local m = common.netMode(); return m == "listen" or m == "client" end

-- 60 Hz native-grade garage roll-up doors:
--   Host drives Front/Rear doors with native CheckForObstructions() + ReversePauseDuration halt-and-reverse (matching
--   BPSM_GarageDoor), native Wwise start/stop sounds, and streams exact (pos, dir) at 30 Hz while moving (0 B/s idle).
--   Guest smoothly tracks Host's exact (pos, dir) at 60 Hz with zero choppiness or drift.
local lastDrive = os.clock()
local moving = {}      -- door address -> "Opening" | "Closing"
local pauseUntil = {}  -- host: door address -> os.clock() end of ReversePauseDuration halt
local lastPosSentAt, lastPosMsg = 0, ""
local remotePos = {}   -- guest: "F"|"R" -> { pos, dir, dur, rxAt }
local function sound(d, what) if os.getenv("PT_MUTATE") ~= "nogaragedoorvisual" then pcall(function() d["On" .. what]() end) end end
local doors, doorsAt = {}, -math.huge
local quietUntil = 0 -- doors are torn down across a map load: reading them then returned garbage property types (suite 2026-10-22)
RegisterLoadMapPreHook(function() quietUntil, doors, doorsAt, moving, pauseUntil, remotePos, lastPosMsg = math.huge, {}, -math.huge, {}, {}, {}, "" end)
RegisterLoadMapPostHook(function() quietUntil = os.clock() + 2.5 end)

net.on("g.garage.pos", function(_, data)
    if not safety.guest() then return end
    local fp, fd, rp, rd = data:match("^([%d%.%-]+)|([%d%-]+)|([%d%.%-]+)|([%d%-]+)$")
    if not fp then return end
    local now = os.clock()
    remotePos.F = { pos = tonumber(fp) or 0, dir = tonumber(fd) or 0, rxAt = now }
    remotePos.R = { pos = tonumber(rp) or 0, dir = tonumber(rd) or 0, rxAt = now }
end)

local function setMovingSound(d, key, wantDir)
    if moving[key] ~= wantDir then
        if moving[key] then sound(d, moving[key] .. "End") end
        moving[key] = wantDir
        if wantDir then sound(d, wantDir .. "Start") end
    end
end

local function driveDoors()
    local now = os.clock()
    local dt = math.min(now - lastDrive, 0.1)
    lastDrive = now
    if now < quietUntil then return end
    local g = gi()
    if not g then return end
    if now - doorsAt > 2 then doors, doorsAt = FindAllOf("BP_GarageDoor_C") or {}, now end
    local mode = common.netMode()
    local fPos, fDir, rPos, rDir = -1, 0, -1, 0
    local anyMoving = false

    for _, d in ipairs(doors) do
        if live(d) and not d:GetFullName():find("/Engine/Transient", 1, true) then
            local isFront = d.IsFrontGarageDoor and true or false
            local key = d:GetAddress()
            local dur = math.max(d.MoveDuration or 3.0, 0.5)
            local pos = d.CurrentDoorPosition
            if type(pos) == "number" then
                if mode == "client" and remotePos[isFront and "F" or "R"] then
                    -- Guest: dead-reckon + softly converge to Host's exact 30 Hz stream at 60 FPS!
                    local st = remotePos[isFront and "F" or "R"]
                    local age = math.min(now - st.rxAt, 0.25)
                    local pred = math.max(0, math.min(1, st.pos + (st.dir / dur) * age))
                    local err = pred - pos
                    if math.abs(err) > 0.0005 then
                        local maxStep = (dt / dur) * 2.5 + math.abs(err) * math.min(1, dt * 14)
                        local step = math.max(-maxStep, math.min(maxStep, err))
                        d:SetDoorPosition(math.max(0, math.min(1, pos + step)))
                    end
                    local sdir = st.dir > 0 and "Opening" or (st.dir < 0 and "Closing" or nil)
                    setMovingSound(d, key, sdir)
                else
                    local swName = isFront and SW[1][1] or SW[2][1]
                    local a = asset(swName)
                    if a:IsValid() then
                        local target = g:GetGlobalSwitch(a) and 1 or 0
                        local dirNum = 0
                        if (pauseUntil[key] or 0) > now then
                            -- Halting briefly before reversing (native ReversePauseDuration)
                            setMovingSound(d, key, nil)
                            anyMoving = true
                        elseif math.abs(target - pos) > 0.001 then
                            local closing = target < pos
                            -- Host obstruction check on closing rear door (matches BPSM_GarageDoor)
                            if mode == "listen" and closing and not isFront then
                                local ob = {}
                                local okOb = pcall(function() d:CheckForObstructions(ob) end)
                                if okOb and ob["Has Obstruction"] then
                                    local revPause = tonumber(d.ReversePauseDuration) or 0.4
                                    pauseUntil[key] = now + revPause
                                    setMovingSound(d, key, nil)
                                    -- Flip rear door switch back to open so both Host & Guest reverse cleanly!
                                    pcall(function() g:SetGlobalSwitch(a, FName(SW[2][2]), 1) end)
                                    anyMoving = true
                                    closing = nil
                                end
                            end
                            if closing ~= nil then
                                local dir = closing and "Closing" or "Opening"
                                dirNum = closing and -1 or 1
                                setMovingSound(d, key, dir)
                                local step = math.min(dt / dur, math.abs(target - pos))
                                d:MoveDoorPosition(closing and -step or step)
                                pos = d.CurrentDoorPosition
                                anyMoving = true
                            end
                        else
                            setMovingSound(d, key, nil)
                        end
                        if isFront then fPos, fDir = pos, dirNum else rPos, rDir = pos, dirNum end
                    end
                end
            end
        end
    end

    -- Host streams exact garage door positions at 30 Hz while moving (or immediately on state change)
    if mode == "listen" and #net.guests() > 0 and (fPos >= 0 or rPos >= 0) then
        local msg = string.format("%.3f|%d|%.3f|%d", math.max(0, fPos), fDir, math.max(0, rPos), rDir)
        if msg ~= lastPosMsg and (not anyMoving or now - lastPosSentAt >= 0.033) then
            lastPosMsg, lastPosSentAt = msg, now
            net.toGuests("g.garage.pos", msg)
        end
    end
end

local function readSwitches()
    local g = gi()
    if not g then return nil end
    local t = {}
    for i, s in ipairs(SW) do
        local a = asset(s[1])
        t[i] = (a:IsValid() and g:GetGlobalSwitch(a)) and "1" or "0"
    end
    return table.concat(t)
end

-- Garage stations (Unmaker, fax, doors' keypads, storage ...): each level-placed BP_GarageInstallation_Spawner has an upgrade item in
-- its slot (a status effect of an ItemUpgrade class). The guest never loaded the host's save, so its slots are empty; the host lists
-- "spawner name -> installed upgrade classes" and the guest installs the missing ones with the spawner's own InstallSpecificUpgrade.
local function spawners()
    local r = {}
    for _, s in ipairs(FindAllOf("BP_GarageInstallation_Spawner_C") or {}) do
        if live(s) and not s:GetFullName():find("/Engine/Transient", 1, true) then r[#r + 1] = s end
    end
    return r
end
local function installed(s, im, sm)
    local a, r = {}, {}
    s:GetUpgradeArchetype(a)
    if not (a.Archetype and a.Archetype:IsValid()) then return r end
    local item = im:FindOrCreateGarageUpgradeSlot(a.Archetype, s.StationInstallTag):GetItem(0)
    if not (item and item:IsValid()) then return r end
    local list = sm:GetStatusEffects(item)
    for i = 1, #list do
        local e = list[i]:get()
        if e and e:IsValid() then r[#r + 1] = (e:GetClass():GetFullName():gsub("^%S+ ", "")) end
    end
    return r
end
local function managers()
    local im, sm = FindFirstOf("BP_InventoryManager_C"), FindFirstOf("BP_StatusEffectManager_C")
    if live(im) and live(sm) then return im, sm end
end
local function upgradeLines()
    local im, sm = managers()
    if not im then return nil end
    local L = {}
    for _, s in ipairs(spawners()) do
        local ok, r = pcall(installed, s, im, sm)
        if ok and #r > 0 then L[#L + 1] = s:GetFName():ToString() .. "\t" .. table.concat(r, ",") end
    end
    table.sort(L)
    return table.concat(L, "\n")
end

local done = {} -- guest: spawner full name .. class -> true once installed here (or given up)
-- An install that does not take is tried again after 2, 4, 8, 16, 32 s, then given up: the 30 picture frames of a long save
-- (FramedMount) never take on a guest, and installing all 30 again every 500 ms held each of its frames 60-70 ms (rendered profile,
-- 2026-10-24). Storage stations take only after a few tries (3 tries in 10 s missed them).
local tries = {}
local baselineUpDone, mapLoadedAt = false, os.clock()
local function applyUpgrades(data)
    local im, sm = managers()
    if not im then return end
    local list = spawners()
    local byName = {}
    for _, s in ipairs(list) do byName[s:GetFName():ToString()] = s end
    local wantBySpawner = {}
    for line in data:gmatch("[^\n]+") do
        local n, classes = line:match("^([^\t]+)\t(.*)$")
        if n then
            local set = wantBySpawner[n] or {}
            wantBySpawner[n] = set
            for c in classes:gmatch("[^,]+") do if c ~= "" then set[c] = true end end
        end
    end
    -- Pass 1: prune ALL stale upgrades in one pass so no leftover station (e.g. CarRepairer rays) ever stays active.
    local resetBudget = 64
    local anyReset = false
    for _, s in ipairs(list) do
        if resetBudget <= 0 then break end
        local n = s:GetFName():ToString()
        local wantSet = wantBySpawner[n]
        local okH, have = pcall(installed, s, im, sm)
        if okH and #have > 0 then
            local extra = false
            for _, h in ipairs(have) do
                if not (wantSet and wantSet[h]) then extra = true; break end
            end
            if extra then
                local rkey = "R:" .. s:GetFullName()
                local tr = tries[rkey]
                if not (tr and os.clock() < tr.at) then
                    resetBudget = resetBudget - 1
                    M.applying = true
                    pcall(s.ResetUpgrades, s)
                    local okA, after = pcall(installed, s, im, sm)
                    local stillExtra = false
                    for _, h in ipairs(okA and after or {}) do
                        if not (wantSet and wantSet[h]) then stillExtra = true; break end
                    end
                    if stillExtra then
                        pcall(function()
                            local a = {}
                            s:GetUpgradeArchetype(a)
                            if a.Archetype and a.Archetype:IsValid() then
                                local item = im:FindOrCreateGarageUpgradeSlot(a.Archetype, s.StationInstallTag):GetItem(0)
                                if item and item:IsValid() then
                                    local sl = sm:GetStatusEffects(item)
                                    for i = 1, #sl do
                                        local ef = sl[i]:get()
                                        if ef and ef:IsValid() then
                                            local cp = ef:GetClass():GetFullName():gsub("^%S+ ", "")
                                            if not (wantSet and wantSet[cp]) then pcall(sm.RemoveStatusEffect, sm, ef) end
                                        end
                                    end
                                end
                            end
                        end)
                        pcall(s.ResetUpgrades, s)
                        okA, after = pcall(installed, s, im, sm)
                        stillExtra = false
                        for _, h in ipairs(okA and after or {}) do
                            if not (wantSet and wantSet[h]) then stillExtra = true; break end
                        end
                    end
                    M.applying = false
                    local prefix = s:GetFullName()
                    for k in pairs(done) do if k:sub(1, #prefix) == prefix then done[k] = nil end end
                    if not stillExtra then
                        tries[rkey] = nil
                        anyReset = true
                        log("PT|garage reset stale upgrades on %s (%d -> %d)", n, #have, okA and #after or 0)
                        local okP, prog = pcall(require, "progression")
                        if okP and prog.reapplyWb then prog.reapplyWb() end
                    else
                        local k = (tr and tr.n or 0) + 1
                        tries[rkey] = { n = k, at = os.clock() + (k >= 4 and 3600 or 2 ^ k) }
                    end
                end
            end
        end
    end
    if anyReset then
        -- Extinguish any ceiling CarRepairer green lightning bolts and god-ray cones that lingered before ResetUpgrades ran
        for _, cr in ipairs(FindAllOf("BP_Garage_CarRepairer_C") or {}) do
            if live(cr) then
                pcall(function() cr["Healing FX Off"](cr) end)
                pcall(function() cr:FadeOutRaysSFX() end)
                pcall(function() if live(cr.SM_repair_GodRays) then cr.SM_repair_GodRays:SetVisibility(false, true) end end)
            end
        end
    end
    -- Pass 2: install wanted upgrades from the host (2 per 500 ms tick so joining a long save never freezes).
    local budget = 2
    for line in data:gmatch("[^\n]+") do
        if budget <= 0 then return end
        local n, classes = line:match("^([^\t]+)\t(.*)$")
        local s = n and byName[n]
        if s then
            local have
            for c in classes:gmatch("[^,]+") do
                local key = s:GetFullName() .. c
                local tr = tries[key]
                if budget > 0 and not done[key] and not (tr and os.clock() < tr.at) then
                    have = have or installed(s, im, sm)
                    local present = false
                    for _, h in ipairs(have) do if h == c then present = true end end
                    local cls = StaticFindObject(c)
                    if not (cls and cls:IsValid()) then pcall(LoadAsset, c); cls = StaticFindObject(c) end
                    if not present and cls and cls:IsValid() then
                        budget = budget - 1
                        M.applying = true -- stations.lua: this install is the host's, not the guest's own
                        -- Silent during initial garage join baseline; full native scaffold/build VFX for live installs!
                        local suppressVfx = not baselineUpDone
                        pcall(s.InstallSpecificUpgrade, s, cls, suppressVfx)
                        M.applying = false
                        local okNow, after = pcall(installed, s, im, sm)
                        for _, h in ipairs(okNow and after or {}) do if h == c then present = true end end
                        if present then
                            log("PT|garage installed %s on %s (vfx=%s)", c:match("[^.]+$"), n, tostring(not suppressVfx))
                            local okP, prog = pcall(require, "progression")
                            if okP and prog.reapplyWb then prog.reapplyWb() end -- the install counted itself into the copied WB.GarageUpgrades tags
                        else
                            local k = (tr and tr.n or 0) + 1
                            tr = { n = k, at = os.clock() + 2 ^ k }
                            tries[key] = tr
                            if k >= 6 then
                                done[key] = true
                                log("PT|garage install of %s on %s did not take in 6 tries: given up", c:match("[^.]+$"), n)
                            end
                        end
                    end
                    if present then done[key] = true end
                end
            end
        end
    end
    if budget > 0 then baselineUpDone = true end
end

local last, lastSent, lastUp, lastUpSent, lastUpCheck = nil, 0, nil, 0, 0
local function hostTick()
    local s = readSwitches()
    if s and (s ~= last or os.clock() - lastSent > 3) then
        last, lastSent, lastPosMsg = s, os.clock(), ""
        net.toGuests("g.garage.sw", s)
    end
    if os.clock() - lastUpCheck < 6 then return end -- 71 spawners' installs read: every 2 s it was ~1 s a minute on a host
    lastUpCheck = os.clock()
    local u = upgradeLines()
    if u and (u ~= lastUp or os.clock() - lastUpSent > 4) then
        lastUp, lastUpSent = u, os.clock()
        net.toGuests("g.garage.up", u)
    end
end

local want, wantUp
-- stations.lua: the upgrade classes installed on a spawner on this side / in the host's last list (guest)
function M.installedOn(s) local im, sm = managers(); return im and installed(s, im, sm) or {} end
function M.hostHas(name, cls)
    if not wantUp then return nil end
    for line in wantUp:gmatch("[^\n]+") do
        local n, classes = line:match("^([^\t]+)\t(.*)$")
        if n == name then
            for c in classes:gmatch("[^,]+") do if c == cls then return true end end
        end
    end
    return false
end
net.on("g.garage.sw", function(_, data) want = data end)
net.on("g.garage.up", function(_, data) wantUp = data end)

local screenOn
local function guestTick()
    for _, s in ipairs(SW) do
        if s[3] then
            for _, d in ipairs(FindAllOf(s[3]) or {}) do if live(d) and d:IsTickEnabled() then d:SetTickEnabled(false) end end
        end
    end
    if wantUp then try("upgrades", applyUpgrades, wantUp) end
    -- the status monitor's start-up runs on the host's return-to-garage moment only: the guest's stayed black (hand test 2026-11-01)
    -- shortcut: always on for the guest; mirror the host's state if the host's can be legitimately off
    -- (once per map: its start-up flickers through 0)
    if not screenOn then
        for _, d in ipairs(FindAllOf("BP_Garage_StatusDisplay_C") or {}) do
            if live(d) and d.StartupTimeline_Brightness_57C1FD07453CC1F37491EC8375046A4D == 0 then d:SetDisplayEnabled(true); screenOn = true end
        end
    end
    local g = gi()
    if not (g and want) then return end
    for i, s in ipairs(SW) do
        local a = asset(s[1])
        local on = want:sub(i, i) == "1"
        if a:IsValid() and (g:GetGlobalSwitch(a) and true or false) ~= on then g:SetGlobalSwitch(a, FName(s[2]), on and 1 or 2) end
    end
end

RegisterLoadMapPreHook(function() want, wantUp, last, lastUp, done, tries, screenOn, baselineUpDone = nil, nil, nil, nil, {}, {}, nil, false end)
RegisterLoadMapPostHook(function() done, tries, screenOn, baselineUpDone, mapLoadedAt = {}, {}, nil, false, os.clock() end)

-- Instant live garage upgrade build animation (Host -> Guests, 0 ms latency):
-- When Host builds a new station/upgrade in the garage (SuppressBuildVFX == false), push g.garage.live immediately so
-- Guests run InstallSpecificUpgrade(cls, false) and see the full native BP_scaffoldAssetBuild hologram + audio!
local liveUpHooked, liveSeHooked, suppressLiveBroadcast = false, false, false
function M.broadcastLive(name, clsPath, excludePc)
    if not M.enabled or safety.guest() then return end
    local payload = name .. "\t" .. clsPath
    for _, g in ipairs(net.guests()) do
        if not excludePc or g:GetAddress() ~= excludePc:GetAddress() then
            pcall(net.toGuest, g, "g.garage.live", payload)
        end
    end
    lastUpCheck = 0
end
local function hookHostUpgrade()
    if not live(FindFirstOf("BP_GarageInstallation_Spawner_C")) then return end
    local SP_PATH = "/Game/Gameplay/CarGarage/BP_GarageInstallation_Spawner.BP_GarageInstallation_Spawner_C"
    if not liveUpHooked then
        liveUpHooked = pcall(RegisterHook, SP_PATH .. ":InstallSpecificUpgrade", function(self, cls, suppress)
            if not M.enabled or suppressLiveBroadcast or safety.guest() or not safety.active() then return end
            if #net.guests() == 0 or os.clock() - mapLoadedAt < 4 then return end
            local okS, sup = pcall(function() return suppress:get() end)
            if okS and sup == true then return end -- load/debug restore, not a live build
            local s, c = self:get(), cls:get()
            if not (live(s) and live(c)) then return end
            local name = s:GetFName():ToString()
            local cp = c:GetFullName():gsub("^%S+ ", "")
            M.broadcastLive(name, cp, nil)
            log("PT|garage live upgrade pushed %s on %s", cp:match("[^.]+$"), name)
        end)
    end
    -- Upgrade Kits (BP_BaseGarageUpgrade_ToolManifestation) install via BP_StatusEffectManager:AddItemStatusEffect,
    -- which fires "On Status Effect Added to Some Item" on the spawner (NOT InstallSpecificUpgrade!). Hook it for 0 ms live VFX!
    if not liveSeHooked then
        liveSeHooked = pcall(RegisterHook, SP_PATH .. ":On Status Effect Added to Some Item", function(self, instP, seP)
            if not M.enabled or suppressLiveBroadcast or safety.guest() or not safety.active() then return end
            if #net.guests() == 0 or os.clock() - mapLoadedAt < 4 then return end
            local s, inst, se = self:get(), instP and instP:get(), seP and seP:get()
            if not (live(s) and live(inst) and live(se) and s.StationActive) then return end
            local okA, upActor = pcall(function() local o = {}; s:GetUpgradeActor(o); return o["Upgrade Actor"] end)
            if not (okA and live(upActor) and live(upActor.Instance)) then return end
            if upActor.Instance:GetAddress() ~= inst:GetAddress() then return end
            local cls = se:GetClass()
            if not live(cls) then return end
            local cp = cls:GetFullName():gsub("^%S+ ", "")
            if not cp:find("UP_Garage_", 1, true) then return end
            local name = s:GetFName():ToString()
            M.broadcastLive(name, cp, nil)
            log("PT|garage live kit upgrade pushed %s on %s (0 ms)", cp:match("[^.]+$"), name)
        end)
    end
end
function M.setSuppressLive(v) suppressLiveBroadcast = v == true end

net.on("g.garage.live", function(_, data)
    if not (M.enabled and safety.guest()) then return end
    local name, cp = data:match("^([^\t]+)\t(.+)$")
    if not (name and cp) then return end
    try("live upgrade", function()
        local im, sm = managers()
        if not im then return end
        local target
        for _, s in ipairs(spawners()) do
            if s:GetFName():ToString() == name then target = s; break end
        end
        if not target then return end
        local okH, have = pcall(installed, target, im, sm)
        for _, h in ipairs(okH and have or {}) do if h == cp then return end end
        local cls = StaticFindObject(cp)
        if not (cls and cls:IsValid()) then pcall(LoadAsset, cp); cls = StaticFindObject(cp) end
        if not (cls and cls:IsValid()) then return end
        M.applying = true
        pcall(target.InstallSpecificUpgrade, target, cls, false) -- SuppressBuildVFX = false -> plays full build scaffold + VFX + SFX!
        M.applying = false
        done[target:GetFullName() .. cp] = true
        baselineUpDone = true
        log("PT|garage live build VFX %s on %s", cp:match("[^.]+$"), name)
        local okP, prog = pcall(require, "progression")
        if okP and prog.reapplyWb then prog.reapplyWb() end
    end)
end)

-- Route Planner wall map (BP_RunPlanner_MapTable_2_C) is now owned by world/routemap.lua (without stealing camera via Activate()!).

-- The guest presses the back-door button: its own press plays the button animation locally and sends g.garage.btn
-- to the host, which presses its button and streams exact switch + 30 Hz door position back to all guests.
local hooked, btnReplaying = false, false
local function hookButton()
    if hooked or not live(FindFirstOf("BP_BackDoorButton_01_C")) then return end
    local ok = pcall(RegisterHook, "/Game/Gameplay/CarGarage/BP_BackDoorButton_01.BP_BackDoorButton_01_C:BndEvt__Highlight_K2Node_ComponentBoundEvent_0_OnHighlightInteract__DelegateSignature", function()
        if not M.enabled or btnReplaying then return end
        if safety.guest() then
            net.toHost("g.garage.btn", "")
        elseif common.netMode() == "listen" and #net.guests() > 0 then
            net.toGuests("g.garage.btnfx", "")
            common.defer(40, function()
                local s = readSwitches()
                if s then last, lastSent = s, os.clock(); net.toGuests("g.garage.sw", s) end
            end)
        end
    end)
    hooked = ok
end
net.on("g.garage.btn", function(pc)
    local b = FindFirstOf("BP_BackDoorButton_01_C")
    if M.enabled and live(b) then
        btnReplaying = true
        pcall(function()
            b.Highlight:InteractPressed(nil)
            b.Highlight:InteractReleased(nil)
        end)
        btnReplaying = false
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.garage.btnfx", "") end
        end
        common.defer(40, function()
            local s = readSwitches()
            if s then last, lastSent = s, os.clock(); net.toGuests("g.garage.sw", s) end
        end)
    end
end)
net.on("g.garage.btnfx", function()
    if not (M.enabled and safety.guest()) then return end
    local b = FindFirstOf("BP_BackDoorButton_01_C")
    if live(b) and live(b.buttonAnim) then
        pcall(function()
            b.buttonAnim:SetPlayRate(1.0)
            b.buttonAnim:PlayFromStart()
        end)
    end
end)

-- Battery charger lever + charge state + sparks are now owned by stations_fx.lua (full state + visual sync).

-- Z.E.T.I. / В.Э.Н.З. (BP_Garage_RouteTuner_C): NOT a BP_GarageInstallation_Spawner!
-- Installing the tuner part sets WB.Missions.Expeditions.TunerPartInstalled, swaps SM_RouteTuner_02 -> SM_RouteTuner_Installed,
-- plays BootUpSequence() (sparks, lights, screen, SFX), and enables GSS_ZETI_Enabled. Synced both ways (Host <-> Guest)!
local zetiHooked, zetiReplaying, zetiHostInstalled, zetiHostSentAt = false, false, nil, 0
RegisterLoadMapPreHook(function() zetiHostInstalled, zetiHostSentAt = nil, 0 end)
local function findRouteTuner()
    for _, rt in ipairs(FindAllOf("BP_Garage_RouteTuner_C") or {}) do
        if live(rt) and not rt:GetFullName():find("/Engine/Transient", 1, true) then return rt end
    end
end
local function applyRouteTunerInstalled(installedState, playBootFx)
    local rt = findRouteTuner()
    if not live(rt) then return end
    local okCur, cur = pcall(function() return rt:IsTunerInstalled() == true end)
    local pm = FindFirstOf("BP_ProgressionManager_C")
    if live(pm) and live(pm.GlobalWhiteboard) then
        pcall(function()
            if installedState then
                pm.GlobalWhiteboard:SetTagBool({ TagName = FName("WB.Missions.Expeditions.TunerPartInstalled") }, true)
            else
                pm.GlobalWhiteboard:ClearTag({ TagName = FName("WB.Missions.Expeditions.TunerPartInstalled") })
            end
        end)
    end
    zetiReplaying = true
    pcall(function()
        if installedState then
            if live(rt.SM_RouteTuner_02) then rt.SM_RouteTuner_02:SetVisibility(false, false) end
            if live(rt.SM_RouteTuner_Installed) then rt.SM_RouteTuner_Installed:SetVisibility(true, false) end
            if playBootFx and not (okCur and cur) then
                pcall(rt.BootUpSequence, rt)
            else
                pcall(rt["Set Visuals State"], rt, true)
            end
            pcall(rt.SetupHighlight, rt)
        else
            if live(rt.SM_RouteTuner_02) then rt.SM_RouteTuner_02:SetVisibility(true, false) end
            if live(rt.SM_RouteTuner_Installed) then rt.SM_RouteTuner_Installed:SetVisibility(false, false) end
            pcall(rt["Set Visuals State"], rt, false)
            pcall(rt.SetupHighlight, rt)
        end
    end)
    zetiReplaying = false
end
local function hookRouteTuner()
    if zetiHooked or not findRouteTuner() then return end
    local ok = pcall(RegisterHook, "/Game/Gameplay/CarGarage/Stations/RouteTuner/BP_Garage_RouteTuner.BP_Garage_RouteTuner_C:InstallPart", function()
        if not M.enabled or zetiReplaying or not safety.active() then return end
        if safety.guest() then
            net.toHost("g.garage.zeti", "install")
            log("PT|garage guest sent Z.E.T.I. InstallPart")
        elseif common.netMode() == "listen" and #net.guests() > 0 then
            zetiHostInstalled = true
            zetiHostSentAt = os.clock()
            net.toGuests("g.garage.zeti", "install")
            log("PT|garage host broadcast Z.E.T.I. InstallPart")
        end
    end)
    zetiHooked = ok
end
local function syncRouteTuner()
    if safety.guest() or #net.guests() == 0 then return end
    local rt = findRouteTuner()
    if not live(rt) then return end
    local ok, inst = pcall(function() return rt:IsTunerInstalled() == true end)
    if not ok then return end
    local now = os.clock()
    if zetiHostInstalled ~= inst or now - zetiHostSentAt > 6 then
        local firstFlip = (zetiHostInstalled == false and inst == true)
        zetiHostInstalled = inst
        zetiHostSentAt = now
        net.toGuests("g.garage.zeti", firstFlip and "install" or (inst and "1" or "0"))
    end
end
net.on("g.garage.zeti", function(pc, data)
    if not M.enabled or not safety.active() then return end
    if safety.guest() then
        if data == "install" then
            applyRouteTunerInstalled(true, true)
            log("PT|garage guest installed Z.E.T.I. with BootUpSequence")
        elseif data == "1" or data == "0" then
            local wantInst = (data == "1")
            local rt = findRouteTuner()
            if live(rt) then
                local okCur, cur = pcall(function() return rt:IsTunerInstalled() == true end)
                local visMismatch = live(rt.SM_RouteTuner_Installed) and ((rt.SM_RouteTuner_Installed:IsVisible() == true) ~= wantInst)
                if (not okCur) or cur ~= wantInst or visMismatch then
                    applyRouteTunerInstalled(wantInst, false)
                    log("PT|garage guest reconciled Z.E.T.I. installed=%s", tostring(wantInst))
                end
            end
        end
    elseif common.netMode() == "listen" and data == "install" then
        applyRouteTunerInstalled(true, true)
        zetiHostInstalled = true
        zetiHostSentAt = os.clock()
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.garage.zeti", "install") end
        end
        log("PT|garage host installed Z.E.T.I. from guest with BootUpSequence")
    end
end)

LoopInGameThreadWithDelay(500, function()
    if not M.enabled or not netted() then last, want = nil, nil return end
    try("hook", hookButton)
    try("uphook", hookHostUpgrade)
    try("zetihook", hookRouteTuner)
    try("zeti", syncRouteTuner)
    if safety.guest() then try("guest", guestTick) elseif safety.active() then try("host", hostTick) end
end)

LoopInGameThreadWithDelay(16, function()
    if not M.enabled or not netted() then return end
    try("drive", driveDoors)
end)

M.readSwitches = readSwitches
return M
