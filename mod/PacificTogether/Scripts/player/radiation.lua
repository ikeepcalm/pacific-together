-- Radiation Sync v3 (player/radiation.lua):
--   1. Zone & world radiation volumes (BP_VolCascade_Radiation_C):
--      * Uses deferred spawning (BeginDeferredActorSpawnFromClass -> set Radius/Falloff/MaxLocalRadiation/Shape ->
--        FinishSpawningActor -> UpdateInfluenceZone + UpdateDecal(false) + Update Point Light) so BP_HazardManager
--        registers the influence immediately AND the green radiation light uses the native FC_RadVFX_LightIntensity curve
--        (no blinding green wash on the car roof!).
--      * Loads BP_VolCascade_Radiation_C via LoadAsset when not yet resident (fixes RB_Garage completely!).
--   2. Held Anchor radiation (BOTH ways, 5 Hz / 200 ms):
--      * NEVER zeroes out the guest's OWN held BP_HandManifestation_Anchor_C's attached RadActor!
--      * Host streams its held anchor's RadActor at 5 Hz (g.rad.held) so walking near Guest immediately irradiates Guest.
--      * Guest streams its held anchor's RadActor at 5 Hz (g.rad.held) so Host (and other guests) immediately get
--        irradiated when Guest carries a hot anchor nearby!
-- Inert outside a session (Q7). Mutation norad switches the module off.
local UEHelpers = require("UEHelpers")
local common = require("common")
local net = require("net")
local safety = require("safety")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "norad" }
local CLS = "/Game/Systems/VolumeCascade/BP_VolCascade_Radiation.BP_VolCascade_Radiation_C"
local function valid(o) return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end

local radClsCache = nil
local function radClass()
    if valid(radClsCache) then return radClsCache end
    local c = StaticFindObject(CLS)
    if not valid(c) then pcall(LoadAsset, CLS); c = StaticFindObject(CLS) end
    if valid(c) then radClsCache = c; return c end
    return nil
end

local function isLocalHeldAnchorVol(o)
    local ok, par = pcall(function() return o:GetAttachParentActor() end)
    return ok and valid(par) and par:GetClass():GetFName():ToString() == "BP_HandManifestation_Anchor_C"
end

local mine = {}       -- addr -> true for world volumes spawned by g.rad.vols
local remoteHeld = {} -- pidStr -> BP_VolCascade_Radiation_C spawned for a remote player's carried anchor
RegisterLoadMapPreHook(function() mine, remoteHeld, radClsCache = {}, {}, nil end)

local function isRemoteHeldVol(o)
    local addr = o:GetAddress()
    for _, v in pairs(remoteHeld) do
        if valid(v) and v:GetAddress() == addr then return true end
    end
    return false
end

local function worldVolumes()
    local r = {}
    for _, o in ipairs(FindAllOf("BP_VolCascade_Radiation_C") or {}) do
        if valid(o) and (o["Max Local Radiation"] or 0) > 0
            and not isLocalHeldAnchorVol(o) and not isRemoteHeldVol(o) then
            r[#r + 1] = o
        end
    end
    return r
end

local function localHeldAnchorVol()
    for _, a in ipairs(FindAllOf("BP_HandManifestation_Anchor_C") or {}) do
        if valid(a) and not a:GetFullName():find("/Engine/Transient", 1, true) then
            local ok, r = pcall(function() return a.RadActor end)
            if ok and valid(r) and (r["Max Local Radiation"] or 0) > 0 then return r end
        end
    end
    return nil
end

local function spawnDeferred(cls, world, x, y, z, yaw, radius, falloff, maxRad, shape, bx, by, bz, fx, fy, fz, isAnchor)
    local gs = UEHelpers.GetGameplayStatics()
    if not (valid(cls) and valid(world) and valid(gs)) then return nil end
    local xf = {
        Rotation = { X = 0, Y = 0, Z = math.sin(math.rad(yaw or 0) * 0.5), W = math.cos(math.rad(yaw or 0) * 0.5) },
        Translation = { X = x, Y = y, Z = z },
        Scale3D = { X = 1, Y = 1, Z = 1 },
    }
    local a = nil
    local ok = pcall(function()
        a = gs:BeginDeferredActorSpawnFromClass(world, cls, xf, 1, nil)
        if not valid(a) then return end
        a.Radius = radius or 350.0
        a["Falloff Size"] = falloff or 50.0
        a["Max Local Radiation"] = maxRad or 0.25
        a.Shape = shape or 0
        if bx then a.BoxShapeSize = { X = bx, Y = by, Z = bz } end
        if fx then a.BoxShapeFalloff = { X = fx, Y = fy, Z = fz } end
        gs:FinishSpawningActor(a, xf)
    end)
    if not (ok and valid(a)) then
        -- Fallback to standard SpawnActor if deferred spawn unavailable
        a = world:SpawnActor(cls, { X = x, Y = y, Z = z }, { Pitch = 0, Yaw = yaw or 0, Roll = 0 })
        if not valid(a) then return nil end
        a.Radius = radius or 350.0
        a["Falloff Size"] = falloff or 50.0
        a["Max Local Radiation"] = maxRad or 0.25
        a.Shape = shape or 0
        if bx then a.BoxShapeSize = { X = bx, Y = by, Z = bz } end
        if fx then a.BoxShapeFalloff = { X = fx, Y = fy, Z = fz } end
    end
    pcall(function() a:UpdateInfluenceZone(a.Influence_LocalRadiation) end)
    pcall(function() a:UpdateDecal(false) end)
    pcall(function() a["Update Point Light"](a) end)
    if isAnchor then
        pcall(function() a["Remove Spawned Scan Colliders"](a) end)
        -- Carried anchors use their own warm/red/purple PointLight (BP_HandManifestation_Anchor); keep rad point light off!
        pcall(function()
            if valid(a.PointLight) then a.PointLight:SetIntensity(0.0); a.PointLight:SetVisibility(false, false) end
        end)
    end
    return a
end

-- ---------------------------------------------------------------- 1) World / Zone radiation volumes (Host -> Guests)

local function describeWorld()
    local list = {}
    for _, o in ipairs(worldVolumes()) do
        local l, rot, b, f = o:K2_GetActorLocation(), o:K2_GetActorRotation(), o.BoxShapeSize, o.BoxShapeFalloff
        list[#list + 1] = string.format("%.0f %.0f %.0f %.1f %.1f %.1f %.4f %d %.1f %.1f %.1f %.1f %.1f %.1f", l.X, l.Y, l.Z, rot.Yaw,
            o.Radius, o["Falloff Size"], o["Max Local Radiation"], o.Shape, b.X, b.Y, b.Z, f.X, f.Y, f.Z)
    end
    return table.concat(list, ";")
end

net.on("g.rad.vols", function(_, data)
    if not (M.enabled and safety.guest()) then return end
    local cls, hm = radClass(), FindFirstOf("BP_HazardManager_C")
    if not (valid(cls) and valid(hm)) then return end
    local have, matched, missing = worldVolumes(), {}, {}
    local locs = {}
    for i, o in ipairs(have) do locs[i] = o:K2_GetActorLocation() end
    for entry in (data or ""):gmatch("[^;]+") do
        local n = {}
        for v in entry:gmatch("%S+") do n[#n + 1] = tonumber(v) end
        if #n >= 14 then
            local known = false
            for i, l in ipairs(locs) do
                if math.abs(l.X - n[1]) < 100 and math.abs(l.Y - n[2]) < 100 and math.abs(l.Z - n[3]) < 100 then
                    known = true; matched[i] = true
                    -- Keep intensity/radius in sync if host volume changed (e.g. RadiatedZone_SpawnEvent growing!)
                    local o = have[i]
                    if math.abs((o.Radius or 0) - n[5]) > 20 or math.abs((o["Max Local Radiation"] or 0) - n[7]) > 0.01 then
                        pcall(function()
                            o.Radius, o["Falloff Size"], o["Max Local Radiation"] = n[5], n[6], n[7]
                            o:UpdateInfluenceZone(o.Influence_LocalRadiation)
                            o:UpdateDecal(false)
                            o["Update Point Light"](o)
                        end)
                    end
                    break
                end
            end
            if not known then missing[#missing + 1] = n end
        end
    end
    for _, n in ipairs(missing) do
        local moved = false
        for i, o in ipairs(have) do
            if not matched[i] and mine[o:GetAddress()] and math.abs((o.Radius or 0) - n[5]) < 15 and math.abs((o["Max Local Radiation"] or 0) - n[7]) < 0.01 then
                matched[i], moved = true, pcall(function()
                    o:K2_SetActorLocation({ X = n[1], Y = n[2], Z = n[3] }, false, {}, true)
                    o:UpdateInfluenceZone(o.Influence_LocalRadiation)
                    o["Update Point Light"](o)
                end)
                break
            end
        end
        if not moved then
            local a = spawnDeferred(cls, hm:GetWorld(), n[1], n[2], n[3], n[4], n[5], n[6], n[7], n[8], n[9], n[10], n[11], n[12], n[13], n[14], false)
            if valid(a) then
                mine[a:GetAddress()] = true
                log("PT|radiation guest volume at %.0f %.0f %.0f r=%.0f max=%.2f", n[1], n[2], n[3], n[5], n[7])
            end
        end
    end
    for i, o in ipairs(have) do
        if not matched[i] then
            local l = locs[i]
            if mine[o:GetAddress()] then
                mine[o:GetAddress()] = nil
                pcall(function() o["Max Local Radiation"] = 0; o:UpdateInfluenceZone(o.Influence_LocalRadiation); o:K2_DestroyActor() end)
            else
                pcall(function() o["Max Local Radiation"] = 0; o:UpdateInfluenceZone(o.Influence_LocalRadiation) end)
            end
            log("PT|radiation guest volume off at %.0f %.0f %.0f (not on the host)", l.X, l.Y, l.Z)
        end
    end
end)

-- ---------------------------------------------------------------- 2) Held Anchor radiation (5 Hz, BOTH ways Host <-> Guest!)

local function destroyRemoteHeld(pid)
    local a = remoteHeld[pid]
    remoteHeld[pid] = nil
    if valid(a) then
        pcall(function() a["Max Local Radiation"] = 0; a:UpdateInfluenceZone(a.Influence_LocalRadiation); a:K2_DestroyActor() end)
    end
end

local function applyRemoteHeld(pid, data)
    if data == "off" then destroyRemoteHeld(pid); return end
    local x, y, z, rad, fall, maxr = data:match("^([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)$")
    x, y, z, rad, fall, maxr = tonumber(x), tonumber(y), tonumber(z), tonumber(rad), tonumber(fall), tonumber(maxr)
    if not (x and y and z and rad and maxr) then return end
    local a = remoteHeld[pid]
    if valid(a) then
        pcall(function()
            a:K2_SetActorLocation({ X = x, Y = y, Z = z }, false, {}, true)
            if math.abs((a.Radius or 0) - rad) > 1 or math.abs((a["Max Local Radiation"] or 0) - maxr) > 0.005 then
                a.Radius, a["Falloff Size"], a["Max Local Radiation"] = rad, fall or 50, maxr
            end
            a:UpdateInfluenceZone(a.Influence_LocalRadiation)
        end)
        return
    end
    local cls, w = radClass(), UEHelpers.GetWorld()
    if not (valid(cls) and valid(w)) then return end
    local created = spawnDeferred(cls, w, x, y, z, 0, rad, fall or 50, maxr, 0, 0, 0, 0, 0, 0, 0, true)
    if valid(created) then
        remoteHeld[pid] = created
        log("PT|radiation remote held anchor vol pid=%s at %.0f %.0f %.0f r=%.0f max=%.2f", pid, x, y, z, rad, maxr)
    end
end

net.on("g.rad.held", function(pc, data)
    if not (M.enabled and safety.active()) then return end
    local pid, body = data:match("^([^:]+):(.*)$")
    if not pid then pid, body = "host", data end
    if common.netMode() == "listen" then
        -- Guest sent its held anchor radiation -> apply on Host AND relay to other guests!
        local gpid = pc and tostring(pc:GetAddress()) or "guest"
        pcall(applyRemoteHeld, gpid, body)
        local relay = gpid .. ":" .. body
        for _, g in ipairs(net.guests()) do
            if not pc or g:GetAddress() ~= pc:GetAddress() then pcall(net.toGuest, g, "g.rad.held", relay) end
        end
    elseif safety.guest() then
        pcall(applyRemoteHeld, pid, body)
    end
end)

local lastSent, sentAt = nil, -99
local lastHeldSent, heldSentAt = nil, -99
local radDiagAt = -99
RegisterLoadMapPostHook(function() lastSent, lastHeldSent, radDiagAt = nil, nil, -99 end)

-- Fix UE4 NM_Client APlayerCameraManager ActorLocation lag:
-- UMG_PlayerStatus_Bar:BuildRadiationDangerAmount samples radiation at GetPlayerCameraManager(0):K2_GetActorLocation()
-- (NOT GetCameraLocation()!), which stays stuck at spawn/origin on clients -> Guest HUD always showed 0.0 even while
-- holding a live 2.5 K Stable Anchor! Syncing ActorLocation to GetCameraLocation() fixes Guest radiation HUD natively!
LoopInGameThreadWithDelay(100, function()
    if not (M.enabled and safety.guest()) then return end
    pcall(function()
        local pc = UEHelpers.GetPlayerController()
        local pcm = valid(pc) and pc.PlayerCameraManager
        if not valid(pcm) then return end
        local pov = pcm:GetCameraLocation()
        local cur = pcm:K2_GetActorLocation()
        if pov and cur then
            local dx, dy, dz = pov.X - cur.X, pov.Y - cur.Y, pov.Z - cur.Z
            if dx * dx + dy * dy + dz * dz > 25.0 then
                pcm:K2_SetActorLocation(pov, false, {}, true)
            end
        end
    end)
end)

-- 5 Hz held-anchor radiation stream (0 B/s when nobody is holding an anchor!)
LoopInGameThreadWithDelay(200, function()
    if not (M.enabled and safety.active()) then return end
    local isGuest = safety.guest()
    if not isGuest and #net.guests() == 0 then return end
    local ok, err = pcall(function()
        local v = localHeldAnchorVol()
        local msg
        if v then
            pcall(function() v:UpdateInfluenceZone(v.Influence_LocalRadiation) end)
            if isGuest and os.clock() - radDiagAt > 15 then
                radDiagAt = os.clock()
                pcall(function()
                    local pc = UEHelpers.GetPlayerController()
                    local pcm = valid(pc) and pc.PlayerCameraManager
                    local hm = FindFirstOf("BP_HazardManager_C")
                    local camLoc = valid(pcm) and pcm:K2_GetActorLocation()
                    local o1, o2 = {}, {}
                    if valid(hm) and camLoc then hm["Determine Ambient Radiation at Location"](hm, camLoc, o1, o2) end
                    log("PT|radiation guest held diag max=%.2f r=%.0f hudRad=%.3f safe=%.2f",
                        v["Max Local Radiation"] or 0, v.Radius or 0, o1.NormalizedRadiation or -1, o2["Rad Safe"] or -1)
                end)
            end
            local l = v:K2_GetActorLocation()
            msg = string.format("%.0f|%.0f|%.0f|%.0f|%.0f|%.3f",
                l.X, l.Y, l.Z, v.Radius or 350, v["Falloff Size"] or 50, v["Max Local Radiation"] or 0.25)
        else
            msg = "off"
        end
        local now = os.clock()
        if msg ~= lastHeldSent or (msg ~= "off" and now - heldSentAt > 1.5) then
            lastHeldSent, heldSentAt = msg, now
            if isGuest then
                net.toHost("g.rad.held", "g:" .. msg)
            else
                net.toGuests("g.rad.held", "host:" .. msg)
            end
        end
    end)
    if not ok then log("PT|error radiation held %s", tostring(err)) end
end)

-- 1 Hz world/zone radiation volume sync (Host -> Guests)
LoopInGameThreadWithDelay(1000, function()
    if not (M.enabled and safety.active() and not safety.guest()) or #net.guests() == 0 then return end
    local ok, err = pcall(function()
        local d = describeWorld()
        if d ~= lastSent or os.clock() - sentAt > 6 then
            lastSent, sentAt = d, os.clock()
            net.toGuests("g.rad.vols", d)
        end
    end)
    if not ok then log("PT|error radiation %s", tostring(err)) end
end)

return M
