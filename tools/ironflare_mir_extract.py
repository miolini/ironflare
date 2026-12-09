#!/usr/bin/env python3
"""IronFlare Mechanical rustc MIR Capture & IFMR v1 Encoder.

Invokes `rustc --emit=mir` (failing closed on any compiler error), extracts
per-function Rust MIR into IronFlare's compact flat binary IFMR v1 format,
and invokes the native compiled pure LLVM IR + MLIR verifier (`ironflare-core`).
"""

from __future__ import annotations

import os
import re
import struct
import subprocess
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Dict, List, Optional, Tuple

IFMR_MAGIC = 0x524D4649  # "IFMR"
IFMR_SCHEMA = 1

# MIR instruction opcodes matching trusted/ir/mir_validate.ll & engine/solver/bv_interval.ll
MIR_CONST = 1
MIR_COPY = 2
MIR_ADD = 3
MIR_SUB = 4
MIR_MUL = 5
MIR_DIV = 6
MIR_REM = 7
MIR_UNCHECKED_ADD = 8
MIR_UNCHECKED_SUB = 9
MIR_UNCHECKED_MUL = 10
MIR_UNCHECKED_DIV_EXACT = 11
MIR_UNCHECKED_SHL = 12
MIR_UNCHECKED_SHR = 13
MIR_WRAPPING_ADD = 14
MIR_WRAPPING_SUB = 15
MIR_WRAPPING_MUL = 16
MIR_SLICE_INDEX = 17
MIR_PTR_DEREF = 18
MIR_ASSUME_LT = 19
MIR_ASSUME_NE_ZERO = 20
MIR_RET = 21

# Precondition kinds
PRE_RANGE_U = 1
PRE_NE_ZERO = 2
PRE_DIVISIBLE = 3
PRE_LT_LOCAL = 4
PRE_NON_NULL_ALIGNED = 5


@dataclass
class MirInst:
    op: int
    dst: int = 0
    lhs: int = 0
    rhs: int = 0
    bits: int = 64
    flags: int = 0
    imm: int = 0


@dataclass
class MirPrecond:
    kind: int
    local_a: int = 0
    local_b: int = 0
    val_lo: int = 0
    val_hi: int = 0


@dataclass
class CapturedFunction:
    name: str
    profile: int = 1
    num_locals: int = 1
    param_names: Dict[str, int] = field(default_factory=dict)
    local_bits: Dict[int, int] = field(default_factory=lambda: {0: 64})
    local_signed: Dict[int, bool] = field(default_factory=dict)
    insts: List[MirInst] = field(default_factory=list)
    preconds: List[MirPrecond] = field(default_factory=list)
    local_calls: List[Tuple[int, str, int, List[int]]] = field(default_factory=list)  # (inst_pos, callee, dst, arg_locals)
    spec_kind: int = 0
    spec_lo: int = 0
    spec_hi: int = 0
    unsupported_reason: Optional[str] = None
    has_unsafe: bool = False


def type_to_info(ty: str) -> Tuple[int, int, bool]:
    """Return (bitwidth, required_profile, is_signed) for a Rust MIR type string."""
    t = ty.strip()
    if t.startswith("(") and "," in t:
        t = t[1:].split(",", 1)[0].strip()
    if any(tok in t for tok in ("&[", "&mut [", "*const", "*mut", "[u", "[i")):
        return 64, 2, False
    if t == "i8":
        return 8, 1, True
    if t in ("u8", "bool"):
        return 8, 1, False
    if t == "i16":
        return 16, 1, True
    if t == "u16":
        return 16, 1, False
    if t == "i32":
        return 32, 1, True
    if t == "u32":
        return 32, 1, False
    if t in ("i64", "isize"):
        return 64, 1, True
    return 64, 1, False


def type_to_bits(ty: str) -> Tuple[int, int]:
    b, p, _ = type_to_info(ty)
    return b, p


def parse_const_int(expr: str) -> Optional[int]:
    m = re.search(r"const\s+(-?\d+)(?:_[ui](?:8|16|32|64|128|size))?", expr)
    if m:
        val = int(m.group(1))
        return val & 0xFFFFFFFFFFFFFFFF
    m2 = re.search(r"const\s+(true|false)", expr)
    if m2:
        return 1 if m2.group(1) == "true" else 0
    return None


def parse_local_id(expr: str) -> Optional[int]:
    m = re.search(r"_(\d+)", expr)
    return int(m.group(1)) if m else None


def capture_rustc_mir(
    crate_root: Path,
    crate_name: str,
    overflow_checks: bool = True,
    panic_mode: str = "unwind",
    extra_rustc_args: Optional[List[str]] = None,
) -> Tuple[Optional[str], Optional[str]]:
    """Run `rustc --emit=mir` and return (mir_text, error_message). Fails closed on error."""
    with tempfile.TemporaryDirectory(prefix="ironflare-mir-") as td:
        mir_path = Path(td) / f"{crate_name}.mir"
        cmd = [
            "rustc",
            "--edition=2021",
            "--crate-type=lib",
            f"--crate-name={crate_name}",
            "--emit=mir",
            f"-C",
            f"overflow-checks={'yes' if overflow_checks else 'no'}",
            "-C",
            f"panic={panic_mode}",
            "-A",
            "warnings",
            "-o",
            str(mir_path),
            str(crate_root),
        ]
        if extra_rustc_args:
            cmd.extend(extra_rustc_args)
        proc = subprocess.run(cmd, capture_output=True, text=True)
        if proc.returncode != 0:
            return None, f"rustc compilation failed:\n{proc.stderr.strip()}"
        if not mir_path.exists():
            return None, "rustc succeeded but did not emit MIR file"
        return mir_path.read_text(encoding="utf-8"), None


def parse_mir_functions(mir_text: str) -> Dict[str, CapturedFunction]:
    """Mechanically parse `rustc --emit=mir` function bodies into CapturedFunction objects."""
    funcs: Dict[str, CapturedFunction] = {}
    # Split top-level `fn <name>(...) -> ... { ... }` blocks
    fn_header = re.compile(r"^fn\s+([a-zA-Z0-9_:<>\[\]&,\s]+?)\(([^)]*)\)(?:\s*->\s*([^{]+))?\s*\{", re.M)
    matches = list(fn_header.finditer(mir_text))
    for idx, m in enumerate(matches):
        raw_name = m.group(1).strip()
        params_str = m.group(2).strip()
        ret_ty = (m.group(3) or "()").strip()
        body_start = m.end()
        body_end = matches[idx + 1].start() if idx + 1 < len(matches) else len(mir_text)
        body = mir_text[body_start:body_end]

        cf = CapturedFunction(name=raw_name)
        ret_bits, ret_prof, ret_sig = type_to_info(ret_ty)
        cf.local_bits[0] = ret_bits
        cf.local_signed[0] = ret_sig
        cf.profile = max(cf.profile, ret_prof)

        # Parse parameters (_1, _2, ...)
        max_local = 0
        if params_str:
            for p in params_str.split(","):
                pm = re.match(r"\s*_(\d+)\s*:\s*(.+)", p.strip())
                if pm:
                    lid = int(pm.group(1))
                    bits, prof, sig = type_to_info(pm.group(2))
                    cf.local_bits[lid] = bits
                    cf.local_signed[lid] = sig
                    cf.profile = max(cf.profile, prof)
                    max_local = max(max_local, lid)

        # Parse local declarations and debug var names
        for dm in re.finditer(r"debug\s+([a-zA-Z_][a-zA-Z0-9_]*)\s*=>\s*_(\d+);", body):
            cf.param_names[dm.group(1)] = int(dm.group(2))

        for lm in re.finditer(r"let\s+(?:mut\s+)?_(\d+)\s*:\s*([^;]+);", body):
            lid = int(lm.group(1))
            bits, prof, sig = type_to_info(lm.group(2))
            cf.local_bits[lid] = bits
            cf.local_signed[lid] = sig
            cf.profile = max(cf.profile, prof)
            max_local = max(max_local, lid)

        if "asm!" in body or "inline_asm" in body:
            cf.unsupported_reason = "inline assembly is outside the Rust Abstract Machine"
            cf.has_unsafe = True

        # Track comparison definitions & slice-length aliases for SwitchInt branch refinement
        cmp_defs: Dict[int, Tuple[str, int, Optional[int], Optional[int]]] = {}
        slice_len_alias: Dict[int, int] = {}
        bb_guards: Dict[str, List[MirInst]] = {}
        cur_bb: Optional[str] = None

        # Parse statements and terminators in order
        const_temp_idx = max_local + 1
        for line in body.splitlines():
            s = line.strip()
            if not s or s.startswith("//") or s.startswith("let ") or s.startswith("debug ") or s.startswith("Storage"):
                continue

            # Track basic block headers (`bb0: {`, `bb1: {`, ...)
            bb_m = re.match(r"^(bb\d+)(?:\s*\([^)]*\))?\s*:\s*\{", s)
            if bb_m:
                cur_bb = bb_m.group(1)
                if cur_bb in bb_guards:
                    cf.insts.extend(bb_guards[cur_bb])
                continue

            # Path-sensitive SwitchInt branch refinement:
            # `switchInt(move _3) -> [0: bb2, otherwise: bb1];`
            sw_m = re.match(
                r"switchInt\((?:move|copy)\s+_(\d+)\)\s*->\s*\[0:\s*(bb\d+),\s*otherwise:\s*(bb\d+)\]",
                s,
            )
            if sw_m:
                cond_id, false_bb, true_bb = int(sw_m.group(1)), sw_m.group(2), sw_m.group(3)
                if cond_id in cmp_defs:
                    cop, clhs, crhs_loc, crhs_const = cmp_defs[cond_id]
                    if cop == "Eq" and crhs_const == 0:
                        bb_guards.setdefault(false_bb, []).append(
                            MirInst(MIR_ASSUME_NE_ZERO, dst=0, lhs=clhs, rhs=0, bits=64)
                        )
                    elif cop == "Ne" and crhs_const == 0:
                        bb_guards.setdefault(true_bb, []).append(
                            MirInst(MIR_ASSUME_NE_ZERO, dst=0, lhs=clhs, rhs=0, bits=64)
                        )
                    elif cop == "Lt" and crhs_loc is not None:
                        target_rhs = slice_len_alias.get(crhs_loc, crhs_loc)
                        bb_guards.setdefault(true_bb, []).append(
                            MirInst(MIR_ASSUME_LT, dst=0, lhs=clhs, rhs=target_rhs, bits=64)
                        )
                continue

            # Detect unsafe operations
            if any(k in s for k in ("unchecked_", "(*_", "as *const", "as *mut")):
                cf.has_unsafe = True

            # Function calls to core::num / slice unchecked/wrapping intrinsics
            call_m = re.match(
                r"_(\d+)\s*=\s*(.+?)\(([^)]*)\)\s*->\s*\[",
                s,
            )
            if call_m:
                dst = int(call_m.group(1))
                callee = call_m.group(2)
                args_raw = [a.strip() for a in call_m.group(3).split(",") if a.strip()]
                bits = cf.local_bits.get(dst, 64)

                def resolve_arg(arg_s: str) -> int:
                    nonlocal const_temp_idx
                    lid = parse_local_id(arg_s)
                    if lid is not None:
                        return lid
                    cval = parse_const_int(arg_s)
                    if cval is not None:
                        tid = const_temp_idx
                        const_temp_idx += 1
                        cf.local_bits[tid] = bits
                        cf.insts.append(MirInst(MIR_CONST, dst=tid, bits=bits, imm=cval))
                        return tid
                    return 0

                if "slice" in callee and callee.endswith("::len") and len(args_raw) >= 1:
                    sl_id = parse_local_id(args_raw[0])
                    if sl_id is not None:
                        slice_len_alias[dst] = sl_id
                    continue
                if "unchecked_div_exact" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_UNCHECKED_DIV_EXACT, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "unchecked_add" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_UNCHECKED_ADD, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "unchecked_sub" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_UNCHECKED_SUB, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "unchecked_mul" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_UNCHECKED_MUL, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "unchecked_shl" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_UNCHECKED_SHL, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "unchecked_shr" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_UNCHECKED_SHR, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "wrapping_add" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_WRAPPING_ADD, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "wrapping_sub" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_WRAPPING_SUB, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "wrapping_mul" in callee and len(args_raw) >= 2:
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_WRAPPING_MUL, dst=dst, lhs=a0, rhs=a1, bits=bits))
                    continue
                if "slice" in callee and "get_unchecked" in callee and len(args_raw) >= 2:
                    cf.profile = 2
                    a0, a1 = resolve_arg(args_raw[0]), resolve_arg(args_raw[1])
                    cf.insts.append(MirInst(MIR_SLICE_INDEX, dst=dst, lhs=a1, rhs=a0, bits=64, imm=8))
                    continue

                # Record local crate function call for cycle-safe inter-procedural inlining
                if "::" not in callee or callee.startswith("crate::"):
                    arg_locs = [resolve_arg(a) for a in args_raw]
                    cf.local_calls.append((len(cf.insts), callee.split("::")[-1], dst, arg_locs))
                    continue

            # Assignment: `_dst = ...;`
            asgn = re.match(r"_(\d+)\s*=\s*(.+);", s)
            if not asgn:
                continue
            dst = int(asgn.group(1))
            rhs_expr = asgn.group(2).strip()
            bits = cf.local_bits.get(dst, 64)
            max_local = max(max_local, dst)

            # Checked tuple extraction: `_dst = move (_X.0: u64)` or `move (_X.0)`
            tup_m = re.match(r"(?:move|copy)\s*\(_(\d+)\.0(?:\s*:[^)]+)?\)", rhs_expr)
            if tup_m:
                src = int(tup_m.group(1))
                cf.insts.append(MirInst(MIR_COPY, dst=dst, lhs=src, bits=bits))
                continue

            # Raw pointer dereference: `_dst = copy (*_X)`
            deref_m = re.match(r"(?:move|copy)\s*\(\*_(\d+)\)", rhs_expr)
            if deref_m:
                cf.profile = 2
                ptr_l = int(deref_m.group(1))
                cf.insts.append(MirInst(MIR_PTR_DEREF, dst=dst, lhs=ptr_l, rhs=0, bits=64, imm=bits // 8))
                continue

            # Slice indexing: `_dst = copy (*_slice)[_idx]`
            idx_m = re.match(r"(?:move|copy)\s*\(\*_(\d+)\)\[_(\d+)\]", rhs_expr)
            if idx_m:
                cf.profile = 2
                sl_l, ix_l = int(idx_m.group(1)), int(idx_m.group(2))
                cf.insts.append(MirInst(MIR_SLICE_INDEX, dst=dst, lhs=ix_l, rhs=sl_l, bits=64, imm=bits // 8))
                continue

            # PtrMetadata / Len of slice: `_dst = PtrMetadata(copy _slice)` or `Len((*_slice))`
            len_m = re.match(r"(?:PtrMetadata|Len)\((?:(?:move|copy)\s+)?(?:\(\*)?_(\d+)\)?\)", rhs_expr)
            if len_m:
                slice_len_alias[dst] = int(len_m.group(1))
                continue

            # Binary ops: `Add(copy _1, const 1_u64)` or `AddWithOverflow(...)`
            bin_m = re.match(
                r"(AddWithOverflow|SubWithOverflow|MulWithOverflow|Add|Sub|Mul|Div|Rem|Shl|Shr|Lt|Ne|Eq)\(([^,]+),\s*([^)]+)\)",
                rhs_expr,
            )
            if bin_m:
                bop, a_str, b_str = bin_m.group(1), bin_m.group(2).strip(), bin_m.group(3).strip()
                if bop in ("Eq", "Ne", "Lt"):
                    la_raw = parse_local_id(a_str)
                    lb_raw = parse_local_id(b_str)
                    ca_raw = parse_const_int(a_str)
                    cb_raw = parse_const_int(b_str)
                    if la_raw is not None:
                        cmp_defs[dst] = (bop, la_raw, lb_raw, cb_raw)
                    elif lb_raw is not None and bop in ("Eq", "Ne") and ca_raw is not None:
                        cmp_defs[dst] = (bop, lb_raw, None, ca_raw)
                    continue

                def resolve_op(op_s: str) -> int:
                    nonlocal const_temp_idx
                    lid = parse_local_id(op_s)
                    if lid is not None:
                        return lid
                    cval = parse_const_int(op_s)
                    if cval is not None:
                        tid = const_temp_idx
                        const_temp_idx += 1
                        cf.local_bits[tid] = bits
                        cf.insts.append(MirInst(MIR_CONST, dst=tid, bits=bits, imm=cval))
                        return tid
                    return 0

                la = resolve_op(a_str)
                lb = resolve_op(b_str)
                op_map = {
                    "Add": MIR_ADD,
                    "AddWithOverflow": MIR_ADD,
                    "Sub": MIR_SUB,
                    "SubWithOverflow": MIR_SUB,
                    "Mul": MIR_MUL,
                    "MulWithOverflow": MIR_MUL,
                    "Div": MIR_DIV,
                    "Rem": MIR_REM,
                    "Shl": MIR_UNCHECKED_SHL,
                    "Shr": MIR_UNCHECKED_SHR,
                }
                if bop in op_map:
                    sflag = 1 if (cf.local_signed.get(dst, False) or cf.local_signed.get(la, False)) else 0
                    cf.insts.append(MirInst(op_map[bop], dst=dst, lhs=la, rhs=lb, bits=bits, flags=sflag))
                continue

            # Simple constant assignment: `_dst = const 0_u64`
            if rhs_expr.startswith("const "):
                cval = parse_const_int(rhs_expr)
                if cval is not None:
                    cf.insts.append(MirInst(MIR_CONST, dst=dst, bits=bits, imm=cval))
                    continue

            # Simple copy/move: `_dst = copy _src`
            cp_m = re.match(r"(?:copy|move)\s+_(\d+)$", rhs_expr)
            if cp_m:
                cf.insts.append(MirInst(MIR_COPY, dst=dst, lhs=int(cp_m.group(1)), bits=bits))
                continue

        cf.insts.append(MirInst(MIR_RET, dst=0, lhs=0, rhs=0, bits=ret_bits))
        cf.num_locals = max(max_local + 1, const_temp_idx, 1)
        funcs[raw_name] = cf

    _inline_local_calls(funcs)
    return funcs


def _inline_local_calls(funcs: Dict[str, CapturedFunction], max_depth: int = 8) -> None:
    """Cycle-safe inter-procedural MIR call inlining within the same crate."""
    def resolve_fn(name: str, stack: set[str], depth: int) -> None:
        cf = funcs.get(name)
        if cf is None or not cf.local_calls:
            return
        if depth > max_depth:
            cf.unsupported_reason = "call depth exceeded maximum bound"
            return
        new_insts: List[MirInst] = []
        call_map: Dict[int, List[Tuple[str, int, List[int]]]] = {}
        for pos, cname, dst, args in cf.local_calls:
            call_map.setdefault(pos, []).append((cname, dst, args))

        for idx, inst in enumerate(cf.insts):
            if idx in call_map:
                for cname, dst, args in call_map[idx]:
                    if cname in stack or cname == name:
                        cf.unsupported_reason = f"recursive call cycle `{cname}` is unsupported"
                        return
                    callee = funcs.get(cname)
                    if callee is None:
                        cf.unsupported_reason = f"unresolved external/FFI call `{cname}` is unsupported"
                        return
                    resolve_fn(cname, stack | {name}, depth + 1)
                    if callee.unsupported_reason:
                        cf.unsupported_reason = callee.unsupported_reason
                        return
                    cf.profile = max(cf.profile, callee.profile)
                    off = cf.num_locals
                    cf.num_locals += callee.num_locals
                    # Copy caller args -> callee parameter locals (_1.._k)
                    for ai, al in enumerate(args, start=1):
                        abits = callee.local_bits.get(ai, 64)
                        new_insts.append(MirInst(MIR_COPY, dst=off + ai, lhs=al, bits=abits))
                    # Splice remapped callee instructions (excluding MIR_RET)
                    for ci in callee.insts:
                        if ci.op == MIR_RET:
                            continue
                        new_insts.append(MirInst(
                            op=ci.op,
                            dst=off + ci.dst,
                            lhs=off + ci.lhs,
                            rhs=off + ci.rhs,
                            bits=ci.bits,
                            flags=ci.flags,
                            imm=ci.imm,
                        ))
                    # Copy callee return (_0) -> caller dst
                    new_insts.append(MirInst(MIR_COPY, dst=dst, lhs=off, bits=callee.local_bits.get(0, 64)))
            new_insts.append(inst)
        cf.insts = new_insts
        cf.local_calls = []

    for fname in list(funcs.keys()):
        resolve_fn(fname, set(), 0)


def apply_specs_from_text(cf: CapturedFunction, spec_texts: List[str], rust_source: str) -> None:
    """Extract Anneal Spec.lean / inline Rust contract clauses for `cf`."""
    combined = "\n".join(spec_texts) + "\n" + rust_source

    # 1. Preconditions: `@requires <var> != 0`, `<var> != 0`, `<a > % <b> == 0`, `<lo> <= <var> <= <hi>`, `<a> < <b>`
    for m in re.finditer(r"([a-zA-Z_][a-zA-Z0-9_]*)\s*(?:!=|≠)\s*0", combined):
        v = m.group(1)
        if v in cf.param_names:
            cf.preconds.append(MirPrecond(PRE_NE_ZERO, local_a=cf.param_names[v]))

    for m in re.finditer(r"([a-zA-Z_][a-zA-Z0-9_]*)\s*%\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*={1,2}\s*0", combined):
        va, vb = m.group(1), m.group(2)
        if va in cf.param_names and vb in cf.param_names:
            cf.preconds.append(MirPrecond(PRE_DIVISIBLE, local_a=cf.param_names[va], local_b=cf.param_names[vb]))

    for m in re.finditer(r"(\d+)\s*<=\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*<=\s*(\d+)", combined):
        lo, v, hi = int(m.group(1)), m.group(2), int(m.group(3))
        if v in cf.param_names:
            cf.preconds.append(MirPrecond(PRE_RANGE_U, local_a=cf.param_names[v], val_lo=lo, val_hi=hi))

    for m in re.finditer(r"([a-zA-Z_][a-zA-Z0-9_]*)\s*<\s*([a-zA-Z_][a-zA-Z0-9_]*)", combined):
        va, vb = m.group(1), m.group(2)
        if va in cf.param_names and vb in cf.param_names:
            cf.preconds.append(MirPrecond(PRE_LT_LOCAL, local_a=cf.param_names[va], local_b=cf.param_names[vb]))

    # 2. Postcondition: `result == K` / `result = -5` / `ret == K` / `ensures: result == K`
    post_eq = re.search(r"(?:result|ret|_0)\s*={1,2}\s*(-?\d+)", combined)
    if post_eq:
        cf.spec_kind = 1
        cf.spec_lo = int(post_eq.group(1)) & 0xFFFFFFFFFFFFFFFF
        cf.spec_hi = cf.spec_lo
        return

    post_rng = re.search(r"(-?\d+)\s*<=\s*(?:result|ret|_0)\s*<=\s*(-?\d+)", combined)
    if post_rng:
        cf.spec_kind = 2
        cf.spec_lo = int(post_rng.group(1)) & 0xFFFFFFFFFFFFFFFF
        cf.spec_hi = int(post_rng.group(2)) & 0xFFFFFFFFFFFFFFFF


def encode_ifmr(cf: CapturedFunction, overflow_checks: bool = True, profile_override: Optional[int] = None) -> bytes:
    """Encode a CapturedFunction into IronFlare's compact flat IFMR v1 binary format."""
    prof = profile_override if profile_override is not None else cf.profile
    hdr = struct.pack(
        "<8I",
        IFMR_MAGIC,
        IFMR_SCHEMA,
        prof,
        cf.num_locals,
        len(cf.insts),
        1 if overflow_checks else 0,
        cf.spec_kind,
        len(cf.preconds),
    )
    spec = struct.pack("<3Q", cf.spec_lo, cf.spec_hi, cf.local_bits.get(0, 64))
    pre_bytes = b"".join(
        struct.pack("<4I2Q", p.kind, p.local_a, p.local_b, 0, p.val_lo, p.val_hi)
        for p in cf.preconds
    )
    inst_bytes = b"".join(
        struct.pack("<6IQ", i.op, i.dst, i.lhs, i.rhs, i.bits, i.flags, i.imm & 0xFFFFFFFFFFFFFFFF)
        for i in cf.insts
    )
    return hdr + spec + pre_bytes + inst_bytes


def run_ironflare_core(
    ifmr_bytes: bytes,
    core_bin: Path,
    cert_out: Optional[Path] = None,
    replay_bin: Optional[Path] = None,
) -> Tuple[int, int, int, str]:
    """Execute the compiled pure LLVM IR + MLIR `ironflare-core` binary on an IFMR buffer.

    If `replay_bin` is supplied, exports the `.ifcert` proof certificate and independently
    replays it out-of-process through the Ring-0-only `ironflare-replay` kernel, failing
    closed if the replayed receipt digest does not match byte-for-byte.
    """
    with tempfile.NamedTemporaryFile(prefix="ironflare-", suffix=".ifmr", delete=False) as tf:
        tf.write(ifmr_bytes)
        tmp_path = Path(tf.name)
    tmp_cert: Optional[Path] = None
    if replay_bin and cert_out is None:
        with tempfile.NamedTemporaryFile(prefix="ironflare-", suffix=".ifcert", delete=False) as cf:
            tmp_cert = Path(cf.name)
        effective_cert = tmp_cert
    else:
        effective_cert = cert_out

    try:
        cmd = [str(core_bin), str(tmp_path)]
        if effective_cert is not None:
            cmd.append(str(effective_cert))
        proc = subprocess.run(cmd, capture_output=True, text=True)
        out = proc.stdout.strip()
        m = re.search(r"STATUS=(\d+)\s+STEPS=(\d+)\s+NODES=(\d+)\s+RECEIPT=([0-9a-f]{64})", out)
        if not m:
            return proc.returncode if proc.returncode != 0 else 5, 0, 0, "0" * 64
        st, steps, nodes, rcpt = int(m.group(1)), int(m.group(2)), int(m.group(3)), m.group(4)
        if st == 0 and replay_bin is not None and effective_cert is not None:
            rproc = subprocess.run([str(replay_bin), str(effective_cert)], capture_output=True, text=True)
            rm = re.search(r"REPLAY=OK\s+RECEIPT=([0-9a-f]{64})", rproc.stdout.strip())
            if rproc.returncode != 0 or not rm or rm.group(1) != rcpt:
                return 3, steps, nodes, "0" * 64
        return st, steps, nodes, rcpt
    finally:
        for p in (tmp_path, tmp_cert):
            if p is not None:
                try:
                    p.unlink()
                except OSError:
                    pass
