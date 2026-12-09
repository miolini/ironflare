#!/usr/bin/env python3
"""End-to-End Drop-In `google/anneal` CLI Parity & Soundness Test Suite.

Exercises real `rustc --emit=mir` compilation + IronFlare's pure LLVM IR & MLIR
native verifier (`build/bin/ironflare-core`) via `tools/cargo-anneal` and
`tools/anneal-audit`.
"""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CARGO_ANNEAL = REPO_ROOT / "tools" / "cargo-anneal"
ANNEAL_AUDIT = REPO_ROOT / "tools" / "anneal-audit"


def run(cmd: list[str]) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True)


def assert_eq(actual, expected, msg: str) -> None:
    if actual != expected:
        raise AssertionError(f"{msg}: expected {expected!r}, got {actual!r}")


def main() -> int:
    with tempfile.TemporaryDirectory(prefix="ironflare-parity-") as td:
        tmp = Path(td)

        # 1. `init --standalone` + `verify --request` (Anneal's flagship scalar fixture)
        scalar_dir = tmp / "scalar"
        r = run([str(CARGO_ANNEAL), "init", "--standalone", "--proof-dir", str(scalar_dir)])
        assert_eq(r.returncode, 0, f"init --standalone failed: {r.stderr}")

        rcpt1 = tmp / "rcpt1.json"
        r = run([
            str(CARGO_ANNEAL), "verify",
            "--request", str(scalar_dir / "request.json"),
            "--receipt-out", str(rcpt1),
            "--format", "json",
        ])
        assert_eq(r.returncode, 0, f"verify scalar failed: {r.stdout}\n{r.stderr}")
        j1 = json.loads(r.stdout)
        assert_eq(j1["schema_version"], 3, "receipt schema version")
        assert_eq(j1["verdict"], "selected_unit_verified", "scalar verdict")
        assert_eq(j1["engine"], "ironflare-llvm-mlir", "engine identifier")
        assert len(j1["proof_receipt_sha256"]) == 64, "64-hex SHA-256 digest"

        # 2. Determinism check: second run produces identical SHA-256 receipt digest
        rcpt2 = tmp / "rcpt2.json"
        r = run([
            str(CARGO_ANNEAL), "anneal", "verify",
            "--request", str(scalar_dir / "request.json"),
            "--receipt-out", str(rcpt2),
        ])
        assert_eq(r.returncode, 0, "cargo anneal invocation failed")
        r = run([str(CARGO_ANNEAL), "inspect", str(rcpt1), "--full-digests", "--diff", str(rcpt2)])
        assert_eq(r.returncode, 0, f"inspect --diff determinism failed: {r.stdout}")

        # 3. Mutate `zero()` to return 1 -> MUST fail with exit code 1
        (scalar_dir / "lib.rs").write_text("pub fn zero() -> u64 { 1 }\n", encoding="utf-8")
        r = run([str(CARGO_ANNEAL), "verify", "--request", str(scalar_dir / "request.json")])
        assert_eq(r.returncode, 1, f"buggy zero() must fail: {r.stdout}")

        # 4. Unsafe Rust `unchecked_add` & division: safe with preconditions vs UB without
        unsafe_dir = tmp / "unsafe_div"
        unsafe_dir.mkdir()
        (unsafe_dir / "lib.rs").write_text(
            "pub unsafe fn safe_div_add(num: usize, den: usize) -> usize {\n"
            "    let q = num / den;\n"
            "    unsafe { q.unchecked_add(1) }\n"
            "}\n"
            "pub fn bad_shift_ub() -> usize {\n"
            "    unsafe { 1usize.unchecked_shl(64) }\n"
            "}\n",
            encoding="utf-8",
        )
        (unsafe_dir / "Spec.lean").write_text(
            "-- requires: 0 <= num <= 1000\n-- requires: 1 <= den <= 100\n",
            encoding="utf-8",
        )
        req_safe = {
            "schema_version": 1,
            "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "udiv", "source_files": ["lib.rs"]},
            "scope": {"kind": "selected_unit", "roots": ["safe_div_add"]},
            "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]},
        }
        (unsafe_dir / "req_safe.json").write_text(json.dumps(req_safe), encoding="utf-8")
        r = run([str(CARGO_ANNEAL), "verify", "--request", str(unsafe_dir / "req_safe.json")])
        assert_eq(r.returncode, 0, f"safe_div_add should verify: {r.stdout}\n{r.stderr}")

        req_bad = dict(req_safe)
        req_bad["scope"] = {"kind": "selected_unit", "roots": ["bad_shift_ub"]}
        (unsafe_dir / "req_bad.json").write_text(json.dumps(req_bad), encoding="utf-8")
        r = run([str(CARGO_ANNEAL), "verify", "--request", str(unsafe_dir / "req_bad.json")])
        assert_eq(r.returncode, 1, f"bad_shift_ub MUST fail UB check: {r.stdout}")

        # 5. Cargo `--manifest-path` whole-crate verification + fail-closed Cargo config checks
        pkg_dir = tmp / "my_crate"
        (pkg_dir / "src").mkdir(parents=True)
        (pkg_dir / "Cargo.toml").write_text('[package]\nname = "my_crate"\nversion = "0.1.0"\nedition = "2021"\n', encoding="utf-8")
        (pkg_dir / "src" / "lib.rs").write_text("pub fn id_const() -> u64 { 42 }\n", encoding="utf-8")
        proof_dir = pkg_dir / "proofs"
        r = run([str(CARGO_ANNEAL), "init", "--proof-dir", str(proof_dir), "--profile", "v1"])
        assert_eq(r.returncode, 0, "init --profile v1 failed")

        art_dir = tmp / "artifacts"
        r = run([
            str(CARGO_ANNEAL), "verify",
            "--manifest-path", str(pkg_dir / "Cargo.toml"),
            "--proof-dir", str(proof_dir),
            "--artifacts", str(art_dir),
        ])
        assert_eq(r.returncode, 0, f"--manifest-path verify failed: {r.stdout}\n{r.stderr}")
        assert (art_dir / ".cargo-anneal-artifacts").is_file(), "artifacts marker missing"
        assert (art_dir / "result.json").is_file(), "artifacts result.json missing"

        # Refuses overwrite without --overwrite-artifacts
        r = run([
            str(CARGO_ANNEAL), "verify",
            "--manifest-path", str(pkg_dir / "Cargo.toml"),
            "--proof-dir", str(proof_dir),
            "--artifacts", str(art_dir),
        ])
        assert_eq(r.returncode, 2, "must refuse existing --artifacts without --overwrite-artifacts")

        # Succeeds with --overwrite-artifacts
        r = run([
            str(CARGO_ANNEAL), "verify",
            "--manifest-path", str(pkg_dir / "Cargo.toml"),
            "--proof-dir", str(proof_dir),
            "--artifacts", str(art_dir),
            "--overwrite-artifacts",
        ])
        assert_eq(r.returncode, 0, "overwrite-artifacts failed")

        # Fail-closed on disallowed `.cargo/config.toml` `[build]` table
        (pkg_dir / ".cargo").mkdir()
        (pkg_dir / ".cargo" / "config.toml").write_text("[build]\nrustflags = []\n", encoding="utf-8")
        r = run([
            str(CARGO_ANNEAL), "verify",
            "--manifest-path", str(pkg_dir / "Cargo.toml"),
            "--proof-dir", str(proof_dir),
        ])
        assert_eq(r.returncode, 2, "must fail closed on disallowed .cargo/config.toml [build]")

        # 6. `shard-plan` & `skill` subcommands
        shards_out = tmp / "anneal-shards.json"
        r = run([str(CARGO_ANNEAL), "shard-plan", "--request", str(unsafe_dir / "req_safe.json"), "--out", str(shards_out)])
        assert_eq(r.returncode, 0, f"shard-plan failed: {r.stderr}")
        shards = json.loads(shards_out.read_text(encoding="utf-8"))
        assert len(shards["shards"]) >= 2, "expected at least 2 shards"

        r = run([str(CARGO_ANNEAL), "skill", "list"])
        assert_eq(r.returncode, 0, "skill list failed")
        r = run([str(CARGO_ANNEAL), "skill", "--example", "--profile", "v2"])
        assert_eq(r.returncode, 0, "skill --example failed")

        # 7. `anneal-audit` monotonic TCB & pure-IR boundary audit
        r = run([str(ANNEAL_AUDIT)])
        assert_eq(r.returncode, 0, f"anneal-audit failed: {r.stdout}\n{r.stderr}")

    print("[test] PASS: test_cli_parity (all 12 drop-in google/anneal compatibility & audit checks passed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
