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

        # 7. Path-sensitive SwitchInt branch refinement (no manual preconditions!)
        cfg_dir = tmp / "cfg_branch"
        cfg_dir.mkdir()
        (cfg_dir / "lib.rs").write_text(
            "pub fn guarded_div(a: u64, b: u64) -> u64 {\n"
            "    if b == 0 { 0 } else { a / b }\n"
            "}\n"
            "pub unsafe fn guarded_slice(s: &[u64], idx: usize) -> u64 {\n"
            "    if idx < s.len() { *s.get_unchecked(idx) } else { 0 }\n"
            "}\n",
            encoding="utf-8",
        )
        (cfg_dir / "Spec.lean").write_text("-- UB-freedom via CFG branch guards\n", encoding="utf-8")
        req_cfg = {
            "schema_version": 1,
            "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "cfgb", "source_files": ["lib.rs"]},
            "scope": {"kind": "crate"},
            "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]},
        }
        (cfg_dir / "request.json").write_text(json.dumps(req_cfg), encoding="utf-8")
        art_cfg = tmp / "cfg_artifacts"
        r = run([
            str(CARGO_ANNEAL), "verify",
            "--request", str(cfg_dir / "request.json"),
            "--artifacts", str(art_cfg),
            "--replay",
        ])
        assert_eq(r.returncode, 0, f"SwitchInt CFG + --replay failed: {r.stdout}\n{r.stderr}")

        # 8. Out-of-process Ring-0 replay rejects tampered `.ifcert` rule_id!
        cert_file = art_cfg / "guarded_div.ifcert"
        assert cert_file.is_file(), "expected exported .ifcert artifact"
        tampered = bytearray(cert_file.read_bytes())
        tampered[-24] ^= 0xFF  # corrupt rule_id of final proof step
        tampered_path = tmp / "tampered.ifcert"
        tampered_path.write_bytes(bytes(tampered))
        replay_bin = REPO_ROOT / "build" / "bin" / "ironflare-replay"
        r_tamp = run([str(replay_bin), str(tampered_path)])
        assert r_tamp.returncode != 0, "ironflare-replay MUST reject tampered certificate!"

        # 9. `proof.spec_closure` (`spec-surface.golden.json`) valid & fail-closed refutation check
        sc_ok = cfg_dir / "spec-surface.golden.json"
        sc_ok.write_text(json.dumps({"refutations": [], "warnings": []}), encoding="utf-8")
        req_sc = dict(req_cfg)
        req_sc["proof"] = {
            "source_root": ".",
            "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}],
            "spec_closure": "spec-surface.golden.json",
        }
        (cfg_dir / "req_sc.json").write_text(json.dumps(req_sc), encoding="utf-8")
        r = run([str(CARGO_ANNEAL), "verify", "--request", str(cfg_dir / "req_sc.json"), "--format", "json"])
        assert_eq(r.returncode, 0, f"valid spec_closure failed: {r.stdout}\n{r.stderr}")
        assert json.loads(r.stdout)["spec_closure_sha256"] is not None, "spec_closure_sha256 missing"

        sc_ok.write_text(json.dumps({"refutations": ["counterexample_1"], "warnings": []}), encoding="utf-8")
        r = run([str(CARGO_ANNEAL), "verify", "--request", str(cfg_dir / "req_sc.json")])
        assert_eq(r.returncode, 1, "non-empty spec_closure refutations MUST fail closed!")

        # 10. Inter-procedural MIR call inlining + fail-closed recursive cycle detection
        ip_dir = tmp / "interproc"
        ip_dir.mkdir()
        (ip_dir / "lib.rs").write_text(
            "fn helper(x: u64) -> u64 { x + 10 }\n"
            "pub fn caller() -> u64 { let v = helper(32); v }\n"
            "pub fn rec_bad(n: u64) -> u64 { rec_bad(n) }\n",
            encoding="utf-8",
        )
        (ip_dir / "Spec.lean").write_text("-- ensures: result == 42\n", encoding="utf-8")
        req_ip = {
            "schema_version": 1,
            "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "ip", "source_files": ["lib.rs"]},
            "scope": {"kind": "selected_unit", "roots": ["caller"]},
            "proof": {"source_root": ".", "sources": [{"module": "Spec", "path": "Spec.lean", "role": "specification"}]},
        }
        (ip_dir / "req_ip.json").write_text(json.dumps(req_ip), encoding="utf-8")
        r = run([str(CARGO_ANNEAL), "verify", "--request", str(ip_dir / "req_ip.json")])
        assert_eq(r.returncode, 0, f"inter-procedural caller() should verify == 42: {r.stdout}\n{r.stderr}")

        req_rec = dict(req_ip)
        req_rec["scope"] = {"kind": "selected_unit", "roots": ["rec_bad"]}
        (ip_dir / "req_rec.json").write_text(json.dumps(req_rec), encoding="utf-8")
        r = run([str(CARGO_ANNEAL), "verify", "--request", str(ip_dir / "req_rec.json")])
        assert_eq(r.returncode, 2, f"recursive call cycle MUST fail closed (UNSUPPORTED=2): {r.stdout}")

        # 11. Single-process `--batch` mode on `ironflare-core` across multiple IFMR units
        core_bin = REPO_ROOT / "build" / "bin" / "ironflare-core"
        ifmr_files = sorted(art_cfg.glob("*.ifmr"))
        assert len(ifmr_files) >= 2, "expected >= 2 .ifmr artifacts for batch test"
        rb = run([str(core_bin), "--batch", *(str(p) for p in ifmr_files)])
        assert_eq(rb.returncode, 0, f"ironflare-core --batch failed: {rb.stdout}\n{rb.stderr}")
        assert "UNIT=0 STATUS=0" in rb.stdout and "UNIT=1 STATUS=0" in rb.stdout, f"unexpected batch output: {rb.stdout}"

        # 12. Security & soundness regressions: trailing-byte .ifcert malleability, empty argv[1],
        #     path traversal escape, and unresolved extern "C" FFI fail-closed rejection
        malleable = tmp / "trailing.ifcert"
        malleable.write_bytes(cert_file.read_bytes() + b"\x00")
        r_mal = run([str(replay_bin), str(malleable)])
        assert r_mal.returncode != 0, "ironflare-replay MUST reject trailing garbage bytes"

        r_empty = run([str(core_bin), ""])
        assert_eq(r_empty.returncode, 5, "empty argv[1] must fail cleanly with IO_ERR (5)")

        req_esc = dict(req_ip)
        req_esc["compilation"] = {
            "source_root": ".",
            "crate_root": "lib.rs",
            "crate_name": "esc",
            "source_files": ["../outside.rs"],
        }
        (ip_dir / "req_esc.json").write_text(json.dumps(req_esc), encoding="utf-8")
        r_esc = run([str(CARGO_ANNEAL), "verify", "--request", str(ip_dir / "req_esc.json")])
        assert_eq(r_esc.returncode, 2, "path traversal escaping source_root MUST fail closed (exit 2)")

        ffi_dir = tmp / "ffi_bad"
        ffi_dir.mkdir()
        (ffi_dir / "lib.rs").write_text(
            'extern "C" { fn mystery_ffi() -> u64; }\n'
            "pub unsafe fn call_ffi() -> u64 { unsafe { mystery_ffi() } }\n",
            encoding="utf-8",
        )
        req_ffi = {
            "schema_version": 1,
            "compilation": {"source_root": ".", "crate_root": "lib.rs", "crate_name": "ffibad", "source_files": ["lib.rs"]},
            "scope": {"kind": "selected_unit", "roots": ["call_ffi"]},
            "proof": {"source_root": ".", "sources": []},
        }
        (ffi_dir / "request.json").write_text(json.dumps(req_ffi), encoding="utf-8")
        r_ffi = run([str(CARGO_ANNEAL), "verify", "--request", str(ffi_dir / "request.json")])
        assert_eq(r_ffi.returncode, 2, f"unresolved extern C FFI MUST fail closed (UNSUPPORTED=2): {r_ffi.stdout}")

        # 13. `anneal-audit` monotonic TCB & pure-IR boundary audit
        r = run([str(ANNEAL_AUDIT)])
        assert_eq(r.returncode, 0, f"anneal-audit failed: {r.stdout}\n{r.stderr}")

    print("[test] PASS: test_cli_parity (all 23 drop-in google/anneal, CFG, inter-proc, batch, replay, security & spec-closure checks passed)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
