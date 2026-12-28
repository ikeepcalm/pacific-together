-- Two-way Car Quirks sync (BP_StatusEffectManager_C.CarQuirks).
-- Negotiated via optional "quirks" capability so older peers stay compatible.
-- Host broadcasts active quirks + diagnosis knowledge; guest mirrors diagnosis and cures
-- quirks cured on the host without double-spending repair kits (RemoveStatusEffect + CleanCachedQuirks).
-- When a guest diagnoses or cures a quirk locally, it sends g.quirks.know / g.quirks.cure to the host.
local common = require("common")
local net = require("net")
local safety = require("safety")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "noquirks" }
if not M.enabled then return M end

local POLL_MS = 1000
local RESEND_S = 10
local SETTLE_S = 8
local QUIRK_CATEGORIES = 4

local BIT_DIAGNOSED = 1
local BIT_COND_PART = 2
local BIT_COND_TYPE = 4
local BIT_BEH_PART = 8
local BIT_BEH_TYPE = 16
local BIT_FULL_BASE = 32 -- bits 32, 64, 128, 256 for detective categories 0..3

local loadedAt = os.clock()
local lastSentAt = 0
local lastSentSig = nil
local hostSet = nil     -- guest: { [key] = count }
local hostKnown = {}    -- guest: { [key] = bits }
local myCounts = {}     -- guest: previous local counts for diffing cures
local myKnown = {}      -- guest: previous local known bits for diffing discoveries

local function valid(o)
    return o ~= nil and type(o) ~= "boolean" and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill)
end

local function manager()
    return common.first("BP_StatusEffectManager_C")
end

local function className(obj)
    if not valid(obj) then return "?" end
    local ok, n = pcall(function() return obj:GetClass():GetFName():ToString() end)
    return ok and n or "?"
end

local function quirkKey(q)
    local okC, cond = pcall(function() return q.QuirkCondition end)
    local okB, beh = pcall(function() return q.QuirkBehavior end)
    return className(okC and cond or nil) .. "|" .. className(okB and beh or nil)
end

local function listQuirks()
    local out = {}
    local m = manager()
    if not valid(m) then return out end
    pcall(function()
        local arr = m.CarQuirks
        if not arr then return end
        local n = arr:GetArrayNum()
        for i = 1, n do
            local q = arr[i]
            if valid(q) then out[#out + 1] = q end
        end
    end)
    return out
end

local function readKnown(q)
    local bits = 0
    pcall(function()
        if q.Diagnosed then bits = bits | BIT_DIAGNOSED end
        local cond = q.QuirkCondition
        if valid(cond) then
            if cond.PartKnown then bits = bits | BIT_COND_PART end
            if cond.TypeKnown then bits = bits | BIT_COND_TYPE end
        end
        local beh = q.QuirkBehavior
        if valid(beh) then
            if beh.PartKnown then bits = bits | BIT_BEH_PART end
            if beh.TypeKnown then bits = bits | BIT_BEH_TYPE end
        end
        for c = 0, QUIRK_CATEGORIES - 1 do
            local out = {}
            local ok = pcall(function() q:IsQuirkKnown(c, out) end)
            if ok and out.FullyKnown then bits = bits | (BIT_FULL_BASE << c) end
        end
    end)
    return bits
end

local function applyKnown(key, bits)
    if not bits or bits == 0 then return 0 end
    local added = 0
    for _, q in ipairs(listQuirks()) do
        if quirkKey(q) == key then
            local have = readKnown(q)
            local want = bits
            if (bits & BIT_DIAGNOSED) ~= 0 then
                for c = 0, QUIRK_CATEGORIES - 1 do want = want | (BIT_FULL_BASE << c) end
            end
            for c = 0, QUIRK_CATEGORIES - 1 do
                local bit = BIT_FULL_BASE << c
                if (want & bit) ~= 0 and (have & bit) == 0 then
                    local ok = pcall(function() q:FullyLearnQuirk(c, (bits & BIT_DIAGNOSED) ~= 0) end)
                    if ok then added = added | bit end
                end
            end
            pcall(function()
                if (bits & BIT_DIAGNOSED) ~= 0 and not q.Diagnosed then q.Diagnosed = true; added = added | BIT_DIAGNOSED end
                local cond = q.QuirkCondition
                if valid(cond) then
                    if (bits & BIT_COND_PART) ~= 0 and not cond.PartKnown then cond.PartKnown = true; added = added | BIT_COND_PART end
                    if (bits & BIT_COND_TYPE) ~= 0 and not cond.TypeKnown then cond.TypeKnown = true; added = added | BIT_COND_TYPE end
                end
                local beh = q.QuirkBehavior
                if valid(beh) then
                    if (bits & BIT_BEH_PART) ~= 0 and not beh.PartKnown then beh.PartKnown = true; added = added | BIT_BEH_PART end
                    if (bits & BIT_BEH_TYPE) ~= 0 and not beh.TypeKnown then beh.TypeKnown = true; added = added | BIT_BEH_TYPE end
                end
            end)
        end
    end
    return added
end

-- Remove a quirk without spending repair kits a second time (peer already paid).
local function cureOne(key)
    local m = manager()
    if not valid(m) then return false end
    for _, q in ipairs(listQuirks()) do
        if quirkKey(q) == key then
            local before = #listQuirks()
            pcall(function() m:RemoveStatusEffect(q) end)
            if #listQuirks() == before then pcall(function() m:CleanCachedQuirks() end) end
            if #listQuirks() < before then return true end
            local ok, res = pcall(function()
                local out = {}
                m:CureCarQuirk(q, out)
                return out.Removed == nil or out.Removed
            end)
            return ok and res or false
        end
    end
    return false
end

local function snapshot()
    local counts, known = {}, {}
    for _, q in ipairs(listQuirks()) do
        local k = quirkKey(q)
        counts[k] = (counts[k] or 0) + 1
        known[k] = (known[k] or 0) | readKnown(q)
    end
    return counts, known
end

local function encodeSet(counts, known)
    local keys = {}
    for k in pairs(counts) do keys[#keys + 1] = k end
    table.sort(keys)
    local rows = {}
    for _, k in ipairs(keys) do
        rows[#rows + 1] = string.format("%s=%d:%d", k, counts[k], known[k] or 0)
    end
    return table.concat(rows, "\n")
end

local function decodeSet(data)
    local counts, known = {}, {}
    for line in (data or ""):gmatch("[^\n]+") do
        local k, c, b = line:match("^([^=]+)=(%d+):(%d+)$")
        if k and c and b then
            counts[k] = tonumber(c)
            known[k] = tonumber(b)
        end
    end
    return counts, known
end

local function sendHostSet(force)
    if common.netMode() ~= "listen" then return end
    local guests = net.guests()
    if #guests == 0 then return end
    local counts, known = snapshot()
    local payload = encodeSet(counts, known)
    local now = os.clock()
    if not force and payload == lastSentSig and (now - lastSentAt) < RESEND_S then return end
    lastSentSig, lastSentAt = payload, now
    for _, pc in ipairs(guests) do
        if net.peerSupports(pc, "quirks") then net.toGuest(pc, "g.quirks.set", payload) end
    end
end

local function applyHostSet()
    if not hostSet or (os.clock() - loadedAt) < SETTLE_S then return end
    for k, bits in pairs(hostKnown) do
        local added = applyKnown(k, bits)
        if added ~= 0 then log("PT|quirks learned from host %s bits=%d", k, added) end
    end
    local curCounts = snapshot()
    for k, mine in pairs(curCounts) do
        local extra = mine - (hostSet[k] or 0)
        for _ = 1, extra do
            if cureOne(k) then
                log("PT|quirks cured from host %s", k)
                if myCounts[k] and myCounts[k] > 0 then myCounts[k] = myCounts[k] - 1 end
            end
        end
    end
end

RegisterLoadMapPreHook(function()
    loadedAt = os.clock()
    lastSentSig, lastSentAt = nil, 0
    hostSet, hostKnown, myCounts, myKnown = nil, {}, {}, {}
end)

net.on("g.quirks.set", function(_, data)
    if not safety.guest() or not net.hostSupports("quirks") then return end
    hostSet, hostKnown = decodeSet(data)
    applyHostSet()
end)

net.on("g.quirks.cure", function(_, key)
    if common.netMode() ~= "listen" or type(key) ~= "string" or #key == 0 or #key > 256 then return end
    if cureOne(key) then
        log("PT|quirks host cured from guest %s", key)
        sendHostSet(true)
    end
end)

net.on("g.quirks.know", function(_, data)
    if common.netMode() ~= "listen" or type(data) ~= "string" then return end
    local key, bits = data:match("^([^=]+)=(%d+)$")
    bits = tonumber(bits)
    if not key or not bits or #key > 256 then return end
    local added = applyKnown(key, bits)
    if added ~= 0 then
        log("PT|quirks host learned from guest %s bits=%d", key, added)
        sendHostSet(true)
    end
end)

LoopInGameThreadWithDelay(POLL_MS, function()
    local mode = common.netMode()
    if mode == "listen" then
        sendHostSet(false)
    elseif mode == "client" and net.hostSupports("quirks") then
        if (os.clock() - loadedAt) < SETTLE_S then return end
        applyHostSet()
        local curCounts, curKnown = snapshot()
        for k, prev in pairs(myCounts) do
            local nowC = curCounts[k] or 0
            -- Only report a cure if the host actually had this quirk (prevents stations.lua local-quirk cleanup from curing host quirks!).
            if hostSet and (hostSet[k] or 0) > nowC and prev > nowC then
                for _ = 1, (prev - nowC) do
                    log("PT|quirks guest cured %s -> host", k)
                    net.toHost("g.quirks.cure", k)
                end
            end
        end
        for k, bits in pairs(curKnown) do
            local prev = myKnown[k] or 0
            local gained = bits & (~prev)
            if gained ~= 0 and (gained & (~(hostKnown[k] or 0))) ~= 0 then
                log("PT|quirks guest learned %s bits=%d -> host", k, bits)
                net.toHost("g.quirks.know", string.format("%s=%d", k, bits))
            end
        end
        myCounts, myKnown = curCounts, curKnown
    end
end)

return M
