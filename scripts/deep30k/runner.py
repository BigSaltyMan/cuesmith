"""Parallel bounded-window runner with strict run identity and resume protocol."""
from __future__ import annotations

import hashlib
import json
import os
import subprocess
import sys
import tempfile
import time
from concurrent.futures import FIRST_COMPLETED, ThreadPoolExecutor, wait
from dataclasses import asdict, dataclass
from pathlib import Path
from typing import Any

from . import classification, clustering, severity
from . import fingerprints as fp_mod
from . import model

_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)
import random_differential as rd  # noqa: E402

COMPARISON_PROTOCOL_VERSION = "deep30k-compare-v3"
RUN_SCHEMA_VERSION = "deep30k-run-state-v3"
FRAMEWORK_IDENTITY_FILES = (
    "runner.py", "classification.py", "audit.py", "severity.py", "clustering.py",
    "fingerprints.py", "manifest.py", "model.py", "canonical.py", "semantic_ir.py",
    "bindings.py", "render.py", "semantic_graph.py", "generation_validation.py",
    "builder.py", "families.py", "family_a.py", "family_b.py", "family_c.py",
    "family_d.py", "family_e.py", "family_f.py", "mutations.py", "coverage.py",
    "serialize.py", "authorization.py", "program_validation.py", "type_analysis.py",
    "semantic_slice.py", "mechanism_witness.py", "generators.py", "locking.py",
)


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def execution_framework_sha256() -> str:
    pkg = Path(__file__).resolve().parent
    h = hashlib.sha256()
    for name in sorted(FRAMEWORK_IDENTITY_FILES):
        p = pkg / name
        if p.exists():
            h.update(name.encode("utf-8"))
            h.update(b"\0")
            h.update(p.read_bytes())
            h.update(b"\0")
    campaign = Path(_SCRIPTS_DIR) / "deep30k_campaign.py"
    if campaign.exists():
        h.update(b"deep30k_campaign.py\0")
        h.update(campaign.read_bytes())
        h.update(b"\0")
    return h.hexdigest()


class StateCorruption(ValueError):
    pass


@dataclass(frozen=True)
class RunIdentity:
    schema_version: str
    campaign_version: str
    generator_version: str
    manifest_sha256: str
    execution_framework_sha256: str
    historical_helper_sha256: str
    official_sha256: str
    candidate_sha256: str
    master_seed: int
    total_cases: int
    workers: int
    batch_size: int
    timeout: float
    comparison_protocol_version: str

    @property
    def digest(self) -> str:
        return sha256_text(canonical_json(asdict(self)))


@dataclass
class RunnerConfig:
    workers: int = 8
    batch_size: int = 64
    timeout: float = 15.0
    cue_bin: str = ""
    cuesmith_bin: str = ""
    expected_cue_sha256: str | None = None
    expected_cuesmith_sha256: str | None = None
    resume: bool = False
    max_cases: int | None = None


def semantic_digest(records: list[dict[str, Any]]) -> str:
    h = hashlib.sha256()
    for r in sorted(records, key=lambda x: str(x.get("id"))):
        sem = {
            "id": r.get("id"),
            "primary_category": r.get("primary_category"),
            "detail": r.get("detail"),
            "json_subtype": r.get("json_subtype"),
            "json_diffs": r.get("json_diffs"),
            "official": {
                "rc": (r.get("official") or {}).get("returncode"),
                "timed_out": (r.get("official") or {}).get("timed_out"),
                "status": (r.get("official") or {}).get("status"),
                "stdout": (r.get("official") or {}).get("stdout"),
                "stderr": (r.get("official") or {}).get("stderr"),
            },
            "candidate": {
                "rc": (r.get("candidate") or {}).get("returncode"),
                "timed_out": (r.get("candidate") or {}).get("timed_out"),
                "status": (r.get("candidate") or {}).get("status"),
                "stdout": (r.get("candidate") or {}).get("stdout"),
                "stderr": (r.get("candidate") or {}).get("stderr"),
            },
        }
        h.update(canonical_json(sem).encode("utf-8"))
        h.update(b"\n")
    return h.hexdigest()


def _snapshot_files(root: Path, rel_paths: list[str]) -> dict[str, str]:
    out = {}
    for rel in sorted(rel_paths):
        p = root.joinpath(*rel.split("/"))
        out[rel] = sha256_file(p)
    return out


def _serialize_tool_raw(res: dict[str, Any], cls: dict[str, Any]) -> dict[str, Any]:
    return {
        "returncode": res.get("returncode"),
        "timed_out": bool(res.get("timed_out")),
        "stdout": res.get("stdout", ""),
        "stderr": res.get("stderr", ""),
        "status": cls.get("status"),
        "detail": cls.get("detail", ""),
        "resource_limit": bool(cls.get("resource_limit", False)),
        "decode_error": bool(cls.get("decode_error") or res.get("decode_error")),
        "decode_error_detail": cls.get("decode_error_detail") or res.get("decode_error"),
        "diagnostic": cls.get("diagnostic"),
    }


def _base_record(case: dict[str, Any]) -> dict[str, Any]:
    facts = case.get("coverage_facts") or {}
    complexity = (case.get("structural_ir") or {}).get("complexity") or {}
    return {
        "id": case.get("id"),
        "group": case.get("group"),
        "family": case.get("family"),
        "slot": case.get("slot"),
        "attempt": case.get("attempt"),
        "seed": case.get("seed"),
        "pair_id": case.get("pair_id"),
        "relation": case.get("relation"),
        "features": list(case.get("features") or []),
        "intent": case.get("intent"),
        "generation_intent": case.get("generation_intent"),
        "target_tier": case.get("target_tier"),
        "actual_tier": case.get("actual_tier"),
        "complexity_class": case.get("actual_tier") or complexity.get("tier"),
        "dependency_shape": case.get("dependency_shape_fingerprint"),
        "semantic_core_fingerprint": case.get("semantic_core_fingerprint"),
        "dependency_shape_fingerprint": case.get("dependency_shape_fingerprint"),
        "coverage_facts": facts,
        "execution_fingerprint": case.get("execution_fingerprint"),
        "normalized_fingerprint": case.get("normalized_fingerprint"),
        "structural_fingerprint": case.get("structural_fingerprint"),
        "mode": case.get("mode"),
        "inputs": list(case.get("inputs") or []),
        "pair_id": case.get("pair_id"),
    }


def _harness_record(case: dict[str, Any], detail: str, elapsed: float = 0.0) -> dict[str, Any]:
    rec = _base_record(case)
    rec.update(
        {
            "official": {"returncode": None, "timed_out": False, "stdout": "", "stderr": "", "status": "harness_error"},
            "candidate": {"returncode": None, "timed_out": False, "stdout": "", "stderr": "", "status": "harness_error"},
            "primary_category": "HARNESS_ERROR",
            "detail": detail,
            "json_subtype": None,
            "json_diffs": [],
            "harness_error": detail,
            "elapsed_seconds": round(elapsed, 6),
            "worker_pid": os.getpid(),
        }
    )
    sev = severity.assess_severity(rec)
    rec["severity"] = {
        "suggested_score": sev.suggested_score,
        "confidence": sev.confidence,
        "reasons": sev.reasons,
        "needs_manual_review": sev.needs_manual_review,
    }
    return rec


def validate_execution_manifest(
    manifest: dict[str, Any], *, formal: bool, expected_count: int | None = None
) -> None:
    if formal:
        if manifest.get("schema") != "cuesmith-deep30k-manifest-v2":
            raise ValueError("formal run requires cuesmith-deep30k-manifest-v2 manifest")
        if manifest.get("campaign") != "deep30k" or manifest.get("campaign_version") != model.CAMPAIGN_VERSION:
            raise ValueError("formal run requires deep30k/deep30k-v1 manifest")
        if int(manifest.get("master_seed", -1)) != model.MASTER_SEED:
            raise ValueError("formal run manifest master_seed mismatch")
        if int(manifest.get("count", -1)) != model.TOTAL:
            raise ValueError("formal run manifest count mismatch")
        if manifest.get("old_manifest_sha256") != "b66a837dfd814f81835fea4cf3fe4ebe41a71d3d677fae6e6951f195f163ddad":
            raise ValueError("formal manifest historical exclusion hash mismatch")
    else:
        if manifest.get("schema") not in ("cuesmith-deep30k-preflight-manifest-v1", "cuesmith-deep30k-preflight-manifest-v2"):
            raise ValueError("preflight refuses non-preflight manifest")
        if manifest.get("campaign") != "deep30k-preflight":
            raise ValueError("preflight refuses formal campaign manifest")
        if int(manifest.get("master_seed", -1)) == model.MASTER_SEED:
            raise ValueError("preflight refuses formal master seed")
        if int(manifest.get("count", -1)) > model.PREFLIGHT_MAX:
            raise ValueError("preflight count exceeds PREFLIGHT_MAX (300)")
        if expected_count is not None and int(manifest.get("count", -1)) != int(expected_count):
            raise ValueError("preflight manifest count mismatch")
    cases = manifest.get("cases")
    if not isinstance(cases, list) or len(cases) != int(manifest.get("count", -1)):
        raise ValueError("manifest cases missing/wrong count")
    if formal and len(cases) != model.TOTAL:
        raise ValueError("formal manifest must have 30000 cases")


def _execute_authorized_case(case: dict[str, Any], config: RunnerConfig, *, allowed: frozenset[str]) -> dict[str, Any]:
    if case.get("execution_fingerprint") not in allowed:
        raise ValueError("input outside authorized manifest")
    t0 = time.monotonic()
    if not config.cue_bin or not config.cuesmith_bin:
        return _harness_record(case, "missing tool binary configuration", 0.0)
    try:
        recomputed = rd.case_execution_fingerprint(case)
        if recomputed != case.get("execution_fingerprint"):
            return _harness_record(case, "case execution fingerprint mismatch before run", time.monotonic() - t0)
        mode, inputs = rd._case_input_spec(case)
        files = {str(k): str(v) for k, v in case["files"].items()}
        with tempfile.TemporaryDirectory(prefix="deep30k-case-") as td:
            root = Path(td)
            rd._write_case_files(root, files)
            rel_paths = sorted(files)
            before = _snapshot_files(root, rel_paths)
            cli_inputs = [
                "." if inp == "." else f"./{inp}" if mode == "package_dir" else inp
                for inp in inputs
            ]
            cmd = ["export", "--out", "json", *cli_inputs]
            off_raw = classification.run_tool_result([config.cue_bin, *cmd], cwd=root, timeout=config.timeout)
            mid = _snapshot_files(root, rel_paths)
            if mid != before:
                return _harness_record(case, "input files changed during official execution", time.monotonic() - t0)
            cand_raw = classification.run_tool_result([config.cuesmith_bin, *cmd], cwd=root, timeout=config.timeout)
            after = _snapshot_files(root, rel_paths)
            if after != before:
                return _harness_record(case, "input files changed during candidate execution", time.monotonic() - t0)
        off_cls = classification.classify_tool_raw(off_raw, side="official")
        cand_cls = classification.classify_tool_raw(cand_raw, side="candidate")
        cat, detail, meta = classification.classify_pair(off_cls, cand_cls)
        rec = _base_record(case)
        json_diffs = meta.get("json_diffs") or []
        json_diffs = json.loads(json.dumps(json_diffs, ensure_ascii=False, default=str))
        rec.update(
            {
                "official": _serialize_tool_raw(off_raw, off_cls),
                "candidate": _serialize_tool_raw(cand_raw, cand_cls),
                "primary_category": cat,
                "detail": detail,
                "json_subtype": meta.get("json_subtype"),
                "json_diffs": json_diffs,
                "official_kind": meta.get("official_kind"),
                "candidate_kind": meta.get("candidate_kind"),
                "official_path": meta.get("official_path"),
                "candidate_path": meta.get("candidate_path"),
                "official_detail": meta.get("official_detail"),
                "candidate_detail": meta.get("candidate_detail"),
                "first_difference_kind": meta.get("json_subtype"),
                "first_difference_path": (json_diffs[0].get("path") if json_diffs else None),
                "complexity_class": case.get("actual_tier") or (case.get("structural_ir") or {}).get("complexity", {}).get("tier"),
                "dependency_shape": case.get("dependency_shape_fingerprint"),
                "elapsed_seconds": round(time.monotonic() - t0, 6),
                "worker_pid": os.getpid(),
            }
        )
        sev = severity.assess_severity(rec)
        rec["severity"] = {
            "suggested_score": sev.suggested_score,
            "confidence": sev.confidence,
            "reasons": sev.reasons,
            "needs_manual_review": sev.needs_manual_review,
        }
        return rec
    except Exception as exc:
        return _harness_record(case, f"worker exception: {type(exc).__name__}: {exc}", time.monotonic() - t0)


# Absent in production. Synthetic tests supply an in-memory worker only.
_simulated_worker = None


def _read_jsonl_strict(path: Path) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    if not path.exists():
        return out
    raw = path.read_text(encoding="utf-8")
    if not raw:
        return out
    if not raw.endswith("\n"):
        raise StateCorruption("JSONL tail is not newline-terminated")
    for i, line in enumerate(raw[:-1].split("\n"), 1):
        if not line.strip():
            raise StateCorruption(f"blank JSONL line {i}")
        try:
            obj = json.loads(line)
        except Exception as exc:
            raise StateCorruption(f"invalid JSONL line {i}: {exc}") from exc
        if not isinstance(obj, dict):
            raise StateCorruption(f"JSONL line {i} is not an object")
        out.append(obj)
    return out


def _atomic_write_json(path: Path, obj: Any) -> None:
    tmp = path.with_name(path.name + f".tmp.{os.getpid()}")
    with tmp.open("w", encoding="utf-8") as stream:
        stream.write(canonical_json(obj) + "\n")
        stream.flush()
        os.fsync(stream.fileno())
    os.replace(tmp, path)


def _record_digest(rec: dict[str, Any]) -> str:
    copy = {k: v for k, v in rec.items() if k != "record_sha256"}
    return sha256_text(canonical_json(copy))


def _ident_dict(identity: RunIdentity) -> dict[str, Any]:
    return asdict(identity)


def _acquire_lock(output_dir: Path) -> int:
    from .locking import acquire
    return acquire(output_dir / ".run.lock")


def _checkpoint(meta, records):
    return {
        **meta,
        "completed": len(records),
        "committed_prefix_sha256": sha256_text("\n".join(canonical_json(r) for r in records)),
        "completed_ids_sha256": sha256_text(canonical_json([str(r["id"]) for r in records])),
    }


def execute_campaign(
    manifest_path: Path,
    *,
    output_dir: Path,
    config: RunnerConfig,
    formal: bool,
    expected_manifest_sha256: str | None = None,
    expected_count: int | None = None,
    formal_manifest_path: Path | None = None,
    historical_manifest_path: Path | None = None,
    expected_formal_sha256: str | None = None,
    run_label: str = "",
) -> dict[str, Any]:
    if config.workers < 1 or config.batch_size < 1:
        raise ValueError("workers/batch_size must be >= 1")
    if formal:
        if not expected_manifest_sha256:
            raise ValueError("formal run requires --expected-manifest-sha256")
        if not (config.expected_cue_sha256 and config.expected_cuesmith_sha256):
            raise ValueError("formal run requires expected cue and cuesmith SHA256")
    manifest, manifest_sha = load_manifest_public(manifest_path)
    if expected_manifest_sha256 and manifest_sha != expected_manifest_sha256:
        raise ValueError("manifest sha256 mismatch")
    validate_execution_manifest(manifest, formal=formal, expected_count=expected_count)
    if formal:
        from . import manifest as manifest_mod

        verify = manifest_mod.verify_manifest(manifest_path)
        if verify.get("sha256") != manifest_sha or not verify.get("valid"):
            raise ValueError("formal frozen manifest verification failed: " + "; ".join(verify.get("errors", [])[:5]))
    cue_sha = sha256_file(Path(config.cue_bin))
    cs_sha = sha256_file(Path(config.cuesmith_bin))
    if config.expected_cue_sha256 and cue_sha != config.expected_cue_sha256:
        raise ValueError("official cue sha256 mismatch")
    if config.expected_cuesmith_sha256 and cs_sha != config.expected_cuesmith_sha256:
        raise ValueError("candidate cuesmith sha256 mismatch")
    worker = _simulated_worker
    authorization = None
    if not formal and worker is None:
        from . import authorization as auth
        if not formal_manifest_path or not historical_manifest_path or not expected_manifest_sha256:
            raise auth.AuthorizationError("preflight requires pinned inputs")
        authorization = auth.authorize_preflight(
            manifest, manifest_sha, formal_manifest_path=formal_manifest_path,
            historical_manifest_path=historical_manifest_path,
            expected_formal_sha256=expected_formal_sha256, run_label=run_label,
        )
    identity = RunIdentity(
        schema_version=RUN_SCHEMA_VERSION,
        campaign_version=str(manifest.get("campaign_version")),
        generator_version=str(manifest.get("generator_version") or "unknown"),
        manifest_sha256=manifest_sha,
        execution_framework_sha256=execution_framework_sha256(),
        historical_helper_sha256=sha256_file(Path(_SCRIPTS_DIR) / "random_differential.py"),
        official_sha256=cue_sha,
        candidate_sha256=cs_sha,
        master_seed=int(manifest.get("master_seed", -1)),
        total_cases=int(manifest.get("count", -1)),
        workers=int(config.workers),
        batch_size=int(config.batch_size),
        timeout=float(config.timeout),
        comparison_protocol_version=COMPARISON_PROTOCOL_VERSION,
    )
    cases = list(manifest.get("cases") or [])
    if worker is None:
        from functools import partial
        allowed = frozenset(c["execution_fingerprint"] for c in cases)
        worker = partial(_execute_authorized_case, allowed=allowed)
    cases_to_run = cases[: int(config.max_cases)] if config.max_cases is not None else cases
    output_dir.mkdir(parents=True, exist_ok=True)
    lock = _acquire_lock(output_dir)
    jsonl_path = output_dir / "cases.jsonl"
    progress_path = output_dir / "progress.json"
    checkpoint_path = output_dir / "checkpoint.json"
    events_path = output_dir / "events.jsonl"
    report_path = output_dir / "report.json"
    existing_records: list[dict[str, Any]] = []
    completed_ids: set[str] = set()
    try:
        if config.resume:
            if not checkpoint_path.exists():
                raise StateCorruption("resume requires checkpoint.json; refusing JSONL-only resume")
            if not jsonl_path.exists() and (events_path.exists() or report_path.exists()):
                raise StateCorruption("resume requires cases.jsonl")
            chk = json.loads(checkpoint_path.read_text(encoding="utf-8"))
            if not isinstance(chk, dict) or chk.get("schema") != RUN_SCHEMA_VERSION:
                raise StateCorruption("invalid checkpoint schema")
            if chk.get("run_identity") != _ident_dict(identity) or chk.get("manifest_sha256") != manifest_sha:
                raise StateCorruption("checkpoint identity mismatch")
            if chk.get("run_identity_sha256") != identity.digest:
                raise ValueError("resume run identity mismatch")
            existing_records = _read_jsonl_strict(jsonl_path)
            if type(chk.get("completed")) is not int or not 0 <= chk["completed"] <= len(existing_records):
                raise StateCorruption(
                    f"checkpoint completed={chk.get('completed')} exceeds verified records={len(existing_records)}"
                )
            prefix_n = int(chk.get("completed", 0))
            prefix_ids = [str(r.get("id")) for r in existing_records[:prefix_n]]
            if chk.get("committed_prefix_sha256") != sha256_text(
                "\n".join(canonical_json(r) for r in existing_records[:prefix_n])
            ):
                raise StateCorruption("checkpoint committed prefix digest mismatch")
            if chk.get("completed_ids_sha256") != sha256_text(
                canonical_json(prefix_ids)
            ):
                raise StateCorruption("checkpoint completed ids digest mismatch")
            case_by_id = {str(c.get("id")): c for c in cases}
            seen: set[str] = set()
            for rec in existing_records:
                rid = str(rec.get("id"))
                if rid in seen:
                    raise StateCorruption(f"duplicate record in existing JSONL: {rid}")
                if rid not in case_by_id:
                    raise StateCorruption(f"record id not in manifest: {rid}")
                if rec.get("manifest_sha256") != manifest_sha:
                    raise StateCorruption(f"record manifest_sha256 mismatch: {rid}")
                if rec.get("run_identity_sha256") != identity.digest:
                    raise StateCorruption(f"record run_identity_sha256 mismatch: {rid}")
                if rec.get("execution_fingerprint") != case_by_id[rid].get("execution_fingerprint"):
                    raise StateCorruption(f"record fingerprint mismatch: {rid}")
                if rec.get("record_sha256") != _record_digest(rec):
                    raise StateCorruption(f"record digest mismatch: {rid}")
                seen.add(rid)
            completed_ids = seen
        else:
            for p in (jsonl_path, checkpoint_path, events_path, report_path):
                if p.exists():
                    raise FileExistsError(f"run artifact already exists (use resume): {p}")
        pending = [c for c in cases_to_run if str(c.get("id")) not in completed_ids]
        records: list[dict[str, Any]] = list(existing_records)
        checkpoint_meta = {
            "schema": RUN_SCHEMA_VERSION,
            "run_identity": _ident_dict(identity),
            "run_identity_sha256": identity.digest,
            "manifest_sha256": manifest_sha,
            "execution_framework_sha256": identity.execution_framework_sha256,
            "cue_sha256": cue_sha,
            "cuesmith_sha256": cs_sha,
            "workers": config.workers,
            "batch_size": config.batch_size,
            "timeout": config.timeout,
            "campaign": manifest.get("campaign"),
            "campaign_version": manifest.get("campaign_version"),
            "master_seed": manifest.get("master_seed"),
            "total_cases": len(cases_to_run),
        }
        _atomic_write_json(checkpoint_path, _checkpoint(checkpoint_meta, records))
        jsonl_f = jsonl_path.open("a" if config.resume else "x", encoding="utf-8")
        events_f = events_path.open("a" if config.resume else "x", encoding="utf-8")
        started = time.monotonic()
        cat_counts: dict[str, int] = {}
        for rec in records:
            cat = str(rec.get("primary_category"))
            cat_counts[cat] = cat_counts.get(cat, 0) + 1
        window = max(config.workers * 2, 4)
        pending_iter = iter(pending)

        def submit_one(c: dict[str, Any]):
            return pool.submit(worker, c, config)

        if pending:
            with ThreadPoolExecutor(max_workers=config.workers, thread_name_prefix="deep30k") as pool:
                inflight: dict[Any, dict[str, Any]] = {}
                while len(inflight) < window:
                    try:
                        c = next(pending_iter)
                    except StopIteration:
                        break
                    inflight[submit_one(c)] = c
                while inflight:
                    done, _ = wait(list(inflight), return_when=FIRST_COMPLETED)
                    for fut in done:
                        submitted_case = inflight.pop(fut)
                        try:
                            rec = fut.result()
                        except Exception as exc:
                            rec = _harness_record(submitted_case, f"future exception: {type(exc).__name__}: {exc}")
                        rid = str(rec.get("id"))
                        if rid != str(submitted_case.get("id")):
                            rec = _harness_record(submitted_case, "result identity mismatch")
                            rid = str(submitted_case.get("id"))
                        if rec.get("execution_fingerprint") != submitted_case.get("execution_fingerprint"):
                            rec = _harness_record(submitted_case, "result fingerprint mismatch")
                        if rid in completed_ids:
                            raise ValueError(f"duplicate completed result for {rid}")
                        completed_ids.add(rid)
                        rec["manifest_sha256"] = manifest_sha
                        rec["run_identity_sha256"] = identity.digest
                        rec["record_sha256"] = _record_digest(rec)
                        records.append(rec)
                        jsonl_f.write(canonical_json(rec) + "\n")
                        jsonl_f.flush()
                        os.fsync(jsonl_f.fileno())
                        cat = str(rec.get("primary_category"))
                        cat_counts[cat] = cat_counts.get(cat, 0) + 1
                        elapsed = time.monotonic() - started
                        _atomic_write_json(
                            progress_path,
                            {
                                "completed": len(records),
                                "total": len(cases_to_run),
                                "categories": cat_counts,
                                "elapsed_seconds": round(elapsed, 3),
                                "workers": config.workers,
                            },
                        )
                        events_f.write(canonical_json({"event": "record", "id": rid, "category": cat}) + "\n")
                        events_f.flush()
                        if len(records) % max(1, min(config.batch_size, 16)) == 0:
                            _atomic_write_json(checkpoint_path, _checkpoint(checkpoint_meta, records))
                    while len(inflight) < window:
                        try:
                            c = next(pending_iter)
                        except StopIteration:
                            break
                        inflight[submit_one(c)] = c
        jsonl_f.close()
        events_f.close()
        total_elapsed = time.monotonic() - started
        order_idx = {str(c.get("id")): i for i, c in enumerate(cases_to_run)}
        committed = _checkpoint(checkpoint_meta, records)
        records.sort(key=lambda r: order_idx.get(str(r.get("id")), 10**9))
        report = build_runner_report(
            manifest,
            manifest_path,
            manifest_sha,
            records,
            config=config,
            total_elapsed=total_elapsed,
            runner_sha=identity.execution_framework_sha256,
            cue_sha=cue_sha,
            cs_sha=cs_sha,
            run_identity=identity,
        )
        if authorization:
            report["authorization"] = authorization
        _atomic_write_json(report_path, report)
        _atomic_write_json(checkpoint_path, committed)
        return report
    finally:
        os.close(lock)


def build_runner_report(
    manifest: dict[str, Any],
    manifest_path: Path,
    manifest_sha: str,
    records: list[dict[str, Any]],
    *,
    config: RunnerConfig,
    total_elapsed: float,
    runner_sha: str,
    cue_sha: str,
    cs_sha: str,
    run_identity: RunIdentity | None = None,
) -> dict[str, Any]:
    elapsed = sorted(float(r.get("elapsed_seconds") or 0.0) for r in records)

    def quantile(q: float) -> float:
        if not elapsed:
            return 0.0
        idx = min(len(elapsed) - 1, max(0, int(round((len(elapsed) - 1) * q))))
        return round(elapsed[idx], 6)

    cat_counts: dict[str, int] = {}
    severity_scores: dict[str, int] = {}
    failures = []
    for r in records:
        k = str(r.get("primary_category"))
        cat_counts[k] = cat_counts.get(k, 0) + 1
        sc = (r.get("severity") or {}).get("suggested_score", 0.0)
        severity_scores[str(sc)] = severity_scores.get(str(sc), 0) + 1
        if r.get("primary_category") not in ("MATCH_JSON", "MATCH_REJECT"):
            failures.append(r)
    clusters = clustering.cluster_failures(records) if failures else {
        "schema": "cuesmith-deep30k-clusters-v1",
        "failed_record_count": 0,
        "cluster_count": 0,
        "clusters": [],
        "note": "no failures",
    }
    digest = semantic_digest(records)
    return {
        "schema": "cuesmith-deep30k-run-report-v2",
        "manifest_path": str(manifest_path.resolve()),
        "manifest_sha256": manifest_sha,
        "runner_sha256": runner_sha,
        "execution_framework_sha256": runner_sha,
        "run_identity_sha256": run_identity.digest if run_identity else None,
        "cue_sha256": cue_sha,
        "cuesmith_sha256": cs_sha,
        "workers": config.workers,
        "batch_size": config.batch_size,
        "timeout": config.timeout,
        "record_count": len(records),
        "expected_count": len(manifest.get("cases") or []),
        "all_records_present": len(records) == len(manifest.get("cases") or []),
        "elapsed_seconds": round(total_elapsed, 3),
        "cases_per_second": round(len(records) / total_elapsed, 3) if total_elapsed > 0 else 0.0,
        "p50_ms": round(quantile(0.50) * 1000, 3),
        "p95_ms": round(quantile(0.95) * 1000, 3),
        "p99_ms": round(quantile(0.99) * 1000, 3),
        "timeout_count": sum(
            1 for r in records
            if r.get("primary_category") in ("CANDIDATE_TIMEOUT", "OFFICIAL_FAULT")
            and ((r.get("candidate") or {}).get("timed_out") or (r.get("official") or {}).get("timed_out"))
        ),
        "crash_count": cat_counts.get("CANDIDATE_CRASH", 0) + cat_counts.get("OFFICIAL_FAULT", 0),
        "resource_limit_count": cat_counts.get("CANDIDATE_RESOURCE_LIMIT", 0),
        "category_counts": cat_counts,
        "severity_scores": severity_scores,
        "output_semantic_digest": digest,
        "clusters": clusters,
        "failures": [
            {
                "id": r.get("id"),
                "primary_category": r.get("primary_category"),
                "detail": r.get("detail"),
                "json_subtype": r.get("json_subtype"),
                "severity": r.get("severity"),
            }
            for r in failures[:500]
        ],
    }


def load_manifest_public(path: Path) -> tuple[dict[str, Any], str]:
    from . import manifest as manifest_mod

    return manifest_mod.load_manifest(path)
