from __future__ import annotations

import hashlib
import json
from collections import defaultdict
from typing import Any

from .severity import assess_severity


def _abstract_path(path: str) -> str:
    # Keep structural shape, drop concrete numeric indices/field identifiers beyond depth.
    out = []
    depth = 0
    for ch in path:
        if ch == ".":
            depth += 1
            out.append(".")
        elif ch == "[":
            out.append("[")
        elif ch == "]":
            out.append("]")
        else:
            if not out or out[-1] in (".", "["):
                out.append("*")
    return "".join(out)


def failure_cluster_signature(record: dict[str, Any]) -> tuple[Any, ...]:
    first_diff = record.get("first_difference_kind") or record.get("json_subtype") or ""
    path = _abstract_path(str(record.get("first_difference_path") or ""))
    diag = record.get("official_kind") or record.get("candidate_kind") or ""
    if isinstance(diag, list):
        diag = tuple(diag)
    shape = record.get("dependency_shape") or record.get("complexity_class") or ""
    features = tuple(sorted(record.get("semantic_features") or record.get("features") or []))
    return (
        str(record.get("primary_category") or ""),
        features[:3],
        str(first_diff),
        path,
        str(diag),
        str(shape),
    )


def cluster_failures(records: list[dict[str, Any]]) -> dict[str, Any]:
    groups: dict[tuple[Any, ...], list[dict[str, Any]]] = defaultdict(list)
    for rec in records:
        if rec.get("primary_category") in ("MATCH_JSON", "MATCH_REJECT"):
            continue
        groups[failure_cluster_signature(rec)].append(rec)
    clusters = []
    for idx, (sig, members) in enumerate(sorted(groups.items(), key=lambda kv: (-len(kv[1]), str(kv[0])))):
        rep = members[0]
        sev = assess_severity(rep)
        clusters.append(
            {
                "cluster_id": f"cluster-{idx + 1:04d}",
                "member_ids": [str(m.get("id")) for m in members],
                "member_count": len(members),
                "representative_case": rep.get("id"),
                "signature": [list(x) if isinstance(x, tuple) else x for x in sig],
                "suspected_root_cause": f"{rep.get('primary_category')} / {rep.get('json_subtype') or rep.get('official_kind') or ''}",
                "confidence": "medium",
                "suggested_severity": sev.suggested_score,
            }
        )
    return {
        "schema": "cuesmith-deep30k-clusters-v1",
        "failed_record_count": sum(1 for r in records if r.get("primary_category") not in ("MATCH_JSON", "MATCH_REJECT")),
        "cluster_count": len(clusters),
        "clusters": clusters,
        "note": "Clustering is advisory; all original failure records remain authoritative and are never deleted.",
    }


def suggest_minimization_steps(case: dict[str, Any]) -> list[str]:
    """Suggest safe minimization operations; does not execute tools."""
    steps: list[str] = []
    files = case.get("files") or {}
    text = "\n".join(str(v) for v in files.values())
    if "&" in text:
        steps.append("simplify conjunction")
    if "|" in text:
        steps.append("simplify choice")
    if "for " in text:
        steps.append("shorten comprehension")
    if "?" in text:
        steps.append("remove unrelated optional field")
    if len(files) > 1:
        steps.append("reduce file count")
    if "[" in text:
        steps.append("shorten list")
    if "{" in text:
        steps.append("remove independent declaration")
    if len(text) > 512:
        steps.append("shorten string/nested literal")
    return steps
