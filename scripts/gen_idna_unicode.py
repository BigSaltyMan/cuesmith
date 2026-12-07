#!/usr/bin/env python3
"""Generate codec/json_schema_idna_tables.mbt from authoritative Unicode 16.0.0 UCD files.

Data Source & Attribution:
  Unicode Character Database (UCD) Version 16.0.0
  - https://www.unicode.org/Public/idna/16.0.0/IdnaMappingTable.txt
    SHA-256: 6db2ef4ed35f3b3de74ebc2e00404a9607f76d499f576b8d4043cf14f1ed175c
  - https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt
    SHA-256: ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f
  - https://www.unicode.org/Public/16.0.0/ucd/CompositionExclusions.txt
    SHA-256: 89e83cf9cc8bef6c1f8bf77e42cf6f0341dfa42e66261f4dbe9b492e7a23c8ee
  - https://www.unicode.org/Public/16.0.0/ucd/extracted/DerivedJoiningType.txt
    SHA-256: 6bd08b97da66b70ccfdab105a352de2984e02625239ec5695422c99b33d854f0
  - https://www.unicode.org/Public/16.0.0/ucd/Scripts.txt
    SHA-256: 9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039
  - https://www.unicode.org/Public/16.0.0/ucd/extracted/DerivedBidiClass.txt
    SHA-256: 71ed943a49c58568d8d92e80ecc2ba2f06e62aee9c8ebb0e6e8bd2c3ed8b180e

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
import sys
import urllib.request
from pathlib import Path

UCD_VERSION = "16.0.0"
UCD_BASE_URL = f"https://www.unicode.org/Public/{UCD_VERSION}/ucd/"
IDNA_BASE_URL = f"https://www.unicode.org/Public/idna/{UCD_VERSION}/"
MAX_CODEPOINT = 0x10FFFF
UNICODE_LICENSE_PATH = (
    Path(__file__).resolve().parent.parent / "LICENSES" / "Unicode-3.0.txt"
)
UNICODE_LICENSE_SHA256 = (
    "e7a93b009565cfce55919a381437ac4db883e9da2126fa28b91d12732bc53d96"
)

UCD_FILES: dict[str, tuple[str, str]] = {
    "IdnaMappingTable.txt": (
        f"{IDNA_BASE_URL}IdnaMappingTable.txt",
        "6db2ef4ed35f3b3de74ebc2e00404a9607f76d499f576b8d4043cf14f1ed175c",
    ),
    "UnicodeData.txt": (
        f"{UCD_BASE_URL}UnicodeData.txt",
        "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f",
    ),
    "CompositionExclusions.txt": (
        f"{UCD_BASE_URL}CompositionExclusions.txt",
        "89e83cf9cc8bef6c1f8bf77e42cf6f0341dfa42e66261f4dbe9b492e7a23c8ee",
    ),
    "DerivedJoiningType.txt": (
        f"{UCD_BASE_URL}extracted/DerivedJoiningType.txt",
        "6bd08b97da66b70ccfdab105a352de2984e02625239ec5695422c99b33d854f0",
    ),
    "Scripts.txt": (
        f"{UCD_BASE_URL}Scripts.txt",
        "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039",
    ),
    "DerivedBidiClass.txt": (
        f"{UCD_BASE_URL}extracted/DerivedBidiClass.txt",
        "71ed943a49c58568d8d92e80ecc2ba2f06e62aee9c8ebb0e6e8bd2c3ed8b180e",
    ),
}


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


def parse_semicolon_ranges(text: str) -> list[tuple[int, int, list[str]]]:
    rows: list[tuple[int, int, list[str]]] = []
    for line in text.splitlines():
        body = line.split("#", 1)[0].strip()
        if not body:
            continue
        parts = [p.strip() for p in body.split(";")]
        left = parts[0]
        if ".." in left:
            lo_s, hi_s = left.split("..")
            rows.append((int(lo_s, 16), int(hi_s, 16), parts[1:]))
        else:
            cp = int(left, 16)
            rows.append((cp, cp, parts[1:]))
    return rows


def parse_idna_mapping_table(
    text: str,
) -> tuple[
    list[tuple[int, int, int]],
    list[tuple[int, int, int]],
    list[tuple[int, int, int]],
    list[int],
]:
    """Parse IdnaMappingTable.txt for Non-Transitional UTS #46 + IDNA2008.

    Status encoding:
      0 = disallowed / valid-NV8 / valid-XV8
      1 = valid / deviation (non-transitional)
      2 = ignored
      3 = mapped-1
      4 = mapped-multi
    """
    status_arr = [0] * (MAX_CODEPOINT + 1)
    map1_expected: dict[int, int] = {}
    map_multi_items: list[tuple[int, tuple[int, ...]]] = []

    for lo, hi, rest in parse_semicolon_ranges(text):
        st = rest[0]
        mp = [int(x, 16) for x in rest[1].split()] if len(rest) > 1 and rest[1] else []
        flag = rest[2] if len(rest) > 2 else ""

        if st == "disallowed" or flag in ("NV8", "XV8"):
            code = 0
        elif st in ("valid", "deviation"):
            code = 1
        elif st == "ignored":
            code = 2
        elif st == "mapped":
            if len(mp) == 1:
                code = 3
                dst = mp[0]
                for cp in range(lo, hi + 1):
                    map1_expected[cp] = dst
            elif len(mp) > 1:
                code = 4
                seq = tuple(mp)
                for cp in range(lo, hi + 1):
                    map_multi_items.append((cp, seq))
            else:
                raise ValueError(f"Empty mapped target at U+{lo:04X}..U+{hi:04X}")
        else:
            raise ValueError(f"Unknown IdnaMappingTable status {st!r} at U+{lo:04X}")

        for cp in range(lo, hi + 1):
            status_arr[cp] = code

    # Compress non-zero status ranges.
    status_ranges: list[tuple[int, int, int]] = []
    cur_s = status_arr[0]
    cur_lo = 0
    for cp in range(1, MAX_CODEPOINT + 1):
        if status_arr[cp] != cur_s:
            if cur_s != 0:
                status_ranges.append((cur_lo, cp - 1, cur_s))
            cur_lo = cp
            cur_s = status_arr[cp]
    if cur_s != 0:
        status_ranges.append((cur_lo, MAX_CODEPOINT, cur_s))

    # Compress map1 as (lo, hi, delta) ranges.
    map1_ranges: list[tuple[int, int, int]] = []
    for cp, dst in sorted(map1_expected.items()):
        delta = dst - cp
        if map1_ranges and map1_ranges[-1][1] + 1 == cp and map1_ranges[-1][2] == delta:
            map1_ranges[-1] = (map1_ranges[-1][0], cp, delta)
        else:
            map1_ranges.append((cp, cp, delta))

    # Deduplicate multi-mapping pool and build sorted index (cp, offset, len).
    map_multi_items.sort(key=lambda item: item[0])
    pool: list[int] = []
    seen_seqs: dict[tuple[int, ...], int] = {}
    multi_index: list[tuple[int, int, int]] = []
    for cp, seq in map_multi_items:
        if seq not in seen_seqs:
            seen_seqs[seq] = len(pool)
            pool.extend(seq)
        multi_index.append((cp, seen_seqs[seq], len(seq)))

    # Self-verify all 0..=0x10FFFF.
    for k in range(len(status_ranges) - 1):
        assert status_ranges[k][1] < status_ranges[k + 1][0]
    for k in range(len(map1_ranges) - 1):
        assert map1_ranges[k][1] < map1_ranges[k + 1][0]
    for k in range(len(multi_index) - 1):
        assert multi_index[k][0] < multi_index[k + 1][0]

    def bsearch_triple(arr: list[tuple[int, int, int]], cp: int, default: int) -> int:
        lo_i, hi_i = 0, len(arr)
        while lo_i < hi_i:
            mid = (lo_i + hi_i) // 2
            s, e, v = arr[mid]
            if cp < s:
                hi_i = mid
            elif cp > e:
                lo_i = mid + 1
            else:
                return v
        return default

    multi_dict = dict(map_multi_items)
    for cp in range(MAX_CODEPOINT + 1):
        got_s = bsearch_triple(status_ranges, cp, 0)
        assert got_s == status_arr[cp], f"status mismatch at U+{cp:04X}"
        if got_s == 3:
            delta = bsearch_triple(map1_ranges, cp, 0)
            assert cp + delta == map1_expected[cp], f"map1 mismatch at U+{cp:04X}"
        elif got_s == 4:
            lo_i, hi_i = 0, len(multi_index)
            found = None
            while lo_i < hi_i:
                mid = (lo_i + hi_i) // 2
                k_cp, off, ln = multi_index[mid]
                if cp < k_cp:
                    hi_i = mid
                elif cp > k_cp:
                    lo_i = mid + 1
                else:
                    found = tuple(pool[off : off + ln])
                    break
            assert found == multi_dict[cp], f"map_multi mismatch at U+{cp:04X}"

    return status_ranges, map1_ranges, multi_index, pool


def parse_unicode_data_and_exclusions(
    ud_text: str, excl_text: str
) -> tuple[
    list[tuple[int, int]],
    list[tuple[int, int, int]],
    list[tuple[int, int]],
    list[tuple[int, int, int]],
    list[tuple[int, int, int]],
]:
    exclusions: set[int] = set()
    for line in excl_text.splitlines():
        body = line.split("#", 1)[0].strip()
        if body:
            exclusions.add(int(body, 16))

    comb_marks_raw: list[tuple[int, int]] = []
    ccc_expected: dict[int, int] = {}
    decomp1: list[tuple[int, int]] = []
    decomp2: list[tuple[int, int, int]] = []
    compose_raw: list[tuple[int, int, int]] = []

    first_cp: int | None = None
    first_cat: str | None = None

    for line in ud_text.splitlines():
        if not line.strip():
            continue
        parts = line.split(";")
        cp = int(parts[0], 16)
        name = parts[1]
        cat = parts[2]
        ccc = int(parts[3])
        decomp_raw = parts[5].strip()

        if name.endswith(", First>"):
            if first_cp is not None:
                raise ValueError(f"Nested First range at U+{cp:04X}")
            first_cp = cp
            first_cat = cat
        elif name.endswith(", Last>"):
            if first_cp is None or first_cat != cat:
                raise ValueError(f"Mismatched Last range at U+{cp:04X}")
            if cat in ("Mn", "Mc", "Me"):
                comb_marks_raw.append((first_cp, cp))
            first_cp = None
            first_cat = None
        else:
            if cat in ("Mn", "Mc", "Me"):
                comb_marks_raw.append((cp, cp))
            if ccc != 0:
                ccc_expected[cp] = ccc
            if decomp_raw and not decomp_raw.startswith("<"):
                targets = [int(x, 16) for x in decomp_raw.split()]
                if len(targets) == 1:
                    decomp1.append((cp, targets[0]))
                elif len(targets) == 2:
                    a, b = targets
                    decomp2.append((cp, a, b))
                    if cp not in exclusions:
                        compose_raw.append((a, b, cp))
                else:
                    raise ValueError(
                        f"Unexpected canonical decomp length {len(targets)} at U+{cp:04X}"
                    )

    if first_cp is not None:
        raise ValueError(f"Unterminated First range starting at U+{first_cp:04X}")

    # Merge combining mark ranges.
    comb_marks: list[tuple[int, int]] = []
    for lo, hi in sorted(comb_marks_raw):
        if comb_marks and comb_marks[-1][1] + 1 >= lo:
            comb_marks[-1] = (comb_marks[-1][0], max(comb_marks[-1][1], hi))
        else:
            comb_marks.append((lo, hi))

    # Merge CCC ranges.
    ccc_ranges: list[tuple[int, int, int]] = []
    for cp, ccc in sorted(ccc_expected.items()):
        if ccc_ranges and ccc_ranges[-1][1] + 1 == cp and ccc_ranges[-1][2] == ccc:
            ccc_ranges[-1] = (ccc_ranges[-1][0], cp, ccc)
        else:
            ccc_ranges.append((cp, cp, ccc))

    decomp1.sort(key=lambda item: item[0])
    decomp2.sort(key=lambda item: item[0])

    # Non-starter decompositions (ccc(a) != 0) are excluded from primary composition.
    compose_pairs = sorted(
        [(a, b, comp) for (a, b, comp) in compose_raw if ccc_expected.get(a, 0) == 0],
        key=lambda item: (item[0], item[1]),
    )

    # Self-verify all 0..=0x10FFFF.
    cm_set: set[int] = set()
    for lo, hi in comb_marks_raw:
        cm_set.update(range(lo, hi + 1))

    for cp in range(MAX_CODEPOINT + 1):
        # Combining marks
        lo_i, hi_i = 0, len(comb_marks)
        is_cm = False
        while lo_i < hi_i:
            mid = (lo_i + hi_i) // 2
            s, e = comb_marks[mid]
            if cp < s:
                hi_i = mid
            elif cp > e:
                lo_i = mid + 1
            else:
                is_cm = True
                break
        assert is_cm == (cp in cm_set), f"combining mark mismatch at U+{cp:04X}"

        # CCC
        lo_i, hi_i = 0, len(ccc_ranges)
        got_ccc = 0
        while lo_i < hi_i:
            mid = (lo_i + hi_i) // 2
            s, e, v = ccc_ranges[mid]
            if cp < s:
                hi_i = mid
            elif cp > e:
                lo_i = mid + 1
            else:
                got_ccc = v
                break
        assert got_ccc == ccc_expected.get(cp, 0), f"ccc mismatch at U+{cp:04X}"

    for k in range(len(decomp1) - 1):
        assert decomp1[k][0] < decomp1[k + 1][0]
    for k in range(len(decomp2) - 1):
        assert decomp2[k][0] < decomp2[k + 1][0]
    d1_keys = {c for c, _ in decomp1}
    d2_keys = {c for c, _, _ in decomp2}
    assert not (d1_keys & d2_keys)
    for k in range(len(compose_pairs) - 1):
        assert (compose_pairs[k][0], compose_pairs[k][1]) < (
            compose_pairs[k + 1][0],
            compose_pairs[k + 1][1],
        )

    return comb_marks, ccc_ranges, decomp1, decomp2, compose_pairs


def parse_joining_type(text: str) -> list[tuple[int, int, int]]:
    jt_map = {"U": 0, "C": 0, "L": 1, "R": 2, "D": 3, "T": 4}
    jt_arr = [0] * (MAX_CODEPOINT + 1)
    for lo, hi, rest in parse_semicolon_ranges(text):
        v = jt_map[rest[0]]
        for cp in range(lo, hi + 1):
            jt_arr[cp] = v

    ranges: list[tuple[int, int, int]] = []
    cur_v = jt_arr[0]
    cur_lo = 0
    for cp in range(1, MAX_CODEPOINT + 1):
        if jt_arr[cp] != cur_v:
            if cur_v != 0:
                ranges.append((cur_lo, cp - 1, cur_v))
            cur_lo = cp
            cur_v = jt_arr[cp]
    if cur_v != 0:
        ranges.append((cur_lo, MAX_CODEPOINT, cur_v))

    for k in range(len(ranges) - 1):
        assert ranges[k][1] < ranges[k + 1][0]
    return ranges


def parse_script_groups(text: str) -> list[tuple[int, int, int]]:
    sc_map = {"Greek": 1, "Hebrew": 2, "Hiragana": 3, "Katakana": 3, "Han": 3}
    sc_arr = [0] * (MAX_CODEPOINT + 1)
    for lo, hi, rest in parse_semicolon_ranges(text):
        v = sc_map.get(rest[0], 0)
        if v != 0:
            for cp in range(lo, hi + 1):
                sc_arr[cp] = v

    ranges: list[tuple[int, int, int]] = []
    cur_v = sc_arr[0]
    cur_lo = 0
    for cp in range(1, MAX_CODEPOINT + 1):
        if sc_arr[cp] != cur_v:
            if cur_v != 0:
                ranges.append((cur_lo, cp - 1, cur_v))
            cur_lo = cp
            cur_v = sc_arr[cp]
    if cur_v != 0:
        ranges.append((cur_lo, MAX_CODEPOINT, cur_v))

    for k in range(len(ranges) - 1):
        assert ranges[k][1] < ranges[k + 1][0]
    return ranges


def parse_bidi_classes(text: str) -> list[tuple[int, int, int]]:
    missing_map = {
        "Left_To_Right": 0,
        "Right_To_Left": 1,
        "Arabic_Letter": 2,
        "European_Terminator": 7,
    }
    bidi_map = {
        "L": 0,
        "R": 1,
        "AL": 2,
        "AN": 3,
        "EN": 4,
        "ES": 5,
        "CS": 6,
        "ET": 7,
        "ON": 8,
        "BN": 9,
        "NSM": 10,
    }
    bidi_arr = [0] * (MAX_CODEPOINT + 1)

    for line in text.splitlines():
        if "@missing:" in line:
            body = line.split("@missing:", 1)[1].strip()
            left, cls_name = [p.strip() for p in body.split(";")]
            a_s, b_s = left.split("..")
            v = missing_map[cls_name]
            for cp in range(int(a_s, 16), int(b_s, 16) + 1):
                bidi_arr[cp] = v

    for lo, hi, rest in parse_semicolon_ranges(text):
        v = bidi_map.get(rest[0], 11)
        for cp in range(lo, hi + 1):
            bidi_arr[cp] = v

    ranges: list[tuple[int, int, int]] = []
    cur_v = bidi_arr[0]
    cur_lo = 0
    for cp in range(1, MAX_CODEPOINT + 1):
        if bidi_arr[cp] != cur_v:
            if cur_v != 0:
                ranges.append((cur_lo, cp - 1, cur_v))
            cur_lo = cp
            cur_v = bidi_arr[cp]
    if cur_v != 0:
        ranges.append((cur_lo, MAX_CODEPOINT, cur_v))

    for k in range(len(ranges) - 1):
        assert ranges[k][1] < ranges[k + 1][0]
    return ranges


def fmt_hex(n: int) -> str:
    if n < 0:
        return f"-0x{-n:X}"
    if n <= 0xFFFF:
        return f"0x{n:04X}"
    return f"0x{n:X}"


def fmt_wrap_items(items: list[str]) -> list[str]:
    if not items:
        return []
    out_lines: list[str] = []
    cur = "  " + items[0] + ","
    for item in items[1:]:
        if len(cur) >= 80:
            out_lines.append(cur)
            cur = "  " + item + ","
        else:
            cur += " " + item + ","
    out_lines.append(cur)
    return out_lines


def fmt_flat_rows(
    ident: str,
    rows: list[tuple[int, ...]],
    hex_cols: tuple[bool, ...],
    doc: str,
) -> list[str]:
    items = [
        fmt_hex(val) if is_hex else str(val)
        for row in rows
        for val, is_hex in zip(row, hex_cols)
    ]
    return [
        "///|",
        f"/// {doc}",
        f"let {ident} : FixedArray[Int32] = [",
        *fmt_wrap_items(items),
        "]",
    ]


def fmt_flat_ints(ident: str, vals: list[int], doc: str) -> list[str]:
    items = [fmt_hex(v) for v in vals]
    return [
        "///|",
        f"/// {doc}",
        f"let {ident} : FixedArray[Int32] = [",
        *fmt_wrap_items(items),
        "]",
    ]


def generate_moonbit(
    status_ranges: list[tuple[int, int, int]],
    map1_ranges: list[tuple[int, int, int]],
    multi_index: list[tuple[int, int, int]],
    multi_pool: list[int],
    comb_marks: list[tuple[int, int]],
    ccc_ranges: list[tuple[int, int, int]],
    decomp1: list[tuple[int, int]],
    decomp2: list[tuple[int, int, int]],
    compose_pairs: list[tuple[int, int, int]],
    jt_ranges: list[tuple[int, int, int]],
    script_ranges: list[tuple[int, int, int]],
    bidi_ranges: list[tuple[int, int, int]],
    license_text: str | None = None,
) -> str:
    verbatim_license = (
        license_text if license_text is not None else load_unicode_license_text()
    )
    license_comment_lines = [
        f"// {raw_line}" if raw_line else "//"
        for raw_line in verbatim_license.rstrip("\n").splitlines()
    ]

    lines: list[str] = [
        "// Generated by scripts/gen_idna_unicode.py from Unicode Character Database 16.0.0.",
        "// DO NOT EDIT BY HAND. Re-run `python scripts/gen_idna_unicode.py` to regenerate.",
        "//",
        "// Sources (Unicode 16.0.0):",
    ]
    for fn in (
        "IdnaMappingTable.txt",
        "UnicodeData.txt",
        "CompositionExclusions.txt",
        "DerivedJoiningType.txt",
        "Scripts.txt",
        "DerivedBidiClass.txt",
    ):
        url, sha = UCD_FILES[fn]
        lines.append(f"//   {url}")
        lines.append(f"//     SHA-256: {sha}")
    lines.extend([
        "//",
        "// License: Unicode License v3 (SPDX-License-Identifier: Unicode-3.0).",
        "// See `NOTICE` and `LICENSES/Unicode-3.0.txt` in the repository root.",
        "// Original UCD 16.0.0 source notice: Copyright (c) 1991-2024 Unicode, Inc.",
        "// Distributed under the Terms of Use in https://www.unicode.org/copyright.html",
        "// and https://www.unicode.org/license.txt.",
        "//",
        *license_comment_lines,
        "",
    ])

    lines.extend([
        "///|",
        "/// Binary-searches a sorted flat `(lo, hi, value)` table of stride 3.",
        "fn idna_bsearch_range_val(",
        "  table : FixedArray[Int32],",
        "  cp : Int32,",
        "  default_val : Int32,",
        ") -> Int32 {",
        "  let mut lo = 0",
        "  let mut hi = table.length() / 3",
        "  while lo < hi {",
        "    let mid = lo + (hi - lo) / 2",
        "    let base = mid * 3",
        "    let start = table[base]",
        "    let end = table[base + 1]",
        "    if cp < start {",
        "      hi = mid",
        "    } else if cp > end {",
        "      lo = mid + 1",
        "    } else {",
        "      return table[base + 2]",
        "    }",
        "  }",
        "  default_val",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_status_ranges",
            status_ranges,
            (True, True, False),
            "Non-zero UTS #46 / IDNA 2008 status ranges `(lo, hi, status)`.",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Returns UTS #46 non-transitional + IDNA 2008 status for `cp`:",
        "/// `0` = disallowed/NV8/XV8, `1` = valid/deviation, `2` = ignored,",
        "/// `3` = mapped-1, `4` = mapped-multi.",
        "fn idna_lookup_status(cp : Int32) -> Int32 {",
        "  if cp < 0 || cp > 0x10FFFF {",
        "    return 0",
        "  }",
        "  idna_bsearch_range_val(idna_status_ranges, cp, 0)",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_map1_ranges",
            map1_ranges,
            (True, True, False),
            "Single-codepoint UTS #46 mapping ranges `(lo, hi, delta)` (`dst = cp + delta`).",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Maps a `status == 3` (mapped-1) codepoint to its single target codepoint.",
        "fn idna_lookup_map1(cp : Int32) -> Int32 {",
        "  cp + idna_bsearch_range_val(idna_map1_ranges, cp, 0)",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_map_multi_index",
            multi_index,
            (True, False, False),
            "Multi-codepoint UTS #46 mapping index `(cp, offset, len)`.",
        )
    )
    lines.append("")
    lines.extend(
        fmt_flat_ints(
            "idna_map_multi_pool",
            multi_pool,
            "Deduplicated flat pool of multi-codepoint UTS #46 mapping targets.",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Appends the multi-codepoint UTS #46 mapping for `cp` to `out`.",
        "fn idna_append_map_multi(cp : Int32, out : Array[Int32]) -> Unit {",
        "  let mut lo = 0",
        "  let mut hi = idna_map_multi_index.length() / 3",
        "  while lo < hi {",
        "    let mid = lo + (hi - lo) / 2",
        "    let base = mid * 3",
        "    let key = idna_map_multi_index[base]",
        "    if cp < key {",
        "      hi = mid",
        "    } else if cp > key {",
        "      lo = mid + 1",
        "    } else {",
        "      let off = idna_map_multi_index[base + 1]",
        "      let len = idna_map_multi_index[base + 2]",
        "      for j in 0..<len {",
        "        out.push(idna_map_multi_pool[off + j])",
        "      }",
        "      return",
        "    }",
        "  }",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_combining_mark_ranges",
            comb_marks,
            (True, True),
            "Unicode 16.0.0 General Category Mn/Mc/Me combining mark ranges `(lo, hi)`.",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Returns `true` if `cp` is a Unicode combining mark (`Mn`, `Mc`, or `Me`).",
        "fn idna_is_combining_mark(cp : Int32) -> Bool {",
        "  let mut lo = 0",
        "  let mut hi = idna_combining_mark_ranges.length() / 2",
        "  while lo < hi {",
        "    let mid = lo + (hi - lo) / 2",
        "    let base = mid * 2",
        "    let start = idna_combining_mark_ranges[base]",
        "    let end = idna_combining_mark_ranges[base + 1]",
        "    if cp < start {",
        "      hi = mid",
        "    } else if cp > end {",
        "      lo = mid + 1",
        "    } else {",
        "      return true",
        "    }",
        "  }",
        "  false",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_ccc_ranges",
            ccc_ranges,
            (True, True, False),
            "Non-zero Canonical Combining Class ranges `(lo, hi, ccc)`.",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Returns the UCD 16.0.0 Canonical Combining Class of `cp` (default `0`).",
        "fn idna_ccc(cp : Int32) -> Int32 {",
        "  idna_bsearch_range_val(idna_ccc_ranges, cp, 0)",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_decomp1",
            decomp1,
            (True, True),
            "Sorted 1-codepoint non-Hangul canonical decompositions `(cp, dst)`.",
        )
    )
    lines.append("")
    lines.extend(
        fmt_flat_rows(
            "idna_decomp2",
            decomp2,
            (True, True, True),
            "Sorted 2-codepoint non-Hangul canonical decompositions `(cp, dst1, dst2)`.",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Appends the non-Hangul single-step canonical decomposition of `cp` to `out`.",
        "/// Returns `true` if `cp` decomposed.",
        "fn idna_decomp_append(cp : Int32, out : Array[Int32]) -> Bool {",
        "  let mut lo1 = 0",
        "  let mut hi1 = idna_decomp1.length() / 2",
        "  while lo1 < hi1 {",
        "    let mid = lo1 + (hi1 - lo1) / 2",
        "    let base = mid * 2",
        "    let key = idna_decomp1[base]",
        "    if cp < key {",
        "      hi1 = mid",
        "    } else if cp > key {",
        "      lo1 = mid + 1",
        "    } else {",
        "      out.push(idna_decomp1[base + 1])",
        "      return true",
        "    }",
        "  }",
        "  let mut lo2 = 0",
        "  let mut hi2 = idna_decomp2.length() / 3",
        "  while lo2 < hi2 {",
        "    let mid = lo2 + (hi2 - lo2) / 2",
        "    let base = mid * 3",
        "    let key = idna_decomp2[base]",
        "    if cp < key {",
        "      hi2 = mid",
        "    } else if cp > key {",
        "      lo2 = mid + 1",
        "    } else {",
        "      out.push(idna_decomp2[base + 1])",
        "      out.push(idna_decomp2[base + 2])",
        "      return true",
        "    }",
        "  }",
        "  false",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_compose_table",
            compose_pairs,
            (True, True, True),
            "Sorted non-Hangul primary composites `(a, b, composite)`.",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Looks up the non-Hangul canonical primary composite for `(a, b)`.",
        "fn idna_compose_pair(a : Int32, b : Int32) -> Int32? {",
        "  let mut lo = 0",
        "  let mut hi = idna_compose_table.length() / 3",
        "  while lo < hi {",
        "    let mid = lo + (hi - lo) / 2",
        "    let base = mid * 3",
        "    let ea = idna_compose_table[base]",
        "    let eb = idna_compose_table[base + 1]",
        "    if a < ea || (a == ea && b < eb) {",
        "      hi = mid",
        "    } else if a > ea || b > eb {",
        "      lo = mid + 1",
        "    } else {",
        "      return Some(idna_compose_table[base + 2])",
        "    }",
        "  }",
        "  None",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_joining_type_ranges",
            jt_ranges,
            (True, True, False),
            "Non-zero UCD Joining_Type ranges `(lo, hi, jt)` (`1=L, 2=R, 3=D, 4=T`).",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Returns Joining_Type for `cp`: `0=other(U/C), 1=L, 2=R, 3=D, 4=T`.",
        "fn idna_joining_type(cp : Int32) -> Int32 {",
        "  idna_bsearch_range_val(idna_joining_type_ranges, cp, 0)",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_script_group_ranges",
            script_ranges,
            (True, True, False),
            "IDNA context Script group ranges `(lo, hi, grp)` (`1=Greek, 2=Hebrew, 3=Hiragana/Katakana/Han`).",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Returns IDNA context Script group: `0=other, 1=Greek, 2=Hebrew, 3=Hiragana/Katakana/Han`.",
        "fn idna_script_group(cp : Int32) -> Int32 {",
        "  idna_bsearch_range_val(idna_script_group_ranges, cp, 0)",
        "}",
        "",
    ])

    lines.extend(
        fmt_flat_rows(
            "idna_bidi_class_ranges",
            bidi_ranges,
            (True, True, False),
            "Non-L Bidi_Class ranges `(lo, hi, cls)` (`1=R, 2=AL, 3=AN, 4=EN, 5=ES, 6=CS, 7=ET, 8=ON, 9=BN, 10=NSM, 11=disallowed`).",
        )
    )
    lines.append("")
    lines.extend([
        "///|",
        "/// Returns Bidi_Class for `cp` (`0=L` default, `1..=10` RFC 5893 classes, `11=other disallowed`).",
        "fn idna_bidi_class(cp : Int32) -> Int32 {",
        "  idna_bsearch_range_val(idna_bidi_class_ranges, cp, 0)",
        "}",
        "",
    ])

    return "\n".join(lines)


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(
        description="Generate codec/json_schema_idna_tables.mbt from Unicode 16.0.0 UCD files."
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
        default=repo_root / "codec" / "json_schema_idna_tables.mbt",
        help="Path to generated MoonBit source file.",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Verify that the output file is up to date without modifying it.",
    )
    args = parser.parse_args()

    idna_text = load_ucd_file("IdnaMappingTable.txt", args.ucd_dir)
    ud_text = load_ucd_file("UnicodeData.txt", args.ucd_dir)
    excl_text = load_ucd_file("CompositionExclusions.txt", args.ucd_dir)
    jt_text = load_ucd_file("DerivedJoiningType.txt", args.ucd_dir)
    sc_text = load_ucd_file("Scripts.txt", args.ucd_dir)
    bidi_text = load_ucd_file("DerivedBidiClass.txt", args.ucd_dir)

    status_ranges, map1_ranges, multi_index, multi_pool = parse_idna_mapping_table(
        idna_text
    )
    comb_marks, ccc_ranges, decomp1, decomp2, compose_pairs = (
        parse_unicode_data_and_exclusions(ud_text, excl_text)
    )
    jt_ranges = parse_joining_type(jt_text)
    script_ranges = parse_script_groups(sc_text)
    bidi_ranges = parse_bidi_classes(bidi_text)
    license_text = load_unicode_license_text()

    generated = generate_moonbit(
        status_ranges,
        map1_ranges,
        multi_index,
        multi_pool,
        comb_marks,
        ccc_ranges,
        decomp1,
        decomp2,
        compose_pairs,
        jt_ranges,
        script_ranges,
        bidi_ranges,
        license_text=license_text,
    )

    if args.check:
        if not args.output.exists():
            print(f"ERROR: {args.output} does not exist.", file=sys.stderr)
            return 1
        existing = args.output.read_text(encoding="utf-8").replace("\r\n", "\n")
        if existing != generated:
            print(
                f"ERROR: {args.output} is out of date. "
                "Re-run `python scripts/gen_idna_unicode.py`.",
                file=sys.stderr,
            )
            return 1
        print(
            f"OK: {args.output} is up to date "
            f"(UCD {UCD_VERSION}: {len(status_ranges)} status, {len(map1_ranges)} map1, "
            f"{len(multi_index)} map_multi, {len(compose_pairs)} compose, {len(bidi_ranges)} bidi)."
        )
        return 0

    args.output.parent.mkdir(parents=True, exist_ok=True)
    with open(args.output, "w", encoding="utf-8", newline="\n") as f:
        f.write(generated)
    print(
        f"Wrote {args.output} "
        f"(UCD {UCD_VERSION}: {len(status_ranges)} status, {len(map1_ranges)} map1, "
        f"{len(multi_index)} map_multi, {len(compose_pairs)} compose, {len(bidi_ranges)} bidi)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
