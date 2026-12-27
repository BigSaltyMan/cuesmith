"""Fail-closed manifest loading, preflight authorization and cumulative ledger."""
from __future__ import annotations

import hashlib
import json
import os
import sys
import time
from pathlib import Path
from typing import Any

from . import fingerprints as fp_mod
from . import model

_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)
import random_differential as rd  # noqa: E402

REPO = Path(r"D:\project\mooncue")
DEFAULT_LEDGER_PATH = REPO / ".openseek/deep30k/preflight_ledger.json"
ROUND1_PREFLIGHT_MANIFESTS = (
    REPO / ".openseek/sessions/desktop-20261226-013351-296-025968939/scratch/deep30k_framework/iterations/preflight_pre_g_relation_fix/manifest.json",
    REPO / ".openseek/sessions/desktop-20261226-013351-296-025968939/scratch/deep30k_framework/preflight/manifest.json",
)
DEFAULT_HISTORICAL_MANIFEST = Path(
    r"C:\Users\85953\OneDrive\文档\OpenSeek\.openseek\sessions\desktop-20261221-160538-117-045935374\scratch\core10k_543833787_frozen.json"
)
HISTORICAL_SHA256 = "b66a837dfd814f81835fea4cf3fe4ebe41a71d3d677fae6e6951f195f163ddad"


class AuthorizationError(RuntimeError):
    pass


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def require_file(path: Path, what: str) -> Path:
    if not Path(path).is_file():
        raise AuthorizationError(f"{what} missing: {path}")
    return Path(path)


def load_required_manifest(path: Path, expected_sha: str | None = None) -> tuple[dict[str, Any], str]:
    p = require_file(Path(path), "required manifest")
    raw = p.read_bytes()
    actual = hashlib.sha256(raw).hexdigest()
    if expected_sha and actual != expected_sha:
        raise AuthorizationError(f"required manifest digest mismatch: {actual} != {expected_sha}")
    try:
        obj = json.loads(raw)
    except Exception as exc:
        raise AuthorizationError(f"required manifest invalid JSON: {exc}") from exc
    if not isinstance(obj, dict):
        raise AuthorizationError("required manifest is not an object")
    return obj, actual


def _lock_path(ledger_path: Path) -> Path:
    return ledger_path.with_name(ledger_path.name + ".lock")


class _LedgerLock:
    def __init__(self, ledger_path: Path, timeout: float = 5.0):
        self.lock = _lock_path(ledger_path)
        self.timeout = timeout
        self.fd: int | None = None

    def __enter__(self):
        self.lock.parent.mkdir(parents=True, exist_ok=True)
        deadline = time.monotonic() + self.timeout
        while True:
            try:
                from .locking import acquire
                self.fd = acquire(self.lock)
                return self
            except RuntimeError:
                if time.monotonic() > deadline:
                    raise AuthorizationError(f"preflight ledger is locked: {self.lock}")
                time.sleep(0.02)

    def __exit__(self, exc_type, exc, tb):
        if self.fd is not None:
            os.close(self.fd)
            self.fd = None


EVIDENCE_HASHES = (
    "d16eff97ce570607da42d095a0c46b93453e1afb9196f2659a72a80434f63843",
    "0297c765dce804cfb78eb162eef8a7abf8b2614957e488fec2d010cd6090ab82",
)
LEGACY_LEDGER_SHA = "86abfd742db20978da8fbf37b9ee5da551ec35a9a3f759630918f13ca2900b84"


def verified_baseline():
    baseline = set()
    for path, digest in zip(ROUND1_PREFLIGHT_MANIFESTS, EVIDENCE_HASHES, strict=True):
        obj, _ = load_required_manifest(path, digest)
        for case in obj["cases"]:
            fp = fp_mod.execution_fingerprint(case)
            if fp != case["execution_fingerprint"]:
                raise AuthorizationError("baseline fingerprint mismatch")
            baseline.add(fp)
    if len(baseline) != 295:
        raise AuthorizationError("baseline count mismatch")
    return baseline


def _digest(data):
    content = {k:v for k,v in data.items() if k != "integrity_sha256"}
    return hashlib.sha256(json.dumps(content, sort_keys=True).encode()).hexdigest()


def _history_path(path):
    return path.with_suffix(".reservations.jsonl")


def _read_ledger(ledger_path: Path) -> dict[str, Any]:
    if not ledger_path.is_file():
        raise AuthorizationError(f"preflight ledger missing: {ledger_path}")
    try:
        data = json.loads(ledger_path.read_text(encoding="utf-8"))
    except Exception as exc:
        raise AuthorizationError(f"preflight ledger corrupted: {exc}") from exc
    if not isinstance(data, dict) or data.get("schema") != "cuesmith-deep30k-preflight-ledger-v1":
        raise AuthorizationError("preflight ledger schema mismatch")
    if data.get("campaign_identity") != "deep30k-framework-v1":
        raise AuthorizationError("preflight ledger campaign identity mismatch")
    if type(data.get("max_unique_inputs")) is not int or data["max_unique_inputs"] != model.PREFLIGHT_MAX:
        raise AuthorizationError("preflight ledger max_unique_inputs mismatch")
    ex = data.get("executed_fingerprints")
    rs = data.get("reserved_fingerprints")
    if not isinstance(ex, list) or not isinstance(rs, list):
        raise AuthorizationError("preflight ledger fingerprint sets missing")
    if not all(isinstance(x, str) and x for x in ex + rs) or len(set(ex + rs)) != len(ex + rs) or len(ex + rs) > model.PREFLIGHT_MAX:
        raise AuthorizationError("invalid cumulative input sets")
    history = _history_path(ledger_path)
    if ledger_path.resolve() == DEFAULT_LEDGER_PATH.resolve():
        if not verified_baseline() <= set(ex):
            raise AuthorizationError("missing baseline")
        if any(len(x) != 64 or set(x) - set("0123456789abcdef") for x in ex + rs):
            raise AuthorizationError("invalid fingerprint")
    if not history.exists() and sha256_file(ledger_path) == LEGACY_LEDGER_SHA:
        return data
    if data.get("integrity_sha256") != _digest(data) or not history.is_file():
        raise AuthorizationError("ledger digest or history missing")
    previous, used, executed = None, set(), set()
    for line in history.read_text(encoding="utf-8").splitlines():
        entry = json.loads(line)
        if entry["previous"] != previous or not used <= set(entry["used"]) or not executed <= set(entry["executed"]):
            raise AuthorizationError("ledger history rollback")
        used, executed = set(entry["used"]), set(entry["executed"])
        previous = _digest(entry)
    if previous != data.get("history_head") or used != set(ex + rs) or executed != set(ex):
        raise AuthorizationError("ledger history mismatch")
    return data


def _write_ledger(ledger_path: Path, data: dict[str, Any]) -> None:
    ledger_path.parent.mkdir(parents=True, exist_ok=True)
    entry = {
        "previous": data.get("history_head"),
        "executed": data["executed_fingerprints"],
        "used": sorted(data["executed_fingerprints"] + data["reserved_fingerprints"]),
    }
    data["history_head"] = _digest(entry)
    data["integrity_sha256"] = _digest(data)
    # A crash between writes leaves an inconsistent pair and blocks authorization.
    with _history_path(ledger_path).open("a", encoding="utf-8") as journal:
        journal.write(json.dumps(entry, sort_keys=True) + "\n")
        journal.flush()
        os.fsync(journal.fileno())
    tmp = ledger_path.with_name(ledger_path.name + f".tmp.{os.getpid()}")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(tmp, ledger_path)


def initialize_ledger_from_evidence(
    ledger_path: Path = DEFAULT_LEDGER_PATH,
    evidence_manifests: tuple[Path, ...] | list[Path] = ROUND1_PREFLIGHT_MANIFESTS,
) -> dict[str, Any]:
    ledger_path = Path(ledger_path)
    if ledger_path.exists():
        return _read_ledger(ledger_path)
    if ledger_path.resolve() == DEFAULT_LEDGER_PATH.resolve() or _history_path(ledger_path).exists():
        raise AuthorizationError("refusing to reinitialize campaign ledger")
    executed: set[str] = set()
    sources = []
    for mp in evidence_manifests:
        p = require_file(Path(mp), "preflight evidence manifest")
        obj, sha = load_required_manifest(p)
        if obj.get("schema") not in ("cuesmith-deep30k-preflight-manifest-v1", "cuesmith-deep30k-preflight-manifest-v2"):
            raise AuthorizationError(f"evidence manifest is not preflight: {p}")
        fps = {str(c.get("execution_fingerprint")) for c in obj.get("cases") or [] if c.get("execution_fingerprint")}
        executed |= fps
        sources.append({"path": str(p), "sha256": sha, "count": len(obj.get("cases") or [])})
    if len(executed) > model.PREFLIGHT_MAX:
        raise AuthorizationError(f"Round 1 evidence union exceeds cap: {len(executed)} > {model.PREFLIGHT_MAX}")
    data = {
        "schema": "cuesmith-deep30k-preflight-ledger-v1",
        "campaign_identity": "deep30k-framework-v1",
        "max_unique_inputs": model.PREFLIGHT_MAX,
        "executed_fingerprints": sorted(executed),
        "reserved_fingerprints": [],
        "source_evidence": sources,
        "note": "Initialized from Round 1 archived and final preflight manifests; 295 unique inputs.",
    }
    with _LedgerLock(ledger_path):
        if ledger_path.exists() or _history_path(ledger_path).exists():
            raise AuthorizationError("ledger already initialized")
        _write_ledger(ledger_path, data)
    return data


def reserve_preflight_inputs(
    ledger_path: Path,
    requested_fps: set[str],
    *,
    run_label: str = "",
) -> dict[str, Any]:
    ledger_path = Path(ledger_path)
    with _LedgerLock(ledger_path):
        data = _read_ledger(ledger_path)
        executed = {str(x) for x in data.get("executed_fingerprints") or []}
        reserved = {str(x) for x in data.get("reserved_fingerprints") or []}
        used = executed | reserved
        new = set(str(x) for x in requested_fps) - used
        if len(used | set(requested_fps)) > int(data["max_unique_inputs"]):
            raise AuthorizationError(
                f"preflight cumulative cap exceeded: used={len(used)} requested_new={len(new)} max={data['max_unique_inputs']}"
            )
        reserved |= new
        data["reserved_fingerprints"] = sorted(reserved)
        data["last_reservation"] = {
            "run_label": run_label,
            "requested": len(requested_fps),
            "new": len(new),
            "used_after": len(used | set(requested_fps)),
        }
        _write_ledger(ledger_path, data)
        return {"new": len(new), "used": len(used | set(requested_fps)), "reserved": len(reserved), "executed": len(executed)}


def mark_preflight_executed(ledger_path: Path, requested_fps: set[str]) -> None:
    ledger_path = Path(ledger_path)
    with _LedgerLock(ledger_path):
        data = _read_ledger(ledger_path)
        executed = {str(x) for x in data.get("executed_fingerprints") or []}
        reserved = {str(x) for x in data.get("reserved_fingerprints") or []}
        if not requested_fps <= executed | reserved:
            raise AuthorizationError("unreserved input")
        executed |= requested_fps
        reserved -= {str(x) for x in requested_fps}
        data["executed_fingerprints"] = sorted(executed)
        data["reserved_fingerprints"] = sorted(reserved)
        _write_ledger(ledger_path, data)


def _case_fp_sets(manifest: dict[str, Any]) -> tuple[set[str], set[str], set[str]]:
    exec_fps, norm_fps, core_fps = set(), set(), set()
    for c in manifest["cases"]:
        fp = fp_mod.execution_fingerprint(c)
        norm = fp_mod.normalized_source_fingerprint(c)
        if not norm or c.get("execution_fingerprint") != fp or c.get("normalized_fingerprint") != norm:
            raise AuthorizationError("case fingerprint mismatch")
        exec_fps.add(fp)
        norm_fps.add(norm)
        sc = fp_mod.source_core_fingerprint(
            {str(k): str(v) for k, v in (c.get("files") or {}).items()},
            str(c.get("mode") or "single"),
            list(c.get("inputs") or []),
        )
        if not sc:
            raise AuthorizationError("source core unavailable")
        core_fps.add(sc)
    return exec_fps, norm_fps, core_fps


def authorize_preflight(
    requested_manifest: dict[str, Any],
    requested_sha: str,
    *,
    formal_manifest_path: Path,
    expected_formal_sha256: str | None = None,
    historical_manifest_path: Path = DEFAULT_HISTORICAL_MANIFEST,
    ledger_path: Path = DEFAULT_LEDGER_PATH,
    run_label: str = "",
) -> dict[str, Any]:
    if requested_manifest.get("schema") != "cuesmith-deep30k-preflight-manifest-v2":
        raise AuthorizationError("preflight refuses non-preflight manifest schema")
    if requested_manifest.get("campaign") != "deep30k-preflight":
        raise AuthorizationError("preflight refuses forged campaign")
    if int(requested_manifest.get("master_seed", -1)) == model.MASTER_SEED:
        raise AuthorizationError("preflight refuses formal master seed")
    if type(requested_manifest.get("count")) is not int or type(requested_manifest.get("master_seed")) is not int:
        raise AuthorizationError("invalid preflight count or seed type")
    count = requested_manifest["count"]
    if count < 1 or count > model.PREFLIGHT_MAX or len(requested_manifest.get("cases") or []) != count:
        raise AuthorizationError("preflight count invalid or exceeds 300")
    # Missing formal/history is a hard refusal, never a default pass.
    formal = require_file(Path(formal_manifest_path), "formal manifest")
    hist = require_file(Path(historical_manifest_path), "historical manifest")
    if sha256_file(hist) != HISTORICAL_SHA256:
        raise AuthorizationError("historical manifest sha mismatch")
    from . import manifest as manifests
    if not expected_formal_sha256 or Path(ledger_path).resolve() != DEFAULT_LEDGER_PATH.resolve():
        raise AuthorizationError("trusted formal digest and canonical ledger required")
    formal_manifest, _ = load_required_manifest(formal, expected_formal_sha256)
    for obj in (formal_manifest, requested_manifest):
        if (obj.get("campaign_version") != model.CAMPAIGN_VERSION
                or obj.get("generator_version") != model.GENERATOR_VERSION
                or obj.get("generator_sha256") != manifests.generator_sha256()
                or obj.get("old_manifest_sha256") != HISTORICAL_SHA256
                or obj.get("cases_sha256") != manifests.cases_digest(obj["cases"])):
            raise AuthorizationError("manifest identity mismatch")
    if (formal_manifest.get("schema") != "cuesmith-deep30k-manifest-v2"
            or formal_manifest.get("campaign") != model.CAMPAIGN_NAME
            or formal_manifest.get("master_seed") != model.MASTER_SEED
            or formal_manifest.get("count") != model.TOTAL
            or len(formal_manifest["cases"]) != model.TOTAL
            or requested_manifest.get("formal_manifest_sha256") != expected_formal_sha256):
        raise AuthorizationError("wrong formal campaign")
    for case in requested_manifest["cases"]:
        rebuilt = manifests.generators.rebuild_case_from_recipe(case["semantic_recipe"])
        rendered = manifests.generators.semantic_case_to_dict(rebuilt)
        if rendered["validation_errors"] or any(case.get(k) != rendered[k] for k in ("mode","files","inputs")):
            raise AuthorizationError("preflight recipe is not the published input")
    exec_fps, norm_fps, core_fps = _case_fp_sets(requested_manifest)
    f_exec, f_norm, f_core = _case_fp_sets(formal_manifest)
    if len(f_exec) != model.TOTAL or len(f_norm) != model.TOTAL or len(exec_fps) != count:
        raise AuthorizationError("manifest contains duplicate inputs")
    old = manifests.load_old_manifest_data(hist)
    o_exec, o_norm, o_core = old["execution_fps"], old["normalized_fps"], old["source_core_fps"]
    if exec_fps & f_exec or norm_fps & f_norm or core_fps & f_core:
        raise AuthorizationError("preflight intersects formal manifest")
    if exec_fps & o_exec or norm_fps & o_norm or core_fps & o_core:
        raise AuthorizationError("preflight intersects historical manifest")
    ledger = Path(ledger_path)
    reservation = reserve_preflight_inputs(ledger, exec_fps, run_label=run_label)
    return {
        "requested_sha256": requested_sha,
        "count": count,
        "execution_fingerprints": len(exec_fps),
        "normalized_fingerprints": len(norm_fps),
        "source_core_fingerprints": len(core_fps),
        "formal_manifest": str(formal),
        "historical_manifest": str(hist),
        "ledger": str(ledger),
        "reservation": reservation,
    }
