-- Remote Rogue: one skinned ALS mesh per player. Retain the former procedural
-- body as a compatibility fallback when the new PacificTogether.pak is missing.
local common = require("common")
local log = common.log

local M = {}
function M.enabled() return os.getenv("PT_MUTATE") ~= "nosurvivor" end

local REF = {
    pelvis={0.00,-1.06,96.75,0.00129,0.70711,-0.00129,-0.70711},
    spine_01={0.00,-0.17,107.56,-0.04540,-0.70565,0.04540,0.70565},
    spine_02={0.00,-1.52,126.76,-0.04133,0.70590,0.04133,-0.70590},
    spine_03={0.00,-3.50,140.03,0.05844,-0.70469,-0.05844,0.70469},
    neck_01={0.00,-5.88,156.42,0.08634,0.70182,-0.08634,-0.70182},
    head={0.00,-3.98,165.52,0.00815,-0.70706,-0.00815,0.70706},
    clavicle_l={3.78,-2.76,152.20,-0.01949,-0.08265,0.22868,-0.96979},
    upperarm_l={17.70,-9.71,149.53,-0.00264,0.41962,-0.03874,0.90687},
    lowerarm_l={37.26,-11.91,126.45,-0.15391,-0.32959,-0.17923,-0.91409},
    hand_l={56.65,-0.34,111.68,0.67879,0.38914,-0.06954,0.61885},
    middle_01_l={64.49,4.48,103.48,-0.56504,-0.48211,0.21835,-0.63295},
    thigh_l={9.01,-0.53,95.30,-0.05834,-0.74127,-0.04581,0.66710},
    calf_l={13.40,-1.61,52.97,0.07609,0.73787,-0.03618,-0.66966},
    foot_l={17.08,-8.07,13.47,-0.02053,-0.71223,-0.01172,0.70155},
    ball_l={17.91,8.36,2.81,0.52617,0.48050,-0.49594,-0.49629},
    clavicle_r={-3.78,-2.76,152.20,0.96979,0.22868,0.08265,-0.01949},
    upperarm_r={-17.70,-9.71,149.53,-0.90687,-0.03874,-0.41962,-0.00264},
    lowerarm_r={-37.26,-11.91,126.45,0.91409,-0.17923,0.32959,-0.15391},
    hand_r={-56.65,-0.34,111.68,-0.61885,-0.06954,-0.38914,0.67879},
    middle_01_r={-64.49,4.48,103.48,0.63295,0.21835,0.48211,-0.56504},
    thigh_r={-9.01,-0.53,95.30,0.66710,0.04580,-0.74127,0.05834},
    calf_r={-13.40,-1.61,52.97,-0.66966,0.03618,0.73787,-0.07609},
    foot_r={-17.08,-8.07,13.47,0.70155,0.01172,-0.71223,0.02053},
    ball_r={-17.91,8.36,2.81,-0.49629,0.49594,0.48050,-0.52617},
}
-- the bone whose position gives the mannequin's bone direction (ball and head turn like the foot and the neck's tip)
local CHILD = { pelvis = "spine_01", spine_01 = "spine_02", spine_02 = "spine_03", spine_03 = "neck_01", neck_01 = "head",
    clavicle = "upperarm", upperarm = "lowerarm", lowerarm = "hand", hand = "middle_01", thigh = "calf", calf = "foot", foot = "ball" }
local SITTING = { thigh_l = true, thigh_r = true, calf_l = true, calf_r = true, foot_l = true, foot_r = true, ball_l = true, ball_r = true }
local ARM_L = { upperarm_l = true, lowerarm_l = true, hand_l = true, middle_01_l = true }
local ARM_R = { upperarm_r = true, lowerarm_r = true, hand_r = true, middle_01_r = true }
local ARMS = { upperarm_l = true, lowerarm_l = true, hand_l = true, middle_01_l = true,
    upperarm_r = true, lowerarm_r = true, hand_r = true, middle_01_r = true }
-- the part whose placement of the model's joint is where a part starts (survivor_mesh.lua at = the model's joint): neighbouring
-- parts meet in the reference pose although the two skeletons differ (the game's shoulder sits 7 cm higher on the chest, its
-- spine is longer: parts hung straight at the game's joints left gaps at the shoulders and waist, hand play 2026-10-31)
local PARENT = { spine_03 = "pelvis", head = "spine_03", upperarm = "spine_03", lowerarm = "upperarm", hand = "lowerarm",
    thigh = "pelvis", calf = "thigh", foot = "calf", ball = "foot" }

-- [1] the host's body, [2] the guest's: colours by material name (linear RGB) over the model's own, parts left off, and the
-- glowing face on the black mask (survivor_mesh.lua head sections glow1/glow2, tools/model/body_mesh_data.py GLOW) with its colour
local MASK = { 0.004, 0.004, 0.004 }
local VARIANTS = {
    { colors = { Head = MASK }, hide = { glow2 = true }, glow = { 1.0, 0.62, 0.12 } },
    { colors = { Head = MASK, Cloth = { 0.035, 0.05, 0.03 }, LeatherA = { 0.11, 0.115, 0.095 }, LeatherB = { 0.045, 0.04, 0.035 } },
      hide = { glow1 = true }, glow = { 0.3, 1.0, 0.45 } },
}
local GLOW_INTENSITY = 20
-- every colour times this (the model's own colours were too dark in the game's light, hand play 2026-10-31), at most 0.8
local BRIGHT = 2.5
-- whose body this process draws: the host sees the guest's, the guest the host's
local function variant() return VARIANTS[common.netMode() == "listen" and 2 or 1] end

local function valid(o) return type(o) == "userdata" and o:IsValid() and not o:HasAnyInternalFlags(EInternalObjectFlags.PendingKill) end
local function sub(a, b) return { a[1] - b[1], a[2] - b[2], a[3] - b[3] } end
local function unit(a) local l = math.sqrt(a[1] ^ 2 + a[2] ^ 2 + a[3] ^ 2); return { a[1] / l, a[2] / l, a[3] / l } end
local function pos(n) local r = REF[n]; return { r[1], r[2], r[3] } end
local function rotOf(q) -- quaternion x y z w -> rows of the 3x3 matrix (local -> component)
    local x, y, z, w = q[1], q[2], q[3], q[4]
    return { { 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w) },
             { 2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w) },
             { 2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y) } }
end
local function apply(m, v) return { m[1][1] * v[1] + m[1][2] * v[2] + m[1][3] * v[3], m[2][1] * v[1] + m[2][2] * v[2] + m[2][3] * v[3], m[3][1] * v[1] + m[3][2] * v[2] + m[3][3] * v[3] } end
local function applyT(m, v) return { m[1][1] * v[1] + m[2][1] * v[2] + m[3][1] * v[3], m[1][2] * v[1] + m[2][2] * v[2] + m[3][2] * v[3], m[1][3] * v[1] + m[2][3] * v[2] + m[3][3] * v[3] } end
local function between(a, b) -- shortest rotation taking unit a onto unit b (Rodrigues)
    local k = { a[2] * b[3] - a[3] * b[2], a[3] * b[1] - a[1] * b[3], a[1] * b[2] - a[2] * b[1] }
    local c = a[1] * b[1] + a[2] * b[2] + a[3] * b[3]
    local K = { { 0, -k[3], k[2] }, { k[3], 0, -k[1] }, { -k[2], k[1], 0 } }
    local r, f = {}, 1 / (1 + c)
    for i = 1, 3 do
        r[i] = {}
        for j = 1, 3 do
            local k2 = K[i][1] * K[1][j] + K[i][2] * K[2][j] + K[i][3] * K[3][j]
            r[i][j] = (i == j and 1 or 0) + K[i][j] + k2 * f
        end
    end
    return r
end

-- per bone: the section arrays as the game wants them (bone-local cm), built once per process
local built
-- Seated pose (the game has no sitting animation): while seated the leg parts are swapped for a hinged copy hanging on the pelvis
-- part: a thigh piece turning about the hip and a shin+foot piece turning about the knee, both about the body's left-right axis.
-- seatRig.hip_l/_r and knee_l/_r = { at = hinge point in the pelvis frame, secs = geometry relative to it }.
local seatRig = {}
local PELVIS = rotOf({ table.unpack(REF.pelvis, 4, 7) })
local function toPelvis(c) return applyT(PELVIS, sub(c, pos("pelvis"))) end
-- Hinged arm rig on spine_03 (same pattern as seated legs on pelvis): drives hands-on-steering-wheel pose for a seated driver
-- and synced procedural co-op gestures (wave / come / point) without needing cooked animation assets.
local armRig = {}
local SPINE3 = rotOf({ table.unpack(REF.spine_03, 4, 7) })
local function toSpine3(c) return applyT(SPINE3, sub(c, pos("spine_03"))) end
local GESTURE_TIME = 2.2 -- s total duration for wave / come / point
local GESTURE_BLEND = 0.22 -- s ease in/out
-- degrees at full sit: thighs a little above level, shins 60 degrees forward of vertical, feet under the dash. The car's hip point is
-- only ~35 cm above its floor: shins hanging down went through it (hand play 2026-10-31)
local THIGH_UP, KNEE_BACK = 95, 35
local SIT_TIME = 0.5 -- s for the fold and the unfold
local ARM_BLEND = 0.25 -- s for a skinned arm to move between the game's animation, driving, holding and gestures
local function build()
    local data = require("survivor_mesh")
    built = {}
    -- place[bone](v): component-space reference pose position of a model point v relative to the part's anchor: turned about
    -- the anchor from the model's bone direction onto the game's, the anchor where the parent part puts it
    local place = {}
    local function get(bone)
        if place[bone] then return place[bone] end
        local b = data.bones[bone]
        local sfx = bone:match("_[lr]$") or ""
        local base = bone:sub(1, #bone - #sfx)
        local dmv
        if base == "head" then dmv = sub(pos("head"), pos("neck_01"))
        elseif base == "ball" then dmv = sub(pos(bone), pos("foot" .. sfx))
        else dmv = sub(pos(CHILD[base] .. sfx), pos(bone)) end
        local rmin = between((base == "ball" and data.bones["foot" .. sfx] or b).dir, unit(dmv))
        local at = pos(bone)
        local par = PARENT[base] and (data.bones[PARENT[base]] and PARENT[base] or PARENT[base] .. sfx)
        if par and data.bones[par] then at = get(par)(sub(b.at, data.bones[par].at)) end
        place[bone] = function(v) local p = apply(rmin, v); return { at[1] + p[1], at[2] + p[2], at[3] + p[3] }, rmin end
        return place[bone]
    end
    for bone, b in pairs(data.bones) do
        local sfx = bone:match("_[lr]$") or ""
        local base = bone:sub(1, #bone - #sfx)
        local rref = rotOf({ table.unpack(REF[bone], 4, 7) })
        local secs = {}
        -- seated legs: the same geometry in the pelvis bone's frame, relative to the hip (thigh) or the knee (shin, foot)
        local hinge = SITTING[bone] and (base == "thigh" and "hip" or "knee") .. sfx
        local h = hinge and toPelvis(pos((base == "thigh" and "thigh" or "calf") .. sfx))
        -- hinged arms: geometry in spine_03's frame, relative to upperarm (shoulder) or lowerarm (forearm + hand)
        local ahinge = ARMS[bone] and (base == "upperarm" and "sh" or "el") .. sfx
        local ah = ahinge and toSpine3(pos((base == "upperarm" and "upperarm" or "lowerarm") .. sfx))
        local T = get(bone)
        for _, s in ipairs(b.sections) do
            local V, N, SV, SN, AV, AN = {}, {}, {}, {}, {}, {}
            for i = 1, #s.v, 3 do
                local c, rmin = T({ s.v[i], s.v[i + 1], s.v[i + 2] })
                local nc = apply(rmin, { s.n[i], s.n[i + 1], s.n[i + 2] })
                local q = applyT(rref, sub(c, pos(bone)))
                local n = applyT(rref, nc)
                V[#V + 1] = { X = q[1], Y = q[2], Z = q[3] }
                N[#N + 1] = { X = n[1], Y = n[2], Z = n[3] }
                if hinge then
                    local pc, m = toPelvis(c), applyT(PELVIS, nc)
                    SV[#SV + 1] = { X = pc[1] - h[1], Y = pc[2] - h[2], Z = pc[3] - h[3] }
                    SN[#SN + 1] = { X = m[1], Y = m[2], Z = m[3] }
                end
                if ahinge then
                    local sc, m = toSpine3(c), applyT(SPINE3, nc)
                    AV[#AV + 1] = { X = sc[1] - ah[1], Y = sc[2] - ah[2], Z = sc[3] - ah[3] }
                    AN[#AN + 1] = { X = m[1], Y = m[2], Z = m[3] }
                end
            end
            secs[#secs + 1] = { mat = s.mat, part = s.part, v = V, n = N, t = s.t }
            if hinge then
                seatRig[hinge] = seatRig[hinge] or { at = h, secs = {} }
                table.insert(seatRig[hinge].secs, { mat = s.mat, part = s.part, v = SV, n = SN, t = s.t })
            end
            if ahinge then
                armRig[ahinge] = armRig[ahinge] or { at = ah, secs = {} }
                table.insert(armRig[ahinge].secs, { mat = s.mat, part = s.part, v = AV, n = AN, t = s.t })
            end
        end
        built[bone] = secs
    end
    -- per variant: its colour of each material index
    for _, va in ipairs(VARIANTS) do
        va.rgb = {}
        for i, name in ipairs(data.materials) do
            local c = va.colors[name] or data.colors[i]
            va.rgb[i] = { math.min(0.8, c[1] * BRIGHT), math.min(0.8, c[2] * BRIGHT), math.min(0.8, c[3] * BRIGHT) }
        end
    end
end

local BASE_MATERIALS = { "/Engine/BasicShapes/BasicShapeMaterial.BasicShapeMaterial", "/Engine/EngineMaterials/WorldGridMaterial.WorldGridMaterial" }
local function baseMaterial()
    for _, p in ipairs(BASE_MATERIALS) do
        local m = StaticFindObject(p)
        if not valid(m) then m = LoadAsset(p) end
        if valid(m) then return m end
    end
end

-- the glow: a game neon light material (Glow Color, Glow Intensity, no textures), the garage's lamp if the sign is not there
local GLOW_MATERIALS = { "/Game/Env/Town/Props/Exterior/Signs/MI_GasStation_Light_01.MI_GasStation_Light_01",
    "/Game/Env/Garage/MI_Garage_HangingLight_01.MI_Garage_HangingLight_01" }
local function glowMaterial()
    for _, p in ipairs(GLOW_MATERIALS) do
        local m = StaticFindObject(p)
        if not valid(m) then pcall(function() m = LoadAsset(p) end) end
        if valid(m) then return m end
    end
end

local bodies = {} -- character full name -> { char = ..., comps = { bone = component } }
local ID = { Rotation = { X = 0, Y = 0, Z = 0, W = 1 }, Translation = { X = 0, Y = 0, Z = 0 }, Scale3D = { X = 1, Y = 1, Z = 1 } }

-- one part: a procedural mesh on the parent (the character's mesh at a bone, or another part), the variant's sections on it
local function attach(char, parent, socket, secs, base, va)
    local cls = StaticFindObject("/Script/ProceduralMeshComponent.ProceduralMeshComponent")
    local comp = char:AddComponentByClass(cls, false, ID, false)
    if not valid(comp) then return nil end
    comp:K2_AttachToComponent(parent, FName(socket), 2, 2, 2, false)
    comp:SetCollisionEnabled(0)
    comp:SetCastShadow(false)
    local i = 0
    for _, s in ipairs(secs) do
        if not va.hide[s.part] then
            local c = va.rgb[s.mat]
            comp:CreateMeshSection_LinearColor(i, s.v, s.t, s.n, {}, {}, {}, {}, {}, {}, false)
            local glow = s.mat == 0 and glowMaterial()
            if glow then
                local mid = comp:CreateDynamicMaterialInstance(i, glow, FName("PTSurvivorGlow"))
                if valid(mid) then
                    mid:SetVectorParameterValue(FName("Glow Color"), { R = va.glow[1], G = va.glow[2], B = va.glow[3], A = 1 })
                    mid:SetScalarParameterValue(FName("Glow Intensity"), GLOW_INTENSITY)
                end
            elseif s.mat == 0 then
                comp:SetMeshSectionVisible(i, false) -- no neon material in memory: no face rather than a grey one
            elseif base then
                local mid = comp:CreateDynamicMaterialInstance(i, base, FName("PTSurvivor" .. s.mat))
                if valid(mid) then mid:SetVectorParameterValue(FName("Color"), { R = c[1], G = c[2], B = c[3], A = 1 }) end
            end
            i = i + 1
        end
    end
    return comp
end

-- the hinged seated legs on the pelvis part (hidden until M.sit); b.rig = { hip_l = comp, knee_l = comp, ... }
local function attachRig(char, b, base, va)
    b.rig = {}
    for _, sfx in ipairs({ "_l", "_r" }) do
        local hip, knee = seatRig["hip" .. sfx], seatRig["knee" .. sfx]
        local th = hip and attach(char, b.comps.pelvis, "None", hip.secs, base, va)
        local sh = th and knee and attach(char, th, "None", knee.secs, base, va)
        if sh then
            b.rig["hip" .. sfx], b.rig["knee" .. sfx] = th, sh
            th:SetVisibility(false, true)
        end
    end
end

-- hinged arms on spine_03 (hidden unless driving or playing a gesture); b.armRig = { sh_l, el_l, sh_r, el_r }
local function attachArmRig(char, b, base, va)
    b.armRig = {}
    for _, sfx in ipairs({ "_l", "_r" }) do
        local sh, el = armRig["sh" .. sfx], armRig["el" .. sfx]
        local upper = sh and attach(char, b.comps.spine_03, "None", sh.secs, base, va)
        local lower = upper and el and attach(char, upper, "None", el.secs, base, va)
        if lower then
            b.armRig["sh" .. sfx], b.armRig["el" .. sfx] = upper, lower
            upper:SetVisibility(false, true)
        end
    end
end

local updateSkin
local function skinAsset(name)
    local path = "/Game/PacificTogether/Players/" .. name .. "." .. name
    local asset = StaticFindObject(path)
    if not valid(asset) then
        -- Custom pak entries are absent from the base game's AssetRegistry.
        local sys = StaticFindObject("/Script/Engine.Default__KismetSystemLibrary")
        asset = sys:LoadAsset_Blocking(sys:Conv_SoftObjPathToSoftObjRef(sys:MakeSoftObjectPath(path)))
    end
    assert(valid(asset), path)
    return asset
end
local function spawnSkin(b, va)
    local name = va == VARIANTS[1] and "SK_RogueHost" or "SK_RogueGuest"
    local asset, material = skinAsset(name), skinAsset("M_Rogue")
    local comp = b.char:AddComponentByClass(StaticFindObject("/Script/Engine.PoseableMeshComponent"), false, ID, false)
    assert(valid(comp), "PoseableMeshComponent")
    b.skin = comp
    comp:SetCollisionEnabled(0)
    comp:SetCastShadow(false)
    comp:K2_AttachToComponent(b.char.Mesh, FName("None"), 2, 2, 2, false)
    comp:SetSkeletalMesh(asset, true)
    assert(comp:GetNumBones() == 68 and comp:GetNumMaterials() == 6, "unexpected Rogue asset")

    -- Keep the large legacy geometry table unloaded on the skeletal path.
    local slots = {"Cloth","Head","LeatherA","LeatherB","Metal"}
    local colors = {{.075,.0495,.0495},MASK,{.161,.1264,.1043},{.089,.0701,.0505},{.5,.5,.5}}
    for i = 0, 5 do
        local c = i == 0 and va.glow or va.colors[slots[i]] or colors[i]
        local scale = i == 0 and GLOW_INTENSITY or BRIGHT
        local mid = comp:CreateDynamicMaterialInstance(i, material, FName("PTSkin" .. i))
        if valid(mid) then
            local cap = i == 0 and GLOW_INTENSITY or .8
            mid:SetVectorParameterValue(FName(i == 0 and "Light" or "Color"),
                {R=math.min(c[1]*scale,cap), G=math.min(c[2]*scale,cap), B=math.min(c[3]*scale,cap), A=1})
        end
    end
    comp:CopyPoseFromSkeletalComponent(b.char.Mesh)
    b.oldTick = b.char.Mesh.VisibilityBasedAnimTickOption
    b.char.Mesh.VisibilityBasedAnimTickOption = 0 -- always refresh bones even off screen
    b.comps.skin = comp
    log("PT|survivor skin %s bones=68", name)
end

local function destroy(b)
    if b.oldTick and valid(b.char) and valid(b.char.Mesh) then b.char.Mesh.VisibilityBasedAnimTickOption=b.oldTick end
    for _, c in pairs(b.armRig or {}) do if valid(c) then c:DestroyComponent() end end
    for _, c in pairs(b.rig or {}) do if valid(c) then c:DestroyComponent() end end
    for _, c in pairs(b.comps) do if valid(c) then c:DestroyComponent() end end
end

-- in a car seat: attached to the car (host driving is attached by the game, seated guest by car.lua).
-- returns (car, isDriver): driver seat is front-left (car-local X > 0, Y < 0).
local function carSeat(char)
    local ok, p = pcall(function() return char:GetAttachParentActor() end)
    local cls = ok and valid(p) and p:GetClass():GetFName():ToString()
    if cls ~= "BP_PlayerCarNew_C" and cls ~= "BP_PlayerCar_Intro_C" then return nil, false end
    local ok2, drv = pcall(function()
        local cl, pl = char:K2_GetActorLocation(), p:K2_GetActorLocation()
        local dx, dy, dz = cl.X - pl.X, cl.Y - pl.Y, cl.Z - pl.Z
        local fwd, rt = p:GetActorForwardVector(), p:GetActorRightVector()
        return (dx * fwd.X + dy * fwd.Y + dz * fwd.Z) > 0 and (dx * rt.X + dy * rt.Y + dz * rt.Z) < 0
    end)
    return p, ok2 and drv or false
end

local function inCar(char) local p = carSeat(char); return p ~= nil end

-- Gives (remote = true) or takes away the survivor parts of one character; true when the parts are on it.
function M.set(char, remote)
    if not M.enabled() then return false end
    local key = char:GetFullName()
    local b = bodies[key]
    if b and not valid(b.char) then bodies[key], b = nil, nil end
    if not remote then
        if b then
            destroy(b)
            bodies[key] = nil
        end
        return false
    end
    if b then
        for _, c in pairs(b.comps) do if not valid(c) then bodies[key], b = nil, nil; break end end
        if b then
            local car, drv = carSeat(char)
            M.sit(char, car ~= nil)
            M.drive(char, drv, car)
            return true
        end
    end
    if not valid(char.Mesh) then return false end
    local skin = { char=char, comps={}, sit=0, goal=0, drv=false }
    local okSkin, why = pcall(spawnSkin, skin, variant())
    if okSkin then
        bodies[key] = skin
        local car, drv = carSeat(char)
        M.sit(char, car ~= nil)
        M.drive(char, drv, car)
        return true
    end
    if valid(skin.skin) then skin.skin:DestroyComponent() end
    log("PT|survivor legacy fallback %s", tostring(why))
    if not built then
        local ok, err = pcall(build)
        if not ok then log("PT|error survivor build %s", tostring(err)); M.enabled = function() return false end; return false end
    end
    local base, va = baseMaterial(), variant()
    b = { char = char, comps = {}, sit = 0, goal = 0, drv = false, drvCar = nil, armVis = { _l = false, _r = false } }
    local n = 0
    for bone, secs in pairs(built) do
        local ok, comp = pcall(attach, char, char.Mesh, bone, secs, base, va)
        if ok and comp then b.comps[bone] = comp; n = n + 1 else log("PT|error survivor part %s %s", bone, tostring(comp)) end
    end
    if b.comps.pelvis then
        local ok, err = pcall(attachRig, char, b, base, va)
        if not ok then log("PT|error survivor seat rig %s", tostring(err)) end
    end
    if b.comps.spine_03 then
        local ok, err = pcall(attachArmRig, char, b, base, va)
        if not ok then log("PT|error survivor arm rig %s", tostring(err)) end
    end
    bodies[key] = b
    local car, drv = carSeat(char)
    M.sit(char, car ~= nil)
    M.drive(char, drv, car)
    log("PT|survivor on %s parts=%d variant=%d", key, n, va == VARIANTS[1] and 1 or 2)
    return true
end

-- quaternion turning by deg about the pelvis frame's left-right axis, the sign chosen so a leg hanging down swings forward
local AXIS, SIGN
local function swing(deg)
    if not AXIS then
        AXIS = applyT(PELVIS, { 1, 0, 0 })
        local down, fwd = applyT(PELVIS, { 0, 0, -1 }), applyT(PELVIS, { 0, 1, 0 })
        -- a +90 degree turn takes a vector perpendicular to the axis to axis x vector
        local r = { AXIS[2] * down[3] - AXIS[3] * down[2], AXIS[3] * down[1] - AXIS[1] * down[3], AXIS[1] * down[2] - AXIS[2] * down[1] }
        SIGN = (r[1] * fwd[1] + r[2] * fwd[2] + r[3] * fwd[3]) > 0 and 1 or -1
    end
    local h = math.rad(deg * SIGN) / 2
    return { X = AXIS[1] * math.sin(h), Y = AXIS[2] * math.sin(h), Z = AXIS[3] * math.sin(h), W = math.cos(h) }
end
local function vecOf(a) return { X = a[1], Y = a[2], Z = a[3] } end
local function qmul(a, b)
    return {
        X = a.W * b.X + a.X * b.W + a.Y * b.Z - a.Z * b.Y,
        Y = a.W * b.Y - a.X * b.Z + a.Y * b.W + a.Z * b.X,
        Z = a.W * b.Z + a.X * b.Y - a.Y * b.X + a.Z * b.W,
        W = a.W * b.W - a.X * b.X - a.Y * b.Y - a.Z * b.Z,
    }
end
local function axisQ(ax, deg)
    local h = math.rad(deg) / 2
    local s = math.sin(h)
    return { X = ax[1] * s, Y = ax[2] * s, Z = ax[3] * s, W = math.cos(h) }
end
-- spine_03 local axes corresponding to component Left (+X), Forward (+Y), Up (+Z)
local SP_L = applyT(SPINE3, { 1, 0, 0 })
local SP_F = applyT(SPINE3, { 0, 1, 0 })
local SP_U = applyT(SPINE3, { 0, 0, 1 })

-- show/hide one arm side ("_l" or "_r") between bone-hung ALS meshes and our hinged arm rig
local function showArm(b, sfx, on)
    if not b.armRig or not b.armVis then return end
    if b.armVis[sfx] == on then return end
    b.armVis[sfx] = on
    local set = sfx == "_l" and ARM_L or ARM_R
    for bone, c in pairs(b.comps) do
        if set[bone] and valid(c) then c:SetVisibility(not on, false) end
    end
    local sh, el = b.armRig["sh" .. sfx], b.armRig["el" .. sfx]
    if valid(sh) then sh:SetVisibility(on, false) end
    if valid(el) then el:SetVisibility(on, false) end
end

local function setArmPose(b, sfx, shRot, elRot)
    if b.skin then
        b.turns["upperarm"..sfx] = shRot
        b.turns["lowerarm"..sfx] = elRot
        return
    end
    if not b.armRig then return end
    local sh, el = b.armRig["sh" .. sfx], b.armRig["el" .. sfx]
    if not (valid(sh) and valid(el)) then return end
    local shAt, elAt = armRig["sh" .. sfx].at, armRig["el" .. sfx].at
    sh:K2_SetRelativeTransform({ Rotation = shRot, Translation = vecOf(shAt), Scale3D = ID.Scale3D }, false, {}, true)
    el:K2_SetRelativeTransform({ Rotation = elRot, Translation = vecOf(sub(elAt, shAt)), Scale3D = ID.Scale3D }, false, {}, true)
end

local function steerOf(car)
    if not valid(car) then return 0 end
    local ok, s = pcall(function() return car.SteeringWheelRotationTarget end)
    if not ok or type(s) ~= "number" then return 0 end
    if math.abs(s) > 1.5 then s = s / 90 end
    return math.max(-1, math.min(1, s))
end

local function poseDriverArms(b)
    local st = steerOf(b.drvCar)
    -- Pull both hands inward & slightly higher onto the steering wheel rim (9-and-3 grip)
    local shL = qmul(axisQ(SP_L, 64 + st * 14), axisQ(SP_F, 38))
    local elL = qmul(axisQ(SP_L, 30), axisQ(SP_U, -26))
    setArmPose(b, "_l", shL, elL)
    local shR = qmul(axisQ(SP_L, 64 - st * 14), axisQ(SP_F, -38))
    local elR = qmul(axisQ(SP_L, 30), axisQ(SP_U, 26))
    setArmPose(b, "_r", shR, elR)
end

local function poseHoldArms(b)
    if b.hold == "two" then
        -- Two-handed heavy tool / carried part: right hand on rear grip, left hand forward on side/front handle
        local shR = qmul(axisQ(SP_L, 34), axisQ(SP_F, -24))
        local elR = qmul(axisQ(SP_L, 54), axisQ(SP_U, 16))
        setArmPose(b, "_r", shR, elR)
        local shL = qmul(axisQ(SP_L, 46), axisQ(SP_F, 32))
        local elL = qmul(axisQ(SP_L, 44), axisQ(SP_U, -26))
        setArmPose(b, "_l", shL, elL)
    elseif b.hold == "one" then
        -- One-handed tool (blowtorch, prybar, flashlight, flare): raise forearm forward naturally
        local shR = qmul(axisQ(SP_L, 26), axisQ(SP_F, -18))
        local elR = qmul(axisQ(SP_L, 48), axisQ(SP_U, 10))
        setArmPose(b, "_r", shR, elR)
    end
end

local function poseGesture(b, kind, elapsed)
    local u = 1
    -- the skinned body blends whole poses (armBlend); a ramp here would pull its arm through the reference A-pose
    if not b.skin and elapsed < GESTURE_BLEND then u = elapsed / GESTURE_BLEND
    elseif not b.skin and elapsed > GESTURE_TIME - GESTURE_BLEND then u = math.max(0, (GESTURE_TIME - elapsed) / GESTURE_BLEND) end
    u = u * u * (3 - 2 * u)
    local shR, elR
    if kind == "wave" then
        -- abduct right upper arm outward/upward and wave forearm left-right
        shR = qmul(axisQ(SP_L, 22 * u), axisQ(SP_F, 64 * u))
        elR = axisQ(SP_F, (62 + 26 * math.sin(elapsed * 11)) * u)
    elseif kind == "come" then
        -- reach forward and beckon with forearm
        shR = qmul(axisQ(SP_L, 66 * u), axisQ(SP_F, -30 * u))
        elR = axisQ(SP_L, (22 + 36 * (0.5 + 0.5 * math.sin(elapsed * 9))) * u)
    else -- "point"
        -- straight arm aimed forward
        shR = qmul(axisQ(SP_L, 86 * u), axisQ(SP_F, -34 * u))
        elR = axisQ(SP_L, 6 * u)
    end
    setArmPose(b, "_r", shR, elR)
end

-- poses the seated legs at u (0 standing .. 1 seated)
local function pose(b, u)
    u = u * u * (3 - 2 * u)
    for _, sfx in ipairs({ "_l", "_r" }) do
        local th, sh = b.rig["hip" .. sfx], b.rig["knee" .. sfx]
        if valid(th) and valid(sh) then
            local hip, knee = seatRig["hip" .. sfx].at, seatRig["knee" .. sfx].at
            th:K2_SetRelativeTransform({ Rotation = swing(THIGH_UP * u), Translation = vecOf(hip), Scale3D = ID.Scale3D }, false, {}, true)
            sh:K2_SetRelativeTransform({ Rotation = swing(-KNEE_BACK * u), Translation = vecOf(sub(knee, hip)), Scale3D = ID.Scale3D }, false, {}, true)
        end
    end
end

-- standing <-> seated: the bone-hung legs swap with the hinged ones while those are folded (u > 0)
local function show(b, seated)
    for bone, c in pairs(b.comps) do
        if SITTING[bone] and valid(c) then c:SetVisibility(not seated, false) end
    end
    for _, k in ipairs({ "hip_l", "knee_l", "hip_r", "knee_r" }) do
        if valid(b.rig[k]) then b.rig[k]:SetVisibility(seated, false) end
    end
end

-- Local-to-parent reference rotations for the custom steering, gesture and seat poses.
-- Apply in component space so a rolled car cannot change the elbow or knee axis.
local function refQ(name)
    local r = REF[name]
    return {X=r[4],Y=r[5],Z=r[6],W=r[7]}
end
local function inverse(q) return {X=-q.X,Y=-q.Y,Z=-q.Z,W=q.W} end
local kmlCache
local function kml()
    if not valid(kmlCache) then kmlCache = StaticFindObject("/Script/Engine.Default__KismetMathLibrary") end
    return kmlCache
end

local function bendPair(skin, pivot, first, second, q1, q2)
    local mathlib = kml()
    local base = skin:GetBoneTransformByName(FName(pivot), 1)
    local function set(name, offset, rot, parent)
        local tr = mathlib:ComposeTransforms({Translation=vecOf(offset),Rotation=rot,Scale3D=ID.Scale3D}, parent)
        skin:SetBoneTransformByName(FName(name), tr, 1)
        return tr
    end
    local root = inverse(refQ(pivot))
    local a = qmul(root, refQ(first))
    local c = qmul(root, refQ(second))
    local toLocal = pivot == "pelvis" and toPelvis or toSpine3
    local start = set(first,toLocal(pos(first)),qmul(q1,a),base)
    local firstAxes = rotOf({table.unpack(REF[first],4,7)})
    set(second,applyT(firstAxes,sub(pos(second),pos(first))),qmul(inverse(a),qmul(q2,c)),start)
end

-- Grip targets are in the visible skeleton's component space (centimetres).
-- The two links keep their rest lengths. Project the elbow down and out.
local function plus(a,b) return {a[1]+b[1],a[2]+b[2],a[3]+b[3]} end
local function times(a,s) return {a[1]*s,a[2]*s,a[3]*s} end
local function dot(a,b) return a[1]*b[1]+a[2]*b[2]+a[3]*b[3] end
local function xyz(a) return {a.X,a.Y,a.Z} end
local function rotate(q,v) return apply(rotOf({q.X,q.Y,q.Z,q.W}),v) end
local function align(a,b)
    a,b=unit(a),unit(b)
    local w=1+dot(a,b)
    if w<1e-6 then
        local v=math.abs(a[3])<.9 and {0,0,1} or {1,0,0}
        return axisQ(unit(sub(v,times(a,dot(v,a)))),180)
    end
    local k=1/math.sqrt(2*w)
    return {X=(a[2]*b[3]-a[3]*b[2])*k,Y=(a[3]*b[1]-a[1]*b[3])*k,Z=(a[1]*b[2]-a[2]*b[1])*k,W=w*k}
end
local forward,up={0,1,0},{0,0,1}
-- Centre of the closed glove in hand_r local space, mirrored on hand_l.
local PALM={-11.86,5.13,-1.38}
local function wrist(sign,axis)
    local a=unit(times({-.274,-.071,.959},sign))
    local q=align(a,axis)
    local function flat(v) return unit(sub(v,times(axis,dot(v,axis)))) end
    return qmul(align(flat(rotate(q,{-sign,0,0})),flat(forward)),q)
end
local function reach(b,sign,target,axis,orientation)
    local skin=b.skin
    local side=sign==1 and "_r" or "_l"
    local u,f,h="upperarm"..side,"lowerarm"..side,"hand"..side
    local shoulder=xyz(skin:GetBoneTransformByName(FName(u),1).Translation)
    local q=orientation or wrist(sign,axis)
    local palm=rotate(q,times(PALM,sign))
    local delta=sub(sub(target,palm),shoulder)
    local len=math.sqrt(dot(delta,delta))
    if len<.01 then return end
    local dir=times(delta,1/len)
    local arm,fore=sub(pos(f),pos(u)),sub(pos(h),pos(f))
    local l1,l2=math.sqrt(dot(arm,arm)),math.sqrt(dot(fore,fore))
    local d=math.max(6,math.min(len,l1+l2-.05))
    local x=(l1*l1-l2*l2+d*d)/(2*d)
    local pole={-.48*sign,-.15,-1}
    local perp=sub(pole,times(dir,dot(pole,dir)))
    if dot(perp,perp)<.0001 then perp={0,1,0} end
    local elbow=plus(times(dir,x),times(unit(perp),math.sqrt(math.max(0,l1*l1-x*x))))
    local hand=times(dir,d)
    local function set(name,p,r)
        skin:SetBoneTransformByName(FName(name),{Translation=vecOf(p),Rotation=r,Scale3D=ID.Scale3D},1)
    end
    set(u,shoulder,qmul(align(arm,elbow),refQ(u)))
    set(f,plus(shoulder,elbow),qmul(align(fore,sub(hand,elbow)),refQ(f)))
    local p=plus(shoulder,hand)
    set(h,p,q)
    for _,digit in ipairs({"index","middle","ring","pinky"}) do
        for j=1,3 do
            local bone=FName(digit.."_0"..j..side)
            skin:ResetBoneTransformByName(bone)
            if j>1 then
                local t=skin:GetBoneTransformByName(bone,1)
                set(digit.."_0"..j..side,xyz(t.Translation),qmul(axisQ(axis,-sign*(j==2 and 32 or 28)),t.Rotation))
            end
        end
    end
    return p,q
end

local function wheelTargets(b,now)
    if not valid(b.drvCar) then return end
    if not valid(b.wheel) or not b.wheel:IsVisible() then
        if now<(b.nextWheel or 0) then return end
        b.nextWheel=now+1
        local function scan(actor)
            for _,ref in ipairs(actor:K2_GetComponentsByClass(StaticFindObject("/Script/Engine.StaticMeshComponent"))) do
                local c=ref:get()
                if valid(c) and c:IsVisible() and valid(c.StaticMesh) and c.StaticMesh:GetFName():ToString():find("SteeringWheel",1,true) then
                    b.wheel=c
                    return true
                end
            end
        end
        if not scan(b.drvCar) then
            local attached={}
            b.drvCar:GetAttachedActors(attached,true)
            for _,e in ipairs(attached) do local a=e:get(); if valid(a) and scan(a) then break end end
        end
        if not valid(b.wheel) or not b.wheel:IsVisible() then return end
    end
    local k=kml()
    local t=k:MakeRelativeTransform(b.wheel:K2_GetComponentToWorld(),b.skin:K2_GetComponentToWorld())
    local bounds=b.wheel.StaticMesh:GetBounds()
    local radius=math.min(bounds.BoxExtent.Y,bounds.BoxExtent.Z)-1.2
    local center=xyz(k:TransformLocation(t,{X=bounds.Origin.X-bounds.BoxExtent.X+1.2,Y=bounds.Origin.Y,Z=bounds.Origin.Z}))
    if not b.wlog then log("PT|wheel center %.1f %.1f %.1f",table.unpack(center)); b.wlog=true end
    local right=rotate(t.Rotation,{0,1,0})
    local tangent=rotate(t.Rotation,up)
    if right[1]>0 then right=times(right,-1) end
    if tangent[3]<0 then tangent=times(tangent,-1) end
    for _,sign in ipairs({1,-1}) do
        if sign==-1 or not b.gest then reach(b,sign,plus(center,times(right,radius*sign*t.Scale3D.Y)),tangent) end
    end
    return true
end
-- Main mesh grip centres in UE centimetres. X aims down the tool, Y points right.
local grips={
    scrap={{-15.5,-8,1},{20,-29,-12},{0,1,-.22},{0,-1,0}},
    scrap2={{-15.5,-8,1},{20,-29,-12},{0,1,-.22},{0,-1,0}},
    hammer={{-50,0,0},{-11,-54,-2},{.36,1,0}},
    vac={{-1,10.4,38.6},{30,-58,-2},{.36,1,0},{.69,0,.724}},
    heal={{-6,0,-5}},
}
-- Mesh-local contact (cm), pitch, and optional palm direction in body space.
-- Two-handed items use a second mesh-local contact on the opposite edge.
local staticGrips={
    Unlocker_01={-3.9,0,50,189,yaw=270,axis={0,.156,.988}},
    Flashlight_01={0,0,-7,81,axis={0,.988,.156}},
    Flashlight_Camping_01={-13,.5,3,0,axis={0,.98,.2}},
    BioLantern_01={0,0,69,0,axis={1,0,0},at={-31,39,133}},
    Flare_01={0,0,-7.4,0},
    BioFlare_01={0,0,-7,0},
    FlareGun_01={-9.5,0,-6,0,axis={0,.39,.92}},
    FlareGun_01_Bio={-9.5,0,-8,0,axis={0,.32,.95}},
    ItemHarvester_Cutter_01={-11,0,-11,0,axis={0,.65,.76},at={-11,12,121},left={20,-1,-4},yaw=119},
    ItemHarvester_Cutter_02={-4,0,-11,0,axis={0,.23,.97},at={-14,24,118},left={17,-7,1},yaw=109},
    EvolutionWand_01={-18,-4,3,-78,axis={0,.21,.978},at={-28,41,108}},
    MedPack_01={0,19,17,0,at={-19,37,115},left={0,-19,17}},
    Meat_01={0,8,7.1,0},
    SoupCan_01={0,5.5,10,0},
    TunaCan_01={0,7.5,7.5,0},
    SardineCan_01={0,8,7.3,0},
    MRE_01={0,14,7,0,at={-14,40,113},left={0,-14,7}},
}
function M.contact(name)
    return staticGrips[name:gsub("^SM_Tool_",""):gsub("^SM_",""):gsub("_World$","")]
end
function M.toolAnchor(char,path)
    local b=bodies[char:GetFullName()]
    local key=path:match("/SM_Tool_(.-)_World%.") or path:match("/SM_([^/%.]+)%.")
    return b and b.skin and staticGrips[key] or nil
end
local function staticAxis(anchor)
    return anchor and anchor.axis and unit(anchor.axis) or up
end
local function itemRotation(anchor)
    return qmul(axisQ({1,0,0},-anchor[4]),axisQ(up,anchor.yaw or 90))
end
function M.pivot(anchor)
    local rot=qmul(inverse(wrist(1,staticAxis(anchor))),itemRotation(anchor))
    return {Rotation=rot,Translation=vecOf(sub(PALM,rotate(rot,anchor))),Scale3D=ID.Scale3D}
end
-- UE actor forward/right are +X/+Y. The survivor faces +Y, right is -X.
function M.toolDelta(rest,pos,q,frame)
    local basis=qmul(axisQ(up,90),frame)
    local dr=qmul(q,inverse(rest))
    return rotate(basis,sub(xyz(pos),rest)),qmul(qmul(basis,dr),inverse(basis))
end

local zero={0,0,0}
local neutral={X=0,Y=0,Z=0,W=1}
local function motionAt(b,now)
    local p=b.motion
    if not p then return zero,neutral end
    local dt=now-p.at
    if dt>.25 and not p.done then
        -- A lost stop or interrupted montage must not leave the arm raised.
        p={at=now,v=p.to,q=p.rot,to=zero,rot=neutral,done=true}
        b.motion=p
        dt=0
    end
    local t=math.min(1,dt/(p.done and .08 or .034))
    if t>=1 then
        if p.done then b.motion=nil end
        return p.to,p.rot
    end
    local a,c=p.q,p.rot
    local u=1-t
    local w=(a.X*c.X+a.Y*c.Y+a.Z*c.Z+a.W*c.W)<0 and -t or t
    local x,y,z,r=u*a.X+w*c.X,u*a.Y+w*c.Y,u*a.Z+w*c.Z,u*a.W+w*c.W
    local k=1/math.sqrt(x*x+y*y+z*z+r*r)
    return plus(times(p.v,u),times(p.to,t)),{X=x*k,Y=y*k,Z=z*k,W=r*k}
end
function M.toolPose(char,v,q)
    local b=bodies[char:GetFullName()]
    if not b or not b.anchor then return end
    local now=os.clock()
    local start,rot=motionAt(b,now)
    b.motion={at=now,v=start,q=rot,to=v or zero,rot=q or neutral,done=not v}
end
local function holdStatic(b)
    local a=b.anchor
    local at=a and a.at or {-21,36,117}
    local offset,rot=motionAt(b,os.clock())
    at=plus(at,offset)
    local axis=staticAxis(a)
    reach(b,1,at,rotate(rot,axis),qmul(rot,wrist(1,axis)))
    if a and a.left then
        local left=a.leftAxis or up
        local contact=plus(at,rotate(qmul(rot,itemRotation(a)),sub(a.left,a)))
        reach(b,-1,contact,rotate(rot,left),qmul(rot,wrist(-1,left)))
    end
end
local function holdTool(b)
    local g=b.grip
    if not g or not valid(g.actor) or not valid(g.mesh) then return false end
    local k=kml()
    local profile=grips[g.kind]
    -- The BP origin includes the hidden first-person arms. Cancel the actual
    -- body component's offset and rotation, retaining the world-size multiplier.
    local localMesh=k:MakeRelativeTransform(g.mesh:K2_GetComponentToWorld(),g.actor:GetTransform())
    local aim = M.aimOf(b.char)
    local pitch = aim.Pitch
    if pitch>180 then pitch=pitch-360 end
    local lateral=(g.kind=="scrap" or g.kind=="scrap2") and -19 or 0
    local rot=qmul(axisQ({1,0,0},math.max(-15,math.min(17,pitch*.5))),axisQ(up,90+lateral))
    local function offset(v)
        return rotate(rot,times({v[1]*localMesh.Scale3D.X,v[2]*localMesh.Scale3D.Y,v[3]*localMesh.Scale3D.Z},g.scale))
    end
    local span=profile[2] and offset(sub(profile[2],profile[1])) or {0,0,0}
    local right={-math.min(30,math.max(13,span[1]*.5)),math.min(35,43-span[2]),123}
    if g.kind=="scrap" or g.kind=="scrap2" then
        -- Keep the engine away from the torso with the rear handle beside the hip.
        right[1],right[3]=-29,130
    end
    if not g.logged then log("PT|grip %s %.2f span %.1f %.1f %.1f",g.kind,g.scale,table.unpack(span)); g.logged=true end
    local p,q=reach(b,1,right,unit(rotate(rot,profile[4] or up)))
    if not p then return false end
    local origin=sub(plus(p,rotate(q,PALM)),offset(profile[1]))
    local actorRot=qmul(rot,inverse(localMesh.Rotation))
    local actorPos=sub(origin,rotate(actorRot,times(xyz(localMesh.Translation),g.scale)))
    g.actor:K2_SetActorRelativeTransform({
        Translation=vecOf(rotate(inverse(q),sub(actorPos,p))),Rotation=qmul(inverse(q),actorRot),
        Scale3D={X=g.scale,Y=g.scale,Z=g.scale}},false,{},true)
    if profile[2] then
        reach(b,-1,plus(origin,offset(profile[2])),unit(rotate(rot,profile[3])))
    end
    return true
end

-- Blending of the skinned arms: rotations only, so the upper arm and forearm keep their lengths on the way.
local ARM_CHAIN = { _l = { "upperarm_l", "lowerarm_l", "hand_l" }, _r = { "upperarm_r", "lowerarm_r", "hand_r" } }
local function armRead(skin, side)
    local out = {}
    for i, name in ipairs(ARM_CHAIN[side]) do
        local q = skin:GetBoneTransformByName(FName(name), 1).Rotation
        out[i] = { X = q.X, Y = q.Y, Z = q.Z, W = q.W }
    end
    return out
end
local function armMix(skin, side, from, k)
    local to = armRead(skin, side)
    for i, name in ipairs(ARM_CHAIN[side]) do
        local a, c = from[i], to[i]
        local u, w = 1 - k, (a.X * c.X + a.Y * c.Y + a.Z * c.Z + a.W * c.W) < 0 and -k or k
        local x, y, z, r = u * a.X + w * c.X, u * a.Y + w * c.Y, u * a.Z + w * c.Z, u * a.W + w * c.W
        local n = 1 / math.sqrt(x * x + y * y + z * z + r * r)
        local at = skin:GetBoneTransformByName(FName(name), 1).Translation -- follows the parent already turned
        skin:SetBoneTransformByName(FName(name), { Translation = { X = at.X, Y = at.Y, Z = at.Z },
            Rotation = { X = x * n, Y = y * n, Z = z * n, W = r * n }, Scale3D = ID.Scale3D }, 1)
    end
end
-- call before posing (the skin holds the game's animation): notes what poses each arm and where it starts from
local function armStart(b, side, now)
    local holding = b.hold and b.sit == 0 and "hold" .. b.hold
    local key = side == "_r" and b.gest and "gest" .. b.gest.t0 or b.drv and "drive"
        or not b.gest and holding or nil
    local st = b.arm[side]
    if key ~= st.key then
        st.from = st.last or armRead(b.skin, side)
        st.key, st.at = key, now
    end
end
-- call after posing
local function armBlend(b, side, now)
    local st = b.arm[side]
    if st.from then
        local k = (now - st.at) / ARM_BLEND
        if k < 1 then armMix(b.skin, side, st.from, k * k * (3 - 2 * k)) else st.from = nil end
    end
    st.last = (st.key or st.from) and armRead(b.skin, side) or nil
end

-- Real camera aim replication (fixes ALS +-70 deg Turn-in-Place yaw lag on remote players!):
-- UE4 replicates ActorRotation.Yaw (feet/capsule) and RemoteViewPitch, NOT ControlRotation.Yaw.
-- Broadcasting the player's real camera yaw & pitch lets the remote Rogue body, head, hands, and flashlight
-- face the exact object/direction the player is looking at!
local aimSync = { remote = {}, lastYaw = nil, lastPitch = nil, sentAt = 0, ids = {} }
local function wrapDeg(a) return (a + 180) % 360 - 180 end
do
    local UEHelpers = require("UEHelpers")
    local net = require("net")
    local safety = require("safety")
    RegisterLoadMapPreHook(function() aimSync.remote, aimSync.ids, aimSync.lastYaw, aimSync.lastPitch = {}, {}, nil, nil end)
    net.share("g.surv.aim", function(_, payload, from)
        local y, p = payload:match("^([%-%.%d]+)|([%-%.%d]+)$")
        y, p = tonumber(y), tonumber(p)
        if not (y and p) or math.abs(y) > 720 or math.abs(p) > 720 then return end
        aimSync.remote[from] = { yaw = wrapDeg(y), pitch = wrapDeg(p), at = os.clock() }
    end, true)
    LoopInGameThreadWithDelay(50, function()
        if not safety.active() then return end
        pcall(function()
            local pc = UEHelpers.GetPlayerController()
            if not valid(pc) then return end
            local r = pc:GetControlRotation()
            local y, p = wrapDeg(r.Yaw), wrapDeg(r.Pitch)
            local t = os.clock()
            if not aimSync.lastYaw
                or math.abs(wrapDeg(y - aimSync.lastYaw)) > 1.2
                or math.abs(wrapDeg(p - aimSync.lastPitch)) > 1.5
                or t - aimSync.sentAt > 1.2 then
                aimSync.lastYaw, aimSync.lastPitch, aimSync.sentAt = y, p, t
                net.send("g.surv.aim", string.format("%.1f|%.1f", y, p))
            end
        end)
    end)
    function M.aimOf(char)
        if valid(char) then
            local key = char:GetFullName()
            local pid = aimSync.ids[key]
            if not pid or pid < 0 then
                pid = net.idOf(char)
                aimSync.ids[key] = pid
            end
            local a = pid and aimSync.remote[pid]
            if a and os.clock() - a.at < 4.0 then
                return { Pitch = a.pitch, Yaw = a.yaw, Roll = 0 }
            end
        end
        return valid(char) and char:GetBaseAimRotation() or { Pitch = 0, Yaw = 0, Roll = 0 }
    end
end

updateSkin = function(b, now)
    local skin = b.skin
    local dt = math.min(0.1, math.max(0.001, now - (b.last or now)))
    skin:CopyPoseFromSkeletalComponent(b.char.Mesh)
    local step = dt / SIT_TIME
    b.last = now
    b.sit = b.goal > b.sit and math.min(b.goal,b.sit+step) or math.max(b.goal,b.sit-step)
    -- Smoothly align the Rogue mesh yaw with the player's real camera ControlRotation.Yaw when on foot
    -- (eliminates ALS's +-70 deg capsule lag while keeping seated bodies squarely aligned with the car seat!).
    local aim = M.aimOf(b.char)
    local charYaw = b.char:K2_GetActorRotation().Yaw
    local deltaYaw = wrapDeg(aim.Yaw - charYaw)
    local targetSkinYaw = (b.sit == 0 and not inCar(b.char)) and deltaYaw or 0
    local alpha = 1 - math.exp(-15 * dt)
    b.skinYawOffset = (b.skinYawOffset or 0) + wrapDeg(targetSkinYaw - (b.skinYawOffset or 0)) * alpha
    if math.abs(b.skinYawOffset) > 0.05 or (b.appliedSkinYaw or 0) ~= 0 then
        local sy = math.abs(b.skinYawOffset) > 0.05 and b.skinYawOffset or 0
        b.appliedSkinYaw = sy
        skin:K2_SetRelativeRotation({ Pitch = 0, Yaw = sy, Roll = 0 }, false, {}, true)
    end
    -- Subtle head look pitch (and seated head yaw) so partners visibly look up/down and glance sideways in the car.
    local headPitch = math.max(-35, math.min(35, wrapDeg(aim.Pitch) * 0.6))
    local headYaw = (b.sit > 0 or inCar(b.char)) and math.max(-55, math.min(55, deltaYaw)) or 0
    b.headPitch = (b.headPitch or 0) + (headPitch - (b.headPitch or 0)) * alpha
    b.headYaw = (b.headYaw or 0) + (headYaw - (b.headYaw or 0)) * alpha
    if math.abs(b.headPitch) > 0.5 or math.abs(b.headYaw) > 0.5 then
        local hName = FName("head")
        local hRot = skin:GetBoneRotationByName(hName, 1) -- EBoneSpaces::ComponentSpace (1)
        if hRot then
            local qBase = kml():Conv_RotatorToTransform(hRot).Rotation
            local qLook = qmul(axisQ(up, b.headYaw), axisQ({1, 0, 0}, b.headPitch))
            local qFinal = qmul(qLook, qBase)
            local rFinal = kml():Quat_Rotator(qFinal)
            skin:SetBoneRotationByName(hName, rFinal, 1)
        end
    end
    if b.sit > 0 then
        local u = b.sit*b.sit*(3-2*b.sit)
        for _,side in ipairs({"_l","_r"}) do
            skin:ResetBoneTransformByName(FName("foot"..side))
            skin:ResetBoneTransformByName(FName("ball"..side))
            bendPair(skin,"pelvis","thigh"..side,"calf"..side,swing(THIGH_UP*u),swing(-KNEE_BACK*u))
        end
    end
    if b.gest and now-b.gest.t0>=GESTURE_TIME then b.gest=nil end
    b.arm = b.arm or { _l = {}, _r = {} }
    armStart(b, "_l", now)
    armStart(b, "_r", now)
    if b.drv or b.gest or (b.hold and b.sit == 0) then
        b.turns = {}
        if b.drv then
            if not wheelTargets(b,now) then poseDriverArms(b) end
        elseif b.hold and b.sit == 0 and not b.gest and not holdTool(b) then
            if b.hold=="one" then holdStatic(b)
            elseif b.anchor then
                local k=kml()
                local t=k:MakeRelativeTransform(b.char:GetTransform(),skin:K2_GetComponentToWorld())
                local a=b.anchor
                for _,sign in ipairs({1,-1}) do
                    local target=xyz(k:TransformLocation(t,{X=a.x,Y=sign*a.y,Z=a.z}))
                    reach(b,sign,target,a.side and up or {-sign,0,0})
                end
            else poseHoldArms(b) end
        end
        if b.gest then poseGesture(b,b.gest.kind,now-b.gest.t0) end
        for _,side in ipairs({"_l","_r"}) do
            local u,f = "upperarm"..side,"lowerarm"..side
            if b.turns[u] then
                skin:ResetBoneTransformByName(FName("hand"..side))
                bendPair(skin,"spine_03",u,f,b.turns[u],b.turns[f])
            end
        end
        if b.gest and b.gest.kind == "wave" then -- the hand trails the forearm's swing
            local hand = FName("hand_r")
            local t = skin:GetBoneTransformByName(hand, 1)
            local q = qmul(axisQ({ 0, 1, 0 }, 16 * math.cos((now - b.gest.t0) * 11)),
                { X = t.Rotation.X, Y = t.Rotation.Y, Z = t.Rotation.Z, W = t.Rotation.W })
            skin:SetBoneTransformByName(hand, { Translation = { X = t.Translation.X, Y = t.Translation.Y, Z = t.Translation.Z },
                Rotation = q, Scale3D = ID.Scale3D }, 1)
        end
    end
    armBlend(b, "_l", now)
    armBlend(b, "_r", now)
end

local moving = {} -- character full name -> body while its legs fold or unfold
local armActive = {} -- character full name -> body while driving or gesturing
LoopInGameThreadWithDelay(16, function()
    for key,b in pairs(bodies) do
        if b.skin then
            if valid(b.char) and valid(b.skin) and valid(b.char.Mesh) then
                local ok,err = pcall(updateSkin,b,os.clock())
                if not ok and not b.reported then log("PT|error survivor pose %s",tostring(err)); b.reported=true end
            else
                if valid(b.skin) then b.skin:DestroyComponent() end
                bodies[key]=nil
            end
        end
    end
    if next(moving) then
        for key, b in pairs(moving) do
            local ok = pcall(function()
                if not valid(b.char) then moving[key] = nil; return end
                local now = os.clock()
                local step = (now - (b.last or now)) / SIT_TIME
                b.last = now
                b.sit = b.goal > b.sit and math.min(b.goal, b.sit + step) or math.max(b.goal, b.sit - step)
                pose(b, b.sit)
                if b.sit == b.goal then
                    moving[key] = nil
                    if b.sit == 0 then show(b, false) end
                end
            end)
            if not ok then moving[key] = nil end
        end
    end
    if next(armActive) then
        local now = os.clock()
        for key, b in pairs(armActive) do
            local ok = pcall(function()
                if not valid(b.char) or not b.armRig then armActive[key] = nil; return end
                -- re-check driver attachment if driving
                if b.drv and not valid(b.drvCar) then
                    local car, drv = carSeat(b.char)
                    b.drv, b.drvCar = drv, car
                end
                local g = b.gest
                if g and now - g.t0 >= GESTURE_TIME then b.gest, g = nil, nil end
                if g then
                    if b.drv then
                        -- left hand keeps holding wheel, right arm plays gesture
                        showArm(b, "_l", true)
                        showArm(b, "_r", true)
                        poseDriverArms(b)
                        poseGesture(b, g.kind, now - g.t0)
                    else
                        showArm(b, "_l", false)
                        showArm(b, "_r", true)
                        poseGesture(b, g.kind, now - g.t0)
                    end
                elseif b.drv then
                    showArm(b, "_l", true)
                    showArm(b, "_r", true)
                    poseDriverArms(b)
                else
                    showArm(b, "_l", false)
                    showArm(b, "_r", false)
                    armActive[key] = nil
                end
            end)
            if not ok then armActive[key] = nil end
        end
    end
end)

-- seated (car.lua sitPose; it also hides the mannequin's thigh bones): the legs fold into a sitting pose over SIT_TIME, and back
function M.sit(char, on)
    local b = bodies[char:GetFullName()]
    if b and b.skin then b.goal=on and 1 or 0; if not on then b.drv=false; b.drvCar=nil end; return end
    if not b or not b.rig or b.goal == (on and 1 or 0) then return end
    b.goal = on and 1 or 0
    if on then
        pose(b, b.sit)
        show(b, true)
    end
    b.last = os.clock()
    moving[char:GetFullName()] = b
    if on then
        local car, drv = carSeat(char)
        if drv then M.drive(char, true, car) end
    elseif b.drv then
        M.drive(char, false)
    end
end

-- driver steering hands pose: active whenever a remote survivor sits in the driver seat
function M.drive(char, on, car)
    local key = char:GetFullName()
    local b = bodies[key]
    if b and b.skin then
        if not on then b.wheel=nil; b.nextWheel=nil end
        b.drv=on
        b.drvCar=on and (car or carSeat(char)) or nil
        return
    end
    if not b or not b.armRig then return end
    local want = on and true or false
    if b.drv == want and (not want or b.drvCar == car) then return end
    b.drv = want
    b.drvCar = want and (car or (carSeat(char))) or nil
    if want then
        showArm(b, "_l", true)
        showArm(b, "_r", true)
        poseDriverArms(b)
        armActive[key] = b
    elseif not b.gest then
        showArm(b, "_l", false)
        showArm(b, "_r", false)
        armActive[key] = nil
    end
end

-- synced procedural gesture on a remote survivor ("wave", "come", "point")
function M.gesture(char, kind)
    if not valid(char) then return false end
    local key = char:GetFullName()
    local b = bodies[key]
    if b and b.skin then b.gest={kind=kind or "wave",t0=os.clock()}; return true end
    if not b or not b.armRig then return false end
    b.gest = { kind = kind or "wave", t0 = os.clock() }
    showArm(b, "_r", true)
    poseGesture(b, b.gest.kind, 0)
    armActive[key] = b
    return true
end

-- Tool-holding arm pose on the skinned Rogue body ("one" | "two" | nil)
function M.hold(char, mode, grip, anchor)
    if not valid(char) then return end
    local b = bodies[char:GetFullName()]
    if b and b.skin then b.hold,b.grip,b.anchor,b.motion = mode,grip,anchor,nil end
end

-- Attach tools to the same visible wrist during gestures and steering.
function M.handMesh(char)
    local b = bodies[char:GetFullName()]
    return b and valid(b.skin) and b.skin or char.Mesh
end

-- for the scenario: the part components of a character by bone
function M.parts(char) local b = bodies[char:GetFullName()]; return b and b.comps or {} end

return M
