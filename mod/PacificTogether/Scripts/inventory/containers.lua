-- Containers, Trunks & Universal Locks v3 (containers.lua):
--   1. Universal BP_LockedComponent progress & unlock sync (g.lock.work / g.lock.open):
--      * Multi-hit lock damage (WorkLock -> shared remaining LockStrength + sparks at LockPointSC + metallic SFX)
--      * Clean unlock (SetLockStrength(0) + OnUnlocked(false) + LockMeshSM hidden -> ZERO stuck yellow padlock UI!)
--   2. Native BP_Lootable_Base open/empty visuals, VFX & initial map snapshot (g.cont.open / g.cont.snap):
--      * Calls SwitchToOpenedVisuals(), UpdateInteractionOpened(), VFX_dustBurst(), and UpdateVisualsForEmpty()
--      * Reconciles all already-opened/empty map-placed containers on guest join.
local common = require("common")
local safety = require("safety")
local net = require("net")

local M = { enabled = os.getenv("PT_MUTATE") ~= "nocontainers" }
if not M.enabled then return M end

local RF_WasLoaded = 0x00080000
local function live(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function fpath(o) return (o:GetFullName():gsub("^%S+ ", "")) end
local function isTransient(o) return fpath(o):find("/Engine/Transient", 1, true) ~= nil end
local function visualMod() return package.loaded.visual end

local applying = false
local hooked = {}
local openedSent = {}
local pendingWork = {}
local lastContSnap, lastGuestCount, snapBurstUntil = "", 0, 0
local sparkSysCache = nil

RegisterLoadMapPreHook(function()
    openedSent = {}
    pendingWork = {}
    lastContSnap, lastGuestCount, snapBurstUntil = "", 0, 0
end)
RegisterLoadMapPostHook(function()
    lastContSnap = ""
    snapBurstUntil = os.clock() + 5.0
end)

local function spawnLockSpark(a)
    pcall(function()
        local loc
        if live(a.LockPointParent) then
            loc = a.LockPointParent:K2_GetComponentLocation()
        elseif live(a.LockMeshSM) then
            loc = a.LockMeshSM:K2_GetComponentLocation()
        else
            loc = a:K2_GetActorLocation()
        end
        if not live(sparkSysCache) then
            local p = "/Game/VFX/Items/Tools/Unlocker/NS_Unlocker_Impact_Sparks.NS_Unlocker_Impact_Sparks"
            sparkSysCache = StaticFindObject(p)
            if not live(sparkSysCache) then pcall(LoadAsset, p); sparkSysCache = StaticFindObject(p) end
        end
        local nfl = StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary")
        if live(nfl) and live(sparkSysCache) and loc then
            nfl:SpawnSystemAtLocation(a, sparkSysCache, loc, { Pitch = 0, Yaw = 0, Roll = 0 }, { X = 1, Y = 1, Z = 1 }, true, true, 0, true)
        end
    end)
end

local function actorKey(a)
    if not live(a) then return nil end
    -- Trunk lids and truck doors are separate template actors; several
    -- can share one vehicle origin. Prefer loot's replicated part ID.
    local loot=package.loaded.loot
    local id=loot and loot.idOf and loot.idOf(a)
    if id then return "R|"..id end
    local v = visualMod()
    if v and v.copyKey then
        local ck = v.copyKey(a)
        if ck then return "V|" .. ck end
    end
    if not isTransient(a) and a:HasAnyFlags(RF_WasLoaded) then
        return "M|" .. fpath(a)
    end
    local ok, loc = pcall(function() return a:K2_GetActorLocation() end)
    if ok and loc then
        return string.format("P|%.0f,%.0f,%.0f|%s", loc.X, loc.Y, loc.Z, a:GetClass():GetFName():ToString())
    end
    return nil
end

local function findActorByKey(key, classHint)
    if not key or key == "" then return nil end
    local kind, rest = key:match("^([VMPR])|(.+)$")
    if not kind then return nil end
    if kind=="R" then
        local loot=package.loaded.loot
        if loot and loot.actorOf then return loot.actorOf(rest) end
        return nil
    end
    if kind == "V" then
        local v = visualMod()
        if common.netMode() == "client" and v and v.findCopy then
            local c = v.findCopy(rest)
            if live(c) then return c end
        end
        for _, a in ipairs(FindAllOf(classHint or "BP_Lootable_Base_C") or {}) do
            if live(a) and v and v.copyKey and v.copyKey(a) == rest then return a end
        end
        return nil
    elseif kind == "M" then
        for _, a in ipairs(FindAllOf(classHint or "BP_Lootable_Base_C") or {}) do
            if live(a) and not isTransient(a) and fpath(a) == rest then return a end
        end
        return nil
    elseif kind == "P" then
        local x, y, z, cls = rest:match("^(%-?%d+),(%-?%d+),(%-?%d+)|(.+)$")
        if not x then return nil end
        x, y, z = tonumber(x), tonumber(y), tonumber(z)
        local best, bestD2 = nil, 180 * 180
        for _, a in ipairs(FindAllOf(cls) or {}) do
            if live(a) and not isTransient(a) then
                local ok, loc = pcall(function() return a:K2_GetActorLocation() end)
                if ok and loc then
                    local d2 = (loc.X - x)^2 + (loc.Y - y)^2 + (loc.Z - z)^2
                    if d2 < bestD2 then best, bestD2 = a, d2 end
                end
            end
        end
        return best
    end
    return nil
end

local function getLockedComp(a)
    if not live(a) then return nil end
    if live(a.BP_LockedComponent) then return a.BP_LockedComponent end
    local cls = StaticFindObject("/Game/Gameplay/Inventory/GenericItemProperties/Components/BP_LockedComponent.BP_LockedComponent_C")
    if live(cls) then
        local comps = a:K2_GetComponentsByClass(cls)
        if comps and comps[1] then return comps[1]:get() end
    end
    return nil
end

-- ====================================================================================================================
-- 1. UNIVERSAL BP_LockedComponent PROGRESS & UNLOCK SYNC
-- ====================================================================================================================

local function applyLockState(a, remStrength)
    if not live(a) then return end
    applying = true
    pcall(function()
        local lc = getLockedComp(a)
        if live(lc) then
            local cur = {}
            pcall(function() lc:GetLockStrength(cur) end)
            local curS = tonumber(cur.Strength)
            if not curS or curS<=remStrength then return end
            if remStrength <= 0 then
                if curS > 0 then
                    pcall(function() lc:SetLockStrength(0) end)
                    pcall(function() lc:OnUnlocked(false) end)
                end
                if live(a.LockMeshSM) then
                    a.LockMeshSM:SetVisibility(false, false)
                    a.LockMeshSM:SetCollisionEnabled(0)
                end
                spawnLockSpark(a)
            elseif curS > remStrength then
                pcall(function() lc:SetLockStrength(remStrength) end)
                spawnLockSpark(a)
            end
        end
    end)
    applying = false
end

net.on("g.lock.work", function(pc, data)
    if not safety.active() then return end
    local remStr, cls, key = data:match("^(%d+);([^;]+);(.+)$")
    if not (remStr and cls and key) then return end
    local a = findActorByKey(key, cls)
    if not live(a) or a:GetClass():GetFName():ToString()~=cls then return end
    if cls:find("BP_Door_",1,true) and tonumber(remStr)==0 then return end
    applyLockState(a,tonumber(remStr))
    if common.netMode() == "listen" then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.lock.work", data) end
        end
    end
end)

-- ====================================================================================================================
-- 2. BP_Lootable_Base OPEN / EMPTY VISUALS & INITIAL SNAPSHOT
-- ====================================================================================================================

local function applyLootableOpen(a, isEmpty, silent)
    if not live(a) then return end
    applying = true
    pcall(function()
        if not a.DataBlock_WasOpened then
            a:SwitchToOpenedVisuals()
            a:UpdateInteractionOpened()
            if not silent then pcall(function() a:VFX_dustBurst() end) end
        end
        if isEmpty and not a.Empty then
            a.Empty = true
            a:UpdateVisualsForEmpty()
        end
    end)
    applying = false
end

net.on("g.cont.open", function(pc, data)
    if not safety.active() then return end
    local empStr, silStr, key = data:match("^([01])|([01])|(.+)$")
    if not key then return end
    local a = findActorByKey(key, "BP_Lootable_Base_C")
    if common.netMode()=="listen" then
        if not live(a) then return end
        local lc=getLockedComp(a)
        if live(lc) then
            local o={}
            lc:GetLockStrength(o)
            if (tonumber(o.Strength) or 1)>0 then return end
        end
    end
    if a then applyLootableOpen(a, empStr == "1", silStr == "1") end
    if common.netMode() == "listen" then
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.cont.open", data) end
        end
    end
end)

net.on("g.cont.snap", function(_, data)
    if not safety.guest() then return end
    for line in data:gmatch("[^\n]+") do
        local empStr, key = line:match("^([01])\t(.+)$")
        if key then
            local a = findActorByKey(key, "BP_Lootable_Base_C")
            if a then applyLootableOpen(a, empStr == "1", true) end
        end
    end
end)

local function buildMapContainerSnap()
    local lines = {}
    for _, a in ipairs(FindAllOf("BP_Lootable_Base_C") or {}) do
        if live(a) and not isTransient(a) and a:HasAnyFlags(RF_WasLoaded) then
            local opened, empty = false, false
            pcall(function()
                opened = a.DataBlock_WasOpened and true or false
                empty = a.Empty and true or false
            end)
            if opened or empty then
                lines[#lines + 1] = string.format("%d\tM|%s", empty and 1 or 0, fpath(a))
            end
        end
    end
    table.sort(lines)
    return table.concat(lines, "\n")
end

local function broadcastLootable(a)
    if not safety.active() or applying or not live(a) or isTransient(a) then return end
    local key = actorKey(a)
    if not key then return end
    local isEmpty = false
    pcall(function() isEmpty = a.Empty and true or false end)
    local tag = isEmpty and "empty" or "open"
    local addr = a:GetAddress()
    if openedSent[addr] == tag then return end
    openedSent[addr] = tag
    local payload = string.format("%d|0|%s", isEmpty and 1 or 0, key)
    if common.netMode() == "listen" then
        if #net.guests() > 0 then net.toGuests("g.cont.open", payload) end
    elseif safety.guest() then
        net.toHost("g.cont.open", payload)
    end
end

local function ensureHooks()
    -- Tool impacts and direct electronic unlocks can both run on the
    -- same frame. Read one final strength from the live component.
    local function worked(self)
        if not safety.active() or applying then return end
        local lc = self:get()
        if not live(lc) then return end
        local owner = lc:GetOwner()
        if not live(owner) then return end
        if isTransient(owner) and not (package.loaded.loot and package.loaded.loot.idOf(owner)) then return end
        local cls = owner:GetClass():GetFName():ToString()
        local building=cls:find("BP_Door_",1,true)
        local lease = common.lease(owner)
        if not lease or pendingWork[lease.key] then return end
        pendingWork[lease.key]=true
        common.defer(40, function()
            pendingWork[lease.key]=nil
            local curOwner = common.resolve(lease)
            if not live(curOwner) then return end
            local c = getLockedComp(curOwner)
            if not live(c) then return end
            local o={}
            if not pcall(function() c:GetLockStrength(o) end) then return end
            local rem=tonumber(o.Strength)
            -- Door completion is sent by OnLockOpened. Never infer
            -- completion from a missing component or failed read.
            if not rem or rem<0 then return end
            if building and rem==0 then
                local doors=package.loaded.doors
                if doors and doors.lockWorked then doors.lockWorked(curOwner) end
                return
            end
            local key = actorKey(curOwner)
            if not key then return end
            local payload = string.format("%d;%s;%s", rem, cls, key)
            if common.netMode() == "listen" then
                if #net.guests() > 0 then net.toGuests("g.lock.work", payload) end
            elseif safety.guest() then
                net.toHost("g.lock.work", payload)
            end
        end)
    end
    for _,name in ipairs({"WorkLock","OnUnlocked"}) do
        local fn="/Game/Gameplay/Inventory/GenericItemProperties/Components/BP_LockedComponent.BP_LockedComponent_C:"..name
        if not hooked[fn] and live(StaticFindObject(fn)) then
            hooked[fn]=pcall(RegisterHook,fn,worked)
        end
    end

    local openFn = "/Game/Gameplay/Resources/ItemContainers/BP_Lootable_Base.BP_Lootable_Base_C:SwitchToOpenedVisuals"
    if not hooked[openFn] and StaticFindObject(openFn):IsValid() then
        hooked[openFn] = true
        pcall(RegisterHook, openFn, function(self)
            if not safety.active() or applying then return end
            local a = self:get()
            if live(a) then broadcastLootable(a) end
        end)
    end

    local empFn = "/Game/Gameplay/Resources/ItemContainers/BP_Lootable_Base.BP_Lootable_Base_C:UpdateVisualsForEmpty"
    if not hooked[empFn] and StaticFindObject(empFn):IsValid() then
        hooked[empFn] = true
        pcall(RegisterHook, empFn, function(self)
            if not safety.active() or applying then return end
            local a = self:get()
            if live(a) and a.Empty then broadcastLootable(a) end
        end)
    end
end

LoopInGameThreadWithDelay(1500, function()
    if not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    pcall(ensureHooks)
    if mode == "listen" then
        local gc = #net.guests()
        if gc > 0 then
            if gc ~= lastGuestCount then
                lastGuestCount, lastContSnap, snapBurstUntil = gc, "", os.clock() + 5.0
            end
            local ok, snap = pcall(buildMapContainerSnap)
            if ok and snap and snap ~= "" and (snap ~= lastContSnap or os.clock() < snapBurstUntil) then
                lastContSnap = snap
                net.toGuests("g.cont.snap", snap)
            end
        else
            lastGuestCount = 0
        end
    end
end)

return M
