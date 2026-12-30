"""Reproducible UE 4.27 Blueprint patcher for Pacific Drive (Solo test Stage 1).

Patches BP_CarPart_Door_Base.uasset/.uexp in-place (zero .uexp size change!) so BOTH front doors
(SLOT_FrontLeftDoor = 0 AND SLOT_FrontRightDoor = 1) run the native entry/exit/highlight flow:
  - Adds FName 'LessEqual_ByteByte' with exact UE 4.27 NonCasePreservingHash & CasePreservingHash.
  - Adds Import '/Script/CoreUObject.Function' -> 'KismetMathLibrary.LessEqual_ByteByte'.
  - Registers the new Import in CreateBeforeSerializationDependencies (EDL PreloadDependencies)
    for ExecuteUbergraph_BP_CarPart_Door_Base and UpdateHighlight.
  - Rewrites the 8 `EqualEqual_ByteByte(DoorLocation, 0)` checks to `LessEqual_ByteByte(DoorLocation, 1)`
    while leaving all Trunk (5) and OnDoorStateChanged comparisons untouched.
  - Verifies the patched asset with tools/kdis/kdis.py and packs PacificTogether.pak via UnrealPak.exe.
"""
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import zlib

ROOT = Path(__file__).resolve().parents[2]
SRC_DIR = ROOT / "local/extracted_car_entry/PenDriverPro/Content"
REL_ASSET = Path("Gameplay/Inventory/Items/Car/Doors/BP_CarPart_Door_Base.uasset")
OUT_ROOT = ROOT / "local/pak_patch/staged"
PAK_OUT = ROOT / "local/pak_patch/PacificTogether.pak"
UNREAL_PAK = Path("D:/UnrealEngine/UE_4.27/Engine/Binaries/Win64/UnrealPak.exe")
MODS_DIR = Path(r"D:\SteamLibrary\steamapps\common\Pacific Drive\PenDriverPro\Content\Paks\~mods")

# Exact UE 4.27 CRCTable_DEPRECATED (non-reflected 0x04C11DB7) for FName NonCasePreservingHash
_CRC_TBL = []
for _i in range(256):
    _c = _i << 24
    for _ in range(8):
        _c = ((_c << 1) ^ 0x04C11DB7) & 0xFFFFFFFF if (_c & 0x80000000) else (_c << 1) & 0xFFFFFFFF
    _CRC_TBL.append(_c)


def ue4_fname_hashes(s: str) -> tuple[int, int]:
    h = 0
    for ch in s.upper():
        h = ((h >> 8) & 0x00FFFFFF) ^ _CRC_TBL[(h ^ ord(ch)) & 0xFF]
    non_case = h & 0xFFFF
    case_preserving = zlib.crc32(s.encode("utf-32-le")) & 0xFFFF
    return non_case, case_preserving


def parse_summary_offsets(b: bytes) -> dict:
    o = 4
    legacy, ue3, ue4, lic = struct.unpack_from("<iiii", b, o); o += 16
    assert legacy == -7, f"Expected UE4.27 legacy version -7, got {legacy}"
    cv_n = struct.unpack_from("<i", b, o)[0]; o += 4 + cv_n * 20
    pos = {}
    pos["tot_hdr"] = o; o += 4
    fl = struct.unpack_from("<i", b, o)[0]; o += 4 + (fl if fl > 0 else -fl * 2)
    pos["flags"] = o; o += 4
    pos["ncnt"] = o; o += 4
    pos["noff"] = o; o += 4
    o += 8  # gatherable text
    pos["ecnt"] = o; o += 4
    pos["eoff"] = o; o += 4
    pos["icnt"] = o; o += 4
    pos["ioff"] = o; o += 4
    pos["dep_off"] = o; o += 4
    o += 8  # SoftPackageReferences
    pos["sn_off"] = o; o += 4
    pos["th_off"] = o; o += 4
    o += 16  # Guid
    gen_cnt = struct.unpack_from("<i", b, o)[0]; o += 4 + gen_cnt * 8
    for _ in range(2):  # SavedByEngineVersion + CompatibleWithEngineVersion
        o += 10
        l = struct.unpack_from("<i", b, o)[0]; o += 4 + (l if l > 0 else -l * 2)
    o += 16  # CompressionFlags, CompressedChunks(0), PackageSource, AdditionalPackagesToCook(0)
    pos["ar_off"] = o; o += 4
    pos["bd_off"] = o; o += 8
    pos["wt_off"] = o; o += 4
    cid_cnt = struct.unpack_from("<i", b, o)[0]; o += 4 + cid_cnt * 4
    pos["pd_cnt"] = o; o += 4
    pos["pd_off"] = o; o += 4
    pos["summary_end"] = o
    return pos


def patch_door_asset(src_uasset: Path, dst_uasset: Path) -> None:
    uasset = bytearray(src_uasset.read_bytes())
    uexp = bytearray(src_uasset.with_suffix(".uexp").read_bytes())

    pos = parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    ncnt = struct.unpack_from("<i", uasset, pos["ncnt"])[0]
    noff = struct.unpack_from("<i", uasset, pos["noff"])[0]
    ecnt = struct.unpack_from("<i", uasset, pos["ecnt"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]
    icnt = struct.unpack_from("<i", uasset, pos["icnt"])[0]
    ioff = struct.unpack_from("<i", uasset, pos["ioff"])[0]
    dep_off = struct.unpack_from("<i", uasset, pos["dep_off"])[0]
    ar_off = struct.unpack_from("<i", uasset, pos["ar_off"])[0]
    bd_off = struct.unpack_from("<q", uasset, pos["bd_off"])[0]
    pd_cnt = struct.unpack_from("<i", uasset, pos["pd_cnt"])[0]
    pd_off = struct.unpack_from("<i", uasset, pos["pd_off"])[0]

    assert tot_hdr == len(uasset), f"tot_hdr {tot_hdr} != file len {len(uasset)}"
    assert pd_off + pd_cnt * 4 == len(uasset), "PreloadDependency must sit at end of .uasset"

    # Read existing NameMap to locate EqualEqual_ByteByte & verify hashes
    names = []
    p = noff
    for _ in range(ncnt):
        n = struct.unpack_from("<i", uasset, p)[0]; p += 4
        s = uasset[p : p + n - 1].decode("utf-8", "replace"); p += n
        h1, h2 = struct.unpack_from("<HH", uasset, p); p += 4
        assert ue4_fname_hashes(s) == (h1, h2), f"Hash mismatch on {s}"
        names.append(s)
    assert p == ioff, f"NameMap end {p} != ImportOffset {ioff}"
    assert "LessEqual_ByteByte" not in names, "Already patched?"

    # Locate EqualEqual_ByteByte import to clone its ClassPackage, ClassName, OuterIndex
    eq_imp_idx = None
    eq_imp_raw = None
    for k in range(icnt):
        ip = ioff + k * 28
        cp_i, cp_n, cn_i, cn_n, outer_i, on_i, on_n = struct.unpack_from("<iiiiiii", uasset, ip)
        if names[on_i] == "EqualEqual_ByteByte" and on_n == 0:
            eq_imp_idx = -(k + 1)
            eq_imp_raw = (cp_i, cp_n, cn_i, cn_n, outer_i)
            break
    assert eq_imp_idx is not None, "EqualEqual_ByteByte import not found"

    # 1. Prepare new NameMap entry ('LessEqual_ByteByte')
    new_name = "LessEqual_ByteByte"
    new_name_idx = ncnt
    nh1, nh2 = ue4_fname_hashes(new_name)
    name_bytes = struct.pack("<i", len(new_name) + 1) + new_name.encode("ascii") + b"\0" + struct.pack("<HH", nh1, nh2)

    # 2. Prepare new ImportMap entry (same ClassPackage, ClassName, OuterIndex as EqualEqual_ByteByte)
    new_imp_idx = -(icnt + 1)
    imp_bytes = struct.pack("<iiiiiii", *eq_imp_raw, new_name_idx, 0)

    # 3. Prepare updated PreloadDependency list: add new_imp_idx into cbs of ExecuteUbergraph & UpdateHighlight
    pds = [v for (v,) in struct.iter_unpack("<i", uasset[pd_off : pd_off + pd_cnt * 4])]
    # Identify target exports by scanning their ExportMap entries
    exports_bytes = bytearray(uasset[eoff : eoff + ecnt * 104])
    insert_at_exports = []
    for k in range(ecnt):
        ep = k * 104
        on_i = struct.unpack_from("<i", exports_bytes, ep + 16)[0]
        ename = names[on_i]
        first, sbs, cbs, sbc, cbc = struct.unpack_from("<iiiii", exports_bytes, ep + 84)
        if ename in ("ExecuteUbergraph_BP_CarPart_Door_Base", "UpdateHighlight"):
            assert eq_imp_idx in pds[first : first + sbs + cbs], f"{ename} missing {eq_imp_idx} in sbs+cbs"
            insert_at_exports.append((k, ename, first, sbs, cbs))
    assert len(insert_at_exports) == 2, f"Expected 2 target exports, got {insert_at_exports}"

    # Insert from highest index to lowest so earlier indices stay valid while splicing pds
    insert_at_exports.sort(key=lambda x: x[2], reverse=True)
    added_pds = 0
    for target_k, ename, first, sbs, cbs in insert_at_exports:
        insert_pos = first + sbs + cbs  # end of cbs bucket
        pds.insert(insert_pos, new_imp_idx)
        added_pds += 1
        # Increment cbs of target_k
        ep = target_k * 104
        old_cbs = struct.unpack_from("<i", exports_bytes, ep + 92)[0]
        struct.pack_into("<i", exports_bytes, ep + 92, old_cbs + 1)
        # Shift FirstExportDependency of every export whose slice starts at or after insert_pos
        for j in range(ecnt):
            jp = j * 104
            jfirst = struct.unpack_from("<i", exports_bytes, jp + 84)[0]
            if j != target_k and jfirst >= insert_pos:
                struct.pack_into("<i", exports_bytes, jp + 84, jfirst + 1)

    new_pd_bytes = b"".join(struct.pack("<i", v) for v in pds)

    # 4. Reassemble .uasset with exact updated header offsets
    d_name = len(name_bytes)
    d_imp = len(imp_bytes)
    d_pd = added_pds * 4
    d_total = d_name + d_imp + d_pd

    # Shift SerialOffset (int64 at +36 in each 104-byte FObjectExport) by +d_total
    for k in range(ecnt):
        ep = k * 104
        so = struct.unpack_from("<q", exports_bytes, ep + 36)[0]
        struct.pack_into("<q", exports_bytes, ep + 36, so + d_total)

    summary = bytearray(uasset[:noff])
    struct.pack_into("<i", summary, pos["tot_hdr"], tot_hdr + d_total)
    struct.pack_into("<i", summary, pos["ncnt"], ncnt + 1)
    struct.pack_into("<i", summary, pos["icnt"], icnt + 1)
    struct.pack_into("<i", summary, pos["ioff"], ioff + d_name)
    struct.pack_into("<i", summary, pos["eoff"], eoff + d_name + d_imp)
    struct.pack_into("<i", summary, pos["dep_off"], dep_off + d_name + d_imp)
    struct.pack_into("<i", summary, pos["ar_off"], ar_off + d_name + d_imp)
    struct.pack_into("<q", summary, pos["bd_off"], bd_off + d_total)
    struct.pack_into("<i", summary, pos["pd_cnt"], pd_cnt + added_pds)
    struct.pack_into("<i", summary, pos["pd_off"], pd_off + d_name + d_imp)

    new_uasset = (
        bytes(summary)
        + bytes(uasset[noff:ioff])
        + name_bytes
        + bytes(uasset[ioff:eoff])
        + imp_bytes
        + bytes(exports_bytes)
        + bytes(uasset[dep_off:pd_off])
        + new_pd_bytes
    )
    assert len(new_uasset) == len(uasset) + d_total

    # 5. Patch the 8 `EqualEqual_ByteByte(DoorLocation, 0)` calls in .uexp -> `LessEqual_ByteByte(DoorLocation, 1)`
    pat = struct.pack("<Bi", 0x68, eq_imp_idx)
    patched_sites = 0
    cursor = 0
    while True:
        idx = uexp.find(pat, cursor)
        if idx < 0:
            break
        win = uexp[idx : idx + 32]
        end_p = win.find(b"\x16")
        if end_p >= 2 and win[end_p - 2] == 0x24 and win[end_p - 1] == 0x00:
            struct.pack_into("<i", uexp, idx + 1, new_imp_idx)
            uexp[idx + end_p - 1] = 0x01
            patched_sites += 1
        cursor = idx + 1
    assert patched_sites == 8, f"Expected 8 DoorLocation==0 sites, patched {patched_sites}"

    dst_uasset.parent.mkdir(parents=True, exist_ok=True)
    dst_uasset.write_bytes(new_uasset)
    dst_uasset.with_suffix(".uexp").write_bytes(bytes(uexp))
    print(f"Patched {dst_uasset.name}: +1 Name ({new_name}), +1 Import ({new_imp_idx}), +{added_pds} PreloadDeps, {patched_sites} bytecode sites")


def verify_with_kdis(patched_uasset: Path) -> None:
    res = subprocess.run(
        [sys.executable, "-I", str(ROOT / "tools/kdis/kdis.py"), str(patched_uasset)],
        capture_output=True, text=True, check=True,
    )
    le_lines = [ln for ln in res.stdout.splitlines() if "LessEqual_ByteByte" in ln]
    eq0_lines = [ln for ln in res.stdout.splitlines() if "EqualEqual_ByteByte" in ln and ", 0)" in ln]
    print(f"kdis verification: {len(le_lines)} LessEqual_ByteByte(..., 1) calls, {len(eq0_lines)} remaining EqualEqual_ByteByte(..., 0) calls")
    assert len(le_lines) == 8, f"Expected 8 LessEqual_ByteByte lines, got {len(le_lines)}"
    assert len(eq0_lines) == 0, f"Unexpected remaining ==0 lines: {eq0_lines}"
    for ln in le_lines:
        print(" ", ln.strip())


def pack_and_deploy(staged_root: Path, pak_out: Path, *, deploy: bool = True) -> None:
    assert UNREAL_PAK.is_file(), f"UnrealPak.exe not found at {UNREAL_PAK}"
    pak_out.parent.mkdir(parents=True, exist_ok=True)
    entries = []
    for f in sorted(staged_root.rglob("*")):
        if f.is_file():
            rel = f.relative_to(staged_root).as_posix()
            entries.append(f'"{f}" "../../../PenDriverPro/Content/{rel}"')
    resp = pak_out.with_suffix(".txt")
    resp.write_text("\n".join(entries) + "\n", encoding="utf-8")
    subprocess.run([str(UNREAL_PAK), str(pak_out), f"-Create={resp}", "-compress"], check=True)
    if not deploy:
        return
    MODS_DIR.mkdir(parents=True, exist_ok=True)
    deployed = MODS_DIR / pak_out.name
    shutil.copy2(pak_out, deployed)
    print(f"Deployed {deployed} ({deployed.stat().st_size:,} bytes)")


def main() -> None:
    if OUT_ROOT.exists():
        shutil.rmtree(OUT_ROOT)
    src = SRC_DIR / REL_ASSET
    dst = OUT_ROOT / REL_ASSET
    patch_door_asset(src, dst)
    verify_with_kdis(dst)
    pack_and_deploy(OUT_ROOT, PAK_OUT)


if __name__ == "__main__":
    main()
