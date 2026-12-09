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
