"""Read and write the cooked SK_Rogue* skeletal meshes (UE 4.27, one inlined LOD, 4 influences, 16-bit indices).
Only the vertex, index and weight buffers and the section ranges are rewritten; everything else is kept byte for byte."""
from pathlib import Path
import struct
import sys

import numpy as np

sys.path.insert(0, str(Path(__file__).parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'kdis'))
import uinfo  # noqa: E402

BONES = 68


class Mesh:
    def __init__(self, uasset):
        self.uasset = Path(uasset)
        self.data = d = self.uasset.with_suffix('.uexp').read_bytes()
        self.o = 0
        self._skeleton()
        self._sections()
        self._buffers()

    def _get(self, fmt):
        v = struct.unpack_from('<' + fmt, self.data, self.o)
        self.o += struct.calcsize('<' + fmt)
        return v[0] if len(v) == 1 else v

    def _array(self, size):
        n = self._get('i')
        self.o += n * size
        return self.data[self.o - n * size:self.o]

    def _find(self, pattern, after=0):
        at = self.data.find(pattern, after)
        assert at >= 0 and self.data.find(pattern, at + 1) < 0, 'pattern is not unique'
        return at

    def _skeleton(self):
        d, marker = self.data, struct.pack('<i', BONES)
        start, = [i for i in range(len(d) - 824) if d[i:i + 4] == marker and d[i + 820:i + 824] == marker]
        names = uinfo.parse(self.uasset)[0]
        self.bones, self.parent, self.ref = [], [], []
        for i in range(BONES):
            n, num, parent = struct.unpack_from('<iii', d, start + 4 + 12 * i)
            self.bones.append(names[n] + ('_%d' % (num - 1) if num else ''))
            self.parent.append(parent)
        for i in range(BONES):  # component space: (3x3 rotation, position)
            x, y, z, w, tx, ty, tz = struct.unpack_from('<7f', d, start + 824 + 40 * i)
            r = np.array([[1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w)],
                          [2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w)],
                          [2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y)]])
            t = np.array([tx, ty, tz])
            if self.parent[i] >= 0:
                pr, pt = self.ref[self.parent[i]]
                r, t = pr @ r, pt + pr @ t
            self.ref.append((r, t))

    def _sections(self):
        required = struct.pack('<i68h', BONES, *range(BONES))
        self.o = self.data.find(required)
        assert self.o >= 0
        self.o += len(required)
        self.sections = []
        for _ in range(self._get('i')):
            s = {'start': self.o}
            self._get('2B')
            s['mat'] = self._get('H')
            s['at_base'] = self.o
            s['base'], s['tris'] = self._get('II')
            self._get('IBI')
            s['at_bv'] = self.o
            s['bv'] = self._get('I')
            assert self._get('i') == 0, 'cloth'
            s['bonemap'] = np.frombuffer(self._array(2), '<u2')
            s['at_nv'] = self.o
            s['nv'], s['influences'] = self._get('ii')
            self.o += 2 + 20  # cloth asset index, cloth guid and LOD
            s['at_dup'] = self.o
            self._array(4)
            self._array(8)
            self._get('I')
            s['end'] = self.o
            self.sections.append(s)
        self._array(2)  # active bones
        self.at_size = self.o
        self.size = self._get('I')

    def _buffers(self):
        self.o += 2  # strip flags of the streamed data
        self.at_index = self.o
        width, size, count = self._get('Bii')
        assert width == size == 2
        self.index = np.frombuffer(self.data, '<u2', count, self.o).astype(np.int64)
        self.o += 2 * count
        stride, nv, size, count = self._get('iiii')
        assert stride == size == 12 and nv == count
        self.pos = np.frombuffer(self.data, '<f4', 3 * nv, self.o).reshape(nv, 3).astype(float)
        self.o += 12 * nv
        _, _, uvs, nv2, full, high = self._get('BBiiii')
        assert uvs == 1 and nv2 == nv and not full and not high
        size, count = self._get('ii')
        assert size == 8 and count == nv
        self.tan = np.frombuffer(self.data, 'i1', 8 * nv, self.o).reshape(nv, 8).copy()  # TangentX, TangentZ
        self.o += 8 * nv
        size, count = self._get('ii')
        assert size == 4 and count == nv
        self.uv = np.frombuffer(self.data, '<u4', nv, self.o).copy()
        self.o += 4 * nv
        _, _, variable, influences, nbones, nvw, wide = self._get('BBiiiii')
        assert not variable and influences == 4 and nvw == nv and not wide and nbones == 4 * nv
        size, count = self._get('ii')
        assert size == 1 and count == 8 * nv
        raw = np.frombuffer(self.data, 'u1', count, self.o).reshape(nv, 8)
        self.o += count
        self.at_tail = self.o
        # weights per skeleton bone, one row per vertex
        self.weight = np.zeros((nv, BONES))
        self.section_of = np.zeros(nv, int)
        for k, s in enumerate(self.sections):
            r = slice(s['bv'], s['bv'] + s['nv'])
            self.section_of[r] = k
            for i in range(4):
                np.add.at(self.weight, (np.arange(r.start, r.stop), s['bonemap'][raw[r, i]]), raw[r, 4 + i] / 255)
        self.faces = [self.index[s['base']:s['base'] + 3 * s['tris']].reshape(-1, 3) for s in self.sections]

    @property
    def normals(self):
        return self.tan[:, 4:7] / 127.0

    def build(self, sections):
        """The .uexp with new geometry. sections: per section (pos, tan, uv, weight[n,68], faces with local indices);
        bone maps grow as the weights need."""
        d = self.data
        head, at = bytearray(), 0
        index, pos, tan, uv, skin = [], [], [], [], []
        bv = base = 0
        for s, (p, t, u, w, f) in zip(self.sections, sections):
            n = len(p)
            bonemap = list(s['bonemap'])
            raw = np.zeros((n, 8), 'u1')
            for v in range(n):
                top = np.argsort(-w[v], kind='stable')[:4]
                top = top[w[v, top] > 0]
                q = np.floor(w[v, top] / w[v, top].sum() * 255).astype(int)
                q[0] += 255 - q.sum()
                for i, (bone, value) in enumerate(zip(top, q)):
                    if bone not in bonemap:
                        bonemap.append(bone)
                    raw[v, i], raw[v, 4 + i] = bonemap.index(bone), value
            assert len(bonemap) < 256
            head += d[at:s['at_base']]
            head += struct.pack('<II', base, len(f)) + d[s['at_base'] + 8:s['at_bv']]
            head += struct.pack('<Iii', bv, 0, len(bonemap)) + struct.pack('<%dH' % len(bonemap), *bonemap)
            head += struct.pack('<ii', n, max(s['influences'], int((raw[:, 4:] > 0).sum(1).max())))
            head += d[s['at_nv'] + 8:s['at_dup']]
            if n == s['nv']:
                head += d[s['at_dup']:s['end']]
            else:  # no duplicated-vertex list (only the skin cache's tangent recompute reads it)
                head += struct.pack('<iii', 1, 0, n) + bytes(8 * n) + d[s['end'] - 4:s['end']]
            at = s['end']
            index.append(np.asarray(f).reshape(-1) + bv)
            pos.append(p), tan.append(t), uv.append(u), skin.append(raw)
            bv += n
            base += 3 * len(f)
        head += d[at:self.at_size]
        index = np.concatenate(index)
        assert bv < 65536
        streamed = d[self.at_size + 4:self.at_index]
        streamed += struct.pack('<Bii', 2, 2, len(index)) + index.astype('<u2').tobytes()
        streamed += struct.pack('<iiii', 12, bv, 12, bv) + np.concatenate(pos).astype('<f4').tobytes()
        streamed += struct.pack('<BBiiiiii', 1, 0, 1, bv, 0, 0, 8, bv) + np.concatenate(tan).astype('i1').tobytes()
        streamed += struct.pack('<ii', 4, bv) + np.concatenate(uv).astype('<u4').tobytes()
        streamed += struct.pack('<BBiiiiiii', 1, 0, 0, 4, 4 * bv, bv, 0, 1, 8 * bv) + np.concatenate(skin).tobytes()
        # BuffersSize counts the streamed data; the difference to the old value is what the buffers grew by
        old_streamed = self.at_tail - (self.at_size + 4)
        size = self.size + len(streamed) - old_streamed
        return bytes(head) + struct.pack('<I', size) + streamed + d[self.at_tail:]

    def save(self, sections, out_uasset):
        """Writes .uexp and the .uasset with the export's size and the bulk data offset moved by the growth."""
        new = self.build(sections)
        grow = len(new) - len(self.data)
        asset = bytearray(self.uasset.read_bytes())
        old = len(self.data) - 4  # the .uexp ends with the package tag
        at = asset.find(struct.pack('<q', old))
        assert at >= 0 and asset.find(struct.pack('<q', old), at + 1) < 0
        asset[at:at + 8] = struct.pack('<q', old + grow)
        bulk = struct.pack('<q', len(asset) + old)
        at = asset.find(bulk)
        assert at >= 0 and asset.find(bulk, at + 1) < 0
        asset[at:at + 8] = struct.pack('<q', len(asset) + old + grow)
        out = Path(out_uasset)
        out.write_bytes(asset)
        out.with_suffix('.uexp').write_bytes(new)

    def current(self):
        """The geometry as build() takes it."""
        out = []
        for s, f in zip(self.sections, self.faces):
            r = slice(s['bv'], s['bv'] + s['nv'])
            out.append((self.pos[r], self.tan[r], self.uv[r], self.weight[r], f - s['bv']))
        return out
