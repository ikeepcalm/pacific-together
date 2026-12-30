-- DoorSync v3 (doors.lua) — Native-grade synchronization for ALL doors in Pacific Drive:
--   1. Building & Garage doors (BP_Door_Single, BP_Door_Double, BP_Door_Sliding_Single, BP_Prop_FacilityDoor,
--      and external locks BP_ExternalDoorLock_Keypad / BP_ExternalDoorLock_HandDryer) — BOTH map-placed (Garage,
--      missions) AND procedural zone copies:
--      * Uses PacificTogether.pak bytecode patches in BP_Door_Single & BP_Door_Double:
--          - CalcPlayerDotProduct honors self.MinRandomAngle = -1001.0 (State 1) / -1002.0 (State 2) so doors
--            ALWAYS swing smoothly via native AnimTimeline / Timeline_0 in the opener's exact side/direction!
--          - ForceUnlockDoor natively calls BP_LockedComponent:SetLockStrength(0) (clears SE_Locked_C padlock UI).
--          - Set Door from State(0) & UnlockOtherDoor restore localized native ActionText & double-door highlights.
--      * Full initial snapshot + diff reconciliation for ALL map-placed doors on join (fixes Garage backroom
--        double doors, exterior rear door, basement/office doors staying locked or desynced on Guest).
--      * Instant bidirectional event sync (<30 ms) for single doors, BOTH leaves of double doors, sliding doors,
--        facility tunnel doors, keypads, and hand dryer locks.
--   2. Car doors, hood & trunk (BP_CarPart_Door_Base, BP_Panel_Base on SLOT_Hood):
--      * Instant Host -> Guest open/shut/kick sync (<16 ms) + 20 Hz PhysX angular-velocity servo for open swinging
--        car doors (0 B/s when shut/stationary).
local common = require("common")
local safety = require("safety")
local net = require("net")

local M = { enabled = os.getenv("PT_MUTATE") ~= "nodoorsync" }
if not M.enabled then return M end

local RF_WasLoaded = 0x00080000
local NONE = FName("None")
local FORCE_STATE1 = -1001.0
local FORCE_STATE2 = -1002.0

local function live(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function fpath(o) return (o:GetFullName():gsub("^%S+ ", "")) end
local function vec(x, y, z) return { X = x, Y = y, Z = z } end
local function wrap180(a) return ((a + 180) % 360) - 180 end
local function isTransient(o) return fpath(o):find("/Engine/Transient", 1, true) ~= nil end
local function visualMod() return package.loaded.visual end
local function carMod() return package.loaded.car end
local function carSyncMod() return package.loaded.car_sync end

-- ====================================================================================================================
-- 1. BUILDING, GARAGE & FACILITY DOORS
-- ====================================================================================================================

local DOOR_CLASSES = { "BP_Door_Single_C", "BP_Door_Sliding_Single_C" }
local INTERACT_EV = "BndEvt__Highlight_K2Node_ComponentBoundEvent_0_OnHighlightInteract__DelegateSignature"
local OTHER_EV = "BndEvt__Highlight_OtherDoor_K2Node_ComponentBoundEvent_0_OnHighlightInteract__DelegateSignature"
local UNLOCK_EV = "OnLockOpened_Event_0"

local applyingBuilding = false
local swingHold = {}    -- door addr -> os.clock() until which remote snapshots won't clobber an active local swing
local hookedBldg = {}   -- fnPath -> true
local mapDoorCache = {} -- cached list of map-placed doors (refreshed every 2 s)
local mapDoorCacheAt = -10
local lastSnapSent = ""
local lastGuestCount = 0
local snapBurstUntil = 0

RegisterLoadMapPreHook(function()
    swingHold = {}
    mapDoorCache, mapDoorCacheAt = {}, -10
    lastSnapSent, lastGuestCount, snapBurstUntil = "", 0, 0
end)

RegisterLoadMapPostHook(function()
    mapDoorCache, mapDoorCacheAt = {}, -10
    lastSnapSent = ""
    snapBurstUntil = os.clock() + 6.0
end)

local function isDoubleDoor(d)
    local ok, v = pcall(function() return d.IsDoubleDoor or live(d.Highlight_OtherDoor) end)
    return ok and v == true
end

local function isSlidingDoor(d)
    local ok, s = pcall(function() return d:GetClass():GetFName():ToString() end)
    return ok and s and s:find("Sliding", 1, true) ~= nil
end

local function bldgKeyOf(d)
    if not live(d) then return nil end
    local v = visualMod()
    if v and v.copyKey then
        local ck = v.copyKey(d)
        if ck then return ck end
    end
    if not isTransient(d) and (d:HasAnyFlags(RF_WasLoaded) or common.netMode() == "listen") then
        return fpath(d)
    end
    return nil
end

local function collectMapDoors()
    local now = os.clock()
    if now - mapDoorCacheAt < 2.0 and #mapDoorCache > 0 then
        local ok = true
        for i = 1, #mapDoorCache do if not live(mapDoorCache[i]) then ok = false; break end end
        if ok then return mapDoorCache end
    end
    local out, seen = {}, {}
    local v = visualMod()
    for _, cls in ipairs(DOOR_CLASSES) do
        for _, d in ipairs(FindAllOf(cls) or {}) do
            if live(d) and not isTransient(d) and d:HasAnyFlags(RF_WasLoaded) then
                local addr = d:GetAddress()
                local ck = v and v.copyKey and v.copyKey(d) or nil
                if not seen[addr] and not ck then
                    seen[addr] = true
                    out[#out + 1] = d
                end
            end
        end
    end
    mapDoorCache, mapDoorCacheAt = out, now
    return out
end

local function findBldgDoor(key)
    if not key or key == "" then return nil end
    local v = visualMod()
    if common.netMode() == "client" and v and v.findCopy then
        local c = v.findCopy(key)
        if live(c) then return c end
    end
    -- Fast path: cached map-placed doors
    for _, d in ipairs(collectMapDoors()) do
        if live(d) and (fpath(d) == key or d:GetFName():ToString() == key) then return d end
    end
    -- Fallback scan (newly streamed or zone host actor)
    for _, cls in ipairs(DOOR_CLASSES) do
        for _, d in ipairs(FindAllOf(cls) or {}) do
            if live(d) and not isTransient(d) and (fpath(d) == key or d:GetFName():ToString() == key) then
                return d
            end
        end
    end
    return nil
end

local function readDoorStates(d)
    local st = 0
    pcall(function() st = d.CurrentState or 0 end)
    local ost = -1
    if isDoubleDoor(d) then
        pcall(function() ost = d.OtherDoorCurrentState or 0 end)
    end
    pcall(function()
        if d.IsClosing then
            if (st == 1 or st == 2) and math.abs((d.AnimTarget or 0) - (d.AnimTargetClosed or 0)) < 1.0 then
                st = 0
            end
            if (ost == 1 or ost == 2) and math.abs((d.AnimTargetOther or 180) - (d.AnimTargetClosedOther or 180)) < 1.0 then
                ost = 0
            end
        end
    end)
    return st, ost
end

-- Clean unlock of any building door (single, double, or sliding) — guarantees SE_Locked_C padlock removal + highlight restore!
local function cleanUnlockDoor(d, withFx)
    if not live(d) then return end
    pcall(function()
        if isSlidingDoor(d) then
            if withFx and live(d.BP_LockedComponent) then
                pcall(function() d.BP_LockedComponent:WorkLock(math.max(1, d.LockStrength or 1), false, nil, {}, {}, {}) end)
            end
            if live(d.BP_LockedComponent) then pcall(function() d.BP_LockedComponent:SetLockStrength(0) end) end
            d.LockStrength = 0
            if (d.CurrentState or 0) >= 3 then d.CurrentState = 0 end
            if live(d.LockMeshSM) then
                d.LockMeshSM:SetVisibility(false, false)
                d.LockMeshSM:SetCollisionEnabled(0)
            end
            if live(d.NS_shorted) then pcall(function() d.NS_shorted:Deactivate() end) end
            if live(d.Highlight) and (d.CurrentState or 0) == 0 then
                d.Highlight:SetActive(true, false)
            end
            return
        end

        if withFx then
            -- Patched BP_Door_Single::ForceUnlockDoor calls BP_LockedComponent:SetLockStrength(0) + UnlockOtherDoor()
            pcall(function() d:ForceUnlockDoor() end)
        end
        -- Belt-and-suspenders UI & lock cleanup (critical for silent snapshot unlock on join!)
        if live(d.BP_LockedComponent) then pcall(function() d.BP_LockedComponent:SetLockStrength(0) end) end
        d.LockStrength = 0
        if live(d.LockMeshSM) then
            d.LockMeshSM:SetVisibility(false, false)
            d.LockMeshSM:SetCollisionEnabled(0)
        end
        if live(d.Highlight) then d.Highlight:SetActive(true, false) end
        if isDoubleDoor(d) then
            pcall(function()
                if live(d.Highlight) then
                    local vis = d["Highlight Visuals Unlocked"]
                    local col = d["Highlight Collision Unlocked"]
                    if vis then d.Highlight.HighlightVisuals = vis end
                    if col then d.Highlight.HighlightCollision = col end
                end
                if live(d.Highlight_OtherDoor) then
                    local ovis = d["Highlight Visuals Unlocked Other Door"]
                    if ovis then d.Highlight_OtherDoor.HighlightVisuals = ovis end
                    d.Highlight_OtherDoor:SetActive(true, false)
                end
            end)
            if (d.OtherDoorCurrentState or 0) >= 3 then
                pcall(function() d:SetOtherDoorFromState(0) end)
            end
        end
        if (d.CurrentState or 0) >= 3 then
            pcall(function() d["Set Door from State"](d, 0) end)
        end
        -- Copy native localized ActionText onto Highlight_OtherDoor if it was cleared while locked
        if isDoubleDoor(d) and live(d.Highlight) and live(d.Highlight_OtherDoor) then
            pcall(function()
                if live(d.Highlight.ExtraData) and live(d.Highlight_OtherDoor.ExtraData) then
                    d.Highlight_OtherDoor.ExtraData.ActionText = d.Highlight.ExtraData.ActionText
                end
            end)
        end
    end)
end

-- Trigger native AnimTimeline / Timeline_0 in the EXACT swing direction (1 = +Y, 2 = -Y, 0 = closed) via .pak override!
local function triggerDoorLeaf(d, isOther, wantSt)
    if not live(d) then return false end
    local hl = isOther and d.Highlight_OtherDoor or d.Highlight
    if not live(hl) then return false end
    local ok = pcall(function()
        local prevMin = d.MinRandomAngle
        if wantSt == 1 then
            d.MinRandomAngle = FORCE_STATE1
        elseif wantSt == 2 then
            d.MinRandomAngle = FORCE_STATE2
        end
        hl:SetActive(true, false)
        hl:InteractPressed(nil)
        hl:InteractReleased(nil)
        d.MinRandomAngle = prevMin
    end)
    return ok
end

local function applyBldgDoor(d, wantSt, wantOst, silent)
    if not live(d) then return end
    local addr = d:GetAddress()
    if not silent and (swingHold[addr] or 0) > os.clock() then return end
    if silent and (swingHold[addr] or 0) > os.clock() then return end

    applyingBuilding = true
    pcall(function()
        local curSt, curOst = readDoorStates(d)
        local dbl = isDoubleDoor(d)
        local sliding = isSlidingDoor(d)

        -- 1. Unlock first if locally locked (3) and remote is unlocked (<3)
        local needUnlock = (curSt >= 3 and wantSt and wantSt < 3)
            or (dbl and curOst >= 3 and wantOst and wantOst >= 0 and wantOst < 3)
        if needUnlock then
            cleanUnlockDoor(d, not silent)
            curSt, curOst = readDoorStates(d)
        end

        -- 2. Main leaf (SM_DoorMesh)
        if wantSt and curSt ~= wantSt then
            if silent or wantSt >= 3 or sliding and wantSt == 0 then
                pcall(function()
                    d["Set Door from State"](d, wantSt)
                    if live(d.SC_AmbiencePortal) then
                        d.SC_AmbiencePortal.NormalizedPortalOpen = (wantSt == 1 or wantSt == 2) and 1.0 or 0.0
                    end
                    if sliding and (wantSt == 1 or wantSt == 2) and live(d.Highlight) then
                        d.Highlight:Deactivate()
                    end
                end)
            elseif (curSt == 0) ~= (wantSt == 0) then
                -- Smooth native AnimTimeline + Wwise sound in EXACT remote direction!
                if triggerDoorLeaf(d, false, wantSt) then
                    swingHold[addr] = os.clock() + 1.2
                else
                    pcall(function() d["Set Door from State"](d, wantSt) end)
                end
            else
                -- Open side 1 <-> Open side 2 direct switch
                pcall(function() d["Set Door from State"](d, wantSt) end)
            end
        end

        -- 3. Double-door second leaf (OtherDoor)
        if dbl and wantOst and wantOst >= 0 then
            curSt, curOst = readDoorStates(d)
            if curOst ~= wantOst then
                if silent or wantOst >= 3 then
                    pcall(function()
                        d:SetOtherDoorFromState(wantOst)
                        if live(d.SC_AmbiencePortal) and (wantOst == 1 or wantOst == 2) then
                            d.SC_AmbiencePortal.NormalizedPortalOpen = 1.0
                        end
                    end)
                elseif (curOst == 0) ~= (wantOst == 0) then
                    -- Smooth native Timeline_0 + Wwise sound in EXACT remote direction!
                    if triggerDoorLeaf(d, true, wantOst) then
                        swingHold[addr] = os.clock() + 1.2
                    else
                        pcall(function() d:SetOtherDoorFromState(wantOst) end)
                    end
                else
                    pcall(function() d:SetOtherDoorFromState(wantOst) end)
                end
            end
            -- Ensure Highlight_OtherDoor stays usable and has matching open/close ActionText when unlocked
            if wantOst < 3 and live(d.Highlight_OtherDoor) and (swingHold[addr] or 0) <= os.clock() then
                pcall(function()
                    d.Highlight_OtherDoor:SetActive(true, false)
                    if silent and wantSt and ((wantSt == 0) == (wantOst == 0))
                        and live(d.Highlight) and live(d.Highlight.ExtraData) and live(d.Highlight_OtherDoor.ExtraData) then
                        d.Highlight_OtherDoor.ExtraData.ActionText = d.Highlight.ExtraData.ActionText
                    end
                end)
            end
        end
    end)
    applyingBuilding = false
end

-- Legacy signature adapter for visual.lua (accepts wantSt, optional otherYaw or otherState)
function M.applyBuildingDoor(d, wantSt, wantOther)
    if not live(d) then return end
    local wantOst = -1
    if isDoubleDoor(d) and wantOther ~= nil and wantOther ~= "" then
        local n = tonumber(wantOther)
        if n then
            if n >= 0 and n <= 3 then
                wantOst = n
            else
                -- visual.lua passes yaw degrees; convert to enum state (0/1/2)
                local shut = 180.0
                pcall(function() shut = d.AnimTargetClosedOther or 180.0 end)
                local pAng, nAng = 90.0, 270.0
                pcall(function() pAng = d.MaxDoorAngleYPosOther or 90.0; nAng = d.MaxDoorAngleYNegOther or 270.0 end)
                if math.abs(wrap180(n - shut)) < 12 then
                    wantOst = 0
                elseif math.abs(wrap180(n - pAng)) <= math.abs(wrap180(n - nAng)) then
                    wantOst = 1
                else
                    wantOst = 2
                end
            end
        end
    end
    applyBldgDoor(d, wantSt, wantOst, true)
end

local function broadcastBldg(d, excludePC, silent)
    if common.netMode() ~= "listen" or #net.guests() == 0 or not live(d) then return end
    local key = bldgKeyOf(d)
    if not key then return end
    local st, ost = readDoorStates(d)
    local payload = string.format("%s|%d|%d|%d", key, st, ost, silent and 1 or 0)
    for _, g in ipairs(net.guests()) do
        if not excludePC or g:GetAddress() ~= excludePC:GetAddress() then
            pcall(net.toGuest, g, "g.door.b", payload)
        end
    end
end

-- Some streamed doors lose their OnLockOpened delegate after a
-- snapshot. Finish only after WorkLock has reported zero resistance.
function M.lockWorked(d)
    if applyingBuilding or not live(d) or readDoorStates(d)<3 then return end
    local key=bldgKeyOf(d)
    if not key then return end
    applyingBuilding=true
    cleanUnlockDoor(d,true)
    applyingBuilding=false
    if safety.guest() then net.toHost("g.door.bi",key.."|u|")
    else broadcastBldg(d,nil,false) end
end

-- Guest receives instant building door update from Host
net.on("g.door.b", function(_, data)
    if not safety.guest() then return end
    local key, stStr, ostStr, silStr = data:match("^([^|]+)|(%d+)|([%-]?%d+)|?(%d*)$")
    if not key then return end
    local d = findBldgDoor(key)
    if d then applyBldgDoor(d, tonumber(stStr), tonumber(ostStr), silStr == "1") end
end)

-- Host receives instant building door interaction from Guest (with Guest's EXACT chosen swing direction!)
net.on("g.door.bi", function(pc, data)
    if common.netMode() ~= "listen" then return end
    local key, leaf, tgtStr = data:match("^([^|]+)|([^|]+)|?(.*)$")
    if not (key and leaf) then return end
    local d = findBldgDoor(key)
    if not live(d) then return end
    local addr = d:GetAddress()
    local tgt = tonumber(tgtStr)
    -- A swing request never proves a successful unlock, even if the
    -- guest's locally generated door started in an unlocked state.
    if leaf~="u" then
        local st,other=readDoorStates(d)
        if (leaf~="1" and leaf~="2") or not tgt or tgt<0 or tgt>2 or tgt%1~=0
            or st>=3 or (leaf=="2" and (other<0 or other>=3)) then
            broadcastBldg(d,nil,true)
            return
        end
    end
    applyingBuilding = true
    if leaf == "u" then
        if readDoorStates(d)>=3 then cleanUnlockDoor(d, true) end
        swingHold[addr] = os.clock() + 1.2
    elseif leaf == "1" then
        local curSt = select(1, readDoorStates(d))
        if tgt and curSt ~= tgt then
            if (curSt == 0) ~= (tgt == 0) then
                triggerDoorLeaf(d, false, tgt)
            else
                pcall(function() d["Set Door from State"](d, tgt) end)
            end
        elseif not tgt then
            triggerDoorLeaf(d, false, nil)
        end
        swingHold[addr] = os.clock() + 1.2
    elseif leaf == "2" then
        local _, curOst = readDoorStates(d)
        if tgt and curOst ~= tgt then
            if (curOst == 0) ~= (tgt == 0) then
                triggerDoorLeaf(d, true, tgt)
            else
                pcall(function() d:SetOtherDoorFromState(tgt) end)
            end
        elseif not tgt then
            triggerDoorLeaf(d, true, nil)
        end
        swingHold[addr] = os.clock() + 1.2
    end
    applyingBuilding = false
    -- Broadcast authoritative resulting state to all OTHER guests
    local lease = common.lease(d)
    common.defer(60, function()
        local cur = common.resolve(lease)
        if live(cur) then broadcastBldg(cur, pc, false) end
    end)
end)

-- ====================================================================================================================
-- 1B. MAP-PLACED DOOR SNAPSHOTS (GARAGE + STORY LEVELS) & FACILITY / EXTERNAL LOCKS
-- ====================================================================================================================

local function buildMapSnap()
    local lines = {}
    for _, d in ipairs(collectMapDoors()) do
        if live(d) then
            local st, ost = readDoorStates(d)
            lines[#lines + 1] = string.format("D\t%s\t%d\t%d", fpath(d), st, ost)
        end
    end
    for _, fd in ipairs(FindAllOf("BP_Prop_FacilityDoor_C") or {}) do
        if live(fd) and not isTransient(fd) and fd:HasAnyFlags(RF_WasLoaded) then
            local op = false
            pcall(function() op = fd.DoorOpen and true or false end)
            lines[#lines + 1] = string.format("F\t%s\t%d", fpath(fd), op and 1 or 0)
        end
    end
    table.sort(lines)
    return table.concat(lines, "\n")
end

local function findFacilityDoor(key)
    for _, fd in ipairs(FindAllOf("BP_Prop_FacilityDoor_C") or {}) do
        if live(fd) and not isTransient(fd) and fpath(fd) == key then return fd end
    end
    return nil
end

local function applyFacilityDoor(fd, wantOpen, silent)
    if not live(fd) then return end
    local cur = false
    pcall(function() cur = fd.DoorOpen and true or false end)
    if cur == wantOpen then return end
    applyingBuilding = true
    pcall(function()
        if silent then
            fd.DoorOpen = wantOpen
            fd:UserConstructionScript()
            if live(fd.SC_AmbiencePortal) then fd.SC_AmbiencePortal.NormalizedPortalOpen = wantOpen and 1.0 or 0.0 end
        else
            fd["Activate Door"](fd, cur)
        end
    end)
    applyingBuilding = false
end

net.on("g.door.snap", function(_, data)
    if not safety.guest() then return end
    for line in data:gmatch("[^\n]+") do
        local kind = line:sub(1, 1)
        if kind == "D" then
            local key, stStr, ostStr = line:match("^D\t([^\t]+)\t(%d+)\t([%-]?%d+)$")
            if key then
                local d = findBldgDoor(key)
                if d then applyBldgDoor(d, tonumber(stStr), tonumber(ostStr), true) end
            end
        elseif kind=="L" then
            local key,value=line:match("^L	([^	]+)	(%d+)$")
            local d=key and findBldgDoor(key)
            if live(d) and readDoorStates(d)>=3 and live(d.BP_LockedComponent) and (swingHold[d:GetAddress()] or 0)<=os.clock() then
                local o={}
                d.BP_LockedComponent:GetLockStrength(o)
                if o.Strength~=tonumber(value) then d.BP_LockedComponent:SetLockStrength(tonumber(value)) end
            end
        elseif kind == "F" then
            local key, opStr = line:match("^F\t([^\t]+)\t(%d+)$")
            if key then
                local fd = findFacilityDoor(key)
                if fd then applyFacilityDoor(fd, opStr == "1", true) end
            end
        end
    end
end)

-- Instant facility door & external lock (Keypad / HandDryer) relay
net.on("g.door.ext", function(pc, data)
    if not safety.active() then return end
    local kind, key = data:match("^([^|]+)|(.+)$")
    if not (kind and key) then return end
    applyingBuilding = true
    if kind == "F" then
        local fd = findFacilityDoor(key)
        if fd then
            local cur = false
            pcall(function() cur = fd.DoorOpen and true or false end)
            pcall(function() fd["Activate Door"](fd, cur) end)
        end
    elseif kind == "HD" then
        for _, hd in ipairs(FindAllOf("BP_ExternalDoorLock_HandDryer_C") or {}) do
            if live(hd) and fpath(hd) == key then
                pcall(function() hd:DbgActEvt_Dryer_Interact_Execute() end)
                break
            end
        end
    elseif kind == "KP" then
        for _, kp in ipairs(FindAllOf("BP_ExternalDoorLock_Keypad_C") or {}) do
            if live(kp) and fpath(kp) == key then
                pcall(function()
                    if live(kp.DoorActor) then kp.DoorActor:ActivateTriggerable(kp, false) end
                    if live(kp.Highlight) then kp.Highlight:SetActive(false, false) end
                    if live(kp.matGreen) then kp.matGreen:SetScalarParameterValue(FName("Final Brightness Scale 1"), 5.0) end
                end)
                break
            end
        end
    end
    applyingBuilding = false
    if common.netMode() == "listen" then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.door.ext", data) end
        end
    end
end)

local function hookBldgClass(cls, ev, leaf)
    for _ = 1, 6 do
        if not (cls and cls:IsValid()) then return end
        local at = fpath(cls) .. ":" .. ev
        if hookedBldg[at] then return end
        local fn = StaticFindObject(at)
        if fn and fn:IsValid() then
            hookedBldg[at] = true
            pcall(RegisterHook, at, function(self)
                if not safety.active() or applyingBuilding then return end
                local d = self:get()
                if not live(d) then return end
                local lease = common.lease(d)
                if common.netMode() == "listen" then
                    common.defer(35, function()
                        local cur = common.resolve(lease)
                        if live(cur) then broadcastBldg(cur, nil, false) end
                    end)
                elseif safety.guest() then
                    local key = bldgKeyOf(d)
                    if not key then return end
                    swingHold[d:GetAddress()] = os.clock() + 1.6
                    if leaf == "u" then
                        common.defer(35,function()
                            local cur=common.resolve(lease)
                            if live(cur) and readDoorStates(cur)<3 then net.toHost("g.door.bi",key.."|u|") end
                        end)
                    else
                        -- Wait 35 ms so Blueprint's CalcPlayerDotProduct sets Guest's EXACT target state (0, 1, or 2)!
                        common.defer(35, function()
                            local cur = common.resolve(lease)
                            if not live(cur) then return end
                            local st, ost = readDoorStates(cur)
                            local tgt = (leaf == "2") and ost or st
                            -- Note: when closing, CurrentState stays 1/2 until AnimTimeline finishes, while IsClosing == true!
                            local closing = false
                            pcall(function() closing = cur.IsClosing and true or false end)
                            if st>=3 or tgt<0 or tgt>=3 then swingHold[cur:GetAddress()]=nil; return end
                            if closing then tgt = 0 end
                            net.toHost("g.door.bi", string.format("%s|%s|%d", key, leaf, tgt))
                        end)
                    end
                end
            end)
            return
        end
        cls = cls:GetSuperStruct()
    end
end

local function ensureBldgHooks()
    for _, cname in ipairs(DOOR_CLASSES) do
        local sample = FindFirstOf(cname)
        if live(sample) then
            local cls = sample:GetClass()
            hookBldgClass(cls, INTERACT_EV, "1")
            hookBldgClass(cls, UNLOCK_EV, "u")
            hookBldgClass(cls, "ForceUnlockDoor", "u")
        end
    end
    local dbl = FindFirstOf("BP_Door_Double_C")
    if live(dbl) then
        hookBldgClass(dbl:GetClass(), OTHER_EV, "2")
    end
    local fd = FindFirstOf("BP_Prop_FacilityDoor_C")
    if live(fd) then
        local at = fpath(fd:GetClass()) .. ":Activate Door"
        if not hookedBldg[at] and StaticFindObject(at):IsValid() then
            hookedBldg[at] = true
            pcall(RegisterHook, at, function(self)
                if not safety.active() or applyingBuilding then return end
                local a = self:get()
                if not live(a) or isTransient(a) then return end
                local payload = "F|" .. fpath(a)
                if common.netMode() == "listen" then net.toGuests("g.door.ext", payload) else net.toHost("g.door.ext", payload) end
            end)
        end
    end
    local hd = FindFirstOf("BP_ExternalDoorLock_HandDryer_C")
    if live(hd) then
        local at = fpath(hd:GetClass()) .. ":BndEvt__Highlight_K2Node_ComponentBoundEvent_3_OnHighlightInteract__DelegateSignature"
        if not hookedBldg[at] and StaticFindObject(at):IsValid() then
            hookedBldg[at] = true
            pcall(RegisterHook, at, function(self)
                if not safety.active() or applyingBuilding then return end
                local a = self:get()
                if not live(a) or isTransient(a) then return end
                local payload = "HD|" .. fpath(a)
                if common.netMode() == "listen" then net.toGuests("g.door.ext", payload) else net.toHost("g.door.ext", payload) end
            end)
        end
    end
    local kp = FindFirstOf("BP_ExternalDoorLock_Keypad_C")
    if live(kp) then
        local at = fpath(kp:GetClass()) .. ":Success__FinishedFunc"
        if not hookedBldg[at] and StaticFindObject(at):IsValid() then
            hookedBldg[at] = true
            pcall(RegisterHook, at, function(self)
                if not safety.active() or applyingBuilding then return end
                local a = self:get()
                if not live(a) or isTransient(a) then return end
                local payload = "KP|" .. fpath(a)
                if common.netMode() == "listen" then net.toGuests("g.door.ext", payload) else net.toHost("g.door.ext", payload) end
            end)
        end
    end
end

-- ====================================================================================================================
-- 2. CAR DOORS, HOOD & TRUNK (instant open/shut/kick + 20 Hz PhysX-friendly open hinge angle sync)
-- ====================================================================================================================

local CAR_DOOR_SLOTS = { "SLOT_FrontLeftDoor", "SLOT_FrontRightDoor", "SLOT_RearLeftDoor", "SLOT_RearRightDoor", "SLOT_Trunk" }
local carDoorApplying = false
local carDoorHold = {}
local carAngles = {}
local lastAngleSent = ""
local carDoorHooked = false

function M.setCarDoorApplying(v) carDoorApplying = v and true or false end

RegisterLoadMapPreHook(function()
    carDoorHold, carAngles, lastAngleSent = {}, {}, ""
end)

local function localOwnsCar()
    local mode = common.netMode()
    local cs = carSyncMod()
    if cs and cs.isGuestDriving then
        local gd = cs.isGuestDriving()
        if mode == "client" then return gd end
        if mode == "listen" then return not gd end
    end
    return mode == "listen"
end

local function partSlot(part)
    local ok, s = pcall(function() return part.RootComponent.AttachParent:GetFName():ToString() end)
    return ok and s or nil
end

local function localHingeYaw(car, part)
    local ok, yaw = pcall(function()
        local kml = StaticFindObject("/Script/Engine.Default__KismetMathLibrary")
        local ct = car:GetTransform()
        local mr = part.MainMesh:K2_GetComponentRotation()
        local lr = kml:InverseTransformRotation(ct, mr)
        return lr.Yaw
    end)
    return ok and type(yaw) == "number" and yaw or nil
end

net.on("g.door.c", function(_, data)
    if not safety.guest() then return end
    local slot, verb = data:match("^([^|]+)|(%a+)$")
    if not (slot and verb) then return end
    local cm = carMod()
    if (carDoorHold[slot] or 0) > os.clock() or (cm and cm.isDoorClosingLocally(slot)) then return end
    carAngles[slot] = nil
    local car = cm and cm.theCar and cm.theCar(false)
    local part = car and cm.doorsOf and cm.doorsOf(car)[slot]
    if not live(part) then return end
    carDoorApplying = true
    if cm then cm.localDoorAction = true end
    pcall(function()
        if verb == "open" then
            part:AttemptOpen()
        elseif verb == "shut" then
            part:AttemptShut()
        elseif verb == "kick" then
            part:ObjectKicked()
        end
    end)
    if cm then cm.localDoorAction = false end
    carDoorApplying = false
end)

net.on("g.door.ca", function(_, data)
    if not safety.active() or localOwnsCar() then return end
    carAngles = {} -- each packet describes all currently moving doors
    for slot, yawStr in data:gmatch("([^=;]+)=([%-%.%d]+)") do
        local y = tonumber(yawStr)
        if y then carAngles[slot] = {yaw=y, at=os.clock()} end
    end
end)

local function hookCarDoors()
    if carDoorHooked then return end
    local DOORBP = "/Game/Gameplay/Inventory/Items/Car/Doors/BP_CarPart_Door_Base.BP_CarPart_Door_Base_C:"
    local HOODBP = "/Game/Gameplay/Inventory/Items/Car/Panels/BP_Panel_Base.BP_Panel_Base_C:"
    local okAll = true
    for _, spec in ipairs({
        { path = DOORBP .. "AttemptOpen", verb = "open" },
        { path = DOORBP .. "AttemptShut", verb = "shut" },
        { path = DOORBP .. "ObjectKicked", verb = "kick" },
        { path = HOODBP .. "AttemptOpen", verb = "open", hoodOnly = true },
        { path = HOODBP .. "AttemptShut", verb = "shut", hoodOnly = true },
    }) do
        local ok = pcall(RegisterHook, spec.path, function(self)
            if not safety.active() or carDoorApplying then return end
            local part = self:get()
            if not live(part) then return end
            local cm = carMod()
            local isHost = common.netMode() == "listen"
            local car = cm and cm.theCar and cm.theCar(isHost)
            if not (live(car) and part:GetAttachParentActor():GetFullName() == car:GetFullName()) then return end
            local slot = partSlot(part)
            if not slot then return end
            if spec.hoodOnly and slot ~= "SLOT_Hood" then return end
            carAngles[slot] = nil
            carDoorHold[slot] = os.clock() + 0.8
            if isHost and #net.guests() > 0 then
                net.toGuests("g.door.c", slot .. "|" .. spec.verb)
            end
        end)
        okAll = okAll and ok
    end
    carDoorHooked = okAll
end

-- ====================================================================================================================
-- LOOPS (20 Hz open car door hinge bias + 1 Hz hook & map-door snapshot reconciliation)
-- ====================================================================================================================

LoopInGameThreadWithDelay(50, function()
    if not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    if mode == "listen" and #net.guests() == 0 then return end
    local cm = carMod()
    local car = cm and cm.theCar and cm.theCar(mode == "listen")
    if not live(car) or not cm.doorsOf then return end
    local doors = cm.doorsOf(car)
    if localOwnsCar() then
        local parts = {}
        for _, slot in ipairs(CAR_DOOR_SLOTS) do
            local d = doors[slot]
            if live(d) and live(d.MainMesh) and d.MainMesh:IsSimulatingPhysics(NONE) then
                local yaw = localHingeYaw(car, d)
                if yaw then parts[#parts + 1] = string.format("%s=%.1f", slot, yaw) end
            end
        end
        if #parts > 0 then
            local msg = table.concat(parts, ";")
            if msg ~= lastAngleSent then
                lastAngleSent = msg
                if mode == "listen" then net.toGuests("g.door.ca", msg) else net.toHost("g.door.ca", msg) end
            end
        else
            lastAngleSent = ""
        end
    else
        for slot, sample in pairs(carAngles) do
            local d, targetYaw = doors[slot], sample.yaw
            if os.clock() - sample.at > 0.25 or (carDoorHold[slot] or 0) > os.clock() or cm.isDoorClosingLocally(slot) then
                carAngles[slot] = nil
            elseif live(d) and live(d.MainMesh) and d.MainMesh:IsSimulatingPhysics(NONE) then
                local curYaw = localHingeYaw(car, d)
                if curYaw then
                    local err = wrap180(targetYaw - curYaw)
                    if math.abs(err) > 2.5 and math.abs(err) < 120 then
                        pcall(function()
                            local wZ = math.max(-180, math.min(180, err * 6.0))
                            local curW = d.MainMesh:GetPhysicsAngularVelocityInDegrees(NONE)
                            d.MainMesh:SetPhysicsAngularVelocityInDegrees(vec(curW.X * 0.5, curW.Y * 0.5, curW.Z * 0.4 + wZ * 0.6), false, NONE)
                        end)
                    end
                end
            else
                carAngles[slot] = nil
            end
        end
    end
end)

LoopInGameThreadWithDelay(1000, function()
    if not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    pcall(ensureBldgHooks)
    pcall(hookCarDoors)
    if mode == "listen" then
        local gc = #net.guests()
        if gc > 0 then
            if gc ~= lastGuestCount then
                lastGuestCount = gc
                lastSnapSent = ""
                snapBurstUntil = os.clock() + 5.0
            end
            local ok, snap = pcall(buildMapSnap)
            if ok and snap and snap ~= "" and (snap ~= lastSnapSent or os.clock() < snapBurstUntil) then
                lastSnapSent = snap
                net.toGuests("g.door.snap", snap)
            end
        else
            lastGuestCount = 0
        end
    end
end)

return M
