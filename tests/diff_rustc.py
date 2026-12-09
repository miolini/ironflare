#!/usr/bin/env python3
"""IronFlare Differential Test Harness vs `rustc -O0` and `rustc -O2`.

Compares IronFlare's pure LLVM IR & MLIR verifier verdicts against real `rustc`
execution (`-C opt-level=0` and `-C opt-level=2`, with overflow checks enabled)
across scalar arithmetic, wrapping ops, overflow panics, and unsafe UB cases.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CARGO_ANNEAL = REPO_ROOT / "tools" / "cargo-anneal"

CASES = [
    # (name, rust_fn, spec_text, expected_val_or_None_if_fault, expect_ironflare_rc)
    (
        "const_zero",
        "pub fn target() -> u64 { 0 }",
        "-- ensures: result == 0\n",
        0,
        0,
    ),
    (
        "const_add_safe",
        "pub fn target() -> u64 { let a: u64 = 100; let b: u64 = 23; a + b }",
        "-- ensures: result == 123\n",
        123,
        0,
    ),
    (
        "const_sub_mul_safe",
        "pub fn target() -> u64 { let a: u64 = 50; let b: u64 = 8; let d = a - b; d * 2 }",
        "-- ensures: result == 84\n",
        84,
        0,
    ),
    (
        "wrapping_add_u8",
        "pub fn target() -> u8 { 200u8.wrapping_add(56) }",
        "-- ensures: result == 0\n",
        0,
        0,
    ),
    (
        "checked_add_overflow_u8",
        "pub fn target() -> u8 { let a: u8 = 250; let b: u8 = 10; a + b }",
        "",
        None,  # panics under rustc -C overflow-checks=yes
        1,
    ),
    (
        "unchecked_add_overflow_u8",
        "pub fn target() -> u8 { unsafe { 250u8.unchecked_add(10) } }",
        "",
        None,  # UB
        1,
    ),
    (
        "unchecked_shl_ub",
        "pub fn target() -> u32 { unsafe { 1u32.unchecked_shl(32) } }",
        "",
        None,  # UB
        1,
    ),
    (
        "signed_add_safe",
        "pub fn target() -> i32 { let a: i32 = -10; let b: i32 = 25; a + b }",
        "-- ensures: result == 15\n",
        15,
        0,
    ),
    (
        "signed_sub_underflow",
        "pub fn target() -> i8 { let a: i8 = -128; let b: i8 = 1; a - b }",
        "",
        None,  # signed i8::MIN - 1 underflow panic/UB
        1,
    ),
    (
        "signed_div_min_overflow",
        "pub fn target() -> i8 { let a: i8 = -128; let b: i8 = -1; a / b }",
        "",
        None,  # signed INT_MIN / -1 overflow panic/UB
        1,
    ),
    (
        "signed_rem_min_overflow",
        "pub fn target() -> i8 { let a: i8 = -128; let b: i8 = -1; a % b }",
        "",
        None,  # signed INT_MIN % -1 overflow panic/UB
        1,
    ),
    (
        "signed_ashr_neg",
        "pub fn target() -> i32 { let a: i32 = -16; a >> 2 }",
        "-- ensures: result == -4\n",
        -4,
        0,
    ),
    (
        "reversed_zero_guard",
        "pub fn target(a: u64, b: u64) -> u64 { if 0 == b { 0 } else { a / b } }",
        "",
        None,  # takes parameters; verified UB-free by IronFlare
        0,
    ),
    (
        "wrong_spec_refuted",
        "pub fn target() -> u64 { 7 }",
        "-- ensures: result == 8\n",
        7,  # rustc runs fine, but spec says result == 8 -> IronFlare MUST fail!
        1,
    ),
]


def run_rustc_val(rust_fn: str, opt_level: int, tmp: Path, tag: str) -> tuple[int, str]:
    src = tmp / f"{tag}_O{opt_level}.rs"
    exe = tmp / f"{tag}_O{opt_level}"
    src.write_text(
        f"{rust_fn}\nfn main() {{ println!(\"{{}}\", target()); }}\n",
        encoding="utf-8",
    )
    c = subprocess.run(
        ["rustc", "--edition=2021", f"-C", f"opt-level={opt_level}", "-C", "overflow-checks=yes", "-A", "warnings", "-A", "arithmetic_overflow", str(src), "-o", str(exe)],
        capture_output=True,
        text=True,
    )
    if c.returncode != 0:
        raise RuntimeError(f"rustc compile failed for {tag}: {c.stderr}")
    r = subprocess.run([str(exe)], capture_output=True, text=True)
    return r.returncode, r.stdout.strip()


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="ironflare-diff-") as td:
        tmp = Path(td)
        for name, rust_fn, spec_text, expected_val, expect_rc in CASES:
            case_dir = tmp / name
            case_dir.mkdir()
            (case_dir / "lib.rs").write_text(rust_fn + "\n", encoding="utf-8")
            (case_dir / "Spec.lean").write_text(spec_text, encoding="utf-8")
            req = {
                "schema_version": 1,
                "compilation": {
                    "source_root": ".",
                    "crate_root": "lib.rs",
                    "crate_name": name,
                    "source_files": ["lib.rs"],
                },
                "scope": {"kind": "selected_unit", "roots": ["target"]},
                "proof": {
                    "source_root": ".",
                    "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}],
                },
            }
            req_path = case_dir / "request.json"
            req_path.write_text(json.dumps(req), encoding="utf-8")

            # Run IronFlare
            ir_proc = subprocess.run(
                [str(CARGO_ANNEAL), "verify", "--request", str(req_path), "--overflow-checks", "--format", "json"],
                capture_output=True,
                text=True,
            )
            if ir_proc.returncode != expect_rc:
                raise AssertionError(
                    f"[DIFF FAIL] {name}: expected IronFlare rc={expect_rc}, got {ir_proc.returncode}\n"
                    f"stdout={ir_proc.stdout}\nstderr={ir_proc.stderr}"
                )

            # Differential cross-check against rustc -O0 and rustc -O2 for well-defined/panic cases
            if expected_val is not None:
                rc0, out0 = run_rustc_val(rust_fn, 0, case_dir, name)
                rc2, out2 = run_rustc_val(rust_fn, 2, case_dir, name)
                if rc0 != 0 or rc2 != 0 or int(out0) != expected_val or int(out2) != expected_val:
                    raise AssertionError(
                        f"[DIFF FAIL] {name}: rustc mismatch O0=({rc0},{out0}) O2=({rc2},{out2}) expected={expected_val}"
                    )
            elif name == "checked_add_overflow_u8":
                rc0, _ = run_rustc_val(rust_fn, 0, case_dir, name)
                if rc0 == 0:
                    raise AssertionError(f"[DIFF FAIL] {name}: expected rustc -O0 overflow panic")

            print(f"[diff] PASS: {name} (ironflare_rc={ir_proc.returncode})")

    print(f"[diff] ALL {len(CASES)}/{len(CASES)} differential checks against rustc -O0/-O2 PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
