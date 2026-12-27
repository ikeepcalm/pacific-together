"""Cook parameter-only instances. The packer redirects their parents to stock materials."""
import unreal

lib = unreal.MaterialEditingLibrary
tools = unreal.AssetToolsHelpers.get_asset_tools()
dest = "/Game/PacificTogether/VFX"

def asset(name, cls, factory):
    path = dest + "/" + name
    if unreal.EditorAssetLibrary.does_asset_exist(path):
        return unreal.EditorAssetLibrary.load_asset(path)
    return tools.create_asset(name, dest, cls, factory())

parent = asset("M_VacTemplate", unreal.Material, unreal.MaterialFactoryNew)
lib.delete_all_material_expressions(parent)
param = lib.create_material_expression(parent, unreal.MaterialExpressionScalarParameter, -200, 0)
param.set_editor_property("parameter_name","FPFOVBlend")
param.set_editor_property("default_value",1.0)
lib.connect_material_property(param,"",unreal.MaterialProperty.MP_EMISSIVE_COLOR)
lib.recompile_material(parent)
assert unreal.EditorAssetLibrary.save_loaded_asset(parent,False)
for suffix in ("","Lighting"):
    inst=asset("MI_extractor2Core"+suffix+"_3P",unreal.MaterialInstanceConstant,unreal.MaterialInstanceConstantFactoryNew)
    lib.set_material_instance_parent(inst,parent)
    lib.set_material_instance_scalar_parameter_value(inst,"FPFOVBlend",0.0)
    lib.update_material_instance(inst)
    assert unreal.EditorAssetLibrary.save_loaded_asset(inst,False)
