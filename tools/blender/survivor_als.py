"""Build separate ALS-compatible original Rogue variants from the user's extracted mannequin.
Run in Blender background with factory startup. No changes to the game or source assets."""
from pathlib import Path
import bpy as b
from math import sin,cos,pi,radians
from mathutils import Vector as V, Quaternion as Q,Matrix
root=Path(__file__).resolve().parents[2]
src=root/'local/exported_for_blender'
out=root/'local/survivor-als'
out.mkdir(exist_ok=True)
b.ops.wm.read_factory_settings(use_empty=True)
sc=b.context.scene
def load(name):
    b.ops.import_scene.gltf(filepath=str(next(src.rglob(name+'.gltf'))))
    return next(o for o in sc.objects if o.type=='MESH' and o.name.startswith(name))
def mat(name,c,rough=.58,metal=0,glow=0):
    m=b.data.materials.new(name)
    m.diffuse_color=(*c,1)
    m.use_nodes=True
    p=m.node_tree.nodes.get('Principled BSDF')
    p.inputs['Base Color'].default_value=m.diffuse_color
    p.inputs['Roughness'].default_value=rough
    p.inputs['Metallic'].default_value=metal
    if glow:
        p.inputs['Emission Color'].default_value=m.diffuse_color
        p.inputs['Emission Strength'].default_value=glow
    return m
import re,bmesh
from collections import defaultdict
from mathutils.kdtree import KDTree
body=load('Mannequin')
rig=body.find_armature()
b.data.objects.remove(body,do_unlink=True)
rig.name='Rogue | Host'
def bone(n):return rig.data.bones[n].head_local.copy()
source=(root/'mod/PacificTogether/Scripts/player/survivor_mesh.lua').read_text()
def xyz(s):
    x,y,z=map(float,s.split(','))
    return V((x,-y,z))*.01
origin={}
directions={}
sections=defaultdict(list)
for line in source.splitlines():
    header=re.search(r'(\w+) = { dir = {([^}]+)}.*at = {([^}]+)}',line)
    if header:
        n,d,c=header.groups()
        origin[n]=xyz(c)
        directions[n]=xyz(d).normalized()
    sec=re.search(r'mat = (\d+), part = "(\w+)", v = {([^}]+)}, n = {([^}]+)}, t = {([^}]+)}',line)
    if sec:
        m,name,vs,ns,ts=sec.groups()
        arr=vs.split(',')
        verts=[xyz(','.join(arr[i:i+3]))+origin[n] for i in range(0,len(arr),3)]
        tris=list(map(int,ts.split(',')))
        sections[name].append((n,int(m),verts,tris))
children={'upperarm':'lowerarm','lowerarm':'hand','hand':'middle_01','thigh':'calf','calf':'foot','foot':'ball'}
def transform(n,v):
    if n=='pelvis':return v+bone(n)-origin[n]
    if n=='neck_01':return v+V((0,.026,.008))
    if n in ('spine_03','head'):
        return v+bone(n)-origin[n]
    side=n[-2:]
    base=n[:-2]
    if base=='ball':return transform('foot'+side,v)
    delta=bone(children[base]+side)-bone(n)
    q=directions[n].rotation_difference(delta)
    rel=v-origin[n]
    if base in ['upperarm','lowerarm','thigh','calf']:
        axis=directions[n]
        rel+=axis*rel.dot(axis)*(delta.length/(origin[children[base]+side]-origin[n]).length-1)
    return bone(n)+q@rel
def blend(n,k,t):
    t=min(1,max(0,t))
    t=t*t*(3-2*t)
    return {i:x for i,x in [(n,1-t),(k,t)] if x>0}
def weights(v,owners,part):
    side='_r' if v.x<0 else '_l'
    if part in ('glow1','glow2','head'):return {'head':1}
    if part=='hood':
        # The collar rests on the chest. Let the neck take the twist before
        # the upper hood follows the face, including the front lip.
        if v.z<1.53:return blend('spine_03','neck_01',(v.z-1.433)/.097)
        return blend('neck_01','head',(v.z-1.53)/.095)
    if part in ('beltA','beltB','topB','innerTop'):return {next(iter(owners)):1}
    if part in ('boots','pants'):
        if v.z<.24:return blend('foot'+side,'calf'+side,(v.z-.045)/.155)
        if v.z<.71:return blend('calf'+side,'thigh'+side,(v.z-.395)/.21)
        return blend('thigh'+side,'pelvis',(v.z-.81)/.18)
    if part=='gloves' or any(n.startswith(('upperarm','lowerarm','hand')) for n in owners):
        u,f,h=[a+side for a in ('upperarm','lowerarm','hand')]
        t=(v-origin[f]).dot((origin[h]-origin[u]).normalized())
        if t<-.14:return blend('spine_03',u,((v-origin[u]).dot(directions[u])+.09)/.18)
        if t<.14:return blend(u,f,(t+.105)/.21)
        return blend(f,h,((v-origin[h]).dot(directions[f])+.066)/.126)
    return blend('pelvis','spine_03',(v.z-1.017)/.31)
base=[(1,.62,.12),(.075,.0495,.0495),(.004,)*3,(.161,.1264,.1043),(.089,.0701,.0505),(.5,)*3]
variant=[(.3,1,.45),(.035,.05,.03),base[2],(.11,.115,.095),(.045,.04,.035),base[5]]
def palette(title,values):
    return [mat(title+' '+key,tuple(min(.8,x*2.5) for x in c) if i else c,.68,.55 if i==5 else 0,3 if not i else 0) for i,(key,c) in enumerate(zip(['Face','Cloth','Mask','Leather A','Leather B','Metal'],values))]
host=palette('Host',base)
guestmat=palette('Guest',variant)
crew=[]
for name,parts in sections.items():
    count=sum(len(v) for n,m,v,t in parts)
    tree=KDTree(count)
    srcpoints=[]; tags=[]; raw=[]
    for n,m,verts,tris in parts:
        off=len(srcpoints)
        for v in verts:
            tree.insert(v,len(srcpoints))
            srcpoints.append(v)
            tags.append(n)
        for j in range(0,len(tris),3):raw.append(([off+k for k in tris[j:j+3]],m))
    tree.balance()
    verts=[]; ws=[]; lookup={};merged=0
    for i,v in enumerate(srcpoints):
        if i in lookup:continue
        group=[k for _,k,_ in tree.find_range(v,.00024) if k not in lookup]
        owners={tags[k] for k in group}
        for k in group:lookup[k]=len(verts)
        if len(owners)>1:merged+=1
        w=weights(v,owners,name)
        verts.append(sum((transform(n,v)*x for n,x in w.items()),V()))
        if name=='boots':
            verts[-1].z-=.032*max(0,min(1,(.175-verts[-1].z)/.105))
        if name=='beltA' and v.z<1.045:
            verts[-1]=transform('pelvis',v)
            verts[-1].y-=.011
            w={'pelvis':1}
        if name in ('topA','beltA') and v.z<1.005:
            side='_l' if v.x>0 else '_r'
            w=blend('pelvis','thigh'+side,(1.005-v.z)/.15)
        ws.append(w)
    faces=[];colors=[]
    for tri,m in raw:
        face=[lookup[k] for k in tri]
        if len(set(face))<3:continue
        faces.append(face)
        colors.append(m)
    print(name,len(verts),merged)
    d=b.data.meshes.new(name)
    d.from_pydata(verts,[],faces)
    d.update()
    o=b.data.objects.new(name,d)
    sc.collection.objects.link(o)
    crew.append(o)
    for m in host:d.materials.append(m)
    for p,m in zip(d.polygons,colors):
        p.material_index=m
        p.use_smooth=True
    bm=bmesh.new()
    bm.from_mesh(d)
    bmesh.ops.recalc_face_normals(bm,faces=list(bm.faces))
    if name in ('hood','topA'):
        # Blend across shared edges, including the old triangle cut at the
        # deltoid. The arm no longer pulls a hard corner out of the torso.
        for i,v in enumerate(verts):
            if name!='topA' or v.z<1.30 or not .09<abs(v.x)<.295:continue
            side='_l' if v.x>0 else '_r'
            clav='clavicle'+side
            reach=max(0,1-abs(abs(v.x)-.173)/.096)
            lift=max(0,min(1,(v.z-1.31)/.17))
            share=.75*reach*lift
            ws[i]={k:w*(1-share) for k,w in ws[i].items()}
            if share:ws[i][clav]=share
        for _ in range(4):
            new=ws.copy()
            for v in bm.verts:
                if name=='topA' and (v.co.z<1.285 or not .075<abs(v.co.x)<.32):continue
                if name=='hood' and v.co.z>1.65:continue
                total=defaultdict(float)
                for k,w in ws[v.index].items():total[k]+=.52*w
                for e in v.link_edges:
                    for k,w in ws[e.other_vert(v).index].items():total[k]+=.48*w/len(v.link_edges)
                best=sorted(total.items(),key=lambda x:-x[1])[:4]
                scale=sum(w for k,w in best)
                new[v.index]={k:w/scale for k,w in best}
            ws=new
        assert not any(e.is_boundary and (name=='hood' or (abs(e.verts[0].co.x)>.11 and e.verts[0].co.z>1.3)) for e in bm.edges)
    bm.to_mesh(d)
    bm.free()
    o.parent=rig
    for i,w in enumerate(ws):
        for n,x in w.items():
            (o.vertex_groups.get(n) or o.vertex_groups.new(name=n)).add([i],x,'REPLACE')
    o.modifiers.new('ALS','ARMATURE').object=rig
red=mat('Flare',(.63,.04,.01))
stripe=mat('Tip',(.78,.74,.62))
def turn(a,n,q):
    p=a.pose.bones[n]
    m=p.matrix.copy()
    p.matrix=Matrix.Translation(m.translation)@q.to_matrix().to_4x4()@m.to_3x3().to_4x4()
    b.context.view_layer.update()
def aim(a,n,k,v):
    pb=a.pose.bones
    turn(a,n,(pb[k].head-pb[n].head).rotation_difference(V(v)))
def pose(a,grip):
    for s,side in [(-1,'_r'),(1,'_l')]:
        u,f,h=[a+side for a in ('upperarm','lowerarm','hand')]
        hold=grip and s<0
        aim(a,u,f,(s*.32,.05,-1))
        aim(a,f,h,(s*.03,-1,.21) if hold else (s*.08,-.4,-1))
        aim(a,h,'middle_01'+side,(0,-1,.12) if hold else (0,-.26,-1))
        pb=a.pose.bones
        axis=(pb['index_01'+side].head-pb['pinky_01'+side].head).normalized()
        if hold:
            turn(a,h,axis.rotation_difference(V((0,0,1))))
            axis=V((0,0,1))
        if hold:
            fit_fingers(a)
        for digit in ['index','middle','ring','pinky']:
            for j,d in enumerate(([0,32,28] if hold else [0,0,0]),1):
                turn(a,digit+'_0'+str(j)+side,Q(axis,radians(-s*d)))
    if grip:
        turn(a,'thigh_l',Q((1,0,0),radians(-34)))
        turn(a,'calf_l',Q((1,0,0),radians(61)))
        turn(a,'foot_l',Q((1,0,0),radians(-24)))
def socket(a,side):
    pb=a.pose.bones
    h=pb['hand'+side]
    anchor=b.data.objects.new('Grip'+side,None)
    sc.collection.objects.link(anchor)
    anchor.empty_display_size=.035
    anchor.parent=a
    anchor.parent_type='BONE'
    anchor.parent_bone=h.name
    b.context.view_layer.update()
    pos=(pb['middle_01'+side].head+pb['ring_01'+side].head)*.5
    axis=(pb['index_01'+side].head-pb['pinky_01'+side].head).normalized()
    along=(pos-h.head).normalized()
    palm=axis.cross(along).normalized()*(1 if side=='_r' else -1)
    anchor.matrix_world=Matrix.Translation(pos+palm*.036+along*.004)@axis.to_track_quat('Z','Y').to_matrix().to_4x4()
    return anchor
guest=rig.copy()
guest.data=rig.data.copy()
guest.name='Rogue | Guest'
sc.collection.objects.link(guest)
for o in crew:
    if o.name=='glow1':continue
    cp=o.copy()
    cp.data=o.data.copy()
    sc.collection.objects.link(cp)
    cp.parent=guest
    for mod in cp.modifiers:
        if mod.type=='ARMATURE':mod.object=guest
    for i,m in enumerate(cp.data.materials):
        cp.data.materials[i]=guestmat[i]
b.data.objects['glow2'].hide_render=True
b.data.objects['glow2'].hide_set(True)
for a in [rig,guest]:
    assert len(a.data.bones)==68
    for side in ['_r','_l']:
        obj=socket(a,side)
        if a==guest and side=='_r':grip=obj
def fit_fingers(a):
    # Fit the original glove to the native phalanges in palm coordinates.
    for side in ['_r','_l']:
        o=next(obj for obj in a.children if obj.name.startswith('gloves'))
        ref=rig.data.bones['hand_r'].matrix_local
        mapping=grip.matrix_world.inverted()@a.pose.bones['hand_r'].matrix@ref.inverted()
        mirror=Matrix.Diagonal((-1,1,1,1)) if side=='_l' else Matrix.Identity(4)
        M=mapping@mirror
        for v in o.data.vertices:
            if v.co.x*(1 if side=='_l' else -1)<.48:continue
            local=M@v.co
            x,y,z=local*100
            if y>8:continue
            thumb=x>2.65 and z>1.3
            if thumb:
                t=max(0,min(1,(7-y)/4))
                local.x-=.023*t
                local.y-=.012*t
                local.z-=.013*t
                weights=blend('hand'+side,'thumb_02'+side,(7-y)/3)
            else:
                digit=['pinky','ring','middle','index'][sum(z>cut for cut in (-2.05,.34,2.52))]
                t=max(0,min(1,(7-y)/4))
                local.x-=.014*t
                local.y-=max(0,3-y)*.003
                d=local.y*100
                ids=['hand'+side]+[digit+'_0'+str(j)+side for j in (1,2,3)]
                j=0 if d>1 else (1 if d>-2.4 else 2)
                weights=blend(ids[j],ids[j+1],([3.9,.2,-3][j]-d)/2.3)
            v.co=M.inverted()@local
            for i in [g.group for g in v.groups]:o.vertex_groups[i].remove([v.index])
            for n,value in weights.items():
                (o.vertex_groups.get(n) or o.vertex_groups.new(name=n)).add([v.index],value,'REPLACE')
        original=b.data.objects['gloves']
        for g in o.vertex_groups:
            if not original.vertex_groups.get(g.name):original.vertex_groups.new(name=g.name)
        original.data=o.data.copy()
        for i,m in enumerate(host):original.data.materials[i]=m
pose(rig,False)
pose(guest,True)
flare=load('SM_Tool_Flare_01_World')
flare.data.materials[0]=red
flare.data.materials[1]=stripe
flare.parent=grip
flare.matrix_basis=Matrix.Translation((.012,.009,.074))
rig.location.x=-.48
guest.location.x=.51
rig.rotation_euler.z=radians(12)
guest.rotation_euler.z=radians(-28)
for o in crew:
    assert all(1<=len(v.groups)<=4 and abs(sum(g.weight for g in v.groups)-1)<.001 for v in o.data.vertices),o.name
print('SKIN OK',len(crew),sum(len(o.data.vertices) for o in crew))
sc.world=b.data.worlds.new('Overcast')
sc.world.color=(.22,.28,.35)
b.ops.mesh.primitive_plane_add(size=200,location=(0,0,-.006))
b.context.object.data.materials.append(mat('Deck',(.043,.069,.089)))
for loc,en,size,color in [((-3,-4,4),460,4,(1,.88,.72)),((3,-2,3),220,3,(.67,.88,1)),((0,2,3),540,2,(.66,.94,1))]:
    b.ops.object.light_add(type='AREA',location=loc)
    l=b.context.object
    l.data.energy=en
    l.data.size=size
    l.data.color=color
    l.rotation_euler=(V((0,0,1))-l.location).to_track_quat('-Z','Y').to_euler()
b.ops.object.camera_add(location=(0,-6,2.38))
cam=b.context.object
cam.rotation_euler=(V((0,0,.94))-cam.location).to_track_quat('-Z','Y').to_euler()
cam.data.type='ORTHO'
cam.data.ortho_scale=2.44
sc.camera=cam
sc.render.engine='CYCLES'
sc.cycles.samples=10
sc.cycles.use_denoising=True
sc.render.resolution_x=960
sc.render.resolution_y=850
sc.render.resolution_percentage=100
sc.render.filepath=str(out/'rogue.png')
for area in b.context.screen.areas:
    if area.type=='VIEW_3D':
        area.spaces.active.region_3d.view_perspective='CAMERA'
        area.spaces.active.overlay.show_overlays=False
        area.spaces.active.shading.color_type='MATERIAL'
b.ops.object.select_all(action='DESELECT')
b.ops.wm.save_as_mainfile(filepath=str(out/'Rogue_ALS.blend'))
b.ops.render.render(write_still=True)

cam.location=V((-3.2,-1.4,1.52))
cam.rotation_euler=(V((.5,0,1.22))-cam.location).to_track_quat('-Z','Y').to_euler()
cam.data.ortho_scale=1.44
sc.render.resolution_x=720
sc.render.resolution_y=650
rig.hide_render=True
for obj in rig.children:obj.hide_render=True
sc.render.filepath=str(out/'rogue-side.png')
b.ops.render.render(write_still=True)
cam.location=grip.matrix_world.translation+V((.98,-.84,.42))
cam.rotation_euler=(grip.matrix_world.translation-cam.location).to_track_quat('-Z','Y').to_euler()
cam.data.ortho_scale=.55
sc.render.resolution_x=650
sc.render.resolution_y=540
sc.render.filepath=str(out/'rogue-grip.png')
b.ops.render.render(write_still=True)
