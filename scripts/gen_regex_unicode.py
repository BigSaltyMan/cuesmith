#!/usr/bin/env python3
"""Generate eval/regex_unicode.mbt from authoritative Unicode 16.0.0 UCD files.

Data Source & Attribution:
  Unicode Character Database (UCD) Version 16.0.0
  - https://www.unicode.org/Public/16.0.0/ucd/CaseFolding.txt
    SHA-256: 6f1f9c588eb4a5c718d9e8f93b782685e5c7fec872cf05e8e6878053599e09bb
  - https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt
    SHA-256: ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f
  - https://www.unicode.org/Public/16.0.0/ucd/Scripts.txt
    SHA-256: 9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039

License:
  Unicode data derived from Unicode Character Database 16.0.0 (Copyright (c)
  1991-2024 Unicode, Inc. in UCD 16.0.0 data files) is subject to Unicode
  License v3 (SPDX-License-Identifier: Unicode-3.0). See `NOTICE` and
  `LICENSES/Unicode-3.0.txt` (verbatim copy of https://www.unicode.org/license.txt)
  for the complete copyright and permission notice.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import sys
import urllib.request
from collections import defaultdict
from pathlib import Path

UCD_VERSION = "16.0.0"
UCD_BASE_URL = f"https://www.unicode.org/Public/{UCD_VERSION}/ucd/"
MAX_CODEPOINT = 0x10FFFF
UNICODE_LICENSE_PATH = Path(__file__).resolve().parent.parent / "LICENSES" / "Unicode-3.0.txt"
UNICODE_LICENSE_SHA256 = "e7a93b009565cfce55919a381437ac4db883e9da2126fa28b91d12732bc53d96"

UCD_FILES: dict[str, tuple[str, str]] = {
    "CaseFolding.txt": (
        f"{UCD_BASE_URL}CaseFolding.txt",
        "6f1f9c588eb4a5c718d9e8f93b782685e5c7fec872cf05e8e6878053599e09bb",
    ),
    "UnicodeData.txt": (
        f"{UCD_BASE_URL}UnicodeData.txt",
        "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f",
    ),
    "Scripts.txt": (
        f"{UCD_BASE_URL}Scripts.txt",
        "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039",
    ),
}

EXPECTED_SUBCATEGORIES = [
    "Cc", "Cf", "Cn", "Co", "Cs",
    "Ll", "Lm", "Lo", "Lt", "Lu",
    "Mc", "Me", "Mn",
    "Nd", "Nl", "No",
    "Pc", "Pd", "Pe", "Pf", "Pi", "Po", "Ps",
    "Sc", "Sk", "Sm", "So",
    "Zl", "Zp", "Zs",
]
EXPECTED_MAJOR_CATEGORIES = ["C", "L", "M", "N", "P", "S", "Z"]


def load_ucd_file(filename: str, ucd_dir: Path | None) -> str:
    url, expected_sha256 = UCD_FILES[filename]
    raw: bytes
    should_cache = False
    local_path: Path | None = None
    if ucd_dir is not None:
        local_path = ucd_dir / filename
        if local_path.exists():
            raw = local_path.read_bytes()
        else:
            with urllib.request.urlopen(url, timeout=30) as resp:
                raw = resp.read()
            should_cache = True
    else:
        with urllib.request.urlopen(url, timeout=30) as resp:
            raw = resp.read()

    actual_sha256 = hashlib.sha256(raw).hexdigest()
    if actual_sha256 != expected_sha256:
        raise ValueError(
            f"SHA-256 mismatch for {filename}: "
            f"expected {expected_sha256}, got {actual_sha256}"
        )
    if should_cache and local_path is not None:
        assert ucd_dir is not None
        ucd_dir.mkdir(parents=True, exist_ok=True)
        local_path.write_bytes(raw)
    return raw.decode("utf-8")


def load_unicode_license_text(license_path: Path = UNICODE_LICENSE_PATH) -> str:
    if not license_path.is_file():
        raise FileNotFoundError(f"Missing Unicode-3.0 license file: {license_path}")
    raw = license_path.read_bytes()
    if b"\r" in raw:
        raise ValueError(f"{license_path} must use LF-only line endings")
    digest = hashlib.sha256(raw).hexdigest()
    if digest != UNICODE_LICENSE_SHA256:
        raise ValueError(
            f"SHA-256 mismatch for {license_path}: "
            f"expected {UNICODE_LICENSE_SHA256}, got {digest}"
        )
    return raw.decode("utf-8")


def merge_ranges(ranges: list[tuple[int, int]]) -> list[tuple[int, int]]:
    if not ranges:
        return []
    ordered = sorted(ranges)
    merged: list[tuple[int, int]] = [ordered[0]]
    for lo, hi in ordered[1:]:
        prev_lo, prev_hi = merged[-1]
        if lo <= prev_hi + 1:
            if hi > prev_hi:
                merged[-1] = (prev_lo, hi)
        else:
            merged.append((lo, hi))
    return merged


def complement_ranges(ranges: list[tuple[int, int]]) -> list[tuple[int, int]]:
    norm = merge_ranges(ranges)
    out: list[tuple[int, int]] = []
    cur = 0
    for lo, hi in norm:
        if cur < lo:
            out.append((cur, lo - 1))
        if hi >= MAX_CODEPOINT:
            return out
        cur = hi + 1
    if cur <= MAX_CODEPOINT:
        out.append((cur, MAX_CODEPOINT))
    return out


def parse_case_folding(text: str) -> tuple[list[tuple[int, int, int, int]], dict[int, int]]:
    """Parse UCD CaseFolding.txt Simple Case Folding (status C and S ONLY)."""
    parent: dict[int, int] = {}

    def find(x: int) -> int:
        while parent.get(x, x) != x:
            parent[x] = parent.get(parent[x], parent[x])
            x = parent[x]
        return x

    def union(a: int, b: int) -> None:
        ra, rb = find(a), find(b)
        if ra != rb:
            if ra < rb:
                parent[rb] = ra
            else:
                parent[ra] = rb

    cs_pairs: list[tuple[int, int]] = []
    dst_map: dict[int, int] = {}
    for line in text.splitlines():
        body = line.split("#", 1)[0].strip()
        if not body:
            continue
        parts = [p.strip() for p in body.split(";")]
        if len(parts) < 3:
            continue
        status = parts[1]
        # STRICTLY status C (common) and S (simple) only — NEVER F (full) or T (Turkic).
        if status not in ("C", "S"):
            continue
        src = int(parts[0], 16)
        dst_tokens = parts[2].split()
        if len(dst_tokens) != 1:
            raise ValueError(f"Expected 1-to-1 mapping for C/S entry: {line}")
        dst = int(dst_tokens[0], 16)
        cs_pairs.append((src, dst))
        dst_map[src] = dst
        union(src, dst)

    classes: dict[int, set[int]] = defaultdict(set)
    for src, dst in cs_pairs:
        root = find(src)
        classes[root].add(src)
        classes[root].add(dst)

    # Pick the unique CaseFolding sink as canonical representative for each equivalence class.
    canonical: dict[int, int] = {}
    for members in classes.values():
        sinks = sorted(m for m in members if m not in dst_map)
        rep = sinks[0] if len(sinks) == 1 else min(members)
        for m in members:
            if m != rep:
                canonical[m] = rep

    # Compress sorted (code -> rep) pairs into strictly disjoint (start, end, step, delta) runs.
    # Because items are strictly increasing in key, consecutive elements separated by step == 2
    # guarantee the intermediate odd codepoint is NOT in canonical (so it maps to identity).
    items = sorted(canonical.items())
    runs: list[tuple[int, int, int, int]] = []
    i = 0
    n = len(items)
    while i < n:
        start, rep = items[i]
        delta = rep - start
        if i + 1 < n and (items[i + 1][1] - items[i + 1][0]) == delta:
            step = items[i + 1][0] - start
            if step in (1, 2):
                end = items[i + 1][0]
                j = i + 2
                while (
                    j < n
                    and items[j][0] == end + step
                    and (items[j][1] - items[j][0]) == delta
                ):
                    end = items[j][0]
                    j += 1
                runs.append((start, end, step, delta))
                i = j
                continue
        runs.append((start, start, 1, delta))
        i += 1

    # Self-verify strict disjointness and exact lookup across all 0..=0x10FFFF.
    for k in range(len(runs) - 1):
        if runs[k][1] >= runs[k + 1][0]:
            raise AssertionError(f"Overlapping fold runs at index {k}: {runs[k]} vs {runs[k + 1]}")

    def eval_fold(cp: int) -> int:
        if cp < 0x80:
            return cp + 32 if 0x41 <= cp <= 0x5A else cp
        lo, hi = 0, len(runs)
        while lo < hi:
            mid = lo + (hi - lo) // 2
            s, e, st, d = runs[mid]
            if cp < s:
                hi = mid
            elif cp > e:
                lo = mid + 1
            else:
                if st == 1 or (cp - s) % st == 0:
                    return cp + d
                return cp
        return cp

    for cp in range(MAX_CODEPOINT + 1):
        expected = canonical.get(cp, cp)
        got = eval_fold(cp)
        if got != expected:
            raise AssertionError(
                f"Fold mismatch at U+{cp:04X}: expected U+{expected:04X}, got U+{got:04X}"
            )

    return runs, canonical


def parse_unicode_data(text: str) -> dict[str, list[tuple[int, int]]]:
    """Parse UCD UnicodeData.txt into all 30 subcategories and 7 major categories."""
    subcats: dict[str, list[tuple[int, int]]] = defaultdict(list)
    first_cp: int | None = None
    first_cat: str | None = None

    for line in text.splitlines():
        line = line.strip()
        if not line:
            continue
        parts = line.split(";")
        if len(parts) < 3:
            continue
        cp = int(parts[0], 16)
        name = parts[1]
        cat = parts[2]
        if name.endswith(", First>"):
            if first_cp is not None:
                raise ValueError(f"Nested First range at U+{cp:04X}")
            first_cp = cp
            first_cat = cat
        elif name.endswith(", Last>"):
            if first_cp is None or first_cat != cat:
                raise ValueError(f"Mismatched Last range at U+{cp:04X}")
            subcats[cat].append((first_cp, cp))
            first_cp = None
            first_cat = None
        else:
            subcats[cat].append((cp, cp))

    if first_cp is not None:
        raise ValueError(f"Unterminated First range starting at U+{first_cp:04X}")

    all_assigned = merge_ranges([r for rs in subcats.values() for r in rs])
    subcats["Cn"] = complement_ranges(all_assigned)

    if sorted(subcats.keys()) != EXPECTED_SUBCATEGORIES:
        raise AssertionError(
            f"Unexpected subcategories: {sorted(subcats.keys())}"
        )

    props: dict[str, list[tuple[int, int]]] = {}
    for cat in EXPECTED_SUBCATEGORIES:
        props[cat] = merge_ranges(subcats[cat])

    for major in EXPECTED_MAJOR_CATEGORIES:
        combined: list[tuple[int, int]] = []
        for cat in EXPECTED_SUBCATEGORIES:
            if cat[0] == major:
                combined.extend(props[cat])
        props[major] = merge_ranges(combined)

    # Self-verify that all 7 major categories partition 0x0000..0x10FFFF completely.
    all_major = merge_ranges([r for m in EXPECTED_MAJOR_CATEGORIES for r in props[m]])
    if all_major != [(0x0000, MAX_CODEPOINT)]:
        raise AssertionError(f"Major categories do not partition Unicode: {all_major}")

    props["ASCII"] = [(0x0000, 0x007F)]
    props["Any"] = [(0x0000, MAX_CODEPOINT)]
    return props


def parse_scripts(text: str) -> dict[str, list[tuple[int, int]]]:
    """Parse UCD Scripts.txt into all Unicode 16.0.0 Script property tables."""
    scripts: dict[str, list[tuple[int, int]]] = defaultdict(list)
    for line in text.splitlines():
        body = line.split("#", 1)[0].strip()
        if not body:
            continue
        left, name = [p.strip() for p in body.split(";")]
        if ".." in left:
            lo_s, hi_s = left.split("..")
            scripts[name].append((int(lo_s, 16), int(hi_s, 16)))
        else:
            cp = int(left, 16)
            scripts[name].append((cp, cp))
    if "Unknown" in scripts:
        raise AssertionError("Unexpected explicit Unknown script in Scripts.txt")
    # Per UCD 16.0.0 Scripts.txt `@missing: 0000..10FFFF; Unknown` (Zzzz),
    # all codepoints not explicitly assigned to a script belong to `Unknown`.
    all_assigned = merge_ranges([r for rs in scripts.values() for r in rs])
    scripts["Unknown"] = complement_ranges(all_assigned)
    merged = {name: merge_ranges(rs) for name, rs in sorted(scripts.items())}
    all_scripts = merge_ranges([r for rs in merged.values() for r in rs])
    if all_scripts != [(0x0000, MAX_CODEPOINT)]:
        raise AssertionError(f"Scripts do not partition Unicode: {all_scripts}")
    return merged


def fmt_hex(n: int) -> str:
    if n < 0:
        return f"-0x{-n:X}"
    if n <= 0xFFFF:
        return f"0x{n:04X}"
    return f"0x{n:X}"


def fmt_range_array(ident: str, ranges: list[tuple[int, int]]) -> list[str]:
    lines = ["///|"]
    single_line_items = ", ".join(f"({fmt_hex(lo)}, {fmt_hex(hi)})" for lo, hi in ranges)
    single_line = f"let {ident} : Array[(Int32, Int32)] = [{single_line_items}]"
    if len(single_line) <= 80:
        lines.append(single_line)
    else:
        lines.append(f"let {ident} : Array[(Int32, Int32)] = [")
        for lo, hi in ranges:
            lines.append(f"  ({fmt_hex(lo)}, {fmt_hex(hi)}),")
        lines.append("]")
    return lines


def generate_moonbit(
    fold_runs: list[tuple[int, int, int, int]],
    categories: dict[str, list[tuple[int, int]]],
    scripts: dict[str, list[tuple[int, int]]],
    license_text: str | None = None,
) -> str:
    collisions = set(categories.keys()) & set(scripts.keys())
    if collisions:
        raise AssertionError(f"Category/Script name collisions: {collisions}")

    verbatim_license = (
        license_text if license_text is not None else load_unicode_license_text()
    )
    license_comment_lines = [
        f"// {raw_line}" if raw_line else "//"
        for raw_line in verbatim_license.rstrip("\n").splitlines()
    ]

    lines: list[str] = [
        "// Generated by scripts/gen_regex_unicode.py from Unicode Character Database 16.0.0.",
        "// DO NOT EDIT BY HAND. Re-run `python scripts/gen_regex_unicode.py` to regenerate.",
        "//",
        "// Sources (Unicode 16.0.0):",
        f"//   {UCD_FILES['CaseFolding.txt'][0]}",
        f"//     SHA-256: {UCD_FILES['CaseFolding.txt'][1]}",
        f"//   {UCD_FILES['UnicodeData.txt'][0]}",
        f"//     SHA-256: {UCD_FILES['UnicodeData.txt'][1]}",
        f"//   {UCD_FILES['Scripts.txt'][0]}",
        f"//     SHA-256: {UCD_FILES['Scripts.txt'][1]}",
        "//",
        "// License: Unicode License v3 (SPDX-License-Identifier: Unicode-3.0).",
        "// See `NOTICE` and `LICENSES/Unicode-3.0.txt` in the repository root.",
        "// Original UCD 16.0.0 source notice: Copyright (c) 1991-2024 Unicode, Inc.",
        "// Distributed under the Terms of Use in https://www.unicode.org/copyright.html",
        "// and https://www.unicode.org/license.txt.",
        "//",
        *license_comment_lines,
        "",
        "///|",
        "/// Sorted, strictly disjoint UCD 16.0.0 Simple Case Folding (status C + S only)",
        "/// range entries encoded as `(start, end, step, delta)`.",
        "///",
        "/// For a codepoint `c` in `start..=end`: if `step == 1` or `(c - start) % step == 0`,",
        "/// `c` folds to `c + delta`; otherwise `c` maps to itself.",
        "let unicode_fold_ranges : Array[(Int32, Int32, Int32, Int32)] = [",
    ]
    for start, end, step, delta in fold_runs:
        lines.append(f"  ({fmt_hex(start)}, {fmt_hex(end)}, {step}, {delta}),")
    lines.append("]")
    lines.append("")

    lines.extend([
        "///|",
        "/// Unicode 16.0.0 Simple Case Folding (status C + S only) on scalar codepoints.",
        "///",
        "/// Maps every codepoint in a C/S case-folding equivalence class to a single",
        "/// canonical representative in `O(log N)` time with an ASCII fast path.",
        "fn unicode_fold_code(code : Int32) -> Int32 {",
        "  if code < 0x80 {",
        "    return if code >= 0x41 && code <= 0x5A { code + 32 } else { code }",
        "  }",
        "  let mut lo = 0",
        "  let mut hi = unicode_fold_ranges.length()",
        "  while lo < hi {",
        "    let mid = lo + (hi - lo) / 2",
        "    let (start, end, step, delta) = unicode_fold_ranges[mid]",
        "    if code < start {",
        "      hi = mid",
        "    } else if code > end {",
        "      lo = mid + 1",
        "    } else {",
        "      return if step == 1 || (code - start) % step == 0 {",
        "        code + delta",
        "      } else {",
        "        code",
        "      }",
        "    }",
        "  }",
        "  code",
        "}",
        "",
    ])

    # Emit General Categories (all 30 subcategories + 7 major categories + ASCII + Any).
    ordered_cat_names = (
        ["ASCII", "Any"]
        + EXPECTED_MAJOR_CATEGORIES
        + EXPECTED_SUBCATEGORIES
    )
    prop_ident: dict[str, str] = {}
    for name in ordered_cat_names:
        ident = f"unicode_cat_{name.lower()}"
        prop_ident[name] = ident
        if name == "Cs":
            lines.append("///|")
            lines.append(
                "/// Surrogate codepoints (`0xD800..0xDFFF`) are included in the UCD 16.0.0"
            )
            lines.append(
                "/// table for completeness (matching Go RE2 `\\p{Cs}` syntax acceptance), while"
            )
            lines.append(
                "/// valid UTF-8/Unicode scalar `Char` inputs never contain surrogates."
            )
            single = f"let {ident} : Array[(Int32, Int32)] = [(0xD800, 0xDFFF)]"
            lines.append(single)
        else:
            lines.extend(fmt_range_array(ident, categories[name]))
        lines.append("")

    # Emit all Unicode 16.0.0 Scripts.
    for name in sorted(scripts.keys()):
        ident = f"unicode_script_{name.lower()}"
        prop_ident[name] = ident
        lines.extend(fmt_range_array(ident, scripts[name]))
        lines.append("")

    # Emit O(1)-allocation lookup function.
    lines.extend([
        "///|",
        "/// Returns the precomputed, sorted, disjoint UCD 16.0.0 codepoint ranges for a",
        "/// Unicode General Category, `ASCII`, `Any`, or Script name, with zero per-call",
        "/// allocation.",
        "///",
        "/// Note: `Cs` (`0xD800..0xDFFF`) is present in the UCD 16.0.0 table for",
        "/// completeness (matching Go RE2 `\\p{Cs}` syntax acceptance), while valid",
        "/// UTF-8/Unicode scalar `Char` inputs never contain surrogates.",
        "fn unicode_property_ranges(name : String) -> Array[(Int32, Int32)]? {",
        "  match name {",
    ])
    for name in ordered_cat_names:
        lines.append(f'    "{name}" => Some({prop_ident[name]})')
    for name in sorted(scripts.keys()):
        lines.append(f'    "{name}" => Some({prop_ident[name]})')
    lines.extend([
        "    _ => None",
        "  }",
        "}",
        "",
    ])
    return "\n".join(lines)


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Generate eval/regex_unicode.mbt from Unicode 16.0.0 UCD files."
    )
    parser.add_argument(
        "--ucd-dir",
        type=Path,
        default=None,
        help="Optional local cache directory for UCD 16.0.0 files.",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=repo_root / "eval" / "regex_unicode.mbt",
        help="Path to generated MoonBit source file.",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify that the output file is up to date without modifying it.",
    )
    args = parser.parse_args()

    cf_text = load_ucd_file("CaseFolding.txt", args.ucd_dir)
    ud_text = load_ucd_file("UnicodeData.txt", args.ucd_dir)
    sc_text = load_ucd_file("Scripts.txt", args.ucd_dir)

    fold_runs, _ = parse_case_folding(cf_text)
    categories = parse_unicode_data(ud_text)
    scripts = parse_scripts(sc_text)
    license_text = load_unicode_license_text()
    generated = generate_moonbit(
        fold_runs, categories, scripts, license_text=license_text
    )

    if args.check:
        if not args.output.exists():
            print(f"ERROR: {args.output} does not exist.", file=sys.stderr)
            return 1
        existing = args.output.read_text(encoding="utf-8").replace("\r\n", "\n")
        if existing != generated:
            print(
                f"ERROR: {args.output} is out of date. "
                "Re-run `python scripts/gen_regex_unicode.py`.",
                file=sys.stderr,
            )
            return 1
        print(
            f"OK: {args.output} is up to date "
            f"(UCD {UCD_VERSION}: {len(fold_runs)} fold runs, "
            f"{len(categories)} categories, {len(scripts)} scripts)."
        )
        return 0

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with open(args.output, "w", encoding="utf-8", newline="\n") as f:
        f.write(generated)
    print(
        f"Wrote {args.output} "
        f"(UCD {UCD_VERSION}: {len(fold_runs)} fold runs, "
        f"{len(categories)} categories, {len(scripts)} scripts)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
