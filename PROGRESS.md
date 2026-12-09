# IronFlare Progress Log

Chronological engineering log of tasks, verification results, and performance
benchmarks against `google/anneal`.

---

## 2026-12-09 — Phase 0: Repository Bootstrap, Architecture & Core Docs

### Summary
- Inspected upstream [google/anneal](https://github.com/google/anneal)
  architecture (`README.md`, `AGENTS.md`, `Cargo.toml`, `docs/architecture.md`,
  `trusted/lean`, `trusted/mir-ir`) to map its Ring-0/Ring-1 TCB model, MIR
  Profile v1/v2 semantics, weakest-precondition pipeline, and Lean 4
  elaboration/memory bottlenecks.
- Verified local LLVM/MLIR toolchain: Homebrew LLVM **23.1.4** (`arm64-apple-darwin`)
  with `mlir-opt`, `mlir-translate`, `mlir-runner`, `opt`, `llc`, `lli`,
  `llvm-as`, `llvm-dis`, and `clang` available at `/opt/homebrew/opt/llvm/bin`.
- Initialized local Git repository on `main` and created remote GitHub
  repository `https://github.com/miolini/ironflare`.
- Authored foundational project documents:
  - `AGENTS.md` — Pure LLVM IR / MLIR core mandate, monotonic Ring-0/Ring-1
    trust boundaries, $O(|V|+|E|)$ VCGen & $O(P)$ proof-checker complexity
    standards, flat SoA arena memory budgets, and mandatory per-task
    verify/log/commit/push workflow.
  - `README.md` — Project overview, `google/anneal` vs. IronFlare architecture
    comparison, Mermaid pipeline diagram, repository layout, toolchain setup,
    and 6-phase roadmap.
  - `.gitignore` — Build and binary artifact exclusions.
  - `PROGRESS.md` — Initialized chronological engineering tracker.

### Verification
- Toolchain check: `/opt/homebrew/opt/llvm/bin/opt --version` → `Homebrew LLVM version 23.1.4`.
- GitHub remote created and linked: `https://github.com/miolini/ironflare.git`.
- Hygiene check: Zero `TODO` markers across committed files.

### Next Task
- **Phase 1.1:** Create the pure LLVM/MLIR `Makefile` verification harness and
  implement the Ring-0 flat bump-pointer arena & dense `i32` SoA term-pool
  primitives in `trusted/kernel/arena.ll` with unit tests verified via
  `llvm-as`, `opt -passes=verify`, and native execution.

---

## 2026-12-09 — Phase 1.1: Ring-0 Flat SoA Arena, Hash-Consed DAG Pool & Build Harness

### Summary
- Implemented `trusted/kernel/arena.ll` in pure LLVM IR:
  - Zero dynamic heap allocation (`malloc`/`free`-free), zero external library
    dependencies, architecture-portable pure `.ll`.
  - 64-byte cache-line-aligned Structure-of-Arrays (SoA) term pool (`65,536`
    nodes, dense `i32` handles) + `131,072`-slot open-addressing hash-consing
    table (`<= 50%` max load factor) with SplitMix64 avalanche hashing.
  - Total static arena footprint: **1.25 MiB** (`1,310,720` bytes).
  - Fail-closed guarantees: returns `-1` on arena capacity overflow, `-2` on
    hash table probe exhaustion, and `0` / `false` on out-of-bounds handle
    accesses.
- Created `Makefile` with `verify-ll`, `verify-mlir`, `test`, `bench`, and
  `clean` targets using Homebrew LLVM 23.1.4 (`llvm-as`, `opt`, `llc`,
  `mlir-opt`, `mlir-translate`).
- Implemented pure LLVM IR unit and full-capacity stress test suite in
  `tests/test_arena.ll` (reset, distinct inserts, hash-consing deduplication,
  SoA field readback, $O(1)$ structural equality, fail-closed OOB checks,
  65,536 unique inserts + 65,536 duplicate lookups + 65,537th overflow check).

### Verification & Measured Benchmark Results
- Command: `make verify && make test && make bench`
- `llvm-as` + `opt -passes=verify`: **PASS** on `trusted/kernel/arena.ll` and
  `tests/test_arena.ll`.
- `build/bin/test_arena`: **PASS** (exit code `0`).
- `/usr/bin/time -l build/bin/test_arena` (65,536 inserts + 65,536 lookups +
  overflow check, arm64 macOS):
  - Wall-clock time: `0.00 s` real (`9,520,798` cycles elapsed, `21,917,697`
    instructions retired).
  - Peak RSS: **2.61 MiB** (`2,736,128` bytes); peak memory footprint:
    **2.27 MiB** (`2,375,944` bytes).

### Next Task
- **Phase 1.2:** Implement the Ring-0 deterministic SHA-256 verification
  receipt emitter (`trusted/kernel/sha256.ll`) and $O(P)$ linear-time flat
  proof-certificate checker kernel (`trusted/kernel/checker.ll`) in pure LLVM
  IR, with NIST SHA-256 test vectors and soundness/tamper rejection tests.

---

## 2026-12-09 — Phase 1.2: Ring-0 SHA-256 Receipt Emitter & O(P) Proof Checker Kernel

### Summary
- Implemented `trusted/kernel/sha256.ll` in pure LLVM IR:
  - FIPS 180-4 deterministic SHA-256 using `@llvm.fshr.i32` (hardware rotate)
    and `@llvm.bswap.i32`/`i64`, zero heap allocation, zero external libs.
- Implemented `trusted/kernel/checker.ll` in pure LLVM IR:
  - $O(P)$ single-pass flat proof-certificate checker over 24-byte dense `i32`
    steps (`%struct.ProofStep`), 15 Ring-0 deduction rules (assumptions,
    reflexivity/symmetry/transitivity, Ring-0 constant evaluation, propositional
    connectives, Modus Ponens, `unchecked_div_exact` safety, shift UB-freedom,
    LLVM hardware-intrinsic overflow-freedom, Profile v2 slice bounds &
    non-null/aligned pointer safety).
  - Strictly fail-closed: rejects forged assumptions, forward/cyclic premise
    references, out-of-bounds term handles, arithmetic UB, and goal mismatches;
    zeroes receipt digest on any failure.
  - Binds verified proof streams cryptographically via Ring-0 `@if_sha256`.
- Added pure LLVM IR tests `tests/test_sha256.ll` (NIST CAVP vectors: empty,
  `"abc"`, 56-byte two-block boundary) and `tests/test_checker.ll` (8 soundness
  & tamper-rejection cases + 10,000-step linear proof throughput test).

### Verification & Measured Benchmark Results
- Command: `make verify && make test && make bench`
- `llvm-as` + `opt -passes=verify`: **PASS** on all 6 `.ll` files.
- `test_arena`, `test_sha256`, `test_checker`: **PASS** (exit code `0`).
- `/usr/bin/time -l build/bin/test_checker` (8 soundness checks + 10,000-step
  $O(P)$ proof verification + 240 KB SHA-256 receipt):
  - Wall-clock: **`0.00 s`** real (`9,845,899` cycles elapsed, `23,150,954`
    instructions retired).
  - Peak RSS: **`2.17 MiB`** (`2,277,376` bytes); peak memory footprint:
    **`1.83 MiB`** (`1,917,192` bytes).

### Next Task
- **Phase 2:** Implement Ring-0 canonical Rust MIR operational semantics in pure
  MLIR: `trusted/semantics/mir_v1.mlir` (Profile v1 scalar arithmetic, checked/
  wrapping/unchecked UB fault semantics, shifts, casts, comparisons) and
  `trusted/semantics/mir_v2.mlir` (Profile v2 slices, arrays, bounds checks,
  raw pointer alignment/provenance, and Tree Borrows permission model), lowered
  via `mlir-opt` + `mlir-translate` and verified with pure IR unit tests.
