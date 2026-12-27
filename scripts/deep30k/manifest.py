"""Round 2 deterministic campaign generation, frozen manifest, and verification."""
from __future__ import annotations

import hashlib
import json
import os
import random
import sys
from pathlib import Path
from typing import Any

from . import coverage as coverage_mod
from . import fingerprints as fp_mod
from . import generators, model, mutations

_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)
import random_differential as rd  # noqa: E402

OLD_MANIFEST_SHA256 = "b66a837dfd814f81835fea4cf3fe4ebe41a71d3d677fae6e6951f195f163ddad"
OLD_MANIFEST_PATH = Path(
    r"C:\Users\85953\OneDrive\文档\OpenSeek\.openseek\sessions\desktop-20261221-160538-117-045935374\scratch\core10k_543833787_frozen.json"
)
SHAPE_LIMIT = 30
MIN_SHAPES = 3000
MAX_ATTEMPTS = 400


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def generator_sha256() -> str:
    pkg = Path(__file__).resolve().parent
    h = hashlib.sha256()
    for p in sorted(pkg.glob("*.py")):
        h.update(p.name.encode("utf-8"))
        h.update(b"\0")
        h.update(p.read_bytes())
        h.update(b"\0")
    campaign = Path(_SCRIPTS_DIR) / "deep30k_campaign.py"
    if campaign.exists():
        h.update(b"deep30k_campaign.py\0")
        h.update(campaign.read_bytes())
        h.update(b"\0")
    return h.hexdigest()


def cases_digest(cases: list[dict[str, Any]]) -> str:
    h = hashlib.sha256()
    for c in cases:
        h.update(canonical_json(c).encode("utf-8"))
        h.update(b"\n")
    return h.hexdigest()


def fingerprints_digest(cases: list[dict[str, Any]], key: str) -> str:
    h = hashlib.sha256()
    for c in cases:
        h.update(str(c.get(key, "")).encode("utf-8"))
        h.update(b"\n")
    return h.hexdigest()


_OLD_CACHE: dict[str, dict[str, Any]] = {}


def load_old_manifest_data(path: Path | None = None) -> dict[str, Any]:
    path = path or OLD_MANIFEST_PATH
    cache_key = str(Path(path).resolve())
    if cache_key in _OLD_CACHE:
        return _OLD_CACHE[cache_key]
    if not Path(path).is_file():
        raise FileNotFoundError(f"historical frozen manifest not found: {path}")
    digest = sha256_file(Path(path))
    if digest != OLD_MANIFEST_SHA256:
        raise ValueError(f"historical frozen manifest sha mismatch: {digest} != {OLD_MANIFEST_SHA256}")
    data = json.loads(Path(path).read_bytes().decode("utf-8"))
    cases = data.get("cases")
    if not isinstance(cases, list) or len(cases) != 10000:
        raise ValueError("historical manifest must contain exactly 10000 cases")
    exec_fps: set[str] = set()
    norm_fps: set[str] = set()
    core_fps: set[str] = set()
    norm_unavailable: list[str] = []
    core_unavailable: list[str] = []
    for c in cases:
        cid = str(c.get("id"))
        exec_fps.add(rd.case_execution_fingerprint(c))
        nfp = fp_mod.normalized_source_fingerprint(c)
        if nfp is None:
            norm_unavailable.append(cid)
        else:
            norm_fps.add(nfp)
        files = {str(k): str(v) for k, v in (c.get("files") or {}).items()}
        try:
            mode, inputs = rd._case_input_spec(c)
        except Exception:
            mode = str(c.get("mode") or "single")
            raw_inputs = c.get("inputs")
            inputs = [str(x) for x in raw_inputs] if isinstance(raw_inputs, list) else ([str(raw_inputs)] if raw_inputs else sorted(k for k in files if k.endswith(".cue")))
        scfg = fp_mod.source_core_fingerprint(files, str(mode), list(inputs))
        if scfg is None:
            core_unavailable.append(cid)
        else:
            core_fps.add(scfg)
    result = {
        "sha256": digest,
        "path": str(path),
        "count": len(cases),
        "execution_fps": exec_fps,
        "normalized_fps": norm_fps,
        "source_core_fps": core_fps,
        "normalization_unavailable": norm_unavailable,
        "source_core_unavailable": core_unavailable,
        "source_core_checked": len(core_fps),
    }
    _OLD_CACHE[cache_key] = result
    return result


# Exact per-family Round 2 tier allocation (verified against model quotas below).
NON_G_TIER_COUNTS: dict[str, dict[str, int]] = {
    "A01": {"three_plus": 700}, "A02": {"three_plus": 130, "deep": 470}, "A03": {"two": 600},
    "A04": {"two": 600}, "A05": {"three_plus": 700}, "A06": {"basic": 80, "two": 314, "three_plus": 106},
    "A07": {"basic": 600}, "A08": {"three_plus": 600}, "A09": {"three_plus": 600},
    "A10": {"basic": 500},
    "B01": {"three_plus": 700}, "B02": {"three_plus": 600}, "B03": {"three_plus": 650},
    "B04": {"three_plus": 650}, "B05": {"three_plus": 600}, "B06": {"three_plus": 600},
    "B07": {"deep": 600}, "B08": {"two": 600}, "B09": {"three_plus": 500},
    "B10": {"three_plus": 500},
    "C01": {"two": 500}, "C02": {"basic": 450}, "C03": {"three_plus": 432, "deep": 118},
    "C04": {"two": 400}, "C05": {"basic": 350}, "C06": {"three_plus": 500},
    "C07": {"two": 500}, "C08": {"three_plus": 400}, "C09": {"basic": 350},
    "D01": {"deep": 900}, "D02": {"deep": 800}, "D03": {"deep": 800}, "D04": {"deep": 1500},
    "E01": {"two": 456, "three_plus": 144}, "E02": {"basic": 500}, "E03": {"basic": 500},
    "E04": {"three_plus": 426, "deep": 24}, "E05": {"two": 450}, "E06": {"three_plus": 500},
    "F01": {"two": 500}, "F02": {"two": 500}, "F03": {"two": 400}, "F04": {"deep": 500},
    "F05": {"three_plus": 312, "deep": 288}, "F06": {"two": 500},
}

G_MEMBER_TIER_COUNTS: dict[str, dict[str, dict[str, int]]] = {
    "G01": {"member0": {"basic": 300}, "member1": {"basic": 300}},
    "G02": {"member0": {"three_plus": 250}, "member1": {"three_plus": 250}},
    "G03": {"member0": {"basic": 250}, "member1": {"basic": 250}},
    "G04": {"member0": {"two": 300}, "member1": {"three_plus": 300}},
    "G05": {"member0": {"two": 300}, "member1": {"two": 300}},
    "G06": {"member0": {"three_plus": 300}, "member1": {"three_plus": 300}},
    "G07": {
        "member0": {"two": 230, "three_plus": 70},
        "member1": {"basic": 70, "two": 50, "three_plus": 180},
    },
}

G_PAIR_TIER_COUNTS: dict[str, list[tuple[str, str, int]]] = {
    "G07": [
        ("two", "three_plus", 160),
        ("two", "basic", 70),
        ("three_plus", "three_plus", 20),
        ("three_plus", "two", 50),
    ],
}


def _shuffled_tiers(family: str, counts: dict[str, int], seed_tag: str = "slot") -> list[str]:
    tiers: list[str] = []
    for t in model.COMPLEXITY_TIERS:
        tiers.extend([t] * int(counts.get(t, 0)))
    keyed = []
    for idx, t in enumerate(tiers):
        k = int(hashlib.sha256(canonical_json([model.MASTER_SEED, family, seed_tag, idx, t]).encode()).hexdigest()[:16], 16)
        keyed.append((k, idx, t))
    keyed.sort()
    return [t for _, _, t in keyed]


def tier_plan() -> dict[str, dict[int, str]]:
    plan: dict[str, dict[int, str]] = {}
    for fam, counts in NON_G_TIER_COUNTS.items():
        quota = next(q for group in model.FAMILY_QUOTAS.values() for f, q in group.items() if f == fam)
        if sum(counts.values()) != quota:
            raise RuntimeError(f"tier plan mismatch {fam}: {sum(counts.values())} != {quota}")
        ordered = _shuffled_tiers(fam, counts, "slot")
        plan[fam] = {i + 1: ordered[i] for i in range(len(ordered))}
    for fam, members in G_MEMBER_TIER_COUNTS.items():
        quota_cases = model.FAMILY_QUOTAS["G"][fam]
        pair_quota = model.G_PAIR_FAMILY_QUOTAS[fam]
        for m in ("member0", "member1"):
            if sum(members[m].values()) != pair_quota:
                raise RuntimeError(f"G tier plan mismatch {fam} {m}")
        mapping: dict[int, str] = {}
        if fam in G_PAIR_TIER_COUNTS:
            combos: list[tuple[str, str]] = []
            for t0v, t1v, cnt in G_PAIR_TIER_COUNTS[fam]:
                combos.extend([(t0v, t1v)] * int(cnt))
            if len(combos) != pair_quota:
                raise RuntimeError(f"G pair combo count mismatch {fam}")
            counts = {m: {t: 0 for t in model.COMPLEXITY_TIERS} for m in ("member0", "member1")}
            keyed = []
            for idx, (t0v, t1v) in enumerate(combos):
                counts["member0"][t0v] += 1
                counts["member1"][t1v] += 1
                k = int(hashlib.sha256(canonical_json([model.MASTER_SEED, fam, "paircombo", idx, t0v, t1v]).encode()).hexdigest()[:16], 16)
                keyed.append((k, idx, t0v, t1v))
            keyed.sort()
            for pidx, (_k, _idx, t0v, t1v) in enumerate(keyed, start=1):
                mapping[2 * pidx - 1] = t0v
                mapping[2 * pidx] = t1v
            for m in ("member0", "member1"):
                expected = {t: int(members[m].get(t, 0)) for t in model.COMPLEXITY_TIERS}
                if counts[m] != expected:
                    raise RuntimeError(f"G pair combo member tier mismatch {fam} {m}")
        else:
            t0 = _shuffled_tiers(fam, members["member0"], "member0")
            t1 = _shuffled_tiers(fam, members["member1"], "member1")
            for pidx in range(1, pair_quota + 1):
                mapping[2 * pidx - 1] = t0[pidx - 1]
                mapping[2 * pidx] = t1[pidx - 1]
        if len(mapping) != quota_cases:
            raise RuntimeError(f"G mapping count mismatch {fam}")
        plan[fam] = mapping
    totals = {t: 0 for t in model.COMPLEXITY_TIERS}
    for fam, mapping in plan.items():
        for t in mapping.values():
            totals[t] += 1
    if totals != model.COMPLEXITY_QUOTAS:
        raise RuntimeError(f"global tier plan mismatch: {totals} != {model.COMPLEXITY_QUOTAS}")
    return plan


def _finalize_case(
    case: dict[str, Any],
    *,
    campaign_version: str,
    master_seed: int,
    group: str,
    family: str,
    slot: int,
    attempt: int,
    seed: int,
    id_prefix: str = "deep30k-v3",
) -> dict[str, Any]:
    case = dict(case)
    case["id"] = f"{id_prefix}:{group}:{family}:{slot:06d}"
    case["group"] = group
    case["family"] = family
    case["slot"] = int(slot)
    case["attempt"] = int(attempt)
    case["seed"] = str(seed)
    case["campaign"] = "deep30k"
    case["campaign_version"] = campaign_version
    case["generator_version"] = model.GENERATOR_VERSION
    case["features"] = list(case.get("features") or [])
    facts = dict(case.get("coverage_facts") or {})
    facts["features"] = list(case["features"])
    case["coverage_facts"] = facts
    case["execution_fingerprint"] = fp_mod.execution_fingerprint(case)
    case["normalized_fingerprint"] = fp_mod.normalized_source_fingerprint(case)
    case["semantic_core_fingerprint"] = str(case.get("semantic_core_fingerprint") or fp_mod.semantic_core_fingerprint(case))
    case["dependency_shape_fingerprint"] = str(case.get("dependency_shape_fingerprint") or fp_mod.dependency_shape_fingerprint(case))
    case["structural_fingerprint"] = case["dependency_shape_fingerprint"]
    case.setdefault("mode", "single")
    case.setdefault("inputs", [])
    return case


def _case_source_core(case: dict[str, Any]) -> str | None:
    return fp_mod.source_core_fingerprint(
        {str(k): str(v) for k, v in (case.get("files") or {}).items()},
        str(case.get("mode") or "single"),
        list(case.get("inputs") or []),
    )


def generate_campaign(*, master_seed: int, total: int, exclude_manifest: Path, **options):
    if total != model.TOTAL:
        raise ValueError(f"formal campaign total must be {model.TOTAL}, got {total}")
    return _generate_groups(tuple(model.GROUP_QUOTAS), master_seed=master_seed,
                            exclude_manifest=exclude_manifest, **options)


def _generate_groups(
    groups: tuple[str, ...],
    *,
    master_seed: int,
    exclude_manifest: Path,
    campaign_version: str = model.CAMPAIGN_VERSION,
    id_prefix: str = "deep30k-v3",
    enforce_quadratic_tiers: bool = True,
    extra_excluded_exec: set[str] | None = None,
    extra_excluded_norm: set[str] | None = None,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    total = sum(model.GROUP_QUOTAS[g] for g in groups)
    old = load_old_manifest_data(exclude_manifest)
    old_exec = set(old["execution_fps"]) | (extra_excluded_exec or set())
    old_norm = set(old["normalized_fps"]) | (extra_excluded_norm or set())
    old_core = set(old["source_core_fps"])
    tp = tier_plan() if enforce_quadratic_tiers else None
    retry_reason: dict[str, int] = {}
    retry_family: dict[str, int] = {}
    cases: list[dict[str, Any]] = []
    seen_exec: set[str] = set()
    seen_norm: set[str] = set()
    seen_core: set[str] = set()
    seen_source_core: set[str] = set()
    shape_counts: dict[str, int] = {}
    norm_unavailable: list[str] = []
    src_unavailable: list[str] = []
    authorized_pair_core_duplicates = 0

    def reject(reason: str, family: str) -> None:
        retry_reason[reason] = retry_reason.get(reason, 0) + 1
        retry_family[family] = retry_family.get(family, 0) + 1

    def admission_check(case_list: list[dict[str, Any]], *, family: str, authorized_pair: bool = False) -> tuple[bool, str]:
        nonlocal authorized_pair_core_duplicates
        for c in case_list:
            if c.get("normalized_fingerprint") is None:
                return False, "NORMALIZATION_UNAVAILABLE"
            c["source_core_fingerprint"] = _case_source_core(c)
            if c["source_core_fingerprint"] is None:
                return False, "SOURCE_CORE_UNAVAILABLE"
        fps = [str(c["execution_fingerprint"]) for c in case_list]
        nfps = [str(c["normalized_fingerprint"]) for c in case_list]
        cores = [str(c["semantic_core_fingerprint"]) for c in case_list]
        scs = [c["source_core_fingerprint"] for c in case_list]
        for fp in fps:
            if fp in old_exec:
                return False, "EXACT_OLD_DUP"
            if fp in seen_exec:
                return False, "EXACT_NEW_DUP"
        for nfp in nfps:
            if nfp in old_norm:
                return False, "NORMALIZED_OLD_DUP"
            if nfp in seen_norm:
                return False, "NORMALIZED_NEW_DUP"
        for sc in scs:
            if sc in old_core:
                return False, "CORE_OLD_DUP"
            if sc in seen_source_core:
                return False, "CORE_NEW_SOURCE_DUP"
        if len(set(cores)) > 1 or not authorized_pair:
            for core in cores:
                if core in seen_core:
                    return False, "CORE_NEW_DUP"
        else:
            # G02 authorized within-pair local-binding rename duplicate only.
            if cores[0] in seen_core:
                return False, "CORE_NEW_DUP"
            authorized_pair_core_duplicates += 1
        temp_shape = {}
        for c in case_list:
            sh = str(c["dependency_shape_fingerprint"])
            temp_shape[sh] = temp_shape.get(sh, shape_counts.get(sh, 0)) + 1
            if temp_shape[sh] > SHAPE_LIMIT:
                return False, "SHAPE_LIMIT_EXCEEDED"
        for fp in fps:
            seen_exec.add(fp)
        for nfp in nfps:
            seen_norm.add(nfp)
        for core in cores:
            seen_core.add(core)
        for sc in scs:
            seen_source_core.add(sc)
        shape_counts.update(temp_shape)
        return True, "OK"

    for group in groups:
        for family, quota in model.FAMILY_QUOTAS[group].items():
            if group == "G":
                pair_quota = model.G_PAIR_FAMILY_QUOTAS[family]
                for pair_slot in range(1, pair_quota + 1):
                    slot0 = 2 * pair_slot - 1
                    slot1 = 2 * pair_slot
                    tier0 = tp[family][slot0] if tp else "basic"
                    tier1 = tp[family][slot1] if tp else "basic"
                    accepted = False
                    for attempt in range(MAX_ATTEMPTS):
                        seed0 = fp_mod.derive_seed(master_seed, group, family, slot0, attempt)
                        seed1 = fp_mod.derive_seed(master_seed, group, family, slot1, attempt)
                        rng = random.Random(seed0)
                        try:
                            recipe = generators.propose_pair_recipe(family, pair_slot, attempt, tier0, rng)
                            recipe["member_target_tiers"] = [tier0, tier1]
                            cs, pair_meta = generators.build_pair_cases(recipe)
                            base_list = [generators.semantic_case_to_dict(c) for c in cs]
                            errs = [e for d in base_list for e in d.get("validation_errors") or []]
                            if errs:
                                reason = "VALIDATION_" + str(errs[0]).split(":", 1)[0]
                                reject(reason, family)
                                continue
                            # Pair relation metadata consistency.
                            rels = [d.get("relation") or {} for d in base_list]
                            r0, r1 = rels[0], rels[1]
                            if not r0 or not r1:
                                reject("RELATION_MISSING", family)
                                continue
                            metadata_keys = (
                                "pair_id", "relation_kind", "expected_relation",
                                "expected_before", "expected_after", "observation_paths",
                                "invariant_paths", "expected_error_kind",
                                "expected_declaration", "expected_path", "expected_reason", "transformation",
                            )
                            if any(r0.get(k) != r1.get(k) for k in metadata_keys):
                                reject("RELATION_METADATA_MISMATCH", family)
                                continue
                            if [r0.get("member_index"), r1.get("member_index")] != [0, 1] or r0.get("pair_id") != pair_meta["pair_id"]:
                                reject("RELATION_MEMBER_INDEX_MISMATCH", family)
                                continue
                            finalized = []
                            for mi, base in enumerate(base_list):
                                case = _finalize_case(
                                    base,
                                    campaign_version=campaign_version,
                                    master_seed=master_seed,
                                    group=group,
                                    family=family,
                                    slot=slot0 if mi == 0 else slot1,
                                    attempt=attempt,
                                    seed=seed0 if mi == 0 else seed1,
                                    id_prefix=id_prefix,
                                )
                                case["pair_id"] = pair_meta["pair_id"]
                                case["relation"] = rels[mi]
                                finalized.append(case)
                            authorized = (
                                str(r0.get("relation_kind")) == "EQUIVALENT_JSON"
                                and str((r0.get("transformation") or {}).get("kind")) == "rename_local_binding"
                            )
                            if not authorized and finalized[0]["semantic_core_fingerprint"] == finalized[1]["semantic_core_fingerprint"]:
                                reject("CORE_NEW_DUP", family)
                                continue
                            ok, reason = admission_check(finalized, family=family, authorized_pair=authorized)
                            if not ok:
                                reject(reason, family)
                                continue
                            # Target/complexity enforcement after finalization.
                            if any(c["actual_tier"] != c["target_tier"] for c in finalized):
                                reject("COMPLEXITY_MISMATCH", family)
                                continue
                            cases.extend(finalized)
                            accepted = True
                            break
                        except Exception as exc:
                            reject("GENERATOR_" + type(exc).__name__, family)
                            continue
                    if not accepted:
                        raise RuntimeError(
                            f"generation exhausted for {family} pair_slot={pair_slot}; retries={retry_reason}"
                        )
            else:
                for slot in range(1, quota + 1):
                    target = tp[family][slot] if tp else "basic"
                    accepted = False
                    for attempt in range(MAX_ATTEMPTS):
                        seed = fp_mod.derive_seed(master_seed, group, family, slot, attempt)
                        rng = random.Random(seed)
                        try:
                            recipe = generators.propose_recipe(group, family, rng, target, slot, attempt)
                            case_obj = generators.rebuild_case_from_recipe(recipe)
                            from .semantic_graph import compute_complexity
                            if compute_complexity(case_obj)["tier"] != target:
                                reject("COMPLEXITY_MISMATCH", family)
                                continue
                            base = generators.semantic_case_to_dict(case_obj)
                            errs = base.get("validation_errors") or []
                            if errs:
                                reason = "VALIDATION_" + str(errs[0]).split(":", 1)[0]
                                reject(reason, family)
                                continue
                            case = _finalize_case(
                                base,
                                campaign_version=campaign_version,
                                master_seed=master_seed,
                                group=group,
                                family=family,
                                slot=slot,
                                attempt=attempt,
                                seed=seed,
                                id_prefix=id_prefix,
                            )
                            if case["actual_tier"] != target:
                                reject("COMPLEXITY_MISMATCH", family)
                                continue
                            ok, reason = admission_check([case], family=family)
                            if not ok:
                                reject(reason, family)
                                continue
                            cases.append(case)
                            accepted = True
                            break
                        except Exception as exc:
                            reject("GENERATOR_" + type(exc).__name__, family)
                            continue
                    if not accepted:
                        raise RuntimeError(
                            f"generation exhausted for {group}/{family} slot={slot} target={target}; retries={retry_reason}"
                        )
    if len(cases) != total:
        raise RuntimeError(f"generated {len(cases)} cases, expected {total}")
    meta = {
        "old_manifest": {
            "path": old["path"],
            "sha256": old["sha256"],
            "count": old["count"],
            "normalization_unavailable": old["normalization_unavailable"],
            "source_core_unavailable": old["source_core_unavailable"],
            "source_core_checked": old["source_core_checked"],
        },
        "retry_stats": {
            "total_rejections": sum(retry_reason.values()),
            "by_reason": retry_reason,
            "by_family": retry_family,
        },
        "normalization_unavailable_ids": norm_unavailable,
        "source_core_unavailable_ids": src_unavailable,
        "authorized_pair_core_duplicates": authorized_pair_core_duplicates,
        "shape_counts": shape_counts,
    }
    return cases, meta


def build_manifest(
    cases: list[dict[str, Any]],
    meta: dict[str, Any],
    *,
    master_seed: int,
    baseline_head: str,
    campaign_version: str = model.CAMPAIGN_VERSION,
    old_manifest_path: Path,
) -> dict[str, Any]:
    gen_sha = generator_sha256()
    old = load_old_manifest_data(old_manifest_path)
    cov = coverage_mod.build_coverage_report(
        cases,
        old_data=old,
        retry_stats=meta["retry_stats"],
        generator_sha256=gen_sha,
        normalized_unavailable_ids=meta["normalization_unavailable_ids"],
        source_core_unavailable_ids=meta.get("source_core_unavailable_ids", []),
        authorized_pair_core_duplicates=meta.get("authorized_pair_core_duplicates", 0),
    )
    manifest = {
        "schema": "cuesmith-deep30k-manifest-v2",
        "campaign": "deep30k",
        "campaign_version": campaign_version,
        "master_seed": int(master_seed),
        "count": len(cases),
        "generator_version": model.GENERATOR_VERSION,
        "generator_sha256": gen_sha,
        "baseline_head": baseline_head,
        "old_manifest_sha256": meta["old_manifest"]["sha256"],
        "fingerprint_protocol": "four-level-v2",
        "cases_sha256": cases_digest(cases),
        "execution_fingerprints_sha256": fingerprints_digest(cases, "execution_fingerprint"),
        "normalized_fingerprints_sha256": fingerprints_digest(cases, "normalized_fingerprint"),
        "semantic_core_fingerprints_sha256": fingerprints_digest(cases, "semantic_core_fingerprint"),
        "dependency_shape_fingerprints_sha256": fingerprints_digest(cases, "dependency_shape_fingerprint"),
        "structural_fingerprints_sha256": fingerprints_digest(cases, "dependency_shape_fingerprint"),
        "quotas": {
            "groups": model.GROUP_QUOTAS,
            "families": model.FAMILY_QUOTAS,
            "complexity": model.COMPLEXITY_QUOTAS,
        },
        "coverage": cov,
        "cases": cases,
    }
    return manifest


def write_frozen_manifest(path: Path, manifest: dict[str, Any]) -> dict[str, Any]:
    if path.exists():
        raise FileExistsError(f"refusing to overwrite existing frozen manifest: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    raw = (canonical_json(manifest) + "\n").encode("utf-8")
    with path.open("xb") as f:
        f.write(raw)
        f.flush()
        os.fsync(f.fileno())
    return {
        "path": str(path.resolve()),
        "bytes": len(raw),
        "sha256": sha256_bytes(raw),
        "cases_sha256": manifest["cases_sha256"],
        "execution_fingerprints_sha256": manifest["execution_fingerprints_sha256"],
        "semantic_core_fingerprints_sha256": manifest["semantic_core_fingerprints_sha256"],
        "dependency_shape_fingerprints_sha256": manifest["dependency_shape_fingerprints_sha256"],
        "count": manifest["count"],
    }


def load_manifest(path: Path) -> tuple[dict[str, Any], str]:
    raw = path.read_bytes()
    manifest = json.loads(raw.decode("utf-8"))
    if not isinstance(manifest, dict):
        raise ValueError("manifest is not a JSON object")
    return manifest, sha256_bytes(raw)


def verify_manifest(path: Path, *, check_old_exclusion: bool = True) -> dict[str, Any]:
    manifest, raw_sha = load_manifest(path)
    errors: list[str] = []
    schema = manifest.get("schema")
    if schema not in ("cuesmith-deep30k-manifest-v2", "cuesmith-deep30k-manifest-v1"):
        errors.append("schema mismatch")
    if manifest.get("campaign") != "deep30k":
        errors.append("campaign mismatch")
    if manifest.get("campaign_version") != model.CAMPAIGN_VERSION:
        errors.append("campaign_version mismatch")
    if int(manifest.get("master_seed", -1)) != model.MASTER_SEED:
        errors.append("master_seed mismatch")
    cases = manifest.get("cases")
    if not isinstance(cases, list):
        errors.append("cases missing")
        cases = []
    count = int(manifest.get("count", -1))
    if len(cases) != count:
        errors.append(f"count mismatch {len(cases)} != {count}")
    if count != model.TOTAL:
        errors.append(f"formal count != {model.TOTAL}")
    if cases_digest(cases) != manifest.get("cases_sha256"):
        errors.append("cases_sha256 mismatch")
    for key in (
        "execution_fingerprints_sha256",
        "normalized_fingerprints_sha256",
        "semantic_core_fingerprints_sha256",
        "dependency_shape_fingerprints_sha256",
    ):
        if key in manifest or schema == "cuesmith-deep30k-manifest-v2":
            fp_key = {
                "execution_fingerprints_sha256": "execution_fingerprint",
                "normalized_fingerprints_sha256": "normalized_fingerprint",
                "semantic_core_fingerprints_sha256": "semantic_core_fingerprint",
                "dependency_shape_fingerprints_sha256": "dependency_shape_fingerprint",
            }[key]
            if fingerprints_digest(cases, fp_key) != manifest.get(key):
                errors.append(f"{key} mismatch")
    ids = [str(c.get("id")) for c in cases]
    if len(set(ids)) != len(ids):
        errors.append("duplicate ids")
    exec_fps = [str(c.get("execution_fingerprint")) for c in cases]
    if len(set(exec_fps)) != len(exec_fps):
        errors.append("duplicate execution fingerprints")
    norm_fps = [str(c.get("normalized_fingerprint")) for c in cases]
    if len(set(norm_fps)) != len(norm_fps) or any(c.get("normalized_fingerprint") is None for c in cases):
        errors.append("duplicate or missing normalized fingerprints")
    # Semantic core duplicate authorization: only within G02 pairs.
    core_groups: dict[str, list[dict[str, Any]]] = {}
    shape_counts: dict[str, int] = {}
    src_cores: list[str] = []
    for c in cases:
        core = str(c.get("semantic_core_fingerprint"))
        core_groups.setdefault(core, []).append(c)
        shape_counts[str(c.get("dependency_shape_fingerprint"))] = shape_counts.get(str(c.get("dependency_shape_fingerprint")), 0) + 1
    authorized_core_dups = 0
    unauthorized_core_dups = 0
    for core, members in core_groups.items():
        if len(members) <= 1:
            continue
        ok = (
            len(members) == 2
            and all(m.get("family") == "G02" for m in members)
            and members[0].get("pair_id") == members[1].get("pair_id")
            and (members[0].get("relation") or {}).get("relation_kind") == "EQUIVALENT_JSON"
        )
        if ok:
            authorized_core_dups += 1
        else:
            unauthorized_core_dups += len(members) - 1
            errors.append(f"unauthorized semantic core duplicate: {core[:16]}")
    if unauthorized_core_dups:
        errors.append(f"unauthorized core duplicates count={unauthorized_core_dups}")
    group_counts: dict[str, int] = {}
    for g in model.GROUP_QUOTAS:
        group_counts[g] = sum(1 for c in cases if c.get("group") == g)
        if schema == "cuesmith-deep30k-manifest-v2" and group_counts[g] != model.GROUP_QUOTAS[g]:
            errors.append(f"group quota mismatch {g}: {group_counts[g]} != {model.GROUP_QUOTAS[g]}")
    if schema == "cuesmith-deep30k-manifest-v2":
        for group, qs in model.FAMILY_QUOTAS.items():
            for fam, q in qs.items():
                n = sum(1 for c in cases if c.get("family") == fam)
                if n != q:
                    errors.append(f"family quota mismatch {fam}: {n} != {q}")
    tier_counts = {t: 0 for t in model.COMPLEXITY_TIERS}
    for c in cases:
        actual = str(c.get("actual_tier") or coverage_mod.complexity_class_from_case(c))
        if actual in tier_counts:
            tier_counts[actual] += 1
        if schema == "cuesmith-deep30k-manifest-v2":
            if c.get("target_tier") != actual:
                errors.append(f"target/actual tier mismatch {c.get('id')}: {c.get('target_tier')} != {actual}")
                break
        if c.get("group") == "G":
            if not c.get("pair_id"):
                errors.append(f"G case missing pair_id {c.get('id')}")
                break
            rel = c.get("relation")
            if not isinstance(rel, dict):
                errors.append(f"G case missing relation {c.get('id')}")
                break
            if rel.get("pair_id") != c.get("pair_id"):
                errors.append(f"G relation pair_id mismatch {c.get('id')}")
                break
    if schema == "cuesmith-deep30k-manifest-v2":
        for t, exp in model.COMPLEXITY_QUOTAS.items():
            if tier_counts[t] != exp:
                errors.append(f"complexity quota mismatch {t}: {tier_counts[t]} != {exp}")
    # Pair integrity and metadata consistency.
    g_pairs: dict[str, list[dict[str, Any]]] = {}
    for c in cases:
        if c.get("group") == "G":
            g_pairs.setdefault(str(c.get("pair_id")), []).append(c)
    for pid, members in g_pairs.items():
        if len(members) != 2:
            errors.append(f"pair {pid} member count {len(members)} != 2")
            break
        members.sort(key=lambda c: int((c.get("relation") or {}).get("member_index", -1)))
        r0, r1 = members[0].get("relation") or {}, members[1].get("relation") or {}
        if [r0.get("member_index"), r1.get("member_index")] != [0, 1]:
            errors.append(f"pair {pid} member_index invalid")
            break
        for k in ("pair_id", "relation_kind", "expected_relation", "expected_before", "expected_after", "observation_paths", "invariant_paths", "expected_error_kind", "expected_declaration", "expected_path", "expected_reason", "transformation"):
            if r0.get(k) != r1.get(k):
                errors.append(f"pair {pid} relation metadata mismatch {k}")
                break
    if max(shape_counts.values(), default=0) > SHAPE_LIMIT:
        errors.append(f"dependency shape density exceeded {SHAPE_LIMIT}")
    if schema == "cuesmith-deep30k-manifest-v2" and len(shape_counts) < MIN_SHAPES:
        errors.append(f"dependency shape count below {MIN_SHAPES}: {len(shape_counts)}")
    if schema == "cuesmith-deep30k-manifest-v2":
        if manifest.get("generator_version") != model.GENERATOR_VERSION or manifest.get("generator_sha256") != generator_sha256():
            errors.append("generator identity mismatch")
        positives = sum(c.get("intent") == "positive" for c in cases)
        if not 65 * len(cases) <= positives * 100 <= 75 * len(cases):
            errors.append("positive intent ratio outside 65-75%")
        if len(g_pairs) != 2000:
            errors.append("expected 2000 distinct pairs")
    # Recompute 4-level fingerprints from current source/recipe for all cases.
    for c in cases:
        if schema == "cuesmith-deep30k-manifest-v2":
            if rd.case_execution_fingerprint(c) != c.get("execution_fingerprint"):
                errors.append(f"recomputed execution fingerprint mismatch {c.get('id')}")
                break
            if fp_mod.normalized_source_fingerprint(c) != c.get("normalized_fingerprint"):
                errors.append(f"recomputed normalized fingerprint mismatch {c.get('id')}")
                break
            try:
                rebuilt = generators.rebuild_case_from_recipe(c.get("semantic_recipe") or {})
                actual = generators.semantic_case_to_dict(rebuilt)
                fields = ("files", "mode", "inputs", "actual_tier", "target_tier", "intent",
                          "generation_intent", "relation", "negative_witness",
                          "semantic_core_fingerprint", "dependency_shape_fingerprint")
                different = [k for k in fields if actual.get(k) != c.get(k)]
                if actual["validation_errors"] or different or rebuilt.family != c["family"]:
                    errors.append(f"semantic rebuild mismatch {c['id']}: {different} {actual['validation_errors']}")
                    break
            except Exception as exc:
                errors.append(f"semantic rebuild failed {c.get('id')}: {type(exc).__name__}: {exc}")
                break
            sc = _case_source_core(c)
            if sc is None or sc != c.get("source_core_fingerprint"):
                errors.append(f"source core missing or incorrect {c.get('id')}")
                break
            src_cores.append(sc)
    if schema == "cuesmith-deep30k-manifest-v2":
        if len(set(src_cores)) != len(cases) or manifest.get("coverage", {}).get("unique_source_cores") != len(set(src_cores)):
            errors.append("source core uniqueness or coverage mismatch")
    old_intersections = {"execution": 0, "normalized": 0, "source_core": 0}
    old_source_core_audit = {"checked": 0, "unavailable": [], "coverage": 0.0}
    if check_old_exclusion and manifest.get("old_manifest_sha256") == OLD_MANIFEST_SHA256:
        try:
            old = load_old_manifest_data(OLD_MANIFEST_PATH)
            old_intersections["execution"] = len(set(exec_fps) & old["execution_fps"])
            old_intersections["normalized"] = len(set(norm_fps) & old["normalized_fps"])
            old_intersections["source_core"] = len(set(src_cores) & old["source_core_fps"])
            old_source_core_audit = {
                "checked": old.get("source_core_checked", 0),
                "unavailable": old.get("source_core_unavailable", []),
                "coverage": (old.get("source_core_checked", 0) / old.get("count", 10000)) if old.get("count") else 0.0,
            }
            if old_intersections["execution"] != 0:
                errors.append("old execution fingerprint intersection non-zero")
            if old_intersections["normalized"] != 0:
                errors.append("old normalized fingerprint intersection non-zero")
            if old_intersections["source_core"] != 0:
                errors.append("old source core fingerprint intersection non-zero")
            if old_source_core_audit["unavailable"]:
                errors.append("old source core audit has unavailable inputs")
        except Exception as exc:
            errors.append(f"old manifest exclusion check failed closed: {type(exc).__name__}: {exc}")
    elif check_old_exclusion and schema == "cuesmith-deep30k-manifest-v2":
        errors.append("old manifest sha mismatch; exclusion cannot be certified")
    return {
        "path": str(path.resolve()),
        "sha256": raw_sha,
        "schema": schema,
        "count": len(cases),
        "unique_ids": len(set(ids)),
        "unique_execution_fingerprints": len(set(exec_fps)),
        "unique_normalized_fingerprints": len(set(norm_fps)),
        "unique_semantic_cores": len(core_groups),
        "authorized_pair_core_duplicates": authorized_core_dups,
        "unauthorized_core_duplicates": unauthorized_core_dups,
        "unique_dependency_shapes": len(shape_counts),
        "structural_signature_count": len(shape_counts),
        "max_cases_per_structural_signature": max(shape_counts.values(), default=0),
        "group_counts": group_counts,
        "complexity_counts": tier_counts,
        "old_intersections": old_intersections,
        "old_source_core_audit": old_source_core_audit,
        "errors": errors,
        "valid": len(errors) == 0,
    }


# ---------------- preflight generation (offline, <=300) ----------------
def _manifest_fp_sets(manifest: dict[str, Any]) -> tuple[set[str], set[str], set[str]]:
    execs = {str(c.get("execution_fingerprint")) for c in manifest.get("cases") or [] if c.get("execution_fingerprint")}
    norms = {str(c.get("normalized_fingerprint")) for c in manifest.get("cases") or [] if c.get("normalized_fingerprint")}
    cores = set()
    for c in manifest.get("cases") or []:
        sc = _case_source_core(c)
        if sc:
            cores.add(sc)
    return execs, norms, cores


def generate_preflight_cases(
    *,
    seed: int,
    count: int,
    exclude_manifest: Path,
    formal_manifest_path: Path | None = None,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    if int(seed) == model.MASTER_SEED:
        raise ValueError("preflight refuses formal seed")
    if not (1 <= int(count) <= model.PREFLIGHT_MAX):
        raise ValueError("preflight count exceeds 300")
    old = load_old_manifest_data(exclude_manifest)
    if formal_manifest_path is None or not Path(formal_manifest_path).is_file():
        raise ValueError("preflight requires a formal exclusion manifest")
    from .authorization import _case_fp_sets
    formal_obj, formal_sha = load_manifest(Path(formal_manifest_path))
    formal_sets = _case_fp_sets(formal_obj)
    old_exec, old_norm, old_core = old["execution_fps"], old["normalized_fps"], old["source_core_fps"]
    f_exec, f_norm, f_core = formal_sets
    flat_families = [
        (g, fam)
        for g in ("A", "B", "C", "D", "E", "F", "G")
        for fam in model.FAMILY_QUOTAS[g]
    ]
    cases: list[dict[str, Any]] = []
    seen_exec: set[str] = set()
    seen_norm: set[str] = set()
    seen_core: set[str] = set()
    seen_src: set[str] = set()
    shape_counts: dict[str, int] = {}
    retry_reason: dict[str, int] = {}
    retry_family: dict[str, int] = {}
    idx = 0
    while len(cases) < count:
        g, fam = flat_families[idx % len(flat_families)]
        slot = idx // len(flat_families) + 1
        idx += 1
        accepted = False
        for attempt in range(MAX_ATTEMPTS):
            try:
                s = fp_mod.derive_seed(int(seed), g, fam, slot, attempt)
                rng = random.Random(s)
                if g == "G":
                    recipe = generators.propose_pair_recipe(fam, slot, attempt, "deep", rng)
                    # preflight stores only one member recipe structure via non-pair generation;
                    # use a single member for preflight budget accounting.
                    recipe = mutations.propose_pair_recipe(fam, slot, attempt, rng, "deep")
                    case_obj = mutations.BUILDERS[fam](recipe, attempt % 2)
                else:
                    recipe = generators.propose_recipe(g, fam, rng, "deep", slot, attempt)
                    case_obj = generators.rebuild_case_from_recipe(recipe)
                from .semantic_graph import build_semantic_graph, compute_complexity, extract_semantic_slice

                graph = build_semantic_graph(case_obj)
                relevant = extract_semantic_slice(case_obj, graph)
                actual = compute_complexity(case_obj, graph, relevant)["tier"]
                case_obj.target_tier = actual
                case_obj.recipe["tier"] = actual
                base = generators.semantic_case_to_dict(case_obj)
                errs = base.get("validation_errors") or []
                # Re-validate after target alignment; only genuine errors remain.
                if errs:
                    candidate_errors = [e for e in errs if not e.startswith("COMPLEXITY_MISMATCH")]
                    if candidate_errors:
                        reject_key = "VALIDATION_" + str(candidate_errors[0]).split(":", 1)[0]
                        retry_reason[reject_key] = retry_reason.get(reject_key, 0) + 1
                        retry_family[fam] = retry_family.get(fam, 0) + 1
                        continue
                case = dict(base)
                case["id"] = f"deep30k-preflight-v2:{idx:06d}"
                case["group"] = g
                case["family"] = fam
                case["slot"] = slot
                case["attempt"] = attempt
                case["seed"] = str(s)
                case["campaign"] = "deep30k-preflight"
                case["campaign_version"] = model.CAMPAIGN_VERSION
                case["generator_version"] = model.GENERATOR_VERSION
                case["execution_fingerprint"] = fp_mod.execution_fingerprint(case)
                case["normalized_fingerprint"] = fp_mod.normalized_source_fingerprint(case)
                case["semantic_core_fingerprint"] = str(case.get("semantic_core_fingerprint") or fp_mod.semantic_core_fingerprint(case))
                case["dependency_shape_fingerprint"] = str(case.get("dependency_shape_fingerprint") or fp_mod.dependency_shape_fingerprint(case))
                case["structural_fingerprint"] = case["dependency_shape_fingerprint"]
                sc = _case_source_core(case)
                if case["normalized_fingerprint"] is None or sc is None:
                    raise ValueError("normalization/source-core unavailable")
                if case["execution_fingerprint"] in old_exec or case["execution_fingerprint"] in f_exec or case["execution_fingerprint"] in seen_exec:
                    raise ValueError("EXACT_DUP")
                if case["normalized_fingerprint"] in old_norm or case["normalized_fingerprint"] in f_norm or case["normalized_fingerprint"] in seen_norm:
                    raise ValueError("NORMALIZED_DUP")
                if sc in old_core or sc in f_core or sc in seen_src:
                    raise ValueError("CORE_DUP")
                sh = case["dependency_shape_fingerprint"]
                if shape_counts.get(sh, 0) + 1 > SHAPE_LIMIT:
                    raise ValueError("SHAPE_LIMIT")
                seen_exec.add(case["execution_fingerprint"])
                seen_norm.add(case["normalized_fingerprint"])
                seen_core.add(case["semantic_core_fingerprint"])
                seen_src.add(sc)
                case["source_core_fingerprint"] = sc
                shape_counts[sh] = shape_counts.get(sh, 0) + 1
                cases.append(case)
                accepted = True
                break
            except Exception as exc:
                rk = type(exc).__name__ + ":" + str(exc)[:40]
                retry_reason[rk] = retry_reason.get(rk, 0) + 1
                retry_family[fam] = retry_family.get(fam, 0) + 1
                continue
        if not accepted:
            raise RuntimeError(f"preflight generation exhausted for {fam} at idx={idx}")
    meta = {
        "seed": int(seed),
        "count": len(cases),
        "old_manifest": {
            "path": old["path"],
            "sha256": old["sha256"],
            "count": old["count"],
        },
        "formal_manifest_sha256": formal_sha,
        "retry_stats": {
            "total_rejections": sum(retry_reason.values()),
            "by_reason": retry_reason,
            "by_family": retry_family,
        },
        "normalization_unavailable_ids": [],
        "source_core_unavailable_ids": [],
    }
    return cases, meta


def build_preflight_manifest(
    cases: list[dict[str, Any]],
    meta: dict[str, Any],
    *,
    seed: int,
    baseline_head: str,
) -> dict[str, Any]:
    return {
        "schema": "cuesmith-deep30k-preflight-manifest-v2",
        "campaign": "deep30k-preflight",
        "campaign_version": model.CAMPAIGN_VERSION,
        "master_seed": int(seed),
        "count": len(cases),
        "generator_version": model.GENERATOR_VERSION,
        "generator_sha256": generator_sha256(),
        "baseline_head": baseline_head,
        "old_manifest_sha256": meta["old_manifest"]["sha256"],
        "formal_manifest_sha256": meta.get("formal_manifest_sha256"),
        "cases_sha256": cases_digest(cases),
        "execution_fingerprints_sha256": fingerprints_digest(cases, "execution_fingerprint"),
        "normalized_fingerprints_sha256": fingerprints_digest(cases, "normalized_fingerprint"),
        "semantic_core_fingerprints_sha256": fingerprints_digest(cases, "semantic_core_fingerprint"),
        "dependency_shape_fingerprints_sha256": fingerprints_digest(cases, "dependency_shape_fingerprint"),
        "retry_stats": meta.get("retry_stats"),
        "cases": cases,
    }
