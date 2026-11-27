#!/usr/bin/env python3
"""Real-subprocess end-to-end tests for the MoonCUE native CLI binary."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def build_native_cli() -> Path:
    build_script = repo_root() / "scripts" / "build_cli.py"
    proc = subprocess.run(
        [sys.executable, str(build_script), "--json"],
        cwd=str(repo_root()),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise AssertionError(
            f"build_cli.py failed ({proc.returncode}):\n{proc.stdout}\n{proc.stderr}"
        )
    meta = json.loads(proc.stdout)
    binary = Path(meta["binary"])
    assert binary.is_file(), f"built binary does not exist: {binary}"
    assert meta["mode"] == "release", f"unexpected mode: {meta}"
    return binary


def run_cli(
    binary: Path,
    args: list[str],
    *,
    stdin_bytes: bytes | None = None,
    cwd: Path | None = None,
) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        [str(binary), *args],
        input=stdin_bytes,
        cwd=str(cwd) if cwd is not None else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )


def assert_lf_only(data: bytes, label: str) -> None:
    assert b"\r\n" not in data, f"{label}: unexpected CRLF in stdout: {data!r}"


def test_meta_and_usage(binary: Path, tmp: Path) -> None:
    # version
    p = run_cli(binary, ["version"], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert p.stdout == b"mooncue 0.1.0\n", p.stdout
    assert p.stderr == b""
    assert_lf_only(p.stdout, "version")

    # --help
    p = run_cli(binary, ["--help"], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert b"Usage:" in p.stdout or b"mooncue" in p.stdout
    assert_lf_only(p.stdout, "--help")

    # no args -> exit 2
    p = run_cli(binary, [], cwd=tmp)
    assert p.returncode == 2, f"expected exit 2, got {p.returncode}"
    assert p.stdout == b""
    assert len(p.stderr) > 0

    # unknown command -> exit 2
    p = run_cli(binary, ["bogus-cmd"], cwd=tmp)
    assert p.returncode == 2, f"expected exit 2, got {p.returncode}"
    assert b"unknown command" in p.stderr

    # unknown flag -> exit 2
    p = run_cli(binary, ["eval", "--definitely-unknown"], cwd=tmp)
    assert p.returncode == 2, f"expected exit 2, got {p.returncode}"
    assert b"unknown flag" in p.stderr

    # version junk -> exit 2
    p = run_cli(binary, ["version", "junk"], cwd=tmp)
    assert p.returncode == 2, f"expected exit 2 for version junk, got {p.returncode}"
    assert len(p.stderr) > 0

    # help unknown -> exit 2; help vet -> exit 0
    p = run_cli(binary, ["help", "unknown"], cwd=tmp)
    assert p.returncode == 2, f"expected exit 2 for help unknown, got {p.returncode}"
    p = run_cli(binary, ["help", "vet"], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert b"mooncue vet" in p.stdout


def test_eval(binary: Path, tmp: Path) -> None:
    # stdin
    p = run_cli(binary, ["eval", "-"], stdin_bytes=b"a: 1\nb: a + 2\n", cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert_lf_only(p.stdout, "eval stdin")
    out = p.stdout.decode("utf-8")
    assert "a: 1" in out and "b: 3" in out, out

    # file
    f = tmp / "sample.cue"
    f.write_bytes(b"#Server: {\n\thost: string\n\tport: int | *8080\n}\na: 10\nb: 32\ns: #Server & {host: \"localhost\"}\n")
    p = run_cli(binary, ["eval", str(f)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert_lf_only(p.stdout, "eval file")
    assert "localhost" in p.stdout.decode("utf-8")

    # -c concrete fail (exit 1) vs pass (exit 0)
    inc = tmp / "incomplete.cue"
    inc.write_bytes(b"name: string\nport: int\n")
    p = run_cli(binary, ["eval", "-c", str(inc)], cwd=tmp)
    assert p.returncode == 1, f"expected concrete fail exit 1, got {p.returncode}"
    assert len(p.stderr) > 0

    conc = tmp / "concrete.cue"
    conc.write_bytes(b"name: \"api\"\nport: 443\n")
    p = run_cli(binary, ["eval", "-c", str(conc)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert "443" in p.stdout.decode("utf-8")

    # -e "a + b"
    p = run_cli(binary, ["eval", "-e", "a + b", str(f)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert p.stdout.decode("utf-8").strip() == "42", p.stdout

    # -e "#Server"
    p = run_cli(binary, ["eval", "-e", "#Server", str(f)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    out_srv = p.stdout.decode("utf-8")
    assert "host: string" in out_srv and "8080" in out_srv, out_srv

    # -e optional field leak regression: uninstantiated optional fails, instantiated succeeds
    p_opt_fail = run_cli(binary, ["eval", "-e", "a", "-"], stdin_bytes=b"a?: 1\n", cwd=tmp)
    assert p_opt_fail.returncode == 1, (
        f"expected -e a on uninstantiated optional to exit 1, got {p_opt_fail.returncode}: {p_opt_fail.stdout}"
    )
    p_opt_ok = run_cli(
        binary, ["eval", "-e", "a", "-"], stdin_bytes=b"a?: 1\na: 1\n", cwd=tmp
    )
    assert p_opt_ok.returncode == 0, p_opt_ok.stderr
    assert p_opt_ok.stdout.decode("utf-8").strip() == "1", p_opt_ok.stdout

    # --out json | yaml | cue
    p_json = run_cli(binary, ["eval", "--out", "json", str(conc)], cwd=tmp)
    assert p_json.returncode == 0, p_json.stderr
    assert_lf_only(p_json.stdout, "eval --out json")
    assert json.loads(p_json.stdout.decode("utf-8")) == {"name": "api", "port": 443}

    p_yaml = run_cli(binary, ["eval", "--out", "yaml", str(conc)], cwd=tmp)
    assert p_yaml.returncode == 0, p_yaml.stderr
    assert_lf_only(p_yaml.stdout, "eval --out yaml")
    yaml_out = p_yaml.stdout.decode("utf-8")
    assert "name: api" in yaml_out and "port: 443" in yaml_out, yaml_out

    p_cue = run_cli(binary, ["eval", "--out", "cue", str(conc)], cwd=tmp)
    assert p_cue.returncode == 0, p_cue.stderr
    assert_lf_only(p_cue.stdout, "eval --out cue")
    cue_out = p_cue.stdout.decode("utf-8")
    assert 'name: "api"' in cue_out and "port: 443" in cue_out, cue_out


def test_vet(binary: Path, tmp: Path) -> None:
    schema = tmp / "schema.cue"
    schema.write_bytes(b"host: string\nport: int & >0 & <=65535\n")
    good_json = tmp / "good.json"
    good_json.write_bytes(b'{"host": "127.0.0.1", "port": 8080}\n')
    good_yaml = tmp / "good.yaml"
    good_yaml.write_bytes(b"host: example.com\nport: 443\n")

    # CUE + JSON pass (exit 0, silent stdout)
    p = run_cli(binary, ["vet", str(schema), str(good_json)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert p.stdout == b"", p.stdout
    assert p.stderr == b"", p.stderr

    # CUE + YAML pass
    p = run_cli(binary, ["vet", str(schema), str(good_yaml)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert p.stdout == b"", p.stdout

    # Multi-data isolation: data1 has host, data2 misses host -> must fail!
    bad_json = tmp / "missing_host.json"
    bad_json.write_bytes(b'{"port": 9090}\n')
    p = run_cli(
        binary, ["vet", str(schema), str(good_json), str(bad_json)], cwd=tmp
    )
    assert p.returncode == 1, f"multi-data isolation failed: {p.returncode}"
    assert len(p.stderr) > 0

    # -d #Server
    def_schema = tmp / "server_schema.cue"
    def_schema.write_bytes(b"#Server: {\n\thost: string\n\tport: int & >0\n}\n")
    p = run_cli(
        binary, ["vet", "-d", "#Server", str(def_schema), str(good_json)], cwd=tmp
    )
    assert p.returncode == 0, p.stderr
    assert p.stdout == b""

    bad_srv = tmp / "bad_srv.json"
    bad_srv.write_bytes(b'{"host": "x", "port": -1}\n')
    p = run_cli(
        binary, ["vet", "-d", "#Server", str(def_schema), str(bad_srv)], cwd=tmp
    )
    assert p.returncode == 1, f"expected -d #Server fail, got {p.returncode}"

    # --json pass
    p = run_cli(binary, ["vet", "--json", str(schema), str(good_json)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert_lf_only(p.stdout, "vet --json pass")
    payload = json.loads(p.stdout.decode("utf-8"))
    assert payload == {"ok": True, "errors": []}, payload

    # --json fail with raw path ["a.b"]
    dotted_schema = tmp / "dotted_schema.cue"
    dotted_schema.write_bytes(b'"a.b": int & >0\n')
    dotted_bad = tmp / "dotted_bad.json"
    dotted_bad.write_bytes(b'{"a.b": "not-an-int"}\n')
    p = run_cli(
        binary, ["vet", "--json", str(dotted_schema), str(dotted_bad)], cwd=tmp
    )
    assert p.returncode == 1, f"expected vet --json fail exit 1, got {p.returncode}"
    assert_lf_only(p.stdout, "vet --json fail")
    payload = json.loads(p.stdout.decode("utf-8"))
    assert payload["ok"] is False, payload
    assert len(payload["errors"]) >= 1, payload
    paths = [e.get("path") for e in payload["errors"]]
    assert ["a.b"] in paths, f"expected raw path ['a.b'] in {paths}"

    # vet -d -- data.json -> exit 2 (missing flag value before --)
    p = run_cli(binary, ["vet", "-d", "--", str(good_json)], cwd=tmp)
    assert p.returncode == 2, f"expected exit 2 for vet -d --, got {p.returncode}"
    assert b"missing argument" in p.stderr

    # vet --json missing.json -> exit 2 + JSON stdout with IoError
    missing_json = tmp / "missing_vet.json"
    p = run_cli(binary, ["vet", "--json", str(missing_json)], cwd=tmp)
    assert p.returncode == 2, f"expected exit 2 for vet --json missing, got {p.returncode}"
    assert_lf_only(p.stdout, "vet --json missing")
    payload = json.loads(p.stdout.decode("utf-8"))
    assert payload["ok"] is False, payload
    assert len(payload["errors"]) == 1, payload
    assert payload["errors"][0]["kind"] == "IoError", payload
    assert payload["errors"][0]["path"] == [], payload


def test_export(binary: Path, tmp: Path) -> None:
    base_cue = tmp / "base.cue"
    base_cue.write_bytes(b"env: string\nreplicas: int | *2\nservice: string\n")
    part_json = tmp / "part.json"
    part_json.write_bytes(b'{"env": "prod"}\n')
    part_yaml = tmp / "part.yaml"
    part_yaml.write_bytes(b"service: billing\n")

    # --out json (default and explicit)
    p = run_cli(
        binary,
        ["export", "--out", "json", str(base_cue), str(part_json), str(part_yaml)],
        cwd=tmp,
    )
    assert p.returncode == 0, p.stderr
    assert_lf_only(p.stdout, "export --out json")
    data = json.loads(p.stdout.decode("utf-8"))
    assert data == {"env": "prod", "replicas": 2, "service": "billing"}, data

    # --indent 0 (compact single-line JSON)
    p0 = run_cli(
        binary,
        [
            "export",
            "--out",
            "json",
            "--indent",
            "0",
            str(base_cue),
            str(part_json),
            str(part_yaml),
        ],
        cwd=tmp,
    )
    assert p0.returncode == 0, p0.stderr
    assert_lf_only(p0.stdout, "export --indent 0")
    raw_lines = p0.stdout.decode("utf-8").splitlines()
    assert len(raw_lines) == 1, f"expected single-line JSON, got {raw_lines}"
    assert json.loads(raw_lines[0]) == data

    # --out yaml
    py = run_cli(
        binary,
        ["export", "--out", "yaml", str(base_cue), str(part_json), str(part_yaml)],
        cwd=tmp,
    )
    assert py.returncode == 0, py.stderr
    assert_lf_only(py.stdout, "export --out yaml")
    ytext = py.stdout.decode("utf-8")
    assert "env: prod" in ytext and "service: billing" in ytext, ytext

    # --out cue
    pc = run_cli(
        binary,
        ["export", "--out", "cue", str(base_cue), str(part_json), str(part_yaml)],
        cwd=tmp,
    )
    assert pc.returncode == 0, pc.stderr
    assert_lf_only(pc.stdout, "export --out cue")
    ctext = pc.stdout.decode("utf-8")
    assert 'env: "prod"' in ctext and 'service: "billing"' in ctext, ctext


def test_def_stdlib_validators(binary: Path, tmp: Path) -> None:
    src = tmp / "validated.cue"
    src.write_bytes(
        b'import "strings"\n\n'
        b"#App: {\n"
        b"\tname: strings.MinRunes(6) & strings.MaxRunes(12)\n"
        b"}\n"
    )
    p_def = run_cli(binary, ["def", str(src)], cwd=tmp)
    assert p_def.returncode == 0, p_def.stderr
    assert_lf_only(p_def.stdout, "def")
    def_out = p_def.stdout
    assert b"strings" in def_out, def_out

    # Re-evaluate `def` stdout via `mooncue eval -c` with invalid vs valid data
    re_eval_file = tmp / "re_eval_def.cue"
    re_eval_file.write_bytes(def_out)

    bad_short = tmp / "bad_short.cue"
    bad_short.write_bytes(b'app: #App & {name: "bad"}\n')
    p_bad = run_cli(binary, ["eval", "-c", str(re_eval_file), str(bad_short)], cwd=tmp)
    assert p_bad.returncode == 1, (
        f"expected MinRunes validator from def to reject 'bad', got {p_bad.returncode}\n"
        f"def_out:\n{def_out.decode('utf-8', 'replace')}\nstdout:\n{p_bad.stdout.decode('utf-8', 'replace')}"
    )

    bad_long = tmp / "bad_long.cue"
    bad_long.write_bytes(b'app: #App & {name: "this-name-is-way-too-long"}\n')
    p_bad2 = run_cli(binary, ["eval", "-c", str(re_eval_file), str(bad_long)], cwd=tmp)
    assert p_bad2.returncode == 1, (
        f"expected MaxRunes validator from def to reject long name, got {p_bad2.returncode}"
    )

    good_inst = tmp / "good_inst.cue"
    good_inst.write_bytes(b'app: #App & {name: "app-core"}\n')
    p_good = run_cli(
        binary, ["eval", "-c", str(re_eval_file), str(good_inst)], cwd=tmp
    )
    assert p_good.returncode == 0, p_good.stderr
    assert "app-core" in p_good.stdout.decode("utf-8")


def test_fmt(binary: Path, tmp: Path) -> None:
    # stdin
    unfmt = b"a:1\nb:   2\n"
    p = run_cli(binary, ["fmt", "-"], stdin_bytes=unfmt, cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert_lf_only(p.stdout, "fmt stdin")
    assert p.stdout == b"a: 1\nb: 2\n", p.stdout

    # fmt cue:- reads stdin; fmt - cue:- exits 2
    p = run_cli(binary, ["fmt", "cue:-"], stdin_bytes=unfmt, cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert_lf_only(p.stdout, "fmt cue:-")
    assert p.stdout == b"a: 1\nb: 2\n", p.stdout
    p_dup = run_cli(binary, ["fmt", "-", "cue:-"], stdin_bytes=unfmt, cwd=tmp)
    assert p_dup.returncode == 2, f"expected exit 2 for fmt - cue:-, got {p_dup.returncode}"

    # --check fail (exit 1) & pass (exit 0)
    f = tmp / "comments.cue"
    original = (
        b"// header comment\n"
        b"a:1 // inline comment\n"
        b"// between comment\n"
        b"b:   2\n"
        b"// eof comment\n"
    )
    f.write_bytes(original)

    p_chk1 = run_cli(binary, ["fmt", "--check", str(f)], cwd=tmp)
    assert p_chk1.returncode == 1, f"expected fmt --check exit 1, got {p_chk1.returncode}"
    assert str(f).encode("utf-8") in p_chk1.stdout

    # in-place comment preservation
    p_fmt1 = run_cli(binary, ["fmt", str(f)], cwd=tmp)
    assert p_fmt1.returncode == 0, p_fmt1.stderr
    formatted_bytes = f.read_bytes()
    assert_lf_only(formatted_bytes, "fmt in-place file")
    formatted_text = formatted_bytes.decode("utf-8")
    for comment in (
        "// header comment",
        "// inline comment",
        "// between comment",
        "// eof comment",
    ):
        assert comment in formatted_text, f"missing {comment!r} in:\n{formatted_text}"
    assert "a: 1" in formatted_text and "b: 2" in formatted_text, formatted_text

    # --check now passes
    p_chk2 = run_cli(binary, ["fmt", "--check", str(f)], cwd=tmp)
    assert p_chk2.returncode == 0, p_chk2.stderr
    assert p_chk2.stdout == b""

    # Idempotence & unchanged file skipped (mtime unchanged)
    past_ns = time.time_ns() - 10_000_000_000
    os.utime(f, ns=(past_ns, past_ns))
    st_before = f.stat()
    p_fmt2 = run_cli(binary, ["fmt", str(f)], cwd=tmp)
    assert p_fmt2.returncode == 0, p_fmt2.stderr
    st_after = f.stat()
    assert f.read_bytes() == formatted_bytes
    assert st_after.st_mtime_ns == st_before.st_mtime_ns, (
        "unchanged file was rewritten instead of skipped"
    )

    # Symlink rejection: symlink and target remain byte-for-byte intact
    target = tmp / "symlink_target.cue"
    target_bytes = b"x:1\ny:  2\n"
    target.write_bytes(target_bytes)
    link = tmp / "symlink_link.cue"
    symlink_created = False
    try:
        os.symlink(target, link)
        symlink_created = True
    except OSError as exc:
        if os.name == "nt" and getattr(exc, "winerror", None) == 1314:
            print("NOTE: Windows symlink privilege unavailable; skipping symlink creation check")
        else:
            raise

    if symlink_created:
        p_sym = run_cli(binary, ["fmt", str(link)], cwd=tmp)
        assert p_sym.returncode == 2, (
            f"expected symlink fmt exit 2, got {p_sym.returncode}: {p_sym.stderr}"
        )
        assert b"symlink" in p_sym.stderr.lower(), p_sym.stderr
        assert link.is_symlink(), "symlink was replaced instead of preserved"
        assert target.read_bytes() == target_bytes, "symlink target was modified!"

    if os.name == "nt":
        _test_fmt_windows_acl_and_rollback(binary, tmp)


def _win_get_current_user_sid() -> str:
    import ctypes
    from ctypes import wintypes

    advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    TOKEN_QUERY = 0x0008
    TokenUser = 1

    kernel32.GetCurrentProcess.restype = wintypes.HANDLE
    advapi32.OpenProcessToken.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.HANDLE),
    ]
    advapi32.OpenProcessToken.restype = wintypes.BOOL
    advapi32.GetTokenInformation.argtypes = [
        wintypes.HANDLE,
        ctypes.c_int,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
    ]
    advapi32.GetTokenInformation.restype = wintypes.BOOL
    advapi32.ConvertSidToStringSidW.argtypes = [
        ctypes.c_void_p,
        ctypes.POINTER(wintypes.LPWSTR),
    ]
    advapi32.ConvertSidToStringSidW.restype = wintypes.BOOL
    kernel32.LocalFree.argtypes = [wintypes.HLOCAL]
    kernel32.LocalFree.restype = wintypes.HLOCAL
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.CloseHandle.restype = wintypes.BOOL

    token = wintypes.HANDLE()
    if not advapi32.OpenProcessToken(
        kernel32.GetCurrentProcess(), TOKEN_QUERY, ctypes.byref(token)
    ):
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        needed = wintypes.DWORD(0)
        advapi32.GetTokenInformation(token, TokenUser, None, 0, ctypes.byref(needed))
        buf = ctypes.create_string_buffer(needed.value)
        if not advapi32.GetTokenInformation(
            token, TokenUser, buf, needed.value, ctypes.byref(needed)
        ):
            raise ctypes.WinError(ctypes.get_last_error())
        sid_ptr = ctypes.c_void_p.from_buffer(buf)
        sid_str_ptr = wintypes.LPWSTR()
        if not advapi32.ConvertSidToStringSidW(sid_ptr, ctypes.byref(sid_str_ptr)):
            raise ctypes.WinError(ctypes.get_last_error())
        try:
            return str(sid_str_ptr.value)
        finally:
            kernel32.LocalFree(sid_str_ptr)
    finally:
        kernel32.CloseHandle(token)


def _win_get_dacl_sddl(path: Path) -> str:
    import ctypes
    from ctypes import wintypes

    advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    DACL_SECURITY_INFORMATION = 0x00000004
    SDDL_REVISION_1 = 1
    ERROR_INSUFFICIENT_BUFFER = 122

    advapi32.GetFileSecurityW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.c_void_p,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
    ]
    advapi32.GetFileSecurityW.restype = wintypes.BOOL
    advapi32.ConvertSecurityDescriptorToStringSecurityDescriptorW.argtypes = [
        ctypes.c_void_p,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.POINTER(wintypes.LPWSTR),
        ctypes.POINTER(wintypes.ULONG),
    ]
    advapi32.ConvertSecurityDescriptorToStringSecurityDescriptorW.restype = wintypes.BOOL
    kernel32.LocalFree.argtypes = [wintypes.HLOCAL]
    kernel32.LocalFree.restype = wintypes.HLOCAL

    needed = wintypes.DWORD(0)
    ok = advapi32.GetFileSecurityW(
        str(path), DACL_SECURITY_INFORMATION, None, 0, ctypes.byref(needed)
    )
    err = ctypes.get_last_error()
    if ok or err != ERROR_INSUFFICIENT_BUFFER or needed.value == 0:
        raise ctypes.WinError(err)
    buf = ctypes.create_string_buffer(needed.value)
    if not advapi32.GetFileSecurityW(
        str(path), DACL_SECURITY_INFORMATION, buf, needed.value, ctypes.byref(needed)
    ):
        raise ctypes.WinError(ctypes.get_last_error())
    sddl_ptr = wintypes.LPWSTR()
    if not advapi32.ConvertSecurityDescriptorToStringSecurityDescriptorW(
        buf,
        SDDL_REVISION_1,
        DACL_SECURITY_INFORMATION,
        ctypes.byref(sddl_ptr),
        None,
    ):
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        return str(sddl_ptr.value)
    finally:
        kernel32.LocalFree(sddl_ptr)


def _win_set_dacl_sddl(path: Path, sddl: str) -> None:
    import ctypes
    from ctypes import wintypes

    advapi32 = ctypes.WinDLL("advapi32", use_last_error=True)
    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    DACL_SECURITY_INFORMATION = 0x00000004
    SDDL_REVISION_1 = 1

    advapi32.ConvertStringSecurityDescriptorToSecurityDescriptorW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.POINTER(ctypes.c_void_p),
        ctypes.POINTER(wintypes.ULONG),
    ]
    advapi32.ConvertStringSecurityDescriptorToSecurityDescriptorW.restype = wintypes.BOOL
    advapi32.SetFileSecurityW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        ctypes.c_void_p,
    ]
    advapi32.SetFileSecurityW.restype = wintypes.BOOL
    kernel32.LocalFree.argtypes = [wintypes.HLOCAL]
    kernel32.LocalFree.restype = wintypes.HLOCAL

    sd = ctypes.c_void_p()
    if not advapi32.ConvertStringSecurityDescriptorToSecurityDescriptorW(
        sddl, SDDL_REVISION_1, ctypes.byref(sd), None
    ):
        raise ctypes.WinError(ctypes.get_last_error())
    try:
        if not advapi32.SetFileSecurityW(str(path), DACL_SECURITY_INFORMATION, sd):
            raise ctypes.WinError(ctypes.get_last_error())
    finally:
        kernel32.LocalFree(sd)


def _assert_no_mooncue_temp_files(directory: Path, label: str) -> None:
    leftovers = [
        p.name
        for p in directory.iterdir()
        if p.name.startswith(".mooncue_tmp_") or p.name.startswith(".mooncue_bak_")
    ]
    assert not leftovers, f"{label}: leftover temp/backup files found: {leftovers}"


def _test_fmt_windows_acl_and_rollback(binary: Path, tmp: Path) -> None:
    import ctypes
    from ctypes import wintypes

    kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    GENERIC_READ = 0x80000000
    FILE_SHARE_READ = 0x00000001
    OPEN_EXISTING = 3
    FILE_ATTRIBUTE_NORMAL = 0x00000080
    FILE_ATTRIBUTE_READONLY = 0x00000001
    INVALID_HANDLE_VALUE = wintypes.HANDLE(-1).value

    kernel32.CreateFileW.argtypes = [
        wintypes.LPCWSTR,
        wintypes.DWORD,
        wintypes.DWORD,
        ctypes.c_void_p,
        wintypes.DWORD,
        wintypes.DWORD,
        wintypes.HANDLE,
    ]
    kernel32.CreateFileW.restype = wintypes.HANDLE
    kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    kernel32.CloseHandle.restype = wintypes.BOOL
    kernel32.SetFileAttributesW.argtypes = [wintypes.LPCWSTR, wintypes.DWORD]
    kernel32.SetFileAttributesW.restype = wintypes.BOOL

    # (a) Custom protected DACL preservation across `fmt` write-back
    acl_dir = tmp / "win_acl_dir"
    acl_dir.mkdir()
    acl_file = acl_dir / "custom_acl.cue"
    acl_file.write_bytes(b"a:1\nb:   2\n")
    user_sid = _win_get_current_user_sid()
    custom_sddl = f"D:PAI(A;;FA;;;{user_sid})(A;;FR;;;WD)"
    _win_set_dacl_sddl(acl_file, custom_sddl)
    sddl_before = _win_get_dacl_sddl(acl_file)
    assert ";;;WD)" in sddl_before, f"expected Everyone ACE in {sddl_before}"

    p_acl = run_cli(binary, ["fmt", str(acl_file)], cwd=acl_dir)
    assert p_acl.returncode == 0, f"fmt failed on custom DACL file: {p_acl.stderr}"
    assert acl_file.read_bytes() == b"a: 1\nb: 2\n"
    sddl_after = _win_get_dacl_sddl(acl_file)
    before_flags, _, before_aces = sddl_before.partition("(")
    after_flags, _, after_aces = sddl_after.partition("(")
    assert "P" in after_flags, (
        f"protected DACL flag lost across fmt write-back: {sddl_after}"
    )
    assert after_aces == before_aces and ";;;WD)" in sddl_after, (
        f"custom DACL ACEs were not preserved across fmt write-back:\n"
        f"  before: {sddl_before}\n"
        f"  after:  {sddl_after}"
    )
    _assert_no_mooncue_temp_files(acl_dir, "win_acl_dir")

    # (b) Locked target (open with FILE_SHARE_READ only, no write/delete sharing):
    #     `fmt` can read target, ReplaceFileW fails -> exit 2, target intact, no leftovers
    lock_dir = tmp / "win_lock_dir"
    lock_dir.mkdir()
    locked_file = lock_dir / "locked.cue"
    orig_bytes = b"x:1\ny:   2\n"
    locked_file.write_bytes(orig_bytes)
    h = kernel32.CreateFileW(
        str(locked_file),
        GENERIC_READ,
        FILE_SHARE_READ,
        None,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL,
        None,
    )
    assert h != INVALID_HANDLE_VALUE, (
        f"failed to lock file for test: {ctypes.get_last_error()}"
    )
    try:
        p_lock = run_cli(binary, ["fmt", str(locked_file)], cwd=lock_dir)
        assert p_lock.returncode == 2, (
            f"expected exit 2 on locked target replace failure, got {p_lock.returncode}: {p_lock.stderr}"
        )
        assert len(p_lock.stderr) > 0
        assert locked_file.read_bytes() == orig_bytes, "locked target was corrupted!"
        _assert_no_mooncue_temp_files(lock_dir, "win_lock_dir")
    finally:
        kernel32.CloseHandle(h)

    # (c) Read-only target: ReplaceFileW refuses replacement -> exit 2, target intact, no leftovers
    ro_dir = tmp / "win_ro_dir"
    ro_dir.mkdir()
    ro_file = ro_dir / "readonly.cue"
    ro_file.write_bytes(orig_bytes)
    assert kernel32.SetFileAttributesW(str(ro_file), FILE_ATTRIBUTE_READONLY)
    try:
        p_ro = run_cli(binary, ["fmt", str(ro_file)], cwd=ro_dir)
        assert p_ro.returncode == 2, (
            f"expected exit 2 on read-only target replace failure, got {p_ro.returncode}: {p_ro.stderr}"
        )
        assert len(p_ro.stderr) > 0
        assert ro_file.read_bytes() == orig_bytes, "read-only target was corrupted!"
        _assert_no_mooncue_temp_files(ro_dir, "win_ro_dir")
    finally:
        kernel32.SetFileAttributesW(str(ro_file), FILE_ATTRIBUTE_NORMAL)


def test_unicode_and_error_edges(binary: Path, tmp: Path) -> None:
    # Unicode / Chinese filename + UTF-8 content
    uni = tmp / "测试_配置.cue"
    uni.write_bytes('"消息": "你好世界"\n"端口": 8080\n'.encode("utf-8"))
    p = run_cli(binary, ["eval", "--out", "json", str(uni)], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert_lf_only(p.stdout, "unicode eval")
    assert json.loads(p.stdout.decode("utf-8")) == {"消息": "你好世界", "端口": 8080}

    # In-place fmt on Unicode / Chinese filename
    uni_fmt = tmp / "测试_格式.cue"
    uni_fmt.write_bytes('"名称":"月亮"\n'.encode("utf-8"))
    p_uf = run_cli(binary, ["fmt", str(uni_fmt)], cwd=tmp)
    assert p_uf.returncode == 0, p_uf.stderr
    assert uni_fmt.read_bytes() == '"名称": "月亮"\n'.encode("utf-8")

    # Oversized >1 MiB file -> ResourceLimit (exit 1)
    big = tmp / "oversized.cue"
    big.write_bytes(b"a: 1\n" + (b" " * (1024 * 1024 + 64)) + b"\n")
    p_big = run_cli(binary, ["eval", str(big)], cwd=tmp)
    assert p_big.returncode == 1, f"expected exit 1 for >1 MiB file, got {p_big.returncode}"
    assert len(p_big.stderr) > 0

    # Oversized >1 MiB stdin -> ResourceLimit (exit 1)
    big_stdin = b"a: 1\n" + (b" " * (1024 * 1024 + 64)) + b"\n"
    p_big_in = run_cli(binary, ["eval", "-"], stdin_bytes=big_stdin, cwd=tmp)
    assert p_big_in.returncode == 1, (
        f"expected exit 1 for >1 MiB stdin, got {p_big_in.returncode}"
    )

    # Invalid UTF-8 bytes file (invalid lead, overlong, surrogate) -> exit 1
    for name, bad_bytes in [
        ("bad_utf8_raw.cue", b'a: "\xff\xfe"\n'),
        ("bad_utf8_overlong.cue", b'a: "\xc0\xaf"\n'),
        ("bad_utf8_surrogate.cue", b'a: "\xed\xa0\x80"\n'),
        ("bad_utf8_trunc.cue", b'a: "\xe2\x82'),
    ]:
        bad = tmp / name
        bad.write_bytes(bad_bytes)
        p_utf8 = run_cli(binary, ["eval", str(bad)], cwd=tmp)
        assert p_utf8.returncode == 1, (
            f"{name}: expected exit 1, got {p_utf8.returncode}: {p_utf8.stderr}"
        )
        assert b"utf-8" in p_utf8.stderr.lower(), f"{name}: {p_utf8.stderr}"

    # InvalidUtf8 byte-budget deduction across files in `vet --json`:
    # Two 1 MiB files with only the final byte invalid UTF-8 (0xFF):
    # file 1 fails with InvalidUtf8 and consumes the full 1 MiB budget,
    # so file 2 hits ResourceLimit (TooLarge / exceeds limit) instead of
    # reading a second full 1 MiB.
    mib_bad_payload = (b" " * (1024 * 1024 - 1)) + b"\xff"
    bad_mib_1 = tmp / "bad_utf8_1mib_1.json"
    bad_mib_2 = tmp / "bad_utf8_1mib_2.json"
    bad_mib_1.write_bytes(mib_bad_payload)
    bad_mib_2.write_bytes(mib_bad_payload)
    p_budget = run_cli(
        binary, ["vet", "--json", str(bad_mib_1), str(bad_mib_2)], cwd=tmp
    )
    assert p_budget.returncode == 1, (
        f"expected exit 1 for two 1 MiB InvalidUtf8 files, got {p_budget.returncode}: {p_budget.stderr}"
    )
    assert p_budget.stderr == b"", p_budget.stderr
    assert_lf_only(p_budget.stdout, "vet --json InvalidUtf8 budget")
    budget_payload = json.loads(p_budget.stdout.decode("utf-8"))
    assert budget_payload["ok"] is False, budget_payload
    assert len(budget_payload["errors"]) == 2, budget_payload
    err1, err2 = budget_payload["errors"]
    assert err1["file"] == str(bad_mib_1), err1
    assert err1["kind"] == "SyntaxError", err1
    assert "invalid utf-8" in err1["message"].lower(), err1
    assert err2["file"] == str(bad_mib_2), err2
    assert err2["kind"] == "ResourceLimit", err2
    assert "exceeds limit" in err2["message"].lower(), err2

    # Missing file -> exit 2
    missing = tmp / "does_not_exist.cue"
    p_miss = run_cli(binary, ["eval", str(missing)], cwd=tmp)
    assert p_miss.returncode == 2, f"expected exit 2 for missing file, got {p_miss.returncode}"
    assert len(p_miss.stderr) > 0

    # Duplicate stdin (`- -`) -> exit 2
    p_dup = run_cli(binary, ["eval", "-", "-"], stdin_bytes=b"a: 1\n", cwd=tmp)
    assert p_dup.returncode == 2, f"expected exit 2 for duplicate stdin, got {p_dup.returncode}"
    assert b"stdin" in p_dup.stderr.lower(), p_dup.stderr

    # Directory passed as file -> exit 2
    sub = tmp / "a_dir.cue"
    sub.mkdir()
    p_dir = run_cli(binary, ["eval", str(sub)], cwd=tmp)
    assert p_dir.returncode == 2, f"expected exit 2 for directory, got {p_dir.returncode}"
    assert b"directory" in p_dir.stderr.lower(), p_dir.stderr


def main() -> int:
    binary = build_native_cli()
    tests = [
        test_meta_and_usage,
        test_eval,
        test_vet,
        test_export,
        test_def_stdlib_validators,
        test_fmt,
        test_unicode_and_error_edges,
    ]
    with tempfile.TemporaryDirectory(prefix="mooncue_cli_e2e_") as td:
        tmp = Path(td)
        for fn in tests:
            fn(binary, tmp)
            print(f"PASS {fn.__name__}")
    print(f"ALL {len(tests)} E2E TEST GROUPS PASSED ({binary})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
