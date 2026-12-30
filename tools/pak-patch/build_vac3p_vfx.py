"""Generate 100% native 3rd-person Thermal Vacuum T2 Niagara core assets and update PacificTogether.pak.

Stock NS_Extractor2_core renders its fiery plasma vortex via two additive Niagara mesh materials
(M_extractor2Core and M_extractor2CoreLighting) whose compiled uniform buffers default FPFOVBlend=1.0
(first-person weapon FOV warp). In 3rd person that warps the core out of the glass orb.

This script builds 3 tiny native UE 4.27 cooked assets (zero shader recompilation, zero fake spheres):
  1. /Game/PacificTogether/VFX/MI_extractor2Core_3P
     UMaterialInstanceConstant -> Parent = M_extractor2Core, ScalarParameterValues[FPFOVBlend] = 0.0
  2. /Game/PacificTogether/VFX/MI_extractor2CoreLighting_3P
     UMaterialInstanceConstant -> Parent = M_extractor2CoreLighting, ScalarParameterValues[FPFOVBlend] = 0.0
  3. /Game/PacificTogether/VFX/NS_Extractor2_core_3P
     Bit-exact clone of NS_Extractor2_core whose 4 NiagaraMeshRendererProperties reference the two
     3P MaterialInstanceConstants (leaving 1st-person NS_Extractor2_core 100% untouched).

Usage:
  python tools/pak-patch/build_vac3p_vfx.py [--deploy]
"""
from pathlib import Path
import argparse
import hashlib
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/pak"))
sys.path.insert(0, str(ROOT / "tools/kdis"))

from pak import Pak
import uinfo

GAME_PAK0 = Path(r"D:\SteamLibrary\steamapps\common\Pacific Drive\PenDriverPro\Content\Paks\pakchunk0-WindowsNoEditor.pak")
UNREALPAK = Path(r"D:\UnrealEngine\UE_4.27\Engine\Binaries\Win64\UnrealPak.exe")
COOKED_OUT = ROOT / "tools/pak-patch/cooked"
PAK_LOCAL = ROOT / "local/pak_patch/PacificTogether.pak"
DEPLOY_TARGETS = [
    Path(r"D:\SteamLibrary\steamapps\common\Pacific Drive\PenDriverPro\Content\Paks\~mods\PacificTogether.pak"),
    Path(r"D:\PacificTogetherTest\client1\PenDriverPro\Content\Paks\~mods\PacificTogether.pak"),
    Path(r"D:\PacificTogetherTest\client2\PenDriverPro\Content\Paks\~mods\PacificTogether.pak"),
    Path(r"D:\PTNativeSeatsTest\client1\PenDriverPro\Content\Paks\~mods\PacificTogether.pak"),
    Path(r"D:\PTNativeSeatsTest\client2\PenDriverPro\Content\Paks\~mods\PacificTogether.pak"),
]
UE_COOKED_VFX = ROOT / "local/vac3p_cook/Saved/Cooked/WindowsNoEditor/Vac3P/Content/PacificTogether/VFX"

def _make_crc_table() -> list[int]:
    tbl = []
    for i in range(256):
        c = i << 24
        for _ in range(8):
            c = ((c << 1) ^ 0x04C11DB7) & 0xFFFFFFFF if (c & 0x80000000) else (c << 1) & 0xFFFFFFFF
        tbl.append(c)
    return tbl


_CRC_TABLE = _make_crc_table()


def ue4_fname_hashes(name: str) -> tuple[int, int]:
    """Return (NonCasePreservingHash, CasePreservingHash) matching UE 4.27 FNameEntrySerialized."""
    h = 0
    for ch in name.upper():
        h = ((h >> 8) & 0x00FFFFFF) ^ _CRC_TABLE[(h ^ ord(ch)) & 0xFF]
    non_case = h & 0xFFFF
    case_preserving = zlib.crc32(name.encode("utf-32-le")) & 0xFFFF
    return non_case, case_preserving


def parse_summary_offsets(d: bytes) -> dict[str, int]:
    p = 20
    ncust = struct.unpack_from("<i", d, p)[0]
    p += 4 + ncust * 20
    pos: dict[str, int] = {}
    pos["tot_hdr"] = p
    p += 4
    fl = struct.unpack_from("<i", d, p)[0]
    p += 4 + (fl if fl > 0 else (-fl) * 2)
    p += 4
    pos["ncnt"] = p
    p += 4
    pos["noff"] = p
    noff = struct.unpack_from("<i", d, p)[0]
    p += 4
    pos["gcnt"] = p
    p += 4
    pos["goff"] = p
    p += 4
    pos["ecnt"] = p
    p += 4
    pos["eoff"] = p
    p += 4
    pos["icnt"] = p
    p += 4
    pos["ioff"] = p
    p += 4
    pos["dep_off"] = p
    p += 4
    pos["soft_cnt"] = p
    p += 4
    pos["soft_off"] = p
    p += 4
    pos["search_off"] = p
    p += 4
    pos["thumb_off"] = p
    p += 4
    pos["guid"] = p
    p += 16
    gen_cnt = struct.unpack_from("<i", d, p)[0]
    p += 4 + gen_cnt * 8
    p += 10
    bl = struct.unpack_from("<i", d, p)[0]
    p += 4 + (bl if bl > 0 else (-bl) * 2)
    p += 10
    bl = struct.unpack_from("<i", d, p)[0]
    p += 4 + (bl if bl > 0 else (-bl) * 2)
    p += 4
    assert struct.unpack_from("<i", d, p)[0] == 0
    p += 8
    assert struct.unpack_from("<i", d, p)[0] == 0
    p += 4
    pos["ar_off"] = p
    p += 4
    pos["bd_off"] = p
    p += 8
    pos["wt_off"] = p
    p += 4
    ch_cnt = struct.unpack_from("<i", d, p)[0]
    p += 4 + ch_cnt * 4
    pos["pd_cnt"] = p
    p += 4
    pos["pd_off"] = p
    p += 4
    assert p == noff, f"summary end {p} != noff {noff}"
    return pos


def verify_hash_algo(uasset: bytes) -> None:
    pos = parse_summary_offsets(uasset)
    ncnt = struct.unpack_from("<i", uasset, pos["ncnt"])[0]
    noff = struct.unpack_from("<i", uasset, pos["noff"])[0]
    p = noff
    for i in range(ncnt):
        l = struct.unpack_from("<i", uasset, p)[0]
        p += 4
        assert l > 0, "Expected ASCII FName"
        s = uasset[p : p + l - 1].decode("ascii")
        p += l
        nc, cs = struct.unpack_from("<HH", uasset, p)
        p += 4
        got_nc, got_cs = ue4_fname_hashes(s)
        if (got_nc, got_cs) != (nc, cs):
            raise AssertionError(
                f"FName hash mismatch at [{i}] {s!r}: got ({got_nc:#06x}, {got_cs:#06x}), stock ({nc:#06x}, {cs:#06x})"
            )


def rewrite_uasset_names(uasset: bytes, replacements: dict[str, str], guid_seed: str) -> bytes:
    """Rewrite selected ASCII entries in a UE 4.27 .uasset NameMap and update all package/export offsets."""
    verify_hash_algo(uasset)
    pos = parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    ncnt = struct.unpack_from("<i", uasset, pos["ncnt"])[0]
    noff = struct.unpack_from("<i", uasset, pos["noff"])[0]
    ecnt = struct.unpack_from("<i", uasset, pos["ecnt"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]
    ioff = struct.unpack_from("<i", uasset, pos["ioff"])[0]
    assert tot_hdr == len(uasset)

    new_names = bytearray()
    replaced = set()
    p = noff
    for _ in range(ncnt):
        l = struct.unpack_from("<i", uasset, p)[0]
        p += 4
        s = uasset[p : p + l - 1].decode("ascii")
        p += l
        p += 4  # old hashes
        if s in replacements:
            replaced.add(s)
            s = replacements[s]
        nc, cs = ue4_fname_hashes(s)
        new_names += struct.pack("<i", len(s) + 1) + s.encode("ascii") + b"\0" + struct.pack("<HH", nc, cs)
    assert p == ioff, f"NameMap end {p} != ioff {ioff}"
    missing = set(replacements) - replaced
    assert not missing, f"Names not found in NameMap: {missing}"

    delta = len(new_names) - (ioff - noff)

    summary = bytearray(uasset[:noff])
    struct.pack_into("<i", summary, pos["tot_hdr"], tot_hdr + delta)
    for k in ("goff", "eoff", "ioff", "dep_off", "soft_off", "search_off", "thumb_off", "ar_off", "wt_off", "pd_off"):
        v = struct.unpack_from("<i", summary, pos[k])[0]
        if v > 0:
            struct.pack_into("<i", summary, pos[k], v + delta)
    bd_off = struct.unpack_from("<q", summary, pos["bd_off"])[0]
    struct.pack_into("<q", summary, pos["bd_off"], bd_off + delta)
    # Assign deterministic unique PackageGuid so UE4 never confuses the cloned package with stock.
    summary[pos["guid"] : pos["guid"] + 16] = hashlib.md5(guid_seed.encode("utf-8")).digest()

    exports_bytes = bytearray(uasset[eoff : eoff + ecnt * 104])
    for j in range(ecnt):
        jp = j * 104
        so = struct.unpack_from("<q", exports_bytes, jp + 36)[0]
        struct.pack_into("<q", exports_bytes, jp + 36, so + delta)

    out = bytes(summary) + bytes(new_names) + uasset[ioff:eoff] + bytes(exports_bytes) + uasset[eoff + ecnt * 104 :]
    assert len(out) == len(uasset) + delta
    verify_hash_algo(out)
    return out


def build_assets() -> dict[str, bytes]:
    # Cook parameter-only instances with cook_vac3p_instances.py. The
    # actual parent shaders and all their textures come from the game.
    assets = {}
    for suffix in ("", "Lighting"):
        parent = "M_extractor2Core" + suffix
        name = "MI_extractor2Core" + suffix + "_3P"
        rel = "PacificTogether/VFX/" + name
        assets[rel + ".uasset"] = rewrite_uasset_names(
            (UE_COOKED_VFX / (name + ".uasset")).read_bytes(),
            {"M_VacTemplate": parent,
             "/Game/PacificTogether/VFX/M_VacTemplate": "/Game/VFX/Gameplay/Items/extractor/" + parent},
            rel)
        assets[rel + ".uexp"] = (UE_COOKED_VFX / (name + ".uexp")).read_bytes()

    p = Pak(str(GAME_PAK0))
    by_path = {e.path: e for e in p.entries}
    try:
        ns_ua = p.read(by_path["PenDriverPro/Content/VFX/Gameplay/Items/extractor/NS_Extractor2_core.uasset"])
        ns_ue = p.read(by_path["PenDriverPro/Content/VFX/Gameplay/Items/extractor/NS_Extractor2_core.uexp"])
    finally:
        p.f.close()

    # 2. Clone NS_Extractor2_core -> NS_Extractor2_core_3P referencing our cooked WPO-free materials
    ns_3p_ua = rewrite_uasset_names(
        ns_ua,
        {
            "/Game/VFX/Gameplay/Items/extractor/NS_Extractor2_core": "/Game/PacificTogether/VFX/NS_Extractor2_core_3P",
            "Material": "MaterialInstanceConstant",
            "NS_Extractor2_core": "NS_Extractor2_core_3P",
            "/Game/VFX/Gameplay/Items/extractor/M_extractor2Core": "/Game/PacificTogether/VFX/MI_extractor2Core_3P",
            "M_extractor2Core": "MI_extractor2Core_3P",
            "/Game/VFX/Gameplay/Items/extractor/M_extractor2CoreLighting": "/Game/PacificTogether/VFX/MI_extractor2CoreLighting_3P",
            "M_extractor2CoreLighting": "MI_extractor2CoreLighting_3P",
        },
        "PT/VFX/NS_Extractor2_core_3P",
    )

    assets["PacificTogether/VFX/NS_Extractor2_core_3P.uasset"] = ns_3p_ua
    assets["PacificTogether/VFX/NS_Extractor2_core_3P.uexp"] = ns_ue

    for rel, blob in assets.items():
        dst = COOKED_OUT / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_bytes(blob)

    for name in ("MI_extractor2Core_3P", "MI_extractor2CoreLighting_3P", "NS_Extractor2_core_3P"):
        ua_path = COOKED_OUT / "PacificTogether/VFX" / (name + ".uasset")
        names, imps, exps = uinfo.parse(str(ua_path))
        assert "MF_WeaponFOV" not in names and "MFL_WeaponFOV" not in names and "MPC_FPFOV" not in names
        print(f"Verified {name}: {len(names)} names, {len(imps)} imps, {len(exps)} exps (0 WeaponFOV refs)")
        for imp in imps:
            if any(k in str(imp) for k in ("extractor", "Noise")):
                print(f"  imp: {imp}")

    return assets


def pack_into_coop_pak(assets: dict[str, bytes], deploy: bool) -> None:
    if not PAK_LOCAL.is_file():
        raise FileNotFoundError(f"Base unified pak not found: {PAK_LOCAL}")
    archive = Pak(str(PAK_LOCAL))
    try:
        data = {e.path: archive.read(e) for e in archive.entries}
    finally:
        archive.f.close()

    prefix = "PenDriverPro/Content/"
    if prefix + "Characters/Player/PDP_MainCharacter.uexp" not in data:
        raise ValueError("Base PacificTogether.pak is missing co-op player blueprint")
    # Remove any previous PacificTogether/VFX/* entries before adding fresh ones
    for k in [k for k in data if k.startswith(prefix + "PacificTogether/VFX/")]:
        del data[k]
    for rel, blob in assets.items():
        data[prefix + rel] = blob

    with tempfile.TemporaryDirectory(dir=PAK_LOCAL.parent) as temp:
        stage = Path(temp)
        lines = []
        for i, (name, blob) in enumerate(sorted(data.items())):
            f = stage / str(i) / Path(name).name
            f.parent.mkdir()
            f.write_bytes(blob)
            lines.append(f'"{f}" "../../../{name}" -compress')
        response = stage / "files.txt"
        response.write_text("\n".join(lines) + "\n", encoding="utf-8")
        dest = stage / PAK_LOCAL.name
        subprocess.run([str(UNREALPAK), str(dest), "-Create=" + str(response)], check=True)
        # Verify byte-for-byte
        check = Pak(str(dest))
        try:
            got = {e.path: check.read(e) for e in check.entries}
        finally:
            check.f.close()
        if got != data:
            raise ValueError("Packed PacificTogether.pak failed verification!")
        dest.replace(PAK_LOCAL)
    print(f"Packed {len(data)} files into {PAK_LOCAL} ({PAK_LOCAL.stat().st_size} bytes)")

    if deploy:
        for dst in DEPLOY_TARGETS:
            if dst.parent.is_dir():
                shutil.copyfile(PAK_LOCAL, dst)
                print(f"Deployed -> {dst}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--deploy", action="store_true", help="Copy updated PacificTogether.pak to Steam & client1/client2")
    args = ap.parse_args()
    assets = build_assets()
    pack_into_coop_pak(assets, deploy=args.deploy)


if __name__ == "__main__":
    main()
