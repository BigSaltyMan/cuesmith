#!/usr/bin/env python3
"""Executable documentation & Quickstart verification gate for CueSmith.

Verifies:
  1. README.md and README.zh-CN.md MoonBit Library Quickstart functions
     (`demo_vet_and_export` and `demo_format_and_schema`) are extracted verbatim
     (without altering their error branches), compiled against the local source
     tree via an isolated `moon.work` consumer module, executed, and validated
     against complete, ordered output contracts (including strict JSON parsing).
  2. README.md / README.zh-CN.md `moon.pkg` snippet hygiene (no `# moon.pkg`
     comment inside the code fence) and source version parity with `moon.mod`.
  3. `examples/editor-lsp/README.md` advertises all 11 implemented LSP 3.17
     capability groups (no stale `8 core LSP` drift).
  4. `examples/schema-compat-gate/README.md` GitHub Actions workflow pins the
     currently published release version (`PUBLISHED_RELEASE_VERSION`, distinct
     from unreleased source candidate versions), matches `scripts/package_release.py`
     archive naming/layout, installs and strictly SHA-256-verifies `cuesmith`
     before invoking `cuesmith diff-schema`, cleans stale SARIF output, and binds
     `upload-sarif@v4` to `steps.sarif_gate.outputs.generated == 'true'`.
  5. `--self-test` executes behavioral fault-injection tests (including a single
     failing Quickstart sub-step with exit code 0, SHA256SUMS missing/prefix-`.bak`/
     duplicate/mismatch, wrong archive extraction layout, misordered install step,
     missing Quickstart function, and pointing download URLs at unpublished source
     candidate versions).

Zero third-party Python dependencies (Python 3 standard library only).
All checks raise explicit exceptions (never relying on `assert` that `-O` disables).
"""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile
from typing import Any, Optional

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from package_release import (  # noqa: E402
    COMMON_ARCHIVE_DOCS,
    EDITOR_LSP_FILES,
    archive_name_for,
    read_moon_mod_version,
)

# Latest publicly published GitHub Release / Mooncakes baseline whose downloadable
# release tarball + SHA256SUMS are live today. Distinct from `moon.mod`'s local
# source candidate version until the new version is actually tagged and published.
PUBLISHED_RELEASE_VERSION = "0.3.3"

REQUIRED_EDITOR_LSP_CAPABILITIES: tuple[str, ...] = (
    "textDocument/publishDiagnostics",
    "textDocument/hover",
    "textDocument/definition",
    "textDocument/references",
    "textDocument/documentSymbol",
    "workspace/symbol",
    "textDocument/completion",
    "textDocument/formatting",
    "textDocument/codeAction",
    "textDocument/inlayHint",
    "textDocument/prepareRename",
    "textDocument/rename",
    "textDocument/semanticTokens/full",
    "textDocument/semanticTokens/range",
)

FENCE_RE = re.compile(r"```([A-Za-z0-9_-]*)[ \t]*\r?\n(.*?)```", re.DOTALL)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _require(cond: bool, msg: str) -> None:
    if not cond:
        raise RuntimeError(msg)


def extract_fenced_blocks(md_text: str, lang: str) -> list[str]:
    out: list[str] = []
    target = lang.lower()
    for m in FENCE_RE.finditer(md_text):
        if m.group(1).strip().lower() == target:
            out.append(m.group(2))
    return out


def extract_quickstart_functions(md_text: str, label: str) -> tuple[str, str]:
    blocks = extract_fenced_blocks(md_text, "moonbit")
    vet_block: Optional[str] = None
    fmt_block: Optional[str] = None
    for b in blocks:
        if "fn demo_vet_and_export()" in b:
            _require(vet_block is None, f"{label}: duplicate demo_vet_and_export() block")
            vet_block = b.strip()
        if "fn demo_format_and_schema()" in b:
            _require(fmt_block is None, f"{label}: duplicate demo_format_and_schema() block")
            fmt_block = b.strip()
    _require(vet_block is not None, f"{label}: missing MoonBit Quickstart function demo_vet_and_export()")
    _require(fmt_block is not None, f"{label}: missing MoonBit Quickstart function demo_format_and_schema()")
    assert vet_block is not None and fmt_block is not None
    return vet_block, fmt_block


def validate_readme_moon_pkg_hygiene(md_text: str, label: str) -> None:
    for m in FENCE_RE.finditer(md_text):
        body = m.group(2)
        if '"BigSaltyMan/cuesmith"' in body and "import {" in body:
            for line in body.splitlines():
                if line.strip().startswith("#"):
                    raise RuntimeError(
                        f"{label}: moon.pkg import snippet contains invalid '#' comment line inside code fence: {line!r}"
                    )


def validate_editor_lsp_readme(md_text: str, label: str = "examples/editor-lsp/README.md") -> None:
    _require(
        "8 core LSP" not in md_text and "the 8 core" not in md_text,
        f"{label}: contains stale '8 core LSP' capability count",
    )
    _require(
        "11" in md_text,
        f"{label}: missing expected '11' LSP capability count",
    )
    for cap in REQUIRED_EDITOR_LSP_CAPABILITIES:
        _require(cap in md_text, f"{label}: missing documented LSP capability {cap!r}")


def _extract_markdown_section(md_text: str, start_heading: str, end_heading: str, label: str) -> str:
    start = md_text.find(start_heading)
    _require(start >= 0, f"{label}: missing section heading {start_heading!r}")
    end = md_text.find(end_heading, start + len(start_heading))
    _require(end > start, f"{label}: missing closing section heading {end_heading!r}")
    return md_text[start:end]


def validate_cli_install_doc(
    md_text: str,
    *,
    expected_published_version: str,
    label: str = "docs/cli-install.md",
) -> None:
    """Verify docs/cli-install.md matches shipped COMMON_ARCHIVE_DOCS, per-platform published versions, and PS5.1 TLS 1.2."""
    _require(
        "Published `v0.3.2` baseline" not in md_text and "(`v0.3.2` and subsequent releases)" not in md_text,
        f"{label}: contains stale v0.3.2 pre-release framing",
    )
    _require(
        f"releases/tag/v{expected_published_version}" in md_text,
        f"{label}: missing release tag link for v{expected_published_version}",
    )
    for doc_entry in ("README.md", "CHANGELOG.md", *EDITOR_LSP_FILES):
        _require(
            doc_entry in COMMON_ARCHIVE_DOCS and doc_entry in md_text,
            f"{label}: CLI archive layout table missing shipped file {doc_entry!r}",
        )

    # Validate Linux, macOS, and Windows install blocks independently so single-platform version drift fails closed.
    linux_sec = _extract_markdown_section(md_text, "## 2. Linux", "## 3. macOS", label)
    macos_sec = _extract_markdown_section(md_text, "## 3. macOS", "## 4. Windows", label)
    win_sec = _extract_markdown_section(md_text, "## 4. Windows", "## 5. Building from Source", label)

    for plat_name, sec_text in (("Linux", linux_sec), ("macOS", macos_sec)):
        bash_blocks = extract_fenced_blocks(sec_text, "bash")
        _require(len(bash_blocks) == 1, f"{label}: expected 1 bash block in {plat_name} section, found {len(bash_blocks)}")
        vers = re.findall(r'^\s*VERSION="([^"]+)"', bash_blocks[0], re.MULTILINE)
        _require(
            vers == [expected_published_version],
            f"{label}: {plat_name} install snippet must pin unique published version {expected_published_version!r} (got {vers!r})",
        )

    ps_blocks = extract_fenced_blocks(win_sec, "powershell")
    _require(len(ps_blocks) == 1, f"{label}: expected 1 powershell block in Windows section, found {len(ps_blocks)}")
    ps_install = ps_blocks[0]
    ps_vers = re.findall(r'^\s*\$Version\s*=\s*"([^"]+)"', ps_install, re.MULTILINE)
    _require(
        ps_vers == [expected_published_version],
        f"{label}: Windows PowerShell install snippet must pin unique published version {expected_published_version!r} (got {ps_vers!r})",
    )
    _require("Invoke-WebRequest" in ps_install, f"{label}: missing Invoke-WebRequest in Windows powershell install block")
    tls_pos = ps_install.find("Tls12")
    iwr_pos = ps_install.find("Invoke-WebRequest")
    _require(
        "SecurityProtocol" in ps_install and tls_pos != -1 and tls_pos < iwr_pos,
        f"{label}: PowerShell 5.1+ block must enable TLS 1.2 (SecurityProtocol / Tls12) BEFORE Invoke-WebRequest",
    )


def _extract_between(text: str, start_marker: str, end_marker: str, label: str) -> str:
    s = text.find(start_marker)
    _require(s >= 0, f"{label}: missing start marker {start_marker!r}")
    e = text.find(end_marker, s + len(start_marker))
    _require(e >= 0, f"{label}: missing end marker {end_marker!r}")
    return text[s + len(start_marker) : e].strip()


def validate_quickstart_stdout(stdout: str, lang: str) -> None:
    """Strictly validate all 7 ordered Quickstart outputs.

    Rejects partial failures even when `moon run` exits 0 (because README examples
    print `Err(errs)` rather than aborting the process).
    """
    normalized = stdout.replace("\r\n", "\n")
    s1 = _extract_between(normalized, "===QS_SECTION_1_START===", "===QS_SECTION_1_END===", f"{lang} section 1")
    s2 = _extract_between(normalized, "===QS_SECTION_2_START===", "===QS_SECTION_2_END===", f"{lang} section 2")

    # Reject any formatted CueSmith error lines anywhere in Quickstart output
    for err_token in (
        "TypeConflict",
        "ValueConflict",
        "BoundsConflict",
        "RegexConflict",
        "FieldNotAllowed",
        "MissingRequired",
        "Incomplete",
        "SyntaxError",
        "InvalidArg",
        "ResourceLimit",
        "UndefinedRef",
        "CycleError",
    ):
        _require(
            err_token not in s1 and err_token not in s2,
            f"{lang}: Quickstart stdout contains error diagnostic token {err_token!r}",
        )

    # --- Section 1: 4 ordered outputs (vet_json, vet_yaml, export_json, export_yaml) ---
    # 1. vet_json formatted CUE struct, 2. vet_yaml formatted CUE struct,
    # 3. export_json RFC 8259 JSON object, 4. export_yaml YAML block.
    # Locate JSON block by finding the top-level '{\n  "server":' object inside s1.
    json_start = s1.find('{\n  "server":')
    _require(json_start > 0, f"{lang}: missing export_json JSON object in demo_vet_and_export() output:\n{s1}")
    before_json = s1[:json_start].strip()
    decoder = json.JSONDecoder()
    try:
        exported_obj, json_end_rel = decoder.raw_decode(s1, json_start)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{lang}: failed to parse export_json output as JSON: {exc}\n{s1}") from exc
    after_json = s1[json_end_rel:].strip()

    expected_export = {
        "server": {
            "host": "10.0.1.25",
            "port": 8080,
            "timeout": "30s",
            "env": "prod",
        }
    }
    _require(
        exported_obj == expected_export,
        f"{lang}: export_json mismatch: got {exported_obj!r}, expected {expected_export!r}",
    )

    # Split before_json into the 2 vet outputs (`vet_json` then `vet_yaml`), each starting with '{'
    vet_chunks = [c.strip() for c in re.split(r"(?m)^(?=\{)", before_json) if c.strip()]
    _require(
        len(vet_chunks) == 2,
        f"{lang}: expected exactly 2 vet outputs before export_json (vet_json + vet_yaml), got {len(vet_chunks)}:\n{before_json}",
    )
    vet_json_out, vet_yaml_out = vet_chunks
    for tok in ("server:", 'host: "127.0.0.1"', "port: 8443", 'timeout: "30s"', 'env: "prod"'):
        _require(tok in vet_json_out, f"{lang}: vet_json output missing {tok!r}:\n{vet_json_out}")
    for tok in ("server:", 'host: "10.0.0.10"', "port: 8080", 'timeout: "1m"', 'env: "dev"'):
        _require(tok in vet_yaml_out, f"{lang}: vet_yaml output missing {tok!r}:\n{vet_yaml_out}")

    # Validate export_yaml strictly in order
    yaml_lines = [ln.strip() for ln in after_json.splitlines() if ln.strip()]
    expected_yaml_lines = [
        "server:",
        "env: prod",
        "host: 10.0.1.25",
        "port: 8080",
        "timeout: 30s",
    ]
    _require(
        yaml_lines == expected_yaml_lines,
        f"{lang}: export_yaml output mismatch: got {yaml_lines!r}, expected {expected_yaml_lines!r}",
    )

    # --- Section 2: 3 ordered outputs (format, import_json_schema, export_json_schema) ---
    schema_json_start = s2.find('{\n  "$schema":')
    _require(schema_json_start > 0, f"{lang}: missing export_json_schema JSON object in demo_format_and_schema():\n{s2}")
    before_schema_json = s2[:schema_json_start].strip()
    try:
        roundtrip_schema, schema_json_end = decoder.raw_decode(s2, schema_json_start)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{lang}: failed to parse export_json_schema JSON: {exc}\n{s2}") from exc
    trailing = s2[schema_json_end:].strip()
    _require(trailing == "", f"{lang}: unexpected trailing output after export_json_schema: {trailing!r}")

    # Verify format() output precedes import_json_schema() output
    import_anchor = before_schema_json.find("#Service:")
    _require(import_anchor > 0, f"{lang}: missing imported #Service CUE schema before roundtrip JSON:\n{before_schema_json}")
    formatted_part = before_schema_json[:import_anchor].strip()
    imported_part = before_schema_json[import_anchor:].strip()

    expected_comment = "// Service port constraint" if lang == "en" else "// 服务端口约束"
    for tok in (expected_comment, "#Port: int & >=1 & <=65535", "port: #Port | *8080"):
        _require(tok in formatted_part, f"{lang}: format() output missing {tok!r}:\n{formatted_part}")

    for tok in (
        "#Service:",
        "name!:",
        "replicas!:",
        "strings.MinRunes(3)",
        "math.MultipleOf(1)",
        ">=1",
        "<=50",
        "^[a-z][a-z0-9-]*$",
    ):
        _require(tok in imported_part, f"{lang}: import_json_schema() output missing {tok!r}:\n{imported_part}")

    # Verify roundtrip Draft 2020-12 JSON Schema structure
    _require(
        roundtrip_schema.get("$schema") == "https://json-schema.org/draft/2020-12/schema",
        f"{lang}: unexpected roundtrip $schema: {roundtrip_schema.get('$schema')!r}",
    )
    _require(roundtrip_schema.get("type") == "object", f"{lang}: expected type='object': {roundtrip_schema!r}")
    _require(
        roundtrip_schema.get("additionalProperties") is False,
        f"{lang}: expected additionalProperties=false: {roundtrip_schema!r}",
    )
    _require(
        set(roundtrip_schema.get("required") or []) == {"name", "replicas"},
        f"{lang}: unexpected required fields: {roundtrip_schema.get('required')!r}",
    )
    props = roundtrip_schema.get("properties") or {}
    name_prop = props.get("name") or {}
    rep_prop = props.get("replicas") or {}
    _require(
        name_prop.get("type") == "string"
        and name_prop.get("minLength") == 3
        and name_prop.get("pattern") == "^[a-z][a-z0-9-]*$",
        f"{lang}: unexpected roundtrip properties.name: {name_prop!r}",
    )
    _require(
        rep_prop.get("type") == "integer"
        and rep_prop.get("minimum") == 1
        and rep_prop.get("maximum") == 50,
        f"{lang}: unexpected roundtrip properties.replicas: {rep_prop!r}",
    )


def compile_and_run_quickstart(
    root: Path,
    source_version: str,
    vet_fn: str,
    fmt_fn: str,
    *,
    lang: str,
    targets: tuple[str, ...] = ("wasm-gc",),
) -> None:
    with tempfile.TemporaryDirectory(prefix=f"cuesmith-qs-{lang}-") as tmp:
        tmp_dir = Path(tmp)
        consumer_dir = tmp_dir / "consumer"
        consumer_dir.mkdir(parents=True, exist_ok=True)

        repo_posix = root.resolve().as_posix()
        (tmp_dir / "moon.work").write_text(
            f'members = [\n  "{repo_posix}",\n  "consumer",\n]\n',
            encoding="utf-8",
            newline="\n",
        )
        (consumer_dir / "moon.mod").write_text(
            f'name = "example/quickstart_{lang}"\n\n'
            'version = "0.1.0"\n\n'
            "import {\n"
            f'  "BigSaltyMan/cuesmith@{source_version}",\n'
            "}\n",
            encoding="utf-8",
            newline="\n",
        )
        (consumer_dir / "moon.pkg").write_text(
            'import {\n  "BigSaltyMan/cuesmith",\n}\n\npkgtype(kind: "executable")\n',
            encoding="utf-8",
            newline="\n",
        )
        main_mbt = (
            f"{vet_fn}\n\n"
            f"{fmt_fn}\n\n"
            "///|\n"
            "fn main {\n"
            '  println("===QS_SECTION_1_START===")\n'
            "  demo_vet_and_export()\n"
            '  println("===QS_SECTION_1_END===")\n'
            '  println("===QS_SECTION_2_START===")\n'
            "  demo_format_and_schema()\n"
            '  println("===QS_SECTION_2_END===")\n'
            "}\n"
        )
        (consumer_dir / "main.mbt").write_text(main_mbt, encoding="utf-8", newline="\n")

        for target in targets:
            chk = subprocess.run(
                ["moon", "check", "--deny-warn", "--target", target],
                cwd=str(consumer_dir),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            _require(
                chk.returncode == 0,
                f"{lang} Quickstart moon check ({target}) failed (rc={chk.returncode}):\n{chk.stdout}\n{chk.stderr}",
            )
            run = subprocess.run(
                ["moon", "run", "--target", target, "."],
                cwd=str(consumer_dir),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            _require(
                run.returncode == 0,
                f"{lang} Quickstart moon run ({target}) failed (rc={run.returncode}):\n{run.stdout}\n{run.stderr}",
            )
            validate_quickstart_stdout(run.stdout, lang)


def verify_sha256sums_exact_entry(sha256sums_text: str, archive_name: str, archive_bytes: bytes) -> str:
    """Exact Python mirror of the workflow's strict `awk` + `sha256sum -c` logic."""
    matches: list[str] = []
    for raw_line in sha256sums_text.splitlines():
        fields = raw_line.split()
        if len(fields) == 2 and fields[1] == archive_name:
            matches.append(fields[0])
    _require(
        len(matches) == 1,
        f"expected exactly 1 SHA256SUMS entry for {archive_name!r}, found {len(matches)}",
    )
    expected = matches[0]
    _require(
        bool(re.fullmatch(r"[0-9a-fA-F]{64}", expected)),
        f"invalid 64-hex digest in SHA256SUMS: {expected!r}",
    )
    actual = hashlib.sha256(archive_bytes).hexdigest()
    _require(
        actual.lower() == expected.lower(),
        f"SHA-256 mismatch for {archive_name}: expected {expected}, got {actual}",
    )
    return actual


def verify_tarball_binary_layout(archive_bytes: bytes, version: str, plat: str = "linux-x86_64") -> None:
    expected_member = f"cuesmith-v{version}-{plat}/cuesmith"
    with tarfile.open(fileobj=io.BytesIO(archive_bytes), mode="r:gz") as tf:
        names = [m.name.lstrip("./") for m in tf.getmembers()]
        _require(
            expected_member in names,
            f"archive missing expected binary path {expected_member!r}; got {names!r}",
        )
        member = tf.getmember(expected_member)
        _require(member.isfile(), f"archive entry {expected_member!r} is not a regular file")
        _require((member.mode & 0o111) != 0, f"archive entry {expected_member!r} is not executable")


def _extract_install_verification_bash(workflow_yaml: str) -> str:
    """Extract the `awk` + `sha256sum` + `tar` verification lines from the YAML install step."""
    lines = workflow_yaml.splitlines()
    in_install = False
    in_run = False
    collected: list[str] = []
    for ln in lines:
        if "Install CueSmith" in ln:
            in_install = True
            continue
        if in_install and re.match(r"^\s*run:\s*\|\s*$", ln):
            in_run = True
            continue
        if in_run:
            if ln.strip().startswith("- name:"):
                break
            collected.append(ln[10:] if ln.startswith("          ") else ln.lstrip())
    script = "\n".join(collected).strip()
    _require(bool(script), "failed to extract Install CueSmith bash snippet from workflow YAML")
    return script


def validate_schema_compat_workflow(
    md_text: str,
    *,
    expected_published_version: str = PUBLISHED_RELEASE_VERSION,
    label: str = "examples/schema-compat-gate/README.md",
) -> str:
    yaml_blocks = extract_fenced_blocks(md_text, "yaml")
    _require(len(yaml_blocks) >= 1, f"{label}: missing ```yaml workflow snippet")
    wf = yaml_blocks[0]

    # 1. Verify pinned published version (distinct from unreleased source candidate version)
    m_ver = re.search(r'^\s*CUESMITH_VERSION:\s*"([^"]+)"\s*$', wf, re.MULTILINE)
    _require(m_ver is not None, f"{label}: workflow missing CUESMITH_VERSION env pin")
    assert m_ver is not None
    pinned = m_ver.group(1)
    _require(
        pinned == expected_published_version,
        f"{label}: workflow pins CUESMITH_VERSION={pinned!r}, expected published release {expected_published_version!r}",
    )

    # 2. Verify archive naming matches scripts/package_release.py
    expected_archive = archive_name_for(pinned, "linux-x86_64")
    _require(
        'ARCHIVE="cuesmith-v${CUESMITH_VERSION}-linux-x86_64.tar.gz"' in wf
        and expected_archive == f"cuesmith-v{pinned}-linux-x86_64.tar.gz",
        f"{label}: workflow archive naming does not match package_release.py ({expected_archive})",
    )

    # 3. Verify strict install order, SHA-256 exact match, temp dir, $GITHUB_PATH, version check, SARIF guard
    pos_install = wf.find("Install CueSmith")
    pos_diff = wf.find("cuesmith diff-schema")
    _require(pos_install >= 0 and pos_diff >= 0, f"{label}: missing Install CueSmith or cuesmith diff-schema step")
    _require(pos_install < pos_diff, f"{label}: Install CueSmith step must come BEFORE cuesmith diff-schema")

    for required_fragment in (
        "set -euo pipefail",
        "RUNNER_TEMP",
        "curl -fsSL",
        "SHA256SUMS",
        "$2 == file && NF == 2",
        "if (n != 1) exit 1",
        "^[0-9a-fA-F]{64}$",
        "sha256sum -c -",
        'cuesmith-v${CUESMITH_VERSION}-linux-x86_64',
        '>> "$GITHUB_PATH"',
        "cuesmith version",
        "id: sarif_gate",
        "rm -f schema-compat.sarif",
        "--fail-on-breaking",
        "|| rc=$?",
        '"${rc}" -eq 0 || "${rc}" -eq 1',
        'd.get("version") == "2.1.0"',
        "sys.exit(0 if isinstance(d, dict)",
        'echo "generated=true" >> "$GITHUB_OUTPUT"',
        'exit "${rc}"',
        "steps.sarif_gate.outputs.generated == 'true'",
        "github/codeql-action/upload-sarif@v4",
    ):
        _require(
            required_fragment in wf,
            f"{label}: workflow missing required hardened fragment {required_fragment!r}",
        )
    _require("if: always()" not in wf, f"{label}: workflow must not use unconditional 'if: always()' for SARIF upload")
    _require(
        "hashFiles('schema-compat.sarif')" not in wf,
        f"{label}: SARIF upload must bind to steps.sarif_gate.outputs.generated, not bare hashFiles()",
    )
    _require("|| true" not in wf, f"{label}: workflow must not mask breaking schema diff failures with '|| true'")

    return _extract_install_verification_bash(wf)


def _find_posix_bash_toolchain() -> Optional[str]:
    """Return path to native/MSYS2 `bash` if `bash`, `awk`, `sha256sum`, and `tar` are usable.

    On Windows, prefer Git Bash (MSYS2) and explicitly skip `System32\\bash.exe`
    (WSL launcher, which does not pass Windows env vars or C:/ paths without WSLENV).
    """
    candidates: list[str] = []
    if os.name == "nt":
        git_path = shutil.which("git")
        if git_path is not None:
            git_root = Path(git_path).resolve().parent.parent
            for cand in (git_root / "bin" / "bash.exe", git_root / "usr" / "bin" / "bash.exe"):
                if cand.is_file():
                    candidates.append(str(cand))
        for fallback in (
            Path(r"C:\Program Files\Git\bin\bash.exe"),
            Path(r"C:\Program Files\Git\usr\bin\bash.exe"),
        ):
            if fallback.is_file() and str(fallback) not in candidates:
                candidates.append(str(fallback))
        which_bash = shutil.which("bash")
        if which_bash is not None:
            norm_b = os.path.normcase(os.path.abspath(which_bash))
            if not norm_b.endswith(os.path.normcase(os.path.join("system32", "bash.exe"))):
                if which_bash not in candidates:
                    candidates.append(which_bash)
    else:
        which_bash = shutil.which("bash")
        if which_bash is not None:
            candidates.append(which_bash)

    for bash_path in candidates:
        try:
            probe = subprocess.run(
                [
                    bash_path,
                    "-c",
                    "command -v awk >/dev/null && command -v sha256sum >/dev/null && command -v tar >/dev/null",
                ],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=5,
            )
            if probe.returncode == 0:
                return bash_path
        except (OSError, subprocess.SubprocessError):
            continue
    return None


def _build_synthetic_targz(member_path: str, payload: bytes, mode: int = 0o755) -> bytes:
    buf = io.BytesIO()
    with gzip.GzipFile(filename="", mode="wb", compresslevel=6, fileobj=buf, mtime=0) as gz:
        with tarfile.open(fileobj=gz, mode="w", format=tarfile.USTAR_FORMAT) as tf:
            ti = tarfile.TarInfo(name=member_path)
            ti.size = len(payload)
            ti.mode = mode
            tf.addfile(ti, io.BytesIO(payload))
    return buf.getvalue()


def _run_extracted_bash_verify(
    bash_path: str,
    install_script: str,
    *,
    version: str,
    archive_bytes: bytes,
    sha256sums_text: str,
) -> tuple[subprocess.CompletedProcess[str], str]:
    """Execute the extracted workflow verification lines (without network curl) in a temp dir."""
    filtered_lines = []
    for ln in install_script.splitlines():
        if "curl -fsSL" in ln or "rm -rf" in ln:
            continue
        filtered_lines.append(ln)
    test_script = "\n".join(filtered_lines)

    with tempfile.TemporaryDirectory(prefix="cuesmith-wf-bash-") as tmp:
        tmp_path = Path(tmp)
        install_dir = tmp_path / f"cuesmith-v{version}"
        install_dir.mkdir(parents=True, exist_ok=True)
        archive_name = archive_name_for(version, "linux-x86_64")
        (install_dir / archive_name).write_bytes(archive_bytes)
        (install_dir / "SHA256SUMS").write_text(sha256sums_text, encoding="utf-8", newline="\n")
        gh_path = tmp_path / "github_path.txt"
        gh_path.write_text("", encoding="utf-8", newline="\n")

        script_file = tmp_path / "verify_install.sh"
        script_file.write_text(test_script + "\n", encoding="utf-8", newline="\n")

        def _to_bash_path(p: Path) -> str:
            s = p.resolve().as_posix()
            if os.name == "nt" and len(s) >= 2 and s[1] == ":":
                return "/" + s[0].lower() + s[2:]
            return s

        env = os.environ.copy()
        env["CUESMITH_VERSION"] = version
        env["RUNNER_TEMP"] = _to_bash_path(tmp_path)
        env["GITHUB_PATH"] = _to_bash_path(gh_path)
        proc = subprocess.run(
            [bash_path, _to_bash_path(script_file)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
            timeout=15,
        )
        return proc, gh_path.read_text(encoding="utf-8")


def simulate_sarif_gate_and_upload(
    *,
    upstream_failed: bool,
    stale_sarif_exists: bool,
    diff_rc: int,
    produced_sarif_text: Optional[str],
) -> tuple[bool, Optional[int]]:
    """Pure behavioral model of the hardened `sarif_gate` + `upload-sarif` steps.

    Returns `(would_upload_sarif, gate_exit_code)` where `gate_exit_code` is
    `None` when `sarif_gate` was skipped due to an upstream step failure.
    """
    generated = False
    if upstream_failed:
        # `sarif_gate` is skipped (default GitHub Actions condition `success()`).
        # Even if `stale_sarif_exists` is True, `steps.sarif_gate.outputs.generated`
        # is empty, so `upload-sarif` MUST NOT run.
        _ = stale_sarif_exists
        return False, None

    # Inside `sarif_gate`: `rm -f schema-compat.sarif` clears any stale file first.
    if diff_rc in (0, 1) and produced_sarif_text:
        try:
            doc = json.loads(produced_sarif_text)
            if isinstance(doc, dict) and doc.get("version") == "2.1.0" and isinstance(doc.get("runs"), list):
                generated = True
        except json.JSONDecodeError:
            generated = False
    return generated, diff_rc


def _expect_raises(fn: Any, label: str, *, match: Optional[str] = None) -> None:
    try:
        fn()
    except Exception as exc:
        if match is not None and match not in str(exc):
            raise RuntimeError(
                f"fault-injection test failed for {label}: expected error containing {match!r}, got {str(exc)!r}"
            ) from exc
        return
    raise RuntimeError(f"fault-injection test failed: expected rejection for {label}")


def run_self_tests() -> int:
    ver = PUBLISHED_RELEASE_VERSION
    archive_name = archive_name_for(ver, "linux-x86_64")
    good_tar = _build_synthetic_targz(f"cuesmith-v{ver}-linux-x86_64/cuesmith", b"#!/bin/sh\necho ok\n", 0o755)
    good_hash = hashlib.sha256(good_tar).hexdigest()
    bad_hash = ("0" if good_hash[0] != "0" else "1") + good_hash[1:]
    good_sums = f"{good_hash}  {archive_name}\n"

    # 1. Single-fault injection: start from a COMPLETE valid Quickstart stdout, verify it PASSES,
    # then mutate ONLY the second `vet_yaml` output (keeping all other 6 outputs completely valid)
    # to prove single-substep failure with exit code 0 is rejected for the exact expected reason.
    valid_vet_yaml = (
        '{\n  server: {\n    host: "10.0.0.10"\n    port: 8080\n    timeout: "1m"\n    env: "dev"\n  }\n}\n'
    )
    valid_stdout = (
        "===QS_SECTION_1_START===\n"
        '{\n  server: {\n    host: "127.0.0.1"\n    port: 8443\n    timeout: "30s"\n    env: "prod"\n  }\n}\n'
        + valid_vet_yaml
        + '{\n  "server": {\n    "host": "10.0.1.25",\n    "port": 8080,\n    "timeout": "30s",\n    "env": "prod"\n  }\n}\n'
        "server:\n  env: prod\n  host: 10.0.1.25\n  port: 8080\n  timeout: 30s\n"
        "===QS_SECTION_1_END===\n"
        "===QS_SECTION_2_START===\n"
        "// Service port constraint\n#Port: int & >=1 & <=65535\nport: #Port | *8080\n"
        '#Service: close({\n\tname!: string & strings.MinRunes(3) & =~"^[a-z][a-z0-9-]*$"\n'
        "\treplicas!: number & math.MultipleOf(1) & >=1 & <=50\n})\n"
        '{\n  "$schema": "https://json-schema.org/draft/2020-12/schema",\n'
        '  "type": "object",\n  "additionalProperties": false,\n'
        '  "required": ["name", "replicas"],\n'
        '  "properties": {\n'
        '    "name": {"type": "string", "minLength": 3, "pattern": "^[a-z][a-z0-9-]*$"},\n'
        '    "replicas": {"type": "integer", "minimum": 1, "maximum": 50}\n'
        "  }\n}\n"
        "===QS_SECTION_2_END===\n"
    )
    validate_quickstart_stdout(valid_stdout, "en")

    # 1a. Single-fault mutation: replace ONLY vet_yaml with a TypeConflict diagnostic
    err_token_stdout = valid_stdout.replace(
        valid_vet_yaml,
        "TypeConflict: server.port: conflicting values int and string\n",
        1,
    )
    _expect_raises(
        lambda: validate_quickstart_stdout(err_token_stdout, "en"),
        "Quickstart single-fault TypeConflict with exit 0",
        match="TypeConflict",
    )

    # 1b. Single-fault mutation: replace ONLY vet_yaml with an unrecognized non-struct message
    missing_vet_stdout = valid_stdout.replace(valid_vet_yaml, "unexpected warning line\n", 1)
    _expect_raises(
        lambda: validate_quickstart_stdout(missing_vet_stdout, "en"),
        "Quickstart single-fault missing vet_yaml output with exit 0",
        match="expected exactly 2 vet outputs",
    )

    # 2. Fault injection: SHA256SUMS missing target file
    _expect_raises(
        lambda: verify_sha256sums_exact_entry(f"{good_hash}  other.tar.gz\n", archive_name, good_tar),
        "SHA256SUMS missing target file",
        match="expected exactly 1 SHA256SUMS entry",
    )

    # 3. Fault injection: SHA256SUMS only has same-prefix .bak entry
    _expect_raises(
        lambda: verify_sha256sums_exact_entry(f"{good_hash}  {archive_name}.bak\n", archive_name, good_tar),
        "SHA256SUMS same-prefix .bak entry",
        match="expected exactly 1 SHA256SUMS entry",
    )

    # 4. Fault injection: SHA256SUMS duplicate target entries
    _expect_raises(
        lambda: verify_sha256sums_exact_entry(good_sums + good_sums, archive_name, good_tar),
        "SHA256SUMS duplicate target file entries",
        match="found 2",
    )

    # 5. Fault injection: SHA256SUMS digest mismatch
    _expect_raises(
        lambda: verify_sha256sums_exact_entry(f"{bad_hash}  {archive_name}\n", archive_name, good_tar),
        "SHA256SUMS digest mismatch",
        match="SHA-256 mismatch",
    )

    # 6. Fault injection: wrong extraction directory in tarball
    wrong_tar = _build_synthetic_targz("wrong-dir/cuesmith", b"#!/bin/sh\necho ok\n", 0o755)
    _expect_raises(
        lambda: verify_tarball_binary_layout(wrong_tar, ver),
        "wrong archive extraction directory",
        match="missing expected binary path",
    )
    verify_sha256sums_exact_entry(good_sums, archive_name, good_tar)
    verify_tarball_binary_layout(good_tar, ver)

    # 7. Single-fault injection: move ONLY the real Install CueSmith step AFTER cuesmith diff-schema
    root = repo_root()
    real_compat_md = (root / "examples" / "schema-compat-gate" / "README.md").read_text(encoding="utf-8")
    install_bash = validate_schema_compat_workflow(real_compat_md, expected_published_version=ver)

    m_install = re.search(
        r"(      - name: Install CueSmith \(SHA-256 verified\)\r?\n.*?)(?=      - name: Verify CueSmith binary version)",
        real_compat_md,
        re.DOTALL,
    )
    _require(m_install is not None, "self-test setup: failed to slice Install CueSmith step from real README")
    assert m_install is not None
    install_step_text = m_install.group(1)
    reordered_md = real_compat_md.replace(install_step_text, "", 1).replace(
        "      - name: Upload SARIF report",
        install_step_text + "      - name: Upload SARIF report",
        1,
    )
    _expect_raises(
        lambda: validate_schema_compat_workflow(reordered_md, expected_published_version=ver),
        "Install step moved after cuesmith diff-schema",
        match="must come BEFORE cuesmith diff-schema",
    )

    # 8. Fault injection: README missing either Quickstart function
    missing_fn_md = "```moonbit\nfn demo_vet_and_export() -> Unit { () }\n```\n"
    _expect_raises(
        lambda: extract_quickstart_functions(missing_fn_md, "synthetic-readme"),
        "README missing demo_format_and_schema",
        match="demo_format_and_schema",
    )

    # 9. Fault injection: using a dynamically generated unpublished version in download workflow
    ver_parts = ver.split(".")
    _require(
        len(ver_parts) == 3 and all(part.isdigit() for part in ver_parts),
        f"unexpected published release SemVer format: {ver!r}",
    )
    unpub_ver = f"{ver_parts[0]}.{ver_parts[1]}.{int(ver_parts[2]) + 1}"
    _require(unpub_ver != ver, "generated unpublished version must differ from published version")
    unpub_md = real_compat_md.replace(
        f'CUESMITH_VERSION: "{ver}"',
        f'CUESMITH_VERSION: "{unpub_ver}"',
    )
    _expect_raises(
        lambda: validate_schema_compat_workflow(unpub_md, expected_published_version=ver),
        f"unpublished {unpub_ver} pinned in download workflow",
        match=f"expected published release {ver!r}",
    )

    # 10. Behavioral SARIF gate & upload regression (all 5 B4 scenarios)
    valid_sarif = '{"version": "2.1.0", "runs": []}'
    # 10a. Upstream failed with stale SARIF present -> skipped, MUST NOT upload
    up, rc = simulate_sarif_gate_and_upload(
        upstream_failed=True, stale_sarif_exists=True, diff_rc=0, produced_sarif_text=None
    )
    _require(up is False and rc is None, f"B4 stale-file upstream fail must not upload: {(up, rc)}")
    # 10b. Compatible diff (rc=0) with valid SARIF -> upload allowed, rc=0
    up, rc = simulate_sarif_gate_and_upload(
        upstream_failed=False, stale_sarif_exists=True, diff_rc=0, produced_sarif_text=valid_sarif
    )
    _require(up is True and rc == 0, f"B4 rc=0 valid SARIF must upload: {(up, rc)}")
    # 10c. Breaking diff (rc=1) with valid SARIF -> upload allowed AND exit 1 preserved
    up, rc = simulate_sarif_gate_and_upload(
        upstream_failed=False, stale_sarif_exists=False, diff_rc=1, produced_sarif_text=valid_sarif
    )
    _require(up is True and rc == 1, f"B4 rc=1 breaking valid SARIF must upload with rc=1: {(up, rc)}")
    # 10d. Parse/IO failure (rc=2) with no report -> MUST NOT upload, rc=2 preserved
    up, rc = simulate_sarif_gate_and_upload(
        upstream_failed=False, stale_sarif_exists=True, diff_rc=2, produced_sarif_text=None
    )
    _require(up is False and rc == 2, f"B4 rc=2 must not upload: {(up, rc)}")
    # 10e. Malformed/non-SARIF JSON -> MUST NOT upload
    up, rc = simulate_sarif_gate_and_upload(
        upstream_failed=False, stale_sarif_exists=False, diff_rc=1, produced_sarif_text='{"not_sarif": true}'
    )
    _require(up is False and rc == 1, f"B4 invalid SARIF must not upload: {(up, rc)}")

    # 11. Real bash execution of extracted install verification snippet (positive + GITHUB_PATH + 5 negative)
    bash_path = _find_posix_bash_toolchain()
    if bash_path is not None:
        ok_proc, gh_path_out = _run_extracted_bash_verify(
            bash_path, install_bash, version=ver, archive_bytes=good_tar, sha256sums_text=good_sums
        )
        _require(
            ok_proc.returncode == 0,
            f"extracted workflow bash snippet failed on valid mock archive:\n{ok_proc.stdout}\n{ok_proc.stderr}",
        )
        _require(
            f"/cuesmith-v{ver}/cuesmith-v{ver}-linux-x86_64" in gh_path_out.strip(),
            f"extracted workflow bash snippet wrote unexpected GITHUB_PATH: {gh_path_out!r}",
        )
        for neg_label, tar_b, sums_t in (
            ("bash missing entry", good_tar, f"{good_hash}  other.tar.gz\n"),
            ("bash .bak prefix", good_tar, f"{good_hash}  {archive_name}.bak\n"),
            ("bash duplicate entry", good_tar, good_sums + good_sums),
            ("bash digest mismatch", good_tar, f"{bad_hash}  {archive_name}\n"),
            ("bash wrong extract dir", wrong_tar, f"{hashlib.sha256(wrong_tar).hexdigest()}  {archive_name}\n"),
        ):
            neg_proc, _ = _run_extracted_bash_verify(
                bash_path, install_bash, version=ver, archive_bytes=tar_b, sha256sums_text=sums_t
            )
            _require(
                neg_proc.returncode != 0,
                f"extracted workflow bash snippet unexpectedly succeeded for {neg_label}",
            )

    # 12. Fault injection: docs/cli-install.md missing shipped file, missing TLS 1.2, or single-platform version drift
    real_install_md = (root / "docs" / "cli-install.md").read_text(encoding="utf-8")
    validate_cli_install_doc(real_install_md, expected_published_version=ver)
    _expect_raises(
        lambda: validate_cli_install_doc(
            real_install_md.replace("CHANGELOG.md", "HISTORY.md"),
            expected_published_version=ver,
        ),
        "cli-install missing CHANGELOG.md",
        match="CHANGELOG.md",
    )
    _expect_raises(
        lambda: validate_cli_install_doc(
            real_install_md.replace("Tls12", "Tls11"),
            expected_published_version=ver,
        ),
        "cli-install missing PowerShell TLS 1.2",
        match="TLS 1.2",
    )
    # Single-platform drift: mutate ONLY Linux, ONLY macOS, or ONLY Windows
    _expect_raises(
        lambda: validate_cli_install_doc(
            real_install_md.replace(f'VERSION="{ver}"', f'VERSION="{unpub_ver}"', 1),
            expected_published_version=ver,
        ),
        "cli-install Linux-only version drift",
        match="Linux install snippet",
    )
    macos_idx = real_install_md.find("## 3. macOS")
    macos_drifted = (
        real_install_md[:macos_idx]
        + real_install_md[macos_idx:].replace(f'VERSION="{ver}"', f'VERSION="{unpub_ver}"', 1)
    )
    _expect_raises(
        lambda: validate_cli_install_doc(
            macos_drifted,
            expected_published_version=ver,
        ),
        "cli-install macOS-only version drift",
        match="macOS install snippet",
    )
    _expect_raises(
        lambda: validate_cli_install_doc(
            re.sub(
                r'(\$Version\s*=\s*")' + re.escape(ver) + '"',
                r'\g<1>' + unpub_ver + '"',
                real_install_md,
                count=1,
            ),
            expected_published_version=ver,
        ),
        "cli-install Windows-only version drift",
        match="Windows PowerShell install snippet",
    )

    bash_note = " + live bash positive/GITHUB_PATH/negative checks" if bash_path is not None else " (pure-Python verification)"
    print(f"PASS: scripts/test_docs_examples.py self-tests verified (15 single-fault & SARIF-gate checks{bash_note}).")
    return 0


def run_full_verification(root: Path, *, targets: tuple[str, ...]) -> int:
    source_version = read_moon_mod_version(root)

    # 1. Verify all 3 standalone MoonBit library example moon.mod files align with source_version
    for ex_name in ("basic-vet", "lib-modsys-graph", "lib-schema-diff"):
        ex_mod = (root / "examples" / ex_name / "moon.mod").read_text(encoding="utf-8")
        _require(
            f'"BigSaltyMan/cuesmith@{source_version}"' in ex_mod,
            f"examples/{ex_name}/moon.mod does not pin BigSaltyMan/cuesmith@{source_version}",
        )

    # 2. Verify examples/editor-lsp/README.md lists all 11 LSP capabilities
    editor_lsp_md = (root / "examples" / "editor-lsp" / "README.md").read_text(encoding="utf-8")
    validate_editor_lsp_readme(editor_lsp_md)

    # 3. Verify examples/schema-compat-gate/README.md hardened workflow + published version
    compat_md = (root / "examples" / "schema-compat-gate" / "README.md").read_text(encoding="utf-8")
    validate_schema_compat_workflow(compat_md, expected_published_version=PUBLISHED_RELEASE_VERSION)

    # 4. Verify docs/cli-install.md archive inventory, published version, and PS 5.1 TLS 1.2
    install_md = (root / "docs" / "cli-install.md").read_text(encoding="utf-8")
    validate_cli_install_doc(install_md, expected_published_version=PUBLISHED_RELEASE_VERSION)

    # 5. Verify README.md & README.zh-CN.md hygiene + verbatim compile & run Quickstart
    for fname, lang in (("README.md", "en"), ("README.zh-CN.md", "zh")):
        md_text = (root / fname).read_text(encoding="utf-8")
        validate_readme_moon_pkg_hygiene(md_text, fname)
        _require(
            f"BigSaltyMan/cuesmith@{source_version}" in md_text,
            f"{fname}: missing source version reference BigSaltyMan/cuesmith@{source_version}",
        )
        vet_fn, fmt_fn = extract_quickstart_functions(md_text, fname)
        compile_and_run_quickstart(root, source_version, vet_fn, fmt_fn, lang=lang, targets=targets)

    print(
        f"PASS: docs & Quickstart verification passed "
        f"(source={source_version}, published={PUBLISHED_RELEASE_VERSION}, "
        f"targets={','.join(targets)}, README.md + README.zh-CN.md + cli-install + editor-lsp + schema-compat-gate)."
    )
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="CueSmith executable documentation & Quickstart verifier.")
    parser.add_argument("--self-test", action="store_true", help="Run offline fault-injection self-tests.")
    parser.add_argument(
        "--all-targets",
        action="store_true",
        help="Compile and run extracted Quickstart on wasm-gc, js, and native (default: wasm-gc only).",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    targets = ("wasm-gc", "js", "native") if args.all_targets else ("wasm-gc",)
    return run_full_verification(repo_root(), targets=targets)


if __name__ == "__main__":
    raise SystemExit(main())
