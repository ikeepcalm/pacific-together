"""Native UE 4.27 Blueprint bytecode patches for building doors (DoorSync v3).

Patches 2 Blueprints into PacificTogether.pak:
  1. BP_Door_Single.uasset/.uexp (inherited by BP_Door_Double and all subclasses):
     - CalcPlayerDotProduct: adds a directional override sentinel on self.MinRandomAngle
         (-1001.0 -> returns -1.0 -> native State 1 / +MaxDoorAngleYPos;
          -1002.0 -> returns +1.0 -> native State 2 / -MaxDoorAngleYNeg;
          otherwise runs the exact stock player dot-product).
       Both single doors and BOTH leaves of double doors therefore open smoothly in the
       exact remote player's swing direction with native AnimTimeline/Timeline_0 & Wwise SFX.
     - ExecuteUbergraph_BP_Door_Single (ForceUnlockDoor): calls
       self.BP_LockedComponent.SetLockStrength(0) before jumping to unlock state 0 so
       SE_Locked_C is always removed (eliminating the stuck yellow padlock HUD icon).
     - Set Door from State: when setting CurrentState == 0 (closed & unlocked), restores
       Highlight.ExtraData.ActionText to native localized text:'binding_car_opendoor'.
  2. BP_Door_Double.uasset/.uexp:
     - ExecuteUbergraph_BP_Door_Double (UnlockOtherDoor): immediately restores unlocked
       HighlightVisuals, HighlightCollision, Highlight_OtherDoor.HighlightVisuals,
       Highlight_OtherDoor.SetActive(true, false), and Highlight_OtherDoor.ExtraData.ActionText
       = text:'binding_car_opendoor' (even when SkipOpenOnUnlock is true or unlocked silently).
     - SetOtherDoorFromState: when setting State 0/3 (closed), actually rotates OtherDoor
       to (0, 0, self.currentRotOtherDoor) instead of only assigning the float variable.

Every patched function is verified via kdis.D (zero parse errors + exact in-memory sizes).
"""
from pathlib import Path
import struct
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/kdis"))
sys.path.insert(0, str(ROOT / "tools/pak-patch"))
sys.path.insert(0, str(ROOT / "tools/pak"))

import kdis
import uinfo
import patch_door_solo as door_patch

REL_DOOR_SINGLE = Path("Gameplay/Props/Doors/BP_Door_Single.uasset")
REL_DOOR_DOUBLE = Path("Gameplay/Props/Doors/BP_Door_Double.uasset")
EXTRACTED_DOORS_DIR = ROOT / "local/extracted_doors/PenDriverPro/Content"
GAME_PAK0 = Path(r"D:\SteamLibrary\steamapps\common\Pacific Drive\PenDriverPro\Content\Paks\pakchunk0-WindowsNoEditor.pak")


def ensure_stock_door_assets() -> None:
    """Ensure clean stock BP_Door_Single and BP_Door_Double .uasset/.uexp exist in local/extracted_doors."""
    needed = [
        EXTRACTED_DOORS_DIR / rel.with_suffix(ext)
        for rel in (REL_DOOR_SINGLE, REL_DOOR_DOUBLE)
        for ext in (".uasset", ".uexp")
    ]
    if all(p.is_file() for p in needed):
        return
    import pak
    if not GAME_PAK0.is_file():
        raise FileNotFoundError(f"Stock game pak not found: {GAME_PAK0}")
    p = pak.Pak(str(GAME_PAK0))
    targets = {
        f"PenDriverPro/Content/{rel.with_suffix(ext).as_posix()}": EXTRACTED_DOORS_DIR / rel.with_suffix(ext)
        for rel in (REL_DOOR_SINGLE, REL_DOOR_DOUBLE)
        for ext in (".uasset", ".uexp")
    }
    for e in p.entries:
        dst = targets.get(e.path)
        if dst is not None:
            dst.parent.mkdir(parents=True, exist_ok=True)
            dst.write_bytes(p.read(e))
    missing = [str(dst) for dst in targets.values() if not dst.is_file()]
    if missing:
        raise FileNotFoundError(f"Failed to extract stock door assets: {missing}")


def _mem_size(code: bytes, names, imps, exps) -> int:
    d = kdis.D(code, names, imps, exps)
    while d.p < len(code):
        d.expr()
    assert d.p == len(code), f"Leftover bytes: {d.p} != {len(code)}"
    return d.p + d.adj


def _find_tail(blob: bytes) -> tuple[int, int, int]:
    for q in range(len(blob) - 8, -1, -1):
        bc, st = struct.unpack_from("<ii", blob, q)
        end = q + 8 + st
        if 0 < st and 0 < bc < 4 * st and st < 4 * bc and len(blob) - end == 12 and blob[end - 1] == 0x53:
            return q, bc, st
    raise ValueError("Could not locate UFunction ScriptBytecodeSize/ScriptStorageSize tail")


def _disasm_items(code: bytes, names, imps, exps) -> list[tuple[int, int, int, int, str]]:
    """Return list of (disk_start, disk_end, mem_start, mem_end, text) for every top-level statement."""
    items = []
    d = kdis.D(code, names, imps, exps)
    while d.p < len(code):
        p0, a0 = d.p, d.adj
        s = d.expr()
        items.append((p0, d.p, p0 + a0, d.p + d.adj, s))
    assert d.p == len(code)
    return items


def _export_blob(uasset: bytearray, uexp: bytearray, k: int) -> tuple[bytearray, int, int, int, bytes]:
    pos = door_patch.parse_summary_offsets(uasset)
    tot_hdr = struct.unpack_from("<i", uasset, pos["tot_hdr"])[0]
    eoff = struct.unpack_from("<i", uasset, pos["eoff"])[0]
    sz, so = struct.unpack_from("<qq", uasset, eoff + k * 104 + 28)
    blob = bytearray(uexp[so - tot_hdr : so - tot_hdr + sz])
    q, bc, st = _find_tail(blob)
    code = bytes(blob[q + 8 : q + 8 + st])
    assert code[-1] == 0x53
    return blob, q, bc, st, code


def _replace_code(uasset: bytearray, uexp: bytearray, k: int, blob: bytearray, q: int, st_old: int,
                  new_code: bytes, names, imps, exps, splice_fn) -> int:
    new_bc = _mem_size(new_code, names, imps, exps)
    new_blob = bytearray(blob[:q]) + struct.pack("<ii", new_bc, len(new_code)) + new_code + blob[q + 8 + st_old :]
    splice_fn(uasset, uexp, k, bytes(new_blob))
    return new_bc


def patch_door_single(src_uasset: Path, dst_uasset: Path, splice_fn) -> None:
    names, imps, exps = uinfo.parse(str(src_uasset))
    uasset = bytearray(src_uasset.read_bytes())
    uexp = bytearray(src_uasset.with_suffix(".uexp").read_bytes())

    exp_by_name = {on: k for k, (_, _, _, on, _) in enumerate(exps)}
    k_uber = exp_by_name["ExecuteUbergraph_BP_Door_Single"]
    k_set = exp_by_name["Set Door from State"]
    k_rand = exp_by_name["RandomizeDoorState"]
    k_dot = exp_by_name["CalcPlayerDotProduct"]

    # Locate EqualEqual_FloatFloat import index
    imp_eq_ff = None
    for idx, (_, _, _, on) in enumerate(imps):
        if on == "EqualEqual_FloatFloat":
            imp_eq_ff = -(idx + 1)
            break
    assert imp_eq_ff is not None, "EqualEqual_FloatFloat import not found in BP_Door_Single"

    # Extract exact 17-byte EX_InstanceVariable for self.MinRandomAngle from RandomizeDoorState
    _, _, _, _, code_rand = _export_blob(uasset, uexp, k_rand)
    min_rand_prop = None
    name_idx_min_rand = names.index("MinRandomAngle")
    needle = b"\x01\x01\x00\x00\x00" + struct.pack("<i", name_idx_min_rand) + b"\x00\x00\x00\x00"
    at = code_rand.find(needle)
    assert at != -1, "MinRandomAngle EX_InstanceVariable not found in RandomizeDoorState"
    min_rand_prop = code_rand[at : at + 17]

    # --- 1. Patch CalcPlayerDotProduct: directional override via self.MinRandomAngle (-1001 -> -1.0, -1002 -> +1.0) ---
    blob_dot, q_dot, bc_dot, st_dot, code_dot = _export_blob(uasset, uexp, k_dot)
    assert _mem_size(code_dot, names, imps, exps) == bc_dot
    items_dot = _disasm_items(code_dot, names, imps, exps)

    def make_eq_call(val: float) -> bytes:
        return b"\x68" + struct.pack("<i", imp_eq_ff) + min_rand_prop + b"\x1e" + struct.pack("<f", val) + b"\x16"

    ret_neg1 = b"\x04\x1e" + struct.pack("<f", -1.0)  # return -1.0 -> State 1 (+MaxDoorAngleYPos)
    ret_pos1 = b"\x04\x1e" + struct.pack("<f", 1.0)   # return +1.0 -> State 2 (-MaxDoorAngleYNeg)

    # Compute exact in-memory sizes for branch targets
    eq1 = make_eq_call(-1001.0)
    eq2 = make_eq_call(-1002.0)
    branch1_dummy = b"\x07\x00\x00\x00\x00" + eq1 + ret_neg1
    check2_mem = _mem_size(branch1_dummy, names, imps, exps)
    branch2_dummy = b"\x07\x00\x00\x00\x00" + eq2 + ret_pos1
    prologue_mem = check2_mem + _mem_size(branch2_dummy, names, imps, exps)

    prologue = (
        b"\x07" + struct.pack("<I", check2_mem) + eq1 + ret_neg1
        + b"\x07" + struct.pack("<I", prologue_mem) + eq2 + ret_pos1
    )
    assert _mem_size(prologue, names, imps, exps) == prologue_mem

    # Shift every internal jump in CalcPlayerDotProduct by +prologue_mem
    patched_dot_body = bytearray(code_dot)
    shifted = 0
    for p0, p1, m0, m1, text in items_dot:
        op = patched_dot_body[p0]
        if op in (0x06, 0x07):
            old_tgt = struct.unpack_from("<I", patched_dot_body, p0 + 1)[0]
            struct.pack_into("<I", patched_dot_body, p0 + 1, old_tgt + prologue_mem)
            shifted += 1
    assert shifted == 2, f"Expected 2 jumps in CalcPlayerDotProduct, got {shifted}"
    new_code_dot = prologue + bytes(patched_dot_body)
    new_bc_dot = _replace_code(uasset, uexp, k_dot, blob_dot, q_dot, st_dot, new_code_dot, names, imps, exps, splice_fn)

    # --- 2. Patch Set Door from State: set ActionText = binding_car_opendoor when CurrentState == 0 ---
    blob_set, q_set, bc_set, st_set, code_set = _export_blob(uasset, uexp, k_set)
    assert _mem_size(code_set, names, imps, exps) == bc_set
    items_set = _disasm_items(code_set, names, imps, exps)

    # Grab NotEqual_ByteByte(self.CurrentState, 0) expression bytes from mem 27
    neq0_stmt = [it for it in items_set if it[2] == 27 and "NotEqual_ByteByte(self.CurrentState, 0)" in it[4]]
    assert len(neq0_stmt) == 1
    neq0_raw = code_set[neq0_stmt[0][0] : neq0_stmt[0][1]]
    idx_68 = neq0_raw.index(0x68)
    neq0_expr = neq0_raw[idx_68:]  # 68 <imp> <self.CurrentState> 24 00 16

    # Grab Cast<ItemInfoHighlightData_C> and ActionText assignment from mem 758 & 845
    cast_stmt = [it for it in items_set if it[2] == 758 and "Cast<ItemInfoHighlightData_C>" in it[4]]
    act_stmt = [it for it in items_set if it[2] == 845 and "binding_car_closedoor" in it[4]]
    assert len(cast_stmt) == 1 and len(act_stmt) == 1
    cast_bytes = code_set[cast_stmt[0][0] : cast_stmt[0][1]]
    act_close_bytes = code_set[act_stmt[0][0] : act_stmt[0][1]]
    assert b"binding_car_closedoor\x00" in act_close_bytes
    act_open_bytes = act_close_bytes.replace(b"binding_car_closedoor\x00", b"binding_car_opendoor\x00", 1)

    ret_stmt = [it for it in items_set if it[4] == "return nothing"]
    assert len(ret_stmt) == 1
    ret_mem = ret_stmt[0][2]  # 1123

    # Patch jumps to ret_mem from the CurrentState==0/3 branch (mem 593 and 654)
    cave_set_mem = bc_set - 1
    # Cave layout:
    #   cave_set_mem: EX_JumpIfNot(set_open_mem, NotEqual_ByteByte(self.CurrentState, 0))
    #                 EX_Jump(ret_mem)
    #   set_open_mem: cast_bytes + act_open_bytes + EX_Jump(ret_mem)
    prefix_dummy = b"\x07\x00\x00\x00\x00" + neq0_expr + b"\x06" + struct.pack("<I", ret_mem)
    set_open_mem = cave_set_mem + _mem_size(prefix_dummy, names, imps, exps)
    cave_set = (
        b"\x07" + struct.pack("<I", set_open_mem) + neq0_expr
        + b"\x06" + struct.pack("<I", ret_mem)
        + cast_bytes + act_open_bytes
        + b"\x06" + struct.pack("<I", ret_mem)
    )

    patched_set = bytearray(code_set[:-1])  # drop trailing 0x53
    patched_j = 0
    for p0, p1, m0, m1, text in items_set:
        if m0 in (593, 654) and patched_set[p0] == 0x06:
            assert struct.unpack_from("<I", patched_set, p0 + 1)[0] == ret_mem
            struct.pack_into("<I", patched_set, p0 + 1, cave_set_mem)
            patched_j += 1
    assert patched_j == 2
    new_code_set = bytes(patched_set) + cave_set + b"\x53"
    new_bc_set = _replace_code(uasset, uexp, k_set, blob_set, q_set, st_set, new_code_set, names, imps, exps, splice_fn)

    # --- 3. Patch ExecuteUbergraph_BP_Door_Single: ForceUnlockDoor calls BP_LockedComponent.SetLockStrength(0) ---
    blob_ub, q_ub, bc_ub, st_ub, code_ub = _export_blob(uasset, uexp, k_uber)
    assert _mem_size(code_ub, names, imps, exps) == bc_ub
    items_ub = _disasm_items(code_ub, names, imps, exps)

    lock0_stmt = [it for it in items_ub if "BP_LockedComponent.SetLockStrength(0)" in it[4]]
    assert len(lock0_stmt) == 1
    lock0_bytes = code_ub[lock0_stmt[0][0] : lock0_stmt[0][1]]

    fu_jump = [it for it in items_ub if it[2] == 5381 and it[4] == "jump 708"]
    assert len(fu_jump) == 1
    fu_p0 = fu_jump[0][0]

    cave_ub_mem = bc_ub - 1
    patched_ub = bytearray(code_ub[:-1])
    assert patched_ub[fu_p0] == 0x06 and struct.unpack_from("<I", patched_ub, fu_p0 + 1)[0] == 708
    struct.pack_into("<I", patched_ub, fu_p0 + 1, cave_ub_mem)
    cave_ub = lock0_bytes + b"\x06" + struct.pack("<I", 708)
    new_code_ub = bytes(patched_ub) + cave_ub + b"\x53"
    new_bc_ub = _replace_code(uasset, uexp, k_uber, blob_ub, q_ub, st_ub, new_code_ub, names, imps, exps, splice_fn)

    dst_uasset.parent.mkdir(parents=True, exist_ok=True)
    dst_uasset.write_bytes(uasset)
    dst_uasset.with_suffix(".uexp").write_bytes(uexp)
    print(
        f"Patched BP_Door_Single.uasset: CalcPlayerDotProduct bc={bc_dot}->{new_bc_dot}, "
        f"SetDoorFromState bc={bc_set}->{new_bc_set}, Ubergraph(ForceUnlockDoor->SetLockStrength(0)) bc={bc_ub}->{new_bc_ub}"
    )


def patch_door_double(src_uasset: Path, dst_uasset: Path, splice_fn) -> None:
    names, imps, exps = uinfo.parse(str(src_uasset))
    uasset = bytearray(src_uasset.read_bytes())
    uexp = bytearray(src_uasset.with_suffix(".uexp").read_bytes())

    exp_by_name = {on: k for k, (_, _, _, on, _) in enumerate(exps)}
    k_uber = exp_by_name["ExecuteUbergraph_BP_Door_Double"]
    k_set = exp_by_name["SetOtherDoorFromState"]

    # --- 1. Patch SetOtherDoorFromState: rotate OtherDoor to (0, 0, self.currentRotOtherDoor) on State 0/3 ---
    blob_set, q_set, bc_set, st_set, code_set = _export_blob(uasset, uexp, k_set)
    assert _mem_size(code_set, names, imps, exps) == bc_set
    items_set = _disasm_items(code_set, names, imps, exps)

    cur_rot_stmt = [it for it in items_set if it[2] == 212 and "self.currentRotOtherDoor = 180.0" in it[4]]
    j_closed = [it for it in items_set if it[2] == 235 and it[4] == "jump 497"]
    mrot_stmt = [it for it in items_set if it[2] == 240 and "MakeRotator(0.0, 0.0, self.MaxDoorAngleYPosOther)" in it[4]]
    srot_stmt = [it for it in items_set if it[2] == 287 and "self.OtherDoor.K2_SetRelativeRotation" in it[4]]
    assert len(cur_rot_stmt) == 1 and len(j_closed) == 1 and len(mrot_stmt) == 1 and len(srot_stmt) == 1

    # Extract 17-byte EX_InstanceVariable for self.currentRotOtherDoor and self.MaxDoorAngleYPosOther
    ni_cur = names.index("currentRotOtherDoor")
    ni_pos = names.index("MaxDoorAngleYPosOther")
    cur_raw = code_set[cur_rot_stmt[0][0] : cur_rot_stmt[0][1]]
    mrot_raw = code_set[mrot_stmt[0][0] : mrot_stmt[0][1]]
    srot_raw = code_set[srot_stmt[0][0] : srot_stmt[0][1]]

    needle_cur = b"\x01\x01\x00\x00\x00" + struct.pack("<i", ni_cur) + b"\x00\x00\x00\x00"
    needle_pos = b"\x01\x01\x00\x00\x00" + struct.pack("<i", ni_pos) + b"\x00\x00\x00\x00"
    at_cur = cur_raw.find(needle_cur)
    at_pos = mrot_raw.find(needle_pos)
    assert at_cur != -1 and at_pos != -1
    prop_cur = cur_raw[at_cur : at_cur + 17]
    prop_pos = mrot_raw[at_pos : at_pos + 17]
    mrot_closed = mrot_raw.replace(prop_pos, prop_cur, 1)

    cave_set_mem = bc_set - 1
    patched_set = bytearray(code_set[:-1])
    jp0 = j_closed[0][0]
    assert patched_set[jp0] == 0x06 and struct.unpack_from("<I", patched_set, jp0 + 1)[0] == 497
    struct.pack_into("<I", patched_set, jp0 + 1, cave_set_mem)
    cave_set = mrot_closed + srot_raw + b"\x06" + struct.pack("<I", 497)
    new_code_set = bytes(patched_set) + cave_set + b"\x53"
    new_bc_set = _replace_code(uasset, uexp, k_set, blob_set, q_set, st_set, new_code_set, names, imps, exps, splice_fn)

    # --- 2. Patch ExecuteUbergraph_BP_Door_Double: UnlockOtherDoor immediately restores highlights + ActionText ---
    blob_ub, q_ub, bc_ub, st_ub, code_ub = _export_blob(uasset, uexp, k_uber)
    assert _mem_size(code_ub, names, imps, exps) == bc_ub
    items_ub = _disasm_items(code_ub, names, imps, exps)

    # Verbatim highlight restoration block at mem 3405..3590
    hl_stmts = [it for it in items_ub if 3405 <= it[2] < 3590]
    assert len(hl_stmts) == 4
    hl_bytes = code_ub[hl_stmts[0][0] : hl_stmts[-1][1]]

    # Verbatim Highlight_OtherDoor ActionText = 'binding_car_opendoor' block at mem 2243..2456
    act_stmts = [it for it in items_ub if 2243 <= it[2] < 2456]
    assert len(act_stmts) == 3 and "binding_car_opendoor" in act_stmts[-1][4]
    act_bytes = code_ub[act_stmts[0][0] : act_stmts[-1][1]]

    # UnlockOtherDoor jump 2813 at mem 3010
    j_ul = [it for it in items_ub if it[2] == 3010 and it[4] == "jump 2813"]
    assert len(j_ul) == 1
    up0 = j_ul[0][0]

    cave_ub_mem = bc_ub - 1
    patched_ub = bytearray(code_ub[:-1])
    assert patched_ub[up0] == 0x06 and struct.unpack_from("<I", patched_ub, up0 + 1)[0] == 2813
    struct.pack_into("<I", patched_ub, up0 + 1, cave_ub_mem)
    cave_ub = hl_bytes + act_bytes + b"\x06" + struct.pack("<I", 2813)
    new_code_ub = bytes(patched_ub) + cave_ub + b"\x53"
    new_bc_ub = _replace_code(uasset, uexp, k_uber, blob_ub, q_ub, st_ub, new_code_ub, names, imps, exps, splice_fn)

    dst_uasset.parent.mkdir(parents=True, exist_ok=True)
    dst_uasset.write_bytes(uasset)
    dst_uasset.with_suffix(".uexp").write_bytes(uexp)
    print(
        f"Patched BP_Door_Double.uasset: SetOtherDoorFromState bc={bc_set}->{new_bc_set}, "
        f"Ubergraph(UnlockOtherDoor->Highlights+ActionText) bc={bc_ub}->{new_bc_ub}"
    )


def verify_doors(dst_single: Path, dst_double: Path) -> None:
    """Verify both patched door assets parse with zero kdis errors and expected bytecode."""
    for p, expected_markers in (
        (
            dst_single,
            [
                "EqualEqual_FloatFloat(self.MinRandomAngle, -1001.0)",
                "EqualEqual_FloatFloat(self.MinRandomAngle, -1002.0)",
                "BP_LockedComponent.SetLockStrength(0)",
                "binding_car_opendoor",
            ],
        ),
        (
            dst_double,
            [
                "MakeRotator(0.0, 0.0, self.currentRotOtherDoor)",
                "Highlight Visuals Unlocked",
                "Highlight_OtherDoor.SetActive(true, false)",
                "binding_car_opendoor",
            ],
        ),
    ):
        names, imps, exps = uinfo.parse(str(p))
        uasset = bytearray(p.read_bytes())
        uexp = bytearray(p.with_suffix(".uexp").read_bytes())
        all_text = []
        for k, (ci, si, oi, on, sz) in enumerate(exps):
            if uinfo.ref(ci, imps, exps) != "Function":
                continue
            blob, q, bc, st, code = _export_blob(uasset, uexp, k)
            assert _mem_size(code, names, imps, exps) == bc, f"{p.name}:{on} mem size mismatch"
            for _, _, _, _, s in _disasm_items(code, names, imps, exps):
                all_text.append(s)
        joined = "\n".join(all_text)
        for m in expected_markers:
            assert m in joined, f"Missing expected marker in {p.name}: {m}"
        print(f"kdis verified {p.name}: all functions parsed cleanly + all markers present")
