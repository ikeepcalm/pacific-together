"""UE 4.27 solo car package. Run with --build-only to skip installation.

Export the hardware once with Blender -b PD-Shifter.blend -P tools/pak-patch/export_cabin.py
-- local/navbuild/cabin.json. The package reuses stock vehicle materials.

Patches 3 Blueprints into PacificTogether.pak:
  1. BP_CarPart_Door_Base.uasset/.uexp (Stage 1):
     Both SLOT_FrontLeftDoor (0) and SLOT_FrontRightDoor (1) support native entry/exit/highlight.
  2. BP_PlayerCarNew.uasset/.uexp (Stage 2):
     Appends a seat-mirroring code-cave to ExecuteUbergraph_BP_PlayerCarNew and calls it at the
     start of GetTempSeatSocketTransform:
       - If FrontRightDoor (1) is open and FrontLeftDoor (0) is closed:
         moves TempSocket_Seat (+45.81), TempExitLocation (+168.16), TempExitLocation_StartTrace (+168.16)
         to the right (passenger) side.
       - If FrontLeftDoor (0) is open and FrontRightDoor (1) is closed:
         restores them to the left (driver) side (-45.81, -168.16, -168.16).
       - Otherwise leaves them untouched.
  3. PDP_MainCharacter.uasset/.uexp (Stage 2):
     Appends two code-caves to ExecuteUbergraph_PDP_MainCharacter so exiting the car opens and shuts
     OptionalTriggeringDoorRef (the door the player entered through, e.g. FrontRightDoor) instead of
     hardcoding Car.Equip.Body.DoorsFL, with automatic fallback to DoorsFL if OptionalTriggeringDoorRef
     is invalid.

All 3 patched assets are verified end-to-end via tools/kdis/kdis.py (zero parse errors + exact
in-memory bytecode sizes) before packing and deploying PacificTogether.pak to ~mods.
"""
from pathlib import Path
import hashlib
import math
import argparse
import struct
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/kdis"))
sys.path.insert(0, str(ROOT / "tools/pak-patch"))

import kdis
import uinfo
import patch_door_solo as door_patch
import patch_doors as building_door_patch
import cabin

SRC_DIR = ROOT / "local/extracted_car_entry/PenDriverPro/Content"
MODEL_SRC_DIR = ROOT / "local/extracted_car_models/PenDriverPro/Content"
OUT_ROOT = ROOT / "local/pak_patch/staged"
PAK_OUT = ROOT / "local/pak_patch/PacificTogether.pak"

REL_DOOR = Path("Gameplay/Inventory/Items/Car/Doors/BP_CarPart_Door_Base.uasset")
REL_CAR = Path("Characters/PlayerCar/BP_PlayerCarNew.uasset")
REL_CHAR = Path("Characters/Player/PDP_MainCharacter.uasset")


def mem_size_of(code: bytes, names, imps, exps) -> int:
    """Measure exact UE4 in-memory Kismet bytecode size of `code` using kdis.D."""
    d = kdis.D(code, names, imps, exps)
    while d.p < len(code):
        d.expr()
    assert d.p == len(code), f"Leftover bytes: {d.p} != {len(code)}"
    return d.p + d.adj


def find_ufunc_code_header(blob: bytes) -> tuple[int, int, int]:
    """Return (tail_q, bc_mem, st_disk) for a UFunction export blob."""
    for q in range(len(blob) - 8, -1, -1):
        bc, st = struct.unpack_from("<ii", blob, q)
        end = q + 8 + st
        if 0 < st and 0 < bc < 4 * st and st < 4 * bc and len(blob) - end == 12 and blob[end - 1] == 0x53:
            return q, bc, st
    raise ValueError("Could not locate UFunction ScriptBytecodeSize/ScriptStorageSize tail")


def append_fname(uasset: bytearray, new_name: str) -> tuple[bytearray, int]:
    """Append a single ASCII FName with exact UE 4.27 hashes to NameMap, updating all summary/export offsets."""
    pos = door_patch.parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    ncnt = struct.unpack_from("<i", uasset, pos["ncnt"])[0]
    noff = struct.unpack_from("<i", uasset, pos["noff"])[0]
    ecnt = struct.unpack_from("<i", uasset, pos["ecnt"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]
    ioff = struct.unpack_from("<i", uasset, pos["ioff"])[0]
    dep_off = struct.unpack_from("<i", uasset, pos["dep_off"])[0]
    ar_off = struct.unpack_from("<i", uasset, pos["ar_off"])[0]
    bd_off = struct.unpack_from("<q", uasset, pos["bd_off"])[0]
    pd_off = struct.unpack_from("<i", uasset, pos["pd_off"])[0]

    nh1, nh2 = door_patch.ue4_fname_hashes(new_name)
    name_bytes = struct.pack("<i", len(new_name) + 1) + new_name.encode("ascii") + b"\0" + struct.pack("<HH", nh1, nh2)
    d_name = len(name_bytes)

    exports_bytes = bytearray(uasset[eoff : eoff + ecnt * 104])
    for j in range(ecnt):
        jp = j * 104
        so = struct.unpack_from("<q", exports_bytes, jp + 36)[0]
        struct.pack_into("<q", exports_bytes, jp + 36, so + d_name)

    summary = bytearray(uasset[:noff])
    struct.pack_into("<i", summary, pos["tot_hdr"], tot_hdr + d_name)
    struct.pack_into("<i", summary, pos["ncnt"], ncnt + 1)
    struct.pack_into("<i", summary, pos["ioff"], ioff + d_name)
    struct.pack_into("<i", summary, pos["eoff"], eoff + d_name)
    struct.pack_into("<i", summary, pos["dep_off"], dep_off + d_name)
    struct.pack_into("<i", summary, pos["ar_off"], ar_off + d_name)
    struct.pack_into("<q", summary, pos["bd_off"], bd_off + d_name)
    struct.pack_into("<i", summary, pos["pd_off"], pd_off + d_name)

    out = (
        bytearray(summary)
        + uasset[noff:ioff]
        + name_bytes
        + uasset[ioff:eoff]
        + exports_bytes
        + uasset[eoff + ecnt * 104 :]
    )
    assert len(out) == len(uasset) + d_name
    return out, ncnt


def add_preload_cbs(uasset: bytearray, additions: list[tuple[int, int]]) -> bytearray:
    """Insert (export_k_0based, dep_pkg_index) into each export's cbs bucket in PreloadDependencies.

    Updates TotalHeaderSize, PreloadDependencyCount, BulkDataStartOffset, and all Export SerialOffsets.
    """
    pos = door_patch.parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    ecnt = struct.unpack_from("<i", uasset, pos["ecnt"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]
    bd_off = struct.unpack_from("<q", uasset, pos["bd_off"])[0]
    pd_cnt = struct.unpack_from("<i", uasset, pos["pd_cnt"])[0]
    pd_off = struct.unpack_from("<i", uasset, pos["pd_off"])[0]

    assert tot_hdr == len(uasset)
    assert pd_off + pd_cnt * 4 == len(uasset)

    pds = [v for (v,) in struct.iter_unpack("<i", uasset[pd_off : pd_off + pd_cnt * 4])]
    exports_bytes = bytearray(uasset[eoff : eoff + ecnt * 104])

    # Resolve current first/sbs/cbs and sort descending by insertion position
    ops = []
    for k, dep in additions:
        ep = k * 104
        first, sbs, cbs, sbc, cbc = struct.unpack_from("<iiiii", exports_bytes, ep + 84)
        assert dep not in pds[first + sbs : first + sbs + cbs], f"dep {dep} already in export {k+1} cbs"
        ops.append((first + sbs + cbs, k, dep))
    ops.sort(key=lambda x: x[0], reverse=True)

    for insert_pos, k, dep in ops:
        pds.insert(insert_pos, dep)
        ep = k * 104
        old_cbs = struct.unpack_from("<i", exports_bytes, ep + 92)[0]
        struct.pack_into("<i", exports_bytes, ep + 92, old_cbs + 1)
        for j in range(ecnt):
            jp = j * 104
            jfirst = struct.unpack_from("<i", exports_bytes, jp + 84)[0]
            if j != k and jfirst >= insert_pos:
                struct.pack_into("<i", exports_bytes, jp + 84, jfirst + 1)

    d_pd = len(additions) * 4
    for j in range(ecnt):
        jp = j * 104
        so = struct.unpack_from("<q", exports_bytes, jp + 36)[0]
        struct.pack_into("<q", exports_bytes, jp + 36, so + d_pd)

    out = bytearray(uasset[:eoff]) + exports_bytes + bytearray(uasset[eoff + ecnt * 104 : pd_off])
    out += b"".join(struct.pack("<i", v) for v in pds)

    struct.pack_into("<i", out, pos["tot_hdr"], tot_hdr + d_pd)
    struct.pack_into("<q", out, pos["bd_off"], bd_off + d_pd)
    struct.pack_into("<i", out, pos["pd_cnt"], pd_cnt + len(additions))
    assert len(out) == len(uasset) + d_pd
    return out


def splice_export_uexp(uasset: bytearray, uexp: bytearray, export_k: int, new_blob: bytes) -> None:
    """Replace Export[export_k]'s blob in `uexp` (in-place) and update Export SerialSize/Offsets & BulkDataStartOffset."""
    pos = door_patch.parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    ecnt = struct.unpack_from("<i", uasset, pos["ecnt"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]
    bd_off = struct.unpack_from("<q", uasset, pos["bd_off"])[0]

    ep = eoff + export_k * 104
    old_sz, old_so = struct.unpack_from("<qq", uasset, ep + 28)
    uexp_off = old_so - tot_hdr
    delta = len(new_blob) - old_sz

    uexp[uexp_off : uexp_off + old_sz] = new_blob
    struct.pack_into("<q", uasset, ep + 28, len(new_blob))

    if delta != 0:
        for j in range(export_k + 1, ecnt):
            jp = eoff + j * 104
            so = struct.unpack_from("<q", uasset, jp + 36)[0]
            struct.pack_into("<q", uasset, jp + 36, so + delta)
        struct.pack_into("<q", uasset, pos["bd_off"], bd_off + delta)


def patch_player_car(src_uasset: Path, dst_uasset: Path) -> None:
    names, imps, exps = uinfo.parse(str(src_uasset))
    uasset = bytearray(src_uasset.read_bytes())
    uexp = bytearray(src_uasset.with_suffix(".uexp").read_bytes())

    # 1. Append FName('SetActorEnableCollision') & FName('SetRelativeScale3D') + add PreloadDependencies
    for imp_idx, imp_nm in (
        (-510, "K2_SetRelativeLocation"),
        (-410, "BreakVector"),
        (-370, "K2_GetActorLocation"),
        (-371, "K2_GetActorRotation"),
        (-430, "GetRightVector"),
        (-471, "Subtract_VectorVector"),
        (-418, "Dot_VectorVector"),
    ):
        assert imps[-imp_idx - 1][3] == imp_nm, f"Import {imp_idx} != {imp_nm}"
    assert exps[0][3] == "ExecuteUbergraph_BP_PlayerCarNew"
    assert exps[249][3] == "GetTempSeatSocketTransform"
    uasset, fn_set_coll_name_idx = append_fname(uasset, "SetActorEnableCollision")
    names = list(names) + ["SetActorEnableCollision"]
    uasset, fn_set_scale_name_idx = append_fname(uasset, "SetRelativeScale3D")
    names = list(names) + ["SetRelativeScale3D"]
    uasset, fn_is_sim_name_idx = append_fname(uasset, "IsSimulatingPhysics")
    names = list(names) + ["IsSimulatingPhysics"]
    uasset = add_preload_cbs(
        uasset,
        [(0, -510), (0, -410), (0, -370), (0, -371), (0, -430), (0, -471), (0, -418), (249, 1)],
    )

    pos = door_patch.parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]

    # 2. Extract Export[1] ExecuteUbergraph_BP_PlayerCarNew blob & bytecode
    sz1, so1 = struct.unpack_from("<qq", uasset, eoff + 0 * 104 + 28)
    blob1 = bytearray(uexp[so1 - tot_hdr : so1 - tot_hdr + sz1])
    q1, bc1, st1 = find_ufunc_code_header(blob1)
    code1 = bytes(blob1[q1 + 8 : q1 + 8 + st1])
    assert code1[-1] == 0x53
    assert mem_size_of(code1, names, imps, exps) == bc1

    cave_mem_start = bc1 - 1  # replaces trailing EX_EndOfScript (0x53)

    # Exact verified instruction pieces from ExecuteUbergraph_BP_PlayerCarNew / GetTempSeatSocketTransform / LocateSafeExitPoint
    find_mgr = bytes.fromhex("5f0001000000a70300002d0000000100000068c0fdffff17207efdffff16")
    mgr_var = bytes.fromhex("0001000000a70300002d00000001000000")      # CallFunc_K2FindManager_ReturnValue_44
    open_r = bytes.fromhex("00010000003a0300000200000001000000")       # CallFunc_GetDoorState_Open_1
    open_l = bytes.fromhex("00010000003a0300000000000001000000")       # CallFunc_GetDoorState_Open
    not_var = bytes.fromhex("0001000000c30300000a00000001000000")      # CallFunc_Not_PreBool_ReturnValue_9
    and_var = bytes.fromhex("0001000000bf0200000500000001000000")      # CallFunc_BooleanAND_ReturnValue_4
    hit_var = bytes.fromhex("0001000000a10300000000000001000000")      # CallFunc_K2_SetRelativeRotation_SweepHitResult
    self_seat = bytes.fromhex("01010000000b0c00000000000005010000")    # self.TempSocket_Seat
    self_exit = bytes.fromhex("0101000000050c00000000000005010000")    # self.TempExitLocation
    self_trace = bytes.fromhex("0101000000070c00000000000005010000")   # self.TempExitLocation_StartTrace
    self_exithandle = bytes.fromhex("01010000009d0c00000000000005010000")   # self.UICollision_ExitHandle
    self_exithandle2 = bytes.fromhex("01010000009e0c00000000000005010000")  # self.UICollision_ExitHandle2
    self_door_hl = bytes.fromhex("01010000009a0500000000000005010000")      # self.DoorInteriorHighlightMesh
    self_enter_box = b"\x01" + struct.pack("<iiii", 1, 3227, 0, 261)        # self.UICollision_EnterDriverDoor
    self_ext_hl = b"\x01" + struct.pack("<iiii", 1, 1432, 0, 261)           # self.DoorExteriorHighlightMesh

    fn_not_prebool = b"\x68" + struct.pack("<i", -454)
    fn_bool_and = b"\x68" + struct.pack("<i", -406)
    fn_set_rel_loc = b"\x1c" + struct.pack("<i", -510)
    fn_break_vec = b"\x68" + struct.pack("<i", -410)
    fn_gt_float = b"\x68" + struct.pack("<i", -432)
    fn_get_loc = b"\x1c" + struct.pack("<i", -370)
    fn_get_rot = b"\x1c" + struct.pack("<i", -371)
    fn_right_vec = b"\x68" + struct.pack("<i", -430)
    fn_sub_vec = b"\x68" + struct.pack("<i", -471)
    fn_dot_vec = b"\x68" + struct.pack("<i", -418)
    # Scratch locals on ExecuteUbergraph_BP_PlayerCarNew
    tmp_fx = bytes.fromhex("0001000000e70300001100000001000000")
    tmp_fy = bytes.fromhex("0001000000fd0200000c00000001000000")
    tmp_fz = bytes.fromhex("0001000000fb0b00000c00000001000000")
    tmp_gt = bytes.fromhex("0001000000830300000000000001000000")
    tmp_vec_fp = bytes.fromhex("01000000f50200000000000001000000")          # CallFunc_CreateImpactMessage_Location (FVector)
    tmp_vec = b"\x00" + tmp_vec_fp
    # Cloned verbatim from mem=46371 & 46422:
    find_char_mgr = bytes.fromhex("5f0001000000a70300001d0000000100000068c0fdffff172078fdffff16")
    get_char_actor = bytes.fromhex("5f0001000000320300000000000001000000190001000000a70300001d000000010000000a000000010000003203000000000000010000001ccdfdffff16")
    char_actor_var = bytes.fromhex("0001000000320300000000000001000000")    # CallFunc_GetCharacterActor_ReturnValue
    # tmp_gt = Dot(PlayerChar.K2_GetActorLocation() - self.K2_GetActorLocation(), GetRightVector(self.K2_GetActorRotation())) > 0.0
    check_player_on_right = (
        find_char_mgr
        + get_char_actor
        + b"\x0f" + tmp_vec_fp + tmp_vec
        + b"\x19" + char_actor_var + struct.pack("<I", 10) + tmp_vec_fp + fn_get_loc + b"\x16"
        + b"\x0f" + tmp_fy[1:] + tmp_fy
        + fn_dot_vec
        + fn_sub_vec + tmp_vec + fn_get_loc + b"\x16" + b"\x16"
        + fn_right_vec + fn_get_rot + b"\x16" + b"\x16"
        + b"\x16"
        + b"\x14" + tmp_gt + fn_gt_float + tmp_fy + b"\x1e" + struct.pack("<f", 0.0) + b"\x16"
    )
    # EX_Context(self.TempSocket_Seat, self.RelativeLocation) — cloned from Export[187] with self_seat
    seat_rel_loc_expr = (
        b"\x19" + self_seat + struct.pack("<I", 9)
        + bytes.fromhex("01000000b809000000000000f8feffff0101000000b809000000000000f8feffff")
    )
    name_get_door_state = bytes.fromhex("9506000000000000")
    # GetItemManifestationEquippedInSlot(Car.Equip.Internal.LimBox, Manifestation_4, HasItem_4)
    # Cloned from mem=4475 with mgr_var & tag Car.Equip.Internal.LimBox (NameIdx 0x044E)
    get_limbox = (
        b"\x19" + mgr_var + struct.pack("<I", 59) + b"\x00" * 8
        + bytes.fromhex("45af060000000000002ff6fbffff0c000000214e040000000000003000010000005c030000050000000100000000010000005b030000050000000100000016")
    )
    limbox_var = bytes.fromhex("00010000005c0300000500000001000000")  # CallFunc_GetItemManifestationEquippedInSlot_Manifestation_4

    def set_limbox_collision(enabled: bool) -> bytes:
        # Context expr mem size: EX_VirtualFunction(1+12) + bool(1) + EndParms(1) = 15 (0x0F)
        return (
            get_limbox
            + b"\x19" + limbox_var + struct.pack("<I", 15) + b"\x00" * 8
            + b"\x1b" + struct.pack("<ii", fn_set_coll_name_idx, 0)
            + (b"\x27" if enabled else b"\x28")
            + b"\x16"
        )

    def set_rel_scale(self_comp: bytes, sx: float, sy: float, sz: float) -> bytes:
        # Context expr mem size: EX_VirtualFunction(1+12) + EX_VectorConst(1+12) + EndParms(1) = 27 (0x1B)
        return (
            b"\x19" + self_comp + struct.pack("<I", 27) + b"\x00" * 8
            + b"\x1b" + struct.pack("<ii", fn_set_scale_name_idx, 0)
            + b"\x22" + struct.pack("<fff", sx, sy, sz)
            + b"\x16"
        )
    # CallFunc_MakeLiteralByte_ReturnValue = MakeLiteralByte(<byte>) — required because
    # BP_CarManager::GetDoorState takes Door by reference (CPF_ReferenceParm / out.Door)!
    lit_byte_var = bytes.fromhex("0001000000af0300000000000001000000")
    make_lit_byte_prefix = bytes.fromhex("0f01000000af03000000000000010000000001000000af0300000000000001000000681bfeffff24")

    def get_door_state(door_idx: int, out_bool: bytes) -> bytes:
        # Context expr mem size: EX_LocalVirtualFunction(1+12) + local(9) + local(9) + EndParms(1) = 32 (0x20)
        return (
            make_lit_byte_prefix + bytes([door_idx, 0x16])
            + b"\x19" + mgr_var + struct.pack("<I", 32) + b"\x00" * 8
            + b"\x45" + name_get_door_state
            + lit_byte_var
            + out_bool
            + b"\x16"
        )

    def set_rel_loc(self_comp: bytes, x: float, y: float, z: float) -> bytes:
        # Context expr mem size: EX_FinalFunction(1+8) + EX_VectorConst(1+12) + false(1) + local(9) + true(1) + EndParms(1) = 34
        return (
            b"\x19" + self_comp + struct.pack("<I", 34) + b"\x00" * 8
            + fn_set_rel_loc
            + b"\x22" + struct.pack("<fff", x, y, z)
            + b"\x28"
            + hit_var
            + b"\x27"
            + b"\x16"
        )

    def let_not(dst: bytes, src: bytes) -> bytes:
        return b"\x14" + dst + fn_not_prebool + src + b"\x16"

    def let_and(dst: bytes, a: bytes, b: bytes) -> bytes:
        return b"\x14" + dst + fn_bool_and + a + b + b"\x16"

    def jump_if_not(target_mem: int, cond: bytes) -> bytes:
        return b"\x07" + struct.pack("<I", target_mem) + cond

    # Seat-mirroring cave (called from GetTempSeatSocketTransform):
    # GUARD: if PlayerCarState == 1 (already seated inside the car!), pop immediately WITHOUT touching
    # TempSocket_Seat! Otherwise a 1-frame chassis/pawn lag on fast right turns makes Dot > 0 and teleports
    # the driver's camera into the passenger seat!
    # Cloned verbatim from @76134 in ExecuteUbergraph_BP_PlayerCarNew (with mgr_var):
    get_car_state = (
        b"\x19" + mgr_var + struct.pack("<I", 0x17) + b"\x00" * 8
        + bytes.fromhex("457406000000000000000100000016030000020000000100000016")
    )
    in_car_bool = bytes.fromhex("0001000000020300000200000001000000")  # CallFunc_EqualEqual_ByteByte_ReturnValue_2
    check_in_car = (
        get_car_state
        + bytes.fromhex("140001000000020300000200000001000000685cfeffff0001000000160300000200000001000000240116")
    )
    in_car_prefix = find_mgr + check_in_car
    jif_in_car_mem = mem_size_of(jump_if_not(0, in_car_bool) + b"\x4d", names, imps, exps)
    check_side_mem = cave_mem_start + mem_size_of(in_car_prefix, names, imps, exps) + jif_in_car_mem

    # Uses player's actual side of the car (Dot(PlayerLoc - CarLoc, CarRight) > 0.0) when on foot (PlayerCarState != 1).
    prefix = in_car_prefix + jump_if_not(check_side_mem, in_car_bool) + b"\x4d" + check_player_on_right
    right_branch = (
        set_rel_loc(self_seat, 26.63, 45.81, -15.56)
        + set_rel_loc(self_exit, -49.29, 168.16, 13.83)
        + set_rel_loc(self_trace, -49.29, 168.16, 86.22)
        + set_rel_loc(self_exithandle, 58.0023, 90.7942, 12.1959)
        + set_rel_loc(self_exithandle2, 54.7166, 90.7943, 44.0970)
        # Both masks are children of Chassis.Door_FL. Reflect around the
        # centre line by translating between the two hinge sockets as well.
        + set_rel_loc(self_door_hl, 0.0, 188.236, -20.0)
        + set_rel_scale(self_door_hl, 1.0, -1.0, 1.0)
        + set_limbox_collision(False)
        + b"\x4d"  # EX_PopExecutionFlow
    )
    left_branch = (
        set_rel_loc(self_seat, 26.63, -45.81, -15.56)
        + set_rel_loc(self_exit, -49.29, -168.16, 13.83)
        + set_rel_loc(self_trace, -49.29, -168.16, 86.22)
        + set_rel_loc(self_exithandle, 58.0023, -90.7942, 12.1959)
        + set_rel_loc(self_exithandle2, 54.7166, -90.7943, 44.0970)
        + set_rel_loc(self_door_hl, 0.0, 0.0, -20.0)
        + set_rel_scale(self_door_hl, 1.0, 1.0, 1.0)
        + set_limbox_collision(True)
    )
    seat_epilogue = b"\x4d"  # EX_PopExecutionFlow

    jif_gt_mem = mem_size_of(jump_if_not(0, tmp_gt), names, imps, exps)
    check_left_mem = (
        cave_mem_start
        + mem_size_of(prefix, names, imps, exps)
        + jif_gt_mem
        + mem_size_of(right_branch, names, imps, exps)
    )
    done_mem = check_left_mem + mem_size_of(left_branch, names, imps, exps)

    seat_cave = (
        prefix
        + jump_if_not(check_left_mem, tmp_gt)
        + right_branch
        + left_branch
        + seat_epilogue
    )

    # Passenger-seat input guards: if TempSocket_Seat.RelativeLocation.Y > 0.0 -> pop (ignore); else jump to original!
    def make_passenger_guard(orig_entry_mem: int) -> bytes:
        break_seat = fn_break_vec + seat_rel_loc_expr + tmp_fx + tmp_fy + tmp_fz + b"\x16"
        gt_zero = b"\x14" + tmp_gt + fn_gt_float + tmp_fy + b"\x1e" + struct.pack("<f", 0.0) + b"\x16"
        return break_seat + gt_zero + jump_if_not(orig_entry_mem, tmp_gt) + b"\x4d"

    guards_spec = [
        (43, "AccelerateBrake", 40040),
        (42, "SteerLeftRight", 40248),
        (41, "Handbrake", 41076),
        (29, "SetAbilityPressed", 41844),
    ]
    guards_bytes = b""
    guard_offsets = {}
    cur_mem = cave_mem_start + mem_size_of(seat_cave, names, imps, exps)
    for exp_k, fn_nm, orig_ep in guards_spec:
        assert exps[exp_k][3] == fn_nm
        guard_offsets[exp_k] = (orig_ep, cur_mem)
        g = make_passenger_guard(orig_ep)
        guards_bytes += g
        cur_mem += mem_size_of(g, names, imps, exps)

    # Hold-open / hold-close door from inside (mem=36830 Delay -> skipconst 2043):
    # If seated on passenger side (TempSocket_Seat.Y > 0.0), toggle door 1 (FrontRightDoor) instead of door 0!
    toggle_door_mem = cur_mem
    break_seat = fn_break_vec + seat_rel_loc_expr + tmp_fx + tmp_fy + tmp_fz + b"\x16"
    gt_zero = b"\x14" + tmp_gt + fn_gt_float + tmp_fy + b"\x1e" + struct.pack("<f", 0.0) + b"\x16"
    toggle_door_cave = (
        break_seat
        + gt_zero
        + jump_if_not(2043, tmp_gt)
        + make_lit_byte_prefix + bytes([1, 0x16])
        + b"\x06" + struct.pack("<I", 2073)
    )
    cur_mem += mem_size_of(toggle_door_cave, names, imps, exps)

    # CAVE_DOOR_CHANGED (Export[54] OnDoorChanged_Event_0, orig EntryPoint 37805):
    # Whenever FrontRightDoor (1) is open and FrontLeftDoor (0) is closed, move Highlight_EnterDoor's
    # box (UICollision_EnterDriverDoor) & DoorExteriorHighlightMesh to the right doorway so holding E
    # to open the passenger door lets you enter through the open doorway!
    door_changed_mem = cur_mem
    dc_prefix = (
        find_mgr
        + get_door_state(1, open_r)
        + get_door_state(0, open_l)
        + let_not(not_var, open_l)
        + let_and(and_var, open_r, not_var)
    )
    dc_right = (
        set_rel_loc(self_enter_box, 57.8346, 91.8088, 30.6002)
        + set_rel_loc(self_ext_hl, 0.0, 188.236, 0.0)
        + set_rel_scale(self_ext_hl, 1.0, -1.0, 1.0)
        + b"\x06" + struct.pack("<I", 37805)
    )
    dc_left = (
        set_rel_loc(self_enter_box, 57.8346, -91.8088, 30.6002)
        + set_rel_loc(self_ext_hl, 0.0, 0.0, 0.0)
        + set_rel_scale(self_ext_hl, 1.0, 1.0, 1.0)
        + b"\x06" + struct.pack("<I", 37805)
    )
    dc_jif_mem = mem_size_of(jump_if_not(0, and_var), names, imps, exps)
    dc_left_mem = door_changed_mem + mem_size_of(dc_prefix, names, imps, exps) + dc_jif_mem + mem_size_of(dc_right, names, imps, exps)
    door_changed_cave = dc_prefix + jump_if_not(dc_left_mem, and_var) + dc_right + dc_left
    guard_offsets[53] = (37805, door_changed_mem)
    assert exps[53][3] == "OnDoorChanged_Event_0"
    cur_mem += mem_size_of(door_changed_cave, names, imps, exps)

    # CAVE_ENTER_DOOR (Export[89] BndEvt__Highlight_EnterDoor, orig EntryPoint 23858):
    # If player is on the right side of the car, call self.SLOT_FrontRightDoor.GetItemActor -> StartEntry(false)!
    enter_door_mem = cur_mem
    # Cloned from mem=23858 with SLOT_FrontRightDoor (NameIdx 2801 = 0x0AF1 instead of 0x0AEF)
    get_right_door_actor = bytes.fromhex(
        "5f0001000000580300000000000001000000190101000000f10a0000000000000501000013000000010000005803000000000000010000001cd1fdffff000100000057030000000000000100000016"
    )
    enter_door_cave = (
        check_player_on_right
        + jump_if_not(23858, tmp_gt)
        + get_right_door_actor
        + b"\x06" + struct.pack("<I", 23909)
    )
    guard_offsets[88] = (23858, enter_door_mem)
    assert exps[88][3].startswith("BndEvt__Highlight_EnterDoor")
    cur_mem += mem_size_of(enter_door_cave, names, imps, exps)

    cave = seat_cave + guards_bytes + toggle_door_cave + door_changed_cave + enter_door_cave + b"\x53"  # final EX_EndOfScript

    # Patch mem=36830 LatentActionInfo skipconst 2043 (at disk 50330..50335) -> toggle_door_mem
    code1_mut = bytearray(code1[:-1])
    old_skip = b"\x5b" + struct.pack("<I", 2043)
    assert bytes(code1_mut[50310:50352]).count(old_skip) == 1, "skipconst 2043 not found at mem=36830"
    sp_off = 50310 + bytes(code1_mut[50310:50352]).index(old_skip)
    code1_mut[sp_off : sp_off + 5] = b"\x5b" + struct.pack("<I", toggle_door_mem)

    new_code1 = bytes(code1_mut) + cave
    new_bc1 = mem_size_of(new_code1, names, imps, exps)
    new_st1 = len(new_code1)
    new_blob1 = bytes(blob1[:q1]) + struct.pack("<ii", new_bc1, new_st1) + new_code1 + bytes(blob1[q1 + 8 + st1 :])
    splice_export_uexp(uasset, uexp, 0, new_blob1)

    # Redirect EntryPoint of AccelerateBrake, SteerLeftRight, Handbrake, SetAbilityPressed in-place (4 bytes each)
    for exp_k, (orig_ep, new_ep) in guard_offsets.items():
        sz_g, so_g = struct.unpack_from("<qq", uasset, eoff + exp_k * 104 + 28)
        uoff_g = so_g - tot_hdr
        blob_g = bytearray(uexp[uoff_g : uoff_g + sz_g])
        old_call = b"\x46" + struct.pack("<i", 1) + b"\x1d" + struct.pack("<I", orig_ep) + b"\x16"
        new_call = b"\x46" + struct.pack("<i", 1) + b"\x1d" + struct.pack("<I", new_ep) + b"\x16"
        idx_c = blob_g.find(old_call)
        assert idx_c >= 0, f"Could not find EntryPoint {orig_ep} in {exps[exp_k][3]}"
        blob_g[idx_c : idx_c + len(old_call)] = new_call
        uexp[uoff_g : uoff_g + sz_g] = blob_g

    # 3. Prepend ExecuteUbergraph_BP_PlayerCarNew(cave_mem_start) to Export[250] GetTempSeatSocketTransform
    sz250, so250 = struct.unpack_from("<qq", uasset, eoff + 249 * 104 + 28)
    blob250 = bytearray(uexp[so250 - tot_hdr : so250 - tot_hdr + sz250])
    q250, bc250, st250 = find_ufunc_code_header(blob250)
    code250 = bytes(blob250[q250 + 8 : q250 + 8 + st250])
    assert mem_size_of(code250, names, imps, exps) == bc250

    call_cave = b"\x46" + struct.pack("<i", 1) + b"\x1d" + struct.pack("<I", cave_mem_start) + b"\x16"
    assert len(call_cave) == 11
    assert mem_size_of(call_cave, names, imps, exps) == 15

    new_code250 = call_cave + code250
    new_bc250 = mem_size_of(new_code250, names, imps, exps)
    new_st250 = len(new_code250)
    assert new_bc250 == bc250 + 15
    assert new_st250 == st250 + 11
    new_blob250 = bytes(blob250[:q250]) + struct.pack("<ii", new_bc250, new_st250) + new_code250 + bytes(blob250[q250 + 8 + st250 :])
    splice_export_uexp(uasset, uexp, 249, new_blob250)

    # 4. Relocate SLOT_Internal_Gobbler (Export[701]) & SLOT_Internal_GobblerScreen (Export[702])
    #    so the new passenger seat / ARC / Map Screen models sit in their redesigned positions natively!
    assert exps[700][3] == "SLOT_Internal_Gobbler_GEN_VARIABLE"
    assert exps[701][3] == "SLOT_Internal_GobblerScreen_GEN_VARIABLE"
    hdr_rel_loc = bytes.fromhex("b809000000000000d80b0000000000000c000000000000001e0d0000000000000000000000000000000000000000000000")
    hdr_rel_rot = bytes.fromhex("b909000000000000d80b0000000000000c00000000000000ef090000000000000000000000000000000000000000000000")
    hdr_rel_scl = bytes.fromhex("ba09000000000000d80b0000000000000c000000000000001e0d0000000000000000000000000000000000000000000000")
    none_tail = bytes.fromhex("b80800000000000000000000")

    def inject_slot_props(export_k: int, props: bytes) -> None:
        sz_s, so_s = struct.unpack_from("<qq", uasset, eoff + export_k * 104 + 28)
        blob_s = bytes(uexp[so_s - tot_hdr : so_s - tot_hdr + sz_s])
        assert blob_s.endswith(none_tail), f"Export[{export_k+1}] unexpected tail: {blob_s[-12:].hex()}"
        splice_export_uexp(uasset, uexp, export_k, blob_s[:-12] + props + none_tail)

    inject_slot_props(700, hdr_rel_loc + struct.pack("<fff", -80.0, -40.25, 46.0))
    inject_slot_props(
        701,
        hdr_rel_loc + struct.pack("<fff", 35.62091, -1.31980, -13.039)
        + hdr_rel_rot + struct.pack("<fff", 12.0, 4.0, 0.0)
        + hdr_rel_scl + struct.pack("<fff", 0.8, 0.8, 0.8),
    )
    # 5. Enable doorless passenger entry: copy bInteractableWhenEmpty = true (26B) to SLOT_FrontRightDoor (Export[686])
    assert exps[685][3] == "SLOT_FrontRightDoor_GEN_VARIABLE"
    prop_interact_empty = bytes.fromhex("0d02000000000000340200000000000000000000000000000100")
    inject_slot_props(685, prop_interact_empty)

    # 6. Guard Export[239] On Looping Phyiscs Wake Timer: if self.Chassis.IsSimulatingPhysics(None) is false
    #    (i.e. kinematic follower car on client or host), return immediately without calling VehicleController.Wake()!
    assert exps[238][3] == "On Looping Phyiscs Wake Timer"
    sz239, so239 = struct.unpack_from("<qq", uasset, eoff + 238 * 104 + 28)
    blob239 = bytearray(uexp[so239 - tot_hdr : so239 - tot_hdr + sz239])
    q239, bc239, st239 = find_ufunc_code_header(blob239)
    code239 = bytearray(blob239[q239 + 8 : q239 + 8 + st239])
    assert mem_size_of(bytes(code239), names, imps, exps) == bc239

    wake_bool_fp = bytes.fromhex("01000000a903000000000000ef000000")  # CallFunc_Less_FloatFloat_ReturnValue (local bool)
    wake_bool_var = b"\x00" + wake_bool_fp
    self_chassis = bytes.fromhex("01010000009304000000000000eafeffff")
    # Context expr mem size: EX_VirtualFunction(1+12) + EX_NameConst(1+12) + EX_EndFunctionParms(1) = 27
    check_chassis_sim = (
        b"\x14" + wake_bool_var
        + b"\x19" + self_chassis + struct.pack("<I", 27) + wake_bool_fp
        + b"\x1b" + struct.pack("<ii", fn_is_sim_name_idx, 0)
        + b"\x21" + struct.pack("<ii", 2232, 0)  # FName('None')
        + b"\x16"
    )
    wake_guard_mem = mem_size_of(check_chassis_sim + jump_if_not(0, wake_bool_var), names, imps, exps)
    # Shift the 3 internal jump targets in On Looping Phyiscs Wake Timer (125, 381, 381) by +wake_guard_mem
    for old_t, disk_pos in ((125, 131), (381, 153), (381, 360)):
        assert struct.unpack_from("<I", code239, disk_pos)[0] == old_t, f"Wake timer jump@{disk_pos} != {old_t}"
        struct.pack_into("<I", code239, disk_pos, old_t + wake_guard_mem)
    new_code239 = check_chassis_sim + jump_if_not(381 + wake_guard_mem, wake_bool_var) + bytes(code239)
    new_bc239 = mem_size_of(new_code239, names, imps, exps)
    new_st239 = len(new_code239)
    assert new_bc239 == bc239 + wake_guard_mem
    new_blob239 = bytes(blob239[:q239]) + struct.pack("<ii", new_bc239, new_st239) + new_code239 + bytes(blob239[q239 + 8 + st239 :])
    splice_export_uexp(uasset, uexp, 238, new_blob239)

    dst_uasset.parent.mkdir(parents=True, exist_ok=True)
    dst_uasset.write_bytes(bytes(uasset))
    dst_uasset.with_suffix(".uexp").write_bytes(bytes(uexp))
    print(
        f"Patched {dst_uasset.name}: cave@{cave_mem_start} (check_left={check_left_mem}, done={done_mem}), "
        f"Ubergraph +{len(new_code1)-len(code1)}B disk / +{new_bc1-bc1}B mem, GetTempSeatSocketTransform +11B disk, "
        f"relocated SLOT_Internal_Gobbler & SLOT_Internal_GobblerScreen"
    )


def patch_main_character(src_uasset: Path, dst_uasset: Path) -> None:
    names, imps, exps = uinfo.parse(str(src_uasset))
    uasset = bytearray(src_uasset.read_bytes())
    uexp = bytearray(src_uasset.with_suffix(".uexp").read_bytes())

    assert exps[0][3] == "ExecuteUbergraph_PDP_MainCharacter"
    assert exps[43][3] == "ReceiveTick"
    assert exps[183][3] == "CharMoveComp"
    assert imps[149][3] == "GetAttachParentActor"
    assert imps[244][3] == "IsValid"
    # Append FName('bEnablePhysicsInteraction') and set it to false on CharMoveComp (Export[184])
    # so walking players never physically shove/launch the car chassis.
    # Also register Import[-150] (GetAttachParentActor) as a preload dependency of ExecuteUbergraph_PDP_MainCharacter.
    uasset, phys_int_name_idx = append_fname(uasset, "bEnablePhysicsInteraction")
    names = list(names) + ["bEnablePhysicsInteraction"]
    uasset, fn_set_tick_name_idx = append_fname(uasset, "SetComponentTickEnabled")
    names = list(names) + ["SetComponentTickEnabled"]
    uasset, fn_set_act_coll_name_idx = append_fname(uasset, "SetActorEnableCollision")
    names = list(names) + ["SetActorEnableCollision"]
    uasset = add_preload_cbs(uasset, [(0, -150)])
    pos = door_patch.parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]

    sz_cm, so_cm = struct.unpack_from("<qq", uasset, eoff + 183 * 104 + 28)
    blob_cm = bytes(uexp[so_cm - tot_hdr : so_cm - tot_hdr + sz_cm])
    cm_none_tail = bytes.fromhex("530400000000000000000000")
    assert blob_cm.endswith(cm_none_tail), f"CharMoveComp unexpected tail: {blob_cm[-12:].hex()}"
    prop_no_phys = struct.pack("<ii", phys_int_name_idx, 0) + struct.pack("<ii", 217, 0) + b"\x00" * 8 + b"\x00\x00"
    splice_export_uexp(uasset, uexp, 183, blob_cm[:-12] + prop_no_phys + cm_none_tail)

    sz1, so1 = struct.unpack_from("<qq", uasset, eoff + 0 * 104 + 28)
    blob1 = bytearray(uexp[so1 - tot_hdr : so1 - tot_hdr + sz1])
    q1, bc1, st1 = find_ufunc_code_header(blob1)
    code1 = bytearray(blob1[q1 + 8 : q1 + 8 + st1])
    assert code1[-1] == 0x53
    assert mem_size_of(bytes(code1), names, imps, exps) == bc1

    # Verify exact original bytes at Site A (disk 13600..13630, mem 10412..10442),
    # Site B (disk 18968..18998, mem 14524..14554), and Site C (disk 26258..26288, mem 20042..20072)
    orig_site_a = bytes.fromhex("5f0001000000a20100000e0000000100000068e5feffff1720ddfeffff16")
    orig_site_b = bytes.fromhex("5f0001000000a2010000470000000100000068e5feffff1720ddfeffff16")
    orig_site_c = bytes.fromhex("5f0001000000a20100000d0000000100000068e5feffff1720ddfeffff16")
    assert bytes(code1[13600:13630]) == orig_site_a, "Site A bytes mismatch"
    assert bytes(code1[18968:18998]) == orig_site_b, "Site B bytes mismatch"
    assert bytes(code1[26258:26288]) == orig_site_c, "Site C bytes mismatch"

    # Cloned verified instructions from ExecuteUbergraph_PDP_MainCharacter:
    is_valid_opt = bytes.fromhex("1400010000008e0100000200000001000000680bffffff0001000000b4030000000000000100000016")
    is_valid_var = bytes.fromhex("00010000008e0100000200000001000000")  # CallFunc_IsValid_ReturnValue_1
    cast_door4 = bytes.fromhex("0f00000000000000000001000000c1030000050000000100000052e1ffffff0001000000b40300000000000001000000")
    cast_door5 = bytes.fromhex("0f00000000000000000001000000c1030000060000000100000052e1ffffff0001000000b40300000000000001000000")
    cast_door3 = bytes.fromhex("0f00000000000000000001000000c1030000040000000100000052e1ffffff0001000000b40300000000000001000000")
    # Exact bSuccess checks from mem 10684, 14821, 20310
    cast_ok4 = bytes(code1[13916:13961])
    cast_ok5 = bytes(code1[19321:19366])
    cast_ok3 = bytes(code1[26570:26615])
    bsucc_var4 = bytes(code1[13962:13979])
    bsucc_var5 = bytes(code1[19367:19384])
    bsucc_var3 = bytes(code1[26616:26633])
    call_attempt_exit = bytes(code1[13979:14020])
    call_attempt_shut = bytes(code1[19384:19425])
    call_attempt_shut2 = bytes(code1[26633:26674])

    def jump_if_not(target_mem: int, cond: bytes) -> bytes:
        return b"\x07" + struct.pack("<I", target_mem) + cond

    def jump(target_mem: int) -> bytes:
        return b"\x06" + struct.pack("<I", target_mem)

    cave_open_mem = bc1 - 1

    # Build CAVE_EXIT_OPEN (Site A: 10412)
    jif_valid_mem = mem_size_of(jump_if_not(0, is_valid_var), names, imps, exps)
    jif_cast4_mem = mem_size_of(jump_if_not(0, bsucc_var4), names, imps, exps)
    fallback_open_mem = (
        cave_open_mem
        + mem_size_of(is_valid_opt, names, imps, exps)
        + jif_valid_mem
        + mem_size_of(cast_door4 + cast_ok4, names, imps, exps)
        + jif_cast4_mem
        + mem_size_of(call_attempt_exit + b"\x4d", names, imps, exps)
    )
    cave_open = (
        is_valid_opt
        + jump_if_not(fallback_open_mem, is_valid_var)
        + cast_door4
        + cast_ok4
        + jump_if_not(fallback_open_mem, bsucc_var4)
        + call_attempt_exit
        + b"\x4d"
        + orig_site_a
        + jump(10442)
    )

    # Build CAVE_EXIT_SHUT (Site B: 14524)
    cave_shut_mem = cave_open_mem + mem_size_of(cave_open, names, imps, exps)
    jif_cast5_mem = mem_size_of(jump_if_not(0, bsucc_var5), names, imps, exps)
    fallback_shut_mem = (
        cave_shut_mem
        + mem_size_of(is_valid_opt, names, imps, exps)
        + jif_valid_mem
        + mem_size_of(cast_door5 + cast_ok5, names, imps, exps)
        + jif_cast5_mem
        + mem_size_of(call_attempt_shut + b"\x4d", names, imps, exps)
    )
    cave_shut = (
        is_valid_opt
        + jump_if_not(fallback_shut_mem, is_valid_var)
        + cast_door5
        + cast_ok5
        + jump_if_not(fallback_shut_mem, bsucc_var5)
        + call_attempt_shut
        + b"\x4d"
        + orig_site_b
        + jump(14554)
    )

    # Build CAVE_EXIT_SHUT_2 (Site C: 20042 — ExitCarTimeline__DoorShut__EventFunc!)
    cave_shut2_mem = cave_shut_mem + mem_size_of(cave_shut, names, imps, exps)
    jif_cast3_mem = mem_size_of(jump_if_not(0, bsucc_var3), names, imps, exps)
    fallback_shut2_mem = (
        cave_shut2_mem
        + mem_size_of(is_valid_opt, names, imps, exps)
        + jif_valid_mem
        + mem_size_of(cast_door3 + cast_ok3, names, imps, exps)
        + jif_cast3_mem
        + mem_size_of(call_attempt_shut2 + b"\x4d", names, imps, exps)
    )
    cave_shut2 = (
        is_valid_opt
        + jump_if_not(fallback_shut2_mem, is_valid_var)
        + cast_door3
        + cast_ok3
        + jump_if_not(fallback_shut2_mem, bsucc_var3)
        + call_attempt_shut2
        + b"\x4d"
        + orig_site_c
        + jump(20072)
    )

    # Build CAVE_REMOTE_TICK (Export[44] ReceiveTick, orig EntryPoint 27820):
    # For remote (non-locally-controlled) players on EVERY frame natively:
    #   - If attached to an actor (seated in car): CapsuleComponent.SetCollisionEnabled(0 / NoCollision)
    #     and CharacterMovement.SetMovementMode(0, 0 / MOVE_None) so they never block/launch the simulating
    #     chassis or fall through the floor.
    #   - If detached (on foot / exiting car): CapsuleComponent.SetCollisionEnabled(1 / QueryOnly)
    #     so line traces, overlaps, and revive prompts work 100% while PhysX rigid-body collision with the
    #     simulating car is impossible (no exit-launch ever).
    # Local player (IsLocallyControlled == true) jumps straight to 27820 untouched.
    is_local_call = bytes.fromhex("1400010000008701000000000000010000001b6b0300000000000016")
    is_local_var = bytes.fromhex("0001000000870100000000000001000000")
    is_valid_attach = (
        b"\x14" + is_valid_var
        + b"\x68" + struct.pack("<i", -245)  # IsValid
        + b"\x1c" + struct.pack("<i", -150) + b"\x16"  # GetAttachParentActor()
        + b"\x16"
    )
    set_cap_nocoll = bytes.fromhex("190101000000e501000000000000baffffff1000000000000000000000001b3f05000000000000240016")
    set_cap_query = bytes.fromhex("190101000000e501000000000000baffffff1000000000000000000000001b3f05000000000000240116")
    set_mov_none = bytes.fromhex("190101000000fa01000000000000baffffff1200000000000000000000001b49050000000000002400240016")
    self_charmove = bytes.fromhex("0101000000fa01000000000000baffffff")
    # Context expr mem size: EX_VirtualFunction(1+12) + EX_True/False(1) + EX_EndFunctionParms(1) = 15 (0x0F)
    set_mov_tick_off = (
        b"\x19" + self_charmove + struct.pack("<I", 15) + b"\x00" * 8
        + b"\x1b" + struct.pack("<ii", fn_set_tick_name_idx, 0) + b"\x28\x16"
    )
    set_mov_tick_on = (
        b"\x19" + self_charmove + struct.pack("<I", 15) + b"\x00" * 8
        + b"\x1b" + struct.pack("<ii", fn_set_tick_name_idx, 0) + b"\x27\x16"
    )
    set_act_coll_off = b"\x1b" + struct.pack("<ii", fn_set_act_coll_name_idx, 0) + b"\x28\x16"
    set_act_coll_on = b"\x1b" + struct.pack("<ii", fn_set_act_coll_name_idx, 0) + b"\x27\x16"

    cave_remote_tick_mem = cave_shut2_mem + mem_size_of(cave_shut2, names, imps, exps)
    jif_local_mem = mem_size_of(jump_if_not(0, is_local_var), names, imps, exps)
    remote_branch_mem = (
        cave_remote_tick_mem
        + mem_size_of(is_local_call, names, imps, exps)
        + jif_local_mem
        + mem_size_of(jump(27820), names, imps, exps)
    )
    remote_detached_mem = (
        remote_branch_mem
        + mem_size_of(is_valid_attach, names, imps, exps)
        + jif_valid_mem
        + mem_size_of(set_cap_nocoll + set_mov_none + set_mov_tick_off + set_act_coll_off + jump(27820), names, imps, exps)
    )
    cave_remote_tick = (
        is_local_call
        + jump_if_not(remote_branch_mem, is_local_var)
        + jump(27820)
        + is_valid_attach
        + jump_if_not(remote_detached_mem, is_valid_var)
        + set_cap_nocoll
        + set_mov_none
        + set_mov_tick_off
        + set_act_coll_off
        + jump(27820)
        + set_mov_tick_on
        + set_act_coll_on
        + set_cap_query
        + jump(27820)
        + b"\x53"  # final EX_EndOfScript
    )

    # Patch Site A, Site B, Site C with EX_Jump + 25 * EX_Nothing (exact 30B disk & 30B mem)
    code1[13600:13630] = jump(cave_open_mem) + b"\x0b" * 25
    code1[18968:18998] = jump(cave_shut_mem) + b"\x0b" * 25
    code1[26258:26288] = jump(cave_shut2_mem) + b"\x0b" * 25

    new_code1 = bytes(code1[:-1]) + cave_open + cave_shut + cave_shut2 + cave_remote_tick
    new_bc1 = mem_size_of(new_code1, names, imps, exps)
    new_st1 = len(new_code1)
    new_blob1 = bytes(blob1[:q1]) + struct.pack("<ii", new_bc1, new_st1) + new_code1 + bytes(blob1[q1 + 8 + st1 :])
    splice_export_uexp(uasset, uexp, 0, new_blob1)

    # Redirect ReceiveTick (Export[44]) EntryPoint 27820 -> cave_remote_tick_mem in-place
    sz_rt, so_rt = struct.unpack_from("<qq", uasset, eoff + 43 * 104 + 28)
    uoff_rt = so_rt - tot_hdr
    blob_rt = bytearray(uexp[uoff_rt : uoff_rt + sz_rt])
    old_rt_call = b"\x46" + struct.pack("<i", 1) + b"\x1d" + struct.pack("<I", 27820) + b"\x16"
    new_rt_call = b"\x46" + struct.pack("<i", 1) + b"\x1d" + struct.pack("<I", cave_remote_tick_mem) + b"\x16"
    idx_rt = blob_rt.find(old_rt_call)
    assert idx_rt >= 0, "Could not find EntryPoint 27820 in ReceiveTick"
    blob_rt[idx_rt : idx_rt + len(old_rt_call)] = new_rt_call
    uexp[uoff_rt : uoff_rt + sz_rt] = blob_rt

    dst_uasset.parent.mkdir(parents=True, exist_ok=True)
    dst_uasset.write_bytes(bytes(uasset))
    dst_uasset.with_suffix(".uexp").write_bytes(bytes(uexp))
    print(
        f"Patched {dst_uasset.name}: open_cave@{cave_open_mem} (fb={fallback_open_mem}), "
        f"shut_cave@{cave_shut_mem} (fb={fallback_shut_mem}), remote_tick@{cave_remote_tick_mem}, "
        f"+{len(new_code1)-len(code1)}B disk / +{new_bc1-bc1}B mem"
    )


def verify_all(door_uasset: Path, car_uasset: Path, char_uasset: Path) -> None:
    # 1. Door
    door_patch.verify_with_kdis(door_uasset)

    # 2. Car
    res = subprocess.run(
        [sys.executable, "-I", str(ROOT / "tools/kdis/kdis.py"), str(car_uasset), "ExecuteUbergraph_BP_PlayerCarNew", "GetTempSeatSocketTransform"],
        capture_output=True, text=True, check=True,
    )
    errs = [ln for ln in res.stdout.splitlines() if "!!" in ln]
    assert not errs, f"BP_PlayerCarNew kdis errors: {errs}"
    lines = res.stdout.splitlines()
    print("=== BP_PlayerCarNew GetTempSeatSocketTransform ===")
    in_fn = False
    for ln in lines:
        if ln.startswith("== "):
            in_fn = "GetTempSeatSocketTransform" in ln
        if in_fn:
            print(" ", ln)
    print("=== BP_PlayerCarNew Cave Tail ===")
    for ln in lines:
        if ln.startswith("  50") or ln.startswith("  51"):
            print(" ", ln)

    # 3. Character
    res = subprocess.run(
        [sys.executable, "-I", str(ROOT / "tools/kdis/kdis.py"), str(char_uasset), "ExecuteUbergraph_PDP_MainCharacter"],
        capture_output=True, text=True, check=True,
    )
    errs = [ln for ln in res.stdout.splitlines() if "!!" in ln]
    assert not errs, f"PDP_MainCharacter kdis errors: {errs}"
    lines = res.stdout.splitlines()
    print("=== PDP_MainCharacter Patched Jump Sites & Caves ===")
    for ln in lines:
        if any(ln.startswith(p) for p in ("  10412:", "  14524:", "  328", "  329", "  330", "  331", "  332")):
            print(" ", ln)


MODEL_SPECS = {
    "SM_PlayerCar_Interior_01": (
        1125673, 37161, 2166253, 251730,
        "34041d1985805d1e79ca12cf728bced5058da26ef1d8049e86327cff4eba03cb",
    ),
    "SK_CarPart_Internal_Gobbler_Basic_01": (
        806053, 43643, 579463, 226590,
        "e71daa485e1e5daa437a94731d7c4a9e58783e78f5dbcfdf1378b9921fd4438a",
    ),
    "SK_CarPart_Internal_Gobbler_Screen_Basic_01": (
        323895, 17110, 221199, 102696,
        "45982ee034a2af540a01af7a4e1ccafdbc0353165b95d9b16ee3f6d3e252afb2",
    ),
}


def _mesh_islands(vertices, indices):
    parents = list(range(len(vertices)))

    def find(i):
        while i != parents[i]:
            parents[i] = parents[parents[i]]
            i = parents[i]
        return i

    welded = {}
    for i, p in enumerate(vertices):
        parents[i] = welded.setdefault(tuple(round(a, 3) for a in p), i)
    for a, b, c in struct.iter_unpack("<HHH", indices):
        parents[find(b)] = find(a)
        parents[find(c)] = find(a)
    groups = {}
    for i in range(len(vertices)):
        groups.setdefault(find(i), []).append(i)
    for ids in groups.values():
        yield ids, [(round(min(axis), 1), round(max(axis), 1)) for axis in zip(*(vertices[i] for i in ids))]


def _seat_xform(x, y, z, point):
    c, s = math.cos(-0.477058), math.sin(-0.477058)
    x, z = x - point * 8.8045, z - point * 12.6899
    return c * x - s * z + point * 19.7405, y, s * x + c * z + point * 16.7677


def _optic_xform(x, y, z, point):
    return (
        0.938562 * x + 0.306009 * y - 0.159560 * z - point * 4.776627,
        -0.301681 * x + 0.952029 * y + 0.051287 * z + point * 17.454679,
        0.167600 * x + 0.985855 * z - point * 41.469627,
    )


def stage_navigator_models(staged_root: Path) -> None:
    """Patch the 3 cabin/ARC/map meshes directly at their vanilla Content paths (no Lua needed)."""
    cabin.auxiliary_box(staged_root, MODEL_SRC_DIR)
    for name, (offset, count, start, size, digest) in MODEL_SPECS.items():
        (src_uexp,) = MODEL_SRC_DIR.rglob(name + ".uexp")
        data = bytearray(src_uexp.read_bytes())
        assert hashlib.sha256(data).hexdigest() == digest, f"Unknown mesh revision: {src_uexp}"
        pos = offset + 16
        end = pos + 12 * count
        vertices = list(struct.iter_unpack("<fff", data[pos:end]))
        removed = set()
        changed = 0
        for ids, (x, y, z) in _mesh_islands(vertices, data[start : start + size]):
            if "Interior" in name:
                # Four stock hoses pass over the armrest and along the
                # shifter. Collapse the complete islands in every index pass.
                if len(ids) in (737, 427, 420) and x[1] > 118 and -9 < y[0] < y[1] < 10:
                    for i in ids:
                        struct.pack_into("<fff", data, pos + i * 12, 0.0, 0.0, -20.0)
                    removed.update(ids)
                    continue
                if len(ids) not in (859, 374) or y[0] < 0 or not -10 < x[1] < 36:
                    continue
                xform = _seat_xform
            elif "Screen" in name:
                if x[1] >= 98:
                    removed.update(ids)
                continue
            elif z[0] > 32:
                xform = _optic_xform
            else:
                if not (z[0] >= -6.8 and z[1] < 32):
                    removed.update(ids)
                continue
            changed += len(ids)
            for i in ids:
                struct.pack_into("<fff", data, pos + i * 12, *xform(*vertices[i], 1))
                for j in (0, 4):
                    at = end + 26 + i * 8 + j
                    vec = xform(*struct.unpack_from("<bbb", data, at), 0)
                    struct.pack_into("<bbb", data, at, *(max(-127, min(127, round(a))) for a in vec))
        for at in range(start, start + size, 6):
            a, b, c = struct.unpack_from("<HHH", data, at)
            if a in removed:
                assert b in removed and c in removed
                struct.pack_into("<HH", data, at + 2, a, a)
        rel = src_uexp.relative_to(MODEL_SRC_DIR)
        dst_uexp = staged_root / rel
        dst_uexp.parent.mkdir(parents=True, exist_ok=True)
        header = bytearray(src_uexp.with_suffix(".uasset").read_bytes())
        if "Interior" in name:
            assert changed == 1233 and len(removed) == 2011
            cabin.install_hardware(header, data, splice_export_uexp, kdis.export_table_offset(header))
        else:
            # Only LOD0 contains the moved optic and shortened bracket.
            for lod in range(1, 4 if "Screen" in name else 3):
                at = 115 + lod*1668 + 49
                assert struct.unpack_from("<I",data,at)[0] == 1
                struct.pack_into("<f",data,at+4,0.0)
        dst_uexp.write_bytes(data)
        dst_uexp.with_suffix(".uasset").write_bytes(header)
        print(f"Patched model {name}: moved={changed}, removed={len(removed)}")


MENU_COOKED_DIR = ROOT / "tools/menu-pak/cooked"


def stage_menu_widgets(staged_root: Path) -> set[Path]:
    """Copy cooked native multiplayer menu widgets into the unified PacificTogether.pak."""
    staged: set[Path] = set()
    if not MENU_COOKED_DIR.is_dir():
        return staged
    for src in sorted(MENU_COOKED_DIR.rglob("*")):
        if src.is_file() and src.suffix in (".uasset", ".uexp"):
            rel = src.relative_to(MENU_COOKED_DIR)
            dst = staged_root / rel
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(src.read_bytes())
            staged.add(rel)
    print(f"Staged {len(staged)} native multiplayer menu asset file(s)")
    return staged


def ensure_stock_vehicle_assets() -> None:
    """Populate missing stock inputs from the local game installation."""
    import pak

    vehicle_assets = {
        rel.with_suffix(ext)
        for rel in (REL_DOOR, REL_CAR, REL_CHAR)
        for ext in (".uasset", ".uexp")
    }
    model_names = {*MODEL_SPECS, "SM_CarPart_Internal_DoctorGobbler_01"}
    model_files = {name + ext for name in model_names for ext in (".uasset", ".uexp")}
    if all((SRC_DIR / rel).is_file() for rel in vehicle_assets) and model_files <= {
        file.name for file in MODEL_SRC_DIR.rglob("*") if file.is_file()
    }:
        return

    archive = pak.Pak(str(building_door_patch.GAME_PAK0))
    try:
        for entry in archive.entries:
            if not entry.path.startswith("PenDriverPro/Content/"):
                continue
            rel = Path(entry.path.removeprefix("PenDriverPro/Content/"))
            if rel in vehicle_assets:
                dst = SRC_DIR / rel
            elif rel.name in model_files:
                dst = MODEL_SRC_DIR / rel
            else:
                continue
            if not dst.is_file():
                dst.parent.mkdir(parents=True, exist_ok=True)
                dst.write_bytes(archive.read(entry))
    finally:
        archive.f.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--build-only", action="store_true", help="Leave the installed pak untouched")
    args = parser.parse_args()

    dst_door = OUT_ROOT / REL_DOOR
    dst_car = OUT_ROOT / REL_CAR
    dst_char = OUT_ROOT / REL_CHAR
    dst_bldg_single = OUT_ROOT / building_door_patch.REL_DOOR_SINGLE
    dst_bldg_double = OUT_ROOT / building_door_patch.REL_DOOR_DOUBLE

    building_door_patch.ensure_stock_door_assets()
    ensure_stock_vehicle_assets()
    door_patch.patch_door_asset(SRC_DIR / REL_DOOR, dst_door)
    patch_player_car(SRC_DIR / REL_CAR, dst_car)
    patch_main_character(SRC_DIR / REL_CHAR, dst_char)
    building_door_patch.patch_door_single(
        building_door_patch.EXTRACTED_DOORS_DIR / building_door_patch.REL_DOOR_SINGLE,
        dst_bldg_single,
        splice_export_uexp,
    )
    building_door_patch.patch_door_double(
        building_door_patch.EXTRACTED_DOORS_DIR / building_door_patch.REL_DOOR_DOUBLE,
        dst_bldg_double,
        splice_export_uexp,
    )
    stage_navigator_models(OUT_ROOT)
    cabin.animations(OUT_ROOT, door_patch.MODS_DIR.parent)
    menu_files = stage_menu_widgets(OUT_ROOT)
    import shutil
    players = ROOT / "tools/model/cooked"
    for ext in (".uasset", ".uexp"):
        rel = Path("PacificTogether/Players") / ("M_Rogue"+ext)
        (OUT_ROOT / rel).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(players / rel, OUT_ROOT / rel)
        menu_files.add(rel)
    for variant in ("Host", "Guest"):
        for suffix in ("", "_Skeleton"):
            for ext in (".uasset", ".uexp"):
                rel = Path("PacificTogether/Players") / f"SK_Rogue{variant}{suffix}{ext}"
                (OUT_ROOT / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(players / rel, OUT_ROOT / rel)
                menu_files.add(rel)

    vfx_cooked = ROOT / "tools/pak-patch/cooked"
    for name in ("MI_extractor2Core_3P", "MI_extractor2CoreLighting_3P", "NS_Extractor2_core_3P"):
        for ext in (".uasset", ".uexp"):
            rel = Path("PacificTogether/VFX") / (name + ext)
            (OUT_ROOT / rel).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(vfx_cooked / rel, OUT_ROOT / rel)
            menu_files.add(rel)

    verify_all(dst_door, dst_car, dst_char)
    building_door_patch.verify_doors(dst_bldg_single, dst_bldg_double)
    # Do not silently include unrelated files from another local test.
    expected = {
        p.with_suffix(ext)
        for p in (REL_DOOR, REL_CAR, REL_CHAR, building_door_patch.REL_DOOR_SINGLE, building_door_patch.REL_DOOR_DOUBLE)
        for ext in (".uasset", ".uexp")
    }
    for model in (*MODEL_SPECS, "SM_CarPart_Internal_DoctorGobbler_01"):
        src, = MODEL_SRC_DIR.rglob(model + ".uexp")
        expected.update(src.relative_to(MODEL_SRC_DIR).with_suffix(ext) for ext in (".uasset", ".uexp"))
    expected.update(cabin.animation_paths())
    expected.update(menu_files)
    actual = {p.relative_to(OUT_ROOT) for p in OUT_ROOT.rglob("*") if p.is_file()}
    if expected != actual:
        raise ValueError(f"Unexpected or missing staged files: {expected ^ actual}")
    door_patch.pack_and_deploy(OUT_ROOT, PAK_OUT, deploy=not args.build_only)


if __name__ == "__main__":
    main()
