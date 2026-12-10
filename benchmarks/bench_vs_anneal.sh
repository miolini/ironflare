#!/usr/bin/env bash
# Head-to-Head Benchmark Runner: IronFlare vs. Google's Anneal (Pure Bash + Native LLVM IR, Zero Python)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
IRONFLARE_CLI="$REPO_ROOT/tools/cargo-anneal"
CORE_BIN="$REPO_ROOT/build/bin/ironflare-core"
REPLAY_BIN="$REPO_ROOT/build/bin/ironflare-replay"
PACK_BIN="$REPO_ROOT/build/bin/ifmr-pack"
SIMD_BIN="$REPO_ROOT/build/bin/test_simd_vcgen"
GOOGLE_ANNEAL_BIN="${GOOGLE_ANNEAL_BIN:-}"

TMPDIR_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ironflare-vs-anneal.XXXXXX")"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

IS_MAC=0
[ "$(uname -s)" = "Darwin" ] && IS_MAC=1

measure_row() {
  local label="$1"; shift
  local tflag="-l"; [ "$IS_MAC" -eq 0 ] && tflag="-v"
  /usr/bin/time "$tflag" "$@" >/dev/null 2>"$TMPDIR_ROOT/t.txt"
  local real_s rss_mib cyc
  if [ "$IS_MAC" -eq 1 ]; then
    real_s="$(awk '/real/{print $1; exit}' "$TMPDIR_ROOT/t.txt")"
    local rss_b
    rss_b="$(awk '/maximum resident set size/{print $1; exit}' "$TMPDIR_ROOT/t.txt")"
    rss_mib="$(awk -v b="$rss_b" 'BEGIN{printf "%.2f", b / 1048576.0}')"
    cyc="$(awk '/cycles elapsed/{print $1; exit}' "$TMPDIR_ROOT/t.txt")"
  else
    real_s="$(awk -F': ' '/Elapsed \(wall clock\)/{print $2; exit}' "$TMPDIR_ROOT/t.txt")"
    local rss_kb
    rss_kb="$(awk -F': ' '/Maximum resident set size/{print $2; exit}' "$TMPDIR_ROOT/t.txt")"
    rss_mib="$(awk -v k="$rss_kb" 'BEGIN{printf "%.2f", k / 1024.0}')"
    cyc="N/A"
  fi
  printf '| %s | %s | %s | %s |\n' "$label" "$real_s" "$rss_mib" "$cyc"
}

echo "Host: $(uname -s) $(uname -m) | Google Anneal: ${GOOGLE_ANNEAL_BIN:-not installed (x86-64 Linux + Nix + Lean 4 required upstream)}"
echo ""

# Prepare fixtures
SCALAR="$TMPDIR_ROOT/scalar"
ART_SCALAR="$TMPDIR_ROOT/art_scalar"
"$IRONFLARE_CLI" init --standalone --proof-dir "$SCALAR" >/dev/null
"$IRONFLARE_CLI" verify --request "$SCALAR/request.json" --artifacts "$ART_SCALAR" >/dev/null

V2="$TMPDIR_ROOT/v2"
ART_V2="$TMPDIR_ROOT/art_v2"
mkdir -p "$V2"
printf 'pub unsafe fn guarded_slice(s: &[u64], idx: usize) -> u64 { if idx < s.len() { *s.get_unchecked(idx) } else { 0 } }\n' > "$V2/lib.rs"
printf -- '-- Profile v2\n' > "$V2/Spec.lean"
cat > "$V2/request.json" <<'EOF'
{"schema_version":1,"compilation":{"source_root":".","crate_root":"lib.rs","crate_name":"v2s","source_files":["lib.rs"]},"scope":{"kind":"selected_unit","roots":["guarded_slice"]},"proof":{"source_root":".","sources":[{"module":"Spec","path":"Spec.lean","role":"specification"}]}}
EOF
"$IRONFLARE_CLI" verify --request "$V2/request.json" --artifacts "$ART_V2" --replay >/dev/null

BATCH=()
for i in 0 1 2 3 4 5 6 7 8 9; do
  "$PACK_BIN" --chain 100 "$TMPDIR_ROOT/u_${i}.ifmr"
  BATCH+=("$TMPDIR_ROOT/u_${i}.ifmr")
done
"$PACK_BIN" --chain 10000 "$TMPDIR_ROOT/c10k.ifmr"
"$PACK_BIN" --chain 50000 "$TMPDIR_ROOT/c50k.ifmr"

echo "| Workload | Real Time (s) | Peak RSS (MiB) | CPU Cycles |"
echo "| :--- | ---: | ---: | ---: |"
measure_row "Scalar \`zero()\` — Core Verifier Only (\`ironflare-core\`)" "$CORE_BIN" "$ART_SCALAR/zero.ifmr"
measure_row "Scalar \`zero()\` — End-to-End CLI (\`rustc\` + \`cargo-anneal verify\`)" "$IRONFLARE_CLI" verify --request "$SCALAR/request.json"
measure_row "Profile v2 Guarded Slice — Out-of-Process Replay (\`ironflare-replay\`)" "$REPLAY_BIN" "$ART_V2/guarded_slice.ifcert"
measure_row "10-Function Crate (1,000 MIR ops) — Single-Process \`--batch\`" "$CORE_BIN" --batch "${BATCH[@]}"
measure_row "Large CFG Chain (10,000 MIR ops) — \`ironflare-core\`" "$CORE_BIN" "$TMPDIR_ROOT/c10k.ifmr"
measure_row "Large CFG Chain (50,000 MIR ops) — \`ironflare-core\`" "$CORE_BIN" "$TMPDIR_ROOT/c50k.ifmr"
measure_row "SIMD \`<4 x i64>\` Batch VCGen (1,000,000 intervals)" "$SIMD_BIN"

if [ -n "$GOOGLE_ANNEAL_BIN" ] && [ -x "$GOOGLE_ANNEAL_BIN" ]; then
  measure_row "Upstream \`google/anneal\` — Scalar \`zero()\`" "$GOOGLE_ANNEAL_BIN" verify --request "$SCALAR/request.json"
fi
