"""Holes and weights of the cooked Rogue bodies, and pictures of them posed.

  python tools/model/rogue_check.py [dir with SK_Rogue*.uasset] [picture dir]
"""
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from rogue_mesh import Mesh, BONES  # noqa: E402

COOKED = Path(__file__).parent / 'cooked/PacificTogether/Players'
JOINTS = ['neck_01', 'upperarm_l', 'upperarm_r', 'lowerarm_l', 'lowerarm_r', 'hand_l', 'hand_r', 'spine_01',
          'pelvis', 'thigh_l', 'thigh_r', 'calf_l', 'calf_r', 'foot_l', 'foot_r']
# survivor_als.py's colours, by section (glow, cloth, mask, leather a, leather b, metal)
COLORS = [(255, 200, 80), (110, 75, 75), (30, 30, 30), (160, 135, 115), (100, 85, 70), (190, 190, 190)]


def weld(mesh, eps=0.03):
    """vertex -> id of its position (normal and UV splits are one point)"""
    ids, cells, points = np.empty(len(mesh.pos), int), {}, []
    for i, p in enumerate(mesh.pos):
        key = np.floor(p / eps).astype(int)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for dz in (-1, 0, 1):
                    for j in cells.get((key[0] + dx, key[1] + dy, key[2] + dz), ()):
                        if np.abs(points[j] - p).max() <= eps:
                            ids[i] = j
                            break
                    else:
                        continue
                    break
                else:
                    continue
                break
            else:
                continue
            break
        else:
            ids[i] = len(points)
            cells.setdefault(tuple(key), []).append(len(points))
            points.append(p)
    return ids


def open_edges(mesh, faces=None):
    """directed edges (a, b) in vertex ids of the mesh that no other face walks the other way (position welded)"""
    ids = weld(mesh)
    faces = np.concatenate(mesh.faces) if faces is None else faces
    edges = {}
    for f in faces:
        if len({ids[v] for v in f}) < 3:
            continue
        for a, b in ((f[0], f[1]), (f[1], f[2]), (f[2], f[0])):
            key = (ids[a], ids[b])
            edges.setdefault(key, []).append((a, b))
    out = []
    for (a, b), found in edges.items():
        extra = len(found) - len(edges.get((b, a), ()))
        out.extend(found[:max(0, extra)])
    return out


def per_joint(mesh, edges):
    at = np.array([mesh.ref[mesh.bones.index(j)][1] for j in JOINTS])
    count = dict.fromkeys(JOINTS, 0)
    for a, b in edges:
        m = (mesh.pos[a] + mesh.pos[b]) / 2
        count[JOINTS[int(np.argmin(np.linalg.norm(at - m, axis=1)))]] += 1
    return count


def rot(axis, deg):
    k = np.array({'x': (1, 0, 0), 'y': (0, 1, 0), 'z': (0, 0, 1)}[axis] if isinstance(axis, str) else axis, float)
    a = np.radians(deg)
    K = np.array([[0, -k[2], k[1]], [k[2], 0, -k[0]], [-k[1], k[0], 0]])
    return np.eye(3) + np.sin(a) * K + (1 - np.cos(a)) * K @ K


def skin(mesh, turns):
    """turns: bone -> 3x3 turn about its joint in component space, applied on top of the parent's"""
    world = []
    for i in range(BONES):
        r, t = mesh.ref[i]
        p = mesh.parent[i]
        if p >= 0:
            pr, pt = mesh.ref[p]
            d, moved = world[p]
            t_new = moved + d @ (t - pt)
        else:
            d, t_new = np.eye(3), t
        d = turns.get(mesh.bones[i], np.eye(3)) @ d
        world.append((d, t_new))
    out = np.zeros_like(mesh.pos)
    nor = np.zeros_like(mesh.pos)
    for i, (d, t) in enumerate(world):
        w = mesh.weight[:, i]
        if w.any():
            out += w[:, None] * ((mesh.pos - mesh.ref[i][1]) @ d.T + t)
            nor += w[:, None] * (mesh.normals @ d.T)
    return out / mesh.weight.sum(1)[:, None], nor / np.maximum(np.linalg.norm(nor, axis=1), 1e-9)[:, None]


# +y forward, z up, +x the body's left. About x, a positive angle swings a hanging limb forward.
def both(bone, axis, deg):
    s = 1 if axis == 'x' else -1
    return {bone + '_l': rot(axis, deg), bone + '_r': rot(axis, deg * s)}


POSES = {
    'ref': {},
    'armsup': {**both('upperarm', 'y', -115), **both('lowerarm', 'y', -20)},
    'forward': {**both('upperarm', 'x', 85)},
    'drive': {**both('upperarm', 'x', 50), **both('lowerarm', 'x', 45), **both('thigh', 'x', 95), **both('calf', 'x', -35)},
    'crouch': {'spine_01': rot('x', -30), **both('thigh', 'x', 80), **both('calf', 'x', -125), **both('upperarm', 'x', 30),
               'head': rot('x', 25)},
}


def raster(tris, colors, normals, view, size, scale, center):
    """z-buffered flat picture; view = (right, up, towards the eye). Returns rgb and a mask of visible back faces."""
    right, up, eye = (np.array(v, float) for v in view)
    w, h = size
    img = np.full((h, w, 3), (45, 90, 140), 'u1')
    depth = np.full((h, w), -1e9)
    back = np.zeros((h, w), bool)
    light = eye * 0.7 + up * 0.55 + right * 0.3
    light /= np.linalg.norm(light)
    for tri, color, n in zip(tris, colors, normals):
        rel = tri - center
        x = rel @ right * scale + w / 2
        y = h / 2 - rel @ up * scale
        z = rel @ eye
        x0, x1 = max(int(x.min()), 0), min(int(x.max()) + 1, w - 1)
        y0, y1 = max(int(y.min()), 0), min(int(y.max()) + 1, h - 1)
        if x0 > x1 or y0 > y1:
            continue
        area = (x[1] - x[0]) * (y[2] - y[0]) - (x[2] - x[0]) * (y[1] - y[0])
        if abs(area) < 1e-9:
            continue
        xs, ys = np.meshgrid(np.arange(x0, x1 + 1) + 0.5, np.arange(y0, y1 + 1) + 0.5)
        a = ((x[1] - xs) * (y[2] - ys) - (x[2] - xs) * (y[1] - ys)) / area
        b = ((x[2] - xs) * (y[0] - ys) - (x[0] - xs) * (y[2] - ys)) / area
        c = 1 - a - b
        d = a * z[0] + b * z[1] + c * z[2]
        sl = (slice(y0, y1 + 1), slice(x0, x1 + 1))
        hit = (a >= -1e-6) & (b >= -1e-6) & (c >= -1e-6) & (d > depth[sl])
        face = np.cross(tri[1] - tri[0], tri[2] - tri[0]) @ eye
        shade = 0.45 + 0.75 * abs(n @ light)
        depth[sl][hit] = d[hit]
        img[sl][hit] = np.minimum(255, np.array(color) * shade)
        back[sl][hit] = face * FRONT < 0
    return img, back


FRONT = 1  # sign of cross(b-a, c-a) . normal for a front face; set from the mesh
VIEWS = {  # name: (right, up, towards the eye)
    'front': ((1, 0, 0), (0, 0, 1), (0, 1, 0)),
    'back': ((-1, 0, 0), (0, 0, 1), (0, -1, 0)),
    'side': ((0, -1, 0), (0, 0, 1), (1, 0, 0)),
    'quarter': ((.707, -.707, 0), (0, 0, 1), (.707, .707, 0)),
    'above': ((1, 0, 0), (0, -.707, .707), (0, .707, .707)),
}


def picture(mesh, pose, views, size=(360, 460), scale=2.2, center=(0, 0, 95), edges=None):
    global FRONT
    faces = np.concatenate(mesh.faces)
    section = np.concatenate([[k] * len(f) for k, f in enumerate(mesh.faces)])
    p, n = skin(mesh, POSES[pose] if isinstance(pose, str) else pose)
    a, b, c = (mesh.pos[faces[:, i]] for i in range(3))
    FRONT = np.sign((np.cross(b - a, c - a) * mesh.normals[faces].sum(1)).sum(1).sum()) or 1
    out, backs = [], []
    for v in views:
        img, back = raster(p[faces], [COLORS[k] for k in section], n[faces].mean(1), VIEWS[v], size, scale, np.array(center))
        out.append(img)
        backs.append(back)
    return out, backs


def holes(mesh):
    """pixels, over all poses and views, where the nearest surface is seen from behind: the inside of the body shows"""
    total = {}
    for pose in POSES:
        _, backs = picture(mesh, pose, list(VIEWS))
        total[pose] = sum(int(b.sum()) for b in backs)
    return total


def main():
    from PIL import Image, ImageDraw
    src = Path(sys.argv[1]) if len(sys.argv) > 1 else COOKED
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else None
    for side in ('Host', 'Guest'):
        mesh = Mesh(src / ('SK_Rogue%s.uasset' % side))
        edges = open_edges(mesh, np.concatenate(mesh.faces[1:]))  # section 0 is the flat face decals
        print(side, 'verts', len(mesh.pos), 'tris', sum(map(len, mesh.faces)), 'open edges', len(edges))
        print('  by joint', {k: v for k, v in per_joint(mesh, edges).items() if v})
        print('  inside-visible pixels', holes(mesh))
        assert np.allclose(mesh.weight.sum(1), 1, atol=0.03)
        if out:
            out.mkdir(parents=True, exist_ok=True)
            for pose in POSES:
                imgs, backs = picture(mesh, pose, list(VIEWS))
                marked = []
                for img, back in zip(imgs, backs):
                    img = img.copy()
                    img[back] = (255, 0, 255)
                    marked.append(img)
                sheet = Image.fromarray(np.concatenate(marked, 1))
                ImageDraw.Draw(sheet).text((4, 4), '%s %s (magenta = inside seen)' % (side, pose), fill=(255, 255, 255))
                sheet.save(out / ('%s_%s.png' % (side.lower(), pose)))


if __name__ == '__main__':
    main()
