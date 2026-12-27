-- LightOn belongs to the item; native components supply the beam and burning visuals.
local UEHelpers = require("UEHelpers")
local common = require("common")
local M = {}
local CLASS = "/Game/Gameplay/Inventory/GenericItemProperties/Components/BP_ToggleableLightComponent.BP_ToggleableLightComponent_C"
local ID = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }
local lease
local function valid(o) return common.identity(o) ~= nil end
local function asset(path)
    local o = StaticFindObject(path)
    if not valid(o) then pcall(LoadAsset, path); o = StaticFindObject(path) end
    return valid(o) and o or nil
end
local function reader(it)
    local actor, cls = it:GetActorManifestation(), asset(CLASS)
    if not cls then return end
    if valid(actor) then
        for _, w in ipairs(actor:K2_GetComponentsByClass(cls)) do
            local c = w:get()
            if valid(c.Instance) and c.Instance:GetAddress() == it:GetAddress() then return c, false end
        end
    end
    local c = common.resolve(lease)
    if not c then
        local pc = UEHelpers.GetPlayerController()
        if not valid(pc) then return end
        c = pc:AddComponentByClass(cls, false, ID, false)
        if not valid(c) then return end
        c:SetComponentTickEnabled(false)
        lease = common.lease(c)
    end
    c:SetItemInstance(it, false)
    return c, true
end
function M.spec(it)
    if os.getenv("PT_MUTATE") == "noitemlight" then return "" end
    local c, temporary = reader(it)
    if not c then return "" end
    local out = {}; c:IsLightOn(out)
    if temporary then c:SetItemInstance(nil, false) end
    return out.LightOn and ":l1" or ":l0"
end
function M.set(it, spec)
    local on = spec:match(":l([01])")
    if not on or os.getenv("PT_MUTATE") == "noitemlight" then return end
    local c, temporary = reader(it)
    if not c then return end
    local out = {}; c:IsLightOn(out)
    if out.LightOn ~= (on == "1") then
        if on == "1" then c:SetOn() else c:SetOff() end
    else c.IsOn = on == "1"; c:UpdateLightProperties() end
    -- Remote world copies display the host's wear; they must not drain it a second time.
    local actor = it:GetActorManifestation()
    local replica = common.netMode() == "client" and valid(actor) and actor:IsA(StaticFindObject("/Game/Gameplay/Inventory/BaseItems/BP_WorldItem.BP_WorldItem_C"))
    if temporary or replica then c:SetComponentTickEnabled(false) end
    if temporary then c:SetItemInstance(nil, false) end
    if not valid(actor) then return end
    if replica then
        actor:SetActorTickEnabled(false) -- native flare ticks also dispatch gameplay damage and distractions
        if actor:GetClass():GetFName():ToString():find("Flare", 1, true) then actor:UpdateVFXandMatParams(false) end
    end
    -- World BioLantern: smoothly cool down `light_on` over 2.0 s when turned off (matching BP_Tool_Toggle_Biolantern),
    -- or restore `light_on = 1.0` when lit.
    if actor:GetClass():GetFName():ToString():find("Biolantern", 1, true) then
        pcall(function()
            local bulb = actor.bulb
            if not valid(bulb) and valid(actor.StaticMesh) then
                local mat = asset("/Game/VFX/Gameplay/Items/Lights/BioLantern/M_BioBulb.M_BioBulb")
                if valid(mat) then bulb = actor.StaticMesh:CreateDynamicMaterialInstance(4, mat, FName("PTWorldBioBulb")); actor.bulb = bulb end
            end
            if valid(bulb) then
                if on == "1" then
                    bulb:SetScalarParameterValue(FName("light_on"), 1.0)
                else
                    local bLease = common.lease(bulb)
                    local t0 = os.clock()
                    local function stepFade()
                        local b = common.resolve(bLease)
                        if not valid(b) then return end
                        local u = math.max(0, 1 - (os.clock() - t0) / 2.0)
                        pcall(function() b:SetScalarParameterValue(FName("light_on"), u * u) end)
                        if u > 0 then common.defer(33, stepFade) end
                    end
                    common.defer(33, stepFade)
                end
            end
        end)
    end
    for _, name in ipairs({ "SM_bboxTube", "NS_Flare_sparksWorld", "NS_Flare_sparksWorldTrail", "NS_Flare_sparks" }) do
        local ok, component = pcall(function() return actor[name] end)
        if ok and valid(component) then
            if name == "SM_bboxTube" then component:SetVisibility(on == "1", false)
            elseif on == "1" then if not component:IsActive() then component:Activate(false) end
            else component:Deactivate() end
        end
    end
end

local WORLD = {
    IA_Tool_Throw_Flare = "Flare/BP_WorldItem_Flare",
    IA_Tool_Throw_Flare_Bio = "Flare/FlareBio/BP_WorldItem_Flare_Bio",
    IA_Tool_Toggle_Flashlight = "Flashlight/Potato/BP_WorldItem_Flashlight",
}
local function template(arch, name)
    local p = WORLD[arch]
    if not p then return end
    p = "/Game/Gameplay/Inventory/Items/Tools/" .. p
    local cls = asset(p .. "." .. p:match("[^/]+$") .. "_C")
    if not name then return cls and cls:GetCDO() end
    local source = cls and asset(p .. "." .. p:match("[^/]+$") .. "_C:" .. name .. "_GEN_VARIABLE")
    if not source and arch == "IA_Tool_Throw_Flare_Bio" then return template("IA_Tool_Throw_Flare", name) end
    return source
end
function M.beam(lc, arch)
    local source
    if arch == "IA_Tool_Toggle_Flashlight" then
        local p = "/Game/Gameplay/Inventory/Items/Tools/Flashlight/Potato/BP_Tool_Toggle_Flashlight.BP_Tool_Toggle_Flashlight_C"
        if asset(p) then source = asset(p .. ":SpotLight_GEN_VARIABLE") end
    else source = template(arch, "SpotLight") end
    if not source then return false end
    lc.bUseInverseSquaredFalloff = source.bUseInverseSquaredFalloff
    lc.LightFalloffExponent = source.LightFalloffExponent
    lc:SetIntensity(source.Intensity); lc:SetAttenuationRadius(source.AttenuationRadius)
    lc:SetLightColor(UEHelpers.GetKismetMathLibrary():Conv_ColorToLinearColor(source.LightColor), false)
    lc:SetInnerConeAngle(source.InnerConeAngle); lc:SetOuterConeAngle(source.OuterConeAngle)
    return true
end
function M.visuals(actor, arch)
    if not valid(actor) or not WORLD[arch] or os.getenv("PT_MUTATE") == "noitemlight" then return end
    local pivots = {}
    for _, name in ipairs({ "flameBasePivot", "LightOrigin" }) do
        local source = template(arch, name)
        if source then
            local c = actor:AddComponentByClass(source:GetClass(), false, ID, false)
            if valid(c) then
                c:K2_AttachToComponent(actor.RootComponent, FName("None"), 0, 0, 0, false)
                c:K2_SetRelativeTransform(source:GetRelativeTransform(), false, {}, true)
                pivots[name] = c
            end
        end
    end
    local defaults = arch:find("Flare", 1, true) and template(arch)
    local kml = UEHelpers.GetKismetMathLibrary()
    for _, name in ipairs({ "SM_bboxTube", "NS_Flare_sparksWorld", "NS_Flare_sparksWorldTrail", "PointLight_Fill", "PointLight_HotSpot" }) do
        local source = template(arch, name)
        if source then
            local c = actor:AddComponentByClass(source:GetClass(), false, ID, false)
            if valid(c) then
                local parent = pivots[name:find("PointLight", 1, true) and "LightOrigin" or "flameBasePivot"] or actor.RootComponent
                c:K2_AttachToComponent(parent, FName("None"), 0, 0, 0, false)
                c:K2_SetRelativeTransform(source:GetRelativeTransform(), false, {}, true)
                c:SetMobility(2)
                if name == "SM_bboxTube" then
                    c:SetStaticMesh(source.StaticMesh); c:SetCollisionEnabled(0)
                    for i = 0, source:GetNumMaterials() - 1 do c:SetMaterial(i, source:GetMaterial(i)) end
                    local mid = c:CreateDynamicMaterialInstance(0, nil, FName("PTItemFlame"))
                    if valid(mid) then
                        mid:SetScalarParameterValue(FName("Intensity"), 1)
                        if defaults then
                            mid:SetVectorParameterValue(FName("FlameColorPrimary"), kml:Conv_ColorToLinearColor(defaults.BaseLightColor))
                            mid:SetVectorParameterValue(FName("FlameColorSecondary"), kml:Conv_ColorToLinearColor(defaults.VFXSecondaryColor))
                            mid:SetVectorParameterValue(FName("RadiationColor"), kml:Conv_ColorToLinearColor(defaults.RadiationColor))
                        end
                    end
                elseif name:find("NS_", 1, true) then
                    c:SetAsset(source.Asset, true)
                    if defaults then
                        c:SetVariableLinearColor(FName("PrimaryColor"), kml:Conv_ColorToLinearColor(defaults.BaseLightColor))
                        c:SetVariableLinearColor(FName("RadiationColor"), kml:Conv_ColorToLinearColor(defaults.RadiationColor))
                    end
                    c:Activate(true)
                else
                    c.bUseInverseSquaredFalloff = source.bUseInverseSquaredFalloff
                    c.LightFalloffExponent = source.LightFalloffExponent
                    c:SetIntensity(source.Intensity); c:SetAttenuationRadius(source.AttenuationRadius)
                    c:SetLightColor(UEHelpers.GetKismetMathLibrary():Conv_ColorToLinearColor(source.LightColor), false)
                end
                c:SetVisibility(true, false)
            end
        end
    end
end
return M
