"""Closes the holes of the cooked Rogue bodies in place (run after bind_rogue.py; a second run changes nothing).

  python tools/model/fix_rogue.py [dir with SK_Rogue*.uasset]

- every open border (neck of the mask, trouser ends, boot tops and soles' seams, buckles) gets a fan of triangles;
- trousers and the jacket's hem take their hip weights from one function of position, so they bend together and the
  trousers no longer come through the jacket when sitting or crouching; the crotch blends between both thighs instead
  of switching at the middle.
"""
from pathlib import Path
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
from rogue_mesh import Mesh, BONES  # noqa: E402
from rogue_check import COOKED, open_edges, weld  # noqa: E402

GLOW, TROUSERS, JACKET = 0, 1, 3  # sections
HIP_TOP, HIP_BOTTOM = 99.0, 81.0  # cm: all pelvis above, all thigh below (survivor_als.py's trousers)
CROTCH = 6.0  # cm each side of the middle where the two thighs share


def smooth(t):
    t = np.clip(t, 0, 1)
    return t * t * (3 - 2 * t)


def hips(mesh):
    """the new weights: only trousers and jacket vertices that hang on pelvis and thighs alone"""
    w = mesh.weight.copy()
    pelvis, left, right = (mesh.bones.index(n) for n in ('pelvis', 'thigh_l', 'thigh_r'))
    lower = w[:, [pelvis, left, right]].sum(1) > 0.999
    x, z = mesh.pos[:, 0], mesh.pos[:, 2]
    pick = lower & np.isin(mesh.section_of, (TROUSERS, JACKET)) & (z > 78) & (z < HIP_TOP + 3)
    thigh = smooth((HIP_TOP - z[pick]) / (HIP_TOP - HIP_BOTTOM))
    share = smooth((x[pick] + CROTCH) / (2 * CROTCH))  # +x is the body's left
    new = np.zeros((pick.sum(), BONES))
    new[:, pelvis], new[:, left], new[:, right] = 1 - thigh, thigh * share, thigh * (1 - share)
    w[pick] = new
    return w


def loops(mesh, faces):
    """open borders of these faces as lists of directed edges"""
    ids = weld(mesh)
    edges = open_edges(mesh, faces)
    start = {}
    for e in edges:
        start.setdefault(ids[e[0]], []).append(e)
    used, out = set(), []
    for e in edges:
        loop = []
        while e is not None and e not in used:
            used.add(e)
            loop.append(e)
            e = next((n for n in start.get(ids[e[1]], ()) if n not in used), None)
        if loop:
            out.append(loop)
    return out


def front(mesh):
    """the sign of cross(b - a, c - a) . normal of a front face"""
    faces = np.concatenate(mesh.faces)
    a, b, c = (mesh.pos[faces[:, i]] for i in range(3))
    return np.sign((np.cross(b - a, c - a) * mesh.normals[faces].sum(1)).sum()) or 1


def fix(mesh):
    """per section (pos, tan, uv, weight, faces) with the hip weights and the caps"""
    weight = hips(mesh)
    sign = front(mesh)
    faces = np.concatenate([f for k, f in enumerate(mesh.faces) if k != GLOW])
    caps = {}
    for loop in loops(mesh, faces):
        section = int(mesh.section_of[loop[0][0]])
        caps.setdefault(section, []).append(loop)
    out = []
    for k, (s, f) in enumerate(zip(mesh.sections, mesh.faces)):
        r = slice(s['bv'], s['bv'] + s['nv'])
        pos, tan, uv, w, f = mesh.pos[r], mesh.tan[r], mesh.uv[r], weight[r], f - s['bv']
        for loop in caps.get(k, ()):
            rim = np.array([a for a, b in loop])
            centre = mesh.pos[rim].mean(0)
            local = {}
            for v in (v for e in loop for v in e):
                if s['bv'] <= v < s['bv'] + s['nv']:
                    local[v] = v - s['bv']
                elif v not in local:  # a border shared by two sections: the cap needs its own copy
                    local[v] = len(pos)
                    pos = np.vstack([pos, mesh.pos[v]])
                    tan = np.vstack([tan, mesh.tan[v]])
                    uv = np.append(uv, mesh.uv[v])
                    w = np.vstack([w, weight[v]])
            normal = sum(np.cross(mesh.pos[a] - mesh.pos[b], centre - mesh.pos[b]) for a, b in loop) * sign
            normal = normal / max(np.linalg.norm(normal), 1e-9)
            side = np.cross(normal, (0, 0, 1) if abs(normal[2]) < 0.9 else (1, 0, 0))
            side /= np.linalg.norm(side)
            packed = np.round(np.concatenate([side, [0], normal, [1]]) * 127).astype('i1')
            cw = weight[rim].mean(0)
            pos = np.vstack([pos, centre])
            tan = np.vstack([tan, packed])
            uv = np.append(uv, mesh.uv[rim[0]])
            w = np.vstack([w, cw / cw.sum()])
            # the neighbour walks a -> b, the cap b -> a: the same side stays outside
            f = np.vstack([f, [(local[b], local[a], len(pos) - 1) for a, b in loop]])
        out.append((pos, tan, uv, w, f))
    return out


def main():
    src = Path(sys.argv[1]) if len(sys.argv) > 1 else COOKED
    for side in ('Host', 'Guest'):
        path = src / ('SK_Rogue%s.uasset' % side)
        mesh = Mesh(path)
        new = fix(mesh)
        mesh.save(new, path)
        done = Mesh(path)  # reads back: ranges, counts and bones still line up
        body = np.concatenate([f for k, f in enumerate(done.faces) if k != GLOW])
        left = len(open_edges(done, body))
        assert done.bones == mesh.bones and len(done.sections) == len(mesh.sections)
        assert done.index.max() < len(done.pos) and np.allclose(done.weight.sum(1), 1, atol=0.03)
        assert np.array_equal(done.pos.min(0), mesh.pos.min(0)) and np.array_equal(done.pos.max(0), mesh.pos.max(0))
        assert left == 0, '%s: %d open edges left' % (side, left)
        print(side, 'verts', len(mesh.pos), '->', len(done.pos), 'tris', sum(map(len, mesh.faces)), '->',
              sum(map(len, done.faces)), 'open edges (glow decals aside)', len(open_edges(mesh, np.concatenate(mesh.faces[1:]))), '->', left)


if __name__ == '__main__':
    main()
