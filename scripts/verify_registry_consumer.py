#!/usr/bin/env python3
"""Isolated Mooncakes registry & candidate consumer verifier for CueSmith.

Modes:
  1. `--candidate [--zip PATH]` (offline pre-publish gate):
     - Builds the publishable Mooncakes ZIP from clean `git archive HEAD` via
       `moon package --target-dir <tmp>` (or inspects an explicit `--zip`).
     - Runs `audit_mooncakes_zip`, unpacks into `<tmp>/pkg_src`, verifies exact
       byte-for-byte parity between the unpacked package directory and the ZIP,
       creates an isolated consumer project linking `pkg_src` via `moon.work`,
       and compiles + runs a multi-package probe across `wasm-gc`, `js`, and
       `native` with `moon check --deny-warn` + `moon run`.
  2. `--registry <VERSION> [--expected-zip PATH]` (post-publish live gate):
     - Creates an isolated zero-cache `MOON_HOME` containing ONLY toolchain
       directories (`bin`, `include`, `lib`, `share`) with an empty `registry/`
       and ZERO `credentials*.json` files.
     - Creates an isolated consumer project with NO `moon.work` (and verifies
       no `moon.work` exists in or above the consumer directory).
     - Runs `moon add BigSaltyMan/cuesmith@<VERSION>` against live
       `mooncakes.io`.
     - Verifies:
       a) `<MOON_HOME>/registry/index/user/BigSaltyMan/cuesmith.index` contains
          the exact version record with `yanked == false`, `license == "Apache-2.0"`,
          and `checksum == sha256(downloaded_zip)`.
       b) `<MOON_HOME>/registry/cache/BigSaltyMan/cuesmith/<VERSION>.zip` passes
          `audit_mooncakes_zip` (and matches `--expected-zip` SHA-256 if given).
       c) `<consumer>/.mooncakes/BigSaltyMan/cuesmith/` matches the downloaded
          registry ZIP byte-for-byte (exact file inventory, zero symlinks,
          identical per-file SHA-256).
       d) `<consumer>/moon.mod` pins `"BigSaltyMan/cuesmith@<VERSION>"`.
       e) Multi-package consumer probe passes `moon check --deny-warn` and
          `moon run` across all requested targets (`wasm-gc`, `js`, `native`).
  3. `--self-test` (offline fault-injection harness):
     - Verifies every security/integrity check fails closed on synthetic faults.

Zero third-party dependencies (Python 3 standard library only).
Never relies on `assert` so all checks remain active under `python -O`.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import zipfile
from typing import Any

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from package_release import read_moon_mod_version  # noqa: E402
from release_audit import (  # noqa: E402
    AuditSectionResult,
    EXPECTED_LICENSE,
    EXPECTED_MODULE_NAME,
    audit_mooncakes_zip,
    parse_moon_package_list,
    safe_extract_tar,
    safe_extract_zip,
)

DEFAULT_TARGETS: tuple[str, ...] = ("wasm-gc", "js", "native")
SEMVER_RE = re.compile(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?$")
TOOLCHAIN_SUBDIRS: tuple[str, ...] = ("bin", "include", "lib", "share")


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _require(cond: bool, msg: str) -> None:
    if not cond:
        raise RuntimeError(msg)


_FILE_ATTRIBUTE_REPARSE_POINT = getattr(stat, "FILE_ATTRIBUTE_REPARSE_POINT", 0x0400)


def _is_junction(path: Path) -> bool:
    isjunction = getattr(os.path, "isjunction", None)
    if isjunction is not None:
        try:
            if isjunction(path):
                return True
        except OSError:
            pass
    if os.name == "nt":
        try:
            st = os.lstat(path)
            return bool(getattr(st, "st_file_attributes", 0) & _FILE_ATTRIBUTE_REPARSE_POINT)
        except OSError:
            return False
    return False


def _stat_is_symlink_or_reparse(st: os.stat_result, path: Path) -> bool:
    if stat.S_ISLNK(st.st_mode):
        return True
    if os.name == "nt" and bool(getattr(st, "st_file_attributes", 0) & _FILE_ATTRIBUTE_REPARSE_POINT):
        return True
    isjunction = getattr(os.path, "isjunction", None)
    if isjunction is not None:
        try:
            if isjunction(path):
                return True
        except OSError:
            pass
    return False


def validate_no_symlink_subpath(
    trusted_root: Path,
    target: Path,
    *,
    expect_dir: bool,
    label: str,
) -> None:
    """Validate every path component below trusted_root down to target via lstat().

    Rejects symlinks, Windows NTFS junctions / reparse points, and non-regular
    filesystem objects on both intermediate directories and the leaf target.
    """
    try:
        rel = target.relative_to(trusted_root)
    except ValueError as exc:
        raise RuntimeError(
            f"{label}: path {target} is outside trusted root {trusted_root}"
        ) from exc
    _require(bool(rel.parts), f"{label}: target path equals trusted root: {target}")
    cur = trusted_root
    for idx, part in enumerate(rel.parts):
        cur = cur / part
        try:
            st = os.lstat(cur)
        except OSError as exc:
            raise RuntimeError(f"{label}: expected path missing: {cur} ({exc})") from exc
        if _stat_is_symlink_or_reparse(st, cur):
            raise RuntimeError(
                f"{label}: forbidden symlink or reparse point in path hierarchy: {cur}"
            )
        is_last = idx == len(rel.parts) - 1
        if is_last:
            if expect_dir:
                _require(
                    stat.S_ISDIR(st.st_mode),
                    f"{label}: expected regular directory at {cur}",
                )
            else:
                _require(
                    stat.S_ISREG(st.st_mode),
                    f"{label}: expected regular file at {cur}",
                )
        else:
            _require(
                stat.S_ISDIR(st.st_mode),
                f"{label}: intermediate component is not a real directory: {cur}",
            )


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> tuple[str, int]:
    try:
        st = os.lstat(path)
    except OSError as exc:
        raise RuntimeError(f"cannot lstat file for SHA-256: {path} ({exc})") from exc
    if _stat_is_symlink_or_reparse(st, path):
        raise RuntimeError(f"refusing to hash symlink or reparse point: {path}")
    if not stat.S_ISREG(st.st_mode):
        raise RuntimeError(f"refusing to hash non-regular file: {path}")
    h = hashlib.sha256()
    total = 0
    with path.open("rb") as fp:
        while True:
            chunk = fp.read(65536)
            if not chunk:
                break
            h.update(chunk)
            total += len(chunk)
    return h.hexdigest(), total


def _run_cmd(
    argv: list[str],
    *,
    cwd: Path,
    env: dict[str, str] | None = None,
    timeout: float = 300.0,
) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(
            argv,
            cwd=str(cwd),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"command timed out after {timeout}s: {argv!r}") from exc


def resolve_host_moon_home() -> Path:
    env_home = os.environ.get("MOON_HOME")
    if env_home:
        p = Path(env_home).expanduser().resolve()
        if p.is_dir():
            return p
    moon_bin = shutil.which("moon")
    if moon_bin:
        cand = Path(moon_bin).resolve().parent.parent
        if (cand / "bin").is_dir() and (cand / "lib").is_dir():
            return cand
    default = (Path.home() / ".moon").resolve()
    _require(default.is_dir(), f"cannot locate host MOON_HOME (tried env, PATH, {default})")
    return default


def _link_or_copy_dir(src: Path, dst: Path) -> str:
    """Link toolchain subdir into isolated MOON_HOME without sharing registry/."""
    if os.name == "nt":
        proc = subprocess.run(
            ["cmd", "/c", "mklink", "/J", str(dst), str(src)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=30.0,
        )
        if proc.returncode == 0 and dst.exists():
            return "junction"
        shutil.copytree(src, dst)
        return "copy"
    os.symlink(src, dst, target_is_directory=True)
    return "symlink"


def prepare_isolated_moon_home(host_moon_home: Path, iso_home: Path) -> dict[str, Any]:
    """Create a fresh zero-cache MOON_HOME exposing only toolchain directories."""
    _require(host_moon_home.is_dir(), f"host MOON_HOME does not exist: {host_moon_home}")
    iso_home.mkdir(parents=True, exist_ok=True)
    linked: dict[str, str] = {}
    for sub in TOOLCHAIN_SUBDIRS:
        src = host_moon_home / sub
        if src.is_dir():
            dst = iso_home / sub
            _require(not dst.exists(), f"isolated MOON_HOME target already exists: {dst}")
            linked[sub] = _link_or_copy_dir(src, dst)
    _require("bin" in linked and "lib" in linked, f"host MOON_HOME missing bin/ or lib/: {host_moon_home}")
    validate_isolated_moon_home_clean(iso_home)
    return {"iso_home": str(iso_home), "linked": linked}


def validate_isolated_moon_home_clean(iso_home: Path) -> None:
    """Verify isolated MOON_HOME has zero pre-existing registry cache or credentials."""
    reg_dir = iso_home / "registry"
    try:
        reg_st = os.lstat(reg_dir)
    except FileNotFoundError:
        reg_st = None
    if reg_st is not None:
        if _stat_is_symlink_or_reparse(reg_st, reg_dir):
            raise RuntimeError(
                f"isolated MOON_HOME registry path must not be a symlink or reparse point: {reg_dir}"
            )
        _require(stat.S_ISDIR(reg_st.st_mode), f"isolated MOON_HOME registry path is not a directory: {reg_dir}")
        entries = list(reg_dir.rglob("*"))
        _require(
            len(entries) == 0,
            f"isolated MOON_HOME contains pre-existing registry cache entries: {entries[:5]}",
        )
    for child in iso_home.iterdir():
        if child.name.lower().startswith("credentials"):
            raise RuntimeError(
                f"isolated MOON_HOME must not contain credentials file: {child.name}"
            )


def ensure_no_moon_work_ancestor(consumer_dir: Path) -> None:
    """Ensure no moon.work exists in or above consumer_dir in --registry mode."""
    cur = consumer_dir.resolve()
    while True:
        candidate = cur / "moon.work"
        if candidate.exists() or candidate.is_symlink():
            raise RuntimeError(
                f"forbidden moon.work found in --registry consumer path hierarchy: {candidate}"
            )
        if cur.parent == cur:
            break
        cur = cur.parent


def verify_dir_matches_zip_bytes(
    installed_dir: Path,
    zip_path: Path,
    *,
    label: str,
    trusted_root: Path | None = None,
) -> dict[str, Any]:
    """Verify unpacked package directory matches ZIP archive entries byte-for-byte."""
    if trusted_root is not None:
        validate_no_symlink_subpath(trusted_root, installed_dir, expect_dir=True, label=label)
    else:
        try:
            inst_st = os.lstat(installed_dir)
        except OSError as exc:
            raise RuntimeError(f"{label}: installed package directory missing: {installed_dir} ({exc})") from exc
        if _stat_is_symlink_or_reparse(inst_st, installed_dir):
            raise RuntimeError(
                f"{label}: installed package directory is a forbidden symlink or reparse point: {installed_dir}"
            )
        _require(
            stat.S_ISDIR(inst_st.st_mode),
            f"{label}: installed package path is not a directory: {installed_dir}",
        )
    try:
        zip_st = os.lstat(zip_path)
    except OSError as exc:
        raise RuntimeError(f"{label}: ZIP archive missing: {zip_path} ({exc})") from exc
    if _stat_is_symlink_or_reparse(zip_st, zip_path):
        raise RuntimeError(f"{label}: ZIP archive path is a forbidden symlink or reparse point: {zip_path}")
    _require(stat.S_ISREG(zip_st.st_mode), f"{label}: ZIP archive is not a regular file: {zip_path}")

    zip_files: dict[str, str] = {}
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            name = info.filename.replace("\\", "/")
            if info.is_dir() or name.endswith("/"):
                continue
            mode_bits = (info.external_attr >> 16) & 0xFFFF
            _require(
                not stat.S_ISLNK(mode_bits),
                f"{label}: ZIP contains forbidden symlink entry: {name}",
            )
            norm = name.lstrip("./")
            _require(norm not in zip_files, f"{label}: duplicate ZIP entry: {norm}")
            zip_files[norm] = sha256_bytes(zf.read(info.filename))

    _require(len(zip_files) > 0, f"{label}: ZIP archive contains zero regular files")

    def _raise_walk_error(exc: OSError) -> None:
        raise RuntimeError(f"{label}: directory walk error at {exc.filename}: {exc}") from exc

    dir_files: dict[str, str] = {}
    for root_str, dirnames, filenames in os.walk(
        installed_dir,
        followlinks=False,
        onerror=_raise_walk_error,
    ):
        root_p = Path(root_str)
        for d in dirnames:
            dp = root_p / d
            try:
                dst = os.lstat(dp)
            except OSError as exc:
                raise RuntimeError(f"{label}: failed to lstat dir {dp}: {exc}") from exc
            if _stat_is_symlink_or_reparse(dst, dp):
                raise RuntimeError(f"{label}: installed directory contains forbidden symlink dir: {dp}")
            _require(stat.S_ISDIR(dst.st_mode), f"{label}: non-directory entry in dirnames: {dp}")
        for f in filenames:
            fp = root_p / f
            try:
                fst = os.lstat(fp)
            except OSError as exc:
                raise RuntimeError(f"{label}: failed to lstat file {fp}: {exc}") from exc
            if _stat_is_symlink_or_reparse(fst, fp):
                raise RuntimeError(f"{label}: installed directory contains forbidden symlink file: {fp}")
            if not stat.S_ISREG(fst.st_mode):
                raise RuntimeError(f"{label}: installed directory contains non-regular file: {fp}")
            rel = fp.relative_to(installed_dir).as_posix()
            digest, _ = sha256_file(fp)
            dir_files[rel] = digest

    zip_set = set(zip_files.keys())
    dir_set = set(dir_files.keys())
    missing = sorted(zip_set - dir_set)
    extra = sorted(dir_set - zip_set)
    if missing:
        raise RuntimeError(f"{label}: installed directory missing ZIP files: {missing[:10]}")
    if extra:
        raise RuntimeError(f"{label}: installed directory has unexpected extra files: {extra[:10]}")

    mismatched = sorted(rel for rel in zip_set if zip_files[rel] != dir_files[rel])
    if mismatched:
        raise RuntimeError(
            f"{label}: byte-for-byte SHA-256 mismatch between installed dir and ZIP: {mismatched[:10]}"
        )
    return {"verified_files": len(zip_files)}


def verify_registry_index_record(
    index_path: Path,
    *,
    expected_version: str,
    expected_zip_sha256: str,
) -> dict[str, Any]:
    """Verify mooncakes.io registry index JSONL entry matches version, license, and ZIP SHA-256."""
    _require(index_path.is_file(), f"registry index file missing: {index_path}")
    matched: list[dict[str, Any]] = []
    for lineno, raw_line in enumerate(index_path.read_text(encoding="utf-8").splitlines(), start=1):
        line = raw_line.strip()
        if not line:
            continue
        try:
            rec = json.loads(line)
        except json.JSONDecodeError as exc:
            raise RuntimeError(f"invalid JSON in {index_path}:{lineno}: {exc}") from exc
        if isinstance(rec, dict) and rec.get("version") == expected_version:
            matched.append(rec)

    _require(
        len(matched) == 1,
        f"expected exactly 1 index record for {EXPECTED_MODULE_NAME}@{expected_version}, found {len(matched)}",
    )
    rec = matched[0]
    _require(
        rec.get("name") == EXPECTED_MODULE_NAME,
        f"registry index name mismatch: got {rec.get('name')!r}, expected {EXPECTED_MODULE_NAME!r}",
    )
    _require(
        rec.get("yanked") is False,
        f"registry index version {expected_version} is yanked (yanked={rec.get('yanked')!r})",
    )
    _require(
        rec.get("license") == EXPECTED_LICENSE,
        f"registry index license mismatch: got {rec.get('license')!r}, expected {EXPECTED_LICENSE!r}",
    )
    checksum = rec.get("checksum")
    _require(
        isinstance(checksum, str) and checksum.lower() == expected_zip_sha256.lower(),
        f"registry index checksum {checksum!r} != downloaded ZIP SHA-256 {expected_zip_sha256!r}",
    )
    return {
        "version": expected_version,
        "checksum": checksum.lower(),
        "created_at": rec.get("created_at"),
        "license": rec.get("license"),
        "yanked": rec.get("yanked"),
    }


def build_multi_package_probe_mbt(expected_version: str) -> str:
    return f'''///|
fn main {{
  // 1. Root facade: vet_json + export_json
  let schema = "#S: {{ name: string, port: int & >=1 & <=65535 | *8080 }}\\nsvc: #S\\n"
  match @cuesmith.vet_json(schema, "{{\\"svc\\":{{\\"name\\":\\"api\\"}}}}") {{
    Ok(v) => {{
      let formatted = @cuesmith.format_value(v)
      println("PROBE_VET_HAS_API=" + formatted.contains("name: \\"api\\"").to_string())
      println("PROBE_VET_HAS_PORT=" + formatted.contains("port: 8080").to_string())
    }}
    Err(errs) => println("ERROR: vet failed: " + errs[0].format())
  }}
  match @cuesmith.export_json([schema, "svc: {{ name: \\"api\\" }}\\n"], indent=0) {{
    Ok(js) => println("PROBE_EXPORT_JSON=" + js.trim().to_owned())
    Err(errs) => println("ERROR: export_json failed: " + errs[0].format())
  }}

  // 2. modsys: in-memory module + Mermaid & JSON dep graph
  let mod_files : Array[(String, String)] = [
    ("cue.mod/module.cue", "module: \\"example.com/probe@v0\\"\\n"),
    ("lib/lib.cue", "package lib\\nv: 42\\n"),
    ("app/a.cue", "package app\\nimport \\"example.com/probe/lib\\"\\nout: lib.v\\n"),
  ]
  match @cuesmith.dep_graph_memory(mod_files, target_dir="app") {{
    Ok(g) => {{
      let mmd = @cuesmith.format_dep_graph_mermaid(g)
      let gjson = @cuesmith.format_dep_graph_json(g, indent=0)
      let _mfs = @modsys.MemoryFs::from_files(mod_files)
      println("PROBE_GRAPH_HAS_LIB=" + mmd.contains("example.com/probe/lib").to_string())
      println("PROBE_GRAPH_JSON=" + gjson.trim().to_owned())
    }}
    Err(errs) => println("ERROR: graph failed: " + errs[0].format())
  }}

  // 3. compat: breaking diff + SARIF 2.1.0
  match @cuesmith.diff_schema("a: int\\n", "a: string\\n") {{
    Ok(rep) => {{
      let sarif = @compat.format_sarif(rep, indent=0)
      println("PROBE_COMPAT_BREAKING=" + rep.breaking_count.to_string())
      println("PROBE_SARIF_JSON=" + sarif.trim().to_owned())
    }}
    Err(errs) => println("ERROR: compat failed: " + errs[0].format())
  }}

  // 4. trim: equivalence self-proof
  let trim_src = "#C: {{ a: int | *1 }}\\nx: #C & {{ a: 1 }}\\n"
  match @trim.trim_source(trim_src) {{
    Ok(tr) => println("PROBE_TRIM_VERIFIED=" + (tr.changed && tr.proof_verified).to_string())
    Err(errs) => println("ERROR: trim failed: " + errs[0].format())
  }}

  // 5. lsp: initialize + didOpen + hover over pure JSON-RPC
  let srv = @lsp.LspServer::new()
  let init_req = "{{\\"jsonrpc\\":\\"2.0\\",\\"id\\":1,\\"method\\":\\"initialize\\",\\"params\\":{{}}}}"
  let init_out = srv.handle_json(init_req)
  if init_out.is_empty() {{
    println("ERROR: lsp initialize returned no response")
  }} else {{
    println("PROBE_LSP_INIT_JSON=" + init_out[0].trim().to_owned())
  }}
  let _ = srv.handle_json("{{\\"jsonrpc\\":\\"2.0\\",\\"method\\":\\"initialized\\",\\"params\\":{{}}}}")
  let open_req = "{{\\"jsonrpc\\":\\"2.0\\",\\"method\\":\\"textDocument/didOpen\\",\\"params\\":{{\\"textDocument\\":{{\\"uri\\":\\"inmemory:///probe.cue\\",\\"languageId\\":\\"cue\\",\\"version\\":1,\\"text\\":\\"// Service port\\\\nport: int | *8080\\\\n\\"}}}}}}"
  let _ = srv.handle_json(open_req)
  let hover_req = "{{\\"jsonrpc\\":\\"2.0\\",\\"id\\":2,\\"method\\":\\"textDocument/hover\\",\\"params\\":{{\\"textDocument\\":{{\\"uri\\":\\"inmemory:///probe.cue\\"}},\\"position\\":{{\\"line\\":1,\\"character\\":1}}}}}}"
  let hover_out = srv.handle_json(hover_req)
  if hover_out.is_empty() {{
    println("ERROR: lsp hover returned no response")
  }} else {{
    println("PROBE_LSP_HOVER_JSON=" + hover_out[0].trim().to_owned())
  }}

  // 6. cli: version output matches expected_version
  let stdout_buf = StringBuilder()
  let io : @cli.CliIo = {{
    read_file: fn(_, _) {{ Err(NotFound("unused")) }},
    write_file_atomic: fn(_, _) {{ Err(IoFailure("unused")) }},
    read_stdin: fn(_) {{ Ok("") }},
    write_stdout: fn(s) {{ stdout_buf.write_string(s); Ok(()) }},
    write_stderr: fn(_) {{ Ok(()) }},
  }}
  let rc = @cli.run_cli(["version"], io)
  let ver_line = stdout_buf.to_string().trim().to_owned()
  println("PROBE_CLI_RC=" + rc.to_string())
  println("PROBE_CLI_VER=" + ver_line)
  if ver_line != "cuesmith {expected_version}" {{
    println("ERROR: unexpected CLI version: " + ver_line)
  }}
  println("VERIFY_CONSUMER_PROBE_OK")
}}
'''


EXPECTED_PROBE_KEYS: frozenset[str] = frozenset(
    {
        "PROBE_VET_HAS_API",
        "PROBE_VET_HAS_PORT",
        "PROBE_EXPORT_JSON",
        "PROBE_GRAPH_HAS_LIB",
        "PROBE_GRAPH_JSON",
        "PROBE_COMPAT_BREAKING",
        "PROBE_SARIF_JSON",
        "PROBE_TRIM_VERIFIED",
        "PROBE_LSP_INIT_JSON",
        "PROBE_LSP_HOVER_JSON",
        "PROBE_CLI_RC",
        "PROBE_CLI_VER",
    }
)


def validate_probe_stdout(stdout: str, *, expected_version: str, label: str) -> None:
    _require("ERROR:" not in stdout, f"{label}: probe emitted ERROR:\n{stdout}")
    lines = [line.strip() for line in stdout.replace("\r\n", "\n").splitlines() if line.strip()]
    _require(bool(lines), f"{label}: probe produced empty stdout")
    _require(
        lines[-1] == "VERIFY_CONSUMER_PROBE_OK",
        f"{label}: probe stdout missing final sentinel VERIFY_CONSUMER_PROBE_OK:\n{stdout}",
    )
    fields: dict[str, str] = {}
    for line in lines[:-1]:
        _require(
            line != "VERIFY_CONSUMER_PROBE_OK",
            f"{label}: duplicate VERIFY_CONSUMER_PROBE_OK sentinel",
        )
        _require("=" in line, f"{label}: malformed probe stdout line (expected KEY=VALUE): {line!r}")
        key, val = line.split("=", 1)
        _require(key not in fields, f"{label}: duplicate probe key {key!r}")
        fields[key] = val

    missing_keys = sorted(EXPECTED_PROBE_KEYS - set(fields.keys()))
    extra_keys = sorted(set(fields.keys()) - EXPECTED_PROBE_KEYS)
    _require(not missing_keys, f"{label}: missing probe keys: {missing_keys}")
    _require(not extra_keys, f"{label}: unexpected probe keys: {extra_keys}")

    exact_scalars = {
        "PROBE_VET_HAS_API": "true",
        "PROBE_VET_HAS_PORT": "true",
        "PROBE_GRAPH_HAS_LIB": "true",
        "PROBE_COMPAT_BREAKING": "1",
        "PROBE_TRIM_VERIFIED": "true",
        "PROBE_CLI_RC": "0",
        "PROBE_CLI_VER": f"cuesmith {expected_version}",
    }
    for k, expected_v in exact_scalars.items():
        actual_v = fields[k]
        _require(
            actual_v == expected_v,
            f"{label}: {k} mismatch: got {actual_v!r}, expected {expected_v!r}",
        )

    def _parse_json_field(key: str) -> dict[str, Any]:
        raw = fields[key]
        try:
            obj = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise RuntimeError(f"{label}: {key} is not valid JSON ({exc}): {raw!r}") from exc
        _require(isinstance(obj, dict), f"{label}: {key} JSON root must be an object: {obj!r}")
        return obj

    # 1. export_json semantic validation
    exp_obj = _parse_json_field("PROBE_EXPORT_JSON")
    _require(
        exp_obj == {"svc": {"name": "api", "port": 8080}},
        f"{label}: PROBE_EXPORT_JSON mismatch: {exp_obj!r}",
    )

    # 2. modsys dependency graph JSON validation
    graph_obj = _parse_json_field("PROBE_GRAPH_JSON")
    node_ids = {n.get("id") for n in graph_obj.get("nodes", []) if isinstance(n, dict)}
    edges = {
        (e.get("from"), e.get("to"))
        for e in graph_obj.get("edges", [])
        if isinstance(e, dict)
    }
    _require(
        "example.com/probe/app" in node_ids
        and "example.com/probe/lib" in node_ids
        and ("example.com/probe/app", "example.com/probe/lib") in edges,
        f"{label}: PROBE_GRAPH_JSON missing expected node/edge: nodes={sorted(str(x) for x in node_ids)}, edges={sorted(edges)}",
    )

    # 3. compat SARIF 2.1.0 validation
    sarif_obj = _parse_json_field("PROBE_SARIF_JSON")
    _require(sarif_obj.get("version") == "2.1.0", f"{label}: PROBE_SARIF_JSON version != 2.1.0")
    runs = sarif_obj.get("runs")
    _require(isinstance(runs, list) and len(runs) == 1, f"{label}: PROBE_SARIF_JSON expected 1 run")
    driver = runs[0].get("tool", {}).get("driver", {})
    _require(
        driver.get("name") == "CueSmith" and driver.get("version") == expected_version,
        f"{label}: PROBE_SARIF_JSON driver mismatch: {driver!r}",
    )
    results = runs[0].get("results", [])
    _require(
        isinstance(results, list) and len(results) == 1 and results[0].get("level") == "error",
        f"{label}: PROBE_SARIF_JSON expected 1 error result: {results!r}",
    )

    # 4. LSP initialize response validation
    lsp_init = _parse_json_field("PROBE_LSP_INIT_JSON")
    init_res = lsp_init.get("result")
    _require(isinstance(init_res, dict), f"{label}: PROBE_LSP_INIT_JSON missing result object: {lsp_init!r}")
    srv_info = init_res.get("serverInfo")
    _require(
        isinstance(srv_info, dict)
        and srv_info.get("name") == "cuesmith-lsp"
        and srv_info.get("version") == expected_version,
        f"{label}: PROBE_LSP_INIT_JSON serverInfo mismatch: {srv_info!r}",
    )
    caps = init_res.get("capabilities")
    _require(
        isinstance(caps, dict) and caps.get("hoverProvider") is True,
        f"{label}: PROBE_LSP_INIT_JSON missing hoverProvider=true: {caps!r}",
    )

    # 5. LSP hover response validation
    lsp_hover = _parse_json_field("PROBE_LSP_HOVER_JSON")
    hover_res = lsp_hover.get("result")
    _require(isinstance(hover_res, dict), f"{label}: PROBE_LSP_HOVER_JSON missing result object: {lsp_hover!r}")
    contents = hover_res.get("contents")
    hover_val = contents.get("value", "") if isinstance(contents, dict) else ""
    _require(
        isinstance(hover_val, str) and "port" in hover_val and "8080" in hover_val and "Service port" in hover_val,
        f"{label}: PROBE_LSP_HOVER_JSON hover contents mismatch: {hover_res!r}",
    )


def _write_consumer_probe_files(consumer_dir: Path, expected_version: str) -> None:
    (consumer_dir / "moon.pkg").write_text(
        f'import {{\n'
        f'  "{EXPECTED_MODULE_NAME}",\n'
        f'  "{EXPECTED_MODULE_NAME}/modsys",\n'
        f'  "{EXPECTED_MODULE_NAME}/compat",\n'
        f'  "{EXPECTED_MODULE_NAME}/trim",\n'
        f'  "{EXPECTED_MODULE_NAME}/lsp",\n'
        f'  "{EXPECTED_MODULE_NAME}/cli",\n'
        f'}}\n\n'
        f'pkgtype(kind: "executable")\n',
        encoding="utf-8",
        newline="\n",
    )
    (consumer_dir / "main.mbt").write_text(
        build_multi_package_probe_mbt(expected_version),
        encoding="utf-8",
        newline="\n",
    )


def _run_consumer_targets(
    consumer_dir: Path,
    *,
    expected_version: str,
    targets: tuple[str, ...],
    env: dict[str, str],
    mode_label: str,
) -> list[str]:
    verified: list[str] = []
    for target in targets:
        chk = _run_cmd(
            ["moon", "check", "--deny-warn", "--target", target, "."],
            cwd=consumer_dir,
            env=env,
            timeout=240.0,
        )
        _require(
            chk.returncode == 0,
            f"{mode_label}: `moon check --deny-warn --target {target} .` failed ({chk.returncode}):\n"
            f"{chk.stdout}\n{chk.stderr}",
        )
        run = _run_cmd(
            ["moon", "run", "--target", target, "."],
            cwd=consumer_dir,
            env=env,
            timeout=240.0,
        )
        _require(
            run.returncode == 0,
            f"{mode_label}: `moon run --target {target} .` failed ({run.returncode}):\n"
            f"{run.stdout}\n{run.stderr}",
        )
        validate_probe_stdout(
            run.stdout,
            expected_version=expected_version,
            label=f"{mode_label}[{target}]",
        )
        verified.append(target)
    return verified


def run_candidate_mode(
    root: Path,
    *,
    zip_override: Path | None,
    targets: tuple[str, ...],
) -> dict[str, Any]:
    t0 = time.monotonic()
    version = read_moon_mod_version(root)
    with tempfile.TemporaryDirectory(prefix="cuesmith_cand_consumer_") as td:
        tmp = Path(td)
        if zip_override is not None:
            cand_zip = zip_override.resolve()
            _require(cand_zip.is_file(), f"candidate ZIP not found: {cand_zip}")
            listed_files = None
            expected_notice = (root / "NOTICE").read_bytes() if (root / "NOTICE").is_file() else None
        else:
            clean_src = tmp / "clean_src"
            clean_src.mkdir(parents=True, exist_ok=True)
            arc_proc = subprocess.run(
                ["git", "archive", "--format=tar", "HEAD"],
                cwd=str(root),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                timeout=60.0,
            )
            _require(
                arc_proc.returncode == 0,
                f"git archive HEAD failed: {arc_proc.stderr.decode('utf-8', 'replace')}",
            )
            safe_extract_tar(arc_proc.stdout, clean_src, label="git archive HEAD")
            version = read_moon_mod_version(clean_src)
            expected_notice = (clean_src / "NOTICE").read_bytes() if (clean_src / "NOTICE").is_file() else None

            target_dir = tmp / "pkg_target"
            list_proc = _run_cmd(
                ["moon", "package", "--list", "--target-dir", str(target_dir)],
                cwd=clean_src,
            )
            _require(
                list_proc.returncode == 0,
                f"moon package --list failed ({list_proc.returncode}):\n{list_proc.stdout}\n{list_proc.stderr}",
            )
            listed_files = parse_moon_package_list(list_proc.stdout + "\n" + list_proc.stderr)
            pkg_proc = _run_cmd(
                ["moon", "package", "--target-dir", str(target_dir)],
                cwd=clean_src,
            )
            _require(
                pkg_proc.returncode == 0,
                f"moon package failed ({pkg_proc.returncode}):\n{pkg_proc.stdout}\n{pkg_proc.stderr}",
            )
            owner, pkg = EXPECTED_MODULE_NAME.split("/", 1)
            cand_zip = target_dir / "publish" / f"{owner}-{pkg}-{version}.zip"
            _require(cand_zip.is_file(), f"candidate ZIP not produced at {cand_zip}")

        audit_res = AuditSectionResult(name="candidate_zip_audit")
        audit_mooncakes_zip(
            cand_zip,
            listed_files=listed_files,
            res=audit_res,
            expected_notice_bytes=expected_notice,
            expected_version=version,
        )
        _require(
            audit_res.passed,
            f"candidate ZIP failed audit_mooncakes_zip: {audit_res.errors}",
        )
        zip_sha, zip_bytes = sha256_file(cand_zip)

        pkg_src = tmp / "pkg_src"
        consumer = tmp / "consumer"
        pkg_src.mkdir(parents=True, exist_ok=True)
        consumer.mkdir(parents=True, exist_ok=True)
        safe_extract_zip(cand_zip, pkg_src)
        parity = verify_dir_matches_zip_bytes(
            pkg_src,
            cand_zip,
            label="candidate",
            trusted_root=tmp,
        )

        (consumer / "moon.work").write_text(
            'members = [\n  ".",\n  "../pkg_src",\n]\n',
            encoding="utf-8",
            newline="\n",
        )
        (consumer / "moon.mod").write_text(
            f'name = "verify/cuesmith_candidate_consumer"\n\n'
            f'version = "0.1.0"\n\n'
            f'import {{\n  "{EXPECTED_MODULE_NAME}@{version}",\n}}\n',
            encoding="utf-8",
            newline="\n",
        )
        _write_consumer_probe_files(consumer, version)

        verified_targets = _run_consumer_targets(
            consumer,
            expected_version=version,
            targets=targets,
            env=os.environ.copy(),
            mode_label="candidate",
        )
        return {
            "ok": True,
            "mode": "candidate",
            "version": version,
            "zip_sha256": zip_sha,
            "zip_bytes": zip_bytes,
            "verified_files": parity["verified_files"],
            "targets": verified_targets,
            "elapsed_seconds": round(time.monotonic() - t0, 3),
        }


def run_registry_mode(
    *,
    version: str,
    expected_zip: Path | None,
    targets: tuple[str, ...],
) -> dict[str, Any]:
    _require(bool(SEMVER_RE.match(version)), f"invalid SemVer version: {version!r}")
    t0 = time.monotonic()
    host_moon_home = resolve_host_moon_home()

    expected_zip_sha: str | None = None
    if expected_zip is not None:
        ez = expected_zip.resolve()
        _require(ez.is_file(), f"--expected-zip not found: {ez}")
        expected_zip_sha, _ = sha256_file(ez)

    with tempfile.TemporaryDirectory(prefix="cuesmith_reg_consumer_") as td:
        tmp = Path(td)
        iso_home = tmp / "moon_home"
        consumer = tmp / "consumer"
        consumer.mkdir(parents=True, exist_ok=True)

        iso_info = prepare_isolated_moon_home(host_moon_home, iso_home)
        ensure_no_moon_work_ancestor(consumer)

        env = os.environ.copy()
        env["MOON_HOME"] = str(iso_home)
        env["PATH"] = str(iso_home / "bin") + os.pathsep + env.get("PATH", "")

        (consumer / "moon.mod").write_text(
            'name = "verify/cuesmith_registry_consumer"\n\nversion = "0.1.0"\n',
            encoding="utf-8",
            newline="\n",
        )
        _write_consumer_probe_files(consumer, version)

        add_proc = _run_cmd(
            ["moon", "add", f"{EXPECTED_MODULE_NAME}@{version}"],
            cwd=consumer,
            env=env,
            timeout=240.0,
        )
        _require(
            add_proc.returncode == 0,
            f"registry: `moon add {EXPECTED_MODULE_NAME}@{version}` failed ({add_proc.returncode}):\n"
            f"{add_proc.stdout}\n{add_proc.stderr}",
        )

        # Re-assert no moon.work was created anywhere
        ensure_no_moon_work_ancestor(consumer)

        # Verify consumer moon.mod pins the exact requested version
        mod_text = (consumer / "moon.mod").read_text(encoding="utf-8")
        _require(
            f'"{EXPECTED_MODULE_NAME}@{version}"' in mod_text,
            f"registry: consumer moon.mod does not pin {EXPECTED_MODULE_NAME}@{version}:\n{mod_text}",
        )

        # Locate downloaded registry ZIP & index inside our isolated MOON_HOME
        owner, pkg = EXPECTED_MODULE_NAME.split("/", 1)
        reg_root = iso_home / "registry"
        reg_zip = reg_root / "cache" / owner / pkg / f"{version}.zip"
        reg_index = reg_root / "index" / "user" / owner / f"{pkg}.index"
        installed_dir = consumer / ".mooncakes" / owner / pkg

        # Validate every segment below iso_home/registry and consumer via lstat()
        # (while keeping allowed toolchain junctions/symlinks on iso_home/{bin,include,lib,share}).
        validate_no_symlink_subpath(iso_home, reg_root, expect_dir=True, label="registry")
        validate_no_symlink_subpath(reg_root, reg_zip, expect_dir=False, label="registry")
        validate_no_symlink_subpath(reg_root, reg_index, expect_dir=False, label="registry")
        zip_sha, zip_bytes = sha256_file(reg_zip)

        if expected_zip_sha is not None:
            _require(
                zip_sha == expected_zip_sha,
                f"registry: downloaded ZIP SHA-256 {zip_sha} != expected candidate ZIP SHA-256 {expected_zip_sha}",
            )

        index_info = verify_registry_index_record(
            reg_index,
            expected_version=version,
            expected_zip_sha256=zip_sha,
        )

        audit_res = AuditSectionResult(name="registry_zip_audit")
        audit_mooncakes_zip(
            reg_zip,
            listed_files=None,
            res=audit_res,
            expected_notice_bytes=None,
            expected_version=version,
        )
        _require(
            audit_res.passed,
            f"registry: downloaded ZIP failed audit_mooncakes_zip: {audit_res.errors}",
        )

        parity = verify_dir_matches_zip_bytes(
            installed_dir,
            reg_zip,
            label="registry",
            trusted_root=consumer,
        )

        verified_targets = _run_consumer_targets(
            consumer,
            expected_version=version,
            targets=targets,
            env=env,
            mode_label="registry",
        )
        return {
            "ok": True,
            "mode": "registry",
            "module": EXPECTED_MODULE_NAME,
            "version": version,
            "zip_sha256": zip_sha,
            "zip_bytes": zip_bytes,
            "index": index_info,
            "verified_files": parity["verified_files"],
            "targets": verified_targets,
            "isolated_moon_home_links": iso_info["linked"],
            "elapsed_seconds": round(time.monotonic() - t0, 3),
        }


def _expect_raises(fn, label: str, expected_substr: str) -> None:
    try:
        fn()
    except Exception as exc:
        msg = str(exc)
        if expected_substr not in msg:
            raise RuntimeError(
                f"self-test [{label}]: expected {expected_substr!r} in error, got: {msg!r}"
            ) from exc
        return
    raise RuntimeError(f"self-test [{label}]: unexpectedly succeeded without raising")


def run_self_tests() -> int:
    with tempfile.TemporaryDirectory(prefix="cuesmith_reg_st_") as td:
        tmp = Path(td)

        # 1. Byte-for-byte installed-dir vs ZIP checks (pass, missing, extra, modified)
        sample_zip = tmp / "sample.zip"
        with zipfile.ZipFile(sample_zip, "w") as zf:
            for name, payload in (
                ("moon.mod", b'name = "BigSaltyMan/cuesmith"\nversion = "0.3.4"\n'),
                ("cuesmith.mbt", b"pub fn id(x : Int) -> Int { x }\n"),
                ("LICENSE", b"Apache-2.0\n"),
            ):
                zi = zipfile.ZipInfo(name)
                zi.external_attr = (stat.S_IFREG | 0o644) << 16
                zf.writestr(zi, payload)
        sample_sha, _ = sha256_file(sample_zip)

        unpacked = tmp / "unpacked"
        unpacked.mkdir()
        safe_extract_zip(sample_zip, unpacked)
        res_ok = verify_dir_matches_zip_bytes(unpacked, sample_zip, label="st")
        _require(res_ok["verified_files"] == 3, f"expected 3 verified files: {res_ok}")

        # 1a. Missing file
        (unpacked / "LICENSE").unlink()
        _expect_raises(
            lambda: verify_dir_matches_zip_bytes(unpacked, sample_zip, label="st"),
            "missing installed file",
            "missing ZIP files",
        )
        (unpacked / "LICENSE").write_bytes(b"Apache-2.0\n")

        # 1b. Extra file
        (unpacked / "rogue.mbt").write_bytes(b"// rogue\n")
        _expect_raises(
            lambda: verify_dir_matches_zip_bytes(unpacked, sample_zip, label="st"),
            "extra installed file",
            "unexpected extra files",
        )
        (unpacked / "rogue.mbt").unlink()

        # 1c. 1-byte tampered file
        (unpacked / "cuesmith.mbt").write_bytes(b"pub fn id(x : Int) -> Int { x + 1 }\n")
        _expect_raises(
            lambda: verify_dir_matches_zip_bytes(unpacked, sample_zip, label="st"),
            "tampered installed file",
            "SHA-256 mismatch",
        )
        (unpacked / "cuesmith.mbt").write_bytes(b"pub fn id(x : Int) -> Int { x }\n")

        # 1d. Root symlink/junction on installed_dir itself & intermediate ancestor symlink/junction
        link_root = tmp / "link_root_pkg"
        link_kind = _link_or_copy_dir(unpacked, link_root)
        if link_kind in ("junction", "symlink"):
            _expect_raises(
                lambda: verify_dir_matches_zip_bytes(link_root, sample_zip, label="st"),
                "root symlink/junction on installed_dir",
                "forbidden symlink or reparse point",
            )
            _expect_raises(
                lambda: verify_dir_matches_zip_bytes(
                    link_root,
                    sample_zip,
                    label="st",
                    trusted_root=tmp,
                ),
                "trusted_root root symlink/junction on installed_dir",
                "forbidden symlink or reparse point",
            )

            # Intermediate ancestor symlink/junction (e.g. consumer/.mooncakes/BigSaltyMan -> target)
            anc_consumer = tmp / "anc_consumer"
            anc_real = tmp / "anc_real_owner"
            (anc_real / "cuesmith").mkdir(parents=True)
            safe_extract_zip(sample_zip, anc_real / "cuesmith")
            (anc_consumer / ".mooncakes").mkdir(parents=True)
            _link_or_copy_dir(anc_real, anc_consumer / ".mooncakes" / "BigSaltyMan")
            _expect_raises(
                lambda: verify_dir_matches_zip_bytes(
                    anc_consumer / ".mooncakes" / "BigSaltyMan" / "cuesmith",
                    sample_zip,
                    label="st",
                    trusted_root=anc_consumer,
                ),
                "intermediate ancestor symlink/junction",
                "forbidden symlink or reparse point",
            )

            # Inner symlink/junction directory inside installed_dir
            inner_target = tmp / "inner_target"
            inner_target.mkdir()
            inner_link = unpacked / "linked_sub"
            _link_or_copy_dir(inner_target, inner_link)
            try:
                _expect_raises(
                    lambda: verify_dir_matches_zip_bytes(unpacked, sample_zip, label="st"),
                    "inner symlink/junction dir",
                    "forbidden symlink dir",
                )
            finally:
                if os.name == "nt":
                    os.rmdir(inner_link)
                else:
                    inner_link.unlink()

        # 1e. os.walk onerror propagation (never silently skips unreadable subdirs)
        real_walk = os.walk

        def _failing_walk(top, topdown=True, onerror=None, followlinks=False):
            if onerror is not None:
                onerror(PermissionError(13, "Permission denied", str(Path(top) / "secret")))
            return iter(())

        os.walk = _failing_walk  # type: ignore[assignment]
        try:
            _expect_raises(
                lambda: verify_dir_matches_zip_bytes(unpacked, sample_zip, label="st"),
                "os.walk onerror propagated",
                "directory walk error",
            )
        finally:
            os.walk = real_walk  # type: ignore[assignment]

        # 1f. Non-regular file (FIFO/special) rejected via lstat before open in sha256_file
        real_lstat = os.lstat

        class _FakeFifoStat:
            st_mode = stat.S_IFIFO | 0o600
            st_file_attributes = 0

        def _fifo_lstat(p):
            if Path(p) == unpacked / "LICENSE":
                return _FakeFifoStat()
            return real_lstat(p)

        os.lstat = _fifo_lstat  # type: ignore[assignment]
        try:
            _expect_raises(
                lambda: sha256_file(unpacked / "LICENSE"),
                "sha256_file rejects non-regular FIFO",
                "non-regular file",
            )
            _expect_raises(
                lambda: verify_dir_matches_zip_bytes(unpacked, sample_zip, label="st"),
                "verify_dir rejects non-regular file",
                "non-regular file",
            )
        finally:
            os.lstat = real_lstat  # type: ignore[assignment]

        # 2. Registry index checks (pass, checksum mismatch, yanked, wrong license, missing version)
        idx = tmp / "cuesmith.index"
        good_rec = {
            "name": EXPECTED_MODULE_NAME,
            "version": "0.3.4",
            "license": EXPECTED_LICENSE,
            "yanked": False,
            "checksum": sample_sha,
            "created_at": "2026-12-16T00:00:00Z",
        }
        idx.write_text(json.dumps(good_rec) + "\n", encoding="utf-8")
        info = verify_registry_index_record(idx, expected_version="0.3.4", expected_zip_sha256=sample_sha)
        _require(info["checksum"] == sample_sha, f"unexpected index info: {info}")

        _expect_raises(
            lambda: verify_registry_index_record(idx, expected_version="0.3.4", expected_zip_sha256="0" * 64),
            "index checksum mismatch",
            "checksum",
        )
        idx.write_text(json.dumps({**good_rec, "yanked": True}) + "\n", encoding="utf-8")
        _expect_raises(
            lambda: verify_registry_index_record(idx, expected_version="0.3.4", expected_zip_sha256=sample_sha),
            "yanked version",
            "yanked",
        )
        idx.write_text(json.dumps({**good_rec, "license": "MIT"}) + "\n", encoding="utf-8")
        _expect_raises(
            lambda: verify_registry_index_record(idx, expected_version="0.3.4", expected_zip_sha256=sample_sha),
            "wrong license",
            "license mismatch",
        )
        _expect_raises(
            lambda: verify_registry_index_record(idx, expected_version="9.9.9", expected_zip_sha256=sample_sha),
            "missing version",
            "found 0",
        )

        # 3. Forbidden moon.work in --registry mode (direct and ancestor)
        reg_parent = tmp / "reg_parent"
        reg_child = reg_parent / "child"
        reg_child.mkdir(parents=True)
        ensure_no_moon_work_ancestor(reg_child)
        (reg_parent / "moon.work").write_text('members = ["."]\n', encoding="utf-8")
        _expect_raises(
            lambda: ensure_no_moon_work_ancestor(reg_child),
            "ancestor moon.work rejected",
            "forbidden moon.work",
        )

        # 4. Isolated MOON_HOME hygiene checks (pre-existing cache & leaked credentials)
        iso_test = tmp / "iso_home_check"
        iso_test.mkdir()
        validate_isolated_moon_home_clean(iso_test)
        (iso_test / "credentials.json").write_text("{}\n", encoding="utf-8")
        _expect_raises(
            lambda: validate_isolated_moon_home_clean(iso_test),
            "credentials leaked into isolated MOON_HOME",
            "credentials",
        )
        (iso_test / "credentials.json").unlink()
        (iso_test / "registry" / "cache").mkdir(parents=True)
        (iso_test / "registry" / "cache" / "stale.zip").write_bytes(b"zip")
        _expect_raises(
            lambda: validate_isolated_moon_home_clean(iso_test),
            "stale registry cache in isolated MOON_HOME",
            "pre-existing registry cache",
        )

        # 5. Probe stdout validator (positive & negative single-fault checks)
        good_fields = {
            "PROBE_VET_HAS_API": "true",
            "PROBE_VET_HAS_PORT": "true",
            "PROBE_EXPORT_JSON": json.dumps({"svc": {"name": "api", "port": 8080}}),
            "PROBE_GRAPH_HAS_LIB": "true",
            "PROBE_GRAPH_JSON": json.dumps(
                {
                    "nodes": [{"id": "example.com/probe/app"}, {"id": "example.com/probe/lib"}],
                    "edges": [{"from": "example.com/probe/app", "to": "example.com/probe/lib"}],
                }
            ),
            "PROBE_COMPAT_BREAKING": "1",
            "PROBE_SARIF_JSON": json.dumps(
                {
                    "version": "2.1.0",
                    "runs": [
                        {
                            "tool": {"driver": {"name": "CueSmith", "version": "0.3.4"}},
                            "results": [{"ruleId": "CS003", "level": "error"}],
                        }
                    ],
                }
            ),
            "PROBE_TRIM_VERIFIED": "true",
            "PROBE_LSP_INIT_JSON": json.dumps(
                {
                    "jsonrpc": "2.0",
                    "id": 1,
                    "result": {
                        "serverInfo": {"name": "cuesmith-lsp", "version": "0.3.4"},
                        "capabilities": {"hoverProvider": True},
                    },
                }
            ),
            "PROBE_LSP_HOVER_JSON": json.dumps(
                {
                    "jsonrpc": "2.0",
                    "id": 2,
                    "result": {
                        "contents": {
                            "kind": "markdown",
                            "value": "```cue\nport: int | *8080\n```\nService port",
                        }
                    },
                }
            ),
            "PROBE_CLI_RC": "0",
            "PROBE_CLI_VER": "cuesmith 0.3.4",
        }

        def _render_probe(overrides: dict[str, str] | None = None, extra_lines: list[str] | None = None) -> str:
            merged = dict(good_fields)
            if overrides:
                merged.update(overrides)
            rows = [f"{k}={v}" for k, v in merged.items()]
            if extra_lines:
                rows.extend(extra_lines)
            rows.append("VERIFY_CONSUMER_PROBE_OK")
            return "\n".join(rows) + "\n"

        good_out = _render_probe()
        validate_probe_stdout(good_out, expected_version="0.3.4", label="st")
        _expect_raises(
            lambda: validate_probe_stdout(good_out + "\nERROR: bad\n", expected_version="0.3.4", label="st"),
            "probe ERROR token",
            "emitted ERROR",
        )
        _expect_raises(
            lambda: validate_probe_stdout(
                _render_probe({"PROBE_CLI_VER": "cuesmith 0.3.3"}),
                expected_version="0.3.4",
                label="st",
            ),
            "probe CLI version mismatch",
            "PROBE_CLI_VER",
        )
        _expect_raises(
            lambda: validate_probe_stdout(
                _render_probe({"PROBE_COMPAT_BREAKING": "10"}),
                expected_version="0.3.4",
                label="st",
            ),
            "probe breaking count 10 rejected (no substring match)",
            "PROBE_COMPAT_BREAKING",
        )
        _expect_raises(
            lambda: validate_probe_stdout(
                _render_probe(extra_lines=["PROBE_CLI_RC=0"]),
                expected_version="0.3.4",
                label="st",
            ),
            "probe duplicate key rejected",
            "duplicate probe key",
        )
        _expect_raises(
            lambda: validate_probe_stdout(
                _render_probe({"PROBE_EXPORT_JSON": "{not-json"}),
                expected_version="0.3.4",
                label="st",
            ),
            "probe invalid export JSON rejected",
            "not valid JSON",
        )
        _expect_raises(
            lambda: validate_probe_stdout(
                _render_probe(
                    {
                        "PROBE_LSP_INIT_JSON": json.dumps(
                            {
                                "jsonrpc": "2.0",
                                "id": 1,
                                "result": {
                                    "serverInfo": {"name": "cuesmith-lsp", "version": "0.3.3"},
                                    "capabilities": {"hoverProvider": True},
                                },
                            }
                        )
                    }
                ),
                expected_version="0.3.4",
                label="st",
            ),
            "probe wrong LSP serverInfo.version rejected",
            "serverInfo mismatch",
        )
        _expect_raises(
            lambda: validate_probe_stdout(
                _render_probe(
                    {
                        "PROBE_LSP_INIT_JSON": json.dumps(
                            {
                                "jsonrpc": "2.0",
                                "id": 1,
                                "result": {
                                    "serverInfo": {"name": "cuesmith-lsp", "version": "0.3.4"},
                                    "capabilities": {},
                                },
                            }
                        )
                    }
                ),
                expected_version="0.3.4",
                label="st",
            ),
            "probe missing LSP hoverProvider rejected",
            "hoverProvider",
        )
        _expect_raises(
            lambda: validate_probe_stdout(
                _render_probe({"PROBE_LSP_HOVER_JSON": json.dumps({"jsonrpc": "2.0", "id": 2, "result": None})}),
                expected_version="0.3.4",
                label="st",
            ),
            "probe null LSP hover result rejected",
            "PROBE_LSP_HOVER_JSON",
        )

    print("PASS: scripts/verify_registry_consumer.py self-tests passed (24 fault-injection checks).")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify CueSmith Mooncakes package consumption in candidate or zero-cache registry mode."
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument(
        "--candidate",
        action="store_true",
        help="Offline pre-publish mode: build/audit candidate Mooncakes ZIP and verify 3-target consumer.",
    )
    mode.add_argument(
        "--registry",
        metavar="VERSION",
        type=str,
        help="Post-publish live mode: zero-cache isolated MOON_HOME `moon add BigSaltyMan/cuesmith@VERSION`.",
    )
    mode.add_argument(
        "--self-test",
        action="store_true",
        help="Run offline fault-injection self-tests.",
    )
    parser.add_argument(
        "--zip",
        type=str,
        default=None,
        help="Optional pre-built candidate Mooncakes ZIP (for --candidate mode).",
    )
    parser.add_argument(
        "--expected-zip",
        type=str,
        default=None,
        help="Optional audited local candidate ZIP whose SHA-256 must match the live registry ZIP (for --registry mode).",
    )
    parser.add_argument(
        "--targets",
        type=str,
        default=",".join(DEFAULT_TARGETS),
        help="Comma-separated MoonBit targets (default: wasm-gc,js,native).",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Emit structured JSON summary to stdout.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    targets = tuple(t.strip() for t in args.targets.split(",") if t.strip())
    _require(
        bool(targets) and all(t in ("wasm", "wasm-gc", "js", "native") for t in targets),
        f"invalid --targets value: {args.targets!r}",
    )

    if args.candidate:
        _require(args.expected_zip is None, "--expected-zip is only valid with --registry")
        zip_path = Path(args.zip) if args.zip else None
        result = run_candidate_mode(repo_root(), zip_override=zip_path, targets=targets)
    else:
        _require(args.zip is None, "--zip is only valid with --candidate")
        ez_path = Path(args.expected_zip) if args.expected_zip else None
        result = run_registry_mode(version=args.registry, expected_zip=ez_path, targets=targets)

    if args.as_json:
        print(json.dumps(result, indent=2))
    else:
        print(
            f"PASS: verify_registry_consumer ({result['mode']}, v{result['version']}, "
            f"zip_sha256={result['zip_sha256'][:16]}..., files={result['verified_files']}, "
            f"targets={','.join(result['targets'])}, {result['elapsed_seconds']:.2f}s)"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
