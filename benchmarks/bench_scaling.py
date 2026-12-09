#!/usr/bin/env python3
"""IronFlare Asymptotic Scaling, Throughput & Peak-RSS Benchmark Suite.

Benchmarks the compiled pure LLVM IR + MLIR verifier (`build/bin/ironflare-core`)
across N = 100, 1,000, 10,000, and 50,000 MIR instructions, recording median
wall-clock latency, throughput (MIR ops/sec), Peak RSS (via `/usr/bin/time -l`),
and Ring-0 SHA-256 receipt determinism.
"""

from __future__ import annotations

import re
import statistics
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CORE_BIN = REPO_ROOT / "build" / "bin" / "ironflare-core"

IFMR_MAGIC = 0x524D4649


def build_chain_ifmr(n_ops: int) -> bytes:
    """Construct a valid IFMR v1 binary with `n_ops` checked_add instructions verifying _0 == n_ops."""
    total_insts = n_ops + 3
    hdr = struct.pack("<8I", IFMR_MAGIC, 1, 1, 2, total_insts, 1, 1, 0)
    spec = struct.pack("<3Q", n_ops, n_ops, 64)
    chunks = [
        hdr,
        spec,
        struct.pack("<6IQ", 1, 0, 0, 0, 64, 0, 0),  # _0 = 0
        struct.pack("<6IQ", 1, 1, 0, 0, 64, 0, 1),  # _1 = 1
    ]
    add_inst = struct.pack("<6IQ", 3, 0, 0, 1, 64, 0, 0)  # _0 = checked_add(_0, _1)
    chunks.append(add_inst * n_ops)
    chunks.append(struct.pack("<6IQ", 21, 0, 0, 0, 64, 0, 0))  # ret _0
    return b"".join(chunks)


def measure_rss(ifmr_path: Path) -> tuple[float, int, str]:
    proc = subprocess.run(
        ["/usr/bin/time", "-l", str(CORE_BIN), str(ifmr_path)],
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(f"ironflare-core failed: {proc.stdout}\n{proc.stderr}")
    m_rss = re.search(r"(\d+)\s+maximum resident set size", proc.stderr)
    m_cyc = re.search(r"(\d+)\s+cycles elapsed", proc.stderr)
    m_rcpt = re.search(r"RECEIPT=([0-9a-f]{64})", proc.stdout)
    rss_mib = (int(m_rss.group(1)) / (1024 * 1024)) if m_rss else 0.0
    cycles = int(m_cyc.group(1)) if m_cyc else 0
    rcpt = m_rcpt.group(1) if m_rcpt else ""
    return rss_mib, cycles, rcpt


def main() -> int:
    if not CORE_BIN.is_file():
        print("Error: build/bin/ironflare-core not found; run `make core` first.", file=sys.stderr)
        return 1

    sizes = [100, 1_000, 10_000, 50_000]
    print("| MIR Ops (N) | Median Latency (ms) | Throughput (MIR ops/s) | Peak RSS (MiB) | CPU Cycles | Ring-0 SHA-256 Receipt |")
    print("| :--- | ---: | ---: | ---: | ---: | :--- |")

    with tempfile.TemporaryDirectory(prefix="ironflare-bench-") as td:
        for n in sizes:
            ifmr_path = Path(td) / f"chain_{n}.ifmr"
            ifmr_path.write_bytes(build_chain_ifmr(n))

            # Warmup + 5 timed runs
            times_ms = []
            rcpts = set()
            for _ in range(5):
                t0 = time.perf_counter()
                p = subprocess.run([str(CORE_BIN), str(ifmr_path)], capture_output=True, text=True)
                dt = (time.perf_counter() - t0) * 1000.0
                if p.returncode != 0:
                    raise RuntimeError(f"failed at N={n}: {p.stdout}")
                times_ms.append(dt)
                m = re.search(r"RECEIPT=([0-9a-f]{64})", p.stdout)
                if m:
                    rcpts.add(m.group(1))

            assert len(rcpts) == 1, f"Non-deterministic receipt at N={n}!"
            med_ms = statistics.median(times_ms)
            rss_mib, cycles, rcpt = measure_rss(ifmr_path)
            ops_sec = int(n / (med_ms / 1000.0)) if med_ms > 0 else 0
            print(f"| {n:,} | {med_ms:.2f} | {ops_sec:,} | {rss_mib:.2f} | {cycles:,} | `{rcpt[:12]}` |")

            # Enforce strict < 10 MiB Peak RSS budget from AGENTS.md
            assert rss_mib < 10.0, f"Peak RSS {rss_mib:.2f} MiB exceeded 10 MiB budget!"

    return 0


if __name__ == "__main__":
    sys.exit(main())
