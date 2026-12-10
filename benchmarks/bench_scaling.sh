#!/usr/bin/env bash
# IronFlare Asymptotic Scaling & Peak-RSS Benchmark Suite (Pure Bash + Native LLVM IR, Zero Python)
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_BIN="$REPO_ROOT/build/bin/ironflare-core"
PACK_BIN="$REPO_ROOT/build/bin/ifmr-pack"

if [ ! -x "$CORE_BIN" ] || [ ! -x "$PACK_BIN" ]; then
  echo "Error: native binaries missing; run \`make core\` first." >&2
  exit 1
fi

TMPDIR_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ironflare-bench.XXXXXX")"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

IS_MAC=0
[ "$(uname -s)" = "Darwin" ] && IS_MAC=1

echo "| MIR Ops (N) | Real Time (s) | Peak RSS (MiB) | CPU Cycles | Ring-0 SHA-256 Receipt |"
echo "| :--- | ---: | ---: | ---: | :--- |"

for n in 100 1000 10000 50000; do
  ifmr="$TMPDIR_ROOT/chain_${n}.ifmr"
  "$PACK_BIN" --chain "$n" "$ifmr"

  tflag="-l"; [ "$IS_MAC" -eq 0 ] && tflag="-v"
  /usr/bin/time "$tflag" "$CORE_BIN" "$ifmr" >"$TMPDIR_ROOT/out.txt" 2>"$TMPDIR_ROOT/time.txt"

  rcpt="$(sed -n 's/.*RECEIPT=\([0-9a-f]\{12\}\).*/\1/p' "$TMPDIR_ROOT/out.txt")"
  if [ "$IS_MAC" -eq 1 ]; then
    real_s="$(awk '/real/{print $1; exit}' "$TMPDIR_ROOT/time.txt")"
    rss_b="$(awk '/maximum resident set size/{print $1; exit}' "$TMPDIR_ROOT/time.txt")"
    rss_mib="$(awk -v b="$rss_b" 'BEGIN{printf "%.2f", b / 1048576.0}')"
    cyc="$(awk '/cycles elapsed/{print $1; exit}' "$TMPDIR_ROOT/time.txt")"
  else
    real_s="$(awk -F': ' '/Elapsed \(wall clock\)/{print $2; exit}' "$TMPDIR_ROOT/time.txt")"
    rss_kb="$(awk -F': ' '/Maximum resident set size/{print $2; exit}' "$TMPDIR_ROOT/time.txt")"
    rss_mib="$(awk -v k="$rss_kb" 'BEGIN{printf "%.2f", k / 1024.0}')"
    cyc="N/A"
  fi
  printf '| %d | %s | %s | %s | `%s` |\n' "$n" "$real_s" "$rss_mib" "$cyc" "$rcpt"
done
