#!/usr/bin/env python3
"""Reproducible end-to-end CLI wall-clock latency benchmark for CueSmith.

Measures native CLI latency (including OS process startup; build time is
excluded) across 6 representative immutable workloads in examples/.
Verifies cross-run output stability symmetrically across all measured runs
for both CueSmith and official `cue` (outside the timing window), verifies
output semantic equivalence across all comparable workloads (`eval`, `vet`,
`fmt` via full 3x2 original/cuesmith/cue cross-evaluation matrix), records
full 64-char SHA-256 binary digests, versions, commit SHA and worktree dirty
state, and reports explicit `skipped` reasons for non-comparable workloads or
when `cue` is absent from PATH.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from decimal import Decimal
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from typing import Any, Callable, Optional


@dataclass(frozen=True)
class WorkloadSpec:
    name: str
    description: str
    args: tuple[str, ...]
    cwd_rel: str
    expected_exit: int
    stdin_rel: Optional[str] = None
    json_assert: Optional[str] = None
    cue_args: Optional[tuple[str, ...]] = None
    cue_skip_reason: Optional[str] = None
    fmt_eval_module_rel: Optional[str] = None
    fmt_eval_target_rel: Optional[str] = None
    fmt_eval_args: tuple[str, ...] = ("eval", "--out", "json", "./app")


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _require(cond: bool, msg: str) -> None:
    if not cond:
        raise RuntimeError(msg)


def default_workloads() -> list[WorkloadSpec]:
    return [
        WorkloadSpec(
            name="eval",
            description="Evaluate multi-pkg module ./app to concrete JSON",
            args=("eval", "--out", "json", "./app"),
            cwd_rel="examples/multi-pkg-mod",
            expected_exit=0,
            json_assert="non_empty",
            cue_args=("eval", "--out", "json", "./app"),
        ),
        WorkloadSpec(
            name="vet",
            description="Validate multi-pkg module ./app constraints",
            args=("vet", "./app"),
            cwd_rel="examples/multi-pkg-mod",
            expected_exit=0,
            cue_args=("vet", "./app"),
        ),
        WorkloadSpec(
            name="diff-schema",
            description="OpenAPI v1 vs v2 breaking schema diff (--format json)",
            args=(
                "diff-schema",
                "--format",
                "json",
                "--fail-on-breaking",
                "examples/schema-compat-gate/openapi-v1.yaml",
                "examples/schema-compat-gate/openapi-v2.yaml",
            ),
            cwd_rel=".",
            expected_exit=1,
            json_assert="diff_breaking",
            cue_args=None,
            cue_skip_reason="no equivalent cross-format diff-schema CI gate in official cue",
        ),
        WorkloadSpec(
            name="trim",
            description="Equivalence-proven trim check on multi-pkg ./app",
            args=("trim", "--check", "./app"),
            cwd_rel="examples/multi-pkg-mod",
            expected_exit=0,
            cue_args=None,
            cue_skip_reason="official cue trim has no read-only --check mode with equivalence self-proof",
        ),
        WorkloadSpec(
            name="graph",
            description="Resolve package dependency graph JSON (w/ stdlib)",
            args=("graph", "--format", "json", "--include-stdlib", "./app"),
            cwd_rel="examples/multi-pkg-mod",
            expected_exit=0,
            json_assert="graph",
            cue_args=None,
            cue_skip_reason="no equivalent graph --format json --include-stdlib subcommand in official cue",
        ),
        WorkloadSpec(
            name="fmt",
            description="Format CUE source via immutable stdin stream",
            args=("fmt", "-"),
            cwd_rel=".",
            expected_exit=0,
            stdin_rel="examples/multi-pkg-mod/app/api.cue",
            cue_args=("fmt", "-"),
            fmt_eval_module_rel="examples/multi-pkg-mod",
            fmt_eval_target_rel="app/api.cue",
            fmt_eval_args=("eval", "--out", "json", "./app"),
        ),
    ]


def parse_json_exact(payload: bytes, *, label: str) -> Any:
    """Parse JSON preserving exact decimal precision via Decimal (no IEEE-754 loss)."""
    try:
        text = payload.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise RuntimeError(f"{label}: invalid UTF-8 JSON output: {exc}") from exc
    try:
        return json.loads(text, parse_float=Decimal, parse_int=int)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"{label}: invalid JSON output: {exc}\n{text[:400]}") from exc


def json_values_equal(a: Any, b: Any) -> bool:
    """Exact structural & lossless numeric comparison for JSON values parsed with Decimal."""
    if isinstance(a, bool) or isinstance(b, bool):
        return type(a) is type(b) and a == b
    if isinstance(a, (int, Decimal)) and isinstance(b, (int, Decimal)):
        da = a if isinstance(a, Decimal) else Decimal(a)
        db = b if isinstance(b, Decimal) else Decimal(b)
        if da.is_nan() or db.is_nan():
            return False
        return da == db
    if type(a) is not type(b):
        return False
    if isinstance(a, list):
        return len(a) == len(b) and all(json_values_equal(x, y) for x, y in zip(a, b))
    if isinstance(a, dict):
        if a.keys() != b.keys():
            return False
        return all(json_values_equal(a[k], b[k]) for k in a)
    return a == b


def validate_output(spec: WorkloadSpec, rc: int, stdout_bytes: bytes, stderr_bytes: bytes) -> None:
    if rc != spec.expected_exit:
        err = stderr_bytes.decode("utf-8", errors="replace").strip()
        raise RuntimeError(
            f"Workload '{spec.name}' returned exit {rc} (expected {spec.expected_exit}): {err}"
        )
    if spec.json_assert == "non_empty":
        parsed = parse_json_exact(stdout_bytes, label=f"cuesmith {spec.name}")
        if not parsed:
            raise RuntimeError(f"Workload '{spec.name}' produced empty JSON output")
    elif spec.json_assert == "diff_breaking":
        parsed = parse_json_exact(stdout_bytes, label=f"cuesmith {spec.name}")
        if not isinstance(parsed, dict) or parsed.get("compatible") is not False:
            raise RuntimeError(f"Workload '{spec.name}' expected compatible=false")
    elif spec.json_assert == "graph":
        parsed = parse_json_exact(stdout_bytes, label=f"cuesmith {spec.name}")
        if not isinstance(parsed, dict) or "root" not in parsed or not isinstance(parsed.get("nodes"), list):
            raise RuntimeError(f"Workload '{spec.name}' produced malformed graph JSON")
    elif spec.name == "fmt":
        try:
            text = stdout_bytes.decode("utf-8")
        except UnicodeDecodeError as exc:
            raise RuntimeError(f"Workload 'fmt' produced invalid UTF-8 output: {exc}") from exc
        if not text.strip():
            raise RuntimeError("Workload 'fmt' produced empty formatted output")


def _verify_run_stability(
    spec: WorkloadSpec,
    *,
    tool_label: str,
    ref_out: bytes,
    ref_json: Any,
    cur_out: bytes,
    run_idx: int,
) -> None:
    """Verify every measured run produces output consistent with the established reference."""
    if spec.json_assert is not None:
        if cur_out != ref_out:
            cur_json = parse_json_exact(cur_out, label=f"{tool_label} {spec.name} run {run_idx}")
            if not json_values_equal(ref_json, cur_json):
                raise RuntimeError(
                    f"{tool_label} output drifted semantically on '{spec.name}' at measured run {run_idx}"
                )
    elif spec.name == "fmt":
        if cur_out != ref_out:
            raise RuntimeError(
                f"{tool_label} output was non-deterministic on '{spec.name}' at measured run {run_idx}"
            )
    else:
        if cur_out != ref_out:
            raise RuntimeError(
                f"{tool_label} output was non-deterministic on '{spec.name}' at measured run {run_idx}"
            )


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


def git_metadata(root: Path) -> dict[str, Any]:
    full_proc = subprocess.run(
        ["git", "rev-parse", "HEAD"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    commit_full = full_proc.stdout.strip() if full_proc.returncode == 0 and full_proc.stdout.strip() else "unknown"
    short_proc = subprocess.run(
        ["git", "rev-parse", "--short", "HEAD"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    commit_short = short_proc.stdout.strip() if short_proc.returncode == 0 and short_proc.stdout.strip() else "unknown"
    dirty_proc = subprocess.run(
        ["git", "status", "--porcelain", "--untracked-files=no"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    dirty = bool(dirty_proc.stdout.strip()) if dirty_proc.returncode == 0 else False
    return {
        "commit": commit_short,
        "commit_full": commit_full,
        "tracked_worktree_dirty": dirty,
    }


def git_short_sha(root: Path) -> str:
    return str(git_metadata(root)["commit"])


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


def probe_cue_version(cue_bin: Path) -> str:
    if not cue_bin.is_file():
        return "unknown"
    try:
        proc = subprocess.run(
            [str(cue_bin), "version"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=10,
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
    ext = ".exe" if os.name == "nt" else ""
    native_candidate = (
        root / "_build" / "native" / "release" / "build" / "cmd" / "cuesmith" / f"cuesmith{ext}"
    )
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
    try:
        info = json.loads(proc.stdout.strip().splitlines()[-1])
        bin_path = Path(info["binary"]).resolve()
        if bin_path.is_file():
            return bin_path, "built"
    except Exception:
        pass
    if not native_candidate.is_file():
        raise FileNotFoundError(f"Expected built CLI binary at {native_candidate}")
    return native_candidate, "built"


def resolve_cue_binary(compare_cue: bool, explicit_cue_bin: Optional[str]) -> tuple[Optional[Path], Optional[str]]:
    """Resolve official `cue` binary path.

    - If `explicit_cue_bin` is provided, it MUST exist as a regular file (fails hard otherwise).
    - If `compare_cue` is True without `explicit_cue_bin`, resolves `cue` on PATH or returns
      (None, skip_reason) when absent.
    """
    if explicit_cue_bin is not None:
        p = Path(explicit_cue_bin).resolve()
        if not p.is_file():
            raise FileNotFoundError(f"Explicit --cue-bin binary not found: {p}")
        return p, None
    if not compare_cue:
        return None, None
    found = shutil.which("cue")
    if not found:
        return None, "official 'cue' binary not found on PATH"
    return Path(found).resolve(), None


def default_exec_runner(
    cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
) -> tuple[int, bytes, bytes, float]:
    t0 = time.perf_counter()
    proc = subprocess.run(
        cmd,
        cwd=str(cwd),
        input=stdin_data,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    dt_ms = (time.perf_counter() - t0) * 1000.0
    return proc.returncode, proc.stdout, proc.stderr, dt_ms


def _verify_fmt_equivalence(
    spec: WorkloadSpec,
    root: Path,
    cwd: Path,
    cuesmith_bin: Path,
    cue_bin: Path,
    orig_stdin_bytes: Optional[bytes],
    cs_fmt_bytes: bytes,
    cue_fmt_bytes: bytes,
    runner: Callable[[list[str], Path, Optional[bytes]], tuple[int, bytes, bytes, float]],
) -> dict[str, Any]:
    """Verify validity, idempotence, bidirectional cross-parsing, and 3x2 semantic equivalence."""
    # 1. UTF-8 & non-empty validity
    try:
        cs_text = cs_fmt_bytes.decode("utf-8")
        cue_text = cue_fmt_bytes.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise RuntimeError(f"fmt equivalence check failed: non-UTF-8 formatted output: {exc}") from exc
    _require(bool(cs_text.strip()), "fmt equivalence check failed: cuesmith fmt output is empty")
    _require(bool(cue_text.strip()), "fmt equivalence check failed: official cue fmt output is empty")

    # 2. Idempotence for both formatters
    rc2, cs_fmt2, err2, _ = runner([str(cuesmith_bin), *spec.args], cwd, cs_fmt_bytes)
    _require(
        rc2 == 0,
        f"cuesmith fmt is not idempotent (exit {rc2}): {err2.decode('utf-8', errors='replace')}",
    )
    _require(cs_fmt2 == cs_fmt_bytes, "cuesmith fmt output changed on second pass (not idempotent)")

    assert spec.cue_args is not None
    rc3, cue_fmt2, err3, _ = runner([str(cue_bin), *spec.cue_args], cwd, cue_fmt_bytes)
    _require(
        rc3 == 0,
        f"official cue fmt is not idempotent (exit {rc3}): {err3.decode('utf-8', errors='replace')}",
    )
    _require(cue_fmt2 == cue_fmt_bytes, "official cue fmt output changed on second pass (not idempotent)")

    # 3. Bidirectional cross-parser validity (cuesmith accepts cue output AND cue accepts cuesmith output)
    rc4, cs_of_cue, err4, _ = runner([str(cuesmith_bin), *spec.args], cwd, cue_fmt_bytes)
    _require(
        rc4 == 0,
        f"cuesmith rejected official cue fmt output (exit {rc4}): {err4.decode('utf-8', errors='replace')}",
    )
    rc5, cue_of_cs, err5, _ = runner([str(cue_bin), *spec.cue_args], cwd, cs_fmt_bytes)
    _require(
        rc5 == 0,
        f"official cue rejected cuesmith fmt output (exit {rc5}): {err5.decode('utf-8', errors='replace')}",
    )

    # 4. Complete 3x2 semantic equivalence matrix:
    #    Inputs:  [original unmodified, cuesmith-formatted, official cue-formatted]
    #    Engines: [cuesmith eval --out json, official cue eval --out json]
    #    All 6 JSON outputs must match the original unmodified baseline via exact Decimal equality.
    if spec.fmt_eval_module_rel and spec.fmt_eval_target_rel:
        mod_src = (root / spec.fmt_eval_module_rel).resolve()
        _require(mod_src.is_dir(), f"fmt semantic check module dir missing: {mod_src}")
        with tempfile.TemporaryDirectory(prefix="cuesmith-bench-fmt-sem-") as tmp:
            tmp_path = Path(tmp)
            dir_orig = tmp_path / "orig_mod"
            dir_cs = tmp_path / "cs_mod"
            dir_cue = tmp_path / "cue_mod"
            shutil.copytree(mod_src, dir_orig)
            shutil.copytree(mod_src, dir_cs)
            shutil.copytree(mod_src, dir_cue)
            (dir_cs / spec.fmt_eval_target_rel).write_bytes(cs_fmt_bytes)
            (dir_cue / spec.fmt_eval_target_rel).write_bytes(cue_fmt_bytes)

            variants = (
                ("original", dir_orig),
                ("cuesmith_fmt", dir_cs),
                ("cue_fmt", dir_cue),
            )
            engines = (
                ("cuesmith", [str(cuesmith_bin), *spec.fmt_eval_args]),
                ("cue", [str(cue_bin), *spec.fmt_eval_args]),
            )
            unset = object()
            baseline_val: Any = unset
            for var_name, var_dir in variants:
                for eng_name, eval_cmd in engines:
                    e_rc, e_out, e_err, _ = runner(eval_cmd, var_dir, None)
                    _require(
                        e_rc == 0,
                        f"{eng_name} eval failed on {var_name} source (exit {e_rc}): "
                        f"{e_err.decode('utf-8', errors='replace')}",
                    )
                    parsed = parse_json_exact(e_out, label=f"fmt 3x2 matrix ({eng_name} on {var_name})")
                    if baseline_val is unset:
                        baseline_val = parsed
                    else:
                        _require(
                            json_values_equal(baseline_val, parsed),
                            f"fmt semantic equivalence mismatch: {eng_name} eval on {var_name} "
                            "differs from original unmodified module baseline",
                        )
    else:
        _require(orig_stdin_bytes is not None, "fmt stdin semantic check requires original stdin bytes")
        variants_stdin = (
            ("original", orig_stdin_bytes),
            ("cuesmith_fmt", cs_fmt_bytes),
            ("cue_fmt", cue_fmt_bytes),
        )
        engines_stdin = (
            ("cuesmith", [str(cuesmith_bin), "eval", "--out", "json", "-"]),
            ("cue", [str(cue_bin), "eval", "--out", "json", "-"]),
        )
        unset = object()
        baseline_val = unset
        for var_name, payload in variants_stdin:
            for eng_name, eval_cmd in engines_stdin:
                e_rc, e_out, e_err, _ = runner(eval_cmd, cwd, payload)
                _require(
                    e_rc == 0,
                    f"{eng_name} eval failed on {var_name} stdin (exit {e_rc}): "
                    f"{e_err.decode('utf-8', errors='replace')}",
                )
                parsed = parse_json_exact(e_out, label=f"fmt stdin 3x2 matrix ({eng_name} on {var_name})")
                if baseline_val is unset:
                    baseline_val = parsed
                else:
                    _require(
                        json_values_equal(baseline_val, parsed),
                        f"fmt stdin semantic equivalence mismatch: {eng_name} on {var_name}",
                    )

    return {
        "status": "verified",
        "equivalence": "valid_idempotent_cross_parsed_and_3x2_semantically_equal",
        "byte_identical": cs_fmt_bytes == cue_fmt_bytes,
        "cuesmith_reformatted_identical": cs_of_cue == cs_fmt_bytes,
        "cue_reformatted_identical": cue_of_cs == cue_fmt_bytes,
        "matrix_checks_passed": 6,
    }


def _verify_cue_equivalence(
    spec: WorkloadSpec,
    root: Path,
    cwd: Path,
    cuesmith_bin: Path,
    cue_bin: Path,
    orig_stdin_bytes: Optional[bytes],
    cs_rc: int,
    cs_out: bytes,
    cue_rc: int,
    cue_out: bytes,
    cue_err: bytes,
    runner: Callable[[list[str], Path, Optional[bytes]], tuple[int, bytes, bytes, float]],
) -> dict[str, Any]:
    if cue_rc != spec.expected_exit or cue_rc != cs_rc:
        err = cue_err.decode("utf-8", errors="replace").strip()
        raise RuntimeError(
            f"Official cue workload '{spec.name}' exit mismatch: cue={cue_rc}, "
            f"cuesmith={cs_rc}, expected={spec.expected_exit}: {err}"
        )

    if spec.name == "eval":
        cs_val = parse_json_exact(cs_out, label="cuesmith eval")
        cue_val = parse_json_exact(cue_out, label="official cue eval")
        if not json_values_equal(cs_val, cue_val):
            raise RuntimeError(
                "Semantic mismatch on 'eval': cuesmith JSON output differs from official cue output"
            )
        return {
            "status": "verified",
            "equivalence": "json_decimal_exact",
        }

    if spec.name == "vet":
        return {
            "status": "verified",
            "equivalence": "exit_pass_fail_match",
            "expected_exit": spec.expected_exit,
        }

    if spec.name == "fmt":
        return _verify_fmt_equivalence(
            spec,
            root,
            cwd,
            cuesmith_bin,
            cue_bin,
            orig_stdin_bytes,
            cs_out,
            cue_out,
            runner,
        )

    raise RuntimeError(f"No semantic comparator implemented for comparable workload '{spec.name}'")


def run_benchmark(
    root: Path,
    cuesmith_bin: Path,
    workloads: list[WorkloadSpec],
    runs: int,
    warmup: int,
    compare_cue: bool = False,
    cue_bin: Optional[str] = None,
    binary_source: str = "built",
    cuesmith_version: Optional[str] = None,
    cue_version: Optional[str] = None,
    runner: Callable[[list[str], Path, Optional[bytes]], tuple[int, bytes, bytes, float]] = default_exec_runner,
) -> dict[str, Any]:
    if runs < 1:
        raise ValueError("--runs must be >= 1")
    if warmup < 0:
        raise ValueError("--warmup must be >= 0")

    effective_compare = compare_cue or (cue_bin is not None)
    resolved_cue_path, cue_skip_reason = resolve_cue_binary(effective_compare, cue_bin)

    rows: list[dict[str, Any]] = []

    for spec in workloads:
        cwd = (root / spec.cwd_rel).resolve()
        stdin_bytes: Optional[bytes] = None
        if spec.stdin_rel is not None:
            stdin_bytes = (root / spec.stdin_rel).read_bytes()

        cmd = [str(cuesmith_bin), *spec.args]
        for _ in range(warmup):
            rc, out, err, _ = runner(cmd, cwd, stdin_bytes)
            validate_output(spec, rc, out, err)

        samples_ms: list[float] = []
        cs_measured_outputs: list[tuple[int, bytes, bytes]] = []
        for _ in range(runs):
            rc, out, err, dt_ms = runner(cmd, cwd, stdin_bytes)
            samples_ms.append(dt_ms)
            cs_measured_outputs.append((rc, out, err))

        # Validate & verify cross-run output stability outside the timing window
        cs_ref_rc, cs_ref_out, cs_ref_err = cs_measured_outputs[0]
        validate_output(spec, cs_ref_rc, cs_ref_out, cs_ref_err)
        cs_ref_json = (
            parse_json_exact(cs_ref_out, label=f"cuesmith {spec.name} run 0")
            if spec.json_assert is not None
            else None
        )
        for run_idx, (rc, out, err) in enumerate(cs_measured_outputs[1:], start=1):
            validate_output(spec, rc, out, err)
            _verify_run_stability(
                spec,
                tool_label="cuesmith",
                ref_out=cs_ref_out,
                ref_json=cs_ref_json,
                cur_out=out,
                run_idx=run_idx,
            )

        row: dict[str, Any] = {
            "name": spec.name,
            "description": spec.description,
            "cuesmith": compute_stats(samples_ms),
        }

        if effective_compare:
            if spec.cue_args is None:
                row["cue_comparison"] = {
                    "status": "skipped",
                    "reason": spec.cue_skip_reason or "workload not comparable with official cue",
                }
            elif resolved_cue_path is None:
                row["cue_comparison"] = {
                    "status": "skipped",
                    "reason": cue_skip_reason or "official 'cue' binary unavailable",
                }
            else:
                cue_cmd = [str(resolved_cue_path), *spec.cue_args]
                for _ in range(warmup):
                    rc, _, err, _ = runner(cue_cmd, cwd, stdin_bytes)
                    if rc != spec.expected_exit:
                        raise RuntimeError(
                            f"Official cue warmup failed on '{spec.name}' (exit {rc}, expected {spec.expected_exit}): "
                            f"{err.decode('utf-8', errors='replace').strip()}"
                        )

                cue_samples: list[float] = []
                cue_measured_outputs: list[tuple[int, bytes, bytes]] = []
                for _ in range(runs):
                    rc, out, err, dt_ms = runner(cue_cmd, cwd, stdin_bytes)
                    cue_samples.append(dt_ms)
                    cue_measured_outputs.append((rc, out, err))

                # Symmetrically verify official cue stability across ALL measured runs outside timing
                cue_ref_rc, cue_ref_out, cue_ref_err = cue_measured_outputs[0]
                if cue_ref_rc != spec.expected_exit:
                    raise RuntimeError(
                        f"Official cue run 0 failed on '{spec.name}' (exit {cue_ref_rc}, expected {spec.expected_exit}): "
                        f"{cue_ref_err.decode('utf-8', errors='replace').strip()}"
                    )
                cue_ref_json = (
                    parse_json_exact(cue_ref_out, label=f"official cue {spec.name} run 0")
                    if spec.json_assert is not None
                    else None
                )
                for run_idx, (rc, out, err) in enumerate(cue_measured_outputs[1:], start=1):
                    if rc != spec.expected_exit:
                        raise RuntimeError(
                            f"Official cue run {run_idx} failed on '{spec.name}' (exit {rc}, expected {spec.expected_exit}): "
                            f"{err.decode('utf-8', errors='replace').strip()}"
                        )
                    _verify_run_stability(
                        spec,
                        tool_label="official cue",
                        ref_out=cue_ref_out,
                        ref_json=cue_ref_json,
                        cur_out=out,
                        run_idx=run_idx,
                    )

                cmp_meta = _verify_cue_equivalence(
                    spec,
                    root,
                    cwd,
                    cuesmith_bin,
                    resolved_cue_path,
                    stdin_bytes,
                    cs_ref_rc,
                    cs_ref_out,
                    cue_ref_rc,
                    cue_ref_out,
                    cue_ref_err,
                    runner,
                )
                cue_stats = compute_stats(cue_samples)
                row["cue"] = cue_stats
                row["cue_comparison"] = cmp_meta
                if cue_stats["median_ms"] > 0:
                    row["median_ratio_vs_cue"] = round(
                        row["cuesmith"]["median_ms"] / cue_stats["median_ms"],
                        2,
                    )

        rows.append(row)

    git_meta = git_metadata(root)
    cs_sha_full = file_sha256_full(cuesmith_bin)
    resolved_ver = cuesmith_version if cuesmith_version is not None else probe_cli_version(cuesmith_bin)

    cue_sha_full: Optional[str] = None
    resolved_cue_ver: Optional[str] = None
    if resolved_cue_path is not None:
        cue_sha_full = file_sha256_full(resolved_cue_path)
        resolved_cue_ver = cue_version if cue_version is not None else probe_cue_version(resolved_cue_path)
        if cue_version is None and resolved_cue_ver == "unknown":
            raise RuntimeError(
                f"Failed to probe official cue version from {resolved_cue_path}; binary may be broken"
            )

    return {
        "methodology": (
            "End-to-end native CLI wall-clock latency (includes OS process startup; build time excluded; "
            "all measured runs verified for stability and semantic equivalence outside timing)"
        ),
        "commit": git_meta["commit"],
        "commit_full": git_meta["commit_full"],
        "tracked_worktree_dirty": git_meta["tracked_worktree_dirty"],
        "os": platform.platform(),
        "arch": platform.machine(),
        "python": platform.python_version(),
        "runs": runs,
        "warmup": warmup,
        "cuesmith_bin": str(cuesmith_bin),
        "binary_source": binary_source,
        "bin_sha256": cs_sha_full,
        "bin_sha256_short": cs_sha_full[:12] if cs_sha_full != "unknown" else "unknown",
        "cuesmith_version": resolved_ver,
        "compare_cue_requested": effective_compare,
        "cue_bin": str(resolved_cue_path) if resolved_cue_path is not None else None,
        "cue_bin_sha256": cue_sha_full,
        "cue_version": resolved_cue_ver,
        "cue_skip_reason": cue_skip_reason,
        "workloads": rows,
    }


def format_markdown(report: dict[str, Any]) -> str:
    show_cue_cols = bool(report.get("compare_cue_requested")) or any(
        "cue" in w or "cue_comparison" in w for w in report["workloads"]
    )
    dirty_note = " (dirty tracked worktree)" if report.get("tracked_worktree_dirty") else ""
    cue_env = ""
    if report.get("cue_bin"):
        cue_env = (
            f", official `{report.get('cue_version', 'unknown')}` "
            f"(sha256 `{report.get('cue_bin_sha256', 'unknown')}`)"
        )
    elif report.get("compare_cue_requested"):
        cue_env = f", official `cue` skipped ({report.get('cue_skip_reason', 'unavailable')})"

    lines = [
        "### CueSmith Native CLI Wall-Clock Latency",
        "",
        f"- **Methodology:** {report['methodology']}",
        (
            f"- **Environment:** commit `{report['commit']}`{dirty_note}, "
            f"binary `{report.get('cuesmith_version', 'unknown')}` "
            f"(`{report.get('binary_source', 'unknown')}`, sha256 `{report.get('bin_sha256', 'unknown')}`)"
            f"{cue_env}, OS `{report['os']}` (`{report['arch']}`), Python `{report['python']}`, "
            f"warmup={report['warmup']}, runs={report['runs']}"
        ),
        "",
    ]
    if show_cue_cols:
        lines.append(
            "| Workload | Description | Min (ms) | Median (ms) | p95 (ms) | Mean (ms) | Official `cue` Median (ms) | Ratio (`cuesmith/cue`) | Equivalence |"
        )
        lines.append("| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |")
    else:
        lines.append("| Workload | Description | Min (ms) | Median (ms) | p95 (ms) | Mean (ms) |")
        lines.append("| :--- | :--- | ---: | ---: | ---: | ---: |")

    for w in report["workloads"]:
        s = w["cuesmith"]
        base = (
            f"| `{w['name']}` | {w['description']} | {s['min_ms']:.2f} | "
            f"**{s['median_ms']:.2f}** | {s['p95_ms']:.2f} | {s['mean_ms']:.2f} |"
        )
        if show_cue_cols:
            cmp_info = w.get("cue_comparison") or {}
            if "cue" in w:
                ratio = w.get("median_ratio_vs_cue")
                ratio_s = f"{ratio:.2f}x" if ratio is not None else "n/a"
                eq_s = f"verified ({cmp_info.get('equivalence', 'ok')})"
                base += f" {w['cue']['median_ms']:.2f} | {ratio_s} | {eq_s} |"
            else:
                reason = cmp_info.get("reason", "skipped")
                base += f" skipped | — | skipped ({reason}) |"
        lines.append(base)
    lines.append("")
    return "\n".join(lines)


def run_self_tests() -> int:
    # 1. Statistics accuracy & exact Decimal JSON equality
    stats = compute_stats([10.0, 20.0, 30.0, 40.0, 50.0])
    _require(stats["min_ms"] == 10.0 and stats["median_ms"] == 30.0, f"bad stats: {stats}")
    _require(stats["p95_ms"] == 50.0 and stats["mean_ms"] == 30.0, f"bad stats: {stats}")

    _require(
        json_values_equal(
            parse_json_exact(b'{"x": 1.00000000000000001, "b": true}', label="a"),
            parse_json_exact(b'{"b": true, "x": 1.00000000000000001}', label="b"),
        ),
        "exact high-precision Decimal JSON objects should match",
    )
    _require(
        not json_values_equal(
            parse_json_exact(b'{"x": 1.00000000000000001}', label="a"),
            parse_json_exact(b'{"x": 1.00000000000000002}', label="b"),
        ),
        "high-precision Decimal JSON difference must NOT be lost to IEEE-754 float rounding",
    )
    _require(
        not json_values_equal(
            parse_json_exact(b'{"x": true}', label="a"),
            parse_json_exact(b'{"x": 1}', label="b"),
        ),
        "bool true must not equal int 1",
    )

    # 2. Fake workload execution + 3x2 fmt matrix + full 64-char SHA-256 + skipped reasons
    with tempfile.TemporaryDirectory(prefix="cuesmith-bench-self-") as tmp:
        tmp_root = Path(tmp)
        api_dir = tmp_root / "examples" / "multi-pkg-mod" / "app"
        api_dir.mkdir(parents=True)
        (api_dir / "api.cue").write_bytes(b"package app\na: 1\n")
        (tmp_root / "examples" / "schema-compat-gate").mkdir(parents=True)
        fake_bin = tmp_root / "cuesmith-fake"
        fake_bin.write_text("fake-cuesmith-binary", encoding="utf-8")
        fake_cue = tmp_root / "cue-fake"
        fake_cue.write_text("fake-cue-binary", encoding="utf-8")

        calls: list[tuple[list[str], Path, Optional[bytes]]] = []

        def fake_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            calls.append((cmd, cwd, stdin_data))
            is_cue = Path(cmd[0]).name == "cue-fake"
            sub = cmd[1]
            if sub == "eval":
                api_file = cwd / "app" / "api.cue"
                if api_file.is_file():
                    txt = api_file.read_text(encoding="utf-8")
                    if "a: 2" in txt or "a:  2" in txt:
                        return 0, b'{"a":2}\n', b"", 12.5
                    if "ONLY_CUESMITH" in txt and is_cue:
                        return 1, b"", b"cue syntax error: unexpected token", 12.5
                return 0, b'{"a": 1, "ratio": 0.10000000000000001}\n', b"", 12.5
            if sub == "vet":
                return 0, b"", b"", 9.0
            if sub == "diff-schema":
                return 1, b'{"compatible":false}\n', b"", 15.0
            if sub == "trim":
                return 0, b"", b"", 18.0
            if sub == "graph":
                return 0, b'{"root":"r","nodes":[{"id":"r"}]}\n', b"", 11.0
            if sub == "fmt":
                # Deliberately emit different whitespace for cue vs cuesmith to verify
                # semantic equivalence does NOT require byte-identical formatting.
                if is_cue:
                    if stdin_data and b"ONLY_CUESMITH" in stdin_data:
                        return 1, b"", b"cue fmt syntax error", 7.5
                    return 0, b"package app\n\na: 1\n", b"", 7.5
                return 0, b"package app\na: 1\n", b"", 8.0
            raise AssertionError(f"Unexpected cmd: {cmd}")

        report = run_benchmark(
            root=tmp_root,
            cuesmith_bin=fake_bin,
            workloads=default_workloads(),
            runs=3,
            warmup=1,
            compare_cue=True,
            cue_bin=str(fake_cue),
            binary_source="explicit",
            cuesmith_version="cuesmith 0.3.3-test",
            cue_version="cue version v0.12.1-test",
            runner=fake_runner,
        )
        _require(len(report["workloads"]) == 6, f"expected 6 workloads, got {len(report['workloads'])}")
        _require(len(report["bin_sha256"]) == 64, f"expected 64-char bin_sha256, got {report['bin_sha256']!r}")
        _require(len(report["cue_bin_sha256"]) == 64, f"expected 64-char cue_bin_sha256, got {report['cue_bin_sha256']!r}")
        by_name = {w["name"]: w for w in report["workloads"]}
        _require(by_name["eval"]["cue_comparison"]["status"] == "verified", "eval should verify")
        _require(by_name["vet"]["cue_comparison"]["status"] == "verified", "vet should verify")
        _require(
            by_name["fmt"]["cue_comparison"]["status"] == "verified"
            and by_name["fmt"]["cue_comparison"]["byte_identical"] is False
            and by_name["fmt"]["cue_comparison"]["matrix_checks_passed"] == 6,
            f"fmt should pass full 3x2 semantic matrix despite whitespace diff: {by_name['fmt']}",
        )
        for skipped_name in ("diff-schema", "trim", "graph"):
            _require(
                by_name[skipped_name]["cue_comparison"]["status"] == "skipped"
                and bool(by_name[skipped_name]["cue_comparison"]["reason"]),
                f"{skipped_name} must record explicit skipped reason",
            )

        md = format_markdown(report)
        _require(report["bin_sha256"] in md and report["cue_bin_sha256"] in md, "Markdown missing full SHA-256")
        _require("Official `cue` Median (ms)" in md and "Equivalence" in md, "Markdown missing comparison cols")
        _require("skipped (" in md, "Markdown must show explicit skipped reasons")
        _require((api_dir / "api.cue").read_bytes() == b"package app\na: 1\n", "fixture mutated!")

        # 3. Fault injection (B3): cuesmith eval wrong on intermediate run, correct on final run MUST fail
        cs_eval_count = {"n": 0}

        def flaky_cs_eval_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cuesmith-fake" and cmd[1] == "eval":
                cs_eval_count["n"] += 1
                if cs_eval_count["n"] == 2:
                    return 0, b'{"a": 999}\n', b"", 10.0
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[0]],
                runs=3,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=flaky_cs_eval_runner,
            )
        except RuntimeError as exc:
            _require("drifted semantically" in str(exc), f"unexpected flaky eval error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError when cuesmith eval drifts on intermediate measured run")

        # 4. Fault injection (B3): cuesmith fmt wrong on intermediate run, correct on final run MUST fail
        cs_fmt_count = {"n": 0}

        def flaky_cs_fmt_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cuesmith-fake" and cmd[1] == "fmt":
                cs_fmt_count["n"] += 1
                if cs_fmt_count["n"] == 2:
                    return 0, b"package app\na: 999\n", b"", 8.0
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[-1]],
                runs=3,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=flaky_cs_fmt_runner,
            )
        except RuntimeError as exc:
            _require("non-deterministic" in str(exc), f"unexpected flaky fmt error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError when cuesmith fmt drifts on intermediate measured run")

        # 5. Fault injection (B4): official cue rejects cuesmith fmt output while cuesmith accepts it MUST fail
        def cs_only_syntax_fmt_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cuesmith-fake" and cmd[1] == "fmt":
                return 0, b"package app\n// ONLY_CUESMITH\na: 1\n", b"", 8.0
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[-1]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=cs_only_syntax_fmt_runner,
            )
        except RuntimeError as exc:
            _require("official cue rejected cuesmith fmt output" in str(exc), f"unexpected B4 error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError when official cue rejects cuesmith fmt output")

        # 6. Fault injection (B4): official cue fmt accepts cuesmith syntax, but cue eval on cuesmith fmt fails
        def cs_fmt_eval_rejected_by_cue_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cuesmith-fake" and cmd[1] == "fmt":
                return 0, b"package app\n// ONLY_CUESMITH\na: 1\n", b"", 8.0
            if Path(cmd[0]).name == "cue-fake" and cmd[1] == "fmt":
                return 0, b"package app\n\na: 1\n", b"", 7.5
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[-1]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=cs_fmt_eval_rejected_by_cue_runner,
            )
        except RuntimeError as exc:
            _require("cue eval failed on cuesmith_fmt" in str(exc), f"unexpected B4 eval error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError when official cue eval rejects cuesmith_fmt output")

        # 7. Fault injection: eval high-precision Decimal mismatch MUST fail hard
        def bad_eval_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cue-fake" and cmd[1] == "eval":
                return 0, b'{"a": 1, "ratio": 0.10000000000000002}\n', b"", 10.0
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[0]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=bad_eval_runner,
            )
        except RuntimeError as exc:
            _require("Semantic mismatch" in str(exc), f"unexpected error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError on eval semantic mismatch")

        # 8. Fault injection: vet exit mismatch MUST fail hard
        def bad_vet_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cue-fake" and cmd[1] == "vet":
                return 1, b"", b"vet failed", 10.0
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[1]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=bad_vet_runner,
            )
        except RuntimeError:
            pass
        else:
            raise RuntimeError("Expected RuntimeError on vet exit mismatch")

        # 9. Fault injection: fmt semantic divergence MUST fail hard
        def bad_fmt_semantic_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cue-fake" and cmd[1] == "fmt":
                return 0, b"package app\na: 2\n", b"", 7.5
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[-1]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=bad_fmt_semantic_runner,
            )
        except RuntimeError as exc:
            _require("semantic equivalence mismatch" in str(exc), f"unexpected fmt error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError on fmt semantic mismatch")

        # 9b. Fault injection (N6): JSON `null` baseline vs non-null formatted output MUST fail
        def null_vs_nonnull_fmt_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if cmd[1] == "eval":
                if Path(cmd[0]).name == "cuesmith-fake" and cwd.name == "orig_mod":
                    return 0, b"null\n", b"", 10.0
                return 0, b'{"a": 1}\n', b"", 10.0
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[-1]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=null_vs_nonnull_fmt_runner,
            )
        except RuntimeError as exc:
            _require("semantic equivalence mismatch" in str(exc), f"unexpected N6 error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError when JSON null baseline differs from non-null eval output")

        # 10. Fault injection: non-idempotent official cue fmt MUST fail hard
        fmt_counter = {"n": 0}

        def non_idempotent_fmt_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            if Path(cmd[0]).name == "cue-fake" and cmd[1] == "fmt":
                fmt_counter["n"] += 1
                if fmt_counter["n"] > 1:
                    return 0, b"package app\n\n\na: 1\n", b"", 7.5
            return fake_runner(cmd, cwd, stdin_data)

        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[-1]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(fake_cue),
                cuesmith_version="cuesmith 0.3.3-test",
                cue_version="cue version v0.12.1-test",
                runner=non_idempotent_fmt_runner,
            )
        except RuntimeError as exc:
            _require("not idempotent" in str(exc), f"unexpected idempotence error: {exc}")
        else:
            raise RuntimeError("Expected RuntimeError on non-idempotent cue fmt")

        # 11. Missing explicit --cue-bin MUST fail hard (FileNotFoundError)
        try:
            run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[0]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=str(tmp_root / "missing-cue"),
                cuesmith_version="cuesmith 0.3.3-test",
                runner=fake_runner,
            )
        except FileNotFoundError:
            pass
        else:
            raise RuntimeError("Expected FileNotFoundError for missing explicit --cue-bin")

        # 12. Missing PATH cue with --compare-cue (no explicit --cue-bin) records explicit skipped
        orig_which = shutil.which
        try:
            shutil.which = lambda _name: None  # type: ignore[assignment]
            skip_report = run_benchmark(
                root=tmp_root,
                cuesmith_bin=fake_bin,
                workloads=[default_workloads()[0]],
                runs=1,
                warmup=0,
                compare_cue=True,
                cue_bin=None,
                cuesmith_version="cuesmith 0.3.3-test",
                runner=fake_runner,
            )
        finally:
            shutil.which = orig_which  # type: ignore[assignment]
        _require(
            skip_report["workloads"][0]["cue_comparison"]["status"] == "skipped"
            and "PATH" in skip_report["workloads"][0]["cue_comparison"]["reason"],
            f"expected explicit PATH skipped status: {skip_report['workloads'][0]}",
        )

    # 13. Validate invalid --runs/--warmup rejection
    try:
        run_benchmark(
            root=repo_root(),
            cuesmith_bin=repo_root(),
            workloads=[],
            runs=0,
            warmup=0,
        )
    except ValueError:
        pass
    else:
        raise RuntimeError("Expected ValueError for runs=0")

    print(
        "PASS: scripts/bench.py self-tests verified "
        "(6 workloads, cross-run stability, 3x2 bidirectional fmt semantic matrix, Decimal JSON, full SHA-256, fault injection)."
    )
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="CueSmith end-to-end CLI wall-clock benchmark.")
    parser.add_argument("--self-test", action="store_true", help="Run offline benchmark harness self-tests.")
    parser.add_argument("--runs", type=int, default=7, help="Measured iterations per workload (default: 7).")
    parser.add_argument("--warmup", type=int, default=2, help="Warmup iterations per workload (default: 2).")
    parser.add_argument("--json", action="store_true", help="Emit JSON benchmark report.")
    parser.add_argument("--out-json", type=str, default=None, help="Write UTF-8 JSON benchmark report to PATH.")
    parser.add_argument("--markdown", action="store_true", help="Emit Markdown table report (default).")
    parser.add_argument(
        "--compare-cue",
        action="store_true",
        help="Compare overlapping subcommands (`eval`, `vet`, `fmt`) against official `cue` with semantic verification.",
    )
    parser.add_argument(
        "--cue-bin",
        type=str,
        default=None,
        help="Explicit path to official `cue` binary (implies --compare-cue; fails hard if missing or incompatible).",
    )
    parser.add_argument("--bin", type=str, default=None, help="Path to existing cuesmith CLI binary.")
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    root = repo_root()
    cuesmith_bin, binary_source = resolve_or_build_cli_bin(root, args.bin)
    report = run_benchmark(
        root=root,
        cuesmith_bin=cuesmith_bin,
        workloads=default_workloads(),
        runs=args.runs,
        warmup=args.warmup,
        compare_cue=args.compare_cue,
        cue_bin=args.cue_bin,
        binary_source=binary_source,
    )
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
