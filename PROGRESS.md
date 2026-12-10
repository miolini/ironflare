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

---

## 2026-12-09 — Phase 2: Ring-0 Canonical Rust MIR Profile v1 & v2 Semantics in Pure MLIR

### Summary
- Implemented `trusted/semantics/mir_v1.mlir` in pure MLIR (`func`, `arith`,
  `cf`):
  - Canonical Profile v1 scalar Rust MIR operational semantics across 8-, 16-,
    32-, and 64-bit signed/unsigned integers (`Add`, `Sub`, `Mul`, `Div`,
    `Rem`, `UncheckedAdd/Sub/Mul`, `UncheckedDivExact`, `UncheckedShl/Shr`,
    bitwise, wrapping arithmetic, and signed/unsigned comparisons).
  - Exact UB/panic fault classification (`FAULT_NONE=0`, `FAULT_PANIC=1`,
    `FAULT_UB_OVERFLOW=2`, `FAULT_UB_DIV_ZERO=3`, `FAULT_UB_DIV_OVERFLOW=4`,
    `FAULT_UB_DIV_INEXACT=5`, `FAULT_UB_SHIFT=6`, fail-closed
    `FAULT_UNSUPPORTED=255`).
- Implemented `trusted/semantics/mir_v2.mlir` in pure MLIR:
  - Profile v2 slice/array bounds & overflow-checked byte-offset evaluation
    (`@if_mir_v2_slice_index`).
  - Raw-pointer dereference validation (`@if_mir_v2_ptr_check`): non-null,
    power-of-two alignment, live allocation provenance (UAF), in-bounds range,
    and Tree Borrows permission enforcement.
  - Pure Tree Borrows state-machine transition automaton
    (`@if_mir_v2_tb_transition`: `Reserved`/`Active`/`Frozen`/`Disabled`).
- Added `tests/test_semantics.ll` (16 Profile v1 & v2 semantic checks) and
  updated `Makefile` with `mlir-opt --finalize-memref-to-llvm` + `pipefail`
  lowering rules.

### Verification & Measured Results
- Command: `make clean && make verify && make test && /usr/bin/time -l build/bin/test_semantics`
- `mlir-opt` + `mlir-translate` + `opt -passes=verify`: **PASS** on
  `mir_v1.mlir` and `mir_v2.mlir`.
- `test_arena`, `test_sha256`, `test_checker`, `test_semantics`: **PASS**.
- `build/bin/test_semantics`: **`0.00 s`** real (`3,867,067` cycles), Peak RSS
  **`1.36 MiB`** (`1,425,408` bytes), peak memory footprint **`1.05 MiB`**.

### Next Task
- **Phase 3:** Implement Ring-1 $O(N)$ MIR bytecode validator
  (`trusted/ir/mir_validate.ll`), Untrusted Engine $O(|V|+|E|)$ linear-time SSA
  VCGen (`engine/vcgen/ssa_wp.mlir`), and pure LLVM IR bitvector/interval/
  provenance solver & proof-certificate synthesizer (`engine/solver/bv_interval.ll`),
  connected end-to-end into the native `build/bin/ironflare-core` verifier binary.

---

## 2026-12-09 — Phase 3: Ring-1 Validator, MLIR SSA VCGen, LLVM IR Solver & Native `ironflare-core`

### Summary
- Implemented `trusted/ir/mir_validate.ll` (Ring-1, pure LLVM IR):
  - $O(N)$ single-pass fail-closed validator for the compact `IFMR` v1 binary
    format (header magic, schema version, Profile v1/v2 gating, local/inst/
    precondition bounds, opcode allowlist, bitwidth validation).
- Implemented `engine/vcgen/ssa_wp.mlir` (Untrusted Engine, pure MLIR):
  - Branchless $O(1)$-per-op unsigned interval transfer functions (`add`,
    `sub`, `mul`, `udiv`) using MLIR `arith.addui_extended` /
    `arith.mului_extended` lowered to hardware instructions.
- Implemented `engine/solver/bv_interval.ll` (Untrusted Engine, pure LLVM IR):
  - Zero-allocation $O(N)$ verification engine combining Ring-1 validation,
    MLIR interval VCGen, Ring-0 MLIR Profile v1/v2 semantics, and Ring-0
    proof-certificate synthesis certified by `@if_check_proof` + `@if_sha256`.
- Implemented `engine/solver/ironflare_main.ll` (pure LLVM IR):
  - Native zero-heap CLI binary `build/bin/ironflare-core <ifmr>` outputting
    `STATUS=<0..4> STEPS=<n> NODES=<n> RECEIPT=<64-hex-sha256>`.
- Added `tests/test_pipeline.ll` covering 8 end-to-end scenarios (`zero()`,
  buggy `zero()`, `unchecked_div_exact` safe & div-by-zero UB, Profile v2
  bounds-checked & unchecked slice indexing, fail-closed Profile v1/v2 gating,
  and a 10,000-op MIR arithmetic chain).

### Verification & Measured Benchmark Results
- Command: `make verify && make core && make test && make bench`
- IR verification: **PASS** on all 11 `.ll` files and 3 `.mlir` files.
- All 5 native test suites (`test_arena`, `test_sha256`, `test_checker`,
  `test_semantics`, `test_pipeline`): **PASS**.
- `/usr/bin/time -l build/bin/test_pipeline` (7 MIR proofs/refutations +
  10,000-op MIR chain + Ring-0 certification):
  - Wall-clock: **`0.00 s`** real (`4,794,548` cycles elapsed, `12,237,239`
    instructions retired).
  - Peak RSS: **`2.36 MiB`** (`2,473,984` bytes); peak memory footprint:
    **`2.02 MiB`** (`2,113,800` bytes).

### Next Task
- **Phase 4:** Implement full drop-in `google/anneal` CLI compatibility layer
  (`tools/cargo-anneal`, `tools/ironflare_mir_extract.py`, `tools/anneal-audit`)
  supporting `verify` (`--request`, `--manifest-path`, `--proof-dir`,
  `--select`, `--receipt-out`, `--format json|human`, `--artifacts`,
  `--overwrite-artifacts`, `--overflow-checks`, `--exclude-trait`, fail-closed
  Cargo config checks, Receipt Schema v3 JSON), `init`, `inspect`, `shard-plan`,
  and `skill`, backed directly by `rustc --emit=mir` and our native
  `build/bin/ironflare-core` pure LLVM IR / MLIR verifier!

---

## 2026-12-09 — Phase 4: Drop-In `cargo-anneal` CLI, `rustc --emit=mir` Capture & `anneal-audit`

### Summary
- Implemented `tools/ironflare_mir_extract.py`:
  - Invokes `rustc --emit=mir` (failing closed on any compiler error),
    mechanically parses Rust MIR function bodies (including `<impl T>::unchecked_*`
    and `<[T]>::get_unchecked` calls, checked/wrapping ops, slice indexing, raw
    pointer dereferences), extracts Anneal `Spec.lean` / inline Rust contracts,
    encodes compact `IFMR` v1 binary buffers, and executes native
    `build/bin/ironflare-core`.
- Implemented `tools/cargo-anneal`:
  - Full drop-in compatibility with `google/anneal`'s CLI (`cargo-anneal` and
    `cargo anneal` subcommand dispatch): `verify` (`--request`, `--manifest-path`,
    `--proof-dir`, `--select`, `--exclude-trait` closed allowlist, `--panic`,
    `--overflow-checks`, `--profile v1|v2`, `--receipt-out` atomic write,
    `--format human|json`, `--artifacts` + `.cargo-anneal-artifacts` marker +
    `--overwrite-artifacts`, fail-closed `Cargo.toml` / `.cargo/config.toml`
    audit, canonical Receipt Schema v3 JSON with Ring-0 SHA-256 digests),
    `init` (`--standalone` / `--profile v1|v2`), `inspect` (`--full-digests`,
    `--diff`), `shard-plan`, and `skill`.
- Implemented `tools/anneal-audit`:
  - Mechanically enforces pure `.ll`/`.mlir` core zones (`trusted/`, `engine/`),
    monotonic Ring-0 dependency boundaries, zero forbidden markers, and full
    LLVM/MLIR IR verification.
- Added `tests/test_cli_parity.py` covering 12 end-to-end drop-in compatibility,
  soundness, UB-detection, determinism, fail-closed config, and audit checks.

### Verification Results
- Command: `make audit && python3 tests/test_cli_parity.py`
- `tools/anneal-audit`: **PASS** (`6 .ll, 3 .mlir`, monotonic Ring-0 intact).
- `tests/test_cli_parity.py`: **PASS** (12/12 checks passed against real `rustc`
  + native `build/bin/ironflare-core`).

### Next Task
- **Phase 5:** Add differential test harness against `rustc -O0` / `rustc -O2`
  (`tests/diff_rustc.py`) and comprehensive asymptotic scaling & resource
  utilization benchmark suite (`benchmarks/bench_scaling.py` measuring $N = 100,
  1000, 10000, 50000$ MIR ops, throughput in ops/sec, wall-clock latency, and
  peak RSS via `/usr/bin/time -l`), and update `README.md` with measured results.

---

## 2026-12-09 — Phase 5: Differential `rustc -O0/-O2` Suite, Scaling Benchmarks & Full Parity

### Summary
- Implemented `tests/diff_rustc.py`:
  - 8 differential verification checks cross-validating IronFlare's pure LLVM
    IR & MLIR verifier against real `rustc -C opt-level=0` and `rustc -C opt-level=2`
    execution (const return, checked add/sub/mul, `wrapping_add` on `u8`,
    checked overflow panic on `u8`, `unchecked_add` overflow UB,
    `unchecked_shl(32)` UB, and wrong specification refutation).
- Refined `tools/ironflare_mir_extract.py` (tuple type bitwidth extraction for
  `(u8, bool)` and typed tuple projection `(_3.0: u64)`) and
  `engine/solver/bv_interval.ll` (exact Ring-0 constant wrapping fast path for
  `wrapping_add`).
- Implemented `benchmarks/bench_scaling.py` measuring asymptotic scaling,
  throughput, CPU cycles, Peak RSS (`/usr/bin/time -l`), and Ring-0 SHA-256
  receipt determinism across $N = 100, 1{,}000, 10{,}000, 50{,}000$ MIR ops.
- Updated `Makefile` (`make all` runs IR verification, native core build,
  `anneal-audit`, all 5 native LLVM/MLIR test suites, drop-in CLI parity suite,
  and `rustc -O0/-O2` differential suite; `make bench` runs scaling + micro
  benchmarks) and `README.md` with measured results.

### Verification & Measured Benchmark Results
- Command: `make clean && make all && make bench`
- `tools/anneal-audit`: **PASS** (`6 .ll, 3 .mlir`, pure IR TCB & monotonic
  Ring-0 verified).
- `tests/diff_rustc.py`: **PASS** (8/8 differential checks vs `rustc -O0/-O2`).
- `benchmarks/bench_scaling.py` (`build/bin/ironflare-core`, arm64 macOS):
  - `N = 100` MIR ops: `3.09 ms` median | `2.08 MiB` Peak RSS | `4.44M` cycles
  - `N = 1,000` MIR ops: `2.70 ms` median | `2.11 MiB` Peak RSS | `4.64M` cycles
  - `N = 10,000` MIR ops: `2.81 ms` median | `3.56M ops/s` | `2.39 MiB` Peak RSS
  - `N = 50,000` MIR ops: `2.96 ms` median | `16.88M ops/s` | `3.61 MiB` Peak RSS
  - Determinism: 100% identical Ring-0 SHA-256 receipt across repeated runs.

### Status
- All 6 phases (Phase 0 through Phase 5) complete, verified, audited, and
  pushed to `origin/main`.

---

## 2026-12-09 — Phase 6: Path-Sensitive CFG Branch Guards, SIMD `<4 x i64>` MLIR VCGen & Standalone Ring-0 Replay Kernel

### Summary
Implemented the top 3 high-impact architectural upgrades:
1. **Path-Sensitive `SwitchInt` CFG Branch Refinement & Ring-0 Rules 16–17:**
   - Extended `trusted/kernel/checker.ll` with `RULE_INTERVAL_SUBSUME (16)` and
     `RULE_LOOP_INVARIANT (17)` (verified in $O(1)$ per step in Ring-0).
   - Extended `tools/ironflare_mir_extract.py` to track basic blocks,
     `PtrMetadata`/`Len` slice-length aliases, and `SwitchInt` branch guards
     (`if b == 0 { 0 } else { a / b }` and `if idx < s.len() { *s.get_unchecked(idx) } else { 0 }`),
     automatically discharging UB obligations with zero manual preconditions.
   - Extended `engine/solver/bv_interval.ll` to propagate verified slice
     element reference safety (`loc_ptr_valid` / `loc_ptr_align`) after
     bounds-checked `MIR_SLICE_INDEX`.
2. **SIMD Vectorized `<4 x i64>` Batch Interval VCGen in Pure MLIR:**
   - Implemented `engine/vcgen/simd_interval.mlir` using MLIR `vector` dialect
     (`vector<4xi64>`, `vector.reduction <or>/<and>`) lowered via
     `--convert-vector-to-llvm` for 4-lane parallel interval addition,
     subtraction, overflow detection, and Profile v2 bounds checking.
   - Added `tests/test_simd_vcgen.ll` verifying all 3 SIMD kernels + 1,000,000
     parallel 64-bit interval propagations.
3. **Standalone Out-of-Process Ring-0 Proof Replay Kernel & `SpecClosure` Check:**
   - Implemented `trusted/kernel/replay_main.ll` (`build/bin/ironflare-replay`),
     linking **only Ring-0** (`arena.o`, `sha256.o`, `checker.o`) with zero
     Ring-1 or `engine/` dependencies, replaying `.ifcert` proof certificates
     independently from scratch.
   - Added `@if_export_cert` to `engine/solver/bv_interval.ll` and optional
     `.ifcert` export to `engine/solver/ironflare_main.ll`.
   - Wired `--replay` and strict `proof.spec_closure` (`spec-surface.golden.json`
     duplicate-free JSON, refutation & fatal warning rejection, SHA-256
     binding) into `tools/cargo-anneal`, and expanded `tests/test_cli_parity.py`
     to 16 end-to-end checks.

### Verification & Measured Benchmark Results
- Command: `make all && /usr/bin/time -l build/bin/test_simd_vcgen`
- `tools/anneal-audit`: **PASS** (`7 .ll, 4 .mlir` core files verified,
  monotonic Ring-0 intact).
- All 8 test suites (`test_arena`, `test_sha256`, `test_checker`,
  `test_semantics`, `test_simd_vcgen`, `test_pipeline`, `test_cli_parity`
  16/16, `diff_rustc` 8/8): **PASS**.
- `build/bin/test_simd_vcgen` (1,000,000 64-bit interval propagations via
  MLIR `vector<4xi64>`):
  - Wall-clock: **`0.00 s`** (`7,245,058` CPU cycles, `16,247,979` instructions
    retired).
  - Peak RSS: **`1.36 MiB`** (`1,425,408` bytes); peak memory footprint:
    **`1.05 MiB`**.

---

## 2026-12-09 — Phase 7: Signed MLIR Domain, Inter-Procedural Call Inlining, Batch Crate Mode & GitHub CI

### Summary
Implemented the next top 3 architectural upgrades:
1. **Signed Two's-Complement Interval Domain in Pure MLIR:**
   - Implemented `engine/vcgen/signed_domain.mlir` (`@if_vcgen_sinterval_add`,
     `@if_vcgen_sinterval_sub`, `@if_vcgen_sinterval_sdiv`) with exact signed
     overflow detection and `INT_MIN / -1` division UB detection across `i8`,
     `i16`, `i32`, `i64`, and `isize`.
   - Wired signedness flags (`flags & 1`) from `tools/ironflare_mir_extract.py`
     through `engine/solver/bv_interval.ll` into `signed_domain.mlir`.
2. **Cycle-Safe Inter-Procedural MIR Call Inlining:**
   - Added `_inline_local_calls` to `tools/ironflare_mir_extract.py` to
     mechanically remap locals and inline intra-crate helper calls (preserving
     `SwitchInt` guards and UB checks) while failing closed (`UNSUPPORTED`) on
     recursive call cycles or depth overflow.
3. **Single-Process Batch Crate Verification & GitHub Actions CI:**
   - Upgraded `engine/solver/ironflare_main.ll` with `--batch <ifmr_0 ... ifmr_k>`
     to verify all functions of a crate inside one zero-heap native process
     invocation (`UNIT=<i> STATUS=... STEPS=... NODES=... RECEIPT=...`).
   - Added `.github/workflows/ci.yml` running `make all` and
     `benchmarks/bench_scaling.py` on every push and PR.

### Verification & Measured Benchmark Results
- Command: `make clean && make all && python3 benchmarks/bench_scaling.py`
- `tools/anneal-audit`: **PASS** (`7 .ll, 5 .mlir` core files verified,
  monotonic Ring-0 intact).
- All 8 test suites: **PASS** (`test_arena`, `test_sha256`, `test_checker`,
  `test_semantics`, `test_simd_vcgen`, `test_pipeline`, `test_cli_parity`
  **19/19**, `diff_rustc` **10/10** including signed `i32` add and `i8::MIN / -1`).
- `benchmarks/bench_scaling.py` (`build/bin/ironflare-core`):
  - `N = 50,000` MIR ops: **`3.44 ms`** median (`14.53M` MIR ops/s), Peak RSS
    **`3.59 MiB`**.

---

## 2026-12-09 — Phase 7.1: Head-to-Head Benchmark Harness & `README.md` Comparison vs. Google's Anneal

### Summary
- Added `benchmarks/bench_vs_anneal.py`: reproducible head-to-head benchmark
  runner across 7 Anneal-parity workloads (scalar `zero()` core-only and
  end-to-end with `rustc`, Profile v2 guarded slice + `ironflare-replay`,
  10-function `--batch` crate, 10k/50k MIR op chains, and 1M-interval SIMD
  batch VCGen), with automatic side-by-side upstream execution via
  `GOOGLE_ANNEAL_BIN` on x86-64 Linux hosts.
- Updated `README.md` with exact measured IronFlare results and a transparent,
  source-anchored comparison against `google/anneal` (`docs/alpha.md`,
  `skills/proof-scaling/SKILL.md`, `ci/anneal-lean-run`).

### Verification & Measured Results
- Command: `python3 benchmarks/bench_vs_anneal.py`
- Scalar `zero()` core-only: **`3.20 ms`** | **`2.06 MiB` Peak RSS**
- Scalar `zero()` end-to-end (`rustc` + CLI): **`139.82 ms`** | **`82.09 MiB` Peak RSS**
- Profile v2 out-of-process Ring-0 replay: **`3.33 ms`** | **`1.97 MiB` Peak RSS**
- 10-function crate `--batch`: **`2.99 ms`** | **`2.06 MiB` Peak RSS**
- 50,000 MIR ops: **`3.77 ms`** | **`3.59 MiB` Peak RSS**
- 1,000,000 SIMD `<4 x i64>` intervals: **`3.28 ms`** | **`1.34 MiB` Peak RSS**

---

## 2026-12-09 — Phase 7.2: Security, Soundness, Portability & Documentation Bug Hunt

### Bugs Found & Resolved (9 Total)
1. **Linux Portability (`engine/solver/ironflare_main.ll`):** Replaced macOS-only
   `open(..., 1537, 420)` flags (`O_WRONLY|O_CREAT|O_TRUNC` differs on Linux)
   with portable ISO C `fopen(..., "wb")` / `fwrite` / `fclose`.
2. **Buffer Overread on Empty `argv[1]` (`engine/solver/ironflare_main.ll`):**
   Guarded loading `argv[1][1]` behind `argv[1][0] == '-'` to eliminate
   1-byte past-end read when `argv[1]` is `""`.
3. **Signed Subtraction Soundness (`engine/solver/bv_interval.ll`):**
   Dispatched `op_sub_chk` and `op_sub_unchk` to MLIR `@if_vcgen_sinterval_sub`
   when `flags & 1` (signed), catching `i8::MIN - 1` signed underflow.
4. **Tree Borrows Fail-Closed State (`trusted/semantics/mir_v2.mlir`):**
   Removed redundant `andi` and forced out-of-range states (`> 3`) to fail
   closed to `Disabled (3)`.
5. **Ring-0 `RULE_PTR_SAFE` Allocation Binding (`trusted/kernel/checker.ll`):**
   Enforced `prem0.rhs == concl.rhs` (`len == alloc`) so a bounds proof for a
   smaller allocation can never certify a larger allocation.
6. **Certificate Trailing-Byte Malleability (`trusted/kernel/replay_main.ll`):**
   Tightened certificate size check from `tot >= need` to exact `tot == need`.
7. **Path Traversal Guard (`tools/cargo-anneal`):** Enforced
   `is_relative_to(source_root)` / `is_relative_to(proof_root)` on all
   `source_files`, `proof.sources`, and `proof.spec_closure` paths (fail-closed
   exit `2`).
8. **Unresolved External / FFI Call Fail-Open (`tools/ironflare_mir_extract.py`):**
   Changed `_inline_local_calls` to fail closed (`UNSUPPORTED`) when calling
   unresolved `extern "C"` / external functions instead of skipping them.
9. **Documentation Drift (`README.md`, `AGENTS.md`):** Updated `README.md`
   repository layout and completed Phases 6–7 roadmap, and added
   `--convert-vector-to-llvm` to `AGENTS.md` §4 MLIR verification command.

### Verification
- Command: `make clean && make all`
- `tools/anneal-audit`: **PASS** (`7 .ll, 5 .mlir`).
- `test_cli_parity.py`: **PASS** (**23/23** checks including all new security
  & soundness regressions).
- `diff_rustc.py`: **PASS** (**11/11** checks including `signed_sub_underflow`).

---

## 2026-12-09 — Phase 7.3: Second-Pass Deep Bug Hunt (6 Edge-Case & Soundness Fixes)

### Bugs Found & Resolved (6 Total)
1. **SIGFPE / `i64::MIN / -1` Guard (`engine/vcgen/signed_domain.mlir`):**
   Tightened `INT_MIN` check from `a_lo == min_s` to `(a_lo <=s min_s && a_hi >=s min_s) || (a_lo == i64::MIN)` so unconstrained or wide intervals can never trigger hardware `divsi` UB/SIGFPE.
2. **Signed Remainder `INT_MIN % -1` UB (`engine/solver/bv_interval.ll`):**
   Dispatched signed `op_rem` through `@if_vcgen_sinterval_sdiv` fault checks so `i8::MIN % -1` is soundly rejected instead of passing as unsigned non-zero.
3. **Signed Right Shift (`ashr` vs `lshr`) (`engine/solver/bv_interval.ll`):**
   Switched signed `op_shr` to exact 4-corner `ashr` arithmetic right shift (so `-16i32 >> 2 == -4` instead of logical zero-fill).
4. **Ring-1 Header Validation (`trusted/ir/mir_validate.ll`):**
   Enforced `overflow_checks <= 1` and `spec_kind <= 3` in Ring-1 validation (fail-closed before engine dispatch).
5. **Negative Spec Constant Parsing (`tools/ironflare_mir_extract.py`):**
   Extended `apply_specs_from_text` to parse negative integer postconditions (`-?\d+`) in two's-complement 64-bit encoding.
6. **Symmetric `SwitchInt` Zero Guards (`tools/ironflare_mir_extract.py`):**
   Handled reversed operand comparisons (`0 == b`, `0 != b`) symmetrically in `SwitchInt` branch refinement, and synced `README.md` test counts.

### Verification
- Command: `make clean && make all`
- `tools/anneal-audit`: **PASS** (`7 .ll, 5 .mlir`).
- `test_cli_parity.py`: **23/23 PASS**.
- `diff_rustc.py`: **14/14 PASS** (added `signed_rem_min_overflow`,
  `signed_ashr_neg`, and `reversed_zero_guard`).

---

## 2026-12-09 — Phase 8: Complete Python Elimination (100% Pure LLVM IR, MLIR, Bash, AWK & jq)

### Summary
- Removed **all** Python files and dependencies from the entire repository
  (`tools/ironflare_mir_extract.py`, `tests/test_cli_parity.py`,
  `tests/diff_rustc.py`, `benchmarks/bench_scaling.py`,
  `benchmarks/bench_vs_anneal.py`, `tools/__pycache__`).
- Implemented native LLVM IR binary packer & benchmark generator
  `tools/ifmr_pack.ll` (`build/bin/ifmr-pack`) supporting both text-to-IFMR
  packing and `--chain <N> <out.ifmr>` generation in < 1 ms.
- Rewrote all tooling, tests, and benchmarks in pure POSIX `bash` / `awk` / `jq`:
  - `tools/mir_extract.awk` — Mechanical `rustc --emit=mir` parser, `SwitchInt`
    branch-guard extractor, cycle-safe inter-procedural inliner, and spec parser.
  - `tools/cargo-anneal` — Drop-in `cargo-anneal` / `cargo anneal` CLI in pure
    `bash` + `jq`.
  - `tools/anneal-audit` — Pure `bash` TCB auditor now mechanically enforcing
    **zero Python** (forbidding `*.py`, `*.pyc`, `__pycache__`, and Python
    shebangs across the entire repository).
  - `tests/test_cli_parity.sh` (23 checks), `tests/diff_rustc.sh` (14 checks),
    `benchmarks/bench_scaling.sh`, and `benchmarks/bench_vs_anneal.sh`.
- Updated `AGENTS.md`, `Makefile`, `.gitignore`, `.github/workflows/ci.yml`,
  and `README.md` to codify the zero-Python mandate.

### Verification
- Command: `make all && bash benchmarks/bench_vs_anneal.sh`
- `tools/anneal-audit`: **PASS** (`7 .ll, 5 .mlir`, monotonic Ring-0 intact,
  **zero Python**).
- `tests/test_cli_parity.sh`: **23/23 PASS**.
- `tests/diff_rustc.sh`: **14/14 PASS**.
- `benchmarks/bench_vs_anneal.sh`: **PASS** (`50,000` MIR ops in `0.00 s` /
  `6.56M` cycles, `3.69 MiB` Peak RSS).

---

## 2026-12-09 — Phase 9: Tristate Known-Bits (`tnum`) Domain, Loop Widening & Native Receipt v3 Emitter

### Summary
Implemented all 3 proposed high-impact features in pure MLIR & LLVM IR (zero Python):
1. **Tristate Known-Bits (`tnum`) + Interval Reduced-Product Domain:**
   - Implemented `engine/vcgen/tnum_domain.mlir` (`@if_tnum_and`, `@if_tnum_or`,
     `@if_tnum_xor`, `@if_tnum_shl`, `@if_tnum_lshr`, `@if_tnum_add`,
     `@if_tnum_tighten_interval`) in pure MLIR.
   - Added Ring-0 `RULE_TNUM_FACT (18)` to `trusted/kernel/checker.ll` (checks
     `val & mask == 0`, non-zero certification, and upper-bound certification).
   - Wired parallel SoA `loc_tnum_v` / `loc_tnum_m` tables and `MIR_BITAND` /
     `MIR_BITOR` / `MIR_BITXOR` into `trusted/ir/mir_validate.ll`,
     `engine/solver/bv_interval.ll`, and `tools/mir_extract.awk`.
2. **Automated Loop Widening & Inductive Invariant Certification:**
   - Implemented `engine/solver/loop_fixpoint.ll` (`@if_loop_widen_u`,
     `@if_loop_converged`) in pure LLVM IR.
   - Added CFG back-edge detection (`MIR_LOOP_HEADER=25`, `MIR_LOOP_BACKEDGE=26`)
     to `tools/mir_extract.awk` and `trusted/ir/mir_validate.ll`, discharging
     loop invariants via Ring-0 `RULE_LOOP_INVARIANT (17)` in `bv_interval.ll`.
3. **Native Pure-LLVM-IR Receipt Schema v3 Emitter & Ring-0 SHA-256 Utility:**
   - Implemented `tools/receipt_emit.ll` (`build/bin/ironflare-receipt`, linked
     directly with Ring-0 `sha256.o`) for zero-fork Ring-0 file hashing
     (`--sha256-file`) and native Receipt Schema v3 JSON emission (`--emit`),
     integrated directly into `tools/cargo-anneal`.

### Verification & Measured Results
- Command: `make clean && make all && bash benchmarks/bench_vs_anneal.sh`
- `tools/anneal-audit`: **PASS** (`8 .ll, 6 .mlir`, monotonic Ring-0 intact,
  zero Python).
- All 7 native LLVM/MLIR unit test suites (including new `test_tnum_loop`): **PASS**.
- `tests/test_cli_parity.sh`: **23/23 PASS**.
- `tests/diff_rustc.sh`: **17/17 PASS** (added `tnum_div_nonzero`: `a / (b | 1)`,
  `tnum_mask_bounds`: `(x & 7) + 100 in [100, 107]`, and `loop_while_safe`).
- `benchmarks/bench_vs_anneal.sh`: `50,000` MIR ops in `0.00 s` (`6.29M` cycles,
  `3.73 MiB` Peak RSS); end-to-end CLI `0.22 s` (down from `0.26 s`).

---

## 2026-12-09 — Phase 10: Real Multi-Iteration Loop Widening, `tnum` Shift Divisibility & Ring-0 `--sha256-str`

### Summary
Implemented all 3 proposed improvements in pure LLVM IR & MLIR (zero Python):
1. **Real Multi-Iteration Bourdoncle Loop Widening Fixpoint (`engine/solver/bv_interval.ll`, `tools/mir_extract.awk`):**
   - `tools/mir_extract.awk` records exact basic-block start indices and emits
     `MIR_LOOP_BACKEDGE (26)` targeting the loop header instruction index.
   - `bv_interval.ll` tracks per-local bitwidths (`@loc_bits_arr`), widens
     induction variables via `@if_loop_widen_u` on pass 1, re-executes the loop
     body at the widened fixpoint (soundly catching multi-iteration `u8`
     overflow `s = s + 10`!), and certifies converged loops via Ring-0
     `RULE_LOOP_INVARIANT (17)` on pass 2.
2. **`tnum` Left-Shift Propagation & Power-of-Two `unchecked_div_exact` Discharge (`engine/solver/bv_interval.ll`):**
   - Propagates tristate known-bits through `op_shl` via MLIR `@if_tnum_shl` +
     `@if_tnum_tighten_interval`.
   - Automatically discharges `unchecked_div_exact(x, 2^k)` whenever `x`'s
     `tnum` proves `((v | m) & (2^k - 1)) == 0` (e.g., `unchecked_div_exact(x << 3, 8)`).
3. **Ring-0 Native `--sha256-str` (`tools/receipt_emit.ll`, `tools/cargo-anneal`):**
   - Added `--sha256-str <string>` to `build/bin/ironflare-receipt` using Ring-0
     `@if_sha256` and wired `sha256_str()` in `tools/cargo-anneal` to use it
     directly, removing the remaining `shasum` subprocess fork.

### Verification & Measured Results
- Command: `make clean && make all && bash benchmarks/bench_vs_anneal.sh`
- `tools/anneal-audit`: **PASS** (`8 .ll, 6 .mlir`, monotonic Ring-0 intact,
  zero Python).
- `test_pipeline`: **PASS** (added Test 9 `unchecked_div_exact(x << 3, 8)`).
- `tests/test_cli_parity.sh`: **24/24 PASS** (added NIST `"abc"` check on
  `ironflare-receipt --sha256-str`).
- `tests/diff_rustc.sh`: **18/18 PASS** (added `loop_while_overflow_u8` caught
  soundly by multi-iteration loop widening).
- `benchmarks/bench_vs_anneal.sh`: end-to-end CLI **`0.21 s`**; `50,000` MIR
  ops **`0.00 s`** (`6.67M` cycles, `3.75 MiB` Peak RSS).

---

## 2026-12-09 — Phase 11: Per-Edge Dirty-Local Loop Widening, `tnum_add` Propagation & Single-Process `--batch` CLI

### Summary
Implemented all 3 proposed improvements in pure LLVM IR & MLIR (zero Python):
1. **Per-Edge Dirty-Local Loop Widening (`engine/solver/bv_interval.ll`):**
   - Replaced scalar `@loop_pass_cnt` with a per-backedge visited bitmap
     (`@loop_edge_vis`, 64 KB static) and per-local mutation tracking
     (`@loc_dirty`), supporting nested and sequential loops while preserving
     loop-invariant constants (verified by `loop_invariant_const`: `let k: u8 = 10; while i < n { out = k + 5; ... }`)
     and still catching multi-iteration overflow (`loop_while_overflow_u8`).
2. **Exact Width-Masked `tnum_add` Propagation (`engine/solver/bv_interval.ll`):**
   - Wired MLIR `@if_tnum_add` + width masking (`8/16/32/64`) +
     `@if_tnum_tighten_interval` into `op_add_store`, preserving bit-level
     alignment and parity through addition (verified by `tnum_add_odd_div`:
     `a / ((b & 14) + 1)` with zero preconditions, plus exact `u8` wrapping
     compatibility on `wrapping_add_u8`).
3. **Single-Process `--batch` Crate Fast Path (`tools/cargo-anneal`):**
   - Upgraded `tools/cargo-anneal verify` to invoke `build/bin/ironflare-core --batch`
     in a single zero-heap OS process on multi-function crates, verified on a
     5-function crate in `tests/test_cli_parity.sh`.

### Verification & Measured Results
- Command: `make all && bash benchmarks/bench_vs_anneal.sh`
- `tools/anneal-audit`: **PASS** (`8 .ll, 6 .mlir`, monotonic Ring-0 intact,
  zero Python).
- All 7 native LLVM/MLIR unit test suites: **PASS**.
- `tests/test_cli_parity.sh`: **25/25 PASS** (added 5-function crate `--batch`
  fast-path test).
- `tests/diff_rustc.sh`: **20/20 PASS** (added `tnum_add_odd_div` and
  `loop_invariant_const`).
- `benchmarks/bench_vs_anneal.sh`: `10`-function crate `--batch` in `0.00 s`
  (`2.28 MiB` Peak RSS); `50,000` MIR ops in `0.01 s` (`3.81 MiB` Peak RSS).
