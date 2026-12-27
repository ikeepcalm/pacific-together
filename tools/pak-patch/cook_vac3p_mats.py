"""UE 4.27 Editor Python script: create & compile M_extractor2Core_3P and M_extractor2CoreLighting_3P.

Both materials are BLEND_Additive, MSM_Unlit, bUsedWithNiagaraMeshParticles=True, TwoSided=False,
with ZERO WorldPositionOffset (no MF_WeaponFOV / MFL_WeaponFOV / MPC_FPFOV), so NS_Extractor2_core_3P
stays 100% locked inside the glass orb in 3rd person regardless of camera angle or FOV.

"""
import unreal

lib = unreal.MaterialEditingLibrary
asset_tools = unreal.AssetToolsHelpers.get_asset_tools()
DEST = "/Game/PacificTogether/VFX"

def get_or_create_mat(name: str):
    full = DEST + "/" + name
    if unreal.EditorAssetLibrary.does_asset_exist(full):
        m = unreal.EditorAssetLibrary.load_asset(full)
    else:
        m = asset_tools.create_asset(name, DEST, unreal.Material, unreal.MaterialFactoryNew())
    lib.delete_all_material_expressions(m)
    m.set_editor_property("blend_mode", unreal.BlendMode.BLEND_ADDITIVE)
    m.set_editor_property("shading_model", unreal.MaterialShadingModel.MSM_UNLIT)
    m.set_editor_property("two_sided", False)
    m.set_editor_property("used_with_niagara_mesh_particles", True)
    return m


# 1. M_extractor2Core_3P: sharp swirling fiery red-orange wisps with dark gaps (no bloom blowout)
m_core = get_or_create_mat("M_extractor2Core_3P")

# Wrap the longitude continuously. Curved bands and breaks follow the mesh,
# so moving the observer cannot slide the pattern across the globe.
uv = lib.create_material_expression(m_core, unreal.MaterialExpressionTextureCoordinate, -760, -160)
time = lib.create_material_expression(m_core, unreal.MaterialExpressionTime, -760, 40)
fire = lib.create_material_expression(m_core, unreal.MaterialExpressionCustom, -400, -160)
inputs = []
for name in ("GlobeUV", "Seconds"):
    pin = unreal.CustomInput()
    pin.set_editor_property("input_name", name)
    inputs.append(pin)
fire.set_editor_property("inputs", inputs)
fire.set_editor_property("output_type", unreal.CustomMaterialOutputType.CMOT_FLOAT3)
fire.set_editor_property("code", """
float a = GlobeUV.x * 6.2831853 + Seconds * 1.15;
float h = GlobeUV.y * 2 - 1;
float t = Seconds * 1.8;
float curl = a + 2.8*h + .38*sin(3*a - 5*h + t);
float warp = sin(5*curl + 13*h - t) + .5*sin(11*a - 19*h + t);
float band = 10*h + 1.55*sin(2*curl + t) + .45*warp;
float gate = smoothstep(.12,.95, sin(3*curl - t + .55*warp));
float ridge = saturate(1 - abs(sin(band)) * 1.6);
float heat = gate * ridge * (1-smoothstep(.42,.91,abs(h)));
float spark = heat*heat;
return float3(1,.018,.002)*heat*1.6 + float3(1,.185,.008)*spark*3.2;
""")
assert lib.connect_material_expressions(uv, "", fire, "GlobeUV")
assert lib.connect_material_expressions(time, "", fire, "Seconds")
pcol = lib.create_material_expression(m_core, unreal.MaterialExpressionParticleColor, 180, 100)
mul_final = lib.create_material_expression(m_core, unreal.MaterialExpressionMultiply, 480, -120)
lib.connect_material_expressions(fire, "", mul_final, "A")
lib.connect_material_expressions(pcol, "A", mul_final, "B")

assert lib.connect_material_property(mul_final, "", unreal.MaterialProperty.MP_EMISSIVE_COLOR)
lib.recompile_material(m_core)
assert unreal.EditorAssetLibrary.save_loaded_asset(m_core, False)
unreal.log_warning("VAC3P SAVED M_extractor2Core_3P")


# 2. M_extractor2CoreLighting_3P: subtle deep-red bowl glow (no yellow floodlight blowout)
m_light = get_or_create_mat("M_extractor2CoreLighting_3P")

fres = lib.create_material_expression(m_light, unreal.MaterialExpressionFresnel, -700, 60)
fres.set_editor_property("exponent", 2.2)
fres.set_editor_property("base_reflect_fraction", 0.0)

one_minus = lib.create_material_expression(m_light, unreal.MaterialExpressionOneMinus, -500, 60)
lib.connect_material_expressions(fres, "", one_minus, "")

lcol = lib.create_material_expression(m_light, unreal.MaterialExpressionConstant3Vector, -500, -160)
lcol.set_editor_property("constant", unreal.LinearColor(0.009, 0.00035, 0.00005, 1.0))

mul_l = lib.create_material_expression(m_light, unreal.MaterialExpressionMultiply, -280, -40)
lib.connect_material_expressions(lcol, "", mul_l, "A")
lib.connect_material_expressions(one_minus, "", mul_l, "B")

lpcol = lib.create_material_expression(m_light, unreal.MaterialExpressionParticleColor, -280, 140)
lmul_final = lib.create_material_expression(m_light, unreal.MaterialExpressionMultiply, -80, 20)
lib.connect_material_expressions(mul_l, "", lmul_final, "A")
lib.connect_material_expressions(lpcol, "A", lmul_final, "B")

assert lib.connect_material_property(lmul_final, "", unreal.MaterialProperty.MP_EMISSIVE_COLOR)
lib.recompile_material(m_light)
assert unreal.EditorAssetLibrary.save_loaded_asset(m_light, False)
unreal.log_warning("VAC3P SAVED M_extractor2CoreLighting_3P")
