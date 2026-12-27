from __future__ import annotations

import json
import re
import sys
from dataclasses import dataclass
from decimal import Decimal
from pathlib import Path
from typing import Any

_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)
import random_differential as rd  # noqa: E402

MAIN_CATEGORIES = (
    "MATCH_JSON",
    "MATCH_REJECT",
    "WRONG_ACCEPT",
    "WRONG_REJECT",
    "JSON_MISMATCH",
    "REJECT_KIND_DIFF",
    "REJECT_PATH_DIFF",
    "REJECT_DETAIL_DIFF",
    "UNKNOWN_REJECT",
    "CANDIDATE_RESOURCE_LIMIT",
    "CANDIDATE_TIMEOUT",
    "CANDIDATE_CRASH",
    "OFFICIAL_FAULT",
    "HARNESS_ERROR",
    "INVALID_TOOL_OUTPUT",
)

DIFF_SUBTYPES = (
    "MISSING_FIELD",
    "EXTRA_FIELD",
    "WRONG_SCALAR",
    "WRONG_TYPE",
    "WRONG_LIST_LENGTH",
    "WRONG_LIST_ORDER",
    "WRONG_DEFAULT",
    "STALE_DERIVED_VALUE",
    "INSTANCE_LEAK",
    "OBJECT_KEY_ORDER_ONLY",
    "NUMBER_REPRESENTATION_ONLY",
)


@dataclass(frozen=True)
class StrictNumber:
    value: Decimal
    raw: str


class StrictJsonParseError(ValueError):
    pass


def _reject_const(token: str):
    raise StrictJsonParseError(f"non-standard JSON constant {token!r}")


def _reject_dups(pairs):
    out = {}
    for k, v in pairs:
        if k in out:
            raise StrictJsonParseError(f"duplicate JSON key {k!r}")
        out[k] = v
    return out


def parse_json_exact(text: str) -> Any:
    try:
        return json.loads(
            text,
            parse_float=lambda s: StrictNumber(Decimal(s), s),
            parse_int=lambda s: StrictNumber(Decimal(s), s),
            parse_constant=_reject_const,
            object_pairs_hook=_reject_dups,
        )
    except StrictJsonParseError:
        raise
    except Exception as exc:
        raise StrictJsonParseError(str(exc)) from exc


def json_kind(v: Any) -> str:
    if v is None:
        return "null"
    if type(v) is bool:
        return "bool"
    if isinstance(v, StrictNumber) or (isinstance(v, (int, Decimal)) and not isinstance(v, bool)):
        return "number"
    if isinstance(v, str):
        return "string"
    if isinstance(v, list):
        return "array"
    if isinstance(v, dict):
        return "object"
    return type(v).__name__


def _num_value(v: Any) -> Decimal:
    if isinstance(v, StrictNumber):
        return v.value
    if isinstance(v, Decimal):
        return v
    return Decimal(v)


def compare_json(actual: Any, expected: Any, path: str = "$") -> dict[str, Any]:
    diffs: list[dict[str, Any]] = []
    key_order_only = False
    number_repr_only = False

    def add(kind, p, a, e):
        diffs.append({"kind": kind, "path": p, "actual": a, "expected": e})

    def walk(a, e, p):
        nonlocal key_order_only, number_repr_only
        ka, ke = json_kind(a), json_kind(e)
        if ka != ke:
            add("WRONG_TYPE", p, best_json(a), best_json(e))
            return
        if ka == "null":
            return
        if ka == "bool":
            if a is not e:
                add("WRONG_SCALAR", p, a, e)
            return
        if ka == "string":
            if a != e:
                add("WRONG_SCALAR", p, a, e)
            return
        if ka == "number":
            da, de = _num_value(a), _num_value(e)
            if da != de:
                add("WRONG_SCALAR", p, str(da), str(de))
            else:
                ra = a.raw if isinstance(a, StrictNumber) else str(a)
                re_ = e.raw if isinstance(e, StrictNumber) else str(e)
                if ra != re_:
                    number_repr_only = True
            return
        if ka == "array":
            if len(a) != len(e):
                add("WRONG_LIST_LENGTH", p, len(a), len(e))
            for i, (x, y) in enumerate(zip(a, e)):
                walk(x, y, f"{p}[{i}]")
            if len(a) == len(e) and len(diffs) > 0:
                # detect pure reorder if scalar-ish equality after sorting canonical repr
                try:
                    if sorted(canon(x) for x in a) == sorted(canon(x) for x in e):
                        # only if all other diffs are scalar wrong values
                        if all(d.get("kind") == "WRONG_SCALAR" for d in diffs):
                            diffs.clear()
                            add("WRONG_LIST_ORDER", p, best_json(a), best_json(e))
                except Exception:
                    pass
            return
        if ka == "object":
            ak = list(a.keys())
            ek = list(e.keys())
            if set(ak) != set(ek):
                for k in sorted(set(ak) - set(ek)):
                    add("EXTRA_FIELD", f"{p}.{k}", best_json(a[k]), None)
                for k in sorted(set(ek) - set(ak)):
                    add("MISSING_FIELD", f"{p}.{k}", None, best_json(e[k]))
            for k in sorted(set(ak) & set(ek)):
                walk(a[k], e[k], f"{p}.{k}")
            if set(ak) == set(ek) and ak != ek and not diffs:
                key_order_only = True
            return
        if a != e:
            add("WRONG_SCALAR", p, best_json(a), best_json(e))

    walk(actual, expected, path)
    subtype = None
    if diffs:
        kinds = {d["kind"] for d in diffs}
        if "MISSING_FIELD" in kinds:
            subtype = "MISSING_FIELD"
        elif "EXTRA_FIELD" in kinds:
            subtype = "EXTRA_FIELD"
        elif "WRONG_LIST_LENGTH" in kinds:
            subtype = "WRONG_LIST_LENGTH"
        elif "WRONG_LIST_ORDER" in kinds:
            subtype = "WRONG_LIST_ORDER"
        elif "WRONG_TYPE" in kinds:
            subtype = "WRONG_TYPE"
        else:
            subtype = "WRONG_SCALAR"
    elif key_order_only:
        subtype = "OBJECT_KEY_ORDER_ONLY"
    elif number_repr_only:
        subtype = "NUMBER_REPRESENTATION_ONLY"
    return {
        "equal": len(diffs) == 0,
        "subtype": subtype,
        "diffs": diffs,
        "key_order_only": key_order_only,
        "number_representation_only": number_repr_only,
    }


def canon(v: Any) -> str:
    return json.dumps(best_json(v), ensure_ascii=False, sort_keys=True)


def best_json(v: Any) -> Any:
    if isinstance(v, StrictNumber):
        return str(v.value)
    if isinstance(v, Decimal):
        return str(v)
    if isinstance(v, list):
        return [best_json(x) for x in v]
    if isinstance(v, dict):
        return {k: best_json(x) for k, x in v.items()}
    return v


def run_tool_result(cmd: list[str], *, cwd: Path, timeout: float) -> dict[str, Any]:
    res = rd.run_tool(cmd, cwd=cwd, timeout=timeout)
    return {
        "cmd": cmd,
        "returncode": res.returncode,
        "stdout": res.stdout,
        "stderr": res.stderr,
        "timed_out": res.timed_out,
        "decode_error": res.decode_error,
    }


_RUNTIME_MARKERS = (
    "panic:",
    "traceback",
    "segmentation fault",
    "stack overflow",
    "fatal error:",
    "internal error",
)
_RESOURCE_MARKERS = (
    "resource limit",
    "exceeds limit",
    "limit exceeded",
    "max_eval_steps",
    "output bytes",
)


def _diag_components(stderr: str) -> tuple[tuple[str, ...], tuple[tuple[str, str], ...], tuple[str, ...]]:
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
        elif any(s in low for s in _RESOURCE_MARKERS):
            kind = "ResourceLimit"
        else:
            kind = "UnknownReject"
        kinds.append(kind)
        pairs.append((kind, path))
        lines.append(re.sub(r"\s+", " ", line))
    kinds_sig = tuple(sorted(set(kinds))) if kinds else ("UnknownReject",)
    paths_sig = tuple(sorted(set(pairs))) if pairs else (("UnknownReject", ""),)
    return kinds_sig, paths_sig, tuple(sorted(lines))


def classify_tool_raw(raw: dict[str, Any], *, side: str) -> dict[str, Any]:
    if raw.get("timed_out"):
        return {
            "side": side,
            "status": "timeout",
            "returncode": raw.get("returncode"),
            "detail": "timeout",
            "stdout": raw.get("stdout", ""),
            "stderr": raw.get("stderr", ""),
            "json_value": None,
            "diagnostic": None,
        }
    if raw.get("decode_error"):
        return {
            "side": side,
            "status": "invalid_output",
            "returncode": raw.get("returncode"),
            "detail": f"decode error: {raw.get('decode_error')}",
            "stdout": raw.get("stdout", ""),
            "stderr": raw.get("stderr", ""),
            "json_value": None,
            "diagnostic": None,
        }
    rc = int(raw.get("returncode", -1))
    stdout = raw.get("stdout", "")
    stderr = raw.get("stderr", "")
    if rc < 0 or rc > 2:
        return {
            "side": side,
            "status": "crash",
            "returncode": rc,
            "detail": f"abnormal exit {rc}",
            "stdout": stdout,
            "stderr": stderr,
            "json_value": None,
            "diagnostic": None,
        }
    if rc == 0:
        try:
            val = parse_json_exact(stdout)
        except StrictJsonParseError as exc:
            return {
                "side": side,
                "status": "invalid_output",
                "returncode": rc,
                "detail": f"invalid JSON stdout: {exc}",
                "stdout": stdout,
                "stderr": stderr,
                "json_value": None,
                "diagnostic": None,
            }
        return {
            "side": side,
            "status": "success",
            "returncode": rc,
            "detail": "",
            "stdout": stdout,
            "stderr": stderr,
            "json_value": val,
            "diagnostic": None,
        }
    low = stderr.lower()
    if not stderr.strip() or any(m in low for m in _RUNTIME_MARKERS):
        return {
            "side": side,
            "status": "crash",
            "returncode": rc,
            "detail": "runtime/empty reject",
            "stdout": stdout,
            "stderr": stderr,
            "json_value": None,
            "diagnostic": None,
        }
    kinds_sig, paths_sig, lines_sig = _diag_components(stderr)
    if any(m in low for m in _RESOURCE_MARKERS):
        return {
            "side": side,
            "status": "semantic_reject",
            "returncode": rc,
            "detail": "semantic rejection (ResourceLimit)",
            "stdout": stdout,
            "stderr": stderr,
            "json_value": None,
            "diagnostic": None,
            "resource_limit": True,
            "diag_kinds": ("ResourceLimit",),
            "diag_paths": (("ResourceLimit", ""),),
            "diag_lines": lines_sig,
        }
    status = "unknown_reject" if kinds_sig == ("UnknownReject",) else "semantic_reject"
    return {
        "side": side,
        "status": status,
        "returncode": rc,
        "detail": "unrecognized reject diagnostic" if status == "unknown_reject" else "semantic rejection",
        "stdout": stdout,
        "stderr": stderr,
        "json_value": None,
        "diagnostic": None,
        "resource_limit": False,
        "diag_kinds": kinds_sig,
        "diag_paths": paths_sig,
        "diag_lines": lines_sig,
    }


def _diag_kind_sig(out: dict[str, Any]) -> tuple[str, ...]:
    return tuple(tuple(x) if isinstance(x, list) else x for x in (out.get("diag_kinds") or ("UnknownReject",)))


def _diag_path_sig(out: dict[str, Any]) -> tuple[tuple[str, str], ...]:
    raw = out.get("diag_paths") or [["UnknownReject", ""]]
    return tuple((str(a), str(b)) for a, b in raw)


def _diag_detail_sig(out: dict[str, Any]) -> tuple[str, ...]:
    return tuple(str(x) for x in (out.get("diag_lines") or ()))


def classify_pair(off: dict[str, Any], cand: dict[str, Any]) -> tuple[str, str, dict[str, Any]]:
    meta: dict[str, Any] = {}
    off_status = off.get("status")
    cand_status = cand.get("status")
    if off_status in ("timeout", "crash", "runtime_fault", "invalid_output", "host_io"):
        return "OFFICIAL_FAULT", f"official {off_status}: {off.get('detail')}", meta
    if off.get("resource_limit"):
        return "OFFICIAL_FAULT", "official resource limit", meta
    if cand_status == "timeout":
        return "CANDIDATE_TIMEOUT", "candidate timeout", meta
    if cand_status == "crash":
        return "CANDIDATE_CRASH", "candidate crash", meta
    if cand_status in ("invalid_output", "runtime_fault", "host_io"):
        return "INVALID_TOOL_OUTPUT", f"candidate {cand_status}: {cand.get('detail')}", meta
    if cand.get("resource_limit"):
        return "CANDIDATE_RESOURCE_LIMIT", "candidate resource limit", meta
    if cand_status == "unknown_reject" or off_status == "unknown_reject":
        return "UNKNOWN_REJECT", "unrecognized reject diagnostic", meta
    if off_status == "semantic_reject" and cand_status == "semantic_reject":
        off_kind = _diag_kind_sig(off)
        cand_kind = _diag_kind_sig(cand)
        if off_kind != cand_kind:
            meta["official_kind"] = list(off_kind)
            meta["candidate_kind"] = list(cand_kind)
            return "REJECT_KIND_DIFF", f"kind differs official={off_kind} candidate={cand_kind}", meta
        off_path = _diag_path_sig(off)
        cand_path = _diag_path_sig(cand)
        if off_path != cand_path:
            meta["official_path"] = [list(x) for x in off_path]
            meta["candidate_path"] = [list(x) for x in cand_path]
            return "REJECT_PATH_DIFF", "diagnostic paths differ", meta
        off_detail = _diag_detail_sig(off)
        cand_detail = _diag_detail_sig(cand)
        if off_detail != cand_detail:
            meta["official_detail"] = list(off_detail)
            meta["candidate_detail"] = list(cand_detail)
            return "REJECT_DETAIL_DIFF", "diagnostic detail/aggregate differs", meta
        return "MATCH_REJECT", "both rejected with comparable diagnostic", meta
    if off_status == "success" and cand_status == "semantic_reject":
        return "WRONG_REJECT", "official accepted, candidate rejected", meta
    if off_status == "semantic_reject" and cand_status == "success":
        return "WRONG_ACCEPT", "official rejected, candidate accepted", meta
    if off_status == "success" and cand_status == "success":
        cmp = compare_json(cand.get("json_value"), off.get("json_value"))
        meta["json_subtype"] = cmp["subtype"]
        meta["json_diffs"] = cmp["diffs"][:20]
        if cmp["equal"]:
            if cmp["key_order_only"]:
                meta["json_subtype"] = "OBJECT_KEY_ORDER_ONLY"
            elif cmp["number_representation_only"]:
                meta["json_subtype"] = "NUMBER_REPRESENTATION_ONLY"
            return "MATCH_JSON", "strict JSON equal" + (
                f" ({cmp['subtype']})" if cmp["subtype"] else ""
            ), meta
        return "JSON_MISMATCH", f"strict JSON differs: {cmp['subtype']}", meta
    return "HARNESS_ERROR", f"unexpected status pair {off_status}/{cand_status}", meta
