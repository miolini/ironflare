# IronFlare

**IronFlare** is a high-performance formal verifier for safe and `unsafe` Rust
programs, rewriting [google/anneal](https://github.com/google/anneal) from the
ground up in **pure LLVM IR (`.ll`) and MLIR (`.mlir`)**.

Its objective is unambiguous: **preserve Anneal's strict Trusted Computing Base
(TCB) soundness model while decisively beating `google/anneal` in wall-clock
verification speed, asymptotic compute complexity, and peak memory footprint.**

---

## Why Rewrite `google/anneal` in Pure LLVM IR & MLIR?

[google/anneal](https://github.com/google/anneal) verifies Rust MIR by
extracting `rustc` MIR into Lean 4 ASTs (`Mir.lean`), modeling operational
semantics (`MirSemantics.lean`), generating weakest-precondition obligations,
and typechecking proof terms in the Lean 4 kernel.

While Lean 4 provides a strong foundational kernel, running formal verification
through a high-level functional theorem prover imposes steep computational and
memory costs:

- **Elaboration & Unification Overhead:** Lean 4 elaboration and tactic search
  scale superlinearly on large MIR control-flow graphs and bitvector/memory
  obligations.
- **Pointer-Chasing Heap Allocation:** Persistent functional maps and AST trees
  allocate heavily on a reference-counted heap, driving peak RSS into hundreds
  of megabytes or gigabytes per crate.
- **Textual Serialization Round-Trips:** `rustc` → `.lean` text → Lean parser →
  elaborator → `.olean` → kernel replay introduces massive I/O and parsing
  latency.

**IronFlare** eliminates every layer of that overhead by compiling the entire
verification pipeline directly into native machine code from **pure MLIR** and
**pure LLVM IR**.

### Architectural Comparison

| Dimension | `google/anneal` | **IronFlare** |
| :--- | :--- | :--- |
| **Core Implementation** | Rust + Lean 4 | **Pure MLIR (`.mlir`) + Pure LLVM IR (`.ll`)** |
| **MIR Representation** | Out-of-line Lean 4 AST (`Mir.lean`) | **SSA-native MLIR (`func`/`cf`/`scf`/`arith`/`memref`)** |
| **VCGen Complexity** | State-map threading + Lean elaboration (superlinear) | **$O(\|V\| + \|E\|)$ linear passified SSA VCGen** |
| **Proof Checking Kernel** | Lean 4 dependent typechecker (`nanoda` / `con-ron`) | **$O(P)$ zero-allocation Ring-0 LLVM IR kernel** |
| **Memory Layout** | Heap-allocated ASTs & persistent maps (100s MB–GB) | **Contiguous flat SoA arena with 32-bit `i32` handles (`< 10 MB` target)** |
| **Bitvector / UB Semantics** | Interpreted Lean `BitVec` / `Int` definitions | **Hardware LLVM overflow & bit-manipulation intrinsics + SIMD** |
| **Assurance Model** | Untrusted tactics + audited Ring-0 kernel + receipt | **Untrusted IR engine + audited Ring-0 LLVM IR kernel + SHA-256 receipt** |

---

## System Architecture

```mermaid
flowchart LR
    A["Rust MIR Input<br/>(Profile v1 / v2)"] --> B["Ring-1: Mechanical Ingestion<br/>(trusted/ir/*.mlir)"]
    B --> C["Ring-0: Canonical MIR Semantics<br/>(trusted/semantics/*.mlir)"]
    C --> D["Untrusted Engine: O(V+E) SSA VCGen<br/>(engine/vcgen/*.mlir)"]
    D --> E["Untrusted Engine: Bitvector & Interval Solver<br/>(engine/solver/*.ll)"]
    E --> F["Compact Flat Proof Certificate<br/>(Dense i32 SoA Stream)"]
    F --> G["Ring-0: O(P) Proof Checker & SHA-256 Receipt<br/>(trusted/kernel/*.ll)"]
    C --> G
    G --> H["Deterministic Verification Receipt<br/>(PROVEN / ASSUMED / REJECTED)"]
```

### Trust Boundary Guarantee

Just like `google/anneal`, IronFlare strictly separates **finding a proof** from
**checking a proof**:

1. **Ring-0 TCB (`trusted/kernel/`, `trusted/semantics/`)** is small,
   self-contained, deterministic, and uses zero dynamic heap allocation.
2. **Untrusted Engine (`engine/`)** performs aggressive SSA canonicalization,
   linear VC generation, abstract interpretation, and bitvector/interval
   solving to produce a compact flat proof certificate.
3. **Fail-Closed Verification:** The Ring-0 LLVM IR kernel replays the proof
   certificate in $O(P)$ time against the Ring-0 semantics and emits a
   cryptographically bound verification receipt. Any bug in `engine/` is caught
   before a `PROVEN` receipt can be issued.

---

## Repository Layout

```text
ironflare/
├── AGENTS.md               # Engineering rules, TCB boundaries, and per-task workflow
├── README.md               # Project overview, architecture, benchmarks, and roadmap
├── PROGRESS.md             # Chronological engineering log, metrics, and milestones
├── Makefile                # Pure LLVM/MLIR build, verify, audit, test, and benchmark targets
├── .github/workflows/      # Automated CI verification & benchmark workflow
├── trusted/
│   ├── kernel/             # Ring-0 pure LLVM IR: arena.ll, sha256.ll, checker.ll, replay_main.ll
│   ├── semantics/          # Ring-0 pure MLIR: mir_v1.mlir & mir_v2.mlir (Tree Borrows + provenance)
│   └── ir/                 # Ring-1 pure LLVM IR: mir_validate.ll (O(N) fail-closed validator)
├── engine/
│   ├── vcgen/              # Pure MLIR: ssa_wp, signed_domain, tnum_domain, simd_interval (<4xi64>)
│   └── solver/             # Pure LLVM IR: bv_interval, loop_fixpoint, ironflare_main (--batch + .ifcert)
├── tests/                  # Native LLVM/MLIR unit tests (7 suites), CLI parity (23), rustc diff (17)
├── benchmarks/             # Scaling (bench_scaling.sh) & head-to-head vs Anneal (bench_vs_anneal.sh)
└── tools/                  # Drop-in cargo-anneal CLI, mir_extract.awk, ifmr_pack.ll, receipt_emit.ll, anneal-audit
```

---

## Toolchain Prerequisites

IronFlare compiles directly with upstream LLVM & MLIR (tested with **LLVM
23.1.4**):

- `mlir-opt`
- `mlir-translate`
- `opt`
- `llc`
- `llvm-as` / `llvm-dis`
- `clang` (linker driver only)

On macOS with Homebrew:

```sh
brew install llvm
export LLVM_BIN="$(brew --prefix llvm)/bin"
"$LLVM_BIN/opt" --version
"$LLVM_BIN/mlir-opt" --version
```

---

## Benchmark Results: IronFlare vs. Google's Anneal

### Measured IronFlare Performance (Apple Silicon `arm64-apple-darwin`, Homebrew LLVM 23.1.4)

Reproduced via `bash benchmarks/bench_vs_anneal.sh` (wall-clock latency and
Peak RSS via `/usr/bin/time -l`) across Anneal's canonical workloads:

| Workload | IronFlare Median (ms) | IronFlare Peak RSS (MiB) | CPU Cycles |
| :--- | ---: | ---: | ---: |
| Scalar `zero()` — Core Verifier Only (`ironflare-core`) | **3.20** | **2.06** | 5,044,428 |
| Scalar `zero()` — End-to-End CLI (`rustc` + `cargo-anneal verify`) | **139.82** | **82.09** | 207,173,550 |
| Profile v2 Guarded Slice — Out-of-Process Replay (`ironflare-replay`) | **3.33** | **1.97** | 5,154,464 |
| 10-Function Crate (1,000 MIR ops) — Single-Process `--batch` | **2.99** | **2.06** | 5,194,581 |
| Large CFG Chain (10,000 MIR ops) — `ironflare-core` | **3.19** | **2.38** | 5,003,562 |
| Large CFG Chain (50,000 MIR ops) — `ironflare-core` | **3.77** | **3.59** | 7,824,966 |
| SIMD `<4 x i64>` Batch VCGen (1,000,000 intervals) | **3.28** | **1.34** | 4,950,800 |

- **Ring-0 Flat SoA Arena (`test_arena`):** 65,536 unique hash-consed inserts +
  65,536 deduplicated lookups + overflow check in `0.00 s` (`9.46M` cycles),
  **2.61 MiB** Peak RSS.
- **Ring-0 $O(P)$ Proof Checker (`test_checker`):** 8 soundness/tamper checks +
  10,000-step proof replay + 240 KB SHA-256 receipt in `0.00 s` (`8.01M`
  cycles), **2.17 MiB** Peak RSS.

### Head-to-Head Comparison: `google/anneal` vs. IronFlare

> [!NOTE]
> **Measurement Transparency:** Upstream [`google/anneal` (`docs/alpha.md`)](https://github.com/google/anneal/blob/main/docs/alpha.md)
> targets **x86-64 Linux** with Nix + Lean 4 (`v4.35+`) and does not run
> natively on `arm64-apple-darwin` without Nix/Lean. In accordance with
> IronFlare's strict no-fabricated-benchmarks rule (`AGENTS.md` §6), the table
> below pairs **exact measured IronFlare numbers** with **documented upstream
> `google/anneal` characteristics** (`docs/alpha.md`, `skills/proof-scaling/SKILL.md`,
> `ci/anneal-lean-run`). On an x86-64 Linux host with upstream `cargo-anneal`
> installed, run side-by-side measurements directly with:
>
> ```sh
> GOOGLE_ANNEAL_BIN=/path/to/google/cargo-anneal bash benchmarks/bench_vs_anneal.sh
> ```

| Metric / Dimension | `google/anneal` (Upstream Architecture) | **IronFlare (Measured on arm64 macOS)** |
| :--- | :--- | :--- |
| **Core Verifier Runtime** | Lean 4 elaborator + `lake` + `.olean` kernel + external `nanoda`/`con-ron` replay | **Native pure LLVM IR + MLIR (`ironflare-core`, `ironflare-replay`)** |
| **Core Verification Latency (Scalar `zero()`)** | Cold/warm Lean 4 elaboration & kernel check (requires `lake`/Lean runtime startup) | **`3.20 ms`** core-only (`139.82 ms` end-to-end incl. `rustc --emit=mir`) |
| **50,000-Op Scaling Latency** | Superlinear Lean elaboration / `execProg` reduction limits (`skills/proof-scaling/SKILL.md`) | **`3.77 ms`** (`13.26M+` MIR ops/sec, strictly linear $O(N)$) |
| **Core Peak RSS** | Requires OS cgroup `MemoryMax` + `lean -M <MB>` caps (`ci/anneal-lean-run`) due to Lean heap | **`2.06 MiB`** (scalar) → **`3.59 MiB`** (50,000 ops); **zero dynamic heap** |
| **Out-of-Process Proof Replay** | External Lean kernel (`nanoda` / `con-ron`, Lean `v4.35+`) | **`3.33 ms`** / **`1.97 MiB` RSS** via Ring-0-only `ironflare-replay` |
| **Multi-Function Crate Mode** | Per-shard Lean elaboration (`anneal-shards.json`) | **`2.99 ms`** / **`2.06 MiB` RSS** for 10 functions in one `--batch` process |
| **Platform Portability** | x86-64 Linux + Nix omnibus archive (`docs/alpha.md`) | **macOS arm64 & Linux x86-64/arm64** (upstream LLVM/MLIR + `rustc` only) |

## Quickstart & Drop-In Usage

```sh
# Build pure LLVM IR & MLIR core, run TCB audit, unit, CLI parity, and rustc differential tests
make all

# Run scaling & Peak RSS benchmarks
make bench

# Drop-in replacement for `cargo anneal`:
./tools/cargo-anneal init --standalone --proof-dir /tmp/scalar
./tools/cargo-anneal verify --request /tmp/scalar/request.json --receipt-out /tmp/receipt.json
./tools/cargo-anneal inspect /tmp/receipt.json --full-digests
```

## Roadmap (Completed)

- **Phase 0 — Repository & Architecture Bootstrap:** `AGENTS.md`, `README.md`,
  `PROGRESS.md`, GitHub repository, and LLVM/MLIR verification harness.
- **Phase 1 — Ring-0 LLVM IR Foundation:** Flat bump-pointer SoA arena
  (`trusted/kernel/arena.ll`), FIPS 180-4 SHA-256 (`trusted/kernel/sha256.ll`),
  and $O(P)$ linear proof-certificate checker (`trusted/kernel/checker.ll`).
- **Phase 2 — Ring-0 MLIR MIR Semantics (Profile v1 & v2):** Scalar/UB
  semantics (`trusted/semantics/mir_v1.mlir`) and slices/arrays/raw-pointer
  provenance + Tree Borrows (`trusted/semantics/mir_v2.mlir`).
- **Phase 3 — Linear-Time SSA VCGen & Solver Engine:** Ring-1 $O(N)$ MIR
  validator (`trusted/ir/mir_validate.ll`), MLIR branchless interval VCGen
  (`engine/vcgen/ssa_wp.mlir`), LLVM IR solver (`engine/solver/bv_interval.ll`),
  and native `build/bin/ironflare-core`.
- **Phase 4 — Drop-In `google/anneal` Compatibility:** `tools/cargo-anneal`
  (`verify`, `init`, `inspect`, `shard-plan`, `skill`, Receipt Schema v3,
  fail-closed Cargo config audit), `tools/mir_extract.awk` + `tools/ifmr_pack.ll`
  (`rustc --emit=mir`), and `tools/anneal-audit` (zero Python).
- **Phase 5 — Differential Testing & Scaling Benchmarks:** Differential harness
  against `rustc -O0` / `rustc -O2` (`tests/diff_rustc.sh`) and $N = 100 \dots 50{,}000$
  scaling & Peak-RSS benchmarks (`benchmarks/bench_scaling.sh`).
- **Phase 6 — CFG Guards, SIMD `<4 x i64>` VCGen & Standalone Replay:**
  Path-sensitive `SwitchInt` branch refinement, Ring-0 rules 16–17, MLIR
  `vector<4xi64>` batch VCGen (`engine/vcgen/simd_interval.mlir`), Ring-0-only
  out-of-process `ironflare-replay`, and strict `spec-surface.golden.json`
  verification.
- **Phase 7 — Signed MLIR Domain, Inter-Procedural Inlining, Batch Mode & CI:**
  Two's-complement signed interval domain (`engine/vcgen/signed_domain.mlir`),
  cycle-safe inter-procedural MIR call inlining, single-process `--batch` crate
  mode, GitHub Actions CI, and head-to-head `bench_vs_anneal.sh`.

---

## Documentation

- [AGENTS.md](AGENTS.md) — Engineering mandates, TCB boundaries, and per-task
  commit/push discipline.
- [PROGRESS.md](PROGRESS.md) — Live milestone log, verification receipts, and
  benchmark tracking.
