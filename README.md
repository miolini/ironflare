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

## Roadmap

- **Phase 0 — Repository & Architecture Bootstrap:** Establish `AGENTS.md`,
  `README.md`, `PROGRESS.md`, GitHub repository, and pure LLVM/MLIR build
  verification pipeline.
- **Phase 1 — Ring-0 LLVM IR Foundation:** Flat bump-pointer arena (`i32` SoA
  handles), hash-consed DAG term pool, $O(P)$ linear proof-certificate checker
  kernel, and SHA-256 receipt emitter in pure `.ll`.
- **Phase 2 — Ring-0 MLIR MIR Semantics (Profile v1):** Scalar arithmetic,
  checked/unchecked overflow, division/remainder/shift UB, panics, and
  control-flow semantics in pure `.mlir`, differentially tested against `rustc`
  and `Miri`.
- **Phase 3 — Linear-Time SSA VCGen & Solver Engine:** $O(|V| + |E|)$ passified
  SSA weakest-precondition engine in `.mlir` + branchless SIMD bitvector and
  interval solver in `.ll` emitting Ring-0 checkable certificates.
- **Phase 4 — Profile v2 Memory & Provenance Semantics:** Borrowed slices,
  arrays, bounds checks, and raw-pointer provenance/aliasing model in pure MLIR
  and LLVM IR.
- **Phase 5 — Head-to-Head Benchmark & Audit Suite:** Reproducible latency,
  asymptotic scaling, and peak-RSS benchmarks directly against `google/anneal`
  across scalar, `unsafe`, and large-CFG Rust verification suites.

---

## Documentation

- [AGENTS.md](AGENTS.md) — Engineering mandates, TCB boundaries, and per-task
  commit/push discipline.
- [PROGRESS.md](PROGRESS.md) — Live milestone log, verification receipts, and
  benchmark tracking.
