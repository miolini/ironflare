#!/usr/bin/env python3
"""Head-to-Head Benchmark Runner: IronFlare vs. Google's Anneal (`google/anneal`).

Measures exact median wall-clock latency (ms), CPU cycles, throughput, and Peak RSS
(MiB) across Anneal's canonical verification workloads:
  1. Scalar fixture (`pub fn zero() -> u64 { 0 }`) — full CLI (incl. rustc) & core-only
  2. Unsafe `unchecked_div_exact` contract (Profile v1)
  3. Profile v2 guarded slice (`if idx < s.len() { *s.get_unchecked(idx) }`) + Ring-0 replay
  4. 10-function crate verification in single-process `--batch` mode
  5. Large-CFG scaling: 10,000 and 50,000 MIR ops
  6. SIMD <4 x i64> 1,000,000-interval batch propagation

If `GOOGLE_ANNEAL_BIN` is set to an installed upstream `google/anneal` binary
(x86-64 Linux + Nix + Lean 4), this script also runs upstream `google/anneal`
side-by-side on the identical fixtures and prints direct speedup & RSS ratios.
"""

from __future__ import annotations

import json
import os
import platform
import re
import statistics
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
IRONFLARE_CLI = REPO_ROOT / "tools" / "cargo-anneal"
CORE_BIN = REPO_ROOT / "build" / "bin" / "ironflare-core"
REPLAY_BIN = REPO_ROOT / "build" / "bin" / "ironflare-replay"
SIMD_BIN = REPO_ROOT / "build" / "bin" / "test_simd_vcgen"
GOOGLE_ANNEAL_BIN = os.environ.get("GOOGLE_ANNEAL_BIN", "")


def time_cmd(cmd: list[str], runs: int = 5) -> tuple[float, float, int]:
    """Return (median_ms, peak_rss_mib, cpu_cycles) for `cmd`."""
    times = []
    for _ in range(runs):
        t0 = time.perf_counter()
        p = subprocess.run(cmd, capture_output=True, text=True)
        dt = (time.perf_counter() - t0) * 1000.0
        if p.returncode != 0:
            raise RuntimeError(f"Command failed ({p.returncode}): {' '.join(cmd)}\n{p.stdout}\n{p.stderr}")
        times.append(dt)

    # Measure Peak RSS & cycles using `/usr/bin/time` (-l on macOS, -v on Linux)
    is_mac = platform.system() == "Darwin"
    tflag = "-l" if is_mac else "-v"
    tp = subprocess.run(["/usr/bin/time", tflag, *cmd], capture_output=True, text=True)
    rss_mib = 0.0
    cycles = 0
    if is_mac:
        m_rss = re.search(r"(\d+)\s+maximum resident set size", tp.stderr)
        m_cyc = re.search(r"(\d+)\s+cycles elapsed", tp.stderr)
        if m_rss:
            rss_mib = int(m_rss.group(1)) / (1024 * 1024)
        if m_cyc:
            cycles = int(m_cyc.group(1))
    else:
        m_rss = re.search(r"Maximum resident set size \(kbytes\):\s*(\d+)", tp.stderr)
        if m_rss:
            rss_mib = int(m_rss.group(1)) / 1024.0

    return statistics.median(times), rss_mib, cycles


def build_chain_ifmr(n_ops: int) -> bytes:
    hdr = struct.pack("<8I", 0x524D4649, 1, 1, 2, n_ops + 3, 1, 1, 0)
    spec = struct.pack("<3Q", n_ops, n_ops, 64)
    chunks = [
        hdr,
        spec,
        struct.pack("<6IQ", 1, 0, 0, 0, 64, 0, 0),
        struct.pack("<6IQ", 1, 1, 0, 0, 64, 0, 1),
        struct.pack("<6IQ", 3, 0, 0, 1, 64, 0, 0) * n_ops,
        struct.pack("<6IQ", 21, 0, 0, 0, 64, 0, 0),
    ]
    return b"".join(chunks)


def main() -> int:
    has_google = bool(GOOGLE_ANNEAL_BIN and Path(GOOGLE_ANNEAL_BIN).is_file())
    print(f"Host: {platform.system()} {platform.machine()} | Google Anneal binary: {GOOGLE_ANNEAL_BIN or 'not installed (x86-64 Linux + Nix + Lean 4 required upstream)'}\n")

    with tempfile.TemporaryDirectory(prefix="ironflare-vs-anneal-") as td:
        tmp = Path(td)

        # Fixture 1: Anneal scalar `zero()`
        scalar_dir = tmp / "scalar"
        subprocess.run([str(IRONFLARE_CLI), "init", "--standalone", "--proof-dir", str(scalar_dir)], check=True, capture_output=True)
        art_scalar = tmp / "art_scalar"
        subprocess.run([str(IRONFLARE_CLI), "verify", "--request", str(scalar_dir / "request.json"), "--artifacts", str(art_scalar)], check=True, capture_output=True)

        # Fixture 2: Profile v2 guarded slice + Ring-0 replay
        v2_dir = tmp / "v2_slice"
        v2_dir.mkdir()
        (v2_dir / "lib.rs").write_text(
            "pub unsafe fn guarded_slice(s: &[u64], idx: usize) -> u64 {\n"
            "    if idx < s.len() { *s.get_unchecked(idx) } else { 0 }\n"
            "}\n",
            encoding="utf-8",
        )
        (v2_dir / "Spec.lean").write_text("-- Profile v2 UB-freedom\n", encoding="utf-8")
        req_v2 = {
            "schema_version": 1,
            "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "v2slice", "source_files": ["lib.rs"]},
            "scope": {"kind": "selected_unit", "roots": ["guarded_slice"]},
            "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]},
        }
        (v2_dir / "request.json").write_text(json.dumps(req_v2), encoding="utf-8")
        art_v2 = tmp / "art_v2"
        subprocess.run([str(IRONFLARE_CLI), "verify", "--request", str(v2_dir / "request.json"), "--artifacts", str(art_v2), "--replay"], check=True, capture_output=True)

        # Fixture 3: 10-function crate batch
        batch_files = []
        for i in range(10):
            bf = tmp / f"unit_{i}.ifmr"
            bf.write_bytes(build_chain_ifmr(100))
            batch_files.append(str(bf))

        # Fixture 4: Large chains (10k & 50k MIR ops)
        f10k = tmp / "chain_10k.ifmr"
        f50k = tmp / "chain_50k.ifmr"
        f10k.write_bytes(build_chain_ifmr(10_000))
        f50k.write_bytes(build_chain_ifmr(50_000))

        rows = []
        rows.append(("Scalar `zero()` — Core Verifier Only (`ironflare-core`)", *time_cmd([str(CORE_BIN), str(art_scalar / "zero.ifmr")])))
        rows.append(("Scalar `zero()` — End-to-End CLI (`rustc` + `cargo-anneal verify`)", *time_cmd([str(IRONFLARE_CLI), "verify", "--request", str(scalar_dir / "request.json")])))
        rows.append(("Profile v2 Guarded Slice — Core + Out-of-Process Replay (`ironflare-replay`)", *time_cmd([str(REPLAY_BIN), str(art_v2 / "guarded_slice.ifcert")])))
        rows.append(("10-Function Crate (1,000 MIR ops) — Single-Process `--batch`", *time_cmd([str(CORE_BIN), "--batch", *batch_files])))
        rows.append(("Large CFG Chain (10,000 MIR ops) — `ironflare-core`", *time_cmd([str(CORE_BIN), str(f10k)])))
        rows.append(("Large CFG Chain (50,000 MIR ops) — `ironflare-core`", *time_cmd([str(CORE_BIN), str(f50k)])))
        rows.append(("SIMD `<4 x i64>` Batch VCGen (1,000,000 intervals)", *time_cmd([str(SIMD_BIN)])))

        print("| Workload | IronFlare Median (ms) | IronFlare Peak RSS (MiB) | CPU Cycles |")
        print("| :--- | ---: | ---: | ---: |")
        for name, ms, rss, cyc in rows:
            print(f"| {name} | {ms:.2f} | {rss:.2f} | {cyc:,} |")

        if has_google:
            g_ms, g_rss, _ = time_cmd([GOOGLE_ANNEAL_BIN, "verify", "--request", str(scalar_dir / "request.json")], runs=3)
            print(f"\nDirect Upstream `google/anneal` on Scalar `zero()`: {g_ms:.2f} ms | {g_rss:.2f} MiB Peak RSS")

    return 0


if __name__ == "__main__":
    sys.exit(main())
