from __future__ import annotations

from dataclasses import dataclass, field
from typing import Any


@dataclass
class SeverityAssessment:
    suggested_score: float
    confidence: str
    reasons: list[str] = field(default_factory=list)
    needs_manual_review: bool = False


def assess_severity(record: dict[str, Any]) -> SeverityAssessment:
    cat = str(record.get("primary_category", "HARNESS_ERROR"))
    subtype = str(record.get("json_subtype") or "")
    score = 0.0
    confidence = "medium"
    reasons: list[str] = []
    manual = False
    if cat == "MATCH_JSON":
        score = 0.0
        confidence = "high"
        reasons.append("successful JSON match")
    elif cat == "MATCH_REJECT":
        score = 0.0
        confidence = "high"
        reasons.append("compatible rejection diagnose")
    elif cat == "WRONG_ACCEPT":
        score = 8.5
        confidence = "high"
        reasons.append("official rejected but candidate accepted")
    elif cat == "WRONG_REJECT":
        score = 7.5
        confidence = "high"
        reasons.append("official accepted but candidate rejected")
    elif cat == "JSON_MISMATCH":
        if subtype == "MISSING_FIELD":
            score = 9.0
            reasons.append("candidate silently dropped field")
        elif subtype == "EXTRA_FIELD":
            score = 8.5
            reasons.append("candidate emitted extra field")
        elif subtype == "WRONG_LIST_LENGTH" or subtype == "WRONG_LIST_ORDER":
            score = 8.5
            reasons.append("list shape/order mismatch")
        elif subtype == "WRONG_TYPE":
            score = 8.5
            reasons.append("strict type mismatch")
        elif subtype == "STALE_DERIVED_VALUE":
            score = 8.5
            reasons.append("stale derived value")
        elif subtype == "INSTANCE_LEAK":
            score = 9.0
            reasons.append("instance leak")
        else:
            score = 8.5
            reasons.append("silent scalar/value mismatch")
        manual = True
    elif cat == "CANDIDATE_RESOURCE_LIMIT":
        score = 7.5
        confidence = "high"
        reasons.append("resource limit on normal input")
    elif cat == "CANDIDATE_TIMEOUT":
        score = 8.5
        confidence = "high"
        reasons.append("candidate timeout")
    elif cat == "CANDIDATE_CRASH":
        score = 9.5
        confidence = "high"
        reasons.append("candidate crash/abnormal exit")
    elif cat == "REJECT_KIND_DIFF":
        score = 3.5
        reasons.append("rejection kind diagnostic difference")
    elif cat == "REJECT_PATH_DIFF":
        score = 2.5
        reasons.append("rejection path diagnostic difference")
    elif cat == "REJECT_DETAIL_DIFF":
        score = 2.0
        reasons.append("rejection detail/aggregation difference")
    elif cat == "UNKNOWN_REJECT":
        score = 4.0
        reasons.append("unclassified rejection diagnostic")
        manual = True
    elif cat == "INVALID_TOOL_OUTPUT":
        score = 5.0
        reasons.append("exit 0 with invalid JSON output")
        manual = True
    elif cat == "OFFICIAL_FAULT":
        score = 0.0
        confidence = "high"
        reasons.append("official oracle fault; not attributed to candidate implementation")
        manual = True
    elif cat == "HARNESS_ERROR":
        score = 0.0
        confidence = "high"
        reasons.append("harness error; not attributed to candidate implementation")
        manual = True
    else:
        score = 4.0
        reasons.append(f"unknown category {cat}")
        manual = True
    if record.get("intent") == "negative" and cat in ("WRONG_REJECT", "REJECT_DETAIL_DIFF"):
        reasons.append("negative-control context considered")
    return SeverityAssessment(score, confidence, reasons, manual)
