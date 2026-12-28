-- Anomalies Sync v3: native frame-0 replication + Blueprint spawn/animation/VFX/SFX event mirroring.
-- Solves three root gaps from v1/v2:
--   1) 0 ms replication: hooks BP_Base_Hazard:ReceiveBeginPlay AND non-BaseHazard anomaly classes
--      (RadiatedZone_SpawnEvent, ConductiveLink, Spore_Tendril, MalfunctionVolume, AnchorPull_IASpawn,
--      LargeGeyser_GlowFeedback, landmine_Light, LootCreature) so dynamic spawns never wait 1000 ms for
--      world.lua's 1 Hz sweep and never miss their spawn animation.
--   2) Native visual/audio/timeline event mirroring ("g.anom.ev"): when the host's anomaly spawns, rises,
--      erupts, charges, detonates, retracts, or collapses (including Q00 prologue BP_OlympicOpening_Dangerspot
--      and RadiatedZone_SpawnEvent), the guest replays the exact native Blueprint VFX/SFX/Timeline event on its
--      matching copy (with a 1.5 s retry queue if the actor arrives a frame after the RPC).
--   3) Instant anomvis discovery: notifies anomvis.lua whenever a new anomaly spawns on host (0 s vs 2 s).
-- Inert outside a session (Q7). Mutation noanomv3 switches this module off.
local UEHelpers = require("UEHelpers")
local common = require("common")
local net = require("net")
local safety = require("safety")
local log = common.log

local M = { enabled = os.getenv("PT_MUTATE") ~= "noanomv3", sent = 0, applied = 0 }
local NEAR = 18000 -- uu from any guest
local function live(o)
    return o ~= nil and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill)
        and not o:GetFullName():find("/Engine/Transient", 1, true)
        and not o:GetFullName():find("Default__", 1, true)
end
local function try(what, fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then log("PT|error anomv3 %s %s", what, tostring(err)) end
end
local function shortCls(o) return o:GetClass():GetFName():ToString() end

local function guestSpots()
    local pts = {}
    for _, pc in ipairs(net.guests()) do
        if pc:IsValid() and pc.Pawn:IsValid() then pts[#pts + 1] = pc.Pawn:K2_GetActorLocation() end
    end
    return pts
end
local function nearGuest(loc, pts)
    for _, p in ipairs(pts) do
        if (loc.X - p.X) ^ 2 + (loc.Y - p.Y) ^ 2 < NEAR ^ 2 then return true end
    end
    return false
end

-- ---------------------------------------------------------------- 1) Frame-0 replication on Host

local WI = StaticFindObject("/Game/Gameplay/Hazards/BaseHazard/BP_Base_Hazard_WorldItem.BP_Base_Hazard_WorldItem_C")
local BEGIN_PLAY_CLASSES = {
    "/Game/Gameplay/Hazards/BaseHazard/BP_Base_Hazard.BP_Base_Hazard_C",
    "/Game/Gameplay/Hazards/Radiation/RadiatedZone/Base/BP_Hazard_RadiatedZone_SpawnEvent.BP_Hazard_RadiatedZone_SpawnEvent_C",
    "/Game/Gameplay/Hazards/HazardProperties/Conductive/BP_Hazard_ConductiveLink.BP_Hazard_ConductiveLink_C",
    "/Game/Gameplay/Hazards/Spore/BP_Hazard_Spore_Tendril.BP_Hazard_Spore_Tendril_C",
    "/Game/Gameplay/Hazards/Geyser_Large/BP_Hazard_LargeGeyser_GlowFeedback.BP_Hazard_LargeGeyser_GlowFeedback_C",
    "/Game/Gameplay/Hazards/HazardSpawner/BP_AnchorPull_IASpawn_Base.BP_AnchorPull_IASpawn_Base_C",
    "/Game/Gameplay/Hazards/Landmine/BP_landmine_Light.BP_landmine_Light_C",
    "/Game/Gameplay/Hazards/MalfunctionVolume/BP_Hazard_MalfunctionVolume.BP_Hazard_MalfunctionVolume_C",
    "/Game/Gameplay/Boons/ChubbyBunny/BP_Boon_LootCreature.BP_Boon_LootCreature_C",
}

local bpHooked = {}
local evHooked = {}
local evReplaying = false
local evDedup = {} -- host: addr..evId -> os.clock()
local pendingEv = {} -- guest: { cls, name, x, y, z, yaw, evId, extra, expires }
RegisterLoadMapPreHook(function() evDedup, pendingEv = {}, {} end)

local function sendEv(o, evId, extra)
    if not (M.enabled and safety.active() and not safety.guest()) or #net.guests() == 0 then return end
    if not live(o) then return end
    local now = os.clock()
    local dkey = o:GetAddress() .. ":" .. evId
    if now - (evDedup[dkey] or -99) < 0.15 then return end
    evDedup[dkey] = now
    local pts = guestSpots()
    if #pts == 0 then return end
    local l = o:K2_GetActorLocation()
    if not nearGuest(l, pts) then return end
    -- Guarantee the actor itself is replicated immediately before the visual event RPC arrives
    if not (WI:IsValid() and o:IsA(WI)) then pcall(common.replicateActor, o) end
    local r = o:K2_GetActorRotation()
    local msg = string.format("%s|%s|%.1f|%.1f|%.1f|%.1f|%s|%s",
        shortCls(o), o:GetFName():ToString(), l.X, l.Y, l.Z, r.Yaw, evId, extra or "")
    net.toGuests("g.anom.ev", msg)
    M.sent = M.sent + 1
end

local function hookBeginPlays()
    if not (M.enabled and safety.active() and not safety.guest()) then return end
    for _, clsPath in ipairs(BEGIN_PLAY_CLASSES) do
        if not bpHooked[clsPath] and StaticFindObject(clsPath):IsValid() then
            local isRadSpawn = clsPath:find("RadiatedZone_SpawnEvent", 1, true) ~= nil
            local ok = pcall(RegisterHook, clsPath .. ":ReceiveBeginPlay", function(self)
                if not (M.enabled and safety.active() and not safety.guest()) then return end
                local a = self:get()
                if not live(a) then return end
                if WI:IsValid() and a:IsA(WI) then return end
                pcall(common.replicateActor, a)
                pcall(function() a:ForceNetUpdate() end)
                local av = package.loaded.anomvis
                if av and av.invalidate then av.invalidate() end
                if isRadSpawn and #net.guests() > 0 then
                    local okT, gt = pcall(function() return a.EventGrowthTime end)
                    local okR, rl = pcall(function() return a.RadiationLevel end)
                    sendEv(a, "rad_spawn", string.format("%.2f,%.2f", (okT and tonumber(gt)) or 1.5, (okR and tonumber(rl)) or 1.0))
                end
            end)
            if ok then bpHooked[clsPath] = true end
        end
    end
end

-- ---------------------------------------------------------------- 2) Native Blueprint VFX / Spawn / Timeline Event Mirror

-- { classPath, hookFn, evId, extraFn (optional: returns string) }
local HOST_EVENTS = {
    -- Q00 Prologue dangerspots (level-placed in Narrative_Forest_OlympicOpening_Sentry_01)
    { "/Game/VFX/SetPiecMaps/OlympicOpening/BP_OlympicOpening_Dangerspot.BP_OlympicOpening_Dangerspot_C", "TurnOffDangerSpot", "q00_off" },
    -- Bollards (normal, AnchorPull, Explosive)
    { "/Game/Gameplay/Hazards/Bollards/BP_Hazard_Bollard.BP_Hazard_Bollard_C", "StartRise", "bol_rise", function(o)
        local ok, h = pcall(function() return o.TargetRiseAmount end)
        return (ok and tonumber(h)) and string.format("%.1f", h) or ""
    end },
    { "/Game/Gameplay/Hazards/Bollards/BP_Hazard_Bollard.BP_Hazard_Bollard_C", "ForceRise", "bol_rise", function(o)
        local ok, h = pcall(function() return o.TargetRiseAmount end)
        return (ok and tonumber(h)) and string.format("%.1f", h) or ""
    end },
    { "/Game/Gameplay/Hazards/Bollards/BP_Hazard_Bollard.BP_Hazard_Bollard_C", "StartRetract", "bol_ret" },
    { "/Game/Gameplay/Hazards/Bollards/BP_Hazard_Bollard.BP_Hazard_Bollard_C", "ForceRetract", "bol_ret" },
    { "/Game/Gameplay/Hazards/Bollards/BP_Hazard_Bollard_Explosive.BP_Hazard_Bollard_Explosive_C", "VFX_OnRise", "bolex_rise" },
    { "/Game/Gameplay/Hazards/Bollards/BP_Hazard_Bollard_Explosive.BP_Hazard_Bollard_Explosive_C", "VFX_MineExplode", "bolex_boom" },
    -- Minutemen / Electric Prongs & Movement Hazard
    { "/Game/Gameplay/Hazards/MovementHazard/BP_Hazard_Movement_Prong.BP_Hazard_Movement_Prong_C", "Rise", "prong_rise", function(o)
        local ok, h = pcall(function() return o.RandomHeight end)
        return (ok and tonumber(h)) and string.format("%.1f", h) or ""
    end },
    { "/Game/Gameplay/Hazards/MovementHazard/BP_Hazard_Movement_Prong.BP_Hazard_Movement_Prong_C", "ForceRetract", "prong_ret" },
    { "/Game/Gameplay/Hazards/MovementHazard/BP_Hazard_MovementHazard.BP_Hazard_MovementHazard_C", "StartChargeVFX", "mv_chg" },
    { "/Game/Gameplay/Hazards/MovementHazard/BP_Hazard_MovementHazard.BP_Hazard_MovementHazard_C", "OnExplode", "mv_boom" },
    { "/Game/Gameplay/Hazards/MovementHazard/BP_Hazard_MovementHazard.BP_Hazard_MovementHazard_C", "OnReCharge", "mv_rechg" },
    -- Tourists (Landmines)
    { "/Game/Gameplay/Hazards/Landmine/BP_Hazard_Landmine.BP_Hazard_Landmine_C", "DetonationFX", "mine_boom" },
    -- Blacksmith Impact Spears
    { "/Game/Gameplay/Hazards/HazardProperties/ImpactSpears/BP_Hazard_ImpactSpear.BP_Hazard_ImpactSpear_C", "VFX_StartRaiseVisualSpear", "spr_up" },
    { "/Game/Gameplay/Hazards/HazardProperties/ImpactSpears/BP_Hazard_ImpactSpear.BP_Hazard_ImpactSpear_C", "RiseBurst", "spr_burst" },
    { "/Game/Gameplay/Hazards/HazardProperties/ImpactSpears/BP_Hazard_ImpactSpear.BP_Hazard_ImpactSpear_C", "VFX_STartLowerVisualSpear", "spr_dn" },
    { "/Game/Gameplay/Hazards/HazardProperties/ImpactSpears/BP_Hazard_ImpactSpear.BP_Hazard_ImpactSpear_C", "FadeBeamIn", "spr_bin" },
    { "/Game/Gameplay/Hazards/HazardProperties/ImpactSpears/BP_Hazard_ImpactSpear.BP_Hazard_ImpactSpear_C", "FadeBeamOut", "spr_bout" },
    -- Falling Pillars
    { "/Game/Gameplay/Hazards/FallingPillar/BP_Hazard_FallingPillar.BP_Hazard_FallingPillar_C", "StartNewCrash", "pil_crash" },
    { "/Game/Gameplay/Hazards/FallingPillar/BP_Hazard_FallingPillar.BP_Hazard_FallingPillar_C", "VFX_OnImapctGround", "pil_hit" },
    { "/Game/Gameplay/Hazards/FallingPillar/BP_Hazard_FallingPillar.BP_Hazard_FallingPillar_C", "VFX_OnStartSinkIntoGround", "pil_sink" },
    { "/Game/Gameplay/Hazards/FallingPillar/BP_Hazard_FallingPillar.BP_Hazard_FallingPillar_C", "VFX_EndSinkInGround", "pil_end" },
    -- Ticking Tumbler (BombRock)
    { "/Game/Gameplay/Hazards/BombRock/BP_Hazard_BombRock.BP_Hazard_BombRock_C", "VFX_OnSpawn_PreTimeline", "brk_spawn" },
    { "/Game/Gameplay/Hazards/BombRock/BP_Hazard_BombRock.BP_Hazard_BombRock_C", "SFX_SpawnLaunch", "brk_sfx" },
    { "/Game/Gameplay/Hazards/BombRock/BP_Hazard_BombRock.BP_Hazard_BombRock_C", "VFX_OnStartRoll", "brk_roll" },
    { "/Game/Gameplay/Hazards/BombRock/BP_Hazard_BombRock.BP_Hazard_BombRock_C", "VFX_OnPrime", "brk_prime" },
    { "/Game/Gameplay/Hazards/BombRock/BP_Hazard_BombRock.BP_Hazard_BombRock_C", "VFX_OnExplode", "brk_boom" },
    { "/Game/Gameplay/Hazards/BombRock/BP_Hazard_BombRock.BP_Hazard_BombRock_C", "SFX_Explode", "brk_sboom" },
    -- Swarmers (Acid / Electric / Impact)
    { "/Game/Gameplay/Hazards/Swarmers/BP_Hazard_Swarmer_Base.BP_Hazard_Swarmer_Base_C", "VFX_On Approach State", "sw_app" },
    { "/Game/Gameplay/Hazards/Swarmers/BP_Hazard_Swarmer_Base.BP_Hazard_Swarmer_Base_C", "VFX_On Attack State", "sw_atk" },
    { "/Game/Gameplay/Hazards/Swarmers/BP_Hazard_Swarmer_Base.BP_Hazard_Swarmer_Base_C", "VFX_OnFireSpecialProperty", "sw_fire" },
    { "/Game/Gameplay/Hazards/Swarmers/BP_Hazard_Swarmer_Base.BP_Hazard_Swarmer_Base_C", "VFX_OnEndAttackState", "sw_end" },
    { "/Game/Gameplay/Hazards/Swarmers/BP_Hazard_Swarmer_Base.BP_Hazard_Swarmer_Base_C", "VFX_OnDestroyActor", "sw_die" },
    -- Geysers (Large & Small)
    { "/Game/Gameplay/Hazards/Geyser_Large/BP_Hazard_LargeGeyser.BP_Hazard_LargeGeyser_C", "StartGlowFeedback", "lg_glow" },
    { "/Game/Gameplay/Hazards/Geyser_Large/BP_Hazard_LargeGeyser.BP_Hazard_LargeGeyser_C", "EndGlowFeedback", "lg_unglow" },
    { "/Game/Gameplay/Hazards/Geyser_Large/BP_Hazard_LargeGeyser.BP_Hazard_LargeGeyser_C", "SpewBuildUp", "lg_build" },
    { "/Game/Gameplay/Hazards/Geyser_Large/BP_Hazard_LargeGeyser.BP_Hazard_LargeGeyser_C", "StartSpew", "lg_spew" },
    { "/Game/Gameplay/Hazards/Geyser_Large/BP_Hazard_LargeGeyser.BP_Hazard_LargeGeyser_C", "SpewWindDown", "lg_down" },
    { "/Game/Gameplay/Hazards/Geyser_Small/BP_Hazard_SmallGeyser.BP_Hazard_SmallGeyser_C", "Start Color Shift", "sg_col1" },
    { "/Game/Gameplay/Hazards/Geyser_Small/BP_Hazard_SmallGeyser.BP_Hazard_SmallGeyser_C", "End Color Shift", "sg_col0" },
    { "/Game/Gameplay/Hazards/Geyser_Small/BP_Hazard_SmallGeyser.BP_Hazard_SmallGeyser_C", "StartWave", "sg_wave" },
    -- Blackhole & CarSeeker
    { "/Game/Gameplay/Hazards/BlackHole/BP_Hazard_Blackhole.BP_Hazard_Blackhole_C", "ActivateBlackhole", "bh_act" },
    { "/Game/Gameplay/Hazards/BlackHole/BP_Hazard_Blackhole.BP_Hazard_Blackhole_C", "StartPowerRampup", "bh_ramp" },
    { "/Game/Gameplay/Hazards/BlackHole/BP_Hazard_Blackhole.BP_Hazard_Blackhole_C", "CooldownStart", "bh_cd" },
    { "/Game/Gameplay/Hazards/CarSeeker/BP_Hazard_CarSeeker.BP_Hazard_CarSeeker_C", "StartSeekAnim", "cs_seek" },
    { "/Game/Gameplay/Hazards/CarSeeker/BP_Hazard_CarSeeker.BP_Hazard_CarSeeker_C", "EndSeekAnim", "cs_end" },
    { "/Game/Gameplay/Hazards/CarSeeker/BP_Hazard_CarSeeker.BP_Hazard_CarSeeker_C", "Start Blowup", "cs_boom" },
    -- AcidGlob & BulletHell
    { "/Game/Gameplay/Hazards/AcidGlob/BP_Hazard_AcidGlob.BP_Hazard_AcidGlob_C", "Glob from Lob Spawn Anim", "ag_lob" },
    { "/Game/Gameplay/Hazards/AcidGlob/BP_Hazard_AcidGlob.BP_Hazard_AcidGlob_C", "GlobFromStormSpawnAnim", "ag_storm" },
    { "/Game/Gameplay/Hazards/AcidGlob/BP_Hazard_AcidGlob.BP_Hazard_AcidGlob_C", "LightPop", "ag_pop" },
    { "/Game/Gameplay/Hazards/BulletHell/BP_Hazard_BulletHell_Bullet.BP_Hazard_BulletHell_Bullet_C", "SpawnAnim", "bhb_spawn" },
    -- Bubblegum Buddy (Spore) tendril VFX
    { "/Game/Gameplay/Hazards/Spore/BP_Hazard_Spore.BP_Hazard_Spore_C", "VFX_On Spore Impulse Move", "sp_imp" },
}

local function hookHostEvents()
    if not (M.enabled and safety.active() and not safety.guest()) then return end
    for i, def in ipairs(HOST_EVENTS) do
        if not evHooked[i] and StaticFindObject(def[1]):IsValid() then
            local full = def[1] .. ":" .. def[2]
            local evId, extraFn = def[3], def[4]
            local ok = pcall(RegisterHook, full, function(self)
                if evReplaying or not (M.enabled and safety.active() and not safety.guest()) then return end
                local o = self:get()
                if not live(o) then return end
                local extra = extraFn and select(2, pcall(extraFn, o)) or ""
                sendEv(o, evId, type(extra) == "string" and extra or "")
            end)
            if ok then evHooked[i] = true end
        end
    end
end

-- ---------------------------------------------------------------- 3) Guest Replay (with 1.5 s arrival retry queue)

local DIRECT_CALL = {
    q00_off = "TurnOffDangerSpot",
    bolex_rise = "VFX_OnRise",
    bolex_boom = "VFX_MineExplode",
    prong_ret = "ForceRetract",
    mv_chg = "StartChargeVFX",
    mv_boom = "OnExplode",
    mv_rechg = "OnReCharge",
    mine_boom = "DetonationFX",
    spr_up = "VFX_StartRaiseVisualSpear",
    spr_burst = "RiseBurst",
    spr_dn = "VFX_STartLowerVisualSpear",
    spr_bin = "FadeBeamIn",
    spr_bout = "FadeBeamOut",
    pil_crash = "StartNewCrash",
    pil_hit = "VFX_OnImapctGround",
    pil_sink = "VFX_OnStartSinkIntoGround",
    pil_end = "VFX_EndSinkInGround",
    brk_spawn = "VFX_OnSpawn_PreTimeline",
    brk_sfx = "SFX_SpawnLaunch",
    brk_roll = "VFX_OnStartRoll",
    brk_prime = "VFX_OnPrime",
    brk_boom = "VFX_OnExplode",
    brk_sboom = "SFX_Explode",
    sw_app = "VFX_On Approach State",
    sw_atk = "VFX_On Attack State",
    sw_fire = "VFX_OnFireSpecialProperty",
    sw_end = "VFX_OnEndAttackState",
    sw_die = "VFX_OnDestroyActor",
    lg_glow = "StartGlowFeedback",
    lg_unglow = "EndGlowFeedback",
    lg_build = "SpewBuildUp",
    lg_spew = "StartSpew",
    lg_down = "SpewWindDown",
    sg_col1 = "Start Color Shift",
    sg_col0 = "End Color Shift",
    sg_wave = "StartWave",
    bh_act = "ActivateBlackhole",
    bh_ramp = "StartPowerRampup",
    bh_cd = "CooldownStart",
    cs_seek = "StartSeekAnim",
    cs_end = "EndSeekAnim",
    cs_boom = "Start Blowup",
    ag_lob = "Glob from Lob Spawn Anim",
    ag_storm = "GlobFromStormSpawnAnim",
    ag_pop = "LightPop",
    bhb_spawn = "SpawnAnim",
    sp_imp = "VFX_On Spore Impulse Move",
}

local function findGuestCopy(cls, name, x, y, z)
    local best, bd = nil, 450 ^ 2
    local isLevelPlaced = (cls == "BP_OlympicOpening_Dangerspot_C")
    for _, o in ipairs(FindAllOf(cls) or {}) do
        if live(o) and (isLevelPlaced or o.Role == 1) then
            if isLevelPlaced and o:GetFName():ToString() == name then return o end
            local l = o:K2_GetActorLocation()
            local d = (l.X - x) ^ 2 + (l.Y - y) ^ 2 + (l.Z - z) ^ 2
            if d < bd then best, bd = o, d end
        end
    end
    return best
end

local function replayEvent(o, ev)
    evReplaying = true
    local ok, err = pcall(function()
        local id = ev.evId
        if id == "bol_rise" then
            local h = tonumber(ev.extra)
            if h then pcall(function() o.TargetRiseAmount = h end) end
            pcall(function() o:DataBlock_LoadRoilingRockSystem() end)
            pcall(function() o:DataBlock_OnriseVFXRiseEmerge() end)
            pcall(function() o:DataBlock_OnRiseFallingDustLoad() end)
            pcall(function() o:DataBlock_ResumeRiseGroundBlendTImeline(0.0) end)
            pcall(function() o:DataBlock_RiseResumeTimeline(0.0) end)
        elseif id == "bol_ret" then
            pcall(function() o:DataBlock_ResumeRetractGroundTimeline(0.0) end)
            pcall(function() o:DataBlock_ResumeRetractTimeline(0.0) end)
        elseif id == "prong_rise" then
            local h = tonumber(ev.extra)
            if h then pcall(function() o.RandomHeight = h end) end
            -- Keep conductive damage disabled on guest so only visual rise + electric roil + audio play
            pcall(function()
                local c = o.BP_HazardProperty_Conductive
                if c and c:IsValid() then c:EnableProperty(false) end
            end)
            pcall(function() o:Rise() end)
        elseif id == "rad_spawn" then
            local gt, rl = (ev.extra or ""):match("^([^,]+),([^,]+)$")
            if tonumber(gt) then pcall(function() o.EventGrowthTime = tonumber(gt) end) end
            if tonumber(rl) then pcall(function() o.RadiationLevel = tonumber(rl) end) end
            pcall(function()
                if o.TL_EventGrowthh and o.TL_EventGrowthh:IsValid() and not o.TL_EventGrowthh:IsPlaying() then
                    o.TL_EventGrowthh:SetPlayRate(1.0 / math.max(tonumber(gt) or 1.5, 0.2))
                    o.TL_EventGrowthh:PlayFromStart()
                end
            end)
            pcall(function()
                if o.PS_RadiatedZone_HeavyBurstAppear and o.PS_RadiatedZone_HeavyBurstAppear:IsValid() then
                    o.PS_RadiatedZone_HeavyBurstAppear:Activate(true)
                end
            end)
        else
            local fn = DIRECT_CALL[id]
            if fn and o[fn] then o[fn](o) end
        end
    end)
    evReplaying = false
    if not ok then log("PT|error anomv3 replay %s %s", tostring(ev.evId), tostring(err)) end
    M.applied = M.applied + 1
end

net.on("g.anom.ev", function(_, data)
    if not (M.enabled and safety.guest()) then return end
    local cls, name, x, y, z, yaw, evId, extra = data:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|([^|]+)|?(.*)$")
    if not (cls and evId) then return end
    local ev = {
        cls = cls, name = name,
        x = tonumber(x) or 0, y = tonumber(y) or 0, z = tonumber(z) or 0, yaw = tonumber(yaw) or 0,
        evId = evId, extra = extra, expires = os.clock() + 1.5,
    }
    local o = findGuestCopy(ev.cls, ev.name, ev.x, ev.y, ev.z)
    if o then replayEvent(o, ev) else pendingEv[#pendingEv + 1] = ev end
end)

LoopInGameThreadWithDelay(33, function()
    if not (M.enabled and safety.guest()) or #pendingEv == 0 then return end
    local now = os.clock()
    for i = #pendingEv, 1, -1 do
        local ev = pendingEv[i]
        if now >= ev.expires then
            table.remove(pendingEv, i)
        else
            local o = findGuestCopy(ev.cls, ev.name, ev.x, ev.y, ev.z)
            if o then
                table.remove(pendingEv, i)
                replayEvent(o, ev)
            end
        end
    end
end)

LoopInGameThreadWithDelay(1500, function()
    if not (M.enabled and safety.active()) then return end
    try("bp", hookBeginPlays)
    try("ev", hookHostEvents)
end)

return M
