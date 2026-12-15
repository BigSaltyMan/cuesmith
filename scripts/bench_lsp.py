#!/usr/bin/env python3
"""Reproducible multi-file workspace LSP 3.17 benchmark for CueSmith.

Generates deterministic synthetic multi-package `cue.mod` workspaces with exact
business `.cue` file counts (default: 50, 200, 500) across three workloads:
  - `standard`: Realistic cross-package engineering workspace (`schema/` + service packages).
  - `risk-dense`: Same exact topology and rename target plus per-file string-selector
    risks on isolated local structs so `idx.risks` scales proportionally with workspace
    size, directly exercising `lsp/advanced.mbt`'s risk-attachment index.
  - `large-source`: Realistic multi-field service/config CUE workspace totaling ~2.5-3.5 MiB
    at 500 files (each file ~5-7 KiB < 1 MiB, total > 1 MiB and < 16 MiB), directly verifying
    the decoupled per-file vs. 16 MiB cumulative workspace source budget.

Measures per scale in a dedicated `cuesmith lsp` subprocess over stdio:
  - `cold_open_ms`: subprocess spawn + `initialize` + `initialized` + `didOpen` until
    first `publishDiagnostics` barrier for the target file (asserting 0 diagnostics and
    zero `ResourceLimit` errors).
  - `workspace_symbol`: warmed `workspace/symbol` latency (noting `MAX_WORKSPACE_SYMBOLS = 200`).
  - `prepare_rename`: warmed `textDocument/prepareRename` latency.
  - `rename`: warmed `textDocument/rename` latency (verifying exact affected URI set & edit count).
  - `prepare_and_rename`: combined sequential `prepareRename` + `rename` cycle latency.
  - `semantic_tokens_single_file`: warmed `textDocument/semanticTokens/full` latency on the
    target single file (explicitly reported as single-file latency alongside byte/token counts).
  - Process memory in MiB (`peak_working_set_mib` on Windows via `GetProcessMemoryInfo`,
    `peak_rss_mib` on Linux via `/proc/<pid>/status` `VmHWM`, `sampled_peak_rss_mib` on
    macOS via background `ps -o rss=` polling, or `null` with reason if unavailable).

Zero third-party Python dependencies (Python 3 standard library only).
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import queue
import re
import statistics
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any, Optional
from urllib.parse import unquote

# Mirror constants from lsp/advanced.mbt
ADV_MAX_SCAN_DIRS = 512
ADV_MAX_SCAN_FILES = 512
ADV_MAX_TOTAL_SOURCE_BYTES = 16 * 1024 * 1024
LEGACY_1MIB_BYTES = 1024 * 1024
MAX_WORKSPACE_SYMBOLS = 200


@dataclass(frozen=True)
class WorkspaceInfo:
    workload: str
    scale_target: int
    business_cue_files: int
    cue_mod_files: int
    package_count: int
    directory_count: int
    total_utf8_bytes: int
    schema_file: Path
    schema_uri: str
    schema_text: str
    rename_line: int
    rename_col: int
    expected_rename_uris: frozenset[str]
    expected_rename_ranges: dict[str, tuple[tuple[int, int, int, int], ...]]
    expected_rename_edits: int
    risk_reject_file: Optional[Path]
    risk_reject_uri: Optional[str]
    risk_reject_text: Optional[str]
    risk_reject_line: int
    risk_reject_col: int


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def path_to_uri(path: Path) -> str:
    return path.resolve().as_uri()


def norm_uri(uri: str) -> str:
    if uri.startswith("file:///") and len(uri) >= 10 and uri[9] == ":":
        return "file:///" + uri[8].upper() + ":" + unquote(uri[10:])
    return unquote(uri)


def compute_stats(samples_ms: list[float]) -> dict[str, float]:
    if not samples_ms:
        raise ValueError("samples_ms must be non-empty")
    ordered = sorted(samples_ms)
    n = len(ordered)
    p95_idx = max(0, min(n - 1, math.ceil(0.95 * n) - 1))
    return {
        "min_ms": round(ordered[0], 2),
        "median_ms": round(statistics.median(ordered), 2),
        "p95_ms": round(ordered[p95_idx], 2),
        "mean_ms": round(statistics.mean(ordered), 2),
        "max_ms": round(ordered[-1], 2),
    }


def git_status_metadata(root: Path) -> dict[str, Any]:
    full_proc = subprocess.run(
        ["git", "rev-parse", "HEAD"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    commit_full = full_proc.stdout.strip() if full_proc.returncode == 0 and full_proc.stdout.strip() else "unknown"
    sha_proc = subprocess.run(
        ["git", "rev-parse", "--short", "HEAD"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    commit = sha_proc.stdout.strip() if sha_proc.returncode == 0 and sha_proc.stdout.strip() else "unknown"
    dirty_proc = subprocess.run(
        ["git", "status", "--porcelain", "--untracked-files=no"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    dirty = bool(dirty_proc.stdout.strip()) if dirty_proc.returncode == 0 else False
    return {
        "commit": commit,
        "commit_full": commit_full,
        "tracked_worktree_dirty": dirty,
    }


def file_sha256_full(path: Path) -> str:
    if not path.is_file():
        return "unknown"
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def file_sha256_short(path: Path) -> str:
    full = file_sha256_full(path)
    return full[:12] if full != "unknown" else "unknown"


def probe_cli_version(cuesmith_bin: Path) -> str:
    if not cuesmith_bin.is_file():
        return "unknown"
    try:
        proc = subprocess.run(
            [str(cuesmith_bin), "--version"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=5,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip().splitlines()[0]
    except (OSError, subprocess.SubprocessError):
        pass
    return "unknown"


def resolve_or_build_cli_bin(root: Path, explicit_bin: Optional[str]) -> tuple[Path, str]:
    if explicit_bin:
        p = Path(explicit_bin).resolve()
        if not p.is_file():
            raise FileNotFoundError(f"CLI binary not found: {p}")
        return p, "explicit"
    build_script = root / "scripts" / "build_cli.py"
    proc = subprocess.run(
        [sys.executable, str(build_script), "--json"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise RuntimeError(
            f"Failed to build native CLI via build_cli.py:\n{proc.stdout}\n{proc.stderr}"
        )
    info = json.loads(proc.stdout.strip().splitlines()[-1])
    bin_path = Path(info["binary"]).resolve()
    if not bin_path.is_file():
        raise FileNotFoundError(f"Expected built CLI binary at {bin_path}")
    return bin_path, "built"


def _read_windows_peak_working_set_mib(pid: int) -> tuple[Optional[float], str]:
    try:
        import ctypes
        from ctypes import wintypes

        PROCESS_QUERY_LIMITED_INFORMATION = 0x1000
        PROCESS_VM_READ = 0x0010

        class PROCESS_MEMORY_COUNTERS(ctypes.Structure):
            _fields_ = [
                ("cb", wintypes.DWORD),
                ("PageFaultCount", wintypes.DWORD),
                ("PeakWorkingSetSize", ctypes.c_size_t),
                ("WorkingSetSize", ctypes.c_size_t),
                ("QuotaPeakPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPagedPoolUsage", ctypes.c_size_t),
                ("QuotaPeakNonPagedPoolUsage", ctypes.c_size_t),
                ("QuotaNonPagedPoolUsage", ctypes.c_size_t),
                ("PagefileUsage", ctypes.c_size_t),
                ("PeakPagefileUsage", ctypes.c_size_t),
            ]

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        psapi = ctypes.WinDLL("psapi", use_last_error=True)

        kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        kernel32.OpenProcess.restype = wintypes.HANDLE
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        kernel32.CloseHandle.restype = wintypes.BOOL
        psapi.GetProcessMemoryInfo.argtypes = [
            wintypes.HANDLE,
            ctypes.POINTER(PROCESS_MEMORY_COUNTERS),
            wintypes.DWORD,
        ]
        psapi.GetProcessMemoryInfo.restype = wintypes.BOOL

        handle = kernel32.OpenProcess(
            PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_VM_READ, False, pid
        )
        if not handle:
            handle = kernel32.OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, False, pid)
        if not handle:
            return None, f"OpenProcess failed (winerr={ctypes.get_last_error()})"
        try:
            counters = PROCESS_MEMORY_COUNTERS()
            counters.cb = ctypes.sizeof(PROCESS_MEMORY_COUNTERS)
            ok = psapi.GetProcessMemoryInfo(handle, ctypes.byref(counters), counters.cb)
            if not ok:
                return None, f"GetProcessMemoryInfo failed (winerr={ctypes.get_last_error()})"
            return round(counters.PeakWorkingSetSize / (1024.0 * 1024.0), 2), "ok"
        finally:
            kernel32.CloseHandle(handle)
    except Exception as exc:
        return None, f"Windows memory query error: {exc}"


def _read_linux_vmhwm_mib(pid: int) -> tuple[Optional[float], str]:
    status_path = Path(f"/proc/{pid}/status")
    try:
        text = status_path.read_text(encoding="utf-8", errors="replace")
    except OSError as exc:
        return None, f"unable to read {status_path}: {exc}"
    m = re.search(r"^VmHWM:\s+(\d+)\s+kB$", text, re.MULTILINE)
    if not m:
        return None, f"VmHWM entry not found in {status_path}"
    return round(int(m.group(1)) / 1024.0, 2), "ok"


def _read_ps_rss_kib(pid: int) -> Optional[int]:
    try:
        proc = subprocess.run(
            ["ps", "-o", "rss=", "-p", str(pid)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=2,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return int(proc.stdout.strip())
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return None


class ProcessMemoryTracker:
    """Platform-honest per-process memory tracker (units always MiB)."""

    def __init__(self, pid: int, sample_interval_ms: int = 50) -> None:
        self.pid = pid
        self.sample_interval_ms = sample_interval_ms
        self._stop = threading.Event()
        self._sampled_max_kib: Optional[int] = None
        self._thread: Optional[threading.Thread] = None
        if sys.platform == "darwin":
            self._thread = threading.Thread(target=self._poll_darwin_rss, daemon=True)
            self._thread.start()

    def _poll_darwin_rss(self) -> None:
        interval_s = self.sample_interval_ms / 1000.0
        while not self._stop.is_set():
            rss = _read_ps_rss_kib(self.pid)
            if rss is not None:
                if self._sampled_max_kib is None or rss > self._sampled_max_kib:
                    self._sampled_max_kib = rss
            self._stop.wait(interval_s)

    def snapshot_before_shutdown(self) -> dict[str, Any]:
        if os.name == "nt":
            val, note = _read_windows_peak_working_set_mib(self.pid)
            return {
                "metric": "peak_working_set_mib",
                "value_mib": val,
                "os_tracked_peak": True,
                "note": note,
            }
        if sys.platform.startswith("linux"):
            val, note = _read_linux_vmhwm_mib(self.pid)
            return {
                "metric": "peak_rss_mib",
                "value_mib": val,
                "os_tracked_peak": True,
                "note": note,
            }
        if sys.platform == "darwin":
            rss = _read_ps_rss_kib(self.pid)
            if rss is not None and (self._sampled_max_kib is None or rss > self._sampled_max_kib):
                self._sampled_max_kib = rss
            self._stop.set()
            if self._thread is not None:
                self._thread.join(timeout=1.0)
            if self._sampled_max_kib is None:
                return {
                    "metric": "sampled_peak_rss_mib",
                    "value_mib": None,
                    "os_tracked_peak": False,
                    "sample_interval_ms": self.sample_interval_ms,
                    "note": "ps -o rss= unavailable for child process",
                }
            return {
                "metric": "sampled_peak_rss_mib",
                "value_mib": round(self._sampled_max_kib / 1024.0, 2),
                "os_tracked_peak": False,
                "sample_interval_ms": self.sample_interval_ms,
                "note": "sampled via ps -o rss= (not OS kernel VmHWM peak)",
            }
        return {
            "metric": "unsupported",
            "value_mib": None,
            "os_tracked_peak": False,
            "note": f"unsupported platform for process memory query: {sys.platform}",
        }

    def close(self) -> None:
        self._stop.set()
        if self._thread is not None:
            self._thread.join(timeout=1.0)


def encode_lsp_frame(payload: dict[str, Any]) -> bytes:
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
    return header + body


class BenchLspClient:
    """Timeout-safe binary Content-Length JSON-RPC 2.0 client over stdio."""

    def __init__(self, binary: Path, *, cwd: Path) -> None:
        self.proc = subprocess.Popen(
            [str(binary), "lsp"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=str(cwd),
            bufsize=0,
        )
        assert self.proc.stdin is not None
        assert self.proc.stdout is not None
        assert self.proc.stderr is not None

        self._queue: queue.Queue[tuple[str, Any]] = queue.Queue()
        self._notifications: list[dict[str, Any]] = []
        self._stderr_chunks: list[bytes] = []
        self._next_id = 1
        self._closed = False
        self.mem_tracker = ProcessMemoryTracker(self.proc.pid)

        self._reader_thread = threading.Thread(target=self._read_stdout_loop, daemon=True)
        self._stderr_thread = threading.Thread(target=self._read_stderr_loop, daemon=True)
        self._reader_thread.start()
        self._stderr_thread.start()

    def _read_stderr_loop(self) -> None:
        assert self.proc.stderr is not None
        try:
            while True:
                chunk = self.proc.stderr.read(4096)
                if not chunk:
                    break
                self._stderr_chunks.append(chunk)
        except Exception:
            pass

    def _read_stdout_loop(self) -> None:
        assert self.proc.stdout is not None
        buf = bytearray()
        try:
            while True:
                chunk = self.proc.stdout.read(65536)
                if not chunk:
                    if buf:
                        self._queue.put(
                            ("err", RuntimeError(f"trailing partial LSP frame at EOF: {bytes(buf)!r}"))
                        )
                    self._queue.put(("eof", None))
                    return
                buf.extend(chunk)
                while True:
                    sep = buf.find(b"\r\n\r\n")
                    if sep == -1:
                        break
                    header_bytes = bytes(buf[:sep])
                    content_length: Optional[int] = None
                    for line in header_bytes.decode("ascii", errors="strict").split("\r\n"):
                        if ":" not in line:
                            raise ValueError(f"malformed LSP header line: {line!r}")
                        key, val = line.split(":", 1)
                        if key.strip().lower() == "content-length":
                            parsed = int(val.strip())
                            if content_length is not None and content_length != parsed:
                                raise ValueError("conflicting Content-Length headers")
                            content_length = parsed
                    if content_length is None or content_length < 0:
                        raise ValueError(f"missing/invalid Content-Length: {header_bytes!r}")
                    total_needed = sep + 4 + content_length
                    if len(buf) < total_needed:
                        break
                    body = bytes(buf[sep + 4 : total_needed])
                    del buf[:total_needed]
                    msg = json.loads(body.decode("utf-8"))
                    self._queue.put(("msg", msg))
        except Exception as exc:
            self._queue.put(("err", exc))

    def send_notification(self, method: str, params: Any) -> None:
        assert self.proc.stdin is not None
        self.proc.stdin.write(
            encode_lsp_frame({"jsonrpc": "2.0", "method": method, "params": params})
        )
        self.proc.stdin.flush()

    def request(self, method: str, params: Any, *, timeout: float = 30.0) -> dict[str, Any]:
        req_id = self._next_id
        self._next_id += 1
        assert self.proc.stdin is not None
        self.proc.stdin.write(
            encode_lsp_frame({"jsonrpc": "2.0", "id": req_id, "method": method, "params": params})
        )
        self.proc.stdin.flush()
        deadline = time.monotonic() + timeout
        while True:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError(f"timed out waiting for response to {method} (id={req_id})")
            try:
                kind, payload = self._queue.get(timeout=rem)
            except queue.Empty:
                raise TimeoutError(f"timed out waiting for response to {method} (id={req_id})")
            if kind == "err":
                raise payload
            if kind == "eof":
                stderr_txt = b"".join(self._stderr_chunks).decode("utf-8", errors="replace")
                raise RuntimeError(f"LSP exited prematurely while awaiting {method}: {stderr_txt}")
            if "id" in payload and payload["id"] == req_id:
                return payload
            self._notifications.append(payload)

    def wait_for_diagnostics(self, target_uri: str, *, timeout: float = 30.0) -> list[dict[str, Any]]:
        norm_target = norm_uri(target_uri)
        for idx, note in enumerate(self._notifications):
            if note.get("method") == "textDocument/publishDiagnostics":
                params = note.get("params") or {}
                if norm_uri(params.get("uri", "")) == norm_target:
                    self._notifications.pop(idx)
                    return params.get("diagnostics") or []
        deadline = time.monotonic() + timeout
        while True:
            rem = deadline - time.monotonic()
            if rem <= 0:
                raise TimeoutError(f"timed out waiting for publishDiagnostics for {target_uri}")
            try:
                kind, payload = self._queue.get(timeout=rem)
            except queue.Empty:
                raise TimeoutError(f"timed out waiting for publishDiagnostics for {target_uri}")
            if kind == "err":
                raise payload
            if kind == "eof":
                raise RuntimeError(f"LSP exited prematurely while awaiting diagnostics for {target_uri}")
            if payload.get("method") == "textDocument/publishDiagnostics":
                params = payload.get("params") or {}
                if norm_uri(params.get("uri", "")) == norm_target:
                    return params.get("diagnostics") or []
            self._notifications.append(payload)

    def shutdown_and_close(self) -> tuple[dict[str, Any], int]:
        mem = self.mem_tracker.snapshot_before_shutdown()
        rc = -1
        if not self._closed:
            self._closed = True
            try:
                self.request("shutdown", None, timeout=15.0)
                self.send_notification("exit", None)
                rc = self.proc.wait(timeout=15.0)
            finally:
                self.mem_tracker.close()
                if self.proc.poll() is None:
                    self.proc.kill()
                    rc = self.proc.wait(timeout=5.0)
        return mem, rc


def generate_workspace(ws_root: Path, scale: int, workload: str) -> WorkspaceInfo:
    """Create a deterministic `cue.mod` workspace with EXACTLY `scale` business `.cue` files.

    Layout:
      - `cue.mod/module.cue` (1 metadata file; not counted in business `.cue` files)
      - `schema/types.cue` (1 business `.cue` file defining `#Service`, `#Endpoint`, defaults, comments)
      - `services/svc_PPP/file_F.cue` (`scale - 1` business `.cue` files grouped into packages of
        up to 5 files each; every service package imports ONLY `"example.com/benchws/schema"` so
        single-package evaluation stays far below `DEFAULT_MAX_MOD_FILES` and `DEFAULT_MAX_PACKAGES`).
      - In `risk-dense` mode, every service file also declares an isolated local struct accessed
        via 4 static string selectors (`risk_cfg_PPP_F["risky_a"]` .. `["risky_d"]`), generating
        `4 * (scale - 1)` concrete `idx.risks` records that scale linearly with workspace size
        while remaining strictly isolated from `#Service`.
    """
    if scale < 2:
        raise ValueError(f"scale must be >= 2, got {scale}")
    if scale > ADV_MAX_SCAN_FILES:
        raise ValueError(f"scale {scale} exceeds ADV_MAX_SCAN_FILES ({ADV_MAX_SCAN_FILES})")
    if workload not in ("standard", "risk-dense", "large-source"):
        raise ValueError(f"unknown workload: {workload!r}")

    ws_root.mkdir(parents=True, exist_ok=True)
    mod_dir = ws_root / "cue.mod"
    mod_dir.mkdir(parents=True, exist_ok=True)
    mod_file = mod_dir / "module.cue"
    mod_text = 'module: "example.com/benchws"\nlanguage: {\n\tversion: "v0.12.0"\n}\n'
    mod_file.write_text(mod_text, encoding="utf-8", newline="\n")

    schema_dir = ws_root / "schema"
    schema_dir.mkdir(parents=True, exist_ok=True)
    schema_file = schema_dir / "types.cue"
    # Rich multi-construct file used as both the rename anchor (#Service at line 7, col 0)
    # and the realistic single-file semanticTokens/full benchmark target.
    schema_text = (
        "package schema\n"
        "\n"
        "// #Endpoint validates a network listen endpoint.\n"
        "#Endpoint: {\n"
        '\thost: string | *"127.0.0.1"\n'
        "\tport: int & >=1 & <=65535 | *8080\n"
        "}\n"
        "\n"
        "// #Service describes a deployed microservice workload.\n"
        "#Service: {\n"
        "\tname:     string\n"
        "\tendpoint: #Endpoint\n"
        "\treplicas: int & >=1 & <=100 | *2\n"
        '\tenv:      "dev" | "staging" | "prod" | *"prod"\n'
        "\tregion:   string | *\"us-east-1\"\n"
        "\ttags: [string]: string\n"
        "}\n"
        "\n"
        'let defaultTag = "platform"\n'
        "\n"
        "defaultService: #Service & {\n"
        '\tname: "baseline"\n'
        '\tendpoint: port: 8080\n'
        "\ttags: owner: defaultTag\n"
        "}\n"
    )
    schema_file.write_text(schema_text, encoding="utf-8", newline="\n")

    # Locate all `#Service` declaration/reference ranges in generated schema/types.cue dynamically.
    rename_line = -1
    rename_col = -1
    schema_ranges: list[tuple[int, int, int, int]] = []
    for li, line in enumerate(schema_text.splitlines()):
        if line.startswith("#Service:"):
            rename_line = li
            rename_col = 0
        start_idx = 0
        while True:
            found = line.find("#Service", start_idx)
            if found < 0:
                break
            end_idx = found + len("#Service")
            if line[found:end_idx] == "#Service" and not line.lstrip().startswith("//"):
                schema_ranges.append((li, found, li, end_idx))
            start_idx = end_idx
    if rename_line < 0 or len(schema_ranges) != 2:
        raise RuntimeError(
            f"failed to locate expected 2 #Service ranges in generated schema/types.cue: {schema_ranges!r}"
        )

    services_root = ws_root / "services"
    services_root.mkdir(parents=True, exist_ok=True)

    service_files_needed = scale - 1
    files_per_pkg = 5
    pkg_count = 1  # schema
    dir_count = 4  # root, cue.mod, schema, services
    total_utf8_bytes = len(schema_text.encode("utf-8"))
    schema_norm_uri = norm_uri(path_to_uri(schema_file))
    expected_uris: set[str] = {schema_norm_uri}
    expected_ranges: dict[str, tuple[tuple[int, int, int, int], ...]] = {
        schema_norm_uri: tuple(sorted(schema_ranges))
    }
    # schema/types.cue has 2 occurrences of #Service: declaration + defaultService: #Service
    expected_edits = 2

    risk_reject_file: Optional[Path] = None
    risk_reject_uri: Optional[str] = None
    risk_reject_text: Optional[str] = None
    risk_reject_line = -1
    risk_reject_col = -1

    created = 0
    pkg_idx = 0
    while created < service_files_needed:
        pkg_name = f"svc_{pkg_idx:03d}"
        pkg_dir = services_root / pkg_name
        pkg_dir.mkdir(parents=True, exist_ok=True)
        pkg_count += 1
        dir_count += 1

        batch = min(files_per_pkg, service_files_needed - created)
        for fi in range(batch):
            file_path = pkg_dir / f"file_{fi}.cue"
            svc_field = f"service_{pkg_idx:03d}_{fi}"
            port_num = 8100 + ((pkg_idx * 5 + fi) % 5000)
            lines = [
                f"package {pkg_name}",
                "",
                'import "example.com/benchws/schema"',
                "",
                f"{svc_field}: schema.#Service & {{",
                f'\tname: "{pkg_name}-{fi}"',
                "\tendpoint: {",
                f'\t\thost: "10.0.{pkg_idx % 250}.{fi + 1}"',
                f"\t\tport: {port_num}",
                "\t}",
                f"\treplicas: {(fi % 4) + 1}",
                '\tenv: "prod"',
                '\ttags: tier: "backend"',
                "}",
            ]
            if workload == "large-source":
                # Realistic multi-section CUE workload (~5.5-6.5 KiB per file, real CUE declarations)
                # so 500 files total ~3.0 MiB (> 2 MiB, < 4 MiB), crossing the legacy 1 MiB cap.
                lines.extend(
                    [
                        "",
                        f"// Detailed deployment, routing, observability, and SLO schema for {pkg_name}-{fi}.",
                        f"#Deployment_{pkg_idx:03d}_{fi}: {{",
                        f'\tcluster:   "prod-us-east-{(pkg_idx % 4) + 1}"',
                        f'\tnamespace: "{pkg_name}"',
                        "\tstrategy: {",
                        '\t\ttype:           *"RollingUpdate" | "Recreate"',
                        "\t\tmaxUnavailable: int & >=0 & <=2 | *1",
                        "\t\tmaxSurge:       int & >=1 & <=4 | *1",
                        "\t}",
                        "\tresources: {",
                        '\t\trequests: { cpu: string | *"250m", memory: string | *"512Mi" }',
                        '\t\tlimits:   { cpu: string | *"1000m", memory: string | *"2Gi" }',
                        "\t}",
                        "\tprobes: {",
                        '\t\tliveness:  { path: "/healthz", initialDelaySeconds: 10, periodSeconds: 15, timeoutSeconds: 3 }',
                        '\t\treadiness: { path: "/readyz",  initialDelaySeconds: 5,  periodSeconds: 10, timeoutSeconds: 2 }',
                        "\t}",
                        "}",
                    ]
                )
                for route_idx in range(18):
                    lines.extend(
                        [
                            f"route_{pkg_idx:03d}_{fi}_{route_idx:02d}: {{",
                            f'\tpath:        "/api/v1/{pkg_name}/s{fi}/r{route_idx:02d}"',
                            '\tmethod:      "GET" | "POST" | "PUT" | *"GET"',
                            f"\ttimeoutMs:   int & >=50 & <=30000 | *{250 + route_idx * 50}",
                            f"\tretries:     int & >=0 & <=5 | *{route_idx % 3}",
                            f'\trateLimit:   {{ burst: {20 + route_idx * 5}, rps: {100 + route_idx * 10} }}',
                            f'\ttelemetry:   {{ metric: "{pkg_name}_r{route_idx:02d}_latency_ms", sampleRate: 0.25 }}',
                            "}",
                        ]
                    )
            if workload == "risk-dense":
                cfg_name = f"risk_cfg_{pkg_idx:03d}_{fi}"
                lines.extend(
                    [
                        "",
                        f"{cfg_name}: {{",
                        f"\trisky_a: {port_num}",
                        f'\trisky_b: "{pkg_name}"',
                        "\trisky_c: true",
                        f"\trisky_d: {fi + 1}",
                        "\tsafe_aux: 1",
                        "}",
                        f'risk_ref_a_{pkg_idx:03d}_{fi}: {cfg_name}["risky_a"]',
                        f'risk_ref_b_{pkg_idx:03d}_{fi}: {cfg_name}["risky_b"]',
                        f'risk_ref_c_{pkg_idx:03d}_{fi}: {cfg_name}["risky_c"]',
                        f'risk_ref_d_{pkg_idx:03d}_{fi}: {cfg_name}["risky_d"]',
                    ]
                )
            content = "\n".join(lines) + "\n"
            file_path.write_text(content, encoding="utf-8", newline="\n")
            total_utf8_bytes += len(content.encode("utf-8"))
            file_norm_uri = norm_uri(path_to_uri(file_path))
            expected_uris.add(file_norm_uri)
            svc_line_idx = 4
            svc_col = lines[svc_line_idx].index("#Service")
            if lines[svc_line_idx][svc_col : svc_col + len("#Service")] != "#Service":
                raise RuntimeError("unexpected #Service slice in generated service file")
            expected_ranges[file_norm_uri] = (
                (svc_line_idx, svc_col, svc_line_idx, svc_col + len("#Service")),
            )
            expected_edits += 1

            if workload == "risk-dense" and risk_reject_file is None:
                risk_reject_file = file_path
                risk_reject_uri = path_to_uri(file_path)
                risk_reject_text = content
                for li, ln in enumerate(lines):
                    if "\trisky_a:" in ln:
                        risk_reject_line = li
                        risk_reject_col = ln.index("risky_a")
                        break

            created += 1
        pkg_idx += 1

    if dir_count > ADV_MAX_SCAN_DIRS:
        raise RuntimeError(f"generated workspace directories ({dir_count}) exceed ADV_MAX_SCAN_DIRS ({ADV_MAX_SCAN_DIRS})")
    if total_utf8_bytes > ADV_MAX_TOTAL_SOURCE_BYTES:
        raise RuntimeError(f"generated workspace bytes ({total_utf8_bytes}) exceed ADV_MAX_TOTAL_SOURCE_BYTES")

    return WorkspaceInfo(
        workload=workload,
        scale_target=scale,
        business_cue_files=1 + created,
        cue_mod_files=1,
        package_count=pkg_count,
        directory_count=dir_count,
        total_utf8_bytes=total_utf8_bytes,
        schema_file=schema_file,
        schema_uri=path_to_uri(schema_file),
        schema_text=schema_text,
        rename_line=rename_line,
        rename_col=rename_col,
        expected_rename_uris=frozenset(expected_uris),
        expected_rename_ranges=expected_ranges,
        expected_rename_edits=expected_edits,
        risk_reject_file=risk_reject_file,
        risk_reject_uri=risk_reject_uri,
        risk_reject_text=risk_reject_text,
        risk_reject_line=risk_reject_line,
        risk_reject_col=risk_reject_col,
    )


def verify_workspace_edit(
    result: Any,
    expected_uris: frozenset[str],
    expected_ranges: dict[str, tuple[tuple[int, int, int, int], ...]],
    expected_edits: int,
    expected_new_text: str,
) -> tuple[int, int]:
    if not isinstance(result, dict):
        raise RuntimeError(f"expected WorkspaceEdit object, got {type(result).__name__}: {result!r}")
    changes = result.get("changes")
    if not isinstance(changes, dict):
        raise RuntimeError(f"WorkspaceEdit missing 'changes' map: {result!r}")
    actual_uris = {norm_uri(u) for u in changes.keys()}
    if actual_uris != expected_uris:
        missing = len(expected_uris - actual_uris)
        extra = len(actual_uris - expected_uris)
        raise RuntimeError(
            f"WorkspaceEdit URI mismatch: expected {len(expected_uris)} URIs, "
            f"got {len(actual_uris)} (missing={missing}, extra={extra})"
        )
    total_edits = 0
    for uri, edits in changes.items():
        if not isinstance(edits, list) or not edits:
            raise RuntimeError(f"WorkspaceEdit has empty/invalid edits for {uri}")
        nuri = norm_uri(uri)
        actual_ranges: list[tuple[int, int, int, int]] = []
        for ed in edits:
            if ed.get("newText") != expected_new_text:
                raise RuntimeError(f"unexpected edit newText in {uri}: {ed!r}")
            rng = ed.get("range") or {}
            st = rng.get("start") or {}
            en = rng.get("end") or {}
            sl, sc, el, ec = st.get("line"), st.get("character"), en.get("line"), en.get("character")
            if not (
                isinstance(sl, int)
                and isinstance(sc, int)
                and isinstance(el, int)
                and isinstance(ec, int)
                and sl >= 0
                and sc >= 0
                and (sl, sc) < (el, ec)
            ):
                raise RuntimeError(f"malformed edit range in {uri}: {ed!r}")
            actual_ranges.append((sl, sc, el, ec))
            total_edits += 1
        actual_sorted = tuple(sorted(actual_ranges))
        if len(set(actual_sorted)) != len(actual_sorted):
            raise RuntimeError(f"duplicate edit ranges in {uri}: {actual_sorted!r}")
        for idx_r in range(1, len(actual_sorted)):
            prev_el, prev_ec = actual_sorted[idx_r - 1][2], actual_sorted[idx_r - 1][3]
            cur_sl, cur_sc = actual_sorted[idx_r][0], actual_sorted[idx_r][1]
            if (cur_sl, cur_sc) < (prev_el, prev_ec):
                raise RuntimeError(f"overlapping edit ranges in {uri}: {actual_sorted!r}")
        exp_for_uri = expected_ranges.get(nuri)
        if actual_sorted != exp_for_uri:
            raise RuntimeError(
                f"edit range mismatch for {uri}: got {actual_sorted!r}, expected {exp_for_uri!r}"
            )
    if total_edits != expected_edits:
        raise RuntimeError(
            f"WorkspaceEdit edit count mismatch: expected {expected_edits}, got {total_edits}"
        )
    return len(actual_uris), total_edits


def verify_risk_rejection_responses(rej_prep: Any, rej_ren: Any, expected_reason: str) -> None:
    if (
        not isinstance(rej_prep, dict)
        or "error" in rej_prep
        or "result" not in rej_prep
        or rej_prep["result"] is not None
    ):
        raise RuntimeError(
            f"expected risky field prepareRename to succeed with explicit result=null, got: {rej_prep!r}"
        )
    rej_err = rej_ren.get("error") if isinstance(rej_ren, dict) else None
    if not isinstance(rej_err, dict) or rej_err.get("code") != -32803:
        raise RuntimeError(
            f"expected risky field rename error code -32803, got: {rej_ren!r}"
        )
    if expected_reason not in str(rej_err.get("message", "")):
        raise RuntimeError(
            f"expected risky field rename message containing {expected_reason!r}, got: {rej_err!r}"
        )


def verify_legacy_budget_rejection(
    prep_resp: Any,
    ren_resp: Any,
    *,
    workload: str,
    total_utf8_bytes: int,
    exit_code: int,
) -> tuple[int, str]:
    """Validate that a baseline rejection is strictly the expected legacy >1 MiB cap rejection."""
    if workload != "large-source" or total_utf8_bytes <= LEGACY_1MIB_BYTES:
        raise RuntimeError(
            f"unexpected baseline rejection for workload={workload!r}, "
            f"total_utf8_bytes={total_utf8_bytes} (<= {LEGACY_1MIB_BYTES})"
        )
    if exit_code != 0:
        raise RuntimeError(
            f"baseline server exited with non-zero code {exit_code} after rejection"
        )
    expected_reason = "workspace scan truncated at resource limit"
    verify_risk_rejection_responses(prep_resp, ren_resp, expected_reason)
    err = ren_resp["error"]
    return int(err["code"]), str(err["message"])


class BaselineRejectedError(RuntimeError):
    """Raised ONLY when a baseline LSP server cleanly rejects >1 MiB large-source with -32803."""

    def __init__(self, message: str, *, error_code: int, error_message: str) -> None:
        super().__init__(message)
        self.error_code = error_code
        self.error_message = error_message


def benchmark_single_scale(
    binary: Path,
    ws_root: Path,
    ws: WorkspaceInfo,
    *,
    warmup: int,
    runs: int,
    timeout: float = 60.0,
    allow_legacy_budget_rejection: bool = False,
) -> dict[str, Any]:
    t_cold0 = time.perf_counter()
    client = BenchLspClient(binary, cwd=ws_root)
    try:
        init_resp = client.request(
            "initialize",
            {
                "processId": os.getpid(),
                "rootUri": path_to_uri(ws_root),
                "capabilities": {
                    "textDocument": {
                        "rename": {"prepareSupport": True},
                    }
                },
            },
            timeout=timeout,
        )
        if "error" in init_resp:
            raise RuntimeError(f"LSP initialize error: {init_resp['error']}")
        client.send_notification("initialized", {})
        client.send_notification(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": ws.schema_uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": ws.schema_text,
                }
            },
        )
        diags = client.wait_for_diagnostics(ws.schema_uri, timeout=timeout)
        cold_open_ms = round((time.perf_counter() - t_cold0) * 1000.0, 2)
        if diags:
            raise RuntimeError(
                f"expected 0 diagnostics on generated {ws.workload}/{ws.scale_target} workspace, "
                f"got {len(diags)}: {diags[:3]}"
            )

        # In risk-dense mode, explicitly verify that renaming a risky string-selector field
        # is STILL rejected fail-closed (safety invariant check).
        risk_rejection_verified = False
        if ws.workload == "risk-dense":
            assert ws.risk_reject_uri is not None and ws.risk_reject_text is not None
            client.send_notification(
                "textDocument/didOpen",
                {
                    "textDocument": {
                        "uri": ws.risk_reject_uri,
                        "languageId": "cue",
                        "version": 1,
                        "text": ws.risk_reject_text,
                    }
                },
            )
            r_diags = client.wait_for_diagnostics(ws.risk_reject_uri, timeout=timeout)
            if r_diags:
                raise RuntimeError(
                    f"expected 0 diagnostics on risk_reject_file, got: {r_diags[:3]}"
                )
            rej_prep = client.request(
                "textDocument/prepareRename",
                {
                    "textDocument": {"uri": ws.risk_reject_uri},
                    "position": {"line": ws.risk_reject_line, "character": ws.risk_reject_col},
                },
                timeout=timeout,
            )
            rej_ren = client.request(
                "textDocument/rename",
                {
                    "textDocument": {"uri": ws.risk_reject_uri},
                    "position": {"line": ws.risk_reject_line, "character": ws.risk_reject_col},
                    "newName": "risky_a_renamed",
                },
                timeout=timeout,
            )
            verify_risk_rejection_responses(
                rej_prep, rej_ren, 'string index ["risky_a"] accesses target field'
            )
            risk_rejection_verified = True

        # 1. workspace/symbol
        ws_symbol_count = 0
        ws_sym_samples: list[float] = []
        for i in range(warmup + runs):
            t0 = time.perf_counter()
            resp = client.request("workspace/symbol", {"query": "Service"}, timeout=timeout)
            dt_ms = (time.perf_counter() - t0) * 1000.0
            if "error" in resp:
                raise RuntimeError(f"workspace/symbol failed: {resp['error']}")
            res = resp.get("result")
            if not isinstance(res, list) or not (1 <= len(res) <= MAX_WORKSPACE_SYMBOLS):
                raise RuntimeError(
                    f"unexpected workspace/symbol result count: {len(res) if isinstance(res, list) else res!r}"
                )
            ws_symbol_count = len(res)
            if i >= warmup:
                ws_sym_samples.append(dt_ms)

        # 2. prepareRename + rename (recorded individually and combined)
        prep_samples: list[float] = []
        rename_samples: list[float] = []
        combined_samples: list[float] = []
        verified_uris = 0
        verified_edits = 0
        pos_param = {"line": ws.rename_line, "character": ws.rename_col}
        for i in range(warmup + runs):
            t_p0 = time.perf_counter()
            p_resp = client.request(
                "textDocument/prepareRename",
                {"textDocument": {"uri": ws.schema_uri}, "position": pos_param},
                timeout=timeout,
            )
            t_p1 = time.perf_counter()
            if "error" in p_resp:
                raise RuntimeError(f"prepareRename failed: {p_resp['error']}")
            p_res = p_resp.get("result")
            if p_res is None and allow_legacy_budget_rejection:
                # Verify strict expected legacy >1 MiB rejection + clean exit 0
                diag_ren = client.request(
                    "textDocument/rename",
                    {
                        "textDocument": {"uri": ws.schema_uri},
                        "position": pos_param,
                        "newName": "#ServiceV2",
                    },
                    timeout=timeout,
                )
                _, rc = client.shutdown_and_close()
                err_code, err_msg = verify_legacy_budget_rejection(
                    p_resp,
                    diag_ren,
                    workload=ws.workload,
                    total_utf8_bytes=ws.total_utf8_bytes,
                    exit_code=rc,
                )
                raise BaselineRejectedError(
                    f"baseline cleanly rejected >1 MiB workspace ({err_code}: {err_msg})",
                    error_code=err_code,
                    error_message=err_msg,
                )
            if not isinstance(p_res, dict) or p_res.get("placeholder") != "#Service":
                raise RuntimeError(f"unexpected prepareRename placeholder: {p_res!r}")

            t_r0 = time.perf_counter()
            r_resp = client.request(
                "textDocument/rename",
                {
                    "textDocument": {"uri": ws.schema_uri},
                    "position": pos_param,
                    "newName": "#ServiceV2",
                },
                timeout=timeout,
            )
            t_r1 = time.perf_counter()
            if "error" in r_resp:
                raise RuntimeError(f"rename failed: {r_resp['error']}")
            verified_uris, verified_edits = verify_workspace_edit(
                r_resp.get("result"),
                ws.expected_rename_uris,
                ws.expected_rename_ranges,
                ws.expected_rename_edits,
                "#ServiceV2",
            )
            if i >= warmup:
                prep_ms = (t_p1 - t_p0) * 1000.0
                ren_ms = (t_r1 - t_r0) * 1000.0
                prep_samples.append(prep_ms)
                rename_samples.append(ren_ms)
                combined_samples.append(prep_ms + ren_ms)

        # 3. Single-file textDocument/semanticTokens/full
        sem_samples: list[float] = []
        sem_token_count = 0
        for i in range(warmup + runs):
            t0 = time.perf_counter()
            s_resp = client.request(
                "textDocument/semanticTokens/full",
                {"textDocument": {"uri": ws.schema_uri}},
                timeout=timeout,
            )
            dt_ms = (time.perf_counter() - t0) * 1000.0
            if "error" in s_resp:
                raise RuntimeError(f"semanticTokens/full failed: {s_resp['error']}")
            data = (s_resp.get("result") or {}).get("data")
            if not isinstance(data, list) or len(data) < 5 or len(data) % 5 != 0:
                raise RuntimeError(f"malformed semanticTokens/full data: {s_resp!r}")
            sem_token_count = len(data) // 5
            if i >= warmup:
                sem_samples.append(dt_ms)

        mem_info, exit_code = client.shutdown_and_close()
        if exit_code != 0:
            raise RuntimeError(f"LSP server exited with non-zero code {exit_code} after clean shutdown")

        return {
            "workload": ws.workload,
            "scale": ws.scale_target,
            "workspace": {
                "business_cue_files": ws.business_cue_files,
                "cue_mod_files": ws.cue_mod_files,
                "packages": ws.package_count,
                "directories": ws.directory_count,
                "total_utf8_bytes": ws.total_utf8_bytes,
                "total_mib": round(ws.total_utf8_bytes / (1024.0 * 1024.0), 2),
                "rename_affected_uris": verified_uris,
                "rename_total_edits": verified_edits,
                "workspace_symbol_returned": ws_symbol_count,
                "workspace_symbol_cap": MAX_WORKSPACE_SYMBOLS,
                "semantic_tokens_file_bytes": len(ws.schema_text.encode("utf-8")),
                "semantic_tokens_count": sem_token_count,
                "risk_rejection_verified": risk_rejection_verified,
            },
            "cold_open_ms": cold_open_ms,
            "workspace_symbol": compute_stats(ws_sym_samples),
            "prepare_rename": compute_stats(prep_samples),
            "rename": compute_stats(rename_samples),
            "prepare_and_rename": compute_stats(combined_samples),
            "semantic_tokens_single_file": compute_stats(sem_samples),
            "memory": mem_info,
        }
    except Exception:
        try:
            client.shutdown_and_close()
        except Exception:
            pass
        raise


def run_suite(
    root: Path,
    primary_bin: Path,
    primary_source: str,
    *,
    compare_bin: Optional[Path],
    scales: list[int],
    workloads: list[str],
    warmup: int,
    runs: int,
) -> dict[str, Any]:
    if runs < 1:
        raise ValueError("--runs must be >= 1")
    if warmup < 0:
        raise ValueError("--warmup must be >= 0")

    git_meta = git_status_metadata(root)
    primary_sha_full = file_sha256_full(primary_bin)
    primary_meta = {
        "binary": str(primary_bin),
        "source": primary_source,
        "version": probe_cli_version(primary_bin),
        "sha256": primary_sha_full,
        "sha256_short": primary_sha_full[:12] if primary_sha_full != "unknown" else "unknown",
    }
    compare_meta: Optional[dict[str, Any]] = None
    if compare_bin is not None:
        cmp_sha_full = file_sha256_full(compare_bin)
        compare_meta = {
            "binary": str(compare_bin),
            "source": "baseline_explicit",
            "version": probe_cli_version(compare_bin),
            "sha256": cmp_sha_full,
            "sha256_short": cmp_sha_full[:12] if cmp_sha_full != "unknown" else "unknown",
        }

    results: list[dict[str, Any]] = []
    with tempfile.TemporaryDirectory(prefix="cuesmith-lsp-bench-") as tmp:
        tmp_root = Path(tmp)
        for workload in workloads:
            for scale in scales:
                ws_dir = tmp_root / f"ws_{workload}_{scale}"
                ws = generate_workspace(ws_dir, scale, workload)
                entry = benchmark_single_scale(
                    primary_bin, ws_dir, ws, warmup=warmup, runs=runs
                )
                if compare_bin is not None:
                    allow_legacy_rej = (
                        workload == "large-source" and ws.total_utf8_bytes > LEGACY_1MIB_BYTES
                    )
                    try:
                        base_entry = benchmark_single_scale(
                            compare_bin,
                            ws_dir,
                            ws,
                            warmup=warmup,
                            runs=runs,
                            allow_legacy_budget_rejection=allow_legacy_rej,
                        )
                    except BaselineRejectedError as exc:
                        entry["baseline"] = {
                            "rejected": True,
                            "error_code": exc.error_code,
                            "error_message": exc.error_message,
                            "error": str(exc),
                        }
                        entry["speedup_vs_baseline_median"] = None
                    else:
                        entry["baseline"] = base_entry
                        speedups: dict[str, Optional[float]] = {}
                        for op in (
                            "workspace_symbol",
                            "prepare_rename",
                            "rename",
                            "prepare_and_rename",
                            "semantic_tokens_single_file",
                        ):
                            b_med = base_entry[op]["median_ms"]
                            p_med = entry[op]["median_ms"]
                            speedups[op] = round(b_med / p_med, 2) if p_med > 0 else None
                        entry["speedup_vs_baseline_median"] = speedups
                results.append(entry)

    return {
        "methodology": (
            "Dedicated native `cuesmith lsp` stdio subprocess per (workload, scale) on synthetic "
            "`cue.mod` workspaces; `cold_open_ms` includes process spawn + initialize + didOpen + "
            "first publishDiagnostics barrier; operation latencies measure warmed JSON-RPC round-trips "
            "in-process; `semantic_tokens_single_file` measures single-file `schema/types.cue` only."
        ),
        "git": git_meta,
        "os": platform.platform(),
        "arch": platform.machine(),
        "python": platform.python_version(),
        "warmup": warmup,
        "runs": runs,
        "scales": scales,
        "workloads": workloads,
        "primary": primary_meta,
        "baseline": compare_meta,
        "results": results,
    }


def _fmt_mem(mem: dict[str, Any]) -> str:
    val = mem.get("value_mib")
    metric = mem.get("metric", "unknown")
    if val is None:
        return f"n/a ({mem.get('note', 'unavailable')})"
    tag = {
        "peak_working_set_mib": "peak WS",
        "peak_rss_mib": "peak RSS",
        "sampled_peak_rss_mib": "sampled RSS",
    }.get(metric, metric)
    return f"{val:.2f} MiB ({tag})"


def format_markdown(report: dict[str, Any]) -> str:
    has_base = report.get("baseline") is not None
    git_info = report["git"]
    dirty_note = " (uncommitted tracked edits present)" if git_info.get("tracked_worktree_dirty") else ""
    p = report["primary"]
    lines = [
        "### CueSmith Native LSP 3.17 Multi-File Workspace Benchmark (`scripts/bench_lsp.py`)",
        "",
        f"- **Methodology:** {report['methodology']}",
        (
            f"- **Environment:** HEAD `{git_info['commit']}`{dirty_note}, "
            f"primary `{p['version']}` (`{p['source']}`, sha256 `{p['sha256']}`), "
            + (
                f"baseline `{report['baseline']['version']}` (`{report['baseline']['source']}`, sha256 `{report['baseline']['sha256']}`), "
                if has_base
                else ""
            )
            + f"OS `{report['os']}` (`{report['arch']}`), Python `{report['python']}`, "
            f"warmup={report['warmup']}, runs={report['runs']}"
        ),
        "",
    ]
    if has_base:
        lines.append(
            "| Workload | `.cue` Files (Pkgs) | Rename Edits | Cold Open (ms) | `workspace/symbol` P50/P95 (ms) | `prepareRename` P50/P95 (ms) | `rename` P50/P95 (ms) | Baseline `rename` P50/P95 (ms) | `rename` Speedup | `semanticTokens` [1 file] P50/P95 (ms) | Memory |"
        )
        lines.append(
            "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"
        )
    else:
        lines.append(
            "| Workload | `.cue` Files (Pkgs) | Rename Edits | Cold Open (ms) | `workspace/symbol` P50/P95 (ms) | `prepareRename` P50/P95 (ms) | `rename` P50/P95 (ms) | `semanticTokens` [1 file] P50/P95 (ms) | Memory |"
        )
        lines.append(
            "| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"
        )

    for row in report["results"]:
        ws = row["workspace"]
        ws_s = row["workspace_symbol"]
        pr = row["prepare_rename"]
        rn = row["rename"]
        st = row["semantic_tokens_single_file"]
        mem_str = _fmt_mem(row["memory"])
        if has_base:
            base = row["baseline"]
            if base.get("rejected"):
                code = base.get("error_code")
                base_col = f"rejected ({code})" if code is not None else "rejected"
                sp_s = "n/a (baseline rejected)"
            else:
                brn = base["rename"]
                base_col = f"{brn['median_ms']:.2f} / {brn['p95_ms']:.2f}"
                sp = (row.get("speedup_vs_baseline_median") or {}).get("rename")
                sp_s = f"**{sp:.2f}x**" if sp is not None else "n/a"
            lines.append(
                f"| `{row['workload']}` | {ws['business_cue_files']} ({ws['packages']}) | "
                f"{ws['rename_total_edits']} ({ws['rename_affected_uris']} URIs) | "
                f"{row['cold_open_ms']:.2f} | "
                f"{ws_s['median_ms']:.2f} / {ws_s['p95_ms']:.2f} | "
                f"{pr['median_ms']:.2f} / {pr['p95_ms']:.2f} | "
                f"**{rn['median_ms']:.2f}** / {rn['p95_ms']:.2f} | "
                f"{base_col} | "
                f"{sp_s} | "
                f"{st['median_ms']:.2f} / {st['p95_ms']:.2f} | "
                f"{mem_str} |"
            )
        else:
            lines.append(
                f"| `{row['workload']}` | {ws['business_cue_files']} ({ws['packages']}) | "
                f"{ws['rename_total_edits']} ({ws['rename_affected_uris']} URIs) | "
                f"{row['cold_open_ms']:.2f} | "
                f"{ws_s['median_ms']:.2f} / {ws_s['p95_ms']:.2f} | "
                f"{pr['median_ms']:.2f} / {pr['p95_ms']:.2f} | "
                f"**{rn['median_ms']:.2f}** / {rn['p95_ms']:.2f} | "
                f"{st['median_ms']:.2f} / {st['p95_ms']:.2f} | "
                f"{mem_str} |"
            )
    lines.append("")
    return "\n".join(lines)


def _require(cond: bool, msg: str) -> None:
    if not cond:
        raise RuntimeError(f"bench_lsp self-test failed: {msg}")


def verify_over_budget_rejection(binary: Path, *, timeout: float = 60.0) -> dict[str, Any]:
    """Verify that a workspace exceeding ADV_MAX_TOTAL_SOURCE_BYTES (16 MiB) is rejected fail-closed."""
    with tempfile.TemporaryDirectory(prefix="cuesmith-lsp-over16m-") as tmp:
        ws_root = Path(tmp)
        (ws_root / "cue.mod").mkdir(parents=True, exist_ok=True)
        (ws_root / "cue.mod" / "module.cue").write_text(
            'module: "example.com/over16m"\n', encoding="utf-8", newline="\n"
        )
        app_dir = ws_root / "app"
        app_dir.mkdir(parents=True, exist_ok=True)
        target_file = app_dir / "main.cue"
        target_src = "package app\n#Svc: { port: int }\n"
        target_file.write_text(target_src, encoding="utf-8", newline="\n")
        total_bytes = len(target_src.encode("utf-8"))
        # 18 files x ~980,000 bytes (~16.82 MiB / 17.64 MB total > 16 MiB; each file < 1 MiB)
        pad_line = "// " + ("x" * 96) + "\n"  # 100 bytes
        pad_block = pad_line * 9800  # 980,000 bytes
        for i in range(18):
            fsrc = f"package app\nv{i}: #Svc & {{ port: {8000 + i} }}\n" + pad_block
            fpath = app_dir / f"pad_{i:02d}.cue"
            fpath.write_text(fsrc, encoding="utf-8", newline="\n")
            total_bytes += len(fsrc.encode("utf-8"))
        _require(
            total_bytes > ADV_MAX_TOTAL_SOURCE_BYTES,
            f"over-budget fixture too small: {total_bytes} <= {ADV_MAX_TOTAL_SOURCE_BYTES}",
        )

        client = BenchLspClient(binary, cwd=ws_root)
        try:
            init_resp = client.request(
                "initialize",
                {
                    "processId": os.getpid(),
                    "rootUri": path_to_uri(ws_root),
                    "capabilities": {"textDocument": {"rename": {"prepareSupport": True}}},
                },
                timeout=timeout,
            )
            _require("error" not in init_resp, f"initialize error: {init_resp}")
            client.send_notification("initialized", {})
            target_uri = path_to_uri(target_file)
            client.send_notification(
                "textDocument/didOpen",
                {
                    "textDocument": {
                        "uri": target_uri,
                        "languageId": "cue",
                        "version": 1,
                        "text": target_src,
                    }
                },
            )
            client.wait_for_diagnostics(target_uri, timeout=timeout)
            prep = client.request(
                "textDocument/prepareRename",
                {
                    "textDocument": {"uri": target_uri},
                    "position": {"line": 1, "character": 0},
                },
                timeout=timeout,
            )
            ren = client.request(
                "textDocument/rename",
                {
                    "textDocument": {"uri": target_uri},
                    "position": {"line": 1, "character": 0},
                    "newName": "#Service",
                },
                timeout=timeout,
            )
            verify_risk_rejection_responses(
                prep, ren, "workspace scan truncated at resource limit"
            )
            _, rc = client.shutdown_and_close()
            _require(rc == 0, f"expected clean shutdown exit 0, got {rc}")
            return {
                "over_budget_total_utf8_bytes": total_bytes,
                "over_budget_total_mib": round(total_bytes / (1024.0 * 1024.0), 2),
                "limit_bytes": ADV_MAX_TOTAL_SOURCE_BYTES,
                "limit_mib": round(ADV_MAX_TOTAL_SOURCE_BYTES / (1024.0 * 1024.0), 2),
                "rejected_fail_closed": True,
                "error_code": ren["error"]["code"],
                "error_message": ren["error"]["message"],
            }
        except Exception:
            try:
                client.shutdown_and_close()
            except Exception:
                pass
            raise


def run_self_tests() -> int:
    # 1. Exact statistics verification (including 20-sample P95 = index 18, not max)
    s20 = compute_stats([float(i) for i in range(1, 21)])
    _require(s20["min_ms"] == 1.0, f"bad min: {s20}")
    _require(s20["median_ms"] == 10.5, f"bad median: {s20}")
    _require(s20["p95_ms"] == 19.0, f"bad 20-sample p95 (expected 19.0): {s20}")
    _require(s20["max_ms"] == 20.0, f"bad max: {s20}")

    # 2. Exact business .cue file counts (50, 200, 500) and budget safety for all 3 workloads
    with tempfile.TemporaryDirectory(prefix="cuesmith-lsp-bench-self-") as tmp:
        for workload in ("standard", "risk-dense", "large-source"):
            for scale in (50, 200, 500):
                ws_dir = Path(tmp) / f"{workload}_{scale}"
                info = generate_workspace(ws_dir, scale, workload)
                actual_cue = [
                    p for p in ws_dir.rglob("*.cue") if "cue.mod" not in p.relative_to(ws_dir).parts
                ]
                _require(
                    len(actual_cue) == scale,
                    f"{workload}/{scale}: expected {scale} business .cue files, got {len(actual_cue)}",
                )
                _require(
                    info.business_cue_files == scale,
                    f"{workload}/{scale}: info.business_cue_files mismatch: {info.business_cue_files}",
                )
                _require(
                    info.directory_count <= ADV_MAX_SCAN_DIRS,
                    f"{workload}/{scale}: dirs {info.directory_count} > {ADV_MAX_SCAN_DIRS}",
                )
                _require(
                    len(info.expected_rename_uris) == scale,
                    f"{workload}/{scale}: expected {scale} URIs, got {len(info.expected_rename_uris)}",
                )
                _require(
                    info.expected_rename_edits == scale + 1,
                    f"{workload}/{scale}: expected {scale + 1} edits, got {info.expected_rename_edits}",
                )
                if workload == "risk-dense":
                    _require(
                        info.risk_reject_file is not None and info.risk_reject_line >= 0,
                        f"{workload}/{scale}: missing risk_reject anchor",
                    )
                if workload == "large-source" and scale == 500:
                    _require(
                        2 * 1024 * 1024 <= info.total_utf8_bytes <= 4 * 1024 * 1024,
                        f"large-source/500 total_utf8_bytes ({info.total_utf8_bytes}) outside expected [2 MiB, 4 MiB]",
                    )

    # 3. Verify WorkspaceEdit validator checks exact ranges and rejects missing URIs or shifted spans
    sample_uris = frozenset({"file:///a.cue", "file:///b.cue"})
    sample_ranges = {
        "file:///a.cue": ((0, 0, 0, 8), (5, 0, 5, 8)),
        "file:///b.cue": ((2, 0, 2, 8),),
    }
    ok_edit = {
        "changes": {
            "file:///a.cue": [
                {"range": {"start": {"line": 0, "character": 0}, "end": {"line": 0, "character": 8}}, "newText": "#ServiceV2"},
                {"range": {"start": {"line": 5, "character": 0}, "end": {"line": 5, "character": 8}}, "newText": "#ServiceV2"},
            ],
            "file:///b.cue": [
                {"range": {"start": {"line": 2, "character": 0}, "end": {"line": 2, "character": 8}}, "newText": "#ServiceV2"},
            ],
        }
    }
    u_cnt, e_cnt = verify_workspace_edit(ok_edit, sample_uris, sample_ranges, 3, "#ServiceV2")
    _require(u_cnt == 2 and e_cnt == 3, f"unexpected verified counts: {u_cnt}, {e_cnt}")

    try:
        verify_workspace_edit(
            {"changes": {"file:///a.cue": ok_edit["changes"]["file:///a.cue"]}},
            sample_uris,
            sample_ranges,
            3,
            "#ServiceV2",
        )
    except RuntimeError:
        pass
    else:
        raise RuntimeError("expected verify_workspace_edit to reject missing URI")

    shifted_edit = {
        "changes": {
            "file:///a.cue": ok_edit["changes"]["file:///a.cue"],
            "file:///b.cue": [
                {"range": {"start": {"line": 2, "character": 1}, "end": {"line": 2, "character": 9}}, "newText": "#ServiceV2"},
            ],
        }
    }
    try:
        verify_workspace_edit(shifted_edit, sample_uris, sample_ranges, 3, "#ServiceV2")
    except RuntimeError:
        pass
    else:
        raise RuntimeError("expected verify_workspace_edit to reject shifted edit range")

    # 3b. Verify risk rejection validator requires explicit result=null (rejects missing result key)
    reason = 'string index ["risky_a"] accesses target field'
    verify_risk_rejection_responses(
        {"jsonrpc": "2.0", "id": 7, "result": None},
        {"jsonrpc": "2.0", "id": 8, "error": {"code": -32803, "message": reason}},
        reason,
    )
    try:
        verify_risk_rejection_responses(
            {"jsonrpc": "2.0", "id": 7},
            {"jsonrpc": "2.0", "id": 8, "error": {"code": -32803, "message": reason}},
            reason,
        )
    except RuntimeError:
        pass
    else:
        raise RuntimeError("expected verify_risk_rejection_responses to reject missing 'result' key")

    # 3c. Verify strict legacy baseline rejection classifier rejects unexpected errors / exits / small workspaces
    trunc_msg = "cannot rename safely with incomplete workspace: workspace scan truncated at resource limit"
    ok_code, ok_msg = verify_legacy_budget_rejection(
        {"jsonrpc": "2.0", "id": 1, "result": None},
        {"jsonrpc": "2.0", "id": 2, "error": {"code": -32803, "message": trunc_msg}},
        workload="large-source",
        total_utf8_bytes=2 * 1024 * 1024,
        exit_code=0,
    )
    _require(ok_code == -32803 and "truncated" in ok_msg, f"unexpected valid legacy rejection: {ok_code}, {ok_msg}")

    for label, prep_case, ren_case, wl_case, bytes_case, rc_case in [
        (
            "internal error -32603",
            {"jsonrpc": "2.0", "id": 1, "result": None},
            {"jsonrpc": "2.0", "id": 2, "error": {"code": -32603, "message": trunc_msg}},
            "large-source",
            2 * 1024 * 1024,
            0,
        ),
        (
            "wrong placeholder instead of null",
            {"jsonrpc": "2.0", "id": 1, "result": {"placeholder": "#Other"}},
            {"jsonrpc": "2.0", "id": 2, "error": {"code": -32803, "message": trunc_msg}},
            "large-source",
            2 * 1024 * 1024,
            0,
        ),
        (
            "below legacy 1 MiB cap",
            {"jsonrpc": "2.0", "id": 1, "result": None},
            {"jsonrpc": "2.0", "id": 2, "error": {"code": -32803, "message": trunc_msg}},
            "large-source",
            512 * 1024,
            0,
        ),
        (
            "non-zero exit code",
            {"jsonrpc": "2.0", "id": 1, "result": None},
            {"jsonrpc": "2.0", "id": 2, "error": {"code": -32803, "message": trunc_msg}},
            "large-source",
            2 * 1024 * 1024,
            1,
        ),
        (
            "wrong workload standard",
            {"jsonrpc": "2.0", "id": 1, "result": None},
            {"jsonrpc": "2.0", "id": 2, "error": {"code": -32803, "message": trunc_msg}},
            "standard",
            2 * 1024 * 1024,
            0,
        ),
    ]:
        try:
            verify_legacy_budget_rejection(
                prep_case,
                ren_case,
                workload=wl_case,
                total_utf8_bytes=bytes_case,
                exit_code=rc_case,
            )
        except RuntimeError:
            pass
        else:
            raise RuntimeError(f"expected verify_legacy_budget_rejection to fail on: {label}")

    # 4. Verify process memory tracker works on current Python PID cleanly
    tracker = ProcessMemoryTracker(os.getpid())
    mem = tracker.snapshot_before_shutdown()
    tracker.close()
    _require("metric" in mem and "value_mib" in mem, f"malformed memory dict: {mem}")
    if os.name == "nt":
        _require(mem["metric"] == "peak_working_set_mib", f"unexpected Windows metric: {mem}")
        _require(isinstance(mem["value_mib"], float) and mem["value_mib"] > 0.0, f"bad Windows mem: {mem}")
    elif sys.platform.startswith("linux"):
        _require(mem["metric"] == "peak_rss_mib", f"unexpected Linux metric: {mem}")
        _require(isinstance(mem["value_mib"], float) and mem["value_mib"] > 0.0, f"bad Linux mem: {mem}")

    # 5. Verify Markdown formatting with baseline comparison
    fake_stats = {"min_ms": 1.0, "median_ms": 2.0, "p95_ms": 3.0, "mean_ms": 2.0, "max_ms": 4.0}
    fake_base = {"min_ms": 4.0, "median_ms": 8.0, "p95_ms": 10.0, "mean_ms": 8.0, "max_ms": 12.0}
    fake_report = {
        "methodology": "test methodology",
        "git": {"commit": "abc1234", "tracked_worktree_dirty": False},
        "os": "TestOS",
        "arch": "x86_64",
        "python": "3.12.0",
        "warmup": 3,
        "runs": 20,
        "scales": [50],
        "workloads": ["risk-dense"],
        "primary": {"binary": "new", "source": "explicit", "version": "cuesmith 0.3.3", "sha256": "111111111111"},
        "baseline": {"binary": "old", "source": "baseline_explicit", "version": "cuesmith 0.3.2", "sha256": "222222222222"},
        "results": [
            {
                "workload": "risk-dense",
                "scale": 50,
                "workspace": {
                    "business_cue_files": 50,
                    "cue_mod_files": 1,
                    "packages": 11,
                    "directories": 14,
                    "total_utf8_bytes": 12345,
                    "rename_affected_uris": 50,
                    "rename_total_edits": 51,
                    "workspace_symbol_returned": 50,
                    "workspace_symbol_cap": 200,
                    "semantic_tokens_file_bytes": 400,
                    "semantic_tokens_count": 42,
                    "risk_rejection_verified": True,
                },
                "cold_open_ms": 25.0,
                "workspace_symbol": fake_stats,
                "prepare_rename": fake_stats,
                "rename": fake_stats,
                "prepare_and_rename": fake_stats,
                "semantic_tokens_single_file": fake_stats,
                "memory": {"metric": "peak_rss_mib", "value_mib": 14.5, "os_tracked_peak": True, "note": "ok"},
                "baseline": {
                    "workspace_symbol": fake_base,
                    "prepare_rename": fake_base,
                    "rename": fake_base,
                    "prepare_and_rename": fake_base,
                    "semantic_tokens_single_file": fake_base,
                },
                "speedup_vs_baseline_median": {"rename": 4.0},
            }
        ],
    }
    md = format_markdown(fake_report)
    _require("4.00x" in md and "14.50 MiB (peak RSS)" in md and "semanticTokens` [1 file]" in md, f"bad markdown:\n{md}")

    # 5b. Verify baseline-rejected Markdown formatting does not compute a bogus speedup
    fake_report_rej = dict(fake_report)
    rej_row = dict(fake_report["results"][0])
    rej_row["workload"] = "large-source"
    rej_row["baseline"] = {"rejected": True, "error_code": -32803, "error_message": "workspace scan truncated"}
    rej_row["speedup_vs_baseline_median"] = None
    fake_report_rej["results"] = [rej_row]
    md_rej = format_markdown(fake_report_rej)
    _require("rejected (-32803)" in md_rej and "n/a (baseline rejected)" in md_rej, f"bad rejected markdown:\n{md_rej}")

    print("PASS: scripts/bench_lsp.py self-tests verified (exact 50/200/500 counts across 3 workloads, stats, edit validation, memory, Markdown).")
    return 0


def parse_scales(raw: str) -> list[int]:
    out: list[int] = []
    for part in raw.split(","):
        part = part.strip()
        if not part:
            continue
        v = int(part)
        if v < 2 or v > ADV_MAX_SCAN_FILES:
            raise ValueError(f"scale {v} out of supported range [2, {ADV_MAX_SCAN_FILES}]")
        out.append(v)
    if not out:
        raise ValueError("--scales must contain at least one integer")
    return out


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="CueSmith reproducible multi-file workspace LSP 3.17 benchmark."
    )
    parser.add_argument("--self-test", action="store_true", help="Run offline benchmark harness self-tests.")
    parser.add_argument(
        "--scales",
        type=str,
        default="50,200,500",
        help="Comma-separated exact business .cue file counts (default: 50,200,500).",
    )
    parser.add_argument(
        "--workload",
        choices=("standard", "risk-dense", "large-source", "both", "all"),
        default="both",
        help="Workspace workload(s) to benchmark (default: both = standard + risk-dense; all = includes large-source).",
    )
    parser.add_argument(
        "--verify-over-budget",
        action="store_true",
        help="Also verify that a >16 MiB cumulative workspace is rejected fail-closed (-32803).",
    )
    parser.add_argument("--warmup", type=int, default=3, help="Warmup iterations per operation (default: 3).")
    parser.add_argument("--runs", type=int, default=20, help="Measured iterations per operation (default: 20).")
    parser.add_argument("--cuesmith-bin", type=str, default=None, help="Explicit path to primary cuesmith binary.")
    parser.add_argument(
        "--compare-bin",
        type=str,
        default=None,
        help="Optional baseline cuesmith binary (e.g. v0.3.2) for apples-to-apples speedup comparison.",
    )
    parser.add_argument("--json", action="store_true", help="Emit structured JSON benchmark report.")
    parser.add_argument("--out-json", type=str, default=None, help="Write UTF-8 JSON benchmark report to PATH.")
    parser.add_argument("--markdown", action="store_true", help="Emit Markdown table report (default).")
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    root = repo_root()
    scales = parse_scales(args.scales)
    if args.workload == "both":
        workloads = ["standard", "risk-dense"]
    elif args.workload == "all":
        workloads = ["standard", "risk-dense", "large-source"]
    else:
        workloads = [args.workload]
    primary_bin, primary_source = resolve_or_build_cli_bin(root, args.cuesmith_bin)
    compare_bin: Optional[Path] = None
    if args.compare_bin:
        compare_bin = Path(args.compare_bin).resolve()
        if not compare_bin.is_file():
            raise FileNotFoundError(f"--compare-bin not found: {compare_bin}")

    report = run_suite(
        root,
        primary_bin,
        primary_source,
        compare_bin=compare_bin,
        scales=scales,
        workloads=workloads,
        warmup=args.warmup,
        runs=args.runs,
    )
    if args.verify_over_budget:
        report["over_budget_verification"] = verify_over_budget_rejection(primary_bin)
    if args.out_json:
        Path(args.out_json).write_text(
            json.dumps(report, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8",
            newline="\n",
        )
    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(format_markdown(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
