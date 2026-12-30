"""Refresh an existing unified PacificTogether.pak, preserving unrelated assets byte for byte."""
import argparse
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0,str(ROOT/'tools/pak'))
from pak import Pak

def contents(path):
    archive = Pak(path)
    try:
        return {e.path:archive.read(e) for e in archive.entries}
    finally:
        archive.f.close()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('base',type=Path)
    parser.add_argument('--unrealpak',default='D:/UnrealEngine/UE_4.27/Engine/Binaries/Win64/UnrealPak.exe')
    args=parser.parse_args()
    output=ROOT/'local/pak_patch/PacificTogether.pak'
    if args.base.resolve()==output.resolve() or args.base.name!='PacificTogether.pak':
        parser.error('Supply a separate unified PacificTogether.pak as the base')
    data=contents(args.base)
    prefix='PenDriverPro/Content/'
    if prefix+'Characters/Player/PDP_MainCharacter.uexp' not in data:
        parser.error('Missing co-op player blueprint')
    for folder in ('menu-pak','model'):
        cooked=ROOT/'tools'/folder/'cooked'
        files=[f for f in cooked.rglob('*') if f.suffix in ('.uasset','.uexp')]
        if len(files)!=(10 if folder=='model' else 8):
            raise ValueError(f'Unexpected number of cooked files in {cooked}')
        for f in files:
            data[prefix+f.relative_to(cooked).as_posix()]=f.read_bytes()
    output.parent.mkdir(exist_ok=True,parents=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        stage=Path(temp)
        lines=[]
        for i,(name,blob) in enumerate(data.items()):
            if not name.startswith(prefix) or '..' in name or '"' in name or '\\' in name:
                raise ValueError(name)
            f=stage/str(i)/Path(name).name
            f.parent.mkdir()
            f.write_bytes(blob)
            lines.append(f'"{f}" "../../../{name}" -compress')
        response=stage/'files.txt'
        response.write_text('\n'.join(lines)+'\n',encoding='utf-8')
        dest=stage/output.name
        subprocess.run([args.unrealpak,str(dest),'-Create='+str(response)],check=True)
        if contents(dest)!=data:
            raise ValueError('Packed content failed verification')
        dest.replace(output)
    print(f'{len(data)} files verified in {output}')

if __name__=='__main__':
    main()
