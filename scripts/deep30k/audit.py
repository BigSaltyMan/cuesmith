"""Independent offline audit and strict G relation evaluation (Round 2)."""
from __future__ import annotations

import hashlib
import json
import re
from collections import Counter, defaultdict
from dataclasses import dataclass
from decimal import Decimal
from typing import Any

from .semantic_ir import RelationKind, RelationOutcome

CATEGORIES = (
    "MATCH_JSON", "MATCH_REJECT", "WRONG_ACCEPT", "WRONG_REJECT", "JSON_MISMATCH",
    "REJECT_KIND_DIFF", "REJECT_PATH_DIFF", "REJECT_DETAIL_DIFF", "UNKNOWN_REJECT",
    "CANDIDATE_RESOURCE_LIMIT", "CANDIDATE_TIMEOUT", "CANDIDATE_CRASH",
    "OFFICIAL_FAULT", "HARNESS_ERROR", "INVALID_TOOL_OUTPUT",
)

_RUNTIME_MARKERS = (
    "panic:", "traceback", "segmentation fault", "stack overflow", "fatal error:", "internal error",
)
VALID_SEMANTIC_STATUSES = {"success", "semantic_reject"}
SEMANTIC_PASS_CATEGORIES = frozenset({"MATCH_JSON", "MATCH_REJECT", "REJECT_DETAIL_DIFF"})


def _reject_dup_pairs(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise ValueError(f"duplicate JSON key: {k}")
        out[k] = v
    return out


def _reject_const(x):
    raise ValueError(f"non-standard JSON constant: {x}")


def independent_parse_json(text: str) -> tuple[bool, Any, str | None]:
    try:
        val = json.loads(
            text,
            parse_float=lambda s: Decimal(s),
            parse_int=lambda s: Decimal(s),
            parse_constant=_reject_const,
            object_pairs_hook=_reject_dup_pairs,
        )
        return True, val, None
    except Exception as exc:
        return False, None, str(exc)


def _jtype(v: Any) -> str:
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "bool"
    if isinstance(v, (Decimal, int, float)):
        return "number"
    if isinstance(v, str):
        return "string"
    if isinstance(v, list):
        return "list"
    if isinstance(v, dict):
        return "object"
    return type(v).__name__


def _num_val(v: Any) -> Decimal:
    if isinstance(v, Decimal):
        return v
    return Decimal(str(v))


def independent_compare_json(a: Any, b: Any, path: str = "$") -> dict[str, Any]:
    diffs: list[dict[str, Any]] = []
    subtype = ""
    key_order_only = False
    number_repr_only = False
    if _jtype(a) != _jtype(b):
        return {
            "equal": False,
            "subtype": "WRONG_TYPE",
            "diffs": [{"path": path, "kind": "WRONG_TYPE", "actual": str(a), "expected": str(b)}],
            "key_order_only": False,
            "number_representation_only": False,
        }
    if isinstance(a, dict):
        ka, kb = list(a.keys()), list(b.keys())
        if set(ka) != set(kb):
            missing = [k for k in kb if k not in a]
            extra = [k for k in ka if k not in b]
            subtype = "MISSING_FIELD" if missing else "EXTRA_FIELD"
            for k in missing:
                diffs.append({"path": f"{path}.{k}", "kind": "MISSING_FIELD", "actual": None, "expected": b[k]})
            for k in extra:
                diffs.append({"path": f"{path}.{k}", "kind": "EXTRA_FIELD", "actual": a[k], "expected": None})
            return {"equal": False, "subtype": subtype, "diffs": diffs, "key_order_only": False, "number_representation_only": False}
        if ka != kb:
            key_order_only = True
        for k in kb:
            cmp = independent_compare_json(a[k], b[k], f"{path}.{k}")
            if not cmp["equal"]:
                diffs.extend(cmp["diffs"])
                subtype = subtype or cmp["subtype"]
            elif cmp["key_order_only"] or cmp["number_representation_only"]:
                key_order_only = key_order_only or cmp["key_order_only"]
                number_repr_only = number_repr_only or cmp["number_representation_only"]
    elif isinstance(a, list):
        if len(a) != len(b):
            return {
                "equal": False, "subtype": "WRONG_LIST_LENGTH",
                "diffs": [{"path": path, "kind": "WRONG_LIST_LENGTH", "actual": len(a), "expected": len(b)}],
                "key_order_only": False, "number_representation_only": False,
            }
        for i, (x, y) in enumerate(zip(a, b)):
            cmp = independent_compare_json(x, y, f"{path}[{i}]")
            if not cmp["equal"]:
                diffs.extend(cmp["diffs"])
                subtype = subtype or cmp["subtype"]
            elif cmp["key_order_only"] or cmp["number_representation_only"]:
                key_order_only = key_order_only or cmp["key_order_only"]
                number_repr_only = number_repr_only or cmp["number_representation_only"]
    elif isinstance(a, (Decimal, int, float)) and not isinstance(a, bool):
        if _num_val(a) != _num_val(b):
            return {
                "equal": False, "subtype": "WRONG_SCALAR",
                "diffs": [{"path": path, "kind": "WRONG_SCALAR", "actual": str(a), "expected": str(b)}],
                "key_order_only": False, "number_representation_only": False,
            }
        if isinstance(a, Decimal) and isinstance(b, Decimal):
            ra, rb = a.as_tuple(), b.as_tuple()
            if ra != rb and a == b:
                number_repr_only = True
    else:
        if a != b:
            return {
                "equal": False, "subtype": "WRONG_SCALAR",
                "diffs": [{"path": path, "kind": "WRONG_SCALAR", "actual": repr(a), "expected": repr(b)}],
                "key_order_only": False, "number_representation_only": False,
            }
    return {
        "equal": not diffs,
        "subtype": subtype,
        "diffs": diffs[:50],
        "key_order_only": key_order_only,
        "number_representation_only": number_repr_only,
    }


def _diag_signature(stderr: str) -> tuple[tuple[str, ...], tuple[tuple[str, str], ...], tuple[str, ...]]:
    kinds: list[str] = []
    pairs: list[tuple[str, str]] = []
    lines: list[str] = []
    for raw in stderr.splitlines():
        if not raw.strip() or raw[0].isspace():
            continue
        line = raw.strip()
        if ".cue:" in line:
            line = line.split(".cue: ", 1)[-1]
        if re.match(r"^[A-Za-z0-9_#.\[\]\"]+:\s*", line):
            path = line.split(":", 1)[0].strip()
        else:
            path = ""
        low = line.lower()
        if "unreferenced alias or let" in low or "cannot have both alias and field" in low:
            kind = "StaticError"
        elif "cyclic" in low or "structural cycle" in low:
            kind = "CycleError"
        elif "reference" in low and ("not found" in low or "undefined" in low) or "undefined reference" in low:
            kind = "UndefinedRef"
        elif any(s in low for s in ("conflicting", "mismatched", "not allowed", "cannot apply", "invalid operation")):
            kind = "ValueConflict"
        elif any(s in low for s in ("incomplete", "non-concrete", "not concrete")):
            kind = "Incomplete"
        elif "expected" in low or "syntax" in low or "parse" in low:
            kind = "SyntaxError"
        elif any(s in low for s in ("resource limit", "exceeds limit", "limit exceeded", "max_eval_steps")):
            kind = "ResourceLimit"
        else:
            kind = "UnknownReject"
        kinds.append(kind)
        pairs.append((kind, path))
        lines.append(re.sub(r"\s+", " ", line))
    kinds_sig = tuple(sorted(set(kinds))) if kinds else ("UnknownReject",)
    paths_sig = tuple(sorted(set(pairs))) if pairs else (("UnknownReject", ""),)
    return kinds_sig, paths_sig, tuple(sorted(lines))


def _has_resource(stderr: str) -> bool:
    low = stderr.lower()
    return any(s in low for s in ("resource limit", "exceeds limit", "limit exceeded", "max_eval_steps", "output bytes"))


def independent_tool_result(raw: dict[str, Any]) -> dict[str, Any]:
    if not isinstance(raw, dict) or any(not isinstance(raw.get(k, ""), str) for k in ("stdout", "stderr")):
        return {"status": "invalid_output", "value": None, "stderr": "", "detail": "malformed evidence"}
    if raw.get("decode_error"):
        return {"status": "invalid_output", "value": None, "stderr": raw.get("stderr", ""), "detail": "decode_error"}
    if raw.get("timed_out"):
        return {"status": "timeout", "value": None, "stderr": raw.get("stderr", ""), "detail": "timeout"}
    rc = raw.get("returncode")
    stdout = raw.get("stdout", "")
    stderr = raw.get("stderr", "")
    if type(rc) is not int or rc < 0 or rc > 2:
        return {"status": "crash", "value": None, "stderr": stderr, "detail": f"exit {rc}"}
    if rc == 0:
        ok, val, err = independent_parse_json(stdout)
        if not ok:
            return {"status": "invalid_output", "value": None, "stderr": stderr, "detail": str(err)}
        return {"status": "success", "value": val, "stderr": stderr, "detail": ""}
    low = stderr.lower()
    if not stderr.strip() or any(m in low for m in _RUNTIME_MARKERS):
        return {"status": "crash", "value": None, "stderr": stderr, "detail": "runtime/empty reject"}
    if _has_resource(stderr):
        return {"status": "semantic_resource", "value": None, "stderr": stderr, "detail": "resource limit"}
    return {"status": "semantic_reject", "value": None, "stderr": stderr, "detail": "reject"}


def independent_classify_record(record: dict[str, Any]) -> dict[str, Any]:
    if record.get("harness_error"):
        return {"category": "HARNESS_ERROR", "detail": str(record.get("harness_error")), "official": {"status": "harness_error"}, "candidate": {"status": "harness_error"}}
    off_raw = record.get("official") or {}
    cand_raw = record.get("candidate") or {}
    off = independent_tool_result(off_raw)
    cand = independent_tool_result(cand_raw)
    if off["status"] in ("timeout", "crash", "invalid_output", "semantic_resource"):
        return {"category": "OFFICIAL_FAULT", "detail": off["detail"], "official": off, "candidate": cand}
    if cand["status"] == "timeout":
        return {"category": "CANDIDATE_TIMEOUT", "detail": "candidate timeout", "official": off, "candidate": cand}
    if cand["status"] == "crash":
        return {"category": "CANDIDATE_CRASH", "detail": "candidate crash", "official": off, "candidate": cand}
    if cand["status"] == "invalid_output":
        return {"category": "INVALID_TOOL_OUTPUT", "detail": cand["detail"], "official": off, "candidate": cand}
    if cand["status"] == "semantic_resource":
        return {"category": "CANDIDATE_RESOURCE_LIMIT", "detail": "candidate resource limit", "official": off, "candidate": cand}
    if off["status"] == "success" and cand["status"] == "semantic_reject":
        return {"category": "WRONG_REJECT", "detail": "official accepted candidate rejected", "official": off, "candidate": cand}
    if off["status"] == "semantic_reject" and cand["status"] == "success":
        return {"category": "WRONG_ACCEPT", "detail": "official rejected candidate accepted", "official": off, "candidate": cand}
    if off["status"] == "semantic_reject" and cand["status"] == "semantic_reject":
        okind, opath, odetail = _diag_signature(off["stderr"])
        ckind, cpath, cdetail = _diag_signature(cand["stderr"])
        if okind == ("UnknownReject",) or ckind == ("UnknownReject",):
            return {"category": "UNKNOWN_REJECT", "detail": "unknown reject diagnostic", "official": off, "candidate": cand}
        if okind != ckind:
            return {"category": "REJECT_KIND_DIFF", "detail": "kind differs", "official": off, "candidate": cand}
        if opath != cpath:
            return {"category": "REJECT_PATH_DIFF", "detail": "path differs", "official": off, "candidate": cand}
        if odetail != cdetail:
            return {"category": "REJECT_DETAIL_DIFF", "detail": "detail differs", "official": off, "candidate": cand}
        return {"category": "MATCH_REJECT", "detail": "comparable reject", "official": off, "candidate": cand}
    if off["status"] == "success" and cand["status"] == "success":
        cmp = independent_compare_json(cand["value"], off["value"])
        if cmp["equal"]:
            return {"category": "MATCH_JSON", "detail": "strict JSON equal", "json_subtype": cmp["subtype"], "official": off, "candidate": cand}
        return {"category": "JSON_MISMATCH", "detail": f"JSON differs: {cmp['subtype']}", "json_subtype": cmp["subtype"], "json_diffs": cmp["diffs"][:20], "official": off, "candidate": cand}
    return {"category": "HARNESS_ERROR", "detail": f"unexpected {off['status']}/{cand['status']}", "official": off, "candidate": cand}


def own_case_fingerprint(case: dict[str, Any]) -> str:
    files = {str(k): str(v) for k, v in (case.get("files") or {}).items()}
    payload = {"files": files, "mode": case.get("mode"), "inputs": list(case.get("inputs") or [])}
    raw = json.dumps(payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def _get_path(value: Any, path: tuple[str, ...] | list[str]) -> tuple[bool, Any]:
    cur = value
    for key in path:
        if isinstance(cur, dict) and key in cur:
            cur = cur[key]
        elif isinstance(cur, list) and str(key).isdigit() and int(key) < len(cur):
            cur = cur[int(key)]
        else:
            return False, None
    return True, cur


def _json_equal(a: Any, b: Any) -> bool:
    return independent_compare_json(a, b)["equal"]


@dataclass(frozen=True)
class DiagnosticFact:
    kind: str
    path: str
    declaration: str | None
    reason: str
    line: int | None
    column: int | None


_UNUSED = re.compile(
    r"""unreferenced alias or let(?: clause)?\s+(['"\x60]?)([#_\w$]+)\1"""
)
_LOCATION = re.compile(r"\s+.+\.cue:(\d+):(\d+)\s*")
_INLINE_LOCATION = re.compile(r"\s+\(line (\d+), col(?:umn)? (\d+)\)$")


def _diagnostics(stderr: str) -> list[DiagnosticFact]:
    """Only a header and its own immediately following source location form a fact."""
    lines = stderr.splitlines()
    facts = []
    for index, raw in enumerate(lines):
        if not raw.strip() or raw[0].isspace():
            continue
        text = re.sub(r"^(?:[A-Za-z]:)?[^:\n]+\.cue:\s+", "", raw.strip())
        location = _INLINE_LOCATION.search(text)
        if location:
            text = text[:location.start()]
        elif index + 1 < len(lines):
            location = _LOCATION.fullmatch(lines[index + 1])
        line, column = map(int, location.groups()) if location else (None, None)
        text = text.removesuffix(":").strip()
        prefix = re.match(r'([\w#.$\[\]"]+):\s*', text)
        path = prefix[1] if prefix else ""
        message = text[prefix.end():] if prefix else text
        unused = _UNUSED.fullmatch(message)
        declaration = None
        if unused:
            kind, reason, declaration = "StaticError", "unreferenced", unused[2]
        elif re.match(r"cannot have both alias and field\b", message):
            kind, reason = "StaticError", "alias_field_collision"
        elif re.fullmatch(r"element at index \d+ not allowed by earlier comprehension or reference cycle", message):
            kind, reason = "ValueConflict", "unsupported_list_position"
        elif re.match(r"(?:conflicting (?:values|types|list lengths)|incompatible list lengths|mismatched types)\b", message):
            kind, reason = "ValueConflict", "value_conflict"
        elif re.fullmatch(r"\d+ errors? in empty disjunction", message):
            continue  # aggregate header, not a diagnostic for a specific arm
        else:
            # Do not infer a declaration from a path or from words in an error body.
            kind = _diag_signature(message)[0][0]
            if kind in ("StaticError", "ValueConflict"):
                kind = "UnknownReject"
            reason = message
        facts.append(DiagnosticFact(kind, path, declaration, reason, line, column))
    return facts


def _path_text(path):
    return ".".join(path) if isinstance(path, (tuple, list)) else path


def _diagnostic_matches(stderr, spec):
    kind = spec.get("expected_error_kind")
    path = _path_text(spec.get("expected_path"))
    declaration = spec.get("expected_declaration")
    reason = spec.get("expected_reason")
    transform = spec.get("transformation") or {}
    operation = transform.get("kind")
    observations = spec.get("observation_paths") or []
    # R3 encoded field paths in expected_declaration. Only the known field
    # transformations may read that legacy representation.
    if operation in ("optional_activation", "stale_derived_conflict", "unsupported_list_position"):
        if path is None:
            path, declaration = declaration, None
        if not path or declaration is not None or kind != "ValueConflict":
            return False
        target_reason = "unsupported_list_position" if operation == "unsupported_list_position" else "value_conflict"
        if reason not in (None, target_reason):
            return False
        reason = target_reason
    elif operation in ("delete_last_static_reference", "literal_label_select_not_reference"):
        if len(observations) != 1 or not declaration or transform.get("declaration") != declaration:
            return False
        observed = _path_text(observations[0])
        if not observed or path not in (None, observed) or kind != "StaticError":
            return False
        path = observed
        if reason not in (None, "unreferenced"):
            return False
        reason = "unreferenced"
    for fact in _diagnostics(stderr):
        if fact.kind == "UnknownReject":
            continue
        if all(expected is None or actual == expected for expected, actual in (
            (kind, fact.kind), (path, fact.path), (declaration, fact.declaration),
            (reason, fact.reason), (spec.get("expected_line"), fact.line),
            (spec.get("expected_column"), fact.column),
        )):
            return True
    return False


def _static_reference(case, name, branch):
    # For generated pairs use the emitted tree, including lexical identity.
    recipe = case.get("semantic_recipe")
    if recipe:
        from .generators import rebuild_case_from_recipe
        from .render import render_case
        from .program_validation import collect_render_reachability, rebuild_published_lexical_environment
        from .semantic_ir import NodeKind as K
        obj = rebuild_case_from_recipe(recipe)
        if render_case(obj) != case["files"]:
            return False
        reach = collect_render_reachability(obj).reachable
        env = rebuild_published_lexical_environment(obj, reach)
        defs = [i for i in reach if obj.nodes[i].kind == K.LET_DECL and obj.nodes[i].attributes["name"] == name]
        if len(defs) != 1:
            return False
        refs = {i for i, bs in env.refs.items() if any(b.declaration_node == defs[0] for b in bs)}
        if not branch:
            return bool(refs)
        for i in reach:
            n = obj.nodes[i]
            if n.kind == K.CONDITIONAL and obj.nodes[n.children[0]].attributes.get("value") is False:
                stack = list(n.children[1:])
                while stack:
                    child = stack.pop()
                    if child in refs:
                        return True
                    stack.extend(obj.nodes[child].children)
        return False
    # Minimal standalone fixture grammar. Reject ambiguous or nested scopes.
    from .fingerprints import tokenize_cue
    tokens = tokenize_cue("\n".join(case.get("files", {}).values())) or ()
    words = [v for k, v in tokens if k != "NL"]
    prefix = ["u", ":", "{", "let", name, "="]
    use = ["a", ":", name]
    if branch:
        use = ["if", "false", "{", *use, "}", "b", ":", "2"]
    return len(words) > 6 and words == prefix + [words[6]] + use + ["}"]


def evaluate_relation(
    spec: dict[str, Any],
    before: dict[str, Any],
    after: dict[str, Any],
    *,
    case_by_id: dict[str, dict[str, Any]] | None = None,
    pair_id: str | None = None,
    member_ids: list[str] | None = None,
) -> tuple[RelationOutcome, str]:
    s0, s1 = before.get("status"), after.get("status")
    if s0 not in VALID_SEMANTIC_STATUSES or s1 not in VALID_SEMANTIC_STATUSES:
        return RelationOutcome.UNAVAILABLE, f"invalid semantic statuses {s0}/{s1}"
    kind = str(spec.get("relation_kind") or spec.get("expected_relation") or "")
    transformation = spec.get("transformation") or {}
    if kind == RelationKind.EQUIVALENT_JSON.value:
        if s0 == "success" and s1 == "success":
            ok = _json_equal(before.get("value"), after.get("value"))
        else:
            ok = False
        return (RelationOutcome.SATISFIED, "equivalent JSON") if ok else (RelationOutcome.VIOLATED, "JSON not equivalent")
    if kind == RelationKind.ACCEPT_TO_REJECT.value:
        if s0 != "success":
            return RelationOutcome.VIOLATED, "before was not success"
        if s1 != "semantic_reject":
            return RelationOutcome.VIOLATED, "after was not semantic_reject"
        if not _diagnostic_matches(after.get("stderr", ""), spec):
            return RelationOutcome.VIOLATED, "diagnostic identity mismatch"
        return RelationOutcome.SATISFIED, "accept->reject"
    if kind == RelationKind.REJECT_TO_ACCEPT.value:
        if s0 != "semantic_reject" or s1 != "success":
            return RelationOutcome.VIOLATED, "direction mismatch"
        if not _diagnostic_matches(before.get("stderr", ""), spec):
            return RelationOutcome.VIOLATED, "diagnostic identity mismatch"
        return RelationOutcome.SATISFIED, "reject->accept"
    if kind == RelationKind.EXPECTED_FIELD_CHANGE.value:
        if s0 != "success" or s1 != "success":
            return RelationOutcome.VIOLATED, "both must succeed"
        paths = spec.get("observation_paths") or []
        if transformation.get("kind") == "multiply" and len(paths) >= 2:
            qp, cp = paths[0], paths[1]
            bq_ok, bq = _get_path(before.get("value"), qp)
            bc_ok, bc = _get_path(before.get("value"), cp)
            aq_ok, aq = _get_path(after.get("value"), qp)
            ac_ok, ac = _get_path(after.get("value"), cp)
            if not (bq_ok and bc_ok and aq_ok and ac_ok):
                return RelationOutcome.VIOLATED, "observation path missing"
            factor = transformation.get("factor")
            if type(factor) is not int or not all(_num(x).is_finite() for x in (bq, aq, bc, ac)):
                return RelationOutcome.VIOLATED, "expected exact numbers"
            if bq == aq or any(type(transformation.get(key)) is not int for key in ("before_qty", "after_qty")):
                return RelationOutcome.VIOLATED, "invalid quantity change"
            if not (
                transformation["before_qty"] * factor == bc
                and transformation["after_qty"] * factor == ac
                and _num(bq) == _num(transformation.get("before_qty"))
                and _num(bc) == _num(transformation.get("expected_before_cost"))
                and _num(aq) == _num(transformation.get("after_qty"))
                and _num(ac) == _num(transformation.get("expected_after_cost"))
            ):
                return RelationOutcome.VIOLATED, "derived field relation mismatch"
            return RelationOutcome.SATISFIED, "field recompute matched"
        return RelationOutcome.VIOLATED, "unsupported field change transform"
    if kind == RelationKind.EXPECTED_DIAGNOSTIC_CHANGE.value:
        if s0 != "semantic_reject" or s1 != "semantic_reject":
            return RelationOutcome.VIOLATED, "two diagnostics required"
        if not spec.get("expected_error_kind") or not _diagnostic_matches(after.get("stderr", ""), spec):
            return RelationOutcome.VIOLATED, "expected diagnostic missing"
        def identities(result):
            return {(d.kind, d.path, d.declaration, d.reason) for d in _diagnostics(result.get("stderr", ""))
                    if d.kind != "UnknownReject"}
        previous, current = identities(before), identities(after)
        if not previous or not current:
            return RelationOutcome.UNAVAILABLE, "missing diagnostic identity"
        if previous == current:
            return RelationOutcome.VIOLATED, "diagnostic unchanged"
        return RelationOutcome.SATISFIED, "diagnostic changed"
    if kind == RelationKind.STATIC_REFERENCE_PRESERVED.value:
        if s0 != "success" or s1 != "success":
            return RelationOutcome.VIOLATED, "both members must succeed"
        before_path = transformation.get("before_output_path") or ["u", "a"]
        after_path = transformation.get("after_output_path") or ["u", "b"]
        okb, vb = _get_path(before.get("value"), before_path)
        oka, va = _get_path(after.get("value"), after_path)
        if not okb or not oka:
            return RelationOutcome.VIOLATED, "observation path missing"
        if "expected_after_b" in transformation and _num(va) != _num(transformation["expected_after_b"]):
            return RelationOutcome.VIOLATED, "after observation mismatch"
        if "expected_before_a" in transformation and _num(vb) != _num(transformation["expected_before_a"]):
            return RelationOutcome.VIOLATED, "before observation mismatch"
        decl = str(transformation.get("static_declaration") or "x")
        if not case_by_id or not member_ids or len(member_ids) != 2:
            return RelationOutcome.UNAVAILABLE, "missing pair source"
        if not all(_static_reference(case_by_id.get(mid, {}), decl, bool(i)) for i, mid in enumerate(member_ids)):
            return RelationOutcome.VIOLATED, "static binding reference missing"
        return RelationOutcome.SATISFIED, "static reference preserved"
    return RelationOutcome.UNAVAILABLE, f"unknown relation kind {kind}"


def _num(v: Any) -> Decimal:
    if type(v) not in (int, Decimal) or not Decimal(v).is_finite():
        return Decimal("NaN")
    return Decimal(v)


def audit_records(
    manifest: dict[str, Any],
    records: list[dict[str, Any]],
    *,
    require_formal: bool = False,
) -> dict[str, Any]:
    cases = manifest.get("cases")
    if not isinstance(cases, list):
        cases = []
    case_by_id = {str(c.get("id")): c for c in cases}
    manifest_ids = [str(c.get("id")) for c in cases]
    manifest_fps = [own_case_fingerprint(c) for c in cases]
    record_ids = [str(r.get("id")) for r in records]
    record_id_set = set(record_ids)
    dup_records = [k for k, v in Counter(record_ids).items() if v > 1]
    missing_ids = [cid for cid in manifest_ids if cid not in record_id_set]
    unexpected_ids = [rid for rid in record_ids if rid not in case_by_id]
    unique_ids = len(record_id_set)
    unique_fps = len(set(str(r.get("execution_fingerprint")) for r in records))
    duplicates_in_manifest = [k for k, v in Counter(manifest_ids).items() if v > 1]
    duplicate_manifest_fps = [k for k, v in Counter(manifest_fps).items() if v > 1]
    input_replacements: list[dict[str, Any]] = []
    disagreements: list[dict[str, Any]] = []
    category_counts: Counter[str] = Counter()
    diagnostic_identity_failures = []
    group_stats: dict[str, Counter] = defaultdict(Counter)
    family_stats: dict[str, Counter] = defaultdict(Counter)
    raw_by_id: dict[str, dict[str, Any]] = {}
    for rec in records:
        rid = str(rec.get("id"))
        case = case_by_id.get(rid)
        if case is None:
            continue
        exp_fp = own_case_fingerprint(case)
        if rec.get("execution_fingerprint") != exp_fp:
            input_replacements.append({"id": rid, "record_fp": rec.get("execution_fingerprint"), "expected": exp_fp})
        if "files" in rec and case.get("files") != rec.get("files"):
            input_replacements.append({"id": rid, "reason": "files in record differ from manifest"})
        independent = independent_classify_record(rec)
        cat = independent["category"]
        raw_by_id[rid] = independent
        category_counts[cat] += 1
        if cat in ("MATCH_REJECT", "REJECT_DETAIL_DIFF"):
            # Formatting and source offsets may differ. A different declaration
            # or cause is not just a presentation difference.
            identities = []
            for side in ("official", "candidate"):
                facts = _diagnostics(independent[side]["stderr"])
                identities.append({(d.kind, d.path, d.declaration, d.reason) for d in facts})
            if not identities[0] or identities[0] != identities[1] or any(i[0] == "UnknownReject" for i in identities[0]):
                diagnostic_identity_failures.append(rid)
        group_stats[str(case.get("group", ""))][cat] += 1
        family_stats[str(case.get("family", ""))][cat] += 1
        if rec.get("primary_category") != cat:
            disagreements.append({
                "id": rid,
                "runner_category": rec.get("primary_category"),
                "audit_category": cat,
                "detail": independent.get("detail"),
            })
    pairs: dict[str, list[dict[str, Any]]] = defaultdict(list)
    relation_metadata_errors: list[dict[str, Any]] = []
    g_count = 0
    for case in cases:
        if case.get("group") != "G":
            continue
        g_count += 1
        if not case.get("pair_id") or not isinstance(case.get("relation"), dict):
            relation_metadata_errors.append({"id": case.get("id"), "kind": "MISSING_PAIR_METADATA"})
            continue
        pairs[str(case["pair_id"])].append(case)
    oracle_unavailable: list[str] = []
    generator_relation_invalid: list[dict[str, Any]] = []
    candidate_violations: list[dict[str, Any]] = []
    candidate_unavailable: list[dict[str, Any]] = []
    expected_pairs = 2000 if require_formal else (g_count + 1) // 2
    relation_stats: Counter[str] = Counter()
    relation_matches = 0
    for pid, members in pairs.items():
        if len(members) != 2:
            oracle_unavailable.append(pid)
            relation_metadata_errors.append({"pair_id": pid, "kind": "MEMBER_COUNT"})
            continue
        rels = [m.get("relation") or {} for m in members]
        indices = [rel.get("member_index") for rel in rels]
        if any(type(i) is not int for i in indices) or sorted(indices) != [0, 1]:
            oracle_unavailable.append(pid)
            relation_metadata_errors.append({"pair_id": pid, "kind": "MEMBER_INDEX"})
            continue
        if indices[0] == 1:
            members.reverse()
            rels.reverse()
        if rels[0].get("pair_id") != pid or members[0].get("family") != members[1].get("family"):
            relation_metadata_errors.append({"pair_id": pid, "kind": "PAIR_IDENTITY"})
            continue
        keys = ("pair_id", "relation_kind", "expected_relation", "expected_before", "expected_after",
                "observation_paths", "invariant_paths", "expected_error_kind", "expected_declaration",
                "expected_path", "expected_reason", "expected_line", "expected_column", "transformation")
        mismatch = next((k for k in keys if rels[0].get(k) != rels[1].get(k)), None)
        if mismatch:
            relation_metadata_errors.append({"pair_id": pid, "kind": f"METADATA_MISMATCH:{mismatch}"})
            continue
        r0 = raw_by_id.get(str(members[0].get("id")))
        r1 = raw_by_id.get(str(members[1].get("id")))
        if r0 is None or r1 is None:
            oracle_unavailable.append(pid)
            continue
        spec = rels[0]
        expected = str(spec.get("expected_relation") or spec.get("relation_kind") or "")
        relation_stats[expected] += 1
        o_out, o_detail = evaluate_relation(
            spec, r0["official"], r1["official"],
            case_by_id=case_by_id, pair_id=pid,
            member_ids=[str(members[0].get("id")), str(members[1].get("id"))],
        )
        if o_out is RelationOutcome.UNAVAILABLE:
            oracle_unavailable.append(pid)
            continue
        if o_out is RelationOutcome.VIOLATED:
            generator_relation_invalid.append({"pair_id": pid, "detail": o_detail})
            continue
        c_out, c_detail = evaluate_relation(
            spec, r0["candidate"], r1["candidate"],
            case_by_id=case_by_id, pair_id=pid,
            member_ids=[str(members[0].get("id")), str(members[1].get("id"))],
        )
        if c_out is RelationOutcome.UNAVAILABLE:
            candidate_unavailable.append({"pair_id": pid, "detail": c_detail})
        elif c_out is RelationOutcome.VIOLATED:
            candidate_violations.append({"pair_id": pid, "detail": c_detail, "expected_relation": expected})
        else:
            relation_matches += 1
    count_sum_ok = sum(category_counts.values()) == len(records)
    manifest_integrity_valid = (
        bool(cases) and manifest.get("count", len(cases)) == len(cases)
        and not duplicates_in_manifest and not duplicate_manifest_fps
        and len(set(manifest_ids)) == len(cases)
    )
    audit_integrity_valid = (
        not missing_ids and not unexpected_ids and not dup_records
        and not input_replacements and not disagreements and count_sum_ok
        and unique_fps == len(records) and manifest_integrity_valid
        and (not require_formal or len(cases) == 30000)
    )
    oracle_relations_valid = (
        not generator_relation_invalid and not oracle_unavailable and not relation_metadata_errors
        and g_count == 2 * expected_pairs and len(pairs) == expected_pairs
    )
    relations_decidable = (
        oracle_relations_valid and not candidate_unavailable
        and relation_matches + len(candidate_violations) == expected_pairs
    )
    blocking_counts = {k: v for k, v in category_counts.items() if k not in SEMANTIC_PASS_CATEGORIES}
    semantic_pass = (
        audit_integrity_valid and relations_decidable and not candidate_violations
        and relation_matches == expected_pairs and not blocking_counts and not diagnostic_identity_failures
    )
    report = {
        "schema": "cuesmith-deep30k-offline-audit-v2",
        "manifest_count": len(cases),
        "record_count": len(records),
        "unique_ids": unique_ids,
        "unique_execution_fingerprints": unique_fps,
        "missing_ids": missing_ids,
        "unexpected_ids": unexpected_ids,
        "duplicate_final_records": dup_records,
        "duplicate_manifest_ids": duplicates_in_manifest,
        "duplicate_manifest_fingerprints": duplicate_manifest_fps,
        "input_replacements": input_replacements,
        "runner_audit_disagreements": disagreements,
        "category_counts": {c: category_counts[c] for c in CATEGORIES if category_counts[c]},
        "category_counts_sum_matches_records": count_sum_ok,
        "group_stats": {k: dict(v) for k, v in sorted(group_stats.items())},
        "family_stats": {k: dict(v) for k, v in sorted(family_stats.items())},
        "relation_stats": dict(relation_stats),
        "relation_metadata_errors": relation_metadata_errors,
        "oracle_relations_valid": oracle_relations_valid,
        "oracle_relation_unavailable": oracle_unavailable,
        "oracle_relation_unconfirmed": sorted(set(oracle_unavailable) | {x["pair_id"] for x in generator_relation_invalid}),
        "generator_relation_invalid": generator_relation_invalid,
        "candidate_relation_unavailable": candidate_unavailable,
        "candidate_relation_violations": candidate_violations,
        "relation_matches": relation_matches,
        "expected_pairs": expected_pairs,
        "relations_decidable": relations_decidable,
        "semantic_blocking_counts": blocking_counts,
        "diagnostic_identity_failures": diagnostic_identity_failures,
        "audit_integrity_valid": audit_integrity_valid,
        "manifest_integrity_valid": manifest_integrity_valid,
        "campaign_semantic_pass": semantic_pass,
        "audit_independent_of_runner_categories": True,
        "valid": semantic_pass,
    }
    return report
