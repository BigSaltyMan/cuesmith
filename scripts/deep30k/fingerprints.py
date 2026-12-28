from __future__ import annotations

import hashlib
import json
import re
import sys
from pathlib import Path
from typing import Any

_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)
import random_differential as rd  # noqa: E402

CUE_KEYWORDS = frozenset(
    {
        "if",
        "for",
        "in",
        "let",
        "true",
        "false",
        "null",
        "and",
        "or",
        "div",
        "mod",
        "quo",
        "rem",
        "close",
        "len",
        "matchN",
        "package",
        "import",
    }
)
_MULTI_OPS = (
    "...",
    "==",
    "!=",
    "<=",
    ">=",
    "&&",
    "||",
    "=~",
    "!~",
    "<<",
    ">>",
)
_NUM_RE = re.compile(r"(?:0[xX][0-9a-fA-F_]+|0[bB][01_]+|[0-9][0-9_]*(?:\.[0-9_]+)?(?:[eE][+-]?[0-9_]+)?)")
_IDENT_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_$]*")


def canonical_json(obj: Any) -> str:
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def derive_seed(
    master_seed: int,
    group: str,
    family: str,
    slot: int,
    attempt: int,
) -> int:
    payload = canonical_json(
        [CAMPAIGN_VERSION, int(master_seed), group, family, int(slot), int(attempt)]
    )
    return int.from_bytes(hashlib.sha256(payload.encode("utf-8")).digest()[:16], "big")


CAMPAIGN_VERSION = "deep30k-v1"


def stable_case_id(group: str, family: str, slot: int) -> str:
    return f"deep30k-v1:{group}:{family}:{int(slot):06d}"


def _scan_quoted(src: str, i: int, quote: str, raw_hashes: int = 0) -> int | None:
    """Return index after closing quote, or None when unterminated."""
    n = len(src)
    if src.startswith(quote * 3, i):
        end_marker = quote * 3
        j = i + 3
        while j < n:
            if src.startswith(end_marker, j):
                return j + 3
            if src[j] == "\\":
                j += 2
            else:
                j += 1
        return None
    j = i + 1
    while j < n:
        ch = src[j]
        if raw_hashes:
            if ch == quote:
                k = j + 1
                h = 0
                while h < raw_hashes and k < n and src[k] == "#":
                    k += 1
                    h += 1
                if h == raw_hashes:
                    return k
            j += 1
            continue
        if ch == "\\":
            j += 2
            if j > n:
                return None
            continue
        if ch == quote:
            return j + 1
        if ch == "\n" and quote != "`":
            # CUE ordinary strings do not span raw newlines.
            return None
        j += 1
    return None


def tokenize_cue(src: str) -> tuple[tuple[str, str], ...] | None:
    """Conservative CUE lexer used only for normalized/structure fingerprints.

    Returns canonical (kind, lexeme) tokens.  None signals NORMALIZATION_UNAVAILABLE.
    Comments are dropped; newline tokens are preserved (collapsed) because CUE
    automatic-comma semantics depend on them.
    """
    src = src.replace("\r\n", "\n").replace("\r", "\n")
    tokens: list[tuple[str, str]] = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if ch in " \t\f\v":
            i += 1
            continue
        if ch == "\n":
            tokens.append(("NL", "\n"))
            i += 1
            continue
        if src.startswith("//", i):
            j = src.find("\n", i + 2)
            i = n if j < 0 else j
            continue
        if src.startswith("/*", i):
            j = src.find("*/", i + 2)
            if j < 0:
                return None
            body = src[i + 2 : j]
            if "\n" in body:
                tokens.append(("NL", "\n"))
            i = j + 2
            continue
        # Raw hash string (e.g. #"..."#, ##"..."##), bytes or regular.
        if ch == "#":
            j = i
            while j < n and src[j] == "#":
                j += 1
            if j < n and src[j] in ('"', "'"):
                quote = src[j]
                end = _scan_quoted(src, j, quote, raw_hashes=j - i)
                if end is None:
                    return None
                tokens.append(("RAWSTR" if quote == '"' else "RAWBYTES", src[i:end]))
                i = end
                continue
        if ch in ('"', "'"):
            end = _scan_quoted(src, i, ch)
            if end is None:
                return None
            tokens.append(("STRING" if ch == '"' else "BYTES", src[i:end]))
            i = end
            continue
        if ch.isdigit():
            m = _NUM_RE.match(src, i)
            if not m:
                return None
            tokens.append(("NUMBER", m.group(0)))
            i = m.end()
            continue
        if ch.isalpha() or ch == "_":
            m = _IDENT_RE.match(src, i)
            if not m:
                return None
            word = m.group(0)
            tokens.append(("KW" if word in CUE_KEYWORDS else "IDENT", word))
            i = m.end()
            continue
        matched_op = None
        for op in _MULTI_OPS:
            if src.startswith(op, i):
                matched_op = op
                break
        if matched_op is not None:
            tokens.append(("OP", matched_op))
            i += len(matched_op)
            continue
        tokens.append(("PUNCT", ch))
        i += 1
    # Collapse consecutive newlines and drop leading/trailing newlines.
    out: list[tuple[str, str]] = []
    for tok in tokens:
        if tok[0] == "NL" and (not out or out[-1][0] == "NL"):
            continue
        out.append(tok)
    while out and out[-1][0] == "NL":
        out.pop()
    return tuple(out)


def normalize_cue_source(src: str) -> str | None:
    tokens = tokenize_cue(src)
    if tokens is None:
        return None
    payload = "\x1f".join(f"{kind}:{lexeme}" for kind, lexeme in tokens)
    return sha256_text("cue-norm-v1\x1f" + payload)


def _source_files_and_mode(case: dict[str, Any]) -> tuple[dict[str, str], tuple[str, ...]]:
    raw_files = case.get("files")
    if not isinstance(raw_files, dict) or not raw_files:
        raise ValueError("case has no files mapping")
    files = {str(k): str(v) for k, v in raw_files.items()}
    try:
        mode, inputs = rd._case_input_spec(case)
    except Exception:
        mode = str(case.get("mode") or "single")
        raw_inputs = case.get("inputs")
        inputs = [str(x) for x in raw_inputs] if isinstance(raw_inputs, list) else ([str(raw_inputs)] if raw_inputs else sorted(k for k in files if k.endswith(".cue")))
    return files, tuple(inputs)


def normalized_source_fingerprint(case: dict[str, Any]) -> str | None:
    files, inputs = _source_files_and_mode(case)
    norm_files: dict[str, str | None] = {}
    for rel in sorted(files):
        norm_files[rel] = normalize_cue_source(files[rel])
    if any(v is None for v in norm_files.values()):
        return None
    payload = canonical_json(
        {
            "files": norm_files,
            "mode": case.get("mode"),
            "inputs": list(inputs),
        }
    )
    return sha256_text("cue-source-norm-v1\x1f" + payload)


def lexical_shape_signature(case: dict[str, Any]) -> str:
    files, inputs = _source_files_and_mode(case)
    shapes: dict[str, Any] = {}
    for rel in sorted(files):
        toks = tokenize_cue(files[rel])
        if toks is None:
            shapes[rel] = "UNAVAILABLE"
            continue
        abstracted: list[str] = []
        for kind, lexeme in toks:
            if kind in ("NUMBER", "STRING", "BYTES", "RAWSTR", "RAWBYTES"):
                abstracted.append(f"{kind}:<lit>")
            elif kind == "IDENT":
                abstracted.append("IDENT")
            elif kind == "KW":
                abstracted.append(f"KW:{lexeme}")
            elif kind == "NL":
                abstracted.append("NL")
            else:
                abstracted.append(f"{kind}:{lexeme}")
        shapes[rel] = " ".join(abstracted)
    return sha256_text(canonical_json({"files": shapes, "inputs": list(inputs)}))


def semantic_core_fingerprint(case: Any) -> str:
    from .canonical import semantic_core_fingerprint as _core

    if isinstance(case, dict) and "semantic_recipe" in case:
        from . import generators

        case = generators.rebuild_case_from_recipe(case["semantic_recipe"])
    return _core(case)


def dependency_shape_fingerprint(case: Any) -> str:
    from .canonical import dependency_shape_fingerprint as _shape

    if isinstance(case, dict) and "semantic_recipe" in case:
        from . import generators

        case = generators.rebuild_case_from_recipe(case["semantic_recipe"])
    return _shape(case)


def source_core_fingerprint(files: dict[str, str], mode: str, inputs: list[str] | tuple[str, ...]) -> str | None:
    """Conservative shared source-side core for historical-vs-new audits.

    It keeps literals, strings, declaration order and punctuation while dropping
    comments and formatting; None means the source could not be tokenized and
    must be reported as unavailable rather than treated as zero-intersection.
    """
    tokens_by_file: dict[str, list[str]] = {}
    for rel in sorted(files):
        toks = tokenize_cue(str(files[rel]))
        if toks is None:
            return None
        tokens_by_file[rel] = [f"{kind}:{lex}" for kind, lex in toks if kind != "NL"]
    payload = canonical_json({"files": tokens_by_file, "mode": mode, "inputs": list(inputs)})
    return sha256_text("deep30k-source-core-v1\x1f" + payload)


def structural_fingerprint(case: dict[str, Any]) -> str:
    if isinstance(case, dict) and "semantic_recipe" in case:
        return dependency_shape_fingerprint(case)
    ir = case.get("structural_ir")
    if ir is None:
        ir = {"missing_ir": True}
    payload = {
        "ir": ir,
        "source_shape": lexical_shape_signature(case),
        "mode": case.get("mode"),
    }
    return sha256_text("deep30k-struct-v1\x1f" + canonical_json(payload))


def execution_fingerprint(case: dict[str, Any]) -> str:
    raw_files = case.get("files")
    if not isinstance(raw_files, dict) or not raw_files:
        raise ValueError("case has no files mapping for fingerprint")
    files = {str(k): str(v) for k, v in raw_files.items()}
    # Invalid input specs retain the historical raw payload; a missing dependency
    # or unexpected programming error must not silently alter the fingerprint.
    try:
        mode, inputs = rd._case_input_spec(case)
    except ValueError:
        mode = case.get("mode")
        raw_inputs = case.get("inputs")
        inputs = list(raw_inputs) if isinstance(raw_inputs, list) else raw_inputs
    payload = {
        "files": files,
        "mode": mode,
        "inputs": list(inputs) if isinstance(inputs, (list, tuple)) else inputs,
    }
    raw = json.dumps(
        payload, ensure_ascii=False, sort_keys=True, separators=(",", ":")
    ).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()
