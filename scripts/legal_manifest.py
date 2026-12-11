#!/usr/bin/env python3
"""Shared third-party license, NOTICE, and source-attribution manifest for CueSmith.

Imported by `build_studio.py`, `test_studio.py`, `package_release.py`, and
`release_audit.py` so every distribution path enforces the exact same
verbatim license inventory, NOTICE mappings, and source-file attributions.
"""

from __future__ import annotations

import hashlib
from pathlib import Path

APACHE_LICENSE_SHA256 = (
    "560bf421eb92972125b70ae32f55774c583d656d699c1286c94723b8426983a0"
)

# Exhaustive, exact inventory of LF-only verbatim files in LICENSES/.
# Format: (relative_path, expected_sha256, human_label)
REQUIRED_LICENSE_FILES: tuple[tuple[str, str, str], ...] = (
    (
        "LICENSES/Unicode-3.0.txt",
        "e7a93b009565cfce55919a381437ac4db883e9da2126fa28b91d12732bc53d96",
        "Unicode-3.0",
    ),
    (
        "LICENSES/WHATWG-BSD-3-Clause.txt",
        "03a8dc6762ff659833122ae513826a700cc3f9ca15dd366a88408a5bf1ad5171",
        "WHATWG BSD-3-Clause",
    ),
    (
        "LICENSES/JSON-Schema-BSD-3-Clause.txt",
        "d57ac1ad2022def8ddbf253b57452abf7a713465e494443cf52cc1bbd721b323",
        "JSON Schema BSD-3-Clause",
    ),
    (
        "LICENSES/JSON-Schema-Test-Suite-MIT.txt",
        "837402bd25fad9b704265801ca3f92566a98157c1f9a7acd6f446299ba1c305a",
        "JSON Schema Test Suite MIT",
    ),
    (
        "LICENSES/Go-BSD-3-Clause.txt",
        "2d36597f7117c38b006835ae7f537487207d8ec407aa9d9980794b2030cbc067",
        "Go BSD-3-Clause",
    ),
    (
        "LICENSES/fdlibm-Sun.txt",
        "1fad26590385d93b00c0d91989ee71cd1c91c74a126485f1b4f0bb44f7a32354",
        "Sun fdlibm",
    ),
    (
        "LICENSES/Cephes-Moshier.txt",
        "9f7f8dba0edbdc891e676f3c4239bfd485bb71e8bb767f103a3244f853df1b03",
        "Cephes (Stephen L. Moshier)",
    ),
    (
        "LICENSES/MoonBit-Core-NOTICE.txt",
        "a20a618afc132a32e340f567fc2fb4296cfbefda7284422b6085afcd394e478d",
        "MoonBit Core NOTICE",
    ),
    (
        "LICENSES/simdutf-MIT.txt",
        "44a9892b5b9f809e728fe81f0e84cfd06de825665ddb39ad3e6c896bdd8bc73d",
        "simdutf MIT",
    ),
    (
        "LICENSES/libbacktrace-BSD-3-Clause.txt",
        "3e75e0537d0fe8c4e484c3914905d141ecd4dba5dbc449fd707d4425e1f83eaf",
        "libbacktrace BSD-3-Clause",
    ),
    (
        "LICENSES/mimalloc-MIT.txt",
        "19c99805e7a44a34b297a75d1edea9985e300066dfc024d5c99d4236d4573b5d",
        "mimalloc MIT",
    ),
    (
        "LICENSES/Google-UUID-BSD-3-Clause.txt",
        "0a8d61ed3cbfd5312326e8126c31ce9c627a283adc99131b56896d29ada04b2d",
        "Google UUID BSD-3-Clause",
    ),
)

# Exact pinned provenance for all 10 official JSON Schema meta-schemas embedded in
# codec/json_schema_metaschema.mbt: (const_name, commit_sha, upstream_rel_path, sha256_with_lf).
METASCHEMA_PROVENANCE: tuple[tuple[str, str, str, str], ...] = (
    (
        "DRAFT07_METASCHEMA_JSON",
        "567f768506aaa33a38e552c85bf0586029ef1b32",
        "schema.json",
        "692e1d165e47afcb5f11b2ce1c639635ffa834035d6ecb6bcf3087481dae8404",
    ),
    (
        "DRAFT2020_12_METASCHEMA_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "schema.json",
        "41da76f5afb7ce062d248f762463a92f7ca47e4e0f905b224ba6afeef91ded0f",
    ),
    (
        "DRAFT2020_12_META_CORE_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/core.json",
        "21f79d143fab1f180245c331e5657057045b36794d41fe151e6e4fed65035299",
    ),
    (
        "DRAFT2020_12_META_APPLICATOR_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/applicator.json",
        "bf273b26f9f735b93ece78f2b61b36676e1d122ce78ab37ad5a2e45dfa1ca2b1",
    ),
    (
        "DRAFT2020_12_META_UNEVALUATED_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/unevaluated.json",
        "fc99f32188da41689a9382af174dd42e8b255e4374965c157b8286556b4ab2bc",
    ),
    (
        "DRAFT2020_12_META_VALIDATION_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/validation.json",
        "e921c5b79264d3689af01c1af1ffdf692e09f1c45df90a0f08eb7288c9acdeab",
    ),
    (
        "DRAFT2020_12_META_METADATA_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/meta-data.json",
        "c664d438a84d58889c8edecd248ce2f945a4bc0e3b087323b11303dc136abfbe",
    ),
    (
        "DRAFT2020_12_META_FORMAT_ANNOTATION_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/format-annotation.json",
        "5c79404f831dd905c0f40fefac7c6f3e51bf3729b4a876a5c2020178d97f3bcc",
    ),
    (
        "DRAFT2020_12_META_FORMAT_ASSERTION_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/format-assertion.json",
        "6a5a8e13c605e3eff51f9bf8da18078880d81ff1634e391760ccc2e16ee2146f",
    ),
    (
        "DRAFT2020_12_META_CONTENT_JSON",
        "601a66c8b0f25246bf0e1fb488c5b5f030a79b72",
        "meta/content.json",
        "a10456605b2b5bb12a1b4dcfc0300f02f54d3e8bb3646bed7724583866627682",
    ),
)

REQUIRED_LICENSE_SHA256: dict[str, str] = {
    rel: sha for rel, sha, _ in REQUIRED_LICENSE_FILES
}

REQUIRED_LICENSE_PATHS: tuple[str, ...] = tuple(
    rel for rel, _, _ in REQUIRED_LICENSE_FILES
)

LEGAL_BUNDLE_ASSETS: tuple[str, ...] = ("LICENSE", "NOTICE", *REQUIRED_LICENSE_PATHS)

REQUIRED_README_LICENSE_URLS: tuple[str, ...] = (
    "https://github.com/BigSaltyMan/cuesmith/blob/master/LICENSE",
    "https://github.com/BigSaltyMan/cuesmith/blob/master/NOTICE",
    *(
        f"https://github.com/BigSaltyMan/cuesmith/blob/master/{rel}"
        for rel in REQUIRED_LICENSE_PATHS
    ),
)

# Exhaustive required attribution markers in NOTICE (every file, symbol,
# pinned upstream SHA, and license path). Deleting any single mapping fails audit.
REQUIRED_NOTICE_MARKERS: tuple[str, ...] = (
    "CueSmith (BigSaltyMan/cuesmith)",
    "Apache License, Version 2.0",
    # 1. Unicode UCD 16.0.0
    "eval/regex_unicode.mbt",
    "builtins/strings.mbt",
    "str_lower_ranges",
    "str_upper_ranges",
    "builtins/strconv.mbt",
    "scv_cat_c_ranges",
    "codec/json_schema_idna_tables.mbt",
    "https://www.unicode.org/Public/16.0.0/ucd/CaseFolding.txt",
    "6f1f9c588eb4a5c718d9e8f93b782685e5c7fec872cf05e8e6878053599e09bb",
    "https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt",
    "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f",
    "https://www.unicode.org/Public/16.0.0/ucd/Scripts.txt",
    "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039",
    "6db2ef4ed35f3b3de74ebc2e00404a9607f76d499f576b8d4043cf14f1ed175c",
    "757d4785772d5e8050131e6e72bf4f275a1a6539aa3b25a34be40f08b90f9430",
    # 2. WHATWG
    "builtins/html_entities.mbt",
    "builtins/html.mbt",
    "html_win1252_table",
    "#numeric-character-reference-end-state",
    "Copyright \u00a9 WHATWG (Apple, Google, Mozilla, Microsoft).",
    # 3. JSON Schema Official Meta-Schemas (all 10 exact symbol+path+SHA+digest mappings)
    "codec/json_schema_metaschema.mbt",
    *(
        f"`{const}`: `{rel}` @ `{sha}`\n    (SHA-256: {digest})"
        for const, sha, rel, digest in METASCHEMA_PROVENANCE
    ),
    "Copyright (c) 2022 JSON Schema Specification Authors",
    # 4. JSON Schema Test Suite (168 format vectors + vocabulary fixtures)
    "codec/json_schema_wbtest.mbt",
    "codec/json_schema_test.mbt",
    "55719286",
    "tests/draft2020-12/optional/format/hostname.json",
    "tests/draft2020-12/optional/format/idn-hostname.json",
    "tests/draft2020-12/optional/format/idn-email.json",
    "tests/draft2020-12/vocabulary.json",
    "remotes/draft2020-12/metaschema-no-validation.json",
    "remotes/draft2020-12/metaschema-optional-vocabulary.json",
    "tests/draft2020-12/ref.json",
    "tests/draft2020-12/unevaluatedItems.json",
    "Copyright (c) 2012 Julian Berman",
    # 5-7. Go stdlib, Sun fdlibm, Cephes
    "html_unescape_entity",
    "src/html/escape.go",
    "builtins/net_time_regexp.mbt",
    "net_split_host_port",
    "src/net/ipsock.go",
    "net_should_escape_url",
    "src/net/url/url.go",
    "builtins/math_struct.mbt",
    "mth_jacobi",
    "src/math/big/int.go",
    "mth_frexp",
    "src/math/frexp.go",
    "mth_ilogb_int",
    "src/math/logb.go",
    "mth_mod",
    "src/math/mod.go",
    "mth_remainder",
    "src/math/remainder.go",
    "e_remainder.c",
    "mth_erf",
    "mth_erfc",
    "src/math/erf.go",
    "mth_gamma_stirling",
    "mth_gamma_pos",
    "src/math/gamma.go",
    "Copyright 2009 The Go Authors.",
    "Copyright (C) 1993 by Sun Microsystems, Inc.",
    "Copyright 1984, 1987, 1989, 1992, 2000 by Stephen L. Moshier",
    # 8. MoonBit Core & Ryu
    "moonbitlang/core",
    "double_ryu_nonjs.mbt",
    "Copyright 2018 Ulf Adams",
    "https://github.com/ulfjack/ryu",
    "https://github.com/dtolnay/ryu",
    # 9. Native runtime components
    "Copyright 2021 The simdutf authors",
    "Copyright (C) 2012-2024 Free Software Foundation, Inc.",
    "libbacktrace",
    "Copyright (c) 2018-2021 Microsoft Corporation, Daan Leijen",
    "mimalloc",
    # 10. Google UUID v1.6.0
    "builtins/uuid.mbt",
    "uuid_parse_bytes",
    "https://github.com/google/uuid/blob/v1.6.0/uuid.go",
    "Copyright (c) 2009,2014 Google Inc. All rights reserved.",
    # License file cross-references
    *REQUIRED_LICENSE_PATHS,
)

# Source files carrying third-party data/code that MUST carry attribution notices.
# Tuple fields:
#   (rel_path, header_only, required_markers, verbatim_license_rel_or_None, forbidden_markers)
REQUIRED_SOURCE_ATTRIBUTIONS: tuple[
    tuple[str, bool, tuple[str, ...], str | None, tuple[str, ...]], ...
] = (
    (
        "eval/regex_unicode.mbt",
        True,
        ("16.0.0", "Unicode-3.0"),
        "LICENSES/Unicode-3.0.txt",
        (),
    ),
    (
        "codec/json_schema_idna_tables.mbt",
        True,
        ("16.0.0", "Unicode-3.0"),
        "LICENSES/Unicode-3.0.txt",
        (),
    ),
    (
        "builtins/html_entities.mbt",
        True,
        ("WHATWG", "BSD-3-Clause"),
        "LICENSES/WHATWG-BSD-3-Clause.txt",
        (),
    ),
    (
        "codec/json_schema_metaschema.mbt",
        True,
        (
            "JSON Schema Specification Authors",
            "BSD-3-Clause",
            *(
                f"- {const}: {rel} @ {sha} (sha256={digest})"
                for const, sha, rel, digest in METASCHEMA_PROVENANCE
            ),
        ),
        "LICENSES/JSON-Schema-BSD-3-Clause.txt",
        (),
    ),
    (
        "builtins/html.mbt",
        False,
        (
            "html_win1252_table",
            "#numeric-character-reference-end-state",
            "LICENSES/WHATWG-BSD-3-Clause.txt",
            "html_unescape_entity",
            "src/html/escape.go",
            "LICENSES/Go-BSD-3-Clause.txt",
        ),
        None,
        (),
    ),
    (
        "builtins/strings.mbt",
        False,
        (
            "str_lower_ranges",
            "str_upper_ranges",
            "Unicode-3.0",
            "LICENSES/Unicode-3.0.txt",
        ),
        None,
        (),
    ),
    (
        "builtins/strconv.mbt",
        False,
        (
            "scv_cat_c_ranges",
            "Unicode-3.0",
            "LICENSES/Unicode-3.0.txt",
        ),
        None,
        (),
    ),
    (
        "builtins/net_time_regexp.mbt",
        False,
        (
            "net_split_host_port",
            "src/net/ipsock.go",
            "net_should_escape_url",
            "src/net/url/url.go",
            "LICENSES/Go-BSD-3-Clause.txt",
        ),
        None,
        (),
    ),
    (
        "builtins/uuid.mbt",
        False,
        (
            "uuid_parse_bytes",
            "github.com/google/uuid",
            "v1.6.0",
            "Copyright (c) 2009,2014 Google Inc.",
            "LICENSES/Google-UUID-BSD-3-Clause.txt",
        ),
        None,
        (),
    ),
    (
        "builtins/math_struct.mbt",
        False,
        (
            "mth_jacobi",
            "src/math/big/int.go",
            "mth_frexp",
            "src/math/frexp.go",
            "mth_ilogb_int",
            "src/math/logb.go",
            "mth_mod",
            "src/math/mod.go",
            "mth_remainder",
            "src/math/remainder.go",
            "e_remainder.c",
            "src/math/erf.go",
            "Copyright (C) 1993 by Sun Microsystems, Inc.",
            "LICENSES/fdlibm-Sun.txt",
            "src/math/gamma.go",
            "Stephen L. Moshier",
            "LICENSES/Cephes-Moshier.txt",
            "LICENSES/Go-BSD-3-Clause.txt",
        ),
        None,
        ("mth_giles_erfinv_init",),
    ),
    (
        "codec/json_schema_wbtest.mbt",
        False,
        (
            "55719286",
            "Copyright (c) 2012 Julian Berman",
            "LICENSES/JSON-Schema-Test-Suite-MIT.txt",
            "tests/draft2020-12/optional/format/hostname.json",
            "tests/draft2020-12/optional/format/idn-hostname.json",
            "tests/draft2020-12/optional/format/idn-email.json",
        ),
        None,
        (),
    ),
    (
        "codec/json_schema_test.mbt",
        False,
        (
            "55719286",
            "Copyright (c) 2012 Julian Berman",
            "LICENSES/JSON-Schema-Test-Suite-MIT.txt",
            "tests/draft2020-12/vocabulary.json",
            "remotes/draft2020-12/metaschema-no-validation.json",
            "remotes/draft2020-12/metaschema-optional-vocabulary.json",
            "tests/draft2020-12/ref.json",
            "tests/draft2020-12/unevaluatedItems.json",
        ),
        None,
        (),
    ),
)

_LICENSE_CACHE: dict[tuple[Path, str], bytes] = {}


def default_repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def load_validated_license_bytes(rel_path: str, root: Path | None = None) -> bytes:
    """Load and validate an LF-only verbatim license file from the repository."""
    base = (root or default_repo_root()).resolve()
    key = (base, rel_path)
    if key in _LICENSE_CACHE:
        return _LICENSE_CACHE[key]
    fpath = base / rel_path
    raw = fpath.read_bytes()
    if b"\r" in raw:
        raise ValueError(f"{fpath} must use LF-only line endings")
    expected = (
        APACHE_LICENSE_SHA256
        if rel_path == "LICENSE"
        else REQUIRED_LICENSE_SHA256[rel_path]
    )
    actual = hashlib.sha256(raw).hexdigest()
    if actual != expected:
        raise ValueError(f"{fpath} SHA-256 mismatch: expected {expected}, got {actual}")
    _LICENSE_CACHE[key] = raw
    return raw


def load_validated_license_text(rel_path: str, root: Path | None = None) -> str:
    return load_validated_license_bytes(rel_path, root=root).decode("utf-8").rstrip("\n")


def verify_notice_bytes(
    notice_bytes: bytes,
    *,
    label: str,
    repo_root: Path | None = None,
    expected_notice_bytes: bytes | None = None,
) -> list[str]:
    """Return a list of error strings (empty if valid) for a NOTICE payload."""
    errors: list[str] = []
    if b"\r" in notice_bytes:
        errors.append(f"{label}: NOTICE must use LF-only line endings")
        return errors
    try:
        notice_text = notice_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        errors.append(f"{label}: NOTICE is not valid UTF-8: {exc}")
        return errors

    for rel_lic, _, lic_label in REQUIRED_LICENSE_FILES:
        verbatim = load_validated_license_text(rel_lic, root=repo_root)
        if verbatim not in notice_text:
            errors.append(
                f"{label}: NOTICE missing full verbatim {lic_label} text ({rel_lic})"
            )

    for marker in REQUIRED_NOTICE_MARKERS:
        if marker not in notice_text:
            errors.append(f"{label}: NOTICE missing required attribution {marker!r}")

    if expected_notice_bytes is not None and notice_bytes != expected_notice_bytes:
        errors.append(f"{label}: NOTICE does not match repository NOTICE byte-for-byte")
    return errors


def verify_metaschema_embedded_hashes(src_text: str, *, label: str) -> list[str]:
    """Extract all 10 `#|` embedded JSON constants from codec/json_schema_metaschema.mbt
    and verify each body's SHA-256 against its pinned upstream snapshot."""
    errors: list[str] = []
    lines = src_text.replace("\r\n", "\n").splitlines()
    extracted: dict[str, str] = {}
    i = 0
    n = len(lines)
    while i < n:
        ln = lines[i].strip()
        if ln.startswith("const ") and " : String =" in ln:
            const_name = ln.split()[1]
            i += 1
            body_lines: list[str] = []
            while i < n and lines[i].lstrip().startswith("#|"):
                raw_ln = lines[i].lstrip()
                body_lines.append(raw_ln[2:])
                i += 1
            extracted[const_name] = "\n".join(body_lines) + "\n"
            continue
        i += 1

    for const_name, commit_sha, rel_path, expected_sha in METASCHEMA_PROVENANCE:
        if const_name not in extracted:
            errors.append(
                f"{label}: codec/json_schema_metaschema.mbt missing embedded constant {const_name}"
            )
            continue
        actual_sha = hashlib.sha256(extracted[const_name].encode("utf-8")).hexdigest()
        if actual_sha != expected_sha:
            errors.append(
                f"{label}: codec/json_schema_metaschema.mbt {const_name} ({rel_path} @ {commit_sha}) "
                f"content SHA-256 mismatch: expected {expected_sha}, got {actual_sha}"
            )
    return errors
