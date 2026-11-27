#!/usr/bin/env python3
"""Cross-platform build helper for the MoonCUE native CLI executable."""

from __future__ import annotations

import argparse
import json
import os
import platform
import shutil
import stat
import subprocess
import sys
import time
from pathlib import Path


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def expected_binary_path(root: Path, mode: str) -> Path:
    exe = "mooncue.exe" if os.name == "nt" else "mooncue"
    return root / "_build" / "native" / mode / "build" / "cmd" / "mooncue" / exe


def validate_out_path(
    out_path: Path | str, *, is_windows: bool | None = None
) -> Path:
    if is_windows is None:
        is_windows = os.name == "nt"
    raw = str(out_path)
    seps: tuple[str, ...] = ("/", "\\") if is_windows else ("/",)
    if not raw or raw.endswith(seps):
        raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    if (
        is_windows
        and len(raw) >= 2
        and raw[0].isascii()
        and raw[0].isalpha()
        and raw[1] == ":"
    ):
        body = raw[2:]
        if not body:
            raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    else:
        body = raw
    normalized = body.replace("\\", "/") if is_windows else body
    last_segment = normalized.rsplit("/", 1)[-1]
    if last_segment in ("", ".", ".."):
        raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    p = Path(raw)
    if p.exists() and p.is_dir():
        raise SystemExit(f"--out must be a file path, not a directory: {raw!r}")
    return p


def build_cli(debug: bool = False, out_path: Path | str | None = None) -> Path:
    validated_out: Path | None = None
    if out_path is not None:
        validated_out = validate_out_path(out_path)

    root = repo_root()
    mode = "debug" if debug else "release"
    target_bin = expected_binary_path(root, mode)

    # Remove any prior output binary so this build is guaranteed to link a fresh
    # executable rather than silently reusing a stale artifact.
    if target_bin.exists():
        target_bin.unlink()

    build_start = time.time()
    cmd = ["moon", "build", "--target", "native"]
    if debug:
        cmd.append("--debug")
    else:
        cmd.append("--release")
    cmd.append("cmd/mooncue")

    proc = subprocess.run(
        cmd,
        cwd=str(root),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        if proc.stdout:
            sys.stderr.write(proc.stdout)
        if proc.stderr:
            sys.stderr.write(proc.stderr)
        raise SystemExit(f"moon build failed with exit code {proc.returncode}")

    if not target_bin.is_file():
        raise SystemExit(
            f"expected native binary was not produced at: {target_bin}"
        )

    mtime = target_bin.stat().st_mtime
    # Allow 2 seconds of filesystem timestamp granularity slack.
    if mtime + 2.0 < build_start:
        raise SystemExit(
            f"binary at {target_bin} appears stale "
            f"(mtime={mtime:.3f} < build_start={build_start:.3f})"
        )

    resolved = target_bin.resolve()
    if validated_out is not None:
        dest = validated_out.resolve()
        if dest.exists() and dest.is_dir():
            raise SystemExit(
                f"--out must be a file path, not a directory: {out_path!r}"
            )
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(resolved, dest)
        if os.name != "nt":
            st = dest.stat()
            dest.chmod(st.st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
        return dest

    return resolved


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Build the MoonCUE native CLI executable."
    )
    parser.add_argument(
        "--debug",
        action="store_true",
        help="Build in debug mode instead of release mode.",
    )
    parser.add_argument(
        "--out",
        type=str,
        default=None,
        help="Optional destination file path to copy the built executable.",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Print build metadata as JSON on stdout.",
    )
    args = parser.parse_args(argv)

    binary = build_cli(debug=args.debug, out_path=args.out)
    if args.as_json:
        payload = {
            "binary": str(binary),
            "mode": "debug" if args.debug else "release",
            "platform": platform.system().lower(),
        }
        print(json.dumps(payload))
    else:
        print(str(binary))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
