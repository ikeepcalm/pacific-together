-- P1 hands: what the other player holds and does with it. The game is first person: a held item is a hand manifestation actor
-- (BP_BaseHandManifestation_C, local to each process, drawn on the first-person arms), so nothing of it reaches the other player's
-- view of the character. Each side reports its own hand (item meshes, size, toggle state) and tool use; the other side mirrors it
-- on the character it has of us:
--   * For animated tools (Scrapper T1/T2, Vacuum T1/T2, Impact Hammer T1/T2, Blowtorch T1/T2a): spawns the REAL native
--     BP_Tool_Target_*_C Blueprint actor (tick/input/collision disabled, FP arms hidden), aligned on hand_r, and drives its
--     OWN built-in native animations, timelines, Niagara components, and AkComponent audio (zero fake sub-meshes, zero orphaned loops).
--   * For static items/tools (Prybar, Flashlights, Flares, car parts): StaticMeshActor(s) on hand_r / chest + spot/point light.
--   * For Gas Pump handles (Garage & Zone): skipped here and rendered via the REAL stretching-hose handle in stations_fx.lua.
-- Nothing replicates, nothing exists outside a session (Q7).
local UEHelpers = require("UEHelpers")
local common = require("common")
local safety = require("safety")
local net = require("net")
local tint = require("itemtint")
local survivor = require("survivor")
local itemlight = require("itemlight")
local log = common.log

local M = {}
if os.getenv("PT_MUTATE") == "nohands" then return M end

local CHAR = "PDP_MainCharacter_C"
local PRYBAR = "IA_Tool_Target_Unlocker_Basic"
local function valid(o) return type(o) == "userdata" and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function path(o) return valid(o) and (o:GetFullName():match("^%S+ (.+)$")) or nil end

-- ours ----------------------------------------------------------------------------------------------------------------

local function ownChar()
    local pc = UEHelpers.GetPlayerController()
    local p = valid(pc) and pc.Pawn
    if valid(p) and p:GetClass():GetFName():ToString() == CHAR then return p end
    local cm = FindFirstOf("BP_MainCharacterManager_C")
    local actor = valid(cm) and cm.CharacterActor
    return valid(actor) and actor:GetClass():GetFName():ToString() == CHAR and actor or nil
end

local SMC = StaticFindObject("/Script/Engine.StaticMeshComponent")
local SKC = StaticFindObject("/Script/Engine.SkeletalMeshComponent")
local PRIMC = StaticFindObject("/Script/Engine.PrimitiveComponent")
local LIGHT = StaticFindObject("/Script/Engine.LightComponent")
local NIAGARA_C = StaticFindObject("/Script/Niagara.NiagaraComponent")
local AK_C = StaticFindObject("/Script/AkAudio.AkComponent")

-- What the item shows in the hand: its visible static meshes, biggest as drawn first.
local function heldParts(h)
    local list = {}
    for _, c in ipairs(h:K2_GetComponentsByClass(SMC)) do
        c = c:get()
        local sm = valid(c) and c:IsVisible() and c.StaticMesh
        if valid(sm) and not sm:GetFullName():find("bboxTube", 1, true)
            and not (sm:GetFullName():find("/Engine/", 1, true) and os.getenv("PT_MUTATE") ~= "engmesh") then
            list[#list + 1] = { c = c, sm = sm, r = sm:GetBounds().SphereRadius * c:K2_GetComponentScale().X }
        end
    end
    table.sort(list, function(a, b) return a.r > b.r end)
    return list
end

local IDENT = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }

-- "<mesh>@<tx,ty,tz,qx,qy,qz,qw,sx,sy,sz>" per part: first relative to FP arms' Hand bone (grip & size), others relative to first
local function encodeParts(h, list)
    local out, kml = {}, UEHelpers.GetKismetMathLibrary()
    local base = list[1] and list[1].c:K2_GetComponentToWorld()
    local arms = h:K2_GetComponentsByClass(SKC)[1]
    arms = arms and arms:get()
    local hand = valid(arms) and arms:DoesSocketExist(FName("Hand")) and arms:GetSocketTransform(FName("Hand"), 0) or nil
    for i, p in ipairs(list) do
        local t = i == 1 and (hand and kml:MakeRelativeTransform(base, hand) or IDENT)
            or kml:MakeRelativeTransform(p.c:K2_GetComponentToWorld(), base)
        out[#out + 1] = string.format("%s@%.2f,%.2f,%.2f,%.5f,%.5f,%.5f,%.5f,%.3f,%.3f,%.3f", path(p.sm),
            t.Translation.X, t.Translation.Y, t.Translation.Z,
            t.Rotation.X, t.Rotation.Y, t.Rotation.Z, t.Rotation.W,
            t.Scale3D.X, t.Scale3D.Y, t.Scale3D.Z)
    end
    return table.concat(out, ";")
end

-- "<archetype>|<size>|<on 0/1>|<light kind>|<parts>"; "" for an empty hand
local held = {}
local function localState()
    local c = ownChar()
    if not c then held={}; return "" end
    local o = {}
    c:GetActiveHandItem(false, o)
    local h = o["Hand Item"]
    if not valid(h) or not valid(h.Instance) then held={}; return "" end
    local arch = h.Instance.Archetype
    local id = h:GetFullName() .. (valid(arch) and arch:GetFName():ToString() or "")
    if held.id ~= id then held = { id = id, at = os.clock() } end
    if not held.parts then
        if os.clock() - held.at < 0.30 then return "" end
        local list=heldParts(h)
        held.parts = encodeParts(h, list)
        held.arch=valid(arch) and arch:GetFName():ToString() or ""
        held.actor=h
        held.mesh=list[1] and list[1].c
    end
    local on, kind = 0, "none"
    local ok, v = pcall(function() return h.IsOn end)
    if ok and v == true then on = 1 end
    local lightOk, component = pcall(function() return h.BP_ToggleableLightComponent end)
    if lightOk and valid(component) then
        local state = {}; component:IsLightOn(state)
        on = state.LightOn and 1 or 0
    end
    if h:K2_GetComponentsByClass(LIGHT)[1] then kind = h:GetClass():GetFName():ToString():find("Camping", 1, true) and "point" or "spot" end
    if valid(arch) and arch:GetFName():ToString():find("IA_Tool_Throw_Flare", 1, true) then kind = "point" end
    return string.format("%s|%d|%d|%s|%s", valid(arch) and arch:GetFName():ToString() or "?", arch.Size or 0, on, kind, held.parts)
end

-- theirs ----------------------------------------------------------------------------------------------------------------

local remotes = {}      -- PlayerState.PlayerId -> { state, at, tint }
local ids = {}          -- character full name -> PlayerId
local mirrors = {}      -- character full name -> { actor, parts, light, state, tint, nativeTool, nativeKind, nativeActive, base }
local mirrorActors = {} -- actor address -> true (prevents tool hooks & visual.lua from mirroring our own hand/shot actors!)
function M.isMirrorActor(a)
    return valid(a) and mirrorActors[a:GetAddress()] == true
end
local nextScan, others = 0, {}
local activeFX = {}     -- playerId -> { kind, pos, lastSpark, active, at }

local function remoteOf(id)
    remotes[id] = remotes[id] or { state = "", at = 0, tint = "" }
    return remotes[id]
end

-- Real native tool Blueprint specs (spawns the game's actual tool actor so all sub-parts, axes, timelines, VFX & Ak audio are 100% native!)
local function nativeToolSpec(arch)
    if not arch or arch == "" then return nil end
    local t2 = arch:find("T2", 1, true) ~= nil
    if arch:find("Scrapper", 1, true) then
        return {
            kind = t2 and "scrap2" or "scrap",
            cls = t2 and "/Game/Gameplay/Inventory/Items/Tools/Scrapper/BP_Tool_Target_ItemHarvest_Scrapper_T2.BP_Tool_Target_ItemHarvest_Scrapper_T2_C"
                or "/Game/Gameplay/Inventory/Items/Tools/Scrapper/BP_Tool_Target_ItemHarvest_Scrapper.BP_Tool_Target_ItemHarvest_Scrapper_C",
        }
    elseif arch:find("Vacuum", 1, true) then
        return {
            kind = "vac",
            cls = t2 and "/Game/Gameplay/Inventory/Items/Tools/Vacuum/BP_Tool_Target_ItemHarvest_Vacuum_Light_T2.BP_Tool_Target_ItemHarvest_Vacuum_Light_T2_C"
                or "/Game/Gameplay/Inventory/Items/Tools/Vacuum/BP_Tool_Target_ItemHarvest_Vacuum.BP_Tool_Target_ItemHarvest_Vacuum_C",
        }
    elseif arch:find("Breaker", 1, true) then
        return {
            kind = "hammer",
            cls = t2 and "/Game/Gameplay/Inventory/Items/Tools/Breaker/BP_Tool_Target_Breaker_T2.BP_Tool_Target_Breaker_T2_C"
                or "/Game/Gameplay/Inventory/Items/Tools/Breaker/BP_Tool_Target_Breaker.BP_Tool_Target_Breaker_C",
        }
    elseif arch:find("Healer_Basic", 1, true) or arch:find("Healer_T2", 1, true) then
        return {
            kind = "heal",
            cls = t2 and "/Game/Gameplay/Inventory/Items/Tools/Healer/BP_Tool_Target_Healer_T2a.BP_Tool_Target_Healer_T2a_C"
                or "/Game/Gameplay/Inventory/Items/Tools/Healer/BP_Tool_Target_Healer_Basic.BP_Tool_Target_Healer_Basic_C",
        }
    end
    return nil
end

local function otherChars()
    local list, mine = {}, {}
    local pc = UEHelpers.GetPlayerController()
    local cm = FindFirstOf("BP_MainCharacterManager_C")
    for _, o in ipairs({ ownChar(), valid(pc) and pc.Pawn or nil, valid(cm) and cm.CharacterActor or nil }) do
        if valid(o) then mine[o:GetAddress()] = true end
    end
    local host = not safety.guest()
    local wn = UEHelpers.GetWorld():GetFullName()
    for _, c in ipairs(FindAllOf(CHAR) or {}) do
        if valid(c) and not mine[c:GetAddress()] and c:GetWorld():GetFullName() == wn then
            local ctl = c.Controller
            if not host or (valid(ctl) and not ctl:IsLocalController()) then list[#list + 1] = c end
        end
    end
    return list
end

local function loadObj(p)
    local o = StaticFindObject(p)
    if not valid(o) then pcall(LoadAsset, p); o = StaticFindObject(p) end
    if not valid(o) then
        pcall(function()
            local sys = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
            if valid(sys) then
                o = sys:LoadAsset_Blocking(sys:Conv_SoftObjPathToSoftObjRef(sys:MakeSoftObjectPath(p)))
            end
        end)
    end
    return valid(o) and o or nil
end

local function spawn(char, classPath)
    local cls = loadObj(classPath)
    if not cls then return nil end
    local gs = UEHelpers.GetGameplayStatics()
    local l = char:K2_GetActorLocation()
    local xf = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = l.X, Y = l.Y, Z = l.Z }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    return gs:FinishSpawningActor(gs:BeginDeferredActorSpawnFromClass(char, cls, xf, 1, nil), xf)
end

-- Cleanly stop a native tool mirror's timelines, Niagara VFX, and AkComponent audio (no orphaned loops or noise!)
local function stopNativeTool(m, instant)
    if not (m and m.nativeTool and valid(m.actor)) then return end
    local a = m.actor
    m.nativeActive = false
    local isVacT2 = m.nativeKind == "vac" and valid(a.lightAnim)
    pcall(function()
        if m.nativeKind == "vac" and not isVacT2 and valid(LIGHT) then
            for _, c in ipairs(a:K2_GetComponentsByClass(LIGHT)) do
                c = c:get()
                if valid(c) then pcall(function() c:SetVisibility(false, false) end) end
            end
        end
        if m.nativeKind == "heal" then
            a:TorchAnimEnd()
            if valid(a.HealerOuterFlame) then a.HealerOuterFlame:SetVisibility(false, false) end
            if valid(a.HealerInnerFlame) then a.HealerInnerFlame:SetVisibility(false, false) end
            if valid(a.NS_Healer_Impact) then a.NS_Healer_Impact:Deactivate() end
        else
            a:SpinDownAnimStart(instant and true or false)
            if isVacT2 and not instant then
                -- Drive BP_Tool_Target_ItemHarvest_Vacuum_Light_T2's native smooth lightAnim + Timeline_0 fade-out!
                if not a.lightAnim:IsReversing() then pcall(function() a:T2SpinDownStart() end) end
            end
        end
    end)
    if instant then
        pcall(function()
            if isVacT2 and valid(a.SpotLight) then
                pcall(function() a.SpotLight:SetIntensityScale(0.0) end)
                pcall(function() a.SpotLight:SetVisibility(false, false) end)
            end
            if valid(NIAGARA_C) then
                for _, c in ipairs(a:K2_GetComponentsByClass(NIAGARA_C)) do
                    c = c:get()
                    if valid(c) then pcall(function() c:DeactivateImmediate() end); pcall(function() c:Deactivate() end) end
                end
            end
            if valid(AK_C) then
                for _, c in ipairs(a:K2_GetComponentsByClass(AK_C)) do
                    c = c:get()
                    if valid(c) then pcall(function() c:Stop() end) end
                end
            end
        end)
    end
end

local function startNativeTool(m, kind, pos)
    if not (m and m.nativeTool and kind==m.nativeKind and valid(m.actor)) then return end
    local a = m.actor
    if not m.nativeActive then
        m.nativeActive = true
        local isVacT2 = m.nativeKind == "vac" and valid(a.lightAnim)
        pcall(function()
            if m.nativeKind == "vac" and not isVacT2 and valid(LIGHT) then
                for _, c in ipairs(a:K2_GetComponentsByClass(LIGHT)) do
                    c = c:get()
                    if valid(c) then pcall(function() c:SetVisibility(true, false) end) end
                end
            end
            if m.nativeKind == "heal" then
                a:TorchAnimStart()
            else
                a:SpinUpAnimStart()
                if isVacT2 then
                    -- Keep SpotLight visible & let native lightAnim + Timeline_0 smoothly fade intensity & core VFX!
                    if valid(a.SpotLight) then pcall(function() a.SpotLight:SetVisibility(true, false) end) end
                    if not a.lightAnim:IsPlaying() then pcall(function() a:T2SpinUpStart() end) end
                end
            end
        end)
    end
    if pos then
        pcall(function()
            if m.nativeKind == "scrap" or m.nativeKind == "scrap2" then
                if valid(a.NS_ItemHarvester_Smasher_Target) then
                    a.NS_ItemHarvester_Smasher_Target:K2_SetWorldLocation(pos, false, {}, false)
                    a.NS_ItemHarvester_Smasher_Target:Activate(false)
                end
                if valid(a.NS_ItemHarvester_Smasher_Muzzle) then
                    if valid(a.SpinMesh) then
                        a.NS_ItemHarvester_Smasher_Muzzle:K2_SetWorldLocation(a.SpinMesh:K2_GetComponentLocation(), false, {}, false)
                    end
                    a.NS_ItemHarvester_Smasher_Muzzle:Activate(false)
                end
            elseif m.nativeKind == "heal" and valid(a.NS_Healer_Impact) then
                a.NS_Healer_Impact:K2_SetWorldLocation(pos, false, {}, false)
                a.NS_Healer_Impact:Activate(false)
            end
        end)
    end
end

local function dropMirror(key)
    local m = mirrors[key]
    if not m then return end
    if valid(m.char) then pcall(survivor.hold, m.char, nil) end
    if m.nativeTool and valid(m.actor) then
        stopNativeTool(m, true)
        mirrorActors[m.actor:GetAddress()] = nil
    end
    if valid(m.sprayComp) then
        pcall(function() m.sprayComp:DeactivateImmediate() end)
        pcall(function() m.sprayComp:Deactivate() end)
        m.sprayComp = nil
    end
    if m.sprayOn and valid(m.actor) then
        m.sprayOn = false
        pcall(function()
            local ak = StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics")
            local ev = loadObj("/Game/WwiseAudio/Events/Props/props_interactables/props_int_sprayCan_stop.props_int_sprayCan_stop")
            if valid(ak) and valid(ev) then
                ak:PostEventAtLocation(ev, m.actor:K2_GetActorLocation(), { Pitch = 0, Yaw = 0, Roll = 0 }, "", m.actor)
            end
        end)
    end
    for _, a in ipairs(m.parts) do
        if valid(a) then
            mirrorActors[a:GetAddress()] = nil
            a:K2_DestroyActor()
        end
    end
    if valid(m.light) then m.light:K2_DestroyActor() end
    mirrors[key] = nil
end

-- Some packaged variants change the suffix or omit the first-person part name.
local worldNames={
    SM_Tool_BioFlareGun_01="SM_Tool_FlareGun_01_Bio_World",
    SM_Tool_EvolutionWand_01_Base="SM_Tool_EvolutionWand_01_World",
}
local noWorld = {}
local function worldMesh(p)
    if noWorld[p] then return nil end
    local name=p:match("%.([^%.]+)$")
    local mapped=worldNames[name]
    if mapped then
        local path=p:match("^(.+/)")..mapped.."."..mapped
        if loadObj(path) then return path end
    end
    local w = p:gsub("([^/%.]+)%.([^/%.]+)$", "%1_World.%2_World")
    if w ~= p and loadObj(w) then return w end
    local nb = w:gsub("_Base_", "_")
    if nb ~= w and loadObj(nb) then return nb end
    noWorld[p] = true
end

local function meshActor(char, p)
    local sm = loadObj(p)
    if not sm then return nil end
    local a = spawn(char, "/Script/Engine.StaticMeshActor")
    if not valid(a) then return nil end
    mirrorActors[a:GetAddress()] = true
    local comp = a.StaticMeshComponent
    comp:SetMobility(2)
    comp:SetStaticMesh(sm)
    comp:SetCollisionEnabled(0)
    comp:SetCastShadow(false)
    return a
end

-- First-person Hand bone -> third-person hand_r calibration (measured on Prybar)
local GRIP = { Translation = { X = 31.4, Y = 24.4, Z = 47.0 }, Rotation = { X = 0.9924, Y = -0.0790, Z = 0.0868, W = 0.0368 }, Scale3D = { X = 1.2, Y = 1.2, Z = 1.2 } }

local function levelHold(char)
    local kml = UEHelpers.GetKismetMathLibrary()
    local hand = survivor.handMesh(char):GetSocketTransform(FName("hand_r"), 0)
    local f = char:GetActorForwardVector()
    local want = {
        Translation = hand.Translation,
        Rotation = kml:Conv_RotatorToTransform({ Pitch = 0, Yaw = math.deg(math.atan(f.Y, f.X)), Roll = 0 }).Rotation,
        Scale3D = { X = 1, Y = 1, Z = 1 },
    }
    return kml:MakeRelativeTransform(want, hand)
end

local function parseFirstRel(partsStr)
    local _, t = partsStr:match("([^;@]+)@([^;]+)")
    if not t then return nil end
    local v = {}
    for n in t:gmatch("[^,]+") do v[#v + 1] = tonumber(n) end
    if #v < 10 then return nil end
    return {
        Translation = { X = v[1], Y = v[2], Z = v[3] },
        Rotation = { X = v[4], Y = v[5], Z = v[6], W = v[7] },
        Scale3D = { X = v[8], Y = v[9], Z = v[10] },
    }
end

-- Target fallback 3rd-person half-extents (cm) if a tool has no _World twin mesh.
local NATIVE_FALLBACK_HALF = { scrap = 61, scrap2 = 48, vac = 59, hammer = 60, heal = 37 }

-- Spawn the REAL native BP_Tool_Target_*_C actor, neutralize gameplay/input/tick/collision, hide FP arms & helper meshes,
-- match its exact world-dropped size 1:1 against its _World StaticMesh bounds, and align horizontally forward on hand_r.
local function spawnNativeTool(char, spec, partsStr, tintSpec)
    local cls = loadObj(spec.cls)
    if not cls then return nil end
    local gs = UEHelpers.GetGameplayStatics()
    local l = char:K2_GetActorLocation()
    local xf = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = l.X, Y = l.Y, Z = l.Z }, Scale3D = { X = 1, Y = 1, Z = 1 } }
    local deferred = gs:BeginDeferredActorSpawnFromClass(char, cls, xf, 1, nil)
    if not valid(deferred) then return nil end
    mirrorActors[deferred:GetAddress()] = true
    local a = gs:FinishSpawningActor(deferred, xf)
    if not valid(a) then
        mirrorActors[deferred:GetAddress()] = nil
        return nil
    end
    mirrorActors[a:GetAddress()] = true

    local bestHalf, body = -1, nil
    pcall(function()
        a:SetActorTickEnabled(false)
        a:SetActorEnableCollision(false)
        local pc = UEHelpers.GetPlayerController()
        if valid(pc) then pcall(function() a:DisableInput(pc) end) end

        -- Hide any first-person SkeletalMeshComponent (arms) WITHOUT propagating hide to attached tool meshes!
        if valid(SKC) then
            for _, c in ipairs(a:K2_GetComponentsByClass(SKC)) do
                c = c:get()
                if valid(c) then
                    pcall(function() c:SetVisibility(false, false) end)
                    pcall(function() c:SetHiddenInGame(true, false) end)
                    pcall(function() c:SetCollisionEnabled(0) end)
                    pcall(function() c:SetCastShadow(false) end)
                end
            end
        end

        -- Disable collision & overlaps on all primitive components
        if valid(PRIMC) then
            for _, c in ipairs(a:K2_GetComponentsByClass(PRIMC)) do
                c = c:get()
                if valid(c) then
                    pcall(function() c:SetCollisionEnabled(0) end)
                    pcall(function() c:SetGenerateOverlapEvents(false) end)
                    pcall(function() c:SetCastShadow(false) end)
                end
            end
        end

        -- Hide engine debug cylinders / bboxTube / initial off-flames & cones; measure main body mesh extent for 1:1 world scaling
        if valid(SMC) then
            for _, c in ipairs(a:K2_GetComponentsByClass(SMC)) do
                c = c:get()
                if valid(c) then
                    local cname = c:GetFName():ToString()
                    local sm = c.StaticMesh
                    local smn = valid(sm) and sm:GetFullName() or ""
                    local isHelper = smn:find("bboxTube", 1, true) or smn:find("/Engine/", 1, true)
                    local isStartOff = cname:find("lightCone", 1, true) or cname:find("HealerOuterFlame", 1, true) or cname:find("HealerInnerFlame", 1, true)
                    if isHelper then
                        pcall(function() c:SetVisibility(false, false) end)
                        pcall(function() c:SetHiddenInGame(true, false) end)
                    elseif isStartOff then
                        pcall(function() c:SetVisibility(false, false) end)
                    elseif valid(sm) and c:IsVisible() then
                        local name = sm:GetFName():ToString()
                        if name:match("^SM_Tool_ItemHarvester_Base_%d+$") or name:match("^SM_Tool_Vacuum_T%d+$")
                            or name:match("^SM_Tool_Breaker_%d+$") or name:match("^SM_Tool_Healer_%d+$") then body=c end
                        tint.mesh(c, tintSpec)
                        local ext = sm:GetBounds().BoxExtent
                        local sc = c:K2_GetComponentScale()
                        local h = math.max(ext.X * math.abs(sc.X), ext.Y * math.abs(sc.Y), ext.Z * math.abs(sc.Z))
                        if h > bestHalf then bestHalf = h end
                    end
                end
            end
        end

        -- Start Niagara & Light components cleanly off EXCEPT Vacuum T2's glowing fiery core (NS_Extractor2_core)
        -- and its SpotLight (kept visible at IntensityScale=0.0 so native lightAnim fades smoothly in/out like 1st person!).
        local isVacT2 = spec.kind == "vac" and valid(a.NS_Extractor2_core)
        if isVacT2 and valid(a.BP_ToggleableLightComponent) then
            pcall(function() a.BP_ToggleableLightComponent:SetComponentTickEnabled(false) end)
        end
        if valid(LIGHT) then
            for _, c in ipairs(a:K2_GetComponentsByClass(LIGHT)) do
                c = c:get()
                if valid(c) then
                    if isVacT2 and valid(a.SpotLight) and c:GetAddress() == a.SpotLight:GetAddress() then
                        pcall(function() c:SetVisibility(true, false) end)
                        pcall(function() c:SetIntensityScale(0.0) end)
                    else
                        pcall(function() c:SetVisibility(false, false) end)
                    end
                end
            end
        end
        if valid(NIAGARA_C) then
            for _, c in ipairs(a:K2_GetComponentsByClass(NIAGARA_C)) do
                c = c:get()
                if valid(c) then
                    if isVacT2 and c:GetAddress() == a.NS_Extractor2_core:GetAddress() then
                        -- Stock Niagara emitters and shader parents, with FPFOVBlend disabled only on the remote instances.
                        local sys3p = loadObj("/Game/PacificTogether/VFX/NS_Extractor2_core_3P.NS_Extractor2_core_3P")
                        -- Never leave the FP emitter on a remote tool with a missing or stale pak.
                        local ready = valid(sys3p) and pcall(function() c:SetAsset(sys3p, true) end)
                            and valid(c.Asset) and c.Asset:GetAddress()==sys3p:GetAddress()
                        c:SetHiddenInGame(not ready, false)
                        c:SetVisibility(ready, false)
                        if not ready then
                            c:Deactivate()
                            log("PT|hands missing vacuum VFX, update PacificTogether.pak")
                        end
                        pcall(function() c:SetActorParameter(FName("GoalBp"), a) end)
                        pcall(function() c:SetFloatParameter(FName("intensity"), 1.0) end)
                        pcall(function() c:SetFloatParameter(FName("mult"), 100.0) end)
                        pcall(function() c:SetFloatParameter(FName("speed"), 1.25) end)
                    else
                        pcall(function() c:DeactivateImmediate() end)
                        pcall(function() c:Deactivate() end)
                    end
                end
            end
        end
        if valid(AK_C) then
            for _, c in ipairs(a:K2_GetComponentsByClass(AK_C)) do
                c = c:get()
                if valid(c) then pcall(function() c:SetStopWhenOwnerDestroyed(true) end) end
            end
        end
    end)

    -- FP's floating plasma head is positioned by ReceiveTick, disabled on
    -- our proxy. Anchor the rotating assembly to the body's actual socket.
    if spec.kind=="scrap2" and valid(body) and body:DoesSocketExist(FName("DrillHead")) then
        local head=a.SpinMesh
        if valid(head) then
            head:SetAbsolute(false,false,false)
            head:K2_AttachToComponent(body,FName("DrillHead"),2,1,1,false)
            head:K2_SetRelativeLocation({X=0,Y=0,Z=0},false,{},true)
        end
    end

    -- Match exact world-dropped tool size 1:1 using its _World StaticMesh BoxExtent!
    local worldHalf = NATIVE_FALLBACK_HALF[spec.kind] or 50
    local firstMesh = partsStr and partsStr:match("^([^;@]+)@")
    local wPath = firstMesh and worldMesh(firstMesh)
    local wsm = wPath and loadObj(wPath)
    if valid(wsm) then
        pcall(function()
            local ext = wsm:GetBounds().BoxExtent
            local h = math.max(ext.X, ext.Y, ext.Z)
            if h > 1 then worldHalf = h end
        end)
    end
    -- Measure full spawned actor bounds (so multi-part tools like Scrapper/Breaker match the full _World mesh length)
    local fpHalf = bestHalf
    pcall(function()
        local orig, ext = {}, {}
        a:GetActorBounds(false, orig, ext)
        if ext and ext.X then
            local h = math.max(ext.X, ext.Y, ext.Z)
            if h > 1 and h < 500 then fpHalf = h end
        end
    end)
    local s = (fpHalf and fpHalf > 1) and math.max(0.20, math.min(1.15, worldHalf / fpHalf)) or 1.0
    local base = levelHold(char)
    base.Scale3D = { X = s, Y = s, Z = s }
    a:K2_AttachToComponent(survivor.handMesh(char), FName("hand_r"), 2, 2, 2, false)
    a:K2_SetActorRelativeTransform(base, false, {}, true)
    if spec.kind == "vac" and valid(a.NS_Extractor2_core) and not a.NS_Extractor2_core.bHiddenInGame then
        pcall(function() a.NS_Extractor2_core:Activate(true) end)
    end
    return a, base, body and {actor=a,mesh=body,scale=s,kind=spec.kind}
end

-- Native Anchor sphere visuals (from BP_HandManifestation_Anchor bytecode: exact 5 material slots + ambient Niagara + colored glow)
local ANCHOR_MATS = {
    [0] = { -- Stable (gold/amber)
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/M_Anchor_Stable_Body.M_Anchor_Stable_Body",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/M_Anchor_Stable_Glow.M_Anchor_Stable_Glow",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/M_Anchor_Stable_Body.M_Anchor_Stable_Body",
        "/Game/BaseArt/MasterMaterials/M_Invisible_Masked.M_Invisible_Masked",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/M_Anchor_Stable_Glass.M_Anchor_Stable_Glass",
    },
    [1] = { -- Unstable (crimson/red)
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Unstable_Body.MI_Anchor_Unstable_Body",
        "/Game/BaseArt/MasterMaterials/M_Invisible_Masked.M_Invisible_Masked",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Unstable_Body.MI_Anchor_Unstable_Body",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Glass_Unstable.MI_Anchor_Glass_Unstable",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Glass_Unstable.MI_Anchor_Glass_Unstable",
    },
    [2] = { -- Corrupted (purple/violet)
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Corrupt_Body.MI_Anchor_Corrupt_Body",
        "/Game/BaseArt/MasterMaterials/M_Invisible_Masked.M_Invisible_Masked",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Corrupt_Body.MI_Anchor_Corrupt_Body",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Glass_Corrupt.MI_Anchor_Glass_Corrupt",
        "/Game/Gameplay/Inventory/Items/Resources/Anchor/AnchorBlue/MI_Anchor_Glass_Corrupt.MI_Anchor_Glass_Corrupt",
    },
}
local ANCHOR_VFX = {
    [0] = "/Game/VFX/Gameplay/Items/Resources/Anchor/NS_Anchor_Ambient_Stable.NS_Anchor_Ambient_Stable",
    [1] = "/Game/VFX/Gameplay/Items/Resources/Anchor/NS_Anchor_Ambient_Unstable.NS_Anchor_Ambient_Unstable",
    [2] = "/Game/VFX/Gameplay/Items/Resources/Anchor/NS_Anchor_Ambient_Corrupt.NS_Anchor_Ambient_Corrupt",
}
-- Exact LinearColor values from BP_HandManifestation_Anchor:SetupAnchorLight bytecode!
local ANCHOR_LIGHT = {
    [0] = { R = 0.298, G = 0.0941, B = 0.0,    A = 1.0 }, -- Stable (warm amber/gold)
    [1] = { R = 0.298, G = 0.0,    B = 0.0,    A = 1.0 }, -- Unstable (crimson red)
    [2] = { R = 0.298, G = 0.0,    B = 0.1199, A = 1.0 }, -- Corrupted (violet/magenta)
}

local function anchorInfo(arch)
    if not (arch and arch:find("IA_Resource_Anchor_", 1, true)) then return nil end
    local atype = arch:find("Corrupt", 1, true) and 2 or (arch:find("Unstable", 1, true) and 1 or 0)
    local asize = arch:find("_S$", 1) and 0 or (arch:find("_L$", 1) and 2 or 1)
    return atype, asize
end

local function styleAnchorMirror(char, m, atype, asize)
    if not valid(m.actor) then return end
    local smc = m.actor.StaticMeshComponent
    if valid(smc) then
        local mats = ANCHOR_MATS[atype] or ANCHOR_MATS[0]
        for i = 1, #mats do
            local mat = loadObj(mats[i])
            if valid(mat) then pcall(function() smc:SetMaterial(i - 1, mat) end) end
        end
        pcall(function() smc:SetScalarParameterValueOnMaterials(FName("FPFOVBlend"), 0.0) end)
    end
    if valid(NIAGARA_C) then
        local sys = loadObj(ANCHOR_VFX[atype] or ANCHOR_VFX[0])
        if valid(sys) then
            pcall(function()
                local nc = m.actor:AddComponentByClass(NIAGARA_C, false, IDENT, false)
                if valid(nc) then
                    nc:K2_AttachToComponent(m.actor.RootComponent, FName("None"), 2, 2, 2, false)
                    nc:SetAsset(sys, true)
                    nc:SetVariableFloat(FName("FOV"), 0.0)
                    nc:SetIntParameter(FName("User.ObjectCount"), asize == 2 and 8 or (asize == 1 and 2 or 1))
                    nc:SetFloatParameter(FName("User.maxSize"), asize == 2 and 0.7 or (asize == 1 and 0.5 or 0.4))
                    nc:SetFloatParameter(FName("User.sourceSize"), asize == 2 and 6.0 or (asize == 1 and 12.0 or 0.1))
                    nc:Activate(true)
                end
            end)
        end
    end
    if not valid(m.light) then
        local la = spawn(char, "/Script/Engine.PointLight")
        if valid(la) then
            pcall(function()
                local lc = la.LightComponent
                lc:SetMobility(2)
                lc.bUseInverseSquaredFalloff = false
                lc.LightFalloffExponent = 2.0
                lc:SetLightColor(ANCHOR_LIGHT[atype] or ANCHOR_LIGHT[0], true)
                lc:SetIntensity(asize == 2 and 45.0 or (asize == 1 and 35.0 or 25.0))
                lc:SetAttenuationRadius(asize == 2 and 700.0 or (asize == 1 and 600.0 or 400.0))
            end)
            m.light = la
            m.anchorLight = true
        end
    end
end

local function build(char, st, remote)
    local arch, size, on, kind, parts = st:match("^([^|]*)|(%d+)|(%d)|(%a+)|(.*)$")
    local m = { char = char, state = st, tint = remote.tint, arch = arch, size = tonumber(size), on = on == "1", kind = kind, parts = {} }
    -- Gas pump nozzle (both Garage & Zone) is rendered via the REAL stretching-hose world nozzle actor in stations_fx.lua!
    if arch and arch:find("Gas.*Handle") then
        pcall(survivor.hold, char, "one")
        return m
    end

    -- Animated tools (Scrapper, Vacuum, Breaker, Blowtorch): spawn the REAL native BP_Tool_Target_*_C actor!
    local spec = nativeToolSpec(arch)
    if spec then
        local a, base, grip = spawnNativeTool(char, spec, parts, remote.tint)
        if valid(a) then
            m.actor = a
            m.parts[1]=a
            m.base = base
            m.nativeTool = true
            m.nativeKind = spec.kind
            m.nativeActive = false
            m.gripped = grip and survivor.handMesh(char):IsA(StaticFindObject("/Script/Engine.PoseableMeshComponent"))
            pcall(survivor.hold, char, (spec.kind == "heal") and "one" or "two", grip)
            return m
        end
    end

    -- Non-animated items/tools (Prybar, Flashlights, Flares, Car Parts, Resources): clean StaticMeshActor mirror
    -- The medkit's open pouch and dressing are separate on the FP rig.
    -- Use the assembled pouch even if the bandage happens to sort first.
    if arch=="IA_Tool_MedPack" then
        parts="/Game/Gameplay/Inventory/Items/Tools/MedPack/SM_Tool_MedPack_01.SM_Tool_MedPack_01@0,0,0,0,0,0,1,1,1,1"
    end
    for p, t in parts:gmatch("([^;@]+)@([^;]+)") do
        local world = #m.parts == 0 and os.getenv("PT_MUTATE") ~= "noworldmesh" and worldMesh(p)
        local a = meshActor(char, world or p)
        if a then
            local v = {}
            for n in t:gmatch("[^,]+") do v[#v + 1] = tonumber(n) end
            if #m.parts == 0 then
                if m.size == 1 then
                    a:K2_AttachToComponent(char.RootComponent, FName("None"), 2, 2, 2, false)
                    -- Car parts can have their pivot at the hinge or vehicle origin.
                    -- Carry across the body and keep the near face within arm reach.
                    local bounds=a.StaticMeshComponent.StaticMesh:GetBounds()
                    local o,e=bounds.Origin,bounds.BoxExtent
                    local atype, asize = anchorInfo(arch)
                    if atype ~= nil then
                        -- SM_Anchor_02 raw mesh is oversized with default WorldGridMaterial; scale to real world orb size & hug from sides!
                        local sc = asize == 2 and 0.52 or (asize == 0 and 0.38 or 0.45)
                        local rad = math.max(e.X, e.Y, e.Z) * sc
                        local nearA = math.max(24, 34 - rad * 0.4)
                        a:K2_SetActorRelativeTransform({
                            Rotation = IDENT.Rotation,
                            Translation = { X = nearA + rad - o.X * sc, Y = -o.Y * sc, Z = 10 - o.Z * sc },
                            Scale3D = { X = sc, Y = sc, Z = sc },
                        }, false, {}, true)
                        m.carry = { x = nearA + rad * 0.85, y = math.min(rad * 0.92, 24), z = 10, side = true }
                    else
                        local turn=e.X>e.Y
                        local depth,width=math.min(e.X,e.Y),math.max(e.X,e.Y)
                        local near=math.max(21,40-depth)
                        if arch:find("Body_Door",1,true) then near=math.max(19,32-depth) end
                        local z=math.max(-6,15-e.Z*.36)
                        if arch:find("Body_Panel",1,true) then z=math.max(-2,18-e.Z*.35) end
                        local half=math.sqrt(.5)
                        a:K2_SetActorRelativeTransform({
                            Rotation=turn and {X=0,Y=0,Z=half,W=half} or IDENT.Rotation,
                            Translation={X=near+depth-(turn and -o.Y or o.X),Y=-(turn and o.X or o.Y),Z=z-o.Z},
                            Scale3D=IDENT.Scale3D
                        },false,{},true)
                        local grip={x=near+math.min(depth,8),y=math.min(width-2,29),z=z+math.min(e.Z,18)}
                        if arch:find("Body_Door",1,true) then
                            -- Door bounds include the mirror. Hold the window sill with both hands inside the frame.
                            grip.x=near+math.min(depth*.72,14)
                            grip.y=math.min(width-4,24)
                            grip.z=z+math.min(e.Z*.28,16)
                        elseif arch:find("Body_Panel",1,true) then
                            grip.x=near+math.min(depth*.55,5)
                            grip.y=math.min(width-2,31)
                            grip.z=z+e.Z-1
                        elseif arch:find("Wheel",1,true) then
                            grip.x,grip.y,grip.z,grip.side=near+depth*.85,width*.82,z+e.Z*.2,true
                        elseif arch:find("Storage",1,true) then
                            grip.x,grip.y,grip.z,grip.side=near+depth*.65,width*.88,z+e.Z*.25,true
                        end
                        m.carry=grip
                    end
                else
                    a:K2_AttachToComponent(survivor.handMesh(char), FName("hand_r"), 2, 2, 2, false)
                    if os.getenv("PT_MUTATE") ~= "nograsp" then
                        local kml = UEHelpers.GetKismetMathLibrary()
                        local rel = { Translation = { X = v[1], Y = v[2], Z = v[3] }, Rotation = { X = v[4], Y = v[5], Z = v[6], W = v[7] }, Scale3D = { X = v[8], Y = v[9], Z = v[10] } }
                        m.base = world and levelHold(char) or kml:ComposeTransforms(rel, kml:InvertTransform(GRIP))
                        m.anchor = survivor.toolAnchor(char, world or p)
                        if m.anchor then m.base = survivor.pivot(m.anchor) end
                        if world then m.base.Scale3D = { X = 1, Y = 1, Z = 1 } end
                        a:K2_SetActorRelativeTransform(m.base, false, {}, true)
                    end
                end
            else
                a:K2_AttachToActor(m.parts[1], FName("None"), 2, 2, 2, false)
                a:K2_SetActorRelativeTransform({ Translation = { X = v[1], Y = v[2], Z = v[3] }, Rotation = { X = v[4], Y = v[5], Z = v[6], W = v[7] },
                    Scale3D = { X = v[8], Y = v[9], Z = v[10] } }, false, {}, true)
            end
            tint.mesh(a.StaticMeshComponent, remote.tint)
            m.parts[#m.parts + 1] = a
            if world then break end
        end
    end
    m.actor = m.parts[1]
    if valid(m.actor) then
        local atype, asize = anchorInfo(arch)
        if atype ~= nil then
            styleAnchorMirror(char, m, atype, asize)
        end
        local c=m.actor.StaticMeshComponent
        if arch=="IA_Tool_Toggle_Flashlight_Camping" then
            -- Cooked slot order differs from glTF primitive order.
            if not m.on then
                local lens,chrome
                for i=0,c:GetNumMaterials()-1 do
                    local mat=c:GetMaterial(i)
                    local name=valid(mat) and mat:GetFullName() or ""
                    if name:find("Camping_Emissive",1,true) then lens=i end
                    if name:find("Camping_Chrome",1,true) then chrome=mat end
                end
                if lens and chrome then c:SetMaterial(lens,chrome) end
            end
        elseif arch=="IA_Tool_Toggle_Flashlight_Bio" then
            -- Same material and slot as BP_WorldItem_Biolantern.
            local name="/Game/VFX/Gameplay/Items/Lights/BioLantern/M_BioBulb.M_BioBulb"
            local bulb=c:CreateDynamicMaterialInstance(4,loadObj(name),FName("PTBioBulb"))
            m.bioBulb = bulb
            if valid(bulb) then bulb:SetScalarParameterValue(FName("light_on"),m.on and 1 or 0) end
        end
    end
    if m.on then
        itemlight.visuals(m.actor, m.arch)
        if not m.arch:find("IA_Tool_Throw_Flare", 1, true) then
            local a = spawn(char, m.kind == "point" and "/Script/Engine.PointLight" or "/Script/Engine.SpotLight")
            if valid(a) then
                local lc = a.LightComponent
                lc:SetMobility(2)
                local bio = m.arch == "IA_Tool_Toggle_Flashlight_Bio"
                lc:SetLightColor(bio and { R = 1, G = 0.165, B = 0.888, A = 1 } or { R = 1, G = 0.77, B = 0.75, A = 1 }, true)
                if not itemlight.beam(lc, m.arch) then
                    if bio then
                        lc.bUseInverseSquaredFalloff = false; lc.LightFalloffExponent = 2
                        lc:SetIntensity(100); lc:SetAttenuationRadius(2000); lc:SetOuterConeAngle(75)
                    elseif m.kind == "point" then
                        lc:SetIntensity(m.arch=="IA_Tool_Toggle_Flashlight_Camping" and 1400 or 20000); lc:SetAttenuationRadius(800)
                    else
                        lc:SetIntensity(80000); lc:SetAttenuationRadius(1350); lc:SetOuterConeAngle(36)
                    end
                end
                if bio then m.bioBaseIntensity = lc.Intensity or 100 end
                m.light = a
            end
        end
    end
    if m.size == 1 then pcall(survivor.hold, char, "two", nil, m.carry)
    elseif valid(m.actor) then pcall(survivor.hold, char, "one", nil, m.anchor) end
    return m
end

-- Strictly ONE-SHOT impact bursts & one-shot sounds ONLY! (All continuous/looping VFX & audio run natively inside BP_Tool_Target_*!)
local ONESHOT_ASSETS = {
    cutterSmoke="/Game/VFX/Gameplay/Items/Cutter/NS_cutterSmokePop.NS_cutterSmokePop",
    cutterGel="/Game/VFX/Gameplay/Items/Cutter/NS_cutterBubble.NS_cutterBubble",
    cutterBlast="/Game/VFX/Gameplay/Items/Cutter/NS_ItemHarvester_Cutter_Explosion.NS_ItemHarvester_Cutter_Explosion",
    shot1="/Game/WwiseAudio/Events/Tools/cutter/sfx_tool_cutter_shoot.sfx_tool_cutter_shoot",
    shot2="/Game/WwiseAudio/Events/Tools/cutter/v2/sfx_tool_cutter2_shoot.sfx_tool_cutter2_shoot",
    blast1="/Game/WwiseAudio/Events/Tools/cutter/sfx_tool_cutter_explode.sfx_tool_cutter_explode",
    blast2="/Game/WwiseAudio/Events/Tools/cutter/v2/sfx_tool_cutter2_explode.sfx_tool_cutter2_explode",
    pry_vfx    = "/Game/VFX/Items/Tools/Unlocker/NS_Unlocker_Impact_Sparks.NS_Unlocker_Impact_Sparks",
    pry_hit    = "/Game/WwiseAudio/Events/Tools/prybar/sfx_tool_prybar_hit_metal_heavy.sfx_tool_prybar_hit_metal_heavy",
    hammer_vfx = "/Game/VFX/Gameplay/Items/Breaker/NS_breakerImpact.NS_breakerImpact",
    hammer_hit = "/Game/WwiseAudio/Events/Tools/impacthammer/obj_item_int_impacthammer_thrust.obj_item_int_impacthammer_thrust",
    heal_vfx   = "/Game/VFX/Items/Tools/Healer/NS_Healer_Spark.NS_Healer_Spark",
    flare_sfx  = "/Game/WwiseAudio/Events/Tools/flare/sfx_tool_flare_light.sfx_tool_flare_light",
    flare_vfx  = "/Game/VFX/Gameplay/Items/Flare/NS_strikeSparks.NS_strikeSparks",
    flash_on   = "/Game/WwiseAudio/Events/Tools/lantern/sfx_tool_crude_flashlight_start.sfx_tool_crude_flashlight_start",
    flash_off  = "/Game/WwiseAudio/Events/Tools/lantern/sfx_tool_crude_flashlight_stop.sfx_tool_crude_flashlight_stop",
    paint_vfx  = "/Game/VFX/Items/Car/Cosmetic/Paint/NS_Cosmetic_PaintSpray.NS_Cosmetic_PaintSpray",
    paint_on   = "/Game/WwiseAudio/Events/Props/props_interactables/props_int_sprayCan_start.props_int_sprayCan_start",
    paint_off  = "/Game/WwiseAudio/Events/Props/props_interactables/props_int_sprayCan_stop.props_int_sprayCan_stop",
    decal_use  = "/Game/WwiseAudio/Events/Tools/decal/sfx_tool_decal_use.sfx_tool_decal_use",
    decal_on   = "/Game/WwiseAudio/Events/Tools/decal/sfx_tool_decal_on.sfx_tool_decal_on",
}
local fxCache = {}
local function loadAssetCached(key)
    local p = ONESHOT_ASSETS[key]
    if not p then return nil end
    local c = fxCache[p]
    if valid(c) then return c end
    local o = loadObj(p)
    if valid(o) then fxCache[p] = o; return o end
    return nil
end
local function playSFXAt(ctx, key, loc)
    pcall(function()
        local ak = StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics")
        local ev = loadAssetCached(key)
        if valid(ak) and valid(ev) and valid(ctx) then
            ak:PostEventAtLocation(ev, loc, { Pitch = 0, Yaw = 0, Roll = 0 }, "", ctx)
        end
    end)
end
local function spawnVFXAt(ctx, key, loc, rot)
    pcall(function()
        local nfl = StaticFindObject("/Script/Niagara.Default__NiagaraFunctionLibrary")
        local sys = loadAssetCached(key)
        if valid(nfl) and valid(sys) and valid(ctx) then
            nfl:SpawnSystemAtLocation(ctx, sys, loc, rot or { Pitch = 0, Yaw = 0, Roll = 0 }, { X = 1, Y = 1, Z = 1 }, true, true, 0, true)
        end
    end)
end
local function charForId(pid)
    for _, c in ipairs(others) do
        if valid(c) and ids[c:GetFullName()] == pid then return c end
    end
    return nil
end
local function mirrorForId(pid)
    local c = charForId(pid)
    return valid(c) and mirrors[c:GetFullName()] or nil
end

-- BP_ToolSpawn_CutterShot simulates its Collider independently of the
-- actor root. Mirror its path only: the native Detonate also deals damage.
local cutters={IA_Tool_Target_ItemHarvest_Cutter_T1=1,IA_Tool_Target_ItemHarvest_Cutter_T2=2}
local ballPath="/Game/Gameplay/Inventory/Items/Tools/Cutter/SM_Tool_ItemHarvester_Cutter_Ball_01.SM_Tool_ItemHarvester_Cutter_Ball_01"
local shots,replicas,serial={},{},0
local function removeShot(key)
    local s=replicas[key]
    if s and valid(s.actor) then
        mirrorActors[s.actor:GetAddress()]=nil
        s.actor:K2_DestroyActor()
    end
    replicas[key]=nil
end
local function publishShot(s,phase)
    local l,r=s.loc,s.rot
    net.send("g.hands.shot",string.format("%d|%d|%s|%.1f|%.1f|%.1f|%.1f|%.1f",
        s.id,s.tier,phase,l.X,l.Y,l.Z,r.Pitch,r.Yaw))
end
local function captureShot(a,tier)
    if not valid(a) or not valid(a.Collider) then return end
    local key=a:GetAddress()
    if shots[key] then return end
    serial=serial%1000000+1
    local s={actor=a,tier=tier,id=serial,next=0,start=os.clock(),
        loc=a.Collider:K2_GetComponentLocation(),rot=a.Collider:K2_GetComponentRotation()}
    shots[key]=s
    publishShot(s,"fire")
end
local function sampleShots(now)
    local tier=cutters[held.arch]
    if tier and valid(held.actor) and now>=(held.nextShot or 0) then
        held.nextShot=now+.06
        local list=held.actor.BP_shots
        if list then list:ForEach(function(_,ref) captureShot(ref:get(),tier) end) end
    end
    for key,s in pairs(shots) do
        local a=s.actor
        if not valid(a) or not valid(a.Collider) or now-s.start>30 then
            if not s.done then publishShot(s,"drop") end
            shots[key]=nil
        elseif not s.done and now>=s.next then
            local c=a.Collider
            s.loc,s.rot=c:K2_GetComponentLocation(),c:K2_GetComponentRotation()
            local stuck=valid(a.HitParent) or not a.SM_Tool_ItemHarvester_Cutter_Ball_01:IsVisible()
            -- Refresh stationary gel at low frequency, follow moving targets.
            if not stuck or not s.last or now-s.sent>.5 or
                math.abs(s.loc.X-s.last.X)+math.abs(s.loc.Y-s.last.Y)+math.abs(s.loc.Z-s.last.Z)>.5 then
                publishShot(s,stuck and "stick" or "fly")
                s.last,s.sent=stuck and s.loc or nil,now
            end
            s.next=now+(stuck and .1 or .04)
        end
    end
end
net.share("g.hands.shot",function(_,data,from)
    if not safety.active() or #data>128 then return end
    local id,tier,phase,x,y,z,p,yaw=data:match("^(%d+)|([12])|(%a+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)|([%d%.%-]+)$")
    if not id then return end
    x,y,z,p,yaw=tonumber(x),tonumber(y),tonumber(z),tonumber(p),tonumber(yaw)
    if not (x and y and z and p and yaw) or math.max(math.abs(x),math.abs(y),math.abs(z))>1e7 then return end
    if os.getenv("PT_MUTATE")=="projectiles" then log("PT|shot %s %s %s",tier,id,phase) end
    local key=from..":"..id
    local s=replicas[key]
    local char=charForId(from)
    local loc,rot={X=x,Y=y,Z=z},{Pitch=p,Yaw=yaw,Roll=0}
    if phase=="drop" then removeShot(key); return end
    if not valid(char) then return end
    if phase=="boom" then
        removeShot(key)
        spawnVFXAt(char,"cutterBlast",loc,rot)
        playSFXAt(char,"blast"..tier,loc)
        return
    end
    if phase=="fire" then
        if s then return end
        local count=0
        for _,shot in pairs(replicas) do if shot.from==from then count=count+1 end end
        if count>=32 then return end
        local a=meshActor(char,ballPath)
        if not valid(a) then return end
        local m=mirrorForId(from)
        if m and cutters[m.arch] and valid(m.actor) then
            local c=m.actor.StaticMeshComponent
            loc=c:DoesSocketExist(FName("VFX")) and c:GetSocketLocation(FName("VFX"))
                or UEHelpers.GetKismetMathLibrary():TransformLocation(m.actor:GetTransform(),{X=tier=="2" and 83 or 61,Y=0,Z=0})
        end
        a:K2_SetActorLocationAndRotation(loc,rot,false,{},true)
        s={actor=a,from=from}
        replicas[key]=s
        spawnVFXAt(char,"cutterSmoke",loc,rot)
        playSFXAt(char,"shot"..tier,loc)
    elseif not s or not valid(s.actor) then return end
    if phase=="stick" and not s.stuck then
        s.stuck=true
        s.actor.StaticMeshComponent:SetVisibility(false,false)
        local sys=loadAssetCached("cutterGel")
        if valid(sys) then
            local gel=s.actor:AddComponentByClass(NIAGARA_C,false,IDENT,false)
            if valid(gel) then
                gel:K2_AttachToComponent(s.actor.RootComponent,FName("None"),2,2,2,false)
                gel:SetAsset(sys,true)
                gel:Activate(true)
            end
        end
    end
    s.arrived=false
    s.at,s.origin,s.target,s.rot=os.clock(),s.actor:K2_GetActorLocation(),loc,rot
end,true)
local function updateShots(now)
    for key,s in pairs(replicas) do
        if not valid(s.actor) or not s.at or now-s.at>2 then removeShot(key)
        elseif not s.arrived then
            local t=math.min(1,(now-s.at)/(s.stuck and .025 or .04))
            local a,b=s.origin,s.target
            s.actor:K2_SetActorLocationAndRotation({X=a.X+(b.X-a.X)*t,Y=a.Y+(b.Y-a.Y)*t,Z=a.Z+(b.Z-a.Z)*t},s.rot,false,{},true)
            s.arrived=t==1
        end
    end
end

-- Exact one-shot impact spark & hit sound at real world hit point (Prybar / ImpactHammer / Blowtorch spark)
net.share("g.hands.hit", function(_, data, from)
    if not safety.active() then return end
    local kind, x, y, z, nx, ny, nz = data:match("^([^|]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)|([%-%.%d]+)$")
    if not kind then return end
    local c = charForId(from) or ownChar()
    if not valid(c) then return end
    local loc = { X = tonumber(x), Y = tonumber(y), Z = tonumber(z) }
    local kml = UEHelpers.GetKismetMathLibrary()
    local rot = kml:MakeRotFromX({ X = tonumber(nx), Y = tonumber(ny), Z = tonumber(nz) })
    if kind == "pry" then
        spawnVFXAt(c, "pry_vfx", loc, rot)
        playSFXAt(c, "pry_hit", loc)
    elseif kind == "hammer" then
        spawnVFXAt(c, "hammer_vfx", loc, rot)
        spawnVFXAt(c, "pry_vfx", loc, rot)
        playSFXAt(c, "hammer_hit", loc)
        local m = mirrorForId(from)
        if m and m.nativeTool and m.nativeKind == "hammer" and valid(m.actor) then
            pcall(function() m.actor:DoEarlyReleaseSuccess() end)
        end
    elseif kind == "heal" then
        spawnVFXAt(c, "heal_vfx", loc, rot)
    end
end,true)

-- Continuous tool action: drives native BP_Tool_Target_* animations directly (Scrapper / Vacuum / Hammer / Blowtorch / Paint / Decal)
net.share("g.hands.act", function(_, data, from)
    if not safety.active() then return end
    local kind, onStr, x, y, z = data:match("^([^|]+)|([012])|?([%-%.%d]*)|?([%-%.%d]*)|?([%-%.%d]*)$")
    if not kind then return end
    local on = onStr == "1"
    local m = mirrorForId(from)
    local c = charForId(from)
    if kind == "paint" or kind == "decal" then
        local loc = (m and valid(m.actor)) and m.actor:K2_GetActorLocation() or (valid(c) and c:K2_GetActorLocation())
        if kind == "decal" then
            if loc and valid(c) then
                if onStr == "1" then playSFXAt(c, "decal_use", loc)
                elseif onStr == "2" then playSFXAt(c, "decal_on", loc) end
            end
            return
        end
        if on then
            if m and valid(m.actor) then
                local r, g, b = tonumber(x) or 0.9, tonumber(y) or 0.9, tonumber(z) or 0.9
                pcall(function()
                    if not valid(m.sprayComp) then
                        local sys = loadAssetCached("paint_vfx")
                        if valid(sys) and valid(NIAGARA_C) then
                            local nc = m.actor:AddComponentByClass(NIAGARA_C, false, IDENT, false)
                            if valid(nc) then
                                nc:K2_AttachToComponent(m.actor.RootComponent, FName("None"), 0, 0, 0, false)
                                nc:K2_SetRelativeLocation({ X = 0, Y = 0, Z = 16 }, false, {}, false)
                                nc:SetAsset(sys, true)
                                m.sprayComp = nc
                            end
                        end
                    end
                    if valid(m.sprayComp) then
                        local col = { R = r, G = g, B = b, A = 1.0 }
                        pcall(function() m.sprayComp:SetColorParameter(FName("PaintColor"), col) end)
                        pcall(function() m.sprayComp:SetNiagaraVariableLinearColor("PaintColor", col) end)
                        m.sprayComp:Activate(false)
                    end
                end)
                if not m.sprayOn and loc and valid(c) then
                    m.sprayOn = true
                    playSFXAt(c, "paint_on", loc)
                end
            end
        else
            if m then
                if valid(m.sprayComp) then pcall(function() m.sprayComp:Deactivate() end) end
                if m.sprayOn and loc and valid(c) then
                    m.sprayOn = false
                    playSFXAt(c, "paint_off", loc)
                end
            end
        end
        return
    end
    local hasPos = (x ~= "" and y ~= "" and z ~= "")
    local loc = hasPos and { X = tonumber(x), Y = tonumber(y), Z = tonumber(z) } or nil
    if on then
        if kind=="pry" then return end
        local cur = activeFX[from]
        activeFX[from] = { kind = kind, pos = loc or (cur and cur.pos) or nil, active = true, at = os.clock(), lastSpark = cur and cur.lastSpark or 0 }
        if m and m.nativeTool then
            startNativeTool(m, kind, loc)
        end
    else
        activeFX[from] = nil
        if m and m.nativeTool then
            stopNativeTool(m, false)
        end
    end
end,true)

local function follow(char, m, pid)
    if valid(m.light) then
        if m.anchorLight and valid(m.actor) then
            m.light:K2_SetActorLocation(m.actor:K2_GetActorLocation(), false, {}, true)
        else
            local head = char.Mesh:GetSocketLocation(FName("head"))
            local emitter = m.arch=="IA_Tool_Toggle_Flashlight_Bio" and {X=0,Y=0,Z=40}
                or m.arch=="IA_Tool_Toggle_Flashlight_Camping" and {X=37,Y=0,Z=.4}
                or m.arch=="IA_Tool_Toggle_Flashlight" and {X=0,Y=0,Z=26}
            local aim = (survivor.aimOf and survivor.aimOf(char)) or char:GetBaseAimRotation()
            local f = UEHelpers.GetKismetMathLibrary():GetForwardVector(aim)
            local loc={ X = head.X + f.X * 30, Y = head.Y + f.Y * 30, Z = head.Z + f.Z * 30 }
            if emitter and valid(m.actor) then loc=UEHelpers.GetKismetMathLibrary():TransformLocation(m.actor:GetTransform(),emitter) end
            m.light:K2_SetActorLocationAndRotation(loc, aim, false, {}, true)
        end
    end
    local fx = pid and activeFX[pid]
    if fx and fx.kind~=m.nativeKind then fx=nil end
    local now = os.clock()
    -- BioLantern glow-rod cool-down fade: matches BP_Tool_Toggle_Biolantern's native 2.0 s `off` timeline (SetPlayRate(0.5))
    -- instead of snapping `light_on` from 1 -> 0 instantaneously when the partner turns it off!
    if m.bioFadeAt then
        local u = math.max(0, 1 - (now - m.bioFadeAt) / 2.0)
        local glow = u * u
        if valid(m.bioBulb) then pcall(function() m.bioBulb:SetScalarParameterValue(FName("light_on"), glow) end) end
        if valid(m.light) then
            local lc = m.light.LightComponent
            if valid(lc) then pcall(function() lc:SetIntensity((m.bioBaseIntensity or 100) * glow) end) end
        end
        if u <= 0 then
            m.bioFadeAt = nil
            if valid(m.light) then
                mirrorActors[m.light:GetAddress()] = nil
                pcall(function() m.light:K2_DestroyActor() end)
                m.light = nil
            end
        end
    end

    -- Native BP_Tool_Target_* actor: keep tool aimed cleanly forward from hand_r, tick native SpinMesh & watchdog cleanup
    if m.nativeTool and valid(m.actor) then
        local dt = math.min(.1, now - (m.heatAt or now))
        m.heatAt = now
        if m.heat then
            m.heatAt=now
            for i,curve in ipairs({m.actor.lightAnim,m.actor.Timeline_0}) do
                if valid(curve) then
                    if curve:IsPlaying() then curve:Stop() end
                    local t=curve:GetPlaybackPosition()
                    local goal=math.min(curve:GetTimelineLength(),m.heat[i])
                    if math.abs(goal-t)>.0001 then
                        curve:SetPlaybackPosition(t+(goal-t)*(1-math.exp(-32*dt)),false,true)
                    elseif goal~=t then curve:SetPlaybackPosition(goal,false,true) end
                end
            end
        end
        if not m.gripped then pcall(function()
            local aim = (survivor.aimOf and survivor.aimOf(char)) or char:GetBaseAimRotation()
            local pitch = math.max(-30, math.min(35, aim.Pitch > 180 and (aim.Pitch - 360) or aim.Pitch))
            m.actor:K2_SetActorRotation({ Pitch = pitch * 0.5, Yaw = aim.Yaw, Roll = 0 }, false)
        end) end
        if m.nativeKind == "scrap" or m.nativeKind == "scrap2" or m.nativeKind == "vac" then
            local sa = 0
            pcall(function() sa = m.actor.SpinAmount or 0 end)
            local speed=m.speedAt and now-m.speedAt<1 and m.speed or sa
            if m.nativeKind=="scrap2" then
                local t=UEHelpers.GetGameplayStatics():GetTimeSeconds(char)
                speed=math.max(speed,.125*math.max(.2,math.sin(t),math.sin((t+.5)*.25)))
            end
            if speed>.001 then
                m.actor.SpinAmount=speed
                pcall(function() m.actor:UpdateSpinningOnTick() end)
                m.actor.SpinAmount=sa
            end
        end
        if fx and fx.active then
            if now - fx.at > 15.0 then
                activeFX[pid] = nil
                stopNativeTool(m, false)
            elseif not m.nativeActive then
                startNativeTool(m, fx.kind, fx.pos)
            elseif fx.pos and (m.nativeKind == "scrap" or m.nativeKind == "scrap2") then
                pcall(function()
                    if valid(m.actor.NS_ItemHarvester_Smasher_Muzzle) and valid(m.actor.SpinMesh) then
                        m.actor.NS_ItemHarvester_Smasher_Muzzle:K2_SetWorldLocation(m.actor.SpinMesh:K2_GetComponentLocation(), false, {}, false)
                    end
                    if valid(m.actor.NS_ItemHarvester_Smasher_Target) then
                        m.actor.NS_ItemHarvester_Smasher_Target:K2_SetWorldLocation(fx.pos, false, {}, false)
                    end
                end)
            end
        elseif m.nativeActive then
            stopNativeTool(m, false)
        end
        return
    end

end

local function update()
    if not safety.active() then
        for k in pairs(replicas) do removeShot(k) end
        shots,held={},{}
        for k in pairs(mirrors) do dropMirror(k) end
        remotes, activeFX, mirrorActors = {}, {}, {}
        return
    end
    if os.time() >= nextScan then nextScan = os.time() + 2; others = otherChars() end
    local seen = {}
    for _, c in ipairs(others) do
        if valid(c) then
            local key = c:GetFullName()
            seen[key] = true
            local m = mirrors[key]
            if (ids[key] or -1) < 0 then ids[key] = net.idOf(c) end
            local remote = remoteOf(ids[key])
            -- A removed pawn or a failed attachment must never leave a free
            -- standing copy of a carried panel. Reports refresh every 3 s.
            if m and m.carry and (not valid(m.actor) or not valid(m.actor:GetAttachParentActor())
                or m.actor:GetAttachParentActor():GetAddress()~=c:GetAddress()) then
                dropMirror(key)
                m=nil
            end
            if remote.state == "" or os.time()-remote.at>12 then
                if m then dropMirror(key) end
            else
                if m and (m.state ~= remote.state or m.tint ~= remote.tint) then
                    local prevOn, prevArch = m.on, m.arch
                    local newArch, _, newOnS = remote.state:match("^([^|]+)|([^|]+)|([^|]+)|")
                    local newOn = newOnS == "1"
                    -- BioLantern toggle OFF: keep existing mirror & M_BioBulb so its rods cool down smoothly over 2.0 s!
                    if prevArch=="IA_Tool_Target_Vacuum_T2" and newArch==prevArch and m.tint==remote.tint and valid(m.actor) then
                        m.state,m.on=remote.state,newOn
                    elseif prevArch == "IA_Tool_Toggle_Flashlight_Bio" and newArch == prevArch and m.tint == remote.tint and prevOn and not newOn and valid(m.actor) then
                        m.state = remote.state
                        m.on = false
                        m.bioFadeAt = os.clock()
                        playSFXAt(c, "flash_off", c:K2_GetActorLocation())
                    else
                        dropMirror(key); m = nil
                        m = build(c, remote.state, remote); mirrors[key] = m
                        if prevArch==m.arch and not prevOn and m.on and m.arch:find("IA_Tool_Throw_Flare",1,true) then
                            local loc=valid(m.actor) and m.actor:K2_GetActorLocation() or c:K2_GetActorLocation()
                            playSFXAt(c,"flare_sfx",loc)
                            spawnVFXAt(c,"flare_vfx",loc)
                        end
                        if prevArch == m.arch and prevOn ~= m.on and (m.arch:find("Flashlight", 1, true) or m.arch:find("Lantern", 1, true)) then
                            playSFXAt(c, m.on and "flash_on" or "flash_off", c:K2_GetActorLocation())
                        end
                    end
                elseif not m then
                    m = build(c, remote.state, remote); mirrors[key] = m
                    log("PT|hands mirror %s %s", key:match("[^.]+$"), remote.state:sub(1, 160))
                end
            end
        end
    end
    for key in pairs(mirrors) do if not seen[key] then dropMirror(key) end end
end

-- Only animation timelines can drive a pose. Input events also fire when
-- an action is rejected or just switches a light, so never animate from them.
local tracks={
    [PRYBAR]={"nonLockSwing","SpinTimeline","UseTimeline","CancelUseTimeline"},
    IA_Tool_Food={"TL_Apply","reverse"},
    IA_Tool_MedPack={"TL_Apply",mesh="SM_Tool_Medpack_01"},
    IA_Tool_Shoot_Flare_Gun={"Timeline_0","Timeline_1"},
    IA_Tool_Shoot_Flare_Gun_Bio={"Timeline_0","Timeline_1",key="FlareGun_01_Bio"},
    IA_Tool_Target_ItemHarvest_Cutter_T1={"kick","UseTimeline","spinDown","abortTimeline"},
    IA_Tool_Target_ItemHarvest_Cutter_T2={"kick","UseTimeline","spinDown","abortTimeline"},
}
local function sampleMotion(now)
    local h=held.actor
    if not valid(h) or now<(held.nextPose or 0) then return end
    held.nextPose=now+.032
    -- Sample actual speed, including aborted starts and coasting. The
    -- receiving Blueprint integrates the rotor locally at render rate.
    if held.arch=="IA_Tool_Target_Vacuum_T2" and valid(h.lightAnim) and valid(h.Timeline_0) then
        local state=string.format("%.3f|%.3f",h.lightAnim:GetPlaybackPosition(),h.Timeline_0:GetPlaybackPosition())
        if state~=held.lastHeat or now>=(held.heatRefresh or 0) then
            net.send("g.hands.heat",state)
            held.lastHeat,held.heatRefresh=state,now+.5
        end
    end
    if held.arch:find("ItemHarvest_Scrapper",1,true) or held.arch:find("Vacuum",1,true) then
        held.nextPose=now+.08
        local spin=math.floor(math.max(0,math.min(1,h.SpinAmount or 0))*255+.5)
        if spin~=(held.spin or 0) or (spin>0 and now-held.spinAt>.5) then
            net.send("g.hands.spin",held.arch.."|"..spin)
            held.spin,held.spinAt=spin,now
        end
        return
    end
    local track=tracks[held.arch]
    if track and valid(held.mesh) then
        local mesh=track.mesh and h[track.mesh] or held.mesh
        if not valid(mesh) or not valid(mesh.StaticMesh) then return end
        local grip=survivor.contact(track.key or mesh.StaticMesh:GetFName():ToString())
        if not grip then return end
        local playing=false
        for _,name in ipairs(track) do
            local timeline=h[name]
            if valid(timeline) and timeline:IsPlaying() then playing=true; break end
        end
        if not playing and held.rest then
            if held.moving then net.send("g.hands.pose",held.arch.."|rest"); held.moving=false end
            return
        end
        local k=UEHelpers.GetKismetMathLibrary()
        local ref=(held.arch==PRYBAR and valid(h.restLoc)) and h.restLoc:K2_GetComponentToWorld() or h:GetTransform()
        local t=k:MakeRelativeTransform(mesh:K2_GetComponentToWorld(),ref)
        local pos=k:TransformLocation(t,{X=grip[1],Y=grip[2],Z=grip[3]})
        local q=t.Rotation
        if not playing then
            held.rest={pos.X,pos.Y,pos.Z,X=q.X,Y=q.Y,Z=q.Z,W=q.W}
            return
        end
        if not held.rest then return end
        local frame=k:MakeRelativeTransform(ref,h:GetTransform())
        local v,r=survivor.toolDelta(held.rest,pos,q,frame.Rotation)
        net.send("g.hands.pose",held.arch.."|"..string.format("%.2f,%.2f,%.2f,%.4f,%.4f,%.4f,%.4f",
            v[1],v[2],v[3],r.X,r.Y,r.Z,r.W))
        held.moving=true
    end
end

-- Replay the source Blueprint curves, including a reversal halfway through
-- a fade. Never fire gameplay events on the remote cosmetic actor.
net.share("g.hands.heat",function(_,payload,from)
    local m=mirrorForId(from)
    if not (m and m.arch=="IA_Tool_Target_Vacuum_T2" and valid(m.actor)) then return end
    local x,y=payload:match("^(%d+%.%d+)|(%d+%.%d+)$")
    if not x then return end
    m.heat={tonumber(x),tonumber(y)}
end,true)

net.share("g.hands.spin",function(_,payload,from)
    local arch,amount=payload:match("^([%w_]+)|(%d%d?%d?)$")
    local m=mirrorForId(from)
    if not (m and m.nativeTool and m.arch==arch and tonumber(amount)<=255) then return end
    m.speed,m.speedAt=tonumber(amount)/255,os.clock()
end,true)

-- Transient pose samples are never replayed on join or across item changes.
net.share("g.hands.pose",function(_,payload,from)
    local arch,data=payload:match("^([%w_]+)|(.+)$")
    local m=mirrorForId(from)
    if not (m and tracks[arch] and m.arch==arch and m.anchor and valid(m.char)) then return end
    if data=="rest" then survivor.toolPose(m.char); return end
    if #data>96 then return end
    local v={}
    for token in data:gmatch("[^,]+") do
        local n=tonumber(token)
        if not n or math.abs(n)>200 then return end
        v[#v+1]=n
    end
    if #v~=7 then return end
    local len=math.sqrt(v[4]^2+v[5]^2+v[6]^2+v[7]^2)
    if len<.99 or len>1.01 then return end
    survivor.toolPose(m.char,v,{X=v[4]/len,Y=v[5]/len,Z=v[6]/len,W=v[7]/len})
end,true)

-- Smooth 60 Hz tracking for native tool spin, flashlight beam, prybar motion,
-- AND Host BP_MainCharacterManager sprint/velocity isolation (so Guest running NEVER shakes Host's hand item!)
local mcmCache = nil
LoopInGameThreadWithDelay(16, function()
    if not safety.active() then return end

    -- Prevent remote guest pawn's SetCriticalMovementInformation from shaking Host's first-person hands!
    if common.netMode() == "listen" then
        local me = ownChar()
        if valid(me) then
            if not valid(mcmCache) then mcmCache = FindFirstOf("BP_MainCharacterManager_C") end
            if valid(mcmCache) then
                pcall(function()
                    local v = me:GetVelocity()
                    mcmCache.AlsVelocityRef = v
                    mcmCache["Should Sprint"] = me.ShouldSprint and true or false
                    mcmCache.MainCharacterGaitRef = me.ALS_Gait
                end)
            end
        end
    end

    local ok,err=pcall(function()
        local now=os.clock()
        sampleMotion(now)
        sampleShots(now)
        updateShots(now)
    end)
    if not ok and not held.warned then log("PT|error hand motion %s",tostring(err)); held.warned=true end
    if not next(mirrors) then return end
    for _, c in ipairs(others) do
        if valid(c) then
            local key = c:GetFullName()
            local m = mirrors[key]
            if m then pcall(follow, c, m, ids[key]) end
        end
    end
end)

-- state reports and tool use ---------------------------------------------------------------------------------------------

local lastSent, lastAt, lastTint = nil, 0, nil
local send = net.send

local function report()
    if not safety.active() then lastSent = nil; return end
    local s = localState()
    local c = ownChar(); local hand = {}
    if c then c:GetActiveHandItem(false, hand) end
    local h = hand["Hand Item"]
    local appearance = valid(h) and valid(h.Instance) and tint.spec(h.Instance) or ""
    if appearance ~= lastTint or os.time() - lastAt >= 3 then
        lastTint = appearance
        send("g.hands.tint", appearance)
    end
    if s ~= lastSent or os.time() - lastAt >= 3 then
        lastSent, lastAt = s, os.time()
        send("g.hands.s", s)
    end
end

net.share("g.hands.tint", function(_, data, from)
    if #data > 2200 then return end
    if data ~= "" and not data:match("^:p[%w_/%.-]+:t[01]:c[%w_/%.-]+$") then return end
    remoteOf(from).tint = data
end)
net.share("g.hands.s", function(_, data, from) local r = remoteOf(from); r.state, r.at = data, os.time() end)
local toolHooked = {}
local lastScrapSend = 0

local function isMirrorSelf(self)
    local ok, t = pcall(function() return self:get() end)
    return not (ok and valid(t)) or mirrorActors[t:GetAddress()] == true
end

local function hookTool(p, fn)
    if toolHooked[p] then return end
    if StaticFindObject(p):IsValid() then
        toolHooked[p] = true
        pcall(RegisterHook, p, fn)
    end
end

local function hookUse()
    -- Guard Host's first-person hand item against remote Guest sprint delegate broadcasts
    hookTool("/Game/Gameplay/Inventory/BaseItems/Hand/BP_BaseHandManifestation.BP_BaseHandManifestation_C:Hand Sprinting Start", function(self)
        if not safety.active() or common.netMode() ~= "listen" or isMirrorSelf(self) then return end
        local me = ownChar()
        if valid(me) and not me.ShouldSprint then
            local h = self:get()
            if valid(h) then common.defer(0, function() if valid(h) then pcall(function() h["Hand Sprinting Stop"](h) end) end end) end
        end
    end)

    local shot="/Game/Gameplay/Inventory/Items/Tools/Cutter/BP_ToolSpawn_CutterShot.BP_ToolSpawn_CutterShot_C:"
    hookTool(shot.."Fire",function(self)
        local tier=cutters[held.arch]
        if tier and safety.active() then captureShot(self:get(),tier) end
    end)
    hookTool(shot.."Detonate",function(self)
        local a=self:get()
        local s=shots[a:GetAddress()]
        if not s or s.done then return end
        if valid(a) and valid(a.Collider) then
            s.loc,s.rot=a.Collider:K2_GetComponentLocation(),a.Collider:K2_GetComponentRotation()
        end
        publishShot(s,"boom")
        s.done=true
    end)

    -- 1. Prybar / Unlocker: only real contacts produce sparks
    local PRY = "/Game/Gameplay/Inventory/Items/Tools/Unlocker/BP_Tool_Target_Unlocker_Basic.BP_Tool_Target_Unlocker_Basic_C:"
    hookTool(PRY .. "Trigger Hit Effects", function(self, hitP)
        if not safety.active() or isMirrorSelf(self) then return end
        local ok, hit = pcall(function() return hitP:get() end)
        if ok and hit and hit.ImpactPoint then
            local p, n = hit.ImpactPoint, hit.ImpactNormal or { X = 0, Y = 0, Z = 1 }
            send("g.hands.hit", string.format("pry|%.1f|%.1f|%.1f|%.2f|%.2f|%.2f", p.X, p.Y, p.Z, n.X, n.Y, n.Z))
        end
    end)
    -- 2. Scrapper / Plasma Scrapper: native SpinUpAnimStart / SpinDownAnimStart + target sparks on Update Impact VFXSFX
    local SCRAP = "/Game/Gameplay/Inventory/Items/Tools/Scrapper/BP_Tool_Target_ItemHarvest_Scrapper.BP_Tool_Target_ItemHarvest_Scrapper_C:"
    hookTool(SCRAP .. "SpinUpAnimStart", function(self)
        if not safety.active() or isMirrorSelf(self) then return end
        local cls = self:get():GetClass():GetFName():ToString()
        send("g.hands.act", (cls:find("T2", 1, true) and "scrap2" or "scrap") .. "|1")
    end)
    hookTool(SCRAP .. "Update Impact VFXSFX", function(self, hitLocP, hitSomethingP)
        if not safety.active() or isMirrorSelf(self) then return end
        local now = os.clock()
        if now - lastScrapSend < 0.10 then return end
        local okH, hitSomething = pcall(function() return hitSomethingP:get() end)
        if okH and hitSomething then
            local okL, l = pcall(function() return hitLocP:get() end)
            if okL and l then
                lastScrapSend = now
                local cls = self:get():GetClass():GetFName():ToString()
                send("g.hands.act", string.format("%s|1|%.1f|%.1f|%.1f", cls:find("T2", 1, true) and "scrap2" or "scrap", l.X, l.Y, l.Z))
            end
        end
    end)
    hookTool(SCRAP .. "SpinDownAnimStart", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "scrap|0") end end)

    -- 3. Vacuum: native SpinUpAnimStart / SpinDownAnimStart (drives fan, light cone, NS_Vacuum_Suck & Ak audio natively!)
    local VAC = "/Game/Gameplay/Inventory/Items/Tools/Vacuum/BP_Tool_Target_ItemHarvest_Vacuum.BP_Tool_Target_ItemHarvest_Vacuum_C:"
    hookTool(VAC .. "SpinUpAnimStart", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "vac|1") end end)
    hookTool(VAC .. "SpinDownAnimStart", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "vac|0") end end)

    -- 4. Impact Hammer: native SpinUpAnimStart / SpinDownAnimStart + real impact burst
    local HAM = "/Game/Gameplay/Inventory/Items/Tools/Breaker/BP_Tool_Target_Breaker.BP_Tool_Target_Breaker_C:"
    hookTool(HAM .. "SpinUpAnimStart", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "hammer|1") end end)
    hookTool(HAM .. "SpinDownAnimStart", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "hammer|0") end end)
    hookTool(HAM .. "Impact FX", function(self)
        if not safety.active() or isMirrorSelf(self) then return end
        local c = ownChar()
        if not valid(c) then return end
        local aim = c:GetBaseAimRotation()
        local f = UEHelpers.GetKismetMathLibrary():GetForwardVector(aim)
        local p = c:K2_GetActorLocation()
        send("g.hands.hit", string.format("hammer|%.1f|%.1f|%.1f|%.2f|%.2f|%.2f", p.X + f.X * 110, p.Y + f.Y * 110, p.Z + 45 + f.Z * 110, -f.X, -f.Y, -f.Z))
    end)

    -- 5. Blowtorch / Healer: native TorchAnimStart / TorchAnimEnd + welding sparks
    local HEAL = "/Game/Gameplay/Inventory/Items/Tools/Healer/BP_Tool_Target_Healer_Basic.BP_Tool_Target_Healer_Basic_C:"
    hookTool(HEAL .. "UsingTimeline__Spark__EventFunc", function(self)
        if not safety.active() or isMirrorSelf(self) then return end
        local t = self:get()
        local loc
        pcall(function() if valid(t.NS_Healer_Impact) then loc = t.NS_Healer_Impact:K2_GetComponentLocation() end end)
        if loc then send("g.hands.hit", string.format("heal|%.1f|%.1f|%.1f|0|0|1", loc.X, loc.Y, loc.Z)) end
    end)
    hookTool(HEAL .. "TorchAnimStart", function(self)
        if not safety.active() or isMirrorSelf(self) then return end
        local t = self:get()
        local loc
        pcall(function() if valid(t.NS_Healer_Impact) then loc = t.NS_Healer_Impact:K2_GetComponentLocation() end end)
        if loc then
            send("g.hands.act", string.format("heal|1|%.1f|%.1f|%.1f", loc.X, loc.Y, loc.Z))
        else
            send("g.hands.act", "heal|1")
        end
    end)
    hookTool(HEAL .. "TorchAnimEnd", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "heal|0") end end)

    -- 6. Spray Paint Can, Paint Stripper & Decal Tube: live 3rd-person spray Niagara cone (exact paint color!) & Wwise SFX
    local PAINT = "/Game/Gameplay/Inventory/Items/Car/Cosmetic/Paint/BP_Tool_Target_Paint.BP_Tool_Target_Paint_C:"
    hookTool(PAINT .. "OnSpinUpStarted", function(self)
        if not safety.active() or isMirrorSelf(self) then return end
        local t = self:get()
        if not valid(t) then return end
        local isDecal = false
        pcall(function() isDecal = t.IsDecalApplier == true end)
        if isDecal then
            send("g.hands.act", "decal|1")
        else
            local r, g, b = 0.85, 0.85, 0.85
            pcall(function()
                local col = t.PaintColor
                if col and type(col.R) == "number" then r, g, b = col.R, col.G, col.B end
            end)
            send("g.hands.act", string.format("paint|1|%.2f|%.2f|%.2f", r, g, b))
        end
    end)
    for _, stopEv in ipairs({ "OnSpinDownStarted", "OnAbortStarted" }) do
        hookTool(PAINT .. stopEv, function(self)
            if not safety.active() or isMirrorSelf(self) then return end
            local t = self:get()
            local isDecal = false
            if valid(t) then pcall(function() isDecal = t.IsDecalApplier == true end) end
            send("g.hands.act", isDecal and "decal|0" or "paint|0")
        end)
    end
    hookTool(PAINT .. "OnUseComplete", function(self)
        if not safety.active() or isMirrorSelf(self) then return end
        local t = self:get()
        local isDecal = false
        if valid(t) then pcall(function() isDecal = t.IsDecalApplier == true end) end
        send("g.hands.act", isDecal and "decal|2" or "paint|0")
    end)
end

-- Map change frees every object we hold
RegisterLoadMapPreHook(function()
    shots,replicas={},{}
    held={}; lastSent=nil; lastTint = nil; mcmCache = nil
    mirrors, mirrorActors, others, nextScan, remotes, ids, activeFX = {}, {}, {}, 0, {}, {}, {}
end)

LoopInGameThreadWithDelay(100, function()
    local ok, err = pcall(function()
        hookUse()
        report()
        update()
    end)
    if not ok then log("PT|error hands %s", tostring(err)) end
end)

return M
