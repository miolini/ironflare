# Agent Instructions for IronFlare

Read this file completely before modifying any file in IronFlare.

## 1. Mission & Non-Negotiable Mandates

**IronFlare** is a ground-up rewrite of [google/anneal](https://github.com/google/anneal)
(formal verification for safe and `unsafe` Rust programs) in **pure LLVM IR
(`.ll`) and MLIR (`.mlir`)**.

This is a high-stakes performance and systems-verification challenge. Every
design decision must serve two simultaneous goals:

1. **Uncompromising Soundness & Auditable TCB:** Preserve Anneal's core
   assurance architecture—separating *proof search / VC discharge* (untrusted)
   from *proof checking & receipt generation* (minimal Ring-0 TCB)—and fail
   closed on any unsupported Rust MIR construct, arithmetic UB, or invalid
   certificate.
2. **Decisive Victory Over `google/anneal` in Performance & Complexity:**
   Beat `google/anneal` across wall-clock verification time, asymptotic compute
   complexity, and peak memory footprint by eliminating Lean 4 elaboration,
   GC/refcount pointer chasing, and textual `.lean` round-trips in favor of
   SSA-native MLIR lowering and zero-allocation flat-arena LLVM IR kernels.

### The Pure LLVM IR / MLIR Core Rule

- **All verifier logic, semantics, VCGen, solvers, arena allocators, hash
  tables, proof checkers, and cryptographic receipt generators MUST be authored
  in pure MLIR (`.mlir`) and pure LLVM IR (`.ll`).**
- **Zero Python anywhere in IronFlare:** Do not add `.py` files, Python
  shebangs, or Python dependencies anywhere in the repository (`tools/anneal-audit`
  rejects them mechanically).
- Do **not** sneak C, C++, Rust, Lean, or Python implementations into the
  verifier core (`trusted/` or `engine/`).
- POSIX shell scripts (`bash`), `awk`, `jq`, and Makefiles are permitted
  **strictly** in `tools/`, `tests/`, and `benchmarks/` for build orchestration,
  CLI wrapping, differential test harnesses, and benchmark measurement against
  `rustc`, `Miri`, and `google/anneal`.

---

## 2. Architecture & Monotonic Trust Boundaries

IronFlare enforces a strict, monotonic trust hierarchy:

| Zone | Path | Allowed Languages | Trust Level | Responsibilities |
| :--- | :--- | :--- | :--- | :--- |
| **Ring-0 TCB** | `trusted/kernel/` | Pure LLVM IR (`.ll`) | **Trusted (Audited)** | Deterministic proof-certificate checker, flat arena primitives, SHA-256 receipt emitter. Zero heap (`malloc`/`free`), zero unwinding, zero external libs. |
| **Ring-0 Semantics** | `trusted/semantics/` | Pure MLIR (`.mlir`) | **Trusted (Audited)** | Canonical Rust MIR operational semantics (Profile v1 scalar/UB rules, Profile v2 slices/arrays/raw-pointer provenance). |
| **Ring-1 Ingestion** | `trusted/ir/` | Pure MLIR (`.mlir`) / LLVM IR (`.ll`) | **Trusted (Thin)** | Mechanical MIR-to-MLIR schema validation and fail-closed boundary checks. Zero semantic normalization. |
| **Untrusted Engine** | `engine/vcgen/`, `engine/solver/`, `engine/passes/` | Pure MLIR (`.mlir`) / LLVM IR (`.ll`) | **Untrusted** | Linear-time SSA weakest-precondition VCGen, abstract interpretation, bitvector/interval/alias solvers, proof-certificate synthesis. |
| **Verification & Bench** | `tests/`, `benchmarks/`, `tools/` | `.mlir`, `.ll`, `.sh`, `.awk`, `Makefile` | **Untrusted** | Unit tests, differential harnesses (`rustc` / `Miri` / `google/anneal`), complexity and RSS benchmarks. |

**Dependency Rule:** Ring-0 may never depend on Ring-1, `engine/`, `tests/`, or
`tools/`. Ring-1 may only depend on Ring-0. Any bug in `engine/` MUST be
caught by the Ring-0 proof checker (`trusted/kernel/`).

---

## 3. Complexity & Performance Engineering Standards

Every component in `trusted/` and `engine/` must adhere to strict algorithmic
and memory-layout budgets:

1. **Asymptotic Compute Complexity:**
   - **MIR Ingestion & Validation:** $O(N)$ single linear pass over instructions
     and basic blocks.
   - **SSA Weakest-Precondition VCGen:** $O(|V| + |E|)$ linear-time compact VC
     encoding (Flanagan–Saxe / Leino passified SSA form) leveraging MLIR
     dominance and structured regions (`scf` / `cf`)—never exponential path
     enumeration or $O(N^2)$ state-map substitution.
   - **Ring-0 Proof Certificate Checking:** $O(P)$ single-pass linear
     verification over flat proof streams (no backtracking, no unification).
2. **Memory Complexity & Layout:**
   - **$O(N)$ Bounded Flat Arenas:** Pre-allocated contiguous arenas (static or
     `mmap` bump-pointer) with dense 32-bit `i32` node handles instead of 64-bit
     pointers.
   - **Structure-of-Arrays (SoA):** Store opcodes, operand indices, types, and
     provenance flags in parallel contiguous arrays for L1/L2 cache density and
     SIMD vectorization.
   - **Hash-Consed Term Pool:** Interned DAG expression table in flat LLVM IR
     arrays for $O(1)$ structural equality and zero duplicate sub-expressions.
   - **Peak RSS Budget:** Target `< 10 MB` peak RSS on standard crate
     verification workloads (vs. hundreds of MB–GB in Lean 4 / `google/anneal`).
3. **Hardware-Level IR Discipline:**
   - Use LLVM overflow intrinsics (`llvm.sadd.with.overflow.*`,
     `llvm.uadd.with.overflow.*`, `llvm.ssub.with.overflow.*`,
     `llvm.smul.with.overflow.*`) and bit-manipulation intrinsics (`llvm.ctlz`,
     `llvm.cttz`, `llvm.ctpop`) to model Rust UB/overflow semantics branchlessly.
   - Use MLIR `vector` dialect and LLVM IR vector types (`<4 x i64>`,
     `<16 x i8>`) for batch interval propagation, bitvector checks, and SHA-256
     receipt hashing.

---

## 4. Toolchain & Verification Commands

IronFlare targets Homebrew LLVM/MLIR (`LLVM 23+` at `/opt/homebrew/opt/llvm/bin`
on macOS arm64, or `LLVM_BIN` override on Linux/CI).

Always verify every IR artifact before committing:

```sh
export LLVM_BIN="${LLVM_BIN:-/opt/homebrew/opt/llvm/bin}"

# Verify pure LLVM IR syntax, types, and invariants
"$LLVM_BIN/llvm-as" path/to/file.ll -o /dev/null
"$LLVM_BIN/opt" -passes=verify -disable-output path/to/file.ll

# Verify MLIR syntax, dialect invariants, and lowering to LLVM IR
"$LLVM_BIN/mlir-opt" path/to/file.mlir \
  --convert-scf-to-cf \
  --convert-cf-to-llvm \
  --convert-vector-to-llvm \
  --convert-arith-to-llvm \
  --convert-func-to-llvm \
  --finalize-memref-to-llvm \
  --reconcile-unrealized-casts \
  | "$LLVM_BIN/mlir-translate" --mlir-to-llvmir \
  | "$LLVM_BIN/opt" -passes=verify -disable-output
```

Benchmarking must record wall-clock latency, throughput (MIR ops/sec and proof
steps/sec), and peak RSS (`/usr/bin/time -l` on macOS, `/usr/bin/time -v` on
Linux).

---

## 5. Mandatory Per-Task Workflow

After completing **every** task or milestone, you **MUST** execute this exact
closing sequence without exception:

1. **Verify:** Run all IR verifiers (`llvm-as`, `opt -passes=verify`,
   `mlir-opt`), unit tests, differential checks, and relevant benchmarks.
2. **Update `PROGRESS.md`:** Append a concise, structured entry recording:
   - Date/time and task title.
   - Concrete deliverables (files added/modified).
   - Verification and benchmark results (exact commands, pass/fail, latency,
     peak RSS).
   - Immediate next task.
3. **Commit:** Stage all relevant files, verify `git status` and `git diff`,
   and commit with a clear, descriptive message (no `TODO` markers in code or
   commits).
4. **Push:** Push to `origin main` (`git push origin main`) and confirm the
   remote is up to date.

---

## 6. Code Quality & Hygiene Rules

- **No `TODO` markers** in committed source, IR, or commit messages.
- **Deterministic builds & outputs:** Verification receipts and lowered IR must
  be byte-for-byte deterministic across runs.
- **Fail closed:** Any unrecognized opcode, unsupported MIR profile feature,
  arena overflow, or malformed proof step must return a structured error code
  and never silently pass verification.
- **No fabricated benchmarks:** Never report estimated or unmeasured speedups as
  observed results. Clearly distinguish design targets from measured numbers.
