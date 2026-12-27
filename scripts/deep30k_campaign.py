#!/usr/bin/env python3
"""Deep30K Round 2 framework CLI: offline prepare/verify, authorized preflight, guarded formal run."""
from __future__ import annotations

import argparse
import json
import sys
import time
from pathlib import Path
from typing import Any

from deep30k import audit as audit_mod
from deep30k import authorization as auth_mod
from deep30k import manifest as manifest_mod
from deep30k import model, runner as runner_mod, selftest as selftest_mod

REPO = Path(__file__).resolve().parents[1]
CUE_BIN = r"C:\Users\85953\.gemini\antigravity\brain\50579cea-378a-4660-8df5-dc665084defa\scratch\cue-v0.12.1\cue.exe"
CUESMITH_BIN = str(REPO / "_build/native/release/build/cmd/cuesmith/cuesmith.exe")
DEFAULT_OLD_MANIFEST = str(auth_mod.DEFAULT_HISTORICAL_MANIFEST)


def _git_head() -> str:
    import subprocess

    r = subprocess.run(
        ["git", "rev-parse", "HEAD"], cwd=str(REPO), capture_output=True, text=True,
        encoding="utf-8", errors="replace",
    )
    return r.stdout.strip() if r.returncode == 0 else "UNKNOWN"


def _write_json(path: Path, obj: Any, *, overwrite: bool = True) -> None:
    if path.exists() and not overwrite:
        raise FileExistsError(f"refusing to overwrite {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")


def cmd_self_test(args) -> int:
    report = selftest_mod.run_selftest()
    if args.report:
        _write_json(Path(args.report), report)
    print(json.dumps({"total": report["total"], "passed": report["passed"], "failed": report["failed"]}, ensure_ascii=False))
    return 0 if report["failed"] == 0 else 1


def cmd_prepare(args) -> int:
    if args.campaign != model.CAMPAIGN_VERSION:
        raise SystemExit(f"prepare requires --campaign {model.CAMPAIGN_VERSION}")
    if int(args.seed) != model.MASTER_SEED:
        raise SystemExit(f"prepare requires formal seed {model.MASTER_SEED}")
    if int(args.count) != model.TOTAL:
        raise SystemExit(f"prepare requires --count {model.TOTAL}")
    output = Path(args.output)
    if output.exists():
        raise SystemExit(f"refusing to overwrite existing frozen manifest: {output}")
    exclude = Path(args.exclude_manifest)
    t0 = time.monotonic()
    cases_a, meta_a = manifest_mod.generate_campaign(
        master_seed=int(args.seed), total=int(args.count), exclude_manifest=exclude,
    )
    digest_a = manifest_mod.cases_digest(cases_a)
    t1 = time.monotonic()
    cases_b, meta_b = manifest_mod.generate_campaign(
        master_seed=int(args.seed), total=int(args.count), exclude_manifest=exclude,
    )
    digest_b = manifest_mod.cases_digest(cases_b)
    if digest_a != digest_b:
        raise SystemExit("determinism proof failed: two independent generations differ")
    if len(cases_a) != len(cases_b):
        raise SystemExit("determinism count mismatch")
    for a, b in zip(cases_a, cases_b):
        for key in (
            "id", "seed", "slot", "attempt", "files", "inputs", "mode", "features",
            "execution_fingerprint", "normalized_fingerprint",
            "semantic_core_fingerprint", "dependency_shape_fingerprint",
        ):
            if a.get(key) != b.get(key):
                raise SystemExit(f"determinism field mismatch {a.get('id')} {key}")
    manifest = manifest_mod.build_manifest(
        cases_a, meta_a, master_seed=int(args.seed), baseline_head=_git_head(),
        campaign_version=model.CAMPAIGN_VERSION, old_manifest_path=exclude,
    )
    written = manifest_mod.write_frozen_manifest(output, manifest)
    verify = manifest_mod.verify_manifest(output)
    if not verify["valid"]:
        raise SystemExit("new frozen manifest failed verification: " + json.dumps(verify["errors"]))
    determinism = {
        "double_generation": True,
        "first_digest": digest_a,
        "second_digest": digest_b,
        "equal": digest_a == digest_b,
        "first_elapsed_seconds": round(t1 - t0, 3),
        "second_elapsed_seconds": round(time.monotonic() - t1, 3),
        "all_ids_inputs_seeds_slots_attempts_fingerprints_equal": True,
    }
    parent = output.parent
    _write_json(parent / "coverage.json", manifest["coverage"], overwrite=False)
    _write_json(parent / "determinism.json", determinism, overwrite=False)
    checksums = {
        "manifest": written,
        "coverage_sha256": manifest_mod.sha256_file(parent / "coverage.json"),
        "determinism_sha256": manifest_mod.sha256_file(parent / "determinism.json"),
        "old_manifest_sha256": manifest["old_manifest_sha256"],
        "generator_sha256": manifest["generator_sha256"],
    }
    _write_json(parent / "checksums.json", checksums, overwrite=False)
    cov = manifest["coverage"]
    summary = {
        "schema": "cuesmith-deep30k-prepare-summary-v2",
        "manifest": written,
        "verification": verify,
        "determinism": determinism,
        "coverage_summary": {
            "total_cases": cov["total_cases"],
            "group_quota_actual": cov["group_quota_actual"],
            "group_quotas_exact": cov["group_quotas_exact"],
            "family_quotas_exact": cov["family_quotas_exact"],
            "complexity_actual": cov["complexity_actual"],
            "complexity_exact": cov["complexity_exact"],
            "execution_fingerprint_count": cov["execution_fingerprint_count"],
            "normalized_fingerprint_count": cov["normalized_fingerprint_count"],
            "unique_semantic_cores": cov["unique_semantic_cores"],
            "authorized_pair_core_duplicates": cov["authorized_pair_core_duplicates"],
            "unauthorized_core_duplicates": cov["unauthorized_core_duplicates"],
            "unique_dependency_shapes": cov["unique_dependency_shapes"],
            "max_shape_density": cov["max_shape_density"],
            "unrelated_scaffold_count": cov["unrelated_scaffold_count"],
            "binding_identity_mismatch": cov["binding_identity_mismatch"],
            "generator_invalid": cov["generator_invalid"],
            "historical_core_audit_coverage": cov["historical_core_audit_coverage"],
            "positive_intent_ratio": cov["positive_intent_ratio"],
            "new_vs_old_execution_fingerprint_intersection_count": cov["new_vs_old_execution_fingerprint_intersection_count"],
            "new_vs_old_normalized_fingerprint_intersection_count": cov["new_vs_old_normalized_fingerprint_intersection_count"],
            "new_vs_old_core_fingerprint_intersection_count": cov["new_vs_old_core_fingerprint_intersection_count"],
            "retry_stats": cov["retry_stats"],
        },
        "formal_cases_generated": manifest["count"],
        "formal_cases_executed": 0,
        "production_code_changed": False,
        "commit_created": False,
        "push_performed": False,
    }
    _write_json(parent / "prepare_summary.json", summary, overwrite=False)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0


def cmd_verify(args) -> int:
    report = manifest_mod.verify_manifest(Path(args.manifest))
    if args.report:
        _write_json(Path(args.report), report)
    print(json.dumps(report, ensure_ascii=False, indent=2))
    return 0 if report["valid"] else 1


def _audit_summary(report):
    return {key: report[key] for key in (
        "audit_integrity_valid", "oracle_relations_valid", "relations_decidable",
        "expected_pairs", "relation_matches", "candidate_relation_unavailable",
        "candidate_relation_violations", "semantic_blocking_counts",
        "diagnostic_identity_failures", "campaign_semantic_pass",
    )}


def cmd_preflight(args) -> int:
    seed = int(args.seed)
    count = int(args.count)
    if seed == model.MASTER_SEED:
        raise SystemExit("preflight refuses formal seed")
    if not (1 <= count <= model.PREFLIGHT_MAX):
        raise SystemExit(f"preflight count must be <= {model.PREFLIGHT_MAX}")
    if not args.expected_formal_sha256:
        raise SystemExit("preflight requires --expected-formal-sha256")
    work_dir = Path(args.work_dir)
    preflight_dir = work_dir / "preflight"
    manifest_path = preflight_dir / "manifest.json"
    old_path = Path(args.exclude_manifest)
    formal_path = Path(args.formal_manifest) if args.formal_manifest else (work_dir / "frozen" / "deep30k_v1_2026122601.json")
    # Fail closed: required exclusion manifests must exist even when reusing a preflight manifest.
    if not manifest_path.exists():
        if not formal_path.is_file():
            raise SystemExit(f"preflight refused: formal manifest missing: {formal_path}")
        if not old_path.is_file():
            raise SystemExit(f"preflight refused: historical manifest missing: {old_path}")
        if manifest_mod.sha256_file(formal_path) != args.expected_formal_sha256:
            raise SystemExit("formal exclusion manifest hash mismatch")
        cases, meta = manifest_mod.generate_preflight_cases(
            seed=seed, count=count, exclude_manifest=old_path, formal_manifest_path=formal_path,
        )
        pmanifest = manifest_mod.build_preflight_manifest(cases, meta, seed=seed, baseline_head=_git_head())
        manifest_mod.write_frozen_manifest(manifest_path, pmanifest)
        _write_json(preflight_dir / "generation_meta.json", {**meta, "count": count, "seed": seed}, overwrite=False)
    pmanifest, psha = manifest_mod.load_manifest(manifest_path)
    if pmanifest.get("schema") != "cuesmith-deep30k-preflight-manifest-v2" or pmanifest.get("campaign") != "deep30k-preflight":
        raise SystemExit("preflight refuses non-preflight manifest")
    if int(pmanifest.get("master_seed", -1)) != seed:
        raise SystemExit("preflight manifest seed mismatch")
    if int(pmanifest.get("count", -1)) != count:
        raise SystemExit("preflight manifest count mismatch")
    label = args.run_label or f"w{args.workers}"
    out_dir = preflight_dir / "reports" / label
    config = runner_mod.RunnerConfig(
        workers=int(args.workers), batch_size=int(args.batch_size), timeout=float(args.timeout),
        cue_bin=args.cue_bin, cuesmith_bin=args.cuesmith_bin, resume=bool(args.resume),
    )
    report = runner_mod.execute_campaign(
        manifest_path, output_dir=out_dir, config=config, formal=False, expected_count=count,
        expected_manifest_sha256=psha, formal_manifest_path=formal_path,
        expected_formal_sha256=args.expected_formal_sha256,
        historical_manifest_path=old_path, run_label=label,
    )
    auth = report["authorization"]
    records = runner_mod._read_jsonl_strict(out_dir / "cases.jsonl")
    audit_report = audit_mod.audit_records(pmanifest, records, require_formal=False)
    _write_json(out_dir / "offline_audit.json", audit_report)
    fps = {str(c.get("execution_fingerprint")) for c in pmanifest.get("cases") or []}
    auth_mod.mark_preflight_executed(Path(auth["ledger"]), fps)
    summary = {
        "schema": "cuesmith-deep30k-preflight-run-summary-v2",
        "seed": seed,
        "count": count,
        "workers": int(args.workers),
        "batch_size": int(args.batch_size),
        "timeout": float(args.timeout),
        "manifest_path": str(manifest_path.resolve()),
        "manifest_sha256": psha,
        "output_dir": str(out_dir.resolve()),
        "elapsed_seconds": report["elapsed_seconds"],
        "cases_per_second": report["cases_per_second"],
        "p50_ms": report["p50_ms"],
        "p95_ms": report["p95_ms"],
        "p99_ms": report["p99_ms"],
        "timeout_count": report["timeout_count"],
        "crash_count": report["crash_count"],
        "resource_limit_count": report["resource_limit_count"],
        "category_counts": report["category_counts"],
        "output_semantic_digest": report["output_semantic_digest"],
        "audit_valid": audit_report["campaign_semantic_pass"],
        "audit_disagreements": audit_report["runner_audit_disagreements"],
        "audit_category_counts": audit_report["category_counts"],
        **_audit_summary(audit_report),
        "authorization": auth["reservation"],
        "unique_cases_executed": len(records),
    }
    _write_json(out_dir / "summary.json", summary)
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    return 0 if audit_report["campaign_semantic_pass"] else 1


def cmd_run(args) -> int:
    required = {
        "--manifest": args.manifest,
        "--expected-manifest-sha256": args.expected_manifest_sha256,
        "--expected-cue-sha256": args.expected_cue_sha256,
        "--expected-cuesmith-sha256": args.expected_cuesmith_sha256,
        "--confirm-formal-run": args.confirm_formal_run,
    }
    missing = [k for k, v in required.items() if not v]
    if missing:
        raise SystemExit(
            "refusing formal run: missing required guard arguments " + ", ".join(missing)
        )
    manifest_path = Path(args.manifest)
    if not manifest_path.is_file():
        raise SystemExit(f"refusing formal run: manifest missing: {manifest_path}")
    manifest, sha = manifest_mod.load_manifest(manifest_path)
    if manifest.get("schema") != "cuesmith-deep30k-manifest-v2" or manifest.get("campaign") != "deep30k":
        raise SystemExit("refusing formal run: manifest is not formal deep30k manifest v2")
    if sha != args.expected_manifest_sha256:
        raise SystemExit("refusing formal run: manifest sha mismatch")
    if int(manifest.get("master_seed", -1)) != model.MASTER_SEED or int(manifest.get("count", -1)) != model.TOTAL:
        raise SystemExit("refusing formal run: manifest seed/count mismatch")
    try:
        auth_mod.require_file(auth_mod.DEFAULT_HISTORICAL_MANIFEST, "historical manifest")
        if auth_mod.sha256_file(auth_mod.DEFAULT_HISTORICAL_MANIFEST) != auth_mod.HISTORICAL_SHA256:
            raise auth_mod.AuthorizationError("historical manifest sha mismatch")
    except auth_mod.AuthorizationError as exc:
        raise SystemExit(f"refusing formal run: {exc}")
    verify = manifest_mod.verify_manifest(manifest_path)
    if not verify["valid"]:
        raise SystemExit("refusing formal run: frozen manifest verification failed: " + json.dumps(verify["errors"][:5]))
    out_dir = Path(args.output_dir)
    config = runner_mod.RunnerConfig(
        workers=int(args.workers), batch_size=int(args.batch_size), timeout=float(args.timeout),
        cue_bin=args.cue_bin, cuesmith_bin=args.cuesmith_bin,
        expected_cue_sha256=args.expected_cue_sha256,
        expected_cuesmith_sha256=args.expected_cuesmith_sha256,
        resume=bool(args.resume),
    )
    report = runner_mod.execute_campaign(
        manifest_path, output_dir=out_dir, config=config, formal=True,
        expected_manifest_sha256=args.expected_manifest_sha256,
    )
    records = runner_mod._read_jsonl_strict(out_dir / "cases.jsonl")
    audit_report = audit_mod.audit_records(manifest, records, require_formal=True)
    _write_json(out_dir / "offline_audit.json", audit_report)
    print(json.dumps({
        "record_count": report["record_count"],
        **_audit_summary(audit_report),
    }, ensure_ascii=False))
    return 0 if audit_report["campaign_semantic_pass"] else 1


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="deep30k_campaign.py")
    sub = p.add_subparsers(dest="command", required=True)
    st = sub.add_parser("self-test")
    st.add_argument("--report", default="")
    st.set_defaults(func=cmd_self_test)

    prep = sub.add_parser("prepare")
    prep.add_argument("--campaign", required=True)
    prep.add_argument("--seed", required=True, type=int)
    prep.add_argument("--count", required=True, type=int)
    prep.add_argument("--exclude-manifest", required=True)
    prep.add_argument("--output", required=True)
    prep.set_defaults(func=cmd_prepare)

    ver = sub.add_parser("verify")
    ver.add_argument("--manifest", required=True)
    ver.add_argument("--report", default="")
    ver.set_defaults(func=cmd_verify)

    pf = sub.add_parser("preflight")
    pf.add_argument("--seed", type=int, required=True)
    pf.add_argument("--count", type=int, required=True)
    pf.add_argument("--workers", type=int, default=8)
    pf.add_argument("--batch-size", type=int, default=64)
    pf.add_argument("--timeout", type=float, default=15.0)
    pf.add_argument("--work-dir", default=str(Path.cwd() / "deep30k_framework_r2"))
    pf.add_argument("--exclude-manifest", default=DEFAULT_OLD_MANIFEST)
    pf.add_argument("--formal-manifest", default="")
    pf.add_argument("--expected-formal-sha256", default="")
    pf.add_argument("--cue-bin", default=CUE_BIN)
    pf.add_argument("--cuesmith-bin", default=CUESMITH_BIN)
    pf.add_argument("--run-label", default="")
    pf.add_argument("--resume", action="store_true")
    pf.set_defaults(func=cmd_preflight)

    run = sub.add_parser("run")
    run.add_argument("--manifest", default="")
    run.add_argument("--expected-manifest-sha256", default="")
    run.add_argument("--expected-cue-sha256", default="")
    run.add_argument("--expected-cuesmith-sha256", default="")
    run.add_argument("--confirm-formal-run", action="store_true")
    run.add_argument("--output-dir", default=str(Path.cwd() / "deep30k_framework_r2" / "formal_run"))
    run.add_argument("--workers", type=int, default=8)
    run.add_argument("--batch-size", type=int, default=64)
    run.add_argument("--timeout", type=float, default=15.0)
    run.add_argument("--cue-bin", default=CUE_BIN)
    run.add_argument("--cuesmith-bin", default=CUESMITH_BIN)
    run.add_argument("--resume", action="store_true")
    run.set_defaults(func=cmd_run)
    return p


def main(argv: list[str] | None = None) -> int:
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
        sys.stderr.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass
    args = build_parser().parse_args(argv)
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
