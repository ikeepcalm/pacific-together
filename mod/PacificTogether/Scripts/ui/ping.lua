-- Ping System v2.1 (ui/ping.lua):
--   * Bound to side mouse buttons (ThumbMouseButton / Mouse4 and ThumbMouseButton2 / Mouse5, plus `ptping` console cmd).
--   * Smart interactable detection: checks BP_HighlightManager_C.CurrentHighlight first, then LineTraceSingle hit actor
--     (safely unwrapped via BreakHitResult / WeakPtr:Get()), then ray-nearest interactable (BP_WorldItem_C,
--     BP_Lootable_Base_C, BP_Spawn_ResourceBase_C, HighlightComponent actors).
--   * Displays the game's EXACT localized name (ItemArchetype.Title or TextHighlightData.Label / ActionText).
--   * Colored native CustomDepth outline (Host = vivid cyan-blue, Guest = vivid neon green) via PostProcessComponent MID
--     on M_SelectionOutline_01_DLSSSafe / M_SelectionOutline_01 — with NO intrusive vertical beam when an object is outlined!
--   * Cleanly clears CustomDepth outline on expiry or replacement (never leaves old lockers/objects stuck highlighted!).
--   * Plain terrain/location pings still show a tall glowing beacon beam + HUD distance marker.
local UEHelpers = require("UEHelpers")
local common = require("common")
local net = require("net")
local safety = require("safety")
local log = common.log

local M = { LIFE = tonumber(os.getenv("PT_PING_LIFE") or "") or 8, REACH = 30000 }
local OFF = os.getenv("PT_MUTATE") == "noping" -- tests only
local HUD = "/Game/UI/NavigationSystems/SC_GenericObjective.SC_GenericObjective_C"
local BEAM_MESH = "/Engine/BasicShapes/Cylinder.Cylinder"
local BEAM_MAT = "/Engine/EngineMaterials/EmissiveMeshMaterial.EmissiveMeshMaterial"
local OUTLINE_MATS = {
    "/Game/VFX/PostProcessMat/M_SelectionOutline_01_DLSSSafe.M_SelectionOutline_01_DLSSSafe",
    "/Game/VFX/PostProcessMat/M_SelectionOutline_01.M_SelectionOutline_01",
}
local BLUE  = { R = 0.12, G = 0.62, B = 1.0, A = 1.0 }
local GREEN = { R = 0.15, G = 1.0,  B = 0.35, A = 1.0 }
local XF = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }

local function load(path)
    local o = StaticFindObject(path)
    if not (o and o:IsValid()) then pcall(LoadAsset, path); o = StaticFindObject(path) end
    return (o and o:IsValid()) and o or nil
end

local SOUND = "hud_log_entry_new_appear"
local SOUND_PATH = "/Game/WwiseAudio/Events/UI/ui_hud/" .. SOUND .. "." .. SOUND
local ITEM_NEAR = 95 -- uu: proximity to view ray for small world items & interactables

local marks = {} -- key -> { actor, hud, light, pp, ppMid, colour, loc, name, label, kind, t0, shown, outlined }
local hlClsCache, primClsCache, ppClsCache, outlineMatCache = nil, nil, nil, nil
local ppPrioritySeq = 100

local function valid(o)
    if o == nil or type(o) ~= "userdata" then return false end
    local ok, res = pcall(function()
        return o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill)
    end)
    return ok and res == true
end

local function unwrapActor(a)
    if a == nil then return nil end
    if valid(a) then return a end
    local ok, got = pcall(function()
        if a.Get then return a:Get() end
        if a.get then return a:get() end
        return nil
    end)
    if ok and valid(got) then return got end
    return nil
end

local function localPC()
    local pc = UEHelpers.GetPlayerController()
    return valid(pc) and pc or nil
end
local function nameOf(pc)
    local ps = pc and pc.PlayerState
    return valid(ps) and common.displayPlayerName(ps) or "Player"
end
local function hlCompClass()
    if valid(hlClsCache) then return hlClsCache end
    hlClsCache = StaticFindObject("/Script/PenDriverPro.HighlightComponent")
    return valid(hlClsCache) and hlClsCache or nil
end
local function primCompClass()
    if valid(primClsCache) then return primClsCache end
    primClsCache = StaticFindObject("/Script/Engine.PrimitiveComponent")
    return valid(primClsCache) and primClsCache or nil
end
local function ppCompClass()
    if valid(ppClsCache) then return ppClsCache end
    ppClsCache = StaticFindObject("/Script/Engine.PostProcessComponent")
    return valid(ppClsCache) and ppClsCache or nil
end
local function outlineBaseMat()
    if valid(outlineMatCache) then return outlineMatCache end
    for _, p in ipairs(OUTLINE_MATS) do
        local m = load(p)
        if valid(m) then outlineMatCache = m; return m end
    end
    return nil
end

-- Clean fallback if an interactable has no localized TextHighlightData or ItemArchetype Title
local function pretty(c)
    return (c:gsub("^BP_", ""):gsub("_C$", ""):gsub("^Garage_", ""):gsub("^Lootable_", ""):gsub("_0%d$", ""):gsub("_", " "):gsub("(%l)(%u)", "%1 %2"))
end

-- Extract the exact localized display name of ANY interactable actor
local function actorDisplayName(actor, hlComp)
    if not valid(actor) then return nil end
    for _, field in ipairs({ "Instance", "ItemInstance" }) do
        local ok, title = pcall(function()
            local inst = actor[field]
            if valid(inst) and valid(inst.Archetype) then
                local s = inst.Archetype.Title:ToString()
                if s and s ~= "" then return s end
            end
            return nil
        end)
        if ok and title and title ~= "" then return title end
    end
    local hl = valid(hlComp) and hlComp or nil
    if not hl then
        local hc = hlCompClass()
        if hc then
            local ok, c = pcall(function() return actor:GetComponentByClass(hc) end)
            if ok and valid(c) then hl = c end
        end
    end
    if valid(hl) then
        local ok, title = pcall(function()
            local ed = hl.ExtraData
            if valid(ed) then
                for _, prop in ipairs({ "Label", "Title", "DisplayName", "ActionText" }) do
                    local okP, v = pcall(function() return ed[prop] end)
                    if okP and v ~= nil then
                        local okS, s = pcall(function() return v:ToString() end)
                        if okS and type(s) == "string" and s ~= "" then return s end
                    end
                end
            end
            return nil
        end)
        if ok and title and title ~= "" then return title end
    end
    local cls = actor:GetClass():GetFName():ToString()
    if valid(hl) or cls:find("Lootable", 1, true) or cls:find("WorldItem", 1, true)
        or cls:find("Garage", 1, true) or cls:find("Resource", 1, true) or cls:find("CarPart", 1, true)
        or cls:find("Carpart", 1, true) or cls:find("Door", 1, true) then
        return pretty(cls)
    end
    return nil
end

local function isInteractableActor(actor)
    if not valid(actor) then return false, nil end
    local cls = actor:GetClass():GetFName():ToString()
    if cls == "PDP_MainCharacter_C" or cls == "StaticMeshActor" or cls == "Landscape" or cls == "LandscapeStreamingProxy" then
        return false, nil
    end
    local hc = hlCompClass()
    if hc then
        local ok, c = pcall(function() return actor:GetComponentByClass(hc) end)
        if ok and valid(c) then return true, c end
    end
    if cls:find("WorldItem", 1, true) or cls:find("Lootable", 1, true) or cls:find("Spawn_Resource", 1, true) then
        return true, nil
    end
    return false, nil
end

local function collectOutlineComps(actor, hlComp)
    local out, seen = {}, {}
    local function add(c)
        if valid(c) then
            local addr = c:GetAddress()
            if not seen[addr] then seen[addr] = true; out[#out + 1] = c end
        end
    end
    if valid(hlComp) then
        pcall(function()
            local vis = hlComp.HighlightVisuals
            if vis then
                for i = 1, vis:GetArrayNum() do add(vis[i]) end
            end
        end)
    end
    if #out == 0 and valid(actor) then
        local hc = hlCompClass()
        if hc then
            pcall(function()
                for _, w in ipairs(actor:K2_GetComponentsByClass(hc) or {}) do
                    local c = unwrapActor(w)
                    if valid(c) and c.HighlightVisuals then
                        for i = 1, c.HighlightVisuals:GetArrayNum() do add(c.HighlightVisuals[i]) end
                    end
                end
            end)
        end
    end
    if #out == 0 and valid(actor) then
        local pc = primCompClass()
        if pc then
            pcall(function()
                for _, w in ipairs(actor:K2_GetComponentsByClass(pc) or {}) do
                    local c = unwrapActor(w)
                    if valid(c) and c:IsVisible() then
                        local cname = c:GetClass():GetFName():ToString()
                        if cname == "StaticMeshComponent" or cname == "SkeletalMeshComponent" then add(c) end
                    end
                end
            end)
        end
    end
    return out
end

local function isLocallyHoveredComp(comp)
    local hm = FindFirstOf("BP_HighlightManager_C")
    local cur = valid(hm) and hm.CurrentHighlight
    if not valid(cur) then return false end
    local addr = comp:GetAddress()
    local hit = false
    pcall(function()
        local vis = cur.HighlightVisuals
        if vis then
            for i = 1, vis:GetArrayNum() do
                local v = vis[i]
                if valid(v) and v:GetAddress() == addr then hit = true; return end
            end
        end
    end)
    return hit
end

local function isOutlinedByOtherMark(comp, skipKey)
    local addr = comp:GetAddress()
    for k, m in pairs(marks) do
        if k ~= skipKey and m.outlined then
            for _, c in ipairs(m.outlined) do
                if valid(c) and c:GetAddress() == addr then return true end
            end
        end
    end
    return false
end

local savedOutline = {} -- comp addr -> { depth, mask, val } captured before our first ping override

local function applyOutline(actor, hlComp)
    local comps = collectOutlineComps(actor, hlComp)
    if #comps == 0 then return nil end
    local list = {}
    for _, c in ipairs(comps) do
        pcall(function()
            local addr = c:GetAddress()
            if not savedOutline[addr] then
                if isLocallyHoveredComp(c) then
                    -- HighlightManager temporarily sets CustomDepth while hovered; its resting pre-hover state is off
                    savedOutline[addr] = { depth = false, mask = 0, val = 0 }
                else
                    local okD, d = pcall(function() return c.bRenderCustomDepth == true end)
                    local okM, mk = pcall(function() return c.CustomDepthStencilWriteMask end)
                    local okV, sv = pcall(function() return c.CustomDepthStencilValue end)
                    savedOutline[addr] = {
                        depth = okD and d or false,
                        mask = (okM and type(mk) == "number") and mk or 0,
                        val = (okV and type(sv) == "number") and sv or 0,
                    }
                end
            end
            c:SetRenderCustomDepth(true)
            c:SetCustomDepthStencilWriteMask(2)
            c:SetCustomDepthStencilValue(1)
            list[#list + 1] = c
        end)
    end
    return #list > 0 and list or nil
end

-- Restore original pre-ping CustomDepth & stencil values when clearing a ping outline
-- (unless currently hovered locally or still outlined by another player's active ping!)
local function clearOutline(list, skipKey)
    if not list then return end
    for _, c in ipairs(list) do
        if valid(c) then
            local addr = c:GetAddress()
            if not isOutlinedByOtherMark(c, skipKey) then
                local orig = savedOutline[addr]
                savedOutline[addr] = nil
                if not isLocallyHoveredComp(c) then
                    local depth = orig and orig.depth or false
                    local mask = orig and orig.mask or 0
                    local val = orig and orig.val or 0
                    pcall(function()
                        c:SetRenderCustomDepth(depth)
                        c:SetCustomDepthStencilWriteMask(mask)
                        c:SetCustomDepthStencilValue(val)
                    end)
                end
            end
        end
    end
end

-- Find matching interactable near (x, y, z) on remote screen so BOTH players see the colored outline
local function findActorNear(x, y, z, wantLabel)
    local best, bestHl, bestScore = nil, nil, 1e18
    local function consider(a, hl)
        if not valid(a) then return end
        local okL, l = pcall(function() return a:K2_GetActorLocation() end)
        if not (okL and l) then return end
        local d2 = (l.X - x)^2 + (l.Y - y)^2 + (l.Z - z)^2
        if d2 > 220 * 220 then return end
        local score = d2
        if wantLabel and wantLabel ~= "" then
            local nm = actorDisplayName(a, hl)
            if nm == wantLabel then score = score * 0.1 end
        end
        if score < bestScore then best, bestHl, bestScore = a, hl, score end
    end
    for _, a in ipairs(FindAllOf("BP_WorldItem_C") or {}) do consider(a, nil) end
    for _, a in ipairs(FindAllOf("BP_Lootable_Base_C") or {}) do consider(a, nil) end
    for _, a in ipairs(FindAllOf("BP_Spawn_ResourceBase_C") or {}) do consider(a, nil) end
    for _, hl in ipairs(FindAllOf("HighlightComponent") or {}) do
        if valid(hl) then
            local owner = hl:GetOwner()
            if valid(owner) then consider(owner, hl) end
        end
    end
    return best, bestHl
end

local function findAlongRay(origin, dir, dist)
    local bestA, bestHl, bestLabel, bestD
    local function consider(a, hl)
        if not valid(a) then return end
        local par = a:GetAttachParentActor()
        if valid(par) and par:GetClass():GetFName():ToString() == "PDP_MainCharacter_C" then return end
        local okL, l = pcall(function() return a:K2_GetActorLocation() end)
        if not (okL and l) then return end
        local vx, vy, vz = l.X - origin.X, l.Y - origin.Y, l.Z - origin.Z
        local t = vx * dir.X + vy * dir.Y + vz * dir.Z
        if t < 0 or t > dist + ITEM_NEAR then return end
        local px, py, pz = vx - dir.X * t, vy - dir.Y * t, vz - dir.Z * t
        local d = math.sqrt(px * px + py * py + pz * pz)
        if d < ITEM_NEAR and (not bestD or d < bestD) then
            local lbl = actorDisplayName(a, hl)
            if lbl and lbl ~= "" then
                bestA, bestHl, bestLabel, bestD = a, hl, lbl, d
            end
        end
    end
    for _, a in ipairs(FindAllOf("BP_WorldItem_C") or {}) do consider(a, nil) end
    for _, a in ipairs(FindAllOf("BP_Lootable_Base_C") or {}) do consider(a, nil) end
    for _, a in ipairs(FindAllOf("BP_Spawn_ResourceBase_C") or {}) do consider(a, nil) end
    return bestA, bestHl, bestLabel
end

function M.trace()
    local pc = localPC()
    local pcm = pc and pc.PlayerCameraManager
    if not valid(pcm) then return end

    -- 1. Currently hovered interactable (exact 100% match)
    local hm = FindFirstOf("BP_HighlightManager_C")
    local curHl = valid(hm) and hm.CurrentHighlight
    if valid(curHl) then
        local owner = curHl:GetOwner()
        if valid(owner) then
            local lbl = actorDisplayName(owner, curHl)
            local okL, loc = pcall(function() return curHl:K2_GetComponentLocation() end)
            if not (okL and loc) then okL, loc = pcall(function() return owner:K2_GetActorLocation() end) end
            if okL and loc and lbl and lbl ~= "" then
                return { x = loc.X, y = loc.Y, z = loc.Z, label = lbl, kind = "obj", actor = owner, hl = curHl }
            end
        end
    end

    -- 2. Camera line trace
    local o, r = pcm:GetCameraLocation(), pcm:GetCameraRotation()
    local cp, sp, cy, sy = math.cos(math.rad(r.Pitch)), math.sin(math.rad(r.Pitch)), math.cos(math.rad(r.Yaw)), math.sin(math.rad(r.Yaw))
    local dir = { X = cp * cy, Y = cp * sy, Z = sp }
    local e = { X = o.X + dir.X * M.REACH, Y = o.Y + dir.Y * M.REACH, Z = o.Z + dir.Z * M.REACH }
    local ignore = {}
    if valid(pc.Pawn) then ignore[1] = pc.Pawn end
    local okc, car = pcall(function() return require("car").theCar(common.netMode() == "listen") end)
    if okc and valid(car) then ignore[#ignore + 1] = car end
    local okh, ch = pcall(function() return FindFirstOf("BP_MainCharacterManager_C").CharacterActor end)
    if okh and valid(ch) then ignore[#ignore + 1] = ch end
    local hit = {}
    local ok = UEHelpers.GetKismetSystemLibrary():LineTraceSingle(UEHelpers.GetWorldContextObject(), o, e, 0, false, ignore, 0, hit, true,
        { R = 0, G = 0, B = 0, A = 0 }, { R = 0, G = 0, B = 0, A = 0 }, 0)
    if not ok then return end
    local p = hit.ImpactPoint
    if not p then return end
    local dist = math.sqrt((p.X - o.X)^2 + (p.Y - o.Y)^2 + (p.Z - o.Z)^2)

    -- 3. Safely unwrap hit.Actor (TWeakObjectPtr in FHitResult!)
    local hitActor = unwrapActor(hit.Actor)
    if not valid(hitActor) then
        pcall(function()
            local gs = UEHelpers.GetGameplayStatics()
            local out = {}
            for i = 1, 18 do out[i] = {} end
            gs:BreakHitResult(hit, out[1], out[2], out[3], out[4], out[5], out[6], out[7], out[8], out[9], out[10], out[11], out[12], out[13], out[14], out[15], out[16], out[17], out[18])
            hitActor = unwrapActor(out[10] and out[10].HitActor)
        end)
    end
    if valid(hitActor) then
        local isInt, hl = isInteractableActor(hitActor)
        if isInt then
            local lbl = actorDisplayName(hitActor, hl)
            if lbl and lbl ~= "" then
                local loc = hitActor:K2_GetActorLocation()
                return { x = loc.X, y = loc.Y, z = loc.Z, label = lbl, kind = "obj", actor = hitActor, hl = hl }
            end
        end
    end

    -- 4. Ray-nearest world item / lootable / resource
    local nearA, nearHl, nearLbl = findAlongRay(o, dir, dist)
    if valid(nearA) and nearLbl then
        local loc = nearA:K2_GetActorLocation()
        return { x = loc.X, y = loc.Y, z = loc.Z, label = nearLbl, kind = "obj", actor = nearA, hl = nearHl }
    end

    -- 5. Plain location ping
    return { x = p.X, y = p.Y, z = p.Z, label = "", kind = "loc" }
end

local function sound()
    pcall(function()
        local ak = StaticFindObject("/Script/AkAudio.Default__AkGameplayStatics")
        local ev = StaticFindObject(SOUND_PATH)
        local zero, rot = { X = 0, Y = 0, Z = 0 }, { Pitch = 0, Yaw = 0, Roll = 0 }
        if valid(ev) then ak:PostEventAtLocation(ev, zero, rot, "", UEHelpers.GetWorldContextObject())
        else ak:PostEventAtLocationByName(SOUND, zero, rot, UEHelpers.GetWorldContextObject()) end
    end)
end

local function drop(key)
    local m = marks[key]
    if m then
        clearOutline(m.outlined, key)
        if valid(m.pp) then pcall(function() m.pp.bEnabled = false; m.pp:K2_DestroyComponent(m.pp) end) end
        if valid(m.hud) then pcall(function() m.hud:DeactivateObjective(false); m.hud:K2_DestroyComponent(m.hud) end) end
        if valid(m.light) then pcall(function() m.light:K2_DestroyActor() end) end
        if valid(m.actor) then pcall(function() m.actor:K2_DestroyActor() end) end
    end
    marks[key] = nil
end

local function tint(m)
    local w = valid(m.hud) and m.hud.MainIconWidget
    if not valid(w) then return end
    pcall(function() w.MainImage:SetColorAndOpacity(m.colour); w.Pulse:SetColorAndOpacity(m.colour) end)
end

-- Attach a colored M_SelectionOutline_01 PostProcessComponent so the object outline glows in Host Blue / Guest Green!
local function attachColoredOutlinePP(anchor, colour)
    local ppCls, baseMat = ppCompClass(), outlineBaseMat()
    if not (valid(anchor) and valid(ppCls) and valid(baseMat)) then return nil, nil end
    local pp, mid = nil, nil
    pcall(function()
        local kml = StaticFindObject("/Script/Engine.Default__KismetMaterialLibrary")
        if valid(kml) then
            mid = kml:CreateDynamicMaterialInstance(anchor, baseMat, FName("None"), 0)
        end
        if valid(mid) then
            mid:SetVectorParameterValue(FName("Color"), { R = colour.R * 2.2, G = colour.G * 2.2, B = colour.B * 2.2, A = 1.0 })
            mid:SetVectorParameterValue(FName("ColorDark"), { R = colour.R * 0.45, G = colour.G * 0.45, B = colour.B * 0.45, A = 1.0 })
            pp = anchor:AddComponentByClass(ppCls, false, XF, false)
            if valid(pp) then
                ppPrioritySeq = ppPrioritySeq + 1
                pp.bUnbound = true
                pp.Priority = ppPrioritySeq
                pp.BlendWeight = 1.0
                pp.bEnabled = true
                pp:AddOrUpdateBlendable(mid, 1.0)
            end
        end
    end)
    return pp, mid
end

-- Spawn ping anchor: NO vertical beam when an object is outlined; full beacon beam for open-world location pings!
local function spawn(x, y, z, colour, hasOutline)
    local gs = UEHelpers.GetGameplayStatics()
    local zOff = hasOutline and 0 or 1000
    local scale = hasOutline and { X = 1, Y = 1, Z = 1 } or { X = 0.1, Y = 0.1, Z = 20 }
    local xf = { Rotation = XF.Rotation, Translation = { X = x, Y = y, Z = z + zOff }, Scale3D = scale }
    local a = gs:FinishSpawningActor(gs:BeginDeferredActorSpawnFromClass(UEHelpers.GetWorldContextObject(), StaticFindObject("/Script/Engine.StaticMeshActor"), xf, 1, nil), xf)
    a:K2_SetActorLocation({ X = x, Y = y, Z = z + zOff }, false, {}, true)
    local c = a.StaticMeshComponent
    c:SetMobility(2)
    c:SetCollisionEnabled(0)
    c:SetCastShadow(false)
    if hasOutline then
        -- Clean outlined object: NO beam cylinder!
        pcall(function() c:SetVisibility(false, false) end)
    else
        local mesh = load(BEAM_MESH)
        if mesh then c:SetStaticMesh(mesh) end
        local mat = load(BEAM_MAT)
        if mat then
            local mid = c:CreateDynamicMaterialInstance(0, mat, FName("None"))
            if valid(mid) then
                pcall(function() mid:SetVectorParameterValue(FName("Color"), { R = colour.R * 6, G = colour.G * 6, B = colour.B * 6, A = 1 }) end)
                pcall(function() mid:SetVectorParameterValue(FName("Emissive"), { R = colour.R * 6, G = colour.G * 6, B = colour.B * 6, A = 1 }) end)
            end
        end
    end
    local l
    pcall(function()
        local lx = { Rotation = XF.Rotation, Translation = { X = x, Y = y, Z = z + (hasOutline and 45 or 150) }, Scale3D = XF.Scale3D }
        l = gs:FinishSpawningActor(gs:BeginDeferredActorSpawnFromClass(UEHelpers.GetWorldContextObject(), StaticFindObject("/Script/Engine.PointLight"), lx, 1, nil), lx)
        l:K2_SetActorLocation({ X = x, Y = y, Z = z + (hasOutline and 45 or 150) }, false, {}, true)
        local lc = l.PointLightComponent
        lc:SetMobility(2)
        lc:SetLightColor(colour, true)
        lc:SetIntensity(hasOutline and 1200 or 8000)
        lc:SetAttenuationRadius(hasOutline and 220 or 1200)
        lc:SetCastShadows(false)
    end)
    local pp, ppMid = nil, nil
    if hasOutline then
        pp, ppMid = attachColoredOutlinePP(a, colour)
    end
    -- HUD badge floats neatly above the outlined object (+70 uu) or ~2.5 m above a ground location (-37.5 * 20 = -750 from +1000)
    local relZ = hasOutline and 70 or -37.5
    local hud = a:AddComponentByClass(load(HUD), false, { Rotation = XF.Rotation, Translation = { X = 0, Y = 0, Z = relZ }, Scale3D = XF.Scale3D }, false)
    hud.UpdatePositionOnTick = true
    hud:ActivateObjective()
    if valid(hud.MainIconWidget) then hud:SetMarkerVisuals(3, FText("")) end
    return a, hud, l, pp, ppMid
end

function M.show(key, name, x, y, z, label, kind, targetActor, targetHl)
    if OFF or not safety.active() then return end
    drop(key)
    local isObj = (kind == "obj") or (kind == nil and label ~= nil and label ~= "")
    local colour = key == "host" and BLUE or GREEN
    local outlined = nil
    if isObj then
        local ta, thl = targetActor, targetHl
        if not valid(ta) then ta, thl = findActorNear(x, y, z, label) end
        if valid(ta) then outlined = applyOutline(ta, thl) end
    end
    local hasOutline = outlined ~= nil
    local a, hud, l, pp, ppMid = spawn(x, y, z, colour, hasOutline)
    marks[key] = {
        actor = a, hud = hud, light = l, pp = pp, ppMid = ppMid, colour = colour,
        loc = { X = x, Y = y, Z = z }, name = name, label = label or "",
        kind = hasOutline and "obj" or "loc", outlined = outlined, t0 = os.clock(), shown = nil,
    }
    sound()
    log("PT|ping show %s %.0f %.0f %.0f '%s' kind=%s outline=%s pp=%s",
        name, x, y, z, label or "", hasOutline and "obj" or "loc", tostring(hasOutline), tostring(valid(pp)))
end

local function everyone(key, name, line, targetActor, targetHl)
    local f = {}
    for s in (line .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = s end
    local x, y, z = tonumber(f[1]), tonumber(f[2]), tonumber(f[3])
    local label = f[4] or ""
    local kind = (f[5] and f[5] ~= "") and f[5] or (label ~= "" and "obj" or "loc")
    if not (x and y and z) then return end
    M.show(key, name, x, y, z, label, kind, targetActor, targetHl)
    net.toGuests("g.ping.show", string.format("%s\t%s\t%.0f\t%.0f\t%.0f\t%s\t%s", key, name, x, y, z, label, kind))
end

net.on("g.ping.send", function(pc, data)
    if common.netMode() == "listen" then everyone(tostring(pc:GetAddress()), nameOf(pc), data, nil, nil) end
end)
net.on("g.ping.show", function(_, data)
    if common.netMode() ~= "client" then return end
    local f = {}
    for s in (data .. "\t"):gmatch("([^\t]*)\t") do f[#f + 1] = s end
    local key, name = f[1], f[2]
    local x, y, z = tonumber(f[3]), tonumber(f[4]), tonumber(f[5])
    local label = f[6] or ""
    local kind = (f[7] and f[7] ~= "") and f[7] or (label ~= "" and "obj" or "loc")
    if key and x and y and z then M.show(key, name, x, y, z, label, kind, nil, nil) end
end)

function M.press()
    if OFF or not safety.active() then return end
    local mode = common.netMode()
    if mode ~= "listen" and mode ~= "client" then return end
    local h = M.trace()
    if not h then return end
    local cleanLabel = (h.label or ""):gsub("[\t\r\n]", " ")
    local line = string.format("%.0f\t%.0f\t%.0f\t%s\t%s", h.x, h.y, h.z, cleanLabel, h.kind or "loc")
    log("PT|ping press %s", line:gsub("\t", " "))
    if mode == "listen" then
        everyone("host", nameOf(localPC()), line, h.actor, h.hl)
    else
        M.show("local_pending", nameOf(localPC()), h.x, h.y, h.z, cleanLabel, h.kind, h.actor, h.hl)
        net.toHost("g.ping.send", line)
    end
    pcall(function() local g = package.loaded.gestures; if g and g.trigger then g.trigger("point", true) end end)
    return h
end

function M.markers()
    local r = {}
    for k, m in pairs(marks) do
        if valid(m.actor) then
            r[#r + 1] = { name = m.name, actor = m.actor, hud = m.hud, label = m.label, x = m.loc.X, y = m.loc.Y, z = m.loc.Z, age = os.clock() - m.t0 }
        end
    end
    return r
end

local function update()
    local pc = localPC()
    local pcm = pc and pc.PlayerCameraManager
    local cam = valid(pcm) and pcm:GetCameraLocation()
    if marks.local_pending then
        local myName = nameOf(pc)
        for k, m in pairs(marks) do
            if k ~= "local_pending" and k ~= "host" and m.name == myName and os.clock() - m.t0 < 1.0 then
                drop("local_pending")
                break
            end
        end
    end
    for key, m in pairs(marks) do
        if not valid(m.actor) or os.clock() - m.t0 > M.LIFE or not safety.active() then
            drop(key)
        elseif cam then
            if m.outlined then
                for _, c in ipairs(m.outlined) do
                    if valid(c) and not c.bRenderCustomDepth then
                        pcall(function()
                            c:SetRenderCustomDepth(true)
                            c:SetCustomDepthStencilWriteMask(2)
                            c:SetCustomDepthStencilValue(1)
                        end)
                    end
                end
            end
            local dx, dy, dz = cam.X - m.loc.X, cam.Y - m.loc.Y, cam.Z - m.loc.Z
            local meters = math.floor(math.sqrt(dx * dx + dy * dy + dz * dz) / 100 + 0.5)
            local txt = (m.label ~= "" and (m.label .. "\n" .. m.name .. " · " .. meters .. " m") or (m.name .. "\n" .. meters .. " m"))
            local w = valid(m.hud) and m.hud.MainIconWidget
            if valid(w) then
                if txt ~= m.shown then
                    m.shown = txt
                    w.TaskText:SetText(FText(txt))
                    w.ObjectiveText:SetVisibility(0)
                    tint(m)
                end
            end
        end
    end
end

RegisterLoadMapPreHook(function()
    marks = {}
    savedOutline = {}
    hlClsCache, primClsCache, ppClsCache, outlineMatCache = nil, nil, nil, nil
end)

local wanted, lastPress = false, -1
LoopInGameThreadWithDelay(50, function()
    if wanted then
        wanted = false
        if os.clock() - lastPress >= 0.4 then
            lastPress = os.clock()
            local ok, err = pcall(M.press)
            if not ok then log("PT|error ping press %s", tostring(err)) end
        end
    end
    local ok, err = pcall(update)
    if not ok then log("PT|error ping %s", tostring(err)) end
end)

-- Ping key(s) (Mouse4 / Mouse5 by default, configurable in the installer via config.ini)
local KEYS = common.keybinds("ping")
for _, k in ipairs(KEYS) do
    common.onKey(k, function() wanted = true end)
end
pcall(RegisterConsoleCommandHandler, "ptping", function() wanted = true return true end)
log("PT|ping keys %s bound=true", table.concat(KEYS, ","))

return M
