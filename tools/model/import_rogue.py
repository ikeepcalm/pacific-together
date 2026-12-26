import unreal
import os
for side in ('Host','Guest'):
    task=unreal.AssetImportTask()
    task.filename=os.path.join(unreal.Paths.project_dir(),'SK_Rogue'+side+'.fbx')
    task.destination_path='/Game/PacificTogether/Players'
    task.automated=True
    task.replace_existing=True
    task.save=True
    ui=unreal.FbxImportUI()
    ui.automated_import_should_detect_type=False
    ui.mesh_type_to_import=unreal.FBXImportType.FBXIT_SKELETAL_MESH
    ui.import_as_skeletal=True
    ui.import_mesh=True
    ui.import_materials=False
    ui.import_textures=False
    ui.import_animations=False
    ui.create_physics_asset=False
    task.options=ui
    unreal.AssetToolsHelpers.get_asset_tools().import_asset_tasks([task])
    assert task.imported_object_paths
    for path in task.imported_object_paths:
        asset=unreal.load_asset(path)
        if isinstance(asset,unreal.SkeletalMesh):
            assert unreal.EditorAssetLibrary.save_loaded_asset(asset.get_editor_property("skeleton"),False)
            unreal.log_warning("ROGUE SLOTS "+str([str(x.get_editor_property("material_slot_name")) for x in asset.get_editor_property("materials")]))

# Both skin and lit eyes need the skeletal vertex factory in cooked builds.
lib=unreal.MaterialEditingLibrary
path='/Game/PacificTogether/Players'
name='M_Rogue'
m=unreal.EditorAssetLibrary.load_asset(path+'/'+name) if unreal.EditorAssetLibrary.does_asset_exist(path+'/'+name) else unreal.AssetToolsHelpers.get_asset_tools().create_asset(name,path,unreal.Material,unreal.MaterialFactoryNew())
lib.delete_all_material_expressions(m)
m.set_editor_property('used_with_skeletal_mesh',True)
m.set_editor_property('two_sided',True)
for i,(key,channel) in enumerate([('Color',unreal.MaterialProperty.MP_BASE_COLOR),('Light',unreal.MaterialProperty.MP_EMISSIVE_COLOR)]):
    node=lib.create_material_expression(m,unreal.MaterialExpressionVectorParameter,-400,i*240)
    node.set_editor_property('parameter_name',key)
    node.set_editor_property('default_value',unreal.LinearColor(0,0,0,1))
    assert lib.connect_material_property(node,'',channel)
lib.recompile_material(m)
assert unreal.EditorAssetLibrary.save_loaded_asset(m,False)
