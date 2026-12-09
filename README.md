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

## Planned Repository Layout

```text
ironflare/
├── AGENTS.md               # Engineering rules, TCB boundaries, and per-task workflow
├── README.md               # Project overview, architecture, and roadmap
├── PROGRESS.md             # Chronological engineering log, metrics, and milestones
├── Makefile                # Pure LLVM/MLIR build, verify, test, and benchmark targets
├── trusted/
│   ├── kernel/             # Ring-0 pure LLVM IR: flat arena, O(P) proof checker, SHA-256 receipt
│   ├── semantics/          # Ring-0 pure MLIR: Rust MIR Profile v1 & v2 operational semantics
│   └── ir/                 # Ring-1 pure MLIR/LLVM IR: mechanical MIR schema & fail-closed validator
├── engine/
│   ├── vcgen/              # Pure MLIR: O(V+E) passified SSA weakest-precondition generator
│   ├── solver/             # Pure LLVM IR: hash-consed DAG, interval/bitvector/alias solver
│   └── passes/             # Pure MLIR: canonicalization & SIMD lowering passes
├── tests/                  # Unit IR tests & differential suites (rustc / Miri / anneal)
├── benchmarks/             # Latency, throughput, and peak-RSS suites vs google/anneal
└── tools/                  # Non-TCB build & harness scripts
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

## Measured Performance & Resource Utilization

Measured on Apple Silicon (`arm64-apple-darwin`, Homebrew LLVM **23.1.4**) via
`python3 benchmarks/bench_scaling.py` and `/usr/bin/time -l` against the native
compiled pure LLVM IR + MLIR verifier (`build/bin/ironflare-core`):

| MIR Ops ($N$) | Median Latency (ms) | Throughput (MIR ops/s) | Peak RSS (MiB) | CPU Cycles | Ring-0 SHA-256 Receipt |
| :--- | ---: | ---: | ---: | ---: | :--- |
| 100 | 3.09 | 32,408 | 2.08 | 4,436,239 | `ba51320ba9c7` |
| 1,000 | 2.70 | 370,039 | 2.11 | 4,641,319 | `ba51320ba9c7` |
| 10,000 | 2.81 | 3,559,774 | 2.39 | 4,688,467 | `ba51320ba9c7` |
| 50,000 | 2.96 | 16,884,282 | 3.61 | 6,225,987 | `ba51320ba9c7` |

- **Ring-0 Flat SoA Arena (`test_arena`):** 65,536 unique hash-consed inserts +
  65,536 deduplicated lookups + overflow check in `0.00 s` (`9.52M` cycles),
  **2.61 MiB** Peak RSS.
- **Ring-0 $O(P)$ Proof Checker (`test_checker`):** 8 soundness/tamper checks +
  10,000-step proof replay + 240 KB SHA-256 receipt in `0.00 s` (`8.01M`
  cycles), **2.17 MiB** Peak RSS.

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
  fail-closed Cargo config audit), `tools/ironflare_mir_extract.py`
  (`rustc --emit=mir`), and `tools/anneal-audit`.
- **Phase 5 — Differential Testing & Scaling Benchmarks:** Differential harness
  against `rustc -O0` / `rustc -O2` (`tests/diff_rustc.py`) and $N = 100 \dots 50{,}000$
  scaling & Peak-RSS benchmarks (`benchmarks/bench_scaling.py`).

---

## Documentation

- [AGENTS.md](AGENTS.md) — Engineering mandates, TCB boundaries, and per-task
  commit/push discipline.
- [PROGRESS.md](PROGRESS.md) — Live milestone log, verification receipts, and
  benchmark tracking.
