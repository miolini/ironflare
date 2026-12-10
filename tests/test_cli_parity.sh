#!/usr/bin/env bash
# End-to-End Drop-In `google/anneal` CLI Parity, Soundness & Security Test Suite (Pure Bash)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CARGO_ANNEAL="$REPO_ROOT/tools/cargo-anneal"
ANNEAL_AUDIT="$REPO_ROOT/tools/anneal-audit"
CORE_BIN="$REPO_ROOT/build/bin/ironflare-core"
REPLAY_BIN="$REPO_ROOT/build/bin/ironflare-replay"

TMPDIR_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ironflare-parity.XXXXXX")"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

expect_rc() {
  local want="$1" label="$2"; shift 2
  local rc=0
  "$@" >"$TMPDIR_ROOT/last.out" 2>"$TMPDIR_ROOT/last.err" || rc=$?
  if [ "$rc" -ne "$want" ]; then
    echo "[FAIL] $label: expected rc=$want, got rc=$rc" >&2
    cat "$TMPDIR_ROOT/last.out" "$TMPDIR_ROOT/last.err" >&2
    exit 1
  fi
}

# 1. `init --standalone` + `verify --request` (Anneal's flagship scalar fixture)
SCALAR="$TMPDIR_ROOT/scalar"
expect_rc 0 "init --standalone" "$CARGO_ANNEAL" init --standalone --proof-dir "$SCALAR"

RCPT1="$TMPDIR_ROOT/rcpt1.json"
expect_rc 0 "verify scalar json" "$CARGO_ANNEAL" verify --request "$SCALAR/request.json" --receipt-out "$RCPT1" --format json
[ "$(jq -r '.schema_version' "$RCPT1")" = "3" ]
[ "$(jq -r '.verdict' "$RCPT1")" = "selected_unit_verified" ]
[ "$(jq -r '.engine' "$RCPT1")" = "ironflare-llvm-mlir" ]
[ "$(jq -r '.proof_receipt_sha256 | length' "$RCPT1")" = "64" ]

# 2. Determinism check via `cargo anneal verify` + `inspect --diff`
RCPT2="$TMPDIR_ROOT/rcpt2.json"
expect_rc 0 "cargo anneal verify" "$CARGO_ANNEAL" anneal verify --request "$SCALAR/request.json" --receipt-out "$RCPT2"
expect_rc 0 "inspect --diff determinism" "$CARGO_ANNEAL" inspect "$RCPT1" --full-digests --diff "$RCPT2"

# 3. Mutate `zero()` to return 1 -> MUST fail with exit code 1
printf 'pub fn zero() -> u64 { 1 }\n' > "$SCALAR/lib.rs"
expect_rc 1 "buggy zero() must fail" "$CARGO_ANNEAL" verify --request "$SCALAR/request.json"

# 4. Unsafe Rust `unchecked_add` & division vs `unchecked_shl(64)` UB
UDIV="$TMPDIR_ROOT/unsafe_div"
mkdir -p "$UDIV"
cat > "$UDIV/lib.rs" <<'EOF'
pub unsafe fn safe_div_add(num: usize, den: usize) -> usize {
    let q = num / den;
    unsafe { q.unchecked_add(1) }
}
pub fn bad_shift_ub() -> usize {
    unsafe { 1usize.unchecked_shl(64) }
}
EOF
printf -- '-- requires: 0 <= num <= 1000\n-- requires: 1 <= den <= 100\n' > "$UDIV/Spec.lean"
cat > "$UDIV/req_safe.json" <<'EOF'
{
  "schema_version": 1,
  "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "udiv", "source_files": ["lib.rs"]},
  "scope": {"kind": "selected_unit", "roots": ["safe_div_add"]},
  "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]}
}
EOF
expect_rc 0 "safe_div_add verifies" "$CARGO_ANNEAL" verify --request "$UDIV/req_safe.json"

jq '.scope.roots = ["bad_shift_ub"]' "$UDIV/req_safe.json" > "$UDIV/req_bad.json"
expect_rc 1 "bad_shift_ub fails UB" "$CARGO_ANNEAL" verify --request "$UDIV/req_bad.json"

# 5. Cargo `--manifest-path` + artifacts marker + fail-closed `.cargo/config.toml`
PKG="$TMPDIR_ROOT/my_crate"
mkdir -p "$PKG/src"
printf '[package]\nname = "my_crate"\nversion = "0.1.0"\nedition = "2021"\n' > "$PKG/Cargo.toml"
printf 'pub fn id_const() -> u64 { 42 }\n' > "$PKG/src/lib.rs"
PDIR="$PKG/proofs"
expect_rc 0 "init --profile v1" "$CARGO_ANNEAL" init --proof-dir "$PDIR" --profile v1

ART="$TMPDIR_ROOT/artifacts"
expect_rc 0 "manifest-path verify" "$CARGO_ANNEAL" verify --manifest-path "$PKG/Cargo.toml" --proof-dir "$PDIR" --artifacts "$ART"
[ -f "$ART/.cargo-anneal-artifacts" ]
[ -f "$ART/result.json" ]
expect_rc 2 "refuse existing artifacts" "$CARGO_ANNEAL" verify --manifest-path "$PKG/Cargo.toml" --proof-dir "$PDIR" --artifacts "$ART"
expect_rc 0 "overwrite artifacts" "$CARGO_ANNEAL" verify --manifest-path "$PKG/Cargo.toml" --proof-dir "$PDIR" --artifacts "$ART" --overwrite-artifacts

mkdir -p "$PKG/.cargo"
printf '[build]\nrustflags = []\n' > "$PKG/.cargo/config.toml"
expect_rc 2 "fail closed on .cargo/config.toml [build]" "$CARGO_ANNEAL" verify --manifest-path "$PKG/Cargo.toml" --proof-dir "$PDIR"

# 6. `shard-plan` & `skill`
SHARDS="$TMPDIR_ROOT/anneal-shards.json"
expect_rc 0 "shard-plan" "$CARGO_ANNEAL" shard-plan --request "$UDIV/req_safe.json" --out "$SHARDS"
[ "$(jq '.shards | length' "$SHARDS")" -ge 2 ]
expect_rc 0 "skill list" "$CARGO_ANNEAL" skill list
expect_rc 0 "skill example v2" "$CARGO_ANNEAL" skill --example --profile v2

# 7. Path-sensitive SwitchInt CFG branch refinement + out-of-process `--replay`
CFG="$TMPDIR_ROOT/cfg_branch"
mkdir -p "$CFG"
cat > "$CFG/lib.rs" <<'EOF'
pub fn guarded_div(a: u64, b: u64) -> u64 {
    if b == 0 { 0 } else { a / b }
}
pub unsafe fn guarded_slice(s: &[u64], idx: usize) -> u64 {
    if idx < s.len() { *s.get_unchecked(idx) } else { 0 }
}
EOF
printf -- '-- UB-freedom via CFG branch guards\n' > "$CFG/Spec.lean"
cat > "$CFG/request.json" <<'EOF'
{
  "schema_version": 1,
  "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "cfgb", "source_files": ["lib.rs"]},
  "scope": {"kind": "crate"},
  "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]}
}
EOF
ART_CFG="$TMPDIR_ROOT/cfg_artifacts"
expect_rc 0 "SwitchInt CFG + --replay" "$CARGO_ANNEAL" verify --request "$CFG/request.json" --artifacts "$ART_CFG" --replay

# 8. Out-of-process Ring-0 replay rejects tampered `.ifcert` and trailing-byte malleability
CERT="$ART_CFG/guarded_div.ifcert"
[ -f "$CERT" ]
TAMP="$TMPDIR_ROOT/tampered.ifcert"
cp "$CERT" "$TAMP"
# Corrupt first byte of magic ("ICRT" -> "XCRT")
printf 'X' | dd of="$TAMP" bs=1 count=1 conv=notrunc 2>/dev/null
expect_rc 1 "replay rejects tampered cert" "$REPLAY_BIN" "$TAMP"

MAL="$TMPDIR_ROOT/trailing.ifcert"
cp "$CERT" "$MAL"
printf '\0' >> "$MAL"
expect_rc 1 "replay rejects trailing bytes" "$REPLAY_BIN" "$MAL"

# 9. `proof.spec_closure` (`spec-surface.golden.json`) valid & fail-closed refutations
printf '{"refutations":[],"warnings":[]}\n' > "$CFG/spec-surface.golden.json"
jq '.proof.spec_closure = "spec-surface.golden.json"' "$CFG/request.json" > "$CFG/req_sc.json"
expect_rc 0 "valid spec_closure" "$CARGO_ANNEAL" verify --request "$CFG/req_sc.json" --format json
[ "$(jq -r '.spec_closure_sha256' "$TMPDIR_ROOT/last.out")" != "null" ]

printf '{"refutations":["ce1"],"warnings":[]}\n' > "$CFG/spec-surface.golden.json"
expect_rc 1 "non-empty refutations fail closed" "$CARGO_ANNEAL" verify --request "$CFG/req_sc.json"

# 10. Inter-procedural MIR call inlining + fail-closed recursion & FFI
IP="$TMPDIR_ROOT/interproc"
mkdir -p "$IP"
cat > "$IP/lib.rs" <<'EOF'
fn helper(x: u64) -> u64 { x + 10 }
pub fn caller() -> u64 { let v = helper(32); v }
pub fn rec_bad(n: u64) -> u64 { rec_bad(n) }
EOF
printf -- '-- ensures: result == 42\n' > "$IP/Spec.lean"
cat > "$IP/req_ip.json" <<'EOF'
{
  "schema_version": 1,
  "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "ip", "source_files": ["lib.rs"]},
  "scope": {"kind": "selected_unit", "roots": ["caller"]},
  "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]}
}
EOF
expect_rc 0 "inter-procedural caller() == 42" "$CARGO_ANNEAL" verify --request "$IP/req_ip.json"

jq '.scope.roots = ["rec_bad"]' "$IP/req_ip.json" > "$IP/req_rec.json"
expect_rc 2 "recursive cycle fails closed" "$CARGO_ANNEAL" verify --request "$IP/req_rec.json"

# 11. Single-process `--batch` mode + empty argv[1] safety
expect_rc 0 "ironflare-core --batch" "$CORE_BIN" --batch "$ART_CFG/guarded_div.ifmr" "$ART_CFG/guarded_slice.ifmr"
grep -q "UNIT=0 STATUS=0" "$TMPDIR_ROOT/last.out"
grep -q "UNIT=1 STATUS=0" "$TMPDIR_ROOT/last.out"
expect_rc 5 "empty argv[1] returns IO_ERR (5)" "$CORE_BIN" ""

# 12. Path traversal escape & unresolved extern "C" FFI fail-closed
jq '.compilation.source_files = ["../outside.rs"]' "$IP/req_ip.json" > "$IP/req_esc.json"
expect_rc 2 "path traversal fails closed" "$CARGO_ANNEAL" verify --request "$IP/req_esc.json"

FFI="$TMPDIR_ROOT/ffi_bad"
mkdir -p "$FFI"
cat > "$FFI/lib.rs" <<'EOF'
extern "C" { fn mystery_ffi() -> u64; }
pub unsafe fn call_ffi() -> u64 { unsafe { mystery_ffi() } }
EOF
cat > "$FFI/request.json" <<'EOF'
{
  "schema_version": 1,
  "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "ffibad", "source_files": ["lib.rs"]},
  "scope": {"kind": "selected_unit", "roots": ["call_ffi"]},
  "proof": {"source_root": ".", "sources": []}
}
EOF
expect_rc 2 "unresolved extern C FFI fails closed" "$CARGO_ANNEAL" verify --request "$FFI/request.json"

# 13. Native Ring-0 `ironflare-receipt --sha256-str` matches NIST "abc" vector
RECEIPT_BIN="$REPO_ROOT/build/bin/ironflare-receipt"
ABC_SHA="$("$RECEIPT_BIN" --sha256-str "abc")"
[ "$ABC_SHA" = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" ]

# 14. Multi-function crate single-process `--batch` fast path in `cargo-anneal`
MULTI="$TMPDIR_ROOT/multi_crate"
mkdir -p "$MULTI"
cat > "$MULTI/lib.rs" <<'EOF'
pub fn f1() -> u64 { 1 }
pub fn f2(a: u64, b: u64) -> u64 { a / (b | 1) }
pub fn f3(a: u64, b: u64) -> u64 { if b == 0 { 0 } else { a / b } }
pub fn f4(x: u64) -> u64 { (x & 15) + 1 }
pub fn f5(a: u64, b: u64) -> u64 { a / ((b & 14) + 1) }
EOF
cat > "$MULTI/request.json" <<'EOF'
{
  "schema_version": 1,
  "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "multic", "source_files": ["lib.rs"]},
  "scope": {"kind": "crate"},
  "proof": {"source_root": ".", "sources": []}
}
EOF
expect_rc 0 "5-function crate --batch fast path" "$CARGO_ANNEAL" verify --request "$MULTI/request.json" --format json
[ "$(jq '.units | length' "$TMPDIR_ROOT/last.out")" = "5" ]
[ "$(jq -r '.verdict' "$TMPDIR_ROOT/last.out")" = "crate_verified" ]

# 15. `anneal-audit`
expect_rc 0 "anneal-audit" "$ANNEAL_AUDIT"

echo "[test] PASS: test_cli_parity (all 25 drop-in google/anneal, CFG, inter-proc, batch, replay, security & spec-closure checks passed)"
