#!/usr/bin/env python3
"""Shared third-party license, NOTICE, pinned-toolchain, and attribution manifest.

Imported by `build_cli.py`, `build_studio.py`, `test_studio.py`,
`package_release.py`, and `release_audit.py` so every distribution path enforces
the exact same license inventory, section-scoped NOTICE mappings, pinned
toolchain metadata, and source-file attributions.
"""

from __future__ import annotations

import hashlib
import re
from pathlib import Path

APACHE_LICENSE_SHA256 = (
    "560bf421eb92972125b70ae32f55774c583d656d699c1286c94723b8426983a0"
)

# Pinned MoonBit toolchain used for reproducible release CLI and Web IDE builds.
PINNED_MOONBIT_VERSION = "1.0.0-rc1+3c0520448"
PINNED_MOONBIT_ARCHIVE_SHA256: dict[str, str] = {
    "linux-x86_64": "113527a9037fe12e463e6ac1e7698116bf703730243096328e4ac7e2774307c0",
    "linux-aarch64": "258cbac118ab59c45fc3b419b6984d2b25cdeab43dd821f3d4cb1d2f671c16d2",
    "darwin-aarch64": "c0d96efba88ba40f59c0e08fb97dd4a8a44e09c17591536817aea4873351394a",
    "windows-x86_64": "6f2d0b32a2327decbcee14b39bd037c831ab055b6faf5bb9d1afe5db28fda0ab",
    "core": "a3f7d82f1195e28ad9aad7b9b8b4cbca490cbf8146b306a376ea3beba4173751",
}

# Exhaustive, exact inventory of LF-only third-party license/notice files in LICENSES/.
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
        "Sun fdlibm (1993)",
    ),
    (
        "LICENSES/fdlibm-Sun-2004.txt",
        "e288ea1b559cffc33e788a2c8d7eddb78df101c298f06986986865d2090046cc",
        "Sun fdlibm (2004)",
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


def default_repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def read_release_version(root: Path | None = None) -> str:
    base = (root or default_repo_root()).resolve()
    text = (base / "moon.mod").read_text(encoding="utf-8")
    m = re.search(r'^\s*version\s*=\s*"([^"]+)"', text, re.MULTILINE)
    if not m:
        raise ValueError(f"could not parse version from {base / 'moon.mod'}")
    return m.group(1)


def required_readme_license_urls(version: str | None = None) -> tuple[str, ...]:
    ver = version or read_release_version()
    tag = f"v{ver}"
    return (
        f"https://github.com/BigSaltyMan/cuesmith/blob/{tag}/LICENSE",
        f"https://github.com/BigSaltyMan/cuesmith/blob/{tag}/NOTICE",
        *(
            f"https://github.com/BigSaltyMan/cuesmith/blob/{tag}/{rel}"
            for rel in REQUIRED_LICENSE_PATHS
        ),
    )


REQUIRED_README_LICENSE_URLS: tuple[str, ...] = required_readme_license_urls()

# Structured, section-scoped NOTICE verification rules.
# Format: (section_id, human_title, required_markers, required_license_files)
# Section "0" is the preamble before Section 1; Sections "1".."11" are numbered
# headings delimited by `====...====\nN. <title>\n====...====`.
REQUIRED_NOTICE_SECTIONS: tuple[
    tuple[str, str, tuple[str, ...], tuple[str, ...]], ...
] = (
    (
        "0",
        "Preamble",
        ("CueSmith (BigSaltyMan/cuesmith)", "Apache License, Version 2.0"),
        (),
    ),
    (
        "1",
        "Unicode Character Database (UCD) 16.0.0",
        (
            "eval/regex_unicode.mbt",
            "builtins/strings.mbt",
            "str_lower_ranges",
            "str_upper_ranges",
            "str_char_to_title",
            "str_is_space",
            "builtins/strconv.mbt",
            "scv_cat_c_ranges",
            "scv_is_non_ascii_zs",
            "codec/json_schema_idna_tables.mbt",
            "https://www.unicode.org/Public/16.0.0/ucd/CaseFolding.txt",
            "6f1f9c588eb4a5c718d9e8f93b782685e5c7fec872cf05e8e6878053599e09bb",
            "https://www.unicode.org/Public/16.0.0/ucd/UnicodeData.txt",
            "ff58e5823bd095166564a006e47d111130813dcf8bf234ef79fa51a870edb48f",
            "https://www.unicode.org/Public/16.0.0/ucd/Scripts.txt",
            "9e88f0a677df47311106340be8ede2ecdacd9c1c931831218d2be6d5508e0039",
            "https://www.unicode.org/Public/16.0.0/ucd/PropList.txt\n"
            "  SHA-256: 53d614508e2a0b2305a8aa21cd60d993de9326cdf65993660dfcce4503548583",
            "https://www.unicode.org/Public/idna/16.0.0/IdnaMappingTable.txt\n"
            "  SHA-256: 6db2ef4ed35f3b3de74ebc2e00404a9607f76d499f576b8d4043cf14f1ed175c",
            "https://www.unicode.org/Public/16.0.0/ucd/CompositionExclusions.txt\n"
            "  SHA-256: 89e83cf9cc8bef6c1f8bf77e42cf6f0341dfa42e66261f4dbe9b492e7a23c8ee",
            "https://www.unicode.org/Public/16.0.0/ucd/extracted/DerivedJoiningType.txt\n"
            "  SHA-256: 6bd08b97da66b70ccfdab105a352de2984e02625239ec5695422c99b33d854f0",
            "https://www.unicode.org/Public/16.0.0/ucd/extracted/DerivedBidiClass.txt\n"
            "  SHA-256: 71ed943a49c58568d8d92e80ecc2ba2f06e62aee9c8ebb0e6e8bd2c3ed8b180e",
            "LICENSES/Unicode-3.0.txt",
        ),
        ("LICENSES/Unicode-3.0.txt",),
    ),
    (
        "2",
        "WHATWG HTML Living Standard",
        (
            "builtins/html_entities.mbt",
            "builtins/html.mbt",
            "html_win1252_table",
            "#numeric-character-reference-end-state",
            "Copyright \u00a9 WHATWG (Apple, Google, Mozilla, Microsoft).",
            "LICENSES/WHATWG-BSD-3-Clause.txt",
        ),
        ("LICENSES/WHATWG-BSD-3-Clause.txt",),
    ),
    (
        "3",
        "JSON Schema Official Meta-Schemas",
        (
            "codec/json_schema_metaschema.mbt",
            *(
                f"`{const}`: `{rel}` @ `{sha}`\n    (SHA-256: {digest})"
                for const, sha, rel, digest in METASCHEMA_PROVENANCE
            ),
            "Copyright (c) 2022 JSON Schema Specification Authors",
            "LICENSES/JSON-Schema-BSD-3-Clause.txt",
        ),
        ("LICENSES/JSON-Schema-BSD-3-Clause.txt",),
    ),
    (
        "4",
        "JSON Schema Test Suite Vectors & Fixtures",
        (
            "codec/json_schema_wbtest.mbt",
            "codec/json_schema_test.mbt",
            "cli/cli_test.mbt",
            "scripts/test_cli_native.py",
            "55719286",
            "tests/draft2020-12/optional/format/hostname.json",
            "tests/draft2020-12/optional/format/idn-hostname.json",
            "tests/draft2020-12/optional/format/idn-email.json",
            "tests/draft2020-12/vocabulary.json",
            "remotes/draft2020-12/metaschema-no-validation.json",
            "remotes/draft2020-12/metaschema-optional-vocabulary.json",
            "tests/draft2020-12/ref.json",
            "tests/draft2020-12/unevaluatedItems.json",
            "remotes/draft7/subSchemas.json",
            "remotes/draft2020-12/tree.json",
            "tests/draft2020-12/dynamicRef.json",
            "remotes/draft2020-12/extendible-dynamic-ref.json",
            "remotes/draft2020-12/detached-dynamicref.json",
            "tests/draft2020-12/refRemote.json",
            "remotes/draft2020-12/different-id-ref-string.json",
            "remotes/draft2020-12/nested/foo-ref-string.json",
            "remotes/draft2020-12/nested-absolute-ref-to-string.json",
            "remotes/draft2020-12/urn-ref-string.json",
            "remotes/draft2020-12/nested/string.json",
            "Copyright (c) 2012 Julian Berman",
            "LICENSES/JSON-Schema-Test-Suite-MIT.txt",
        ),
        ("LICENSES/JSON-Schema-Test-Suite-MIT.txt",),
    ),
    (
        "5",
        "Go Standard Library Derived Implementations",
        (
            "builtins/html.mbt",
            "html_unescape_entity",
            "src/html/escape.go",
            "builtins/net_time_regexp.mbt",
            "net_split_host_port",
            "src/net/ipsock.go",
            "net_should_escape_url",
            "net_url_unescape_bytes",
            "net_check_url_escapes",
            "net_validate_url",
            "src/net/url/url.go",
            "tm_fmt_frac",
            "tm_format_duration",
            "src/time/time.go",
            "builtins/math_struct.mbt",
            "mth_ln",
            "src/math/log.go",
            "mth_exp",
            "src/math/exp.go",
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
            "mth_erf",
            "mth_erfc",
            "src/math/erf.go",
            "mth_gamma_stirling",
            "mth_gamma_pos",
            "src/math/gamma.go",
            "bigint_js.mbt",
            "Copyright (c) 2009 The Go Authors. All rights reserved.",
            "Copyright 2009 The Go Authors. All rights reserved.",
            "Copyright 2009-2010 The Go Authors. All rights reserved.",
            "Copyright 2010 The Go Authors. All rights reserved.",
            "LICENSES/Go-BSD-3-Clause.txt",
        ),
        ("LICENSES/Go-BSD-3-Clause.txt",),
    ),
    (
        "6",
        "Sun Microsystems fdlibm Notices",
        (
            "builtins/math_struct.mbt",
            "mth_ln",
            "e_log.c",
            "mth_exp",
            "e_exp.c",
            "s_erf.c",
            "e_remainder.c",
            "Copyright (C) 1993 by Sun Microsystems, Inc.",
            "Copyright (C) 2004 by Sun Microsystems, Inc.",
            "LICENSES/fdlibm-Sun.txt",
            "LICENSES/fdlibm-Sun-2004.txt",
        ),
        ("LICENSES/fdlibm-Sun.txt", "LICENSES/fdlibm-Sun-2004.txt"),
    ),
    (
        "7",
        "Cephes Math Library Release 2.8",
        (
            "builtins/math_struct.mbt",
            "mth_gamma_stirling",
            "mth_gamma_pos",
            "mth_gamma",
            "gamma.c",
            "Copyright 1984, 1987, 1989, 1992, 2000 by Stephen L. Moshier",
            "LICENSES/Cephes-Moshier.txt",
        ),
        ("LICENSES/Cephes-Moshier.txt",),
    ),
    (
        "8",
        "MoonBit Standard Library & Ryu",
        (
            "moonbitlang/core",
            PINNED_MOONBIT_VERSION,
            "bigint/arith_wide.mbt",
            "bigint/bigint_wide.mbt",
            "bigint/bigint_default.mbt",
            "bigint_js.mbt",
            "double_ryu_nonjs.mbt",
            "builtin/double_ryu_js.mbt",
            "Copyright 2018 Ulf Adams",
            "https://github.com/ulfjack/ryu",
            "https://github.com/dtolnay/ryu",
            "LICENSES/MoonBit-Core-NOTICE.txt",
        ),
        ("LICENSES/MoonBit-Core-NOTICE.txt",),
    ),
    (
        "9",
        "MoonBit Native Runtime & Platform Runtime Components",
        (
            PINNED_MOONBIT_VERSION,
            "Copyright 2021 The simdutf authors",
            "LICENSES/simdutf-MIT.txt",
            "Copyright (C) 2012-2024 Free Software Foundation, Inc.",
            "libbacktrace",
            "LICENSES/libbacktrace-BSD-3-Clause.txt",
            "Copyright (c) 2018-2021 Microsoft Corporation, Daan Leijen",
            "mimalloc",
            "LICENSES/mimalloc-MIT.txt",
            "libcmt.lib",
            "libvcruntime.lib",
            "libucrt.lib",
            "Microsoft Software License Terms",
            "KERNEL32.dll",
            "ADVAPI32.dll",
            "SHELL32.dll",
            "bcrypt.dll",
            '/DEFAULTLIB:"LIBCMT"',
            "Microsoft Visual C++",
            "dbghelp.dll",
            "TinyCC",
        ),
        (
            "LICENSES/simdutf-MIT.txt",
            "LICENSES/libbacktrace-BSD-3-Clause.txt",
            "LICENSES/mimalloc-MIT.txt",
        ),
    ),
    (
        "10",
        "Google UUID",
        (
            "builtins/uuid.mbt",
            "uuid_parse_bytes",
            "https://github.com/google/uuid/blob/v1.6.0/uuid.go",
            "Copyright (c) 2009,2014 Google Inc. All rights reserved.",
            "LICENSES/Google-UUID-BSD-3-Clause.txt",
        ),
        ("LICENSES/Google-UUID-BSD-3-Clause.txt",),
    ),
    (
        "11",
        "Public-Domain & Open-Standard Algorithm Provenance Notes",
        (
            "tm_days_from_civil",
            "tm_civil_from_days",
            "howardhinnant.github.io",
            "codec/json_schema_idna.mbt",
            "RFC 3492",
        ),
        (),
    ),
)

# Flattened markers retained for backwards-compatible imports.
REQUIRED_NOTICE_MARKERS: tuple[str, ...] = tuple(
    marker
    for _, _, markers, _ in REQUIRED_NOTICE_SECTIONS
    for marker in markers
)

# Source files carrying third-party data/code/fixtures that MUST carry attribution notices.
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
            "str_is_space",
            "PropList.txt",
            "str_lower_ranges",
            "str_upper_ranges",
            "str_char_to_title",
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
            "scv_is_non_ascii_zs",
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
            "net_url_unescape_bytes",
            "net_check_url_escapes",
            "net_validate_url",
            "src/net/url/url.go",
            "tm_fmt_frac",
            "tm_format_duration",
            "src/time/time.go",
            "tm_days_from_civil",
            "tm_civil_from_days",
            "howardhinnant.github.io",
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
            "mth_ln",
            "src/math/log.go",
            "e_log.c",
            "mth_exp",
            "src/math/exp.go",
            "e_exp.c",
            "Copyright (C) 2004 by Sun Microsystems, Inc.",
            "LICENSES/fdlibm-Sun-2004.txt",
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
        "codec/json_schema_idna.mbt",
        False,
        (
            "RFC 3492 Section 6",
            "punycode_adapt",
            "punycode_decode",
            "punycode_encode",
        ),
        None,
        (),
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
            "tests/draft2020-12/ref.json",
            "remotes/draft2020-12/metaschema-no-validation.json",
            "remotes/draft2020-12/metaschema-optional-vocabulary.json",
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
            "remotes/draft7/subSchemas.json",
            "remotes/draft2020-12/tree.json",
            "tests/draft2020-12/dynamicRef.json",
            "remotes/draft2020-12/extendible-dynamic-ref.json",
            "remotes/draft2020-12/detached-dynamicref.json",
            "tests/draft2020-12/refRemote.json",
            "remotes/draft2020-12/different-id-ref-string.json",
            "remotes/draft2020-12/nested/foo-ref-string.json",
            "remotes/draft2020-12/nested-absolute-ref-to-string.json",
            "remotes/draft2020-12/urn-ref-string.json",
            "remotes/draft2020-12/nested/string.json",
        ),
        None,
        (),
    ),
    (
        "cli/cli_test.mbt",
        False,
        (
            "55719286",
            "Copyright (c) 2012 Julian Berman",
            "LICENSES/JSON-Schema-Test-Suite-MIT.txt",
            "remotes/draft2020-12/tree.json",
            "tests/draft2020-12/dynamicRef.json",
            "remotes/draft2020-12/metaschema-no-validation.json",
            "tests/draft2020-12/vocabulary.json",
        ),
        None,
        (),
    ),
    (
        "scripts/test_cli_native.py",
        False,
        (
            "55719286",
            "Copyright (c) 2012 Julian Berman",
            "LICENSES/JSON-Schema-Test-Suite-MIT.txt",
            "remotes/draft2020-12/metaschema-no-validation.json",
            "remotes/draft2020-12/metaschema-optional-vocabulary.json",
            "tests/draft2020-12/vocabulary.json",
        ),
        None,
        (),
    ),
)

_LICENSE_CACHE: dict[tuple[Path, str], bytes] = {}
_NOTICE_SECTION_RE = re.compile(
    r"^={40,}\n(\d+)\. [^\n]+\n={40,}$",
    re.MULTILINE,
)


def parse_notice_sections(notice_text: str) -> dict[str, str]:
    """Split NOTICE into preamble ('0') and numbered sections ('1', '2', ...)."""
    matches = list(_NOTICE_SECTION_RE.finditer(notice_text))
    sections: dict[str, str] = {}
    if not matches:
        sections["0"] = notice_text
        return sections
    sections["0"] = notice_text[: matches[0].start()]
    for idx, m in enumerate(matches):
        sec_id = m.group(1)
        start = m.start()
        end = matches[idx + 1].start() if idx + 1 < len(matches) else len(notice_text)
        sections[sec_id] = notice_text[start:end]
    return sections


def load_validated_license_bytes(rel_path: str, root: Path | None = None) -> bytes:
    """Load and validate an LF-only verbatim license/notice file from the repository."""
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
    """Return a list of error strings (empty if valid) for a NOTICE payload.

    Enforces section-scoped attribution: every source file, symbol, upstream
    path, and verbatim license text MUST appear inside its designated numbered
    NOTICE section (not merely anywhere in the document).
    """
    errors: list[str] = []
    if b"\r" in notice_bytes:
        errors.append(f"{label}: NOTICE must use LF-only line endings")
        return errors
    try:
        notice_text = notice_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        errors.append(f"{label}: NOTICE is not valid UTF-8: {exc}")
        return errors

    actual_ids = [
        match.group(1)
        for match in _NOTICE_SECTION_RE.finditer(notice_text)
    ]
    expected_ids = [
        section_id
        for section_id, _, _, _ in REQUIRED_NOTICE_SECTIONS
        if section_id != "0"
    ]
    if actual_ids != expected_ids:
        errors.append(
            f"{label}: NOTICE section numbering/order mismatch: "
            f"expected {expected_ids!r}, got {actual_ids!r}"
        )

    sections = parse_notice_sections(notice_text)
    for sec_id, sec_title, markers, sec_licenses in REQUIRED_NOTICE_SECTIONS:
        sec_text = sections.get(sec_id)
        if sec_text is None:
            errors.append(
                f"{label}: NOTICE missing required section {sec_id} ({sec_title})"
            )
            continue
        for rel_lic in sec_licenses:
            verbatim = load_validated_license_text(rel_lic, root=repo_root)
            if verbatim not in sec_text:
                errors.append(
                    f"{label}: NOTICE section {sec_id} ({sec_title}) missing full verbatim license text ({rel_lic})"
                )
        for marker in markers:
            if marker not in sec_text:
                errors.append(
                    f"{label}: NOTICE section {sec_id} ({sec_title}) missing required attribution {marker!r}"
                )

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


def validate_pinned_moonc_version(
    versions: list[str],
    *,
    label: str,
) -> None:
    compiler_lines = [
        line.strip()
        for line in versions
        if re.match(r"^moonc(?:\s|$)", line.strip())
    ]

    expected = (
        r"moonc\s+v?"
        + re.escape(PINNED_MOONBIT_VERSION)
        + r"(?:\s+.*)?"
    )

    if (
        len(compiler_lines) != 1
        or re.fullmatch(expected, compiler_lines[0]) is None
    ):
        raise SystemExit(f"{label}: unexpected MoonBit toolchain")


def validate_release_provenance(
    data: object,
    *,
    version: str,
    commit: str,
    target: str,
    label: str,
    allow_dirty: bool = False,
) -> None:
    if not isinstance(data, dict):
        raise SystemExit(f"{label}: expected a JSON object")

    if type(data.get("schema_version")) is not int or data["schema_version"] != 1:
        raise SystemExit(f"{label}: unsupported schema_version")

    if data.get("version") != version:
        raise SystemExit(f"{label}: release version mismatch")

    if not isinstance(commit, str) or re.fullmatch(r"[0-9a-f]{40}", commit) is None:
        raise SystemExit(f"{label}: invalid expected git_commit")

    if data.get("git_commit") != commit:
        raise SystemExit(f"{label}: git_commit mismatch")

    dirty = data.get("git_dirty")
    if type(dirty) is not bool:
        raise SystemExit(f"{label}: missing or invalid git_dirty")
    if dirty and not allow_dirty:
        raise SystemExit(f"{label}: dirty build cannot be distributed")

    if data.get("mode") != "release" or data.get("target") != target:
        raise SystemExit(f"{label}: expected a release build for {target}")

    versions = data.get("moon_version_all")
    if (
        not isinstance(versions, list)
        or not versions
        or not all(isinstance(line, str) and line.strip() for line in versions)
    ):
        raise SystemExit(f"{label}: missing MoonBit version evidence")

    validate_pinned_moonc_version(versions, label=label)

    expected_core = REQUIRED_LICENSE_SHA256["LICENSES/MoonBit-Core-NOTICE.txt"]
    if data.get("moon_core_notice_sha256") != expected_core:
        raise SystemExit(f"{label}: MoonBit Core NOTICE hash mismatch")

    package = "cmd/cuesmith" if target == "native" else "cmd/studio"
    expected_command = ["moon", "build", "--target", target, "--release", package]
    if data.get("build_command") != expected_command:
        raise SystemExit(f"{label}: unexpected build command")
