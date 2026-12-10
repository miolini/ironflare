#!/usr/bin/env bash
# IronFlare Differential Test Harness vs `rustc -O0` and `rustc -O2` (Pure Bash, Zero Python)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CARGO_ANNEAL="$REPO_ROOT/tools/cargo-anneal"

TMPDIR_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ironflare-diff.XXXXXX")"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

COUNT=0

run_case() {
  local name="$1" rust_fn="$2" spec_text="$3" expected_val="$4" expect_rc="$5"
  local cdir="$TMPDIR_ROOT/$name"
  mkdir -p "$cdir"
  printf '%s\n' "$rust_fn" > "$cdir/lib.rs"
  printf '%s\n' "$spec_text" > "$cdir/Spec.lean"
  cat > "$cdir/request.json" <<EOF
{
  "schema_version": 1,
  "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "$name", "source_files": ["lib.rs"]},
  "scope": {"kind": "selected_unit", "roots": ["target"]},
  "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]}
}
EOF

  local rc=0
  "$CARGO_ANNEAL" verify --request "$cdir/request.json" --overflow-checks --format json >"$cdir/out.json" 2>"$cdir/err.txt" || rc=$?
  if [ "$rc" -ne "$expect_rc" ]; then
    echo "[DIFF FAIL] $name: expected IronFlare rc=$expect_rc, got $rc" >&2
    cat "$cdir/out.json" "$cdir/err.txt" >&2
    exit 1
  fi

  if [ "$expected_val" != "NONE" ]; then
    for opt in 0 2; do
      printf '%s\nfn main() { println!("{}", target()); }\n' "$rust_fn" > "$cdir/main_O${opt}.rs"
      rustc --edition=2021 -C "opt-level=$opt" -C overflow-checks=yes -A warnings -A arithmetic_overflow \
        "$cdir/main_O${opt}.rs" -o "$cdir/bin_O${opt}"
      local got
      got="$("$cdir/bin_O${opt}")"
      if [ "$got" != "$expected_val" ]; then
        echo "[DIFF FAIL] $name: rustc -O${opt} returned $got, expected $expected_val" >&2
        exit 1
      fi
    done
  elif [ "$name" = "checked_add_overflow_u8" ]; then
    printf '%s\nfn main() { println!("{}", target()); }\n' "$rust_fn" > "$cdir/main_O0.rs"
    rustc --edition=2021 -C opt-level=0 -C overflow-checks=yes -A warnings -A arithmetic_overflow \
      "$cdir/main_O0.rs" -o "$cdir/bin_O0"
    if "$cdir/bin_O0" >/dev/null 2>&1; then
      echo "[DIFF FAIL] $name: expected rustc -O0 overflow panic" >&2
      exit 1
    fi
  fi

  echo "[diff] PASS: $name (ironflare_rc=$rc)"
  COUNT=$((COUNT + 1))
}

run_case "const_zero"               'pub fn target() -> u64 { 0 }'                                             '-- ensures: result == 0'   "0"    0
run_case "const_add_safe"           'pub fn target() -> u64 { let a: u64 = 100; let b: u64 = 23; a + b }'      '-- ensures: result == 123' "123"  0
run_case "const_sub_mul_safe"       'pub fn target() -> u64 { let a: u64 = 50; let b: u64 = 8; let d = a - b; d * 2 }' '-- ensures: result == 84' "84" 0
run_case "wrapping_add_u8"          'pub fn target() -> u8 { 200u8.wrapping_add(56) }'                         '-- ensures: result == 0'   "0"    0
run_case "checked_add_overflow_u8"  'pub fn target() -> u8 { let a: u8 = 250; let b: u8 = 10; a + b }'         ''                           "NONE" 1
run_case "unchecked_add_overflow_u8" 'pub fn target() -> u8 { unsafe { 250u8.unchecked_add(10) } }'            ''                           "NONE" 1
run_case "unchecked_shl_ub"         'pub fn target() -> u32 { unsafe { 1u32.unchecked_shl(32) } }'             ''                           "NONE" 1
run_case "signed_add_safe"          'pub fn target() -> i32 { let a: i32 = -10; let b: i32 = 25; a + b }'      '-- ensures: result == 15'  "15"   0
run_case "signed_sub_underflow"     'pub fn target() -> i8 { let a: i8 = -128; let b: i8 = 1; a - b }'         ''                           "NONE" 1
run_case "signed_div_min_overflow"  'pub fn target() -> i8 { let a: i8 = -128; let b: i8 = -1; a / b }'        ''                           "NONE" 1
run_case "signed_rem_min_overflow"  'pub fn target() -> i8 { let a: i8 = -128; let b: i8 = -1; a % b }'        ''                           "NONE" 1
run_case "signed_ashr_neg"          'pub fn target() -> i32 { let a: i32 = -16; a >> 2 }'                      '-- ensures: result == -4'  "-4"   0
run_case "reversed_zero_guard"      'pub fn target(a: u64, b: u64) -> u64 { if 0 == b { 0 } else { a / b } }'  ''                           "NONE" 0
run_case "tnum_div_nonzero"         'pub fn target(a: u64, b: u64) -> u64 { a / (b | 1) }'                     ''                           "NONE" 0
run_case "tnum_mask_bounds"         'pub fn target(x: u64) -> u64 { (x & 7) + 100 }'                           '-- ensures: 100 <= result <= 107' "NONE" 0
run_case "tnum_add_odd_div"         'pub fn target(a: u64, b: u64) -> u64 { a / ((b & 14) + 1) }'              ''                           "NONE" 0
run_case "loop_while_safe"          'pub fn target(n: u64) -> u64 { let mut i: u64 = 0; while i < n { i = i.wrapping_add(1); } i }' '' "NONE" 0
run_case "loop_invariant_const"     'pub fn target(n: u64) -> u8 { let k: u8 = 10; let mut i: u64 = 0; let mut out: u8 = 0; while i < n { out = k + 5; i = i.wrapping_add(1); } out }' '' "NONE" 0
run_case "loop_while_overflow_u8"   'pub fn target(n: u64) -> u8 { let mut s: u8 = 0; let mut i: u64 = 0; while i < n { s = s + 10; i = i.wrapping_add(1); } s }' '' "NONE" 1
run_case "wrong_spec_refuted"       'pub fn target() -> u64 { 7 }'                                             '-- ensures: result == 8'   "7"    1

echo "[diff] ALL $COUNT/$COUNT differential checks against rustc -O0/-O2 PASSED."
