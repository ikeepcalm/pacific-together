"""Export just the two Rogue skins from the preview, without test items or pose."""
import bpy as b
from pathlib import Path
out=Path(b.data.filepath).parent
for side in ('Host','Guest'):
    rig=b.data.objects['Rogue | '+side]
    b.ops.object.select_all(action='DESELECT')
    rig.name='Armature'
    rig.location=(0,0,0)
    rig.rotation_euler=(0,0,0)
    rig.data.pose_position='REST'
    rig.select_set(True)
    b.context.view_layer.objects.active=rig
    for o in rig.children:
        if o.type=='MESH' and not o.hide_render:
            o.name="Rogue_"+o.name
            o.select_set(True)
            for i,slot in enumerate(o.material_slots):
                slot.material.name='PT_Slot'+str(i)
    b.context.view_layer.update()
    b.ops.export_scene.fbx(filepath=str(out/('SK_Rogue'+side+'.fbx')),
        use_selection=True,object_types={'MESH','ARMATURE'},add_leaf_bones=False,
        use_mesh_modifiers=False,bake_anim=False,global_scale=1,apply_unit_scale=False,apply_scale_options='FBX_SCALE_NONE',
        mesh_smooth_type='FACE', path_mode='STRIP')
    rig.name='Rogue | '+side
    for m in b.data.materials:
        if m.name.startswith('PT_Slot'):m.name=side+m.name
