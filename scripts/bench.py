#!/usr/bin/env python3
"""Reproducible end-to-end CLI wall-clock latency benchmark for CueSmith.

Measures native CLI latency (including OS process startup; build time is
excluded) across 6 representative immutable workloads in examples/.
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
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from typing import Callable, Optional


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


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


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
        ),
        WorkloadSpec(
            name="trim",
            description="Equivalence-proven trim check on multi-pkg ./app",
            args=("trim", "--check", "./app"),
            cwd_rel="examples/multi-pkg-mod",
            expected_exit=0,
            cue_args=None,
        ),
        WorkloadSpec(
            name="graph",
            description="Resolve package dependency graph JSON (w/ stdlib)",
            args=("graph", "--format", "json", "--include-stdlib", "./app"),
            cwd_rel="examples/multi-pkg-mod",
            expected_exit=0,
            json_assert="graph",
            cue_args=None,
        ),
        WorkloadSpec(
            name="fmt",
            description="Format CUE source via immutable stdin stream",
            args=("fmt", "-"),
            cwd_rel=".",
            expected_exit=0,
            stdin_rel="examples/multi-pkg-mod/app/api.cue",
            cue_args=("fmt", "-"),
        ),
    ]


def validate_output(spec: WorkloadSpec, rc: int, stdout_bytes: bytes, stderr_bytes: bytes) -> None:
    if rc != spec.expected_exit:
        err = stderr_bytes.decode("utf-8", errors="replace").strip()
        raise RuntimeError(
            f"Workload '{spec.name}' returned exit {rc} (expected {spec.expected_exit}): {err}"
        )
    if spec.json_assert == "non_empty":
        parsed = json.loads(stdout_bytes.decode("utf-8"))
        if not parsed:
            raise RuntimeError(f"Workload '{spec.name}' produced empty JSON output")
    elif spec.json_assert == "diff_breaking":
        parsed = json.loads(stdout_bytes.decode("utf-8"))
        if parsed.get("compatible") is not False:
            raise RuntimeError(f"Workload '{spec.name}' expected compatible=false")
    elif spec.json_assert == "graph":
        parsed = json.loads(stdout_bytes.decode("utf-8"))
        if "root" not in parsed or not isinstance(parsed.get("nodes"), list):
            raise RuntimeError(f"Workload '{spec.name}' produced malformed graph JSON")
    elif spec.name == "fmt":
        text = stdout_bytes.decode("utf-8", errors="replace")
        if not text.strip():
            raise RuntimeError("Workload 'fmt' produced empty formatted output")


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


def git_short_sha(root: Path) -> str:
    proc = subprocess.run(
        ["git", "rev-parse", "--short", "HEAD"],
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode == 0 and proc.stdout.strip():
        return proc.stdout.strip()
    return "unknown"


def file_sha256_short(path: Path) -> str:
    if not path.is_file():
        return "unknown"
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()[:12]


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
    runner: Callable[[list[str], Path, Optional[bytes]], tuple[int, bytes, bytes, float]] = default_exec_runner,
) -> dict:
    if runs < 1:
        raise ValueError("--runs must be >= 1")
    if warmup < 0:
        raise ValueError("--warmup must be >= 0")

    resolved_cue = cue_bin if cue_bin is not None else (shutil.which("cue") if compare_cue else None)
    rows = []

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
        for _ in range(runs):
            rc, out, err, dt_ms = runner(cmd, cwd, stdin_bytes)
            validate_output(spec, rc, out, err)
            samples_ms.append(dt_ms)

        row: dict = {
            "name": spec.name,
            "description": spec.description,
            "cuesmith": compute_stats(samples_ms),
        }

        if compare_cue and resolved_cue and spec.cue_args is not None:
            cue_cmd = [str(resolved_cue), *spec.cue_args]
            cue_ok = True
            try:
                for _ in range(warmup):
                    rc, _, err, _ = runner(cue_cmd, cwd, stdin_bytes)
                    if rc != spec.expected_exit:
                        cue_ok = False
                        break
                if cue_ok:
                    cue_samples: list[float] = []
                    for _ in range(runs):
                        rc, _, err, dt_ms = runner(cue_cmd, cwd, stdin_bytes)
                        if rc != spec.expected_exit:
                            cue_ok = False
                            break
                        cue_samples.append(dt_ms)
                    if cue_ok and cue_samples:
                        cue_stats = compute_stats(cue_samples)
                        row["cue"] = cue_stats
                        if cue_stats["median_ms"] > 0:
                            row["median_ratio_vs_cue"] = round(
                                row["cuesmith"]["median_ms"] / cue_stats["median_ms"],
                                2,
                            )
            except OSError:
                cue_ok = False

        rows.append(row)

    resolved_ver = cuesmith_version if cuesmith_version is not None else probe_cli_version(cuesmith_bin)
    return {
        "methodology": "End-to-end native CLI wall-clock latency (includes OS process startup; build time excluded)",
        "commit": git_short_sha(root),
        "os": platform.platform(),
        "arch": platform.machine(),
        "python": platform.python_version(),
        "runs": runs,
        "warmup": warmup,
        "cuesmith_bin": str(cuesmith_bin),
        "binary_source": binary_source,
        "bin_sha256": file_sha256_short(cuesmith_bin),
        "cuesmith_version": resolved_ver,
        "cue_bin": resolved_cue,
        "workloads": rows,
    }


def format_markdown(report: dict) -> str:
    has_cue = any("cue" in w for w in report["workloads"])
    lines = [
        "### CueSmith Native CLI Wall-Clock Latency",
        "",
        f"- **Methodology:** {report['methodology']}",
        f"- **Environment:** commit `{report['commit']}`, binary `{report.get('cuesmith_version', 'unknown')}` (`{report.get('binary_source', 'unknown')}`, sha256 `{report.get('bin_sha256', 'unknown')}`), OS `{report['os']}` (`{report['arch']}`), Python `{report['python']}`, warmup={report['warmup']}, runs={report['runs']}",
        "",
    ]
    if has_cue:
        lines.append("| Workload | Description | Min (ms) | Median (ms) | p95 (ms) | Mean (ms) | Official `cue` Median (ms) | Ratio (`cuesmith/cue`) |")
        lines.append("| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: |")
    else:
        lines.append("| Workload | Description | Min (ms) | Median (ms) | p95 (ms) | Mean (ms) |")
        lines.append("| :--- | :--- | ---: | ---: | ---: | ---: |")

    for w in report["workloads"]:
        s = w["cuesmith"]
        base = f"| `{w['name']}` | {w['description']} | {s['min_ms']:.2f} | **{s['median_ms']:.2f}** | {s['p95_ms']:.2f} | {s['mean_ms']:.2f} |"
        if has_cue:
            if "cue" in w:
                ratio = w.get("median_ratio_vs_cue")
                ratio_s = f"{ratio:.2f}x" if ratio is not None else "n/a"
                base += f" {w['cue']['median_ms']:.2f} | {ratio_s} |"
            else:
                base += " — | — |"
        lines.append(base)
    lines.append("")
    return "\n".join(lines)


def run_self_tests() -> int:
    # 1. Statistics accuracy
    stats = compute_stats([10.0, 20.0, 30.0, 40.0, 50.0])
    assert stats["min_ms"] == 10.0
    assert stats["median_ms"] == 30.0
    assert stats["p95_ms"] == 50.0
    assert stats["mean_ms"] == 30.0

    # 2. Fake workload execution + immutable fmt stdin + markdown/json formatting
    with tempfile.TemporaryDirectory(prefix="cuesmith-bench-self-") as tmp:
        tmp_root = Path(tmp)
        api_dir = tmp_root / "examples" / "multi-pkg-mod" / "app"
        api_dir.mkdir(parents=True)
        (api_dir / "api.cue").write_bytes(b"package app\na: 1\n")
        (tmp_root / "examples" / "schema-compat-gate").mkdir(parents=True)
        fake_bin = tmp_root / "cuesmith-fake"
        fake_bin.write_text("fake", encoding="utf-8")

        calls: list[tuple[list[str], Path, Optional[bytes]]] = []

        def fake_runner(
            cmd: list[str], cwd: Path, stdin_data: Optional[bytes]
        ) -> tuple[int, bytes, bytes, float]:
            calls.append((cmd, cwd, stdin_data))
            sub = cmd[1]
            if sub == "eval":
                return 0, b'{"a":1}\n', b"", 12.5
            if sub == "vet":
                return 0, b"", b"", 9.0
            if sub == "diff-schema":
                return 1, b'{"compatible":false}\n', b"", 15.0
            if sub == "trim":
                return 0, b"", b"", 18.0
            if sub == "graph":
                return 0, b'{"root":"r","nodes":[{"id":"r"}]}\n', b"", 11.0
            if sub == "fmt":
                assert stdin_data == b"package app\na: 1\n"
                return 0, b"package app\na: 1\n", b"", 8.0
            raise AssertionError(f"Unexpected cmd: {cmd}")

        report = run_benchmark(
            root=tmp_root,
            cuesmith_bin=fake_bin,
            workloads=default_workloads(),
            runs=3,
            warmup=1,
            compare_cue=True,
            cue_bin="cue-fake",
            binary_source="explicit",
            cuesmith_version="cuesmith 0.1.0-test",
            runner=fake_runner,
        )
        assert len(report["workloads"]) == 6
        assert report["binary_source"] == "explicit"
        assert len(report["bin_sha256"]) == 12
        assert report["cuesmith_version"] == "cuesmith 0.1.0-test"
        # Expect 6 cuesmith + 3 cue overlapping workloads, (1 warmup + 3 runs) each = 9 * 4 = 36
        assert len(calls) == 36
        md = format_markdown(report)
        assert "End-to-end native CLI wall-clock latency" in md
        assert report["bin_sha256"] in md
        assert "explicit" in md
        assert "`eval`" in md and "`diff-schema`" in md and "`fmt`" in md
        assert "Official `cue` Median (ms)" in md
        # Verify repo fixture remained untouched
        assert (api_dir / "api.cue").read_bytes() == b"package app\na: 1\n"

    # 3. Validate invalid --runs/--warmup rejection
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
        raise AssertionError("Expected ValueError for runs=0")

    print("PASS: scripts/bench.py self-tests verified (6 workloads, stats, Markdown, immutability).")
    return 0


def main(argv: Optional[list[str]] = None) -> int:
    parser = argparse.ArgumentParser(description="CueSmith end-to-end CLI wall-clock benchmark.")
    parser.add_argument("--self-test", action="store_true", help="Run offline benchmark harness self-tests.")
    parser.add_argument("--runs", type=int, default=7, help="Measured iterations per workload (default: 7).")
    parser.add_argument("--warmup", type=int, default=2, help="Warmup iterations per workload (default: 2).")
    parser.add_argument("--json", action="store_true", help="Emit JSON benchmark report.")
    parser.add_argument("--markdown", action="store_true", help="Emit Markdown table report (default).")
    parser.add_argument("--compare-cue", action="store_true", help="Compare overlapping subcommands if `cue` is on PATH.")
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
        binary_source=binary_source,
    )
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(format_markdown(report))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
