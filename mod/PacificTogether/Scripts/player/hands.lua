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
local SWING_S = 0.45
local function valid(o) return type(o) == "userdata" and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function path(o) return valid(o) and (o:GetFullName():match("^%S+ (.+)$")) or nil end

-- ours ----------------------------------------------------------------------------------------------------------------

local function ownChar()
    local pc = UEHelpers.GetPlayerController()
    local p = valid(pc) and pc.Pawn
    if valid(p) and p:GetClass():GetFName():ToString() == CHAR then return p end
    local cm = FindFirstOf("BP_MainCharacterManager_C")
    return valid(cm) and valid(cm.CharacterActor) and cm.CharacterActor or nil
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
    if not c then return "" end
    local o = {}
    c:GetActiveHandItem(false, o)
    local h = o["Hand Item"]
    if not valid(h) or not valid(h.Instance) then return "" end
    local arch = h.Instance.Archetype
    local id = h:GetFullName() .. (valid(arch) and arch:GetFName():ToString() or "")
    if held.id ~= id then held = { id = id, at = os.clock() } end
    if not held.parts then
        if os.clock() - held.at < 0.30 then return "" end
        held.parts = encodeParts(h, heldParts(h))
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

local remotes = {}      -- PlayerState.PlayerId -> { state, at, useAt, tint }
local ids = {}          -- character full name -> PlayerId
local mirrors = {}      -- character full name -> { actor, parts, light, state, tint, swingAt, handledUse, nativeTool, nativeKind, nativeActive, base }
local mirrorActors = {} -- actor address -> true (prevents tool hooks from echoing native mirror animations over the network!)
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
    pcall(function()
        if m.nativeKind == "vac" and valid(LIGHT) then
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
        end
    end)
    if instant then
        pcall(function()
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
    if not (m and m.nativeTool and valid(m.actor)) then return end
    local a = m.actor
    if not m.nativeActive then
        m.nativeActive = true
        pcall(function()
            if m.nativeKind == "vac" and valid(LIGHT) then
                for _, c in ipairs(a:K2_GetComponentsByClass(LIGHT)) do
                    c = c:get()
                    if valid(c) then pcall(function() c:SetVisibility(true, false) end) end
                end
            end
            if m.nativeKind == "heal" then
                a:TorchAnimStart()
            else
                a:SpinUpAnimStart()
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
    for _, a in ipairs(m.parts) do
        if valid(a) then
            mirrorActors[a:GetAddress()] = nil
            a:K2_DestroyActor()
        end
    end
    if valid(m.light) then m.light:K2_DestroyActor() end
    mirrors[key] = nil
end

local noWorld = {}
local function worldMesh(p)
    if noWorld[p] then return nil end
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

    local bestHalf = -1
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
                        tint.mesh(c, tintSpec)
                        local ext = sm:GetBounds().BoxExtent
                        local sc = c:K2_GetComponentScale()
                        local h = math.max(ext.X * math.abs(sc.X), ext.Y * math.abs(sc.Y), ext.Z * math.abs(sc.Z))
                        if h > bestHalf then bestHalf = h end
                    end
                end
            end
        end

        -- Start all Niagara & Light components cleanly off (fixes Vacuum T2 red light staying on while idle!)
        if valid(LIGHT) then
            for _, c in ipairs(a:K2_GetComponentsByClass(LIGHT)) do
                c = c:get()
                if valid(c) then pcall(function() c:SetVisibility(false, false) end) end
            end
        end
        if valid(NIAGARA_C) then
            for _, c in ipairs(a:K2_GetComponentsByClass(NIAGARA_C)) do
                c = c:get()
                if valid(c) then
                    pcall(function() c:DeactivateImmediate() end)
                    pcall(function() c:Deactivate() end)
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
    return a, base
end

local function build(char, st, remote)
    local arch, size, on, kind, parts = st:match("^([^|]*)|(%d+)|(%d)|(%a+)|(.*)$")
    local m = { char = char, state = st, tint = remote.tint, arch = arch, size = tonumber(size), on = on == "1", kind = kind, parts = {}, swingAt = nil }
    -- Gas pump nozzle (both Garage & Zone) is rendered via the REAL stretching-hose world nozzle actor in stations_fx.lua!
    if arch and arch:find("Gas.*Handle") then
        pcall(survivor.hold, char, "one")
        return m
    end

    -- Animated tools (Scrapper, Vacuum, Breaker, Blowtorch): spawn the REAL native BP_Tool_Target_*_C actor!
    local spec = nativeToolSpec(arch)
    if spec then
        local a, base = spawnNativeTool(char, spec, parts, remote.tint)
        if valid(a) then
            m.actor = a
            m.base = base
            m.parts[1] = a
            m.nativeTool = true
            m.nativeKind = spec.kind
            m.nativeActive = false
            pcall(survivor.hold, char, (spec.kind == "heal") and "one" or "two")
            return m
        end
    end

    -- Non-animated items/tools (Prybar, Flashlights, Flares, Car Parts, Resources): clean StaticMeshActor mirror
    for p, t in parts:gmatch("([^;@]+)@([^;]+)") do
        local world = #m.parts == 0 and os.getenv("PT_MUTATE") ~= "noworldmesh" and worldMesh(p)
        local a = meshActor(char, world or p)
        if a then
            local v = {}
            for n in t:gmatch("[^,]+") do v[#v + 1] = tonumber(n) end
            if #m.parts == 0 then
                if m.size == 1 then
                    a:K2_AttachToComponent(char.RootComponent, FName("None"), 2, 2, 2, false)
                    a:K2_SetActorRelativeLocation({ X = 45, Y = 0, Z = 0 }, false, {}, true)
                else
                    a:K2_AttachToComponent(survivor.handMesh(char), FName("hand_r"), 2, 2, 2, false)
                    if os.getenv("PT_MUTATE") ~= "nograsp" then
                        local kml = UEHelpers.GetKismetMathLibrary()
                        local rel = { Translation = { X = v[1], Y = v[2], Z = v[3] }, Rotation = { X = v[4], Y = v[5], Z = v[6], W = v[7] }, Scale3D = { X = v[8], Y = v[9], Z = v[10] } }
                        m.base = world and levelHold(char) or kml:ComposeTransforms(rel, kml:InvertTransform(GRIP))
                        -- Blender flare in the native hand_r reference frame (cm).
                        if world and world:find("/SM_Tool_Flare_01_World.",1,true) and survivor.handMesh(char):IsA(StaticFindObject("/Script/Engine.PoseableMeshComponent")) then
                            m.base = {Translation={X=-12.446,Y=4.645,Z=6.13}, Rotation={X=-.0122,Y=-.1424,Z=.3292,W=.9334}}
                        end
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
                        lc:SetIntensity(20000); lc:SetAttenuationRadius(800)
                    else
                        lc:SetIntensity(80000); lc:SetAttenuationRadius(1350); lc:SetOuterConeAngle(36)
                    end
                end
                m.light = a
            end
        end
    end
    if remote.useAt and os.clock() - remote.useAt < SWING_S then m.swingAt = remote.useAt end
    if m.size == 1 then pcall(survivor.hold, char, "two")
    elseif valid(m.actor) then pcall(survivor.hold, char, "one") end
    return m
end

local function swing(m)
    if m.nativeTool or not (m.swingAt and valid(m.actor)) then return end
    local t = (os.clock() - m.swingAt) / SWING_S
    local kml = UEHelpers.GetKismetMathLibrary()
    local base = m.base and kml:TransformRotation(m.base, { Pitch = 0, Yaw = 0, Roll = 0 }) or { Pitch = 0, Yaw = 0, Roll = 0 }
    if t >= 1 then
        m.swingAt = nil
        m.actor:K2_SetActorRelativeRotation(base, false, {}, true)
        return
    end
    m.actor:K2_SetActorRelativeRotation(kml:ComposeRotators(base, { Pitch = -70 * math.sin(t * math.pi), Yaw = 0, Roll = 0 }), false, {}, true)
end

-- Strictly ONE-SHOT impact bursts & one-shot sounds ONLY! (All continuous/looping VFX & audio run natively inside BP_Tool_Target_*!)
local ONESHOT_ASSETS = {
    pry_vfx    = "/Game/VFX/Items/Tools/Unlocker/NS_Unlocker_Impact_Sparks.NS_Unlocker_Impact_Sparks",
    pry_hit    = "/Game/WwiseAudio/Events/Tools/prybar/sfx_tool_prybar_hit_metal_heavy.sfx_tool_prybar_hit_metal_heavy",
    hammer_vfx = "/Game/VFX/Gameplay/Items/Breaker/NS_breakerImpact.NS_breakerImpact",
    hammer_hit = "/Game/WwiseAudio/Events/Tools/impacthammer/obj_item_int_impacthammer_thrust.obj_item_int_impacthammer_thrust",
    heal_vfx   = "/Game/VFX/Items/Tools/Healer/NS_Healer_Spark.NS_Healer_Spark",
    flare_sfx  = "/Game/WwiseAudio/Events/Tools/flare/sfx_tool_flare_light.sfx_tool_flare_light",
    flare_vfx  = "/Game/VFX/Gameplay/Items/Flare/NS_strikeSparks.NS_strikeSparks",
    flash_on   = "/Game/WwiseAudio/Events/Tools/lantern/sfx_tool_crude_flashlight_start.sfx_tool_crude_flashlight_start",
    flash_off  = "/Game/WwiseAudio/Events/Tools/lantern/sfx_tool_crude_flashlight_stop.sfx_tool_crude_flashlight_stop",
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
end)

-- Continuous tool action: drives native BP_Tool_Target_* animations directly (Scrapper / Vacuum / Hammer / Blowtorch) + Prybar prying
net.share("g.hands.act", function(_, data, from)
    if not safety.active() then return end
    local kind, onStr, x, y, z = data:match("^([^|]+)|([01])|?([%-%.%d]*)|?([%-%.%d]*)|?([%-%.%d]*)$")
    if not kind then return end
    local on = onStr == "1"
    local hasPos = (x ~= "" and y ~= "" and z ~= "")
    local loc = hasPos and { X = tonumber(x), Y = tonumber(y), Z = tonumber(z) } or nil
    local m = mirrorForId(from)
    if on then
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
end)

local function follow(char, m, pid)
    if valid(m.light) then
        local head = char.Mesh:GetSocketLocation(FName("head"))
        local aim = char:GetBaseAimRotation()
        local f = UEHelpers.GetKismetMathLibrary():GetForwardVector(aim)
        m.light:K2_SetActorLocationAndRotation({ X = head.X + f.X * 30, Y = head.Y + f.Y * 30, Z = head.Z + f.Z * 30 }, aim, false, {}, true)
    end
    local fx = pid and activeFX[pid]
    local now = os.clock()

    -- Native BP_Tool_Target_* actor: keep tool aimed cleanly forward from hand_r, tick native SpinMesh & watchdog cleanup
    if m.nativeTool and valid(m.actor) then
        pcall(function()
            local f = char:GetActorForwardVector()
            local aim = char:GetBaseAimRotation()
            local pitch = math.max(-30, math.min(35, aim.Pitch > 180 and (aim.Pitch - 360) or aim.Pitch))
            m.actor:K2_SetActorRotation({ Pitch = pitch * 0.5, Yaw = math.deg(math.atan(f.Y, f.X)), Roll = 0 }, false)
        end)
        if m.nativeKind == "scrap" or m.nativeKind == "scrap2" or m.nativeKind == "vac" then
            local sa = 0
            pcall(function() sa = m.actor.SpinAmount or 0 end)
            if sa > 0.001 then
                pcall(function() m.actor:UpdateSpinningOnTick() end)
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

    -- Non-native tool (Prybar prying motion + one-shot sparks, or single swing)
    if fx and fx.active and fx.kind == "pry" then
        if now - fx.at > 8.0 then
            activeFX[pid] = nil
        else
            if valid(m.actor) and m.base then
                local kml = UEHelpers.GetKismetMathLibrary()
                local base = kml:TransformRotation(m.base, { Pitch = 0, Yaw = 0, Roll = 0 })
                m.actor:K2_SetActorRelativeRotation(kml:ComposeRotators(base, { Pitch = -35 + 14 * math.sin(now * 26), Yaw = 0, Roll = 0 }), false, {}, true)
            end
            if fx.pos and now - (fx.lastSpark or 0) >= 0.30 then
                fx.lastSpark = now
                spawnVFXAt(char, "pry_vfx", fx.pos)
            end
            return
        end
    end
    swing(m)
end

local function update()
    if not safety.active() then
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
            if remote.state == "" then
                if m then dropMirror(key) end
            else
                if m and (m.state ~= remote.state or m.tint ~= remote.tint) then
                    local prevOn, prevArch = m.on, m.arch
                    dropMirror(key); m = nil
                    m = build(c, remote.state, remote); mirrors[key] = m
                    if prevArch == m.arch and prevOn ~= m.on and (m.arch:find("Flashlight", 1, true) or m.arch:find("Lantern", 1, true)) then
                        playSFXAt(c, m.on and "flash_on" or "flash_off", c:K2_GetActorLocation())
                    end
                elseif not m then
                    m = build(c, remote.state, remote); mirrors[key] = m
                    log("PT|hands mirror %s %s", key:match("[^.]+$"), remote.state:sub(1, 160))
                end
                if remote.useAt and remote.useAt ~= m.handledUse then
                    m.handledUse, m.swingAt = remote.useAt, remote.useAt
                    if m.arch and m.arch:find("Flare", 1, true) then
                        local loc = valid(m.actor) and m.actor:K2_GetActorLocation() or c:K2_GetActorLocation()
                        playSFXAt(c, "flare_sfx", loc); spawnVFXAt(c, "flare_vfx", loc)
                    end
                end
            end
        end
    end
    for key in pairs(mirrors) do if not seen[key] then dropMirror(key) end end
end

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
net.share("g.hands.use", function(_, _, from) remoteOf(from).useAt = os.clock() end)

local USE = "/Game/Gameplay/Inventory/BaseItems/Hand/BP_BaseHandManifestation.BP_BaseHandManifestation_C:InpActEvt_ToolPrimaryUse_K2Node_InputActionEvent_2"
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
    hookTool(USE, function(self)
        if safety.active() and not isMirrorSelf(self) then send("g.hands.use", "") end
    end)

    -- Guard Host's first-person hand item against remote Guest sprint delegate broadcasts
    hookTool("/Game/Gameplay/Inventory/BaseItems/Hand/BP_BaseHandManifestation.BP_BaseHandManifestation_C:Hand Sprinting Start", function(self)
        if not safety.active() or common.netMode() ~= "listen" or isMirrorSelf(self) then return end
        local me = ownChar()
        if valid(me) and not me.ShouldSprint then
            local h = self:get()
            if valid(h) then common.defer(0, function() if valid(h) then pcall(function() h["Hand Sprinting Stop"](h) end) end end) end
        end
    end)

    -- 1. Prybar / Unlocker: exact capsule-trace impact sparks & continuous lock-prying animation
    local PRY = "/Game/Gameplay/Inventory/Items/Tools/Unlocker/BP_Tool_Target_Unlocker_Basic.BP_Tool_Target_Unlocker_Basic_C:"
    local function sendPryStart(self)
        if not safety.active() or isMirrorSelf(self) then return end
        local t = self:get()
        local loc
        pcall(function()
            if valid(t) and t.TargetActorTransform and t.TargetActorTransform.Translation then
                local tr = t.TargetActorTransform.Translation
                if tr.X ~= 0 or tr.Y ~= 0 or tr.Z ~= 0 then loc = tr end
            end
        end)
        if not loc then
            local c = ownChar()
            if valid(c) then
                local aim = c:GetBaseAimRotation()
                local f = UEHelpers.GetKismetMathLibrary():GetForwardVector(aim)
                local p = c:K2_GetActorLocation()
                loc = { X = p.X + f.X * 95, Y = p.Y + f.Y * 95, Z = p.Z + 35 + f.Z * 95 }
            end
        end
        if loc then send("g.hands.act", string.format("pry|1|%.1f|%.1f|%.1f", loc.X, loc.Y, loc.Z)) end
    end
    hookTool(PRY .. "Trigger Hit Effects", function(self, hitP)
        if not safety.active() or isMirrorSelf(self) then return end
        local ok, hit = pcall(function() return hitP:get() end)
        if ok and hit and hit.ImpactPoint then
            local p, n = hit.ImpactPoint, hit.ImpactNormal or { X = 0, Y = 0, Z = 1 }
            send("g.hands.hit", string.format("pry|%.1f|%.1f|%.1f|%.2f|%.2f|%.2f", p.X, p.Y, p.Z, n.X, n.Y, n.Z))
        end
    end)
    hookTool(PRY .. "SpinupAnimStart", sendPryStart)
    hookTool(PRY .. "OnUseStarted", sendPryStart)
    hookTool(PRY .. "SpindownAnimStart", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "pry|0") end end)
    hookTool(PRY .. "Cancel Existing Swing anims", function(self) if safety.active() and not isMirrorSelf(self) then send("g.hands.act", "pry|0") end end)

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
end

-- Map change frees every object we hold
RegisterLoadMapPreHook(function()
    lastTint = nil; mcmCache = nil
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
