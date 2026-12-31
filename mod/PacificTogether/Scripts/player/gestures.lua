-- Synced procedural co-op gestures (survivor.lua arm rig, zero external assets):
--   J = Wave, K = Come here, L = Point (also fired silently when placing a ping in ping.lua).
-- Broadcast via net.share(..., true) so every peer sees the sender's survivor animate and gets a subtle toast.
local UEHelpers = require("UEHelpers")
local common = require("common")
local net = require("net")
local safety = require("safety")
local overlay = require("overlay")
local survivor = require("survivor")
local lang = require("lang")
local T = lang.t
local log = common.log

local M = {}
local OFF = os.getenv("PT_MUTATE") == "nogestures"
local COOLDOWN = 1.6
local lastSent = -10

local LABEL_KEY = {
    wave = "gestures.wave",
    come = "gestures.come",
    point = "gestures.point",
}
local SELF_KEY = {
    wave = "gestures.self_wave",
    come = "gestures.self_come",
    point = "gestures.self_point",
}

local function valid(o)
    return type(o) == "userdata" and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill)
end

local function inMenu()
    local pc = UEHelpers.GetPlayerController()
    if not valid(pc) then return true end
    local ok, cur = pcall(function() return pc.bShowMouseCursor end)
    return ok and cur == true
end

local function findCharById(id)
    if not id or id < 0 then return nil end
    for _, c in ipairs(FindAllOf("PDP_MainCharacter_C") or {}) do
        if valid(c) and net.idOf(c) == id then return c end
    end
    return nil
end

local function nameOfId(id, char)
    if valid(char) then
        local ok, n = pcall(function()
            local ps = char.PlayerState
            return valid(ps) and ps:GetPlayerName():ToString() or nil
        end)
        if ok and n and n ~= "" then return n end
    end
    local pc = net.pcOf(id)
    if valid(pc) then
        local ok, n = pcall(function()
            local ps = pc.PlayerState
            return valid(ps) and ps:GetPlayerName():ToString() or nil
        end)
        if ok and n and n ~= "" then return n end
    end
    return "Partner"
end

local function onGesture(_, data, from)
    if OFF or not safety.active() then return end
    local kind, silent = data:match("^([^|]+)|?(.*)$")
    if not LABEL_KEY[kind] then return end
    local c = findCharById(from)
    if valid(c) then
        survivor.gesture(c, kind)
        log("PT|gesture recv from=%s kind=%s", tostring(from), kind)
    end
    if silent ~= "1" then
        overlay.post(T(LABEL_KEY[kind], nameOfId(from, c)), 2.5)
    end
end

net.share("g.gesture", onGesture, true)

-- Trigger a gesture locally and broadcast it to teammates. silent=true skips the toast (used by ping.lua).
function M.trigger(kind, silent)
    if OFF or not safety.active() then return false end
    if not LABEL_KEY[kind] then return false end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return false end
    local h = package.loaded.health
    if h and h.localDown and h.localDown() then return false end
    local now = os.clock()
    if not silent and now - lastSent < COOLDOWN then return false end
    lastSent = now
    net.send("g.gesture", kind .. (silent and "|1" or ""))
    log("PT|gesture send kind=%s silent=%s", kind, tostring(silent == true))
    if not silent then
        overlay.post(T(SELF_KEY[kind]), 1.8)
    end
    return true
end

local pending = nil
LoopInGameThreadWithDelay(50, function()
    if not pending then return end
    local k = pending
    pending = nil
    if not inMenu() then
        local ok, err = pcall(M.trigger, k, false)
        if not ok then log("PT|error gesture %s", tostring(err)) end
    end
end)

if not OFF then
    common.onKeybind("gesture_wave", function() pending = "wave" end)
    common.onKeybind("gesture_come", function() pending = "come" end)
    common.onKeybind("gesture_point", function() pending = "point" end)
    log("PT|gestures keys bound %s=wave %s=come %s=point", common.keybindLabel("gesture_wave"), common.keybindLabel("gesture_come"), common.keybindLabel("gesture_point"))
end

return M
