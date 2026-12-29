-- Mid & Late-Game Zone Story Mechanisms Sync (world/story_props.lua):
--   Synchronizes interactive story mechanisms & visual states across Outer / Mid / Deep Zone chapters:
--     1. Stabilizer Towers (BP_BuildingFrame_Closed_Stabilizer_C): LoudActivation / SilentActivation / SetActivated / beams & lights
--     2. Tower & Facility Buttons / Switches (BP_Frob_Base_C, BP_Frob_ObservationTower_Button_C): press forwarding, GreenLight, enable/disable
--     3. Deep-Zone Barrier / Golden Gobbler Charge Arch (BP_GoldenGobblerChargeArch_C): PrimeStart / ActiveStart / CarCross VFX
--     4. Q06 Multi-Mural (BP_multiMural_C): SetMuralFlowers / SetMuralMountain / SetMuralHooks visual states
--     5. World Audio Logs / Tapes (BP_Spawn_Resource_Grab_AudioLog_C): bidirectional grab / hide state (LogBook entry synced via progression.lua)
--     6. Story Tag Setter Triggers (BP_TagSetterTrigger_C): Guest crossing a story trigger forwards cleanly to Host
--   Messages (protected under g.sprop.* in core/net.lua):
--     * g.sprop.act  guest -> host:  kind|x,y,z|verb
--     * g.sprop.fx   host -> guests: kind|x,y,z|verb
--     * g.sprop.st   host -> guests: periodic authoritative state lines (stab/frob)
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "nostoryprops" }
if not M.enabled then return M end

local function live(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function isTransient(o) return o:GetFullName():find("/Engine/Transient", 1, true) ~= nil end
local function keyOf(a)
    local ok, l = pcall(function() return a:K2_GetActorLocation() end)
    if not (ok and l) then return nil end
    return string.format("%.0f,%.0f,%.0f", l.X, l.Y, l.Z)
end

local function findNear(cls, key, maxDist)
    local x, y, z = key:match("^(%-?%d+),(%-?%d+),(%-?%d+)$")
    if not x then return nil end
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    local best, bestD2 = nil, (maxDist or 300) ^ 2
    for _, a in ipairs(FindAllOf(cls) or {}) do
        if live(a) and not isTransient(a) then
            local ok, l = pcall(function() return a:K2_GetActorLocation() end)
            if ok and l then
                local d2 = (l.X - x)^2 + (l.Y - y)^2 + (l.Z - z)^2
                if d2 < bestD2 then best, bestD2 = a, d2 end
            end
        end
    end
    return best
end

local function pawnNear(pc, actor, maxDist)
    local pawn = live(pc) and pc.Pawn or nil
    if not (live(pawn) and live(actor)) then return false end
    local ok1, p = pcall(function() return pawn:K2_GetActorLocation() end)
    local ok2, q = pcall(function() return actor:K2_GetActorLocation() end)
    if not (ok1 and ok2 and p and q) then return false end
    return (p.X - q.X)^2 + (p.Y - q.Y)^2 + (p.Z - q.Z)^2 <= (maxDist or 1800)^2
end

local st = {
    replaying = false,
    hooked = {},
    dedup = {},
    lastSnap = "",
    lastSnapAt = 0,
    triggered = {},
    muralState = {}, -- key -> "flowers"|"mountain"|"hooks"
}

RegisterLoadMapPreHook(function()
    st.replaying = false
    st.dedup = {}
    st.lastSnap, st.lastSnapAt = "", 0
    st.triggered = {}
    st.muralState = {}
end)

local function shouldSend(tag, cd)
    local now = os.clock()
    if (st.dedup[tag] or 0) > now then return false end
    st.dedup[tag] = now + (cd or 0.4)
    return true
end

-- Apply a story prop action/FX locally (used on both Host executing Guest intent and Guest replaying Host broadcast)
local function applyPropEvent(kind, key, verb, isHostExec)
    st.replaying = true
    local ok, err = pcall(function()
        if kind == "stab" then
            local a = findNear("BP_BuildingFrame_Closed_Stabilizer_C", key, 450)
            if not live(a) then return end
            if verb == "loud" then
                pcall(function() a:LoudActivation() end)
                pcall(function() a:SetActivated(true, false) end)
            elseif verb == "silent" then
                pcall(function() a:SilentActivation() end)
                pcall(function() a:SetActivated(true, true) end)
            elseif verb == "trig" then
                pcall(function() a:ActivateTriggerable() end)
            elseif verb == "disc" then
                pcall(function() a:SetDiscovered() end)
            end
        elseif kind == "frob" then
            local a = findNear("BP_Frob_ObservationTower_Button_C", key, 300) or findNear("BP_Frob_Base_C", key, 300)
            if not live(a) then return end
            if verb == "press" then
                if isHostExec then
                    local ran = false
                    pcall(function()
                        if live(a.Highlight) then
                            a.Highlight:InteractPressed(nil)
                            a.Highlight:InteractReleased(nil)
                            ran = true
                        end
                    end)
                    if not ran then pcall(function() a:Pressed_Event() end) end
                else
                    pcall(function() a:Pressed_Event() end)
                    pcall(function() a:FrobAnimDone_Event() end)
                    pcall(function() a:GreenLight(true) end)
                end
            elseif verb == "en" then
                pcall(function() a:EnableInteraction() end)
            elseif verb == "dis" then
                pcall(function() a:DisableInteraction(false) end)
            end
        elseif kind == "arch" then
            local a = findNear("BP_GoldenGobblerChargeArch_C", key, 800)
            if not live(a) then return end
            if verb == "prime" then pcall(function() a:PrimeStart_Event() end)
            elseif verb == "active" then pcall(function() a:ActiveStart_Event() end)
            elseif verb == "cross" then pcall(function() a:CarCross_Event() end) end
        elseif kind == "mural" then
            local a = findNear("BP_multiMural_C", key, 500)
            if not live(a) then return end
            if verb == "flowers" then pcall(function() a:SetMuralFlowers() end)
            elseif verb == "mountain" then pcall(function() a:SetMuralMountain() end)
            elseif verb == "hooks" then pcall(function() a:SetMuralHooks() end) end
        elseif kind == "audiolog" then
            local a = findNear("BP_Spawn_Resource_Grab_AudioLog_C", key, 300)
            if not live(a) then return end
            if verb == "grab" then
                if isHostExec then
                    pcall(function()
                        if live(a.Highlight) then
                            a.Highlight:InteractPressed(nil)
                            a.Highlight:InteractReleased(nil)
                        end
                    end)
                else
                    pcall(function() a:DataBlock_OpenLoad() end)
                    pcall(function() if live(a.Highlight) then a.Highlight:SetActive(false, false) end end)
                    pcall(function() a:SetActorHiddenInGame(true) end)
                    pcall(function() a:SetActorEnableCollision(false) end)
                end
            end
        elseif kind == "tagtrig" and isHostExec then
            local a = findNear("BP_TagSetterTrigger_C", key, 600)
            local pc = UEHelpers.GetPlayerController()
            local hp = live(pc) and pc.Pawn or nil
            if live(a) and live(hp) and not st.triggered[key] then
                st.triggered[key] = true
                pcall(function() a:ReceiveActorBeginOverlap(hp) end)
            end
        end
    end)
    st.replaying = false
    if not ok then log("PT|error sprop apply %s %s: %s", kind, verb, tostring(err)) end
end

-- Guest -> Host interaction intent
net.on("g.sprop.act", function(pc, data)
    if common.netMode() ~= "listen" or not safety.active() or type(data) ~= "string" or #data > 120 then return end
    local kind, key, verb = data:match("^([%w_]+)|([%-%d,]+)|([%w_]+)$")
    if not (kind and key and verb) then return end
    local clsMap = {
        stab = "BP_BuildingFrame_Closed_Stabilizer_C",
        frob = "BP_Frob_Base_C",
        arch = "BP_GoldenGobblerChargeArch_C",
        audiolog = "BP_Spawn_Resource_Grab_AudioLog_C",
        tagtrig = "BP_TagSetterTrigger_C",
    }
    local target = clsMap[kind] and findNear(clsMap[kind], key, kind == "arch" and 800 or 450) or nil
    if not live(target) then return end
    if not pawnNear(pc, target, kind == "arch" and 3500 or (kind == "stab" and 2500 or 1200)) then return end
    log("PT|sprop host executes guest %s %s @%s", kind, verb, key)
    applyPropEvent(kind, key, verb, true)
    -- Relay visual FX to all other guests
    local payload = string.format("%s|%s|%s", kind, key, verb)
    for _, g in ipairs(net.guests()) do
        if not pc or g:GetAddress() ~= pc:GetAddress() then
            pcall(net.toGuest, g, "g.sprop.fx", payload)
        end
    end
end)

-- Host -> Guest live visual/FX replay
net.on("g.sprop.fx", function(_, data)
    if not safety.guest() or type(data) ~= "string" then return end
    local kind, key, verb = data:match("^([%w_]+)|([%-%d,]+)|([%w_]+)$")
    if not (kind and key and verb) then return end
    applyPropEvent(kind, key, verb, false)
end)

-- Host -> Guest periodic authoritative state snapshot (catches late joiners & missed state changes)
net.on("g.sprop.st", function(_, data)
    if not safety.guest() or type(data) ~= "string" then return end
    st.replaying = true
    for line in data:gmatch("[^\n]+") do
        local kind, key, val = line:match("^([%w_]+)|([%-%d,]+)|([%w_]+)$")
        if kind == "stab" then
            local a = findNear("BP_BuildingFrame_Closed_Stabilizer_C", key, 450)
            if live(a) and val == "1" then
                local cur = false
                pcall(function()
                    local o = {}
                    a:IsActivated(o)
                    cur = (o.ReturnValue == true or o.Activated == true)
                end)
                if not cur then pcall(function() a:SetActivated(true, true) end) end
            end
        elseif kind == "frob" then
            local a = findNear("BP_Frob_Base_C", key, 300)
            if live(a) and live(a.Highlight) then
                local wantAct = val == "1"
                local curAct = a.Highlight:IsActive() == true
                if curAct ~= wantAct then
                    if wantAct then pcall(function() a:EnableInteraction() end)
                    else pcall(function() a:DisableInteraction(true) end) end
                end
            end
        elseif kind == "mural" then
            if st.muralState[key] ~= val then
                local a = findNear("BP_multiMural_C", key, 500)
                if live(a) then
                    local okM = false
                    if val == "flowers" then okM = pcall(function() a:SetMuralFlowers() end)
                    elseif val == "mountain" then okM = pcall(function() a:SetMuralMountain() end)
                    elseif val == "hooks" then okM = pcall(function() a:SetMuralHooks() end) end
                    if okM then st.muralState[key] = val end
                end
            end
        end
    end
    st.replaying = false
end)

local function emitProp(kind, actor, verb, guestCanSend)
    if not safety.active() or st.replaying or not live(actor) or isTransient(actor) then return end
    local key = keyOf(actor)
    if not key then return end
    if not shouldSend(kind .. "|" .. key .. "|" .. verb, 0.5) then return end
    local payload = string.format("%s|%s|%s", kind, key, verb)
    if common.netMode() == "listen" then
        if #net.guests() > 0 then net.toGuests("g.sprop.fx", payload) end
    elseif safety.guest() and guestCanSend then
        net.toHost("g.sprop.act", payload)
    end
end

local function hookFn(fullPath, cb)
    if st.hooked[fullPath] then return end
    if StaticFindObject(fullPath):IsValid() then
        st.hooked[fullPath] = true
        pcall(RegisterHook, fullPath, cb)
    end
end

local function ensureHooks()
    -- 1. Stabilizer Towers (Mid/Deep Zone)
    local STAB = "/Game/Gameplay/Buildings/Stabilizers/BP_BuildingFrame_Closed_Stabilizer.BP_BuildingFrame_Closed_Stabilizer_C:"
    for _, pair in ipairs({
        { "LoudActivation", "loud", true },
        { "SilentActivation", "silent", false },
        { "ActivateTriggerable", "trig", true },
        { "SetDiscovered", "disc", true },
    }) do
        hookFn(STAB .. pair[1], function(self) emitProp("stab", self:get(), pair[2], pair[3]) end)
    end

    -- 2. Observation Tower Buttons & Facility Frob Switches
    local OBTN = "/Game/Gameplay/Props/Buttons/BP_Frob_ObservationTower_Button.BP_Frob_ObservationTower_Button_C:"
    hookFn(OBTN .. "Pressed_Event", function(self) emitProp("frob", self:get(), "press", true) end)
    local FROB = "/Game/Gameplay/Props/Buttons/BP_Frob_Base.BP_Frob_Base_C:"
    hookFn(FROB .. "FrobAnimDone_Event", function(self) emitProp("frob", self:get(), "press", true) end)
    hookFn(FROB .. "EnableInteraction", function(self) emitProp("frob", self:get(), "en", false) end)
    hookFn(FROB .. "DisableInteraction", function(self) emitProp("frob", self:get(), "dis", false) end)

    -- 3. Q10 Deep-Zone Barrier / Golden Gobbler Charge Arch
    local ARCH = "/Game/Gameplay/Quests/Q10/BP_GoldenGobblerChargeArch.BP_GoldenGobblerChargeArch_C:"
    hookFn(ARCH .. "PrimeStart_Event", function(self) emitProp("arch", self:get(), "prime", false) end)
    hookFn(ARCH .. "ActiveStart_Event", function(self) emitProp("arch", self:get(), "active", false) end)
    hookFn(ARCH .. "CarCross_Event", function(self) emitProp("arch", self:get(), "cross", true) end)

    -- 4. Q06 Multi-Mural
    local MURAL = "/Game/Gameplay/Quests/Q06/BP_multiMural.BP_multiMural_C:"
    for _, pair in ipairs({ { "SetMuralFlowers", "flowers" }, { "SetMuralMountain", "mountain" }, { "SetMuralHooks", "hooks" } }) do
        hookFn(MURAL .. pair[1], function(self)
            local a = self:get()
            local k = live(a) and keyOf(a)
            if k then st.muralState[k] = pair[2] end
            emitProp("mural", a, pair[2], false)
        end)
    end

    -- 5. World Collectible Audio Logs
    local ALOG = "/Game/Gameplay/Inventory/Items/Narrative/Collectible/BP_Spawn_Resource_Grab_AudioLog.BP_Spawn_Resource_Grab_AudioLog_C:"
    hookFn(ALOG .. "DataBlock_OpenLoad", function(self) emitProp("audiolog", self:get(), "grab", true) end)

    -- 6. Story Tag Setter Triggers (Guest overlap -> Host)
    local TTRIG = "/Game/Gameplay/Quests/Tasks/BP_TagSetterTrigger.BP_TagSetterTrigger_C:ReceiveActorBeginOverlap"
    hookFn(TTRIG, function(self, otherP)
        if not safety.guest() or st.replaying then return end
        local pc = UEHelpers.GetPlayerController()
        local myPawn = live(pc) and pc.Pawn or nil
        local ok, other = pcall(function() return otherP:get() end)
        if ok and live(other) and live(myPawn) and other:GetAddress() == myPawn:GetAddress() then
            emitProp("tagtrig", self:get(), "enter", true)
        end
    end)
end

-- Periodic hook check + Host state snapshot (every 2 s, zero cost when none of these actors exist in the level!)
LoopInGameThreadWithDelay(2000, function()
    if not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    pcall(ensureHooks)
    if mode ~= "listen" or #net.guests() == 0 then return end
    local lines = {}
    for _, a in ipairs(FindAllOf("BP_BuildingFrame_Closed_Stabilizer_C") or {}) do
        if live(a) and not isTransient(a) then
            local k = keyOf(a)
            if k then
                local act = false
                pcall(function()
                    local o = {}
                    a:IsActivated(o)
                    act = (o.ReturnValue == true or o.Activated == true)
                end)
                lines[#lines + 1] = string.format("stab|%s|%d", k, act and 1 or 0)
            end
        end
    end
    for _, a in ipairs(FindAllOf("BP_Frob_Base_C") or {}) do
        if live(a) and not isTransient(a) and live(a.Highlight) then
            local k = keyOf(a)
            if k then
                lines[#lines + 1] = string.format("frob|%s|%d", k, a.Highlight:IsActive() and 1 or 0)
            end
        end
    end
    for k, val in pairs(st.muralState) do
        lines[#lines + 1] = string.format("mural|%s|%s", k, val)
    end
    if #lines == 0 then return end
    table.sort(lines)
    local msg = table.concat(lines, "\n")
    local now = os.clock()
    if msg ~= st.lastSnap or now - st.lastSnapAt >= 6.0 then
        st.lastSnap, st.lastSnapAt = msg, now
        net.toGuests("g.sprop.st", msg)
    end
end)

return M
