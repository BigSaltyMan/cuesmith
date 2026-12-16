#!/usr/bin/env python3
"""Thin acceptance orchestrator for CueSmith (BigSaltyMan/cuesmith).

Orchestrates existing verification scripts without duplicating their logic,
without auto-installing toolchains, and without mutating Git history or state.

Usage:
  python scripts/acceptance.py --quick
  python scripts/acceptance.py --full
  python scripts/acceptance.py --full --cue-bin /path/to/cue
  python scripts/acceptance.py --full --json
  python scripts/acceptance.py --run-moon-test wasm-gc
  python scripts/acceptance.py --self-test
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time
import unittest.mock
from typing import Any

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from legal_manifest import read_release_version  # noqa: E402

ALL_TARGETS: tuple[str, ...] = ("wasm", "wasm-gc", "js", "native")
MOON_TEST_SUMMARY_RE = re.compile(
    r"Total tests:\s*(\d+),\s*passed:\s*(\d+),\s*failed:\s*(\d+)\."
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _require(cond: bool, msg: str) -> None:
    if not cond:
        raise RuntimeError(msg)


@dataclass
class StepOutcome:
    name: str
    status: str  # "pass" | "fail" | "skip"
    elapsed_seconds: float
    command: list[str] = field(default_factory=list)
    reason: str = ""
    details: dict[str, Any] = field(default_factory=dict)
    stdout_tail: str = ""
    stderr_tail: str = ""

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "name": self.name,
            "status": self.status,
            "elapsed_seconds": round(self.elapsed_seconds, 3),
        }
        if self.command:
            out["command"] = self.command
        if self.reason:
            out["reason"] = self.reason
        if self.details:
            out["details"] = self.details
        if self.stdout_tail:
            out["stdout_tail"] = self.stdout_tail
        if self.stderr_tail:
            out["stderr_tail"] = self.stderr_tail
        return out


def parse_moon_test_summary(output: str) -> dict[str, int]:
    """Parse `moon test` summary and reject missing/zero/failing test runs."""
    matches = MOON_TEST_SUMMARY_RE.findall(output)
    if not matches:
        raise RuntimeError(
            "could not parse `moon test` summary (`Total tests: N, passed: P, failed: F.`):\n"
            + output[-2000:]
        )
    for total_s, passed_s, failed_s in matches:
        t, p, f = int(total_s), int(passed_s), int(failed_s)
        if f != 0 or p != t:
            raise RuntimeError(
                f"test failures detected (total={t}, passed={p}, failed={f}):\n"
                + output[-2000:]
            )
    total_s, passed_s, failed_s = matches[-1]
    total = int(total_s)
    passed = int(passed_s)
    failed = int(failed_s)
    if total <= 0:
        raise RuntimeError(f"zero tests executed (total={total}):\n{output[-2000:]}")
    return {"total": total, "passed": passed, "failed": failed}


def run_moon_test_strict(root: Path, target: str, *, timeout: float = 600.0) -> dict[str, int]:
    """Run `moon test --frozen --deny-warn --target <target>` with zero-test guard."""
    _require(target in ALL_TARGETS, f"unsupported MoonBit target: {target!r}")
    cmd = ["moon", "test", "--frozen", "--deny-warn", "--target", target]
    proc = subprocess.run(
        cmd,
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        encoding="utf-8",
        errors="replace",
        timeout=timeout,
    )
    combined = (proc.stdout or "") + "\n" + (proc.stderr or "")
    if proc.returncode != 0:
        raise RuntimeError(
            f"`{' '.join(cmd)}` exited with {proc.returncode}:\n{combined[-4000:]}"
        )
    return parse_moon_test_summary(combined)


def _probe_tool(cmd: list[str], *, root: Path) -> str | None:
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(root),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=15.0,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            return proc.stdout.strip().splitlines()[0].strip()
    except (OSError, subprocess.SubprocessError):
        return None
    return None


def detect_tools(root: Path, *, cue_bin_arg: str | None = None) -> dict[str, Any]:
    """Detect required and optional tools without installing anything."""
    moon_path = shutil.which("moon")
    git_path = shutil.which("git")
    node_path = shutil.which("node")

    cue_path: str | None = None
    if cue_bin_arg is not None:
        cand = Path(cue_bin_arg)
        if cand.is_file():
            cue_path = str(cand.resolve())
        else:
            resolved_which = shutil.which(cue_bin_arg)
            if resolved_which:
                cue_path = resolved_which
            else:
                raise RuntimeError(f"explicit --cue-bin not found: {cue_bin_arg!r}")
    else:
        cue_path = shutil.which("cue")

    tools: dict[str, Any] = {
        "python": {
            "path": sys.executable,
            "version": sys.version.splitlines()[0],
        },
        "moon": {
            "path": moon_path,
            "version": _probe_tool([moon_path, "version", "--all"], root=root) if moon_path else None,
        },
        "git": {
            "path": git_path,
            "version": _probe_tool([git_path, "--version"], root=root) if git_path else None,
        },
        "node": {
            "path": node_path,
            "version": _probe_tool([node_path, "--version"], root=root) if node_path else None,
        },
        "cue": {
            "path": cue_path,
            "version": _probe_tool([cue_path, "version"], root=root) if cue_path else None,
        },
    }
    return tools


def _tail(text: str, limit: int = 2000) -> str:
    stripped = text.strip()
    if len(stripped) <= limit:
        return stripped
    return stripped[-limit:]


def _exec_step(
    name: str,
    cmd: list[str],
    *,
    root: Path,
    env: dict[str, str] | None = None,
    timeout: float = 600.0,
) -> StepOutcome:
    t0 = time.monotonic()
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(root),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=timeout,
        )
    except subprocess.TimeoutExpired:
        return StepOutcome(
            name=name,
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=cmd,
            reason=f"timed out after {timeout}s",
        )
    except OSError as exc:
        return StepOutcome(
            name=name,
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=cmd,
            reason=str(exc),
        )

    elapsed = time.monotonic() - t0
    if proc.returncode != 0:
        return StepOutcome(
            name=name,
            status="fail",
            elapsed_seconds=elapsed,
            command=cmd,
            reason=f"exit code {proc.returncode}",
            stdout_tail=_tail(proc.stdout or ""),
            stderr_tail=_tail(proc.stderr or ""),
        )
    return StepOutcome(
        name=name,
        status="pass",
        elapsed_seconds=elapsed,
        command=cmd,
    )


def _check_mbti_baseline(root: Path) -> StepOutcome:
    t0 = time.monotonic()
    info_cmd = ["moon", "info", "--frozen"]
    info = _exec_step("mbti_baseline", info_cmd, root=root, timeout=180.0)
    if info.status != "pass":
        return info

    diff_cmd = ["git", "diff", "--exit-code", "HEAD", "--", "*.mbti"]
    try:
        diff_p = subprocess.run(
            diff_cmd,
            cwd=str(root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=30.0,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return StepOutcome(
            name="mbti_baseline",
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=diff_cmd,
            reason=f"git diff HEAD failed: {exc}",
        )
    if diff_p.returncode != 0:
        return StepOutcome(
            name="mbti_baseline",
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=diff_cmd,
            reason="tracked or staged *.mbti files differ from HEAD",
            stdout_tail=_tail(diff_p.stdout or ""),
            stderr_tail=_tail(diff_p.stderr or ""),
        )

    untr_cmd = ["git", "ls-files", "--others", "--exclude-standard", "--", "*.mbti"]
    try:
        untr_p = subprocess.run(
            untr_cmd,
            cwd=str(root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=30.0,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        return StepOutcome(
            name="mbti_baseline",
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=untr_cmd,
            reason=f"git ls-files failed: {exc}",
        )
    if untr_p.returncode != 0 or untr_p.stdout.strip():
        return StepOutcome(
            name="mbti_baseline",
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=untr_cmd,
            reason=f"untracked *.mbti files present: {untr_p.stdout.strip()!r}",
        )
    return StepOutcome(
        name="mbti_baseline",
        status="pass",
        elapsed_seconds=time.monotonic() - t0,
        command=info_cmd,
    )


def _resolve_or_build_cli(
    root: Path,
    cli_arg: str | None,
) -> tuple[Path | None, StepOutcome]:
    t0 = time.monotonic()
    if cli_arg is not None:
        p = Path(cli_arg).resolve()
        if not p.is_file() or p.is_symlink():
            return None, StepOutcome(
                name="build_native_cli",
                status="fail",
                elapsed_seconds=time.monotonic() - t0,
                reason=f"explicit --cli binary not found: {p}",
            )
        return p, StepOutcome(
            name="build_native_cli",
            status="pass",
            elapsed_seconds=time.monotonic() - t0,
            details={"binary": str(p), "prebuilt": True},
        )

    cmd = [sys.executable, str(root / "scripts" / "build_cli.py"), "--json"]
    try:
        proc = subprocess.run(
            cmd,
            cwd=str(root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            encoding="utf-8",
            errors="replace",
            timeout=300.0,
        )
    except subprocess.TimeoutExpired:
        return None, StepOutcome(
            name="build_native_cli",
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=cmd,
            reason="timed out after 300.0s",
        )
    except OSError as exc:
        return None, StepOutcome(
            name="build_native_cli",
            status="fail",
            elapsed_seconds=time.monotonic() - t0,
            command=cmd,
            reason=str(exc),
        )
    elapsed = time.monotonic() - t0
    if proc.returncode != 0:
        return None, StepOutcome(
            name="build_native_cli",
            status="fail",
            elapsed_seconds=elapsed,
            command=cmd,
            reason=f"exit code {proc.returncode}",
            stdout_tail=_tail(proc.stdout or ""),
            stderr_tail=_tail(proc.stderr or ""),
        )
    try:
        meta = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        return None, StepOutcome(
            name="build_native_cli",
            status="fail",
            elapsed_seconds=elapsed,
            command=cmd,
            reason=f"invalid build_cli.py JSON output: {exc}",
            stdout_tail=_tail(proc.stdout or ""),
            stderr_tail=_tail(proc.stderr or ""),
        )
    if not isinstance(meta, dict) or not isinstance(meta.get("binary"), str) or not meta["binary"].strip():
        return None, StepOutcome(
            name="build_native_cli",
            status="fail",
            elapsed_seconds=elapsed,
            command=cmd,
            reason=f"build_cli.py JSON missing 'binary' field: {meta!r}",
            stdout_tail=_tail(proc.stdout or ""),
        )
    built = Path(meta["binary"]).resolve()
    return built, StepOutcome(
        name="build_native_cli",
        status="pass",
        elapsed_seconds=elapsed,
        command=cmd,
        details={"binary": str(built), "mode": meta.get("mode")},
    )


def run_acceptance(
    root: Path,
    *,
    mode: str,
    cli_arg: str | None = None,
    cue_bin_arg: str | None = None,
    allow_dirty: bool = False,
) -> dict[str, Any]:
    if allow_dirty and os.environ.get("GITHUB_ACTIONS") == "true":
        raise RuntimeError("--allow-dirty is forbidden in GitHub Actions")

    t_all = time.monotonic()
    version = read_release_version(root)
    tools = detect_tools(root, cue_bin_arg=cue_bin_arg)
    _require(tools["moon"]["path"] is not None, "required tool `moon` not found on PATH")
    _require(tools["git"]["path"] is not None, "required tool `git` not found on PATH")
    if mode == "full":
        _require(
            tools["node"]["path"] is not None,
            "required tool `node` not found on PATH (needed for JS target & Web IDE acceptance)",
        )

    git_head = _probe_tool(["git", "rev-parse", "HEAD"], root=root) or "unknown"
    steps: list[StepOutcome] = []
    test_counts: dict[str, dict[str, int]] = {}

    # 1. Formatting & .mbti baseline
    steps.append(_exec_step("moon_fmt_check", ["moon", "fmt", "--check"], root=root, timeout=120.0))
    steps.append(_check_mbti_baseline(root))

    # 2. Full-mode generated table & script self-tests
    if mode == "full":
        for gen_name in (
            "gen_regex_unicode.py",
            "gen_idna_unicode.py",
            "gen_html_entities.py",
        ):
            steps.append(
                _exec_step(
                    f"table_{gen_name}",
                    [sys.executable, str(root / "scripts" / gen_name), "--check"],
                    root=root,
                    timeout=120.0,
                )
            )
        for st_script in (
            "install_moonbit_pinned.py",
            "build_cli.py",
            "package_release.py",
            "release_audit.py",
            "verify_registry_consumer.py",
            "differential_oracle.py",
            "test_docs_examples.py",
            "test_examples.py",
            "bench.py",
            "bench_lsp.py",
        ):
            py_flags = ["-O"] if st_script in ("test_docs_examples.py", "verify_registry_consumer.py") else []
            steps.append(
                _exec_step(
                    f"self_test_{st_script}",
                    [sys.executable, *py_flags, str(root / "scripts" / st_script), "--self-test"],
                    root=root,
                    timeout=240.0,
                )
            )

    # 3. Sequential MoonBit check & strict zero-test-guarded test
    targets_to_run: tuple[str, ...] = ALL_TARGETS if mode == "full" else ("wasm-gc",)
    targets_verified: list[str] = []
    for target in targets_to_run:
        chk_step = _exec_step(
            f"moon_check_{target}",
            ["moon", "check", "--frozen", "--deny-warn", "--target", target],
            root=root,
            timeout=300.0,
        )
        steps.append(chk_step)
        t0 = time.monotonic()
        try:
            counts = run_moon_test_strict(root, target)
            test_counts[target] = counts
            test_step = StepOutcome(
                name=f"moon_test_{target}",
                status="pass",
                elapsed_seconds=time.monotonic() - t0,
                command=["moon", "test", "--frozen", "--deny-warn", "--target", target],
                details=counts,
            )
            steps.append(test_step)
            if chk_step.status == "pass":
                targets_verified.append(target)
        except Exception as exc:
            steps.append(
                StepOutcome(
                    name=f"moon_test_{target}",
                    status="fail",
                    elapsed_seconds=time.monotonic() - t0,
                    command=["moon", "test", "--frozen", "--deny-warn", "--target", target],
                    reason=str(exc),
                )
            )

    # 4. Native CLI build + E2E + LSP E2E + All-Examples
    cli_bin, cli_step = _resolve_or_build_cli(root, cli_arg)
    steps.append(cli_step)
    if cli_bin is not None:
        cli_env = {**os.environ, "CUESMITH_BIN": str(cli_bin)}
        steps.append(
            _exec_step(
                "cli_native_e2e",
                [sys.executable, str(root / "scripts" / "test_cli_native.py")],
                root=root,
                env=cli_env,
                timeout=300.0,
            )
        )
        steps.append(
            _exec_step(
                "lsp_e2e",
                [sys.executable, str(root / "scripts" / "test_lsp_e2e.py"), "--cuesmith-bin", str(cli_bin)],
                root=root,
                timeout=300.0,
            )
        )
        ex_targets = "wasm-gc,js,native" if mode == "full" else "wasm-gc"
        steps.append(
            _exec_step(
                "examples_suite",
                [
                    sys.executable,
                    str(root / "scripts" / "test_examples.py"),
                    "--cuesmith-bin",
                    str(cli_bin),
                    "--targets",
                    ex_targets,
                ],
                root=root,
                timeout=360.0,
            )
        )
    else:
        for dep_step in ("cli_native_e2e", "lsp_e2e", "examples_suite"):
            steps.append(
                StepOutcome(
                    name=dep_step,
                    status="skip",
                    elapsed_seconds=0.0,
                    reason="skipped because build_native_cli failed",
                )
            )

    # 5. Executable README Quickstart & docs verification
    docs_cmd = [sys.executable, "-O", str(root / "scripts" / "test_docs_examples.py")]
    if mode == "full":
        docs_cmd.append("--all-targets")
    steps.append(_exec_step("docs_examples", docs_cmd, root=root, timeout=360.0))

    # 6. Differential oracle
    cue_path = tools["cue"]["path"]
    if cli_bin is not None:
        if mode == "full":
            steps.append(
                _exec_step(
                    "differential_oracle_self",
                    [
                        sys.executable,
                        str(root / "scripts" / "differential_oracle.py"),
                        "--mode",
                        "self",
                        "--cuesmith-bin",
                        str(cli_bin),
                    ],
                    root=root,
                    timeout=300.0,
                )
            )
        if cue_path is not None:
            steps.append(
                _exec_step(
                    "differential_oracle_cue",
                    [
                        sys.executable,
                        str(root / "scripts" / "differential_oracle.py"),
                        "--mode",
                        "oracle",
                        "--cuesmith-bin",
                        str(cli_bin),
                        "--cue-bin",
                        str(cue_path),
                    ],
                    root=root,
                    timeout=300.0,
                )
            )
        else:
            if mode == "quick":
                steps.append(
                    _exec_step(
                        "differential_oracle_self",
                        [
                            sys.executable,
                            str(root / "scripts" / "differential_oracle.py"),
                            "--mode",
                            "self",
                            "--cuesmith-bin",
                            str(cli_bin),
                        ],
                        root=root,
                        timeout=300.0,
                    )
                )
            steps.append(
                StepOutcome(
                    name="differential_oracle_cue",
                    status="skip",
                    elapsed_seconds=0.0,
                    reason="official `cue` binary not found on PATH (pass --cue-bin to enable oracle comparison)",
                )
            )
    else:
        if mode == "full" or cue_path is None:
            steps.append(
                StepOutcome(
                    name="differential_oracle_self",
                    status="skip",
                    elapsed_seconds=0.0,
                    reason="skipped because build_native_cli failed",
                )
            )
        steps.append(
            StepOutcome(
                name="differential_oracle_cue",
                status="skip",
                elapsed_seconds=0.0,
                reason="skipped because build_native_cli failed",
            )
        )

    # 7. Full-mode Web IDE Studio build/tests & dual-artifact release audit
    if mode == "full":
        studio_env = {**os.environ}
        if allow_dirty:
            studio_env["CUESMITH_LOCAL_STUDIO_PREVIEW"] = "1"
        else:
            studio_env.pop("CUESMITH_LOCAL_STUDIO_PREVIEW", None)

        with tempfile.TemporaryDirectory(prefix="cuesmith_accept_web_") as web_tmp:
            web_out = Path(web_tmp) / "web-ide"
            build_web = _exec_step(
                "web_ide_build",
                [
                    sys.executable,
                    str(root / "scripts" / "build_studio.py"),
                    "--out-dir",
                    str(web_out),
                    "--json",
                ],
                root=root,
                env=studio_env,
                timeout=300.0,
            )
            steps.append(build_web)
            if build_web.status == "pass":
                steps.append(
                    _exec_step(
                        "web_ide_test",
                        [
                            sys.executable,
                            str(root / "scripts" / "test_studio.py"),
                            "--bundle-dir",
                            str(web_out),
                        ],
                        root=root,
                        env=studio_env,
                        timeout=300.0,
                    )
                )
            else:
                steps.append(
                    StepOutcome(
                        name="web_ide_test",
                        status="skip",
                        elapsed_seconds=0.0,
                        reason="skipped because web_ide_build failed",
                    )
                )

        audit_cmd = [sys.executable, str(root / "scripts" / "release_audit.py"), "--json"]
        if allow_dirty:
            audit_cmd.append("--allow-dirty")
        steps.append(_exec_step("release_audit", audit_cmd, root=root, timeout=600.0))

    elapsed = time.monotonic() - t_all
    failed_steps = [s for s in steps if s.status == "fail"]
    skipped_steps = [s for s in steps if s.status == "skip"]
    passed_steps = [s for s in steps if s.status == "pass"]

    return {
        "ok": len(failed_steps) == 0,
        "mode": mode,
        "version": version,
        "git_commit": git_head,
        "allow_dirty": allow_dirty,
        "elapsed_seconds": round(elapsed, 3),
        "tools": tools,
        "targets_requested": list(targets_to_run),
        "targets_verified": targets_verified,
        "test_counts": test_counts,
        "summary": {
            "passed": len(passed_steps),
            "failed": len(failed_steps),
            "skipped": len(skipped_steps),
            "total": len(steps),
        },
        "steps": [s.to_dict() for s in steps],
    }


def _expect_raises(fn, label: str, match: str) -> None:
    try:
        fn()
    except Exception as exc:
        _require(match in str(exc), f"self-test {label!r}: expected {match!r} in {exc!r}")
        return
    raise RuntimeError(f"self-test {label!r}: unexpectedly succeeded")


def run_self_tests() -> int:
    # 1. parse_moon_test_summary positive & negative cases (M8 zero-test guard)
    parsed = parse_moon_test_summary("running...\nTotal tests: 689, passed: 689, failed: 0.\n")
    _require(parsed == {"total": 689, "passed": 689, "failed": 0}, f"unexpected parse: {parsed!r}")

    _expect_raises(
        lambda: parse_moon_test_summary("Total tests: 0, passed: 0, failed: 0.\n"),
        "zero tests executed",
        "zero tests executed",
    )
    _expect_raises(
        lambda: parse_moon_test_summary("Total tests: 10, passed: 9, failed: 1.\n"),
        "failing test count",
        "test failures detected",
    )
    _expect_raises(
        lambda: parse_moon_test_summary("Finished. no summary line here\n"),
        "missing summary line",
        "could not parse",
    )

    # 2. Explicit missing --cue-bin fails immediately
    _expect_raises(
        lambda: detect_tools(repo_root(), cue_bin_arg="/definitely/nonexistent/cue-binary"),
        "missing explicit cue-bin",
        "explicit --cue-bin not found",
    )

    # 3. --allow-dirty forbidden in GitHub Actions
    with unittest.mock.patch.dict(os.environ, {"GITHUB_ACTIONS": "true"}, clear=False):
        _expect_raises(
            lambda: run_acceptance(repo_root(), mode="quick", allow_dirty=True),
            "allow-dirty in GitHub Actions",
            "forbidden in GitHub Actions",
        )

    # 4. Mocked quick run records skipped cue oracle cleanly & fails non-zero when a step fails
    def _mock_detect(root: Path, *, cue_bin_arg: str | None = None) -> dict[str, Any]:
        return {
            "python": {"path": sys.executable, "version": "3.12"},
            "moon": {"path": "/fake/moon", "version": "moon 0.1.20261126"},
            "git": {"path": "/fake/git", "version": "git 2.45"},
            "node": {"path": "/fake/node", "version": "v22.0.0"},
            "cue": {"path": None, "version": None},
        }

    def _mock_step(name: str, cmd: list[str], **kwargs: Any) -> StepOutcome:
        return StepOutcome(name=name, status="pass", elapsed_seconds=0.01, command=cmd)

    with (
        unittest.mock.patch(f"{__name__}.detect_tools", side_effect=_mock_detect),
        unittest.mock.patch(f"{__name__}._probe_tool", return_value="0" * 40),
        unittest.mock.patch(f"{__name__}._exec_step", side_effect=_mock_step),
        unittest.mock.patch(
            f"{__name__}._check_mbti_baseline",
            return_value=StepOutcome(name="mbti_baseline", status="pass", elapsed_seconds=0.01),
        ),
        unittest.mock.patch(
            f"{__name__}.run_moon_test_strict",
            return_value={"total": 100, "passed": 100, "failed": 0},
        ),
        unittest.mock.patch(
            f"{__name__}._resolve_or_build_cli",
            return_value=(
                Path("/fake/cuesmith"),
                StepOutcome(name="build_native_cli", status="pass", elapsed_seconds=0.01),
            ),
        ),
    ):
        rep = run_acceptance(repo_root(), mode="quick")
        _require(rep["ok"] is True, f"mocked quick run failed: {rep!r}")
        _require(rep["summary"]["skipped"] == 1, f"expected 1 skipped cue oracle: {rep['summary']!r}")
        skip_step = next(s for s in rep["steps"] if s["name"] == "differential_oracle_cue")
        _require(skip_step["status"] == "skip" and "not found" in skip_step["reason"], f"bad skip: {skip_step!r}")

        with unittest.mock.patch(
            f"{__name__}.run_moon_test_strict",
            side_effect=RuntimeError("zero tests executed"),
        ):
            rep_fail = run_acceptance(repo_root(), mode="quick")
            _require(rep_fail["ok"] is False, "expected mocked failure to mark ok=False")
            _require(rep_fail["summary"]["failed"] == 1, f"expected 1 failed step: {rep_fail['summary']!r}")
            _require(
                rep_fail["targets_requested"] == ["wasm-gc"] and rep_fail["targets_verified"] == [],
                f"failed target must not appear in targets_verified: {rep_fail!r}",
            )

        with unittest.mock.patch(
            f"{__name__}._resolve_or_build_cli",
            return_value=(None, StepOutcome(name="build_native_cli", status="fail", elapsed_seconds=0.01, reason="boom")),
        ):
            rep_nocli = run_acceptance(repo_root(), mode="quick")
            _require(rep_nocli["ok"] is False, "CLI failure must fail acceptance")
            step_map = {s["name"]: s for s in rep_nocli["steps"]}
            for dep in ("cli_native_e2e", "lsp_e2e", "examples_suite", "differential_oracle_self", "differential_oracle_cue"):
                _require(
                    dep in step_map and step_map[dep]["status"] == "skip",
                    f"expected {dep} explicitly skipped when CLI fails: {step_map.get(dep)!r}",
                )

    # 5. CLI build failure (timeout & corrupt JSON) produces structured StepOutcome without traceback
    with unittest.mock.patch(
        f"{__name__}.subprocess.run",
        side_effect=subprocess.TimeoutExpired(cmd=["python", "build_cli.py"], timeout=300.0),
    ):
        cli_path, cli_outcome = _resolve_or_build_cli(repo_root(), None)
        _require(
            cli_path is None and cli_outcome.status == "fail" and "timed out" in cli_outcome.reason,
            f"expected structured timeout failure: {(cli_path, cli_outcome)!r}",
        )

    with unittest.mock.patch(
        f"{__name__}.subprocess.run",
        return_value=subprocess.CompletedProcess(["python", "build_cli.py"], 0, "{bad json", ""),
    ):
        cli_path, cli_outcome = _resolve_or_build_cli(repo_root(), None)
        _require(
            cli_path is None and cli_outcome.status == "fail" and "invalid build_cli.py JSON" in cli_outcome.reason,
            f"expected structured JSON error: {(cli_path, cli_outcome)!r}",
        )

    # 6. Staged .mbti drift against HEAD is caught by _check_mbti_baseline (N1)
    with tempfile.TemporaryDirectory(prefix="cuesmith_accept_mbti_") as td:
        grepo = Path(td)
        subprocess.run(["git", "init", "-q"], cwd=str(grepo), check=True)
        subprocess.run(["git", "config", "user.name", "CueSmith Test"], cwd=str(grepo), check=True)
        subprocess.run(["git", "config", "user.email", "test@example.invalid"], cwd=str(grepo), check=True)
        mbti_f = grepo / "pkg.generated.mbti"
        mbti_f.write_text('package "test"\n', encoding="utf-8", newline="\n")
        subprocess.run(["git", "add", "pkg.generated.mbti"], cwd=str(grepo), check=True)
        subprocess.run(["git", "commit", "-q", "-m", "init"], cwd=str(grepo), check=True)
        mbti_f.write_text('package "test"\npub fn drift() -> Unit\n', encoding="utf-8", newline="\n")
        subprocess.run(["git", "add", "pkg.generated.mbti"], cwd=str(grepo), check=True)
        with unittest.mock.patch(
            f"{__name__}._exec_step",
            return_value=StepOutcome(name="mbti_baseline", status="pass", elapsed_seconds=0.01),
        ):
            mbti_res = _check_mbti_baseline(grepo)
        _require(
            mbti_res.status == "fail" and "HEAD" in mbti_res.reason,
            f"staged .mbti drift against HEAD was not rejected: {mbti_res!r}",
        )

    print("PASS: scripts/acceptance.py self-tests passed.")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="CueSmith unified acceptance orchestrator."
    )
    mode_group = parser.add_mutually_exclusive_group()
    mode_group.add_argument(
        "--quick",
        action="store_true",
        help="Run fast judge-first verification (wasm-gc tests, CLI/LSP/examples/Quickstart, oracle).",
    )
    mode_group.add_argument(
        "--full",
        action="store_true",
        help="Run full formal engineering acceptance (all 4 targets, all self-tests, Studio, release audit).",
    )
    mode_group.add_argument(
        "--run-moon-test",
        type=str,
        choices=ALL_TARGETS,
        default=None,
        help="Run `moon test --frozen --deny-warn --target <T>` with strict non-zero test count verification.",
    )
    mode_group.add_argument(
        "--self-test",
        action="store_true",
        help="Run offline acceptance orchestrator self-tests.",
    )
    parser.add_argument(
        "--cli",
        type=str,
        default=None,
        help="Optional path to pre-built native cuesmith executable.",
    )
    parser.add_argument(
        "--cue-bin",
        type=str,
        default=None,
        help="Optional path to official `cue` binary for differential oracle comparison.",
    )
    parser.add_argument(
        "--allow-dirty",
        action="store_true",
        help="Local development preview only: pass --allow-dirty to release_audit.py and Studio preview mode.",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Emit structured JSON report to stdout.",
    )
    parser.add_argument(
        "--out-json",
        type=str,
        default=None,
        help="Optional file path to write UTF-8 JSON report.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    root = repo_root()
    if args.run_moon_test is not None:
        t0 = time.monotonic()
        try:
            counts = run_moon_test_strict(root, args.run_moon_test)
        except Exception as exc:
            sys.stderr.write(f"FAIL: moon test ({args.run_moon_test}): {exc}\n")
            return 1
        elapsed = time.monotonic() - t0
        if args.as_json:
            print(
                json.dumps(
                    {
                        "ok": True,
                        "target": args.run_moon_test,
                        "elapsed_seconds": round(elapsed, 3),
                        **counts,
                    },
                    indent=2,
                )
            )
        else:
            print(
                f"PASS: moon test --frozen --deny-warn --target {args.run_moon_test} "
                f"({counts['passed']}/{counts['total']} passed, failed={counts['failed']} in {elapsed:.2f}s)"
            )
        return 0

    mode = "full" if args.full else "quick"
    report = run_acceptance(
        root,
        mode=mode,
        cli_arg=args.cli,
        cue_bin_arg=args.cue_bin,
        allow_dirty=args.allow_dirty,
    )

    if args.out_json:
        out_p = Path(args.out_json)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8", newline="\n")

    if args.as_json:
        print(json.dumps(report, indent=2))
    else:
        for step in report["steps"]:
            st = step["status"].upper()
            extra = ""
            if step.get("details") and "total" in step["details"]:
                d = step["details"]
                extra = f" — {d['passed']}/{d['total']} tests"
            elif step.get("reason"):
                extra = f" — {step['reason']}"
            print(f"[{st}] {step['name']} ({step['elapsed_seconds']:.2f}s){extra}")
            if step["status"] == "fail":
                if step.get("stdout_tail"):
                    print("  --- stdout (tail) ---")
                    print(step["stdout_tail"])
                if step.get("stderr_tail"):
                    print("  --- stderr (tail) ---")
                    print(step["stderr_tail"])
        s = report["summary"]
        verdict = "ACCEPTANCE PASSED" if report["ok"] else "ACCEPTANCE FAILED"
        print(
            f"\n{verdict} ({mode}, version={report['version']}, "
            f"passed={s['passed']}, failed={s['failed']}, skipped={s['skipped']} "
            f"in {report['elapsed_seconds']:.2f}s)"
        )
    return 0 if report["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
