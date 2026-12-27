"""Independent coverage, deduplication and semantic-shape reporting."""
from __future__ import annotations

from collections import Counter, defaultdict
from typing import Any

from . import fingerprints as fp_mod
from . import model


def complexity_class_from_case(case: dict[str, Any]) -> str:
    return str((case.get("structural_ir") or {}).get("complexity", {}).get("tier") or "basic")


def build_coverage_report(
    cases: list[dict[str, Any]],
    *,
    old_data: dict[str, Any],
    retry_stats: dict[str, Any],
    generator_sha256: str,
    normalized_unavailable_ids: list[str],
    source_core_unavailable_ids: list[str],
    authorized_pair_core_duplicates: int = 0,
) -> dict[str, Any]:
    total = len(cases)
    exec_counts = Counter(str(c.get("execution_fingerprint")) for c in cases)
    norm_counts = Counter(str(c.get("normalized_fingerprint")) for c in cases)
    core_counts = Counter(str(c.get("semantic_core_fingerprint")) for c in cases)
    shape_counts = Counter(str(c.get("dependency_shape_fingerprint")) for c in cases)
    core_dupes_unauthorized = sum(v - 1 for v in core_counts.values() if v > 1) - authorized_pair_core_duplicates
    source_core_fps: set[str] = set()
    for c in cases:
        sc = fp_mod.source_core_fingerprint(c.get("files") or {}, str(c.get("mode")), list(c.get("inputs") or []))
        if sc:
            source_core_fps.add(sc)
    old_exec = old_data.get("execution_fps", set())
    old_norm = old_data.get("normalized_fps", set())
    old_core = old_data.get("source_core_fps", set())
    exec_intersection = sorted(set(exec_counts) & old_exec)
    norm_intersection = sorted(set(norm_counts) & old_norm)
    core_intersection = sorted(source_core_fps & old_core)

    group_counts = Counter(str(c.get("group")) for c in cases)
    family_counts = Counter(str(c.get("family")) for c in cases)
    complexity_counts = Counter(complexity_class_from_case(c) for c in cases)
    intent_counts = Counter(str(c.get("intent")) for c in cases)
    feature_counts = Counter()
    mech_counts = Counter()
    ast_dist = Counter()
    dep_dist = Counter()
    scope_dist = Counter()
    comp_dist = Counter()
    file_dist = Counter()
    optional_markers = 0
    required_markers = 0
    unrestricted = 0
    scaffold_hits = 0
    disconnected_count = 0
    binding_mismatch_count = 0
    generator_invalid_count = 0
    d04_topology_counts = Counter()
    group_mechanism_intersections = Counter()
    family_stats: dict[str, dict[str, Any]] = {}
    fam_cores: dict[str, set[str]] = defaultdict(set)
    fam_shapes: dict[str, Counter] = defaultdict(Counter)
    fam_tiers: dict[str, Counter] = defaultdict(Counter)
    fam_intents: dict[str, Counter] = defaultdict(Counter)
    for c in cases:
        fam = str(c.get("family"))
        facts = c.get("coverage_facts") or {}
        for f in c.get("features") or []:
            feature_counts[str(f)] += 1
        for m in facts.get("mechanisms") or []:
            mech_counts[str(m)] += 1
        ast_dist[str(facts.get("ast_depth"))] += 1
        dep_dist[str(facts.get("dependency_depth"))] += 1
        scope_dist[str(facts.get("scope_depth"))] += 1
        comp_dist[str(facts.get("comprehension_depth"))] += 1
        file_dist[str(facts.get("file_count"))] += 1
        optional_markers += sum(1 for n in [] if n)
        # optional/required markers from rendered source tokens (cheap conservative scan)
        txt = "\n".join(str(v) for v in (c.get("files") or {}).values())
        optional_markers += sum(1 for _ in __import__("re").finditer(r"\w+\?:", txt))
        required_markers += sum(1 for _ in __import__("re").finditer(r"\w+!:", txt))
        if "shape_aux_" in txt or "tier_aux_" in txt:
            scaffold_hits += 1
        errors = c.get("validation_errors") or []
        if any(e.startswith("BINDING_IDENTITY") for e in errors):
            binding_mismatch_count += 1
        if any(e.startswith("D04_DISCONNECTED") for e in errors):
            disconnected_count += 1
        if errors:
            generator_invalid_count += 1
        if c.get("family") == "D04":
            d04_topology_counts[str((c.get("semantic_recipe") or {}).get("topology"))] += 1
        groups = set(facts.get("semantic_groups") or [])
        if {"4A", "4B", "4C"} <= groups:
            group_mechanism_intersections["4A_4B_4C"] += 1
        if {"4A", "4B"} <= groups:
            group_mechanism_intersections["4A_4B"] += 1
        if {"4A", "4C"} <= groups:
            group_mechanism_intersections["4A_4C"] += 1
        if {"4B", "4C"} <= groups:
            group_mechanism_intersections["4B_4C"] += 1
        fam_cores[fam].add(str(c.get("semantic_core_fingerprint")))
        fam_shapes[fam][str(c.get("dependency_shape_fingerprint"))] += 1
        fam_tiers[fam][complexity_class_from_case(c)] += 1
        fam_intents[fam][str(c.get("intent"))] += 1
    for fam in model.FAMILY_QUOTAS_KEYS if hasattr(model, "FAMILY_QUOTAS_KEYS") else sorted(family_counts):
        family_stats[fam] = {
            "count": family_counts.get(fam, 0),
            "unique_semantic_cores": len(fam_cores.get(fam, set())),
            "dependency_shape_count": len(fam_shapes.get(fam, {})),
            "max_shape_density": max(fam_shapes.get(fam, Counter()).values(), default=0),
            "complexity": dict(sorted(fam_tiers.get(fam, Counter()).items())),
            "intent": dict(sorted(fam_intents.get(fam, Counter()).items())),
        }
    positive = intent_counts.get("positive", 0)
    top_cores = [
        {"fingerprint": k, "count": v}
        for k, v in sorted(core_counts.items(), key=lambda kv: (-kv[1], kv[0]))[:20]
    ]
    top_shapes = [
        {"fingerprint": k, "count": v}
        for k, v in sorted(shape_counts.items(), key=lambda kv: (-kv[1], kv[0]))[:20]
    ]
    top_feature = sorted(feature_counts.items(), key=lambda kv: (-kv[1], kv[0]))[:30]
    family_quota_exact = all(
        family_counts.get(f, 0) == q
        for group, qs in model.FAMILY_QUOTAS.items()
        for f, q in qs.items()
    )
    group_quota_exact = all(group_counts.get(g, 0) == q for g, q in model.GROUP_QUOTAS.items())
    return {
        "schema": "cuesmith-deep30k-coverage-v2",
        "campaign": model.CAMPAIGN_NAME,
        "campaign_version": model.CAMPAIGN_VERSION,
        "generator_sha256": generator_sha256,
        "total_cases": total,
        "total": total,
        "unique_execution": len(exec_counts),
        "unique_normalized": len(norm_counts),
        "execution_fingerprint_count": len(exec_counts),
        "execution_fingerprint_unique": len(exec_counts) == total,
        "normalized_fingerprint_count": len(norm_counts),
        "normalized_fingerprint_unique": len(norm_counts) == total,
        "unique_semantic_cores": len(core_counts),
        "authorized_pair_core_duplicates": authorized_pair_core_duplicates,
        "unauthorized_core_duplicates": core_dupes_unauthorized,
        "unique_dependency_shapes": len(shape_counts),
        "unique_source_cores": len(source_core_fps),
        "max_shape_density": max(shape_counts.values(), default=0),
        "max_cases_per_structural_signature": max(shape_counts.values(), default=0),
        "structural_signature_count": len(shape_counts),
        "structural_signature_density_gt_30": sum(1 for v in shape_counts.values() if v > 30),
        "unrelated_scaffold_count": scaffold_hits,
        "disconnected_transform_count": disconnected_count,
        "binding_identity_mismatch": binding_mismatch_count,
        "generator_invalid": generator_invalid_count,
        "historical_core_audit_coverage": (
            len(old_data.get("source_core_fps", set())) / old_data.get("count", 10000)
            if old_data.get("count")
            else 0.0
        ),
        "historical_source_core_checked": len(old_data.get("source_core_fps", set())),
        "historical_source_core_unavailable": list(old_data.get("source_core_unavailable", [])),
        "positive_intent_ratio": round(positive / total, 6) if total else 0.0,
        "intent_distribution": dict(sorted(intent_counts.items())),
        "actual_complexity_distribution": dict(sorted(complexity_counts.items())),
        "complexity_actual": {t: complexity_counts.get(t, 0) for t in model.COMPLEXITY_TIERS},
        "complexity_quota_targets": dict(model.COMPLEXITY_QUOTAS),
        "complexity_exact": all(complexity_counts.get(t, 0) == q for t, q in model.COMPLEXITY_QUOTAS.items()),
        "group_quota_actual": {g: group_counts.get(g, 0) for g in model.GROUP_QUOTAS},
        "group_quota_targets": dict(model.GROUP_QUOTAS),
        "group_quotas_exact": group_quota_exact,
        "family_quota_actual": dict(sorted(family_counts.items())),
        "family_quota_targets": model.FAMILY_QUOTAS,
        "family_quotas_exact": family_quota_exact,
        "family_stats": family_stats,
        "feature_frequencies": dict(feature_counts),
        "mechanism_frequencies": dict(mech_counts),
        "feature_pair_count": 0,
        "feature_triple_count": 0,
        "top_features": [{"feature": k, "count": v} for k, v in top_feature],
        "top_semantic_cores": top_cores,
        "top_dependency_shapes": top_shapes,
        "group_mechanism_intersections": dict(sorted(group_mechanism_intersections.items())),
        "d04_topology_counts": dict(sorted(d04_topology_counts.items())),
        "ast_depth_distribution": dict(sorted(ast_dist.items(), key=lambda kv: int(kv[0]) if kv[0].isdigit() else 0)),
        "dependency_depth_distribution": dict(sorted(dep_dist.items(), key=lambda kv: int(kv[0]) if kv[0].isdigit() else 0)),
        "scope_depth_distribution": dict(sorted(scope_dist.items(), key=lambda kv: int(kv[0]) if kv[0].isdigit() else 0)),
        "comprehension_depth_distribution": dict(sorted(comp_dist.items(), key=lambda kv: int(kv[0]) if kv[0].isdigit() else 0)),
        "file_count_distribution": dict(sorted(file_dist.items(), key=lambda kv: int(kv[0]) if kv[0].isdigit() else 0)),
        "optional_marker_count": optional_markers,
        "required_marker_count": required_markers,
        "normalization_unavailable_ids": normalized_unavailable_ids,
        "source_core_unavailable_ids": source_core_unavailable_ids,
        "new_vs_old_execution_fingerprint_intersection_count": len(exec_intersection),
        "new_vs_old_normalized_fingerprint_intersection_count": len(norm_intersection),
        "new_vs_old_core_fingerprint_intersection_count": len(core_intersection),
        "new_vs_old_execution_fingerprint_intersection_sample": exec_intersection[:10],
        "new_vs_old_normalized_fingerprint_intersection_sample": norm_intersection[:10],
        "new_vs_old_core_fingerprint_intersection_sample": core_intersection[:10],
        "retry_stats": retry_stats,
        "rejection_statistics": retry_stats,
    }
