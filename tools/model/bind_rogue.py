"""Use the game's exact bone-local reference transforms after Blender FBX axis conversion."""
from pathlib import Path
import struct
import sys
import shutil

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT/'tools/pak'), str(ROOT/'tools/kdis')]
import pak
import uinfo

COUNT = 68
def reference(asset):
    names = uinfo.parse(asset)[0]
    data = bytearray(asset.with_suffix('.uexp').read_bytes())
    marker = struct.pack('<i', COUNT)
    offsets = []
    at = data.find(marker)
    while at >= 0:
        if data[at+820:at+824] == marker:
            offsets.append(at)
        at = data.find(marker, at+1)
    start, = offsets
    bones = []
    for i in range(COUNT):
        idx, number, parent = struct.unpack_from('<iii', data, start+4+12*i)
        assert -1 <= parent < i
        bones.append((names[idx]+('_'+str(number-1) if number else ''), parent))
    return data, start+824, bones

def main():
    work = ROOT/'local/survivor-als'
    game = pak.Pak(sys.argv[1])
    for ext in ('.uasset','.uexp'):
        item, = [e for e in game.entries if e.path.endswith('/AdvancedLocomotionV3/Characters/Mannequin/Mannequin'+ext)]
        (work/('Mannequin'+ext)).write_bytes(game.read(item))
    source, at, original = reference(work/'Mannequin.uasset')
    def key(bones, i):
        n, parent = bones[i]
        return n, bones[parent][0] if parent>=0 else None
    transforms = {key(original,i):source[at+40*i:at+40*(i+1)] for i in range(COUNT)}
    dest = ROOT/'tools/model/cooked/PacificTogether/Players'
    dest.mkdir(exist_ok=True,parents=True)
    for ext in ('.uasset','.uexp'):
        material = work/'rigged/Saved/Cooked/WindowsNoEditor/Rogue/Content/PacificTogether/Players'/('M_Rogue'+ext)
        shutil.copyfile(material,dest/material.name)
    for side in ['Host','Guest']:
        for suffix in ['', '_Skeleton']:
            asset = work/'rigged/Saved/Cooked/WindowsNoEditor/Rogue/Content/PacificTogether/Players'/('SK_Rogue'+side+suffix+'.uasset')
            data, off, bones = reference(asset)
            if not suffix:
                bounds = struct.unpack_from('<7f',data,off-824-272)
                print('Bounds',bounds)
                assert 88 < bounds[5] < 99 and 60 < bounds[3] < 75
            assert set(transforms)=={key(bones,i) for i in range(COUNT)}
            for i in range(COUNT):
                data[off+40*i:off+40*(i+1)] = transforms[key(bones,i)]
            shutil.copyfile(asset,dest/asset.name)
            (dest/asset.with_suffix('.uexp').name).write_bytes(data)
            print(asset.stem,'matched',len(bones),'bone names and parents')
if __name__=='__main__':
    main()
