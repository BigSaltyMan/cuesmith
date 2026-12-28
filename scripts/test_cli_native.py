#!/usr/bin/env python3
"""Real-subprocess end-to-end tests for the CueSmith native CLI binary."""

from __future__ import annotations

import base64
import json
import os
import stat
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
    expected_name = "cuesmith.exe" if os.name == "nt" else "cuesmith"
    assert binary.name == expected_name, f"unexpected binary name: {binary.name}"
    assert meta["mode"] == "release", f"unexpected mode: {meta}"
    return binary


def run_cli(
    binary: Path,
    args: list[str],
    *,
    stdin_bytes: bytes | None = None,
    cwd: Path | None = None,
    timeout: float | None = None,
) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        [str(binary), *args],
        input=stdin_bytes,
        cwd=str(cwd) if cwd is not None else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
    )


def assert_lf_only(data: bytes, label: str) -> None:
    assert b"\r\n" not in data, f"{label}: unexpected CRLF in stdout: {data!r}"


def test_meta_and_usage(binary: Path, tmp: Path) -> None:
    # version
    p = run_cli(binary, ["version"], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert p.stdout == b"cuesmith 0.3.5\n", p.stdout
    assert p.stderr == b""
    assert_lf_only(p.stdout, "version")

    # --help
    p = run_cli(binary, ["--help"], cwd=tmp)
    assert p.returncode == 0, p.stderr
    assert b"Usage:" in p.stdout and b"cuesmith" in p.stdout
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
    assert b"cuesmith vet" in p.stdout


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

    # Re-evaluate `def` stdout via `cuesmith eval -c` with invalid vs valid data
    re_eval_file = tmp / "re_eval_def.cue"
    re_eval_file.write_bytes(def_out)

    bad_short = tmp / "bad_short.cue"
    bad_short.write_bytes(b'app: #App & {name: "bad"}\n')
    p_bad = run_cli(binary, ["eval", "-c", str(re_eval_file), str(bad_short)], cwd=tmp)
    assert p_bad.returncode == 1, (
        f"expected MinRunes validator from def to reject 'bad', got {p_bad.returncode}\n"
        f"def_out:\n{def_out.decode('utf-8', 'replace')}\nstdout:\n{p_bad.stdout.decode('utf-8', 'replace')}"
    )

    assert b"strings.MinRunes(6)" in p_bad.stderr, p_bad.stderr
    assert b"fewer than minimum 6" in p_bad.stderr, p_bad.stderr
    assert not any(x in p_bad.stderr.lower() for x in
                   (b"undefined reference", b"resource limit", b"exceeds limit")), p_bad.stderr

    bad_long = tmp / "bad_long.cue"
    bad_long.write_bytes(b'app: #App & {name: "this-name-is-way-too-long"}\n')
    p_bad2 = run_cli(binary, ["eval", "-c", str(re_eval_file), str(bad_long)], cwd=tmp)
    assert p_bad2.returncode == 1, (
        f"expected MaxRunes validator from def to reject long name, got {p_bad2.returncode}"
    )

    assert b"strings.MaxRunes(12)" in p_bad2.stderr, p_bad2.stderr
    assert b"more than maximum 12" in p_bad2.stderr, p_bad2.stderr
    assert not any(x in p_bad2.stderr.lower() for x in
                   (b"undefined reference", b"resource limit", b"exceeds limit")), p_bad2.stderr

    good_inst = tmp / "good_inst.cue"
    good_inst.write_bytes(b'app: #App & {name: "app-core"}\n')
    p_good = run_cli(
        binary, ["eval", "-c", str(re_eval_file), str(good_inst)], cwd=tmp
    )
    assert p_good.returncode == 0, p_good.stderr
    assert "app-core" in p_good.stdout.decode("utf-8")


def test_definition_imported_owners(binary: Path, tmp: Path) -> None:
    """Move the actual CLI output outside its module. Verify both generations."""
    cases = [
        # A library sees its own hidden slot; its caller cannot replace it.
        ("live", '#T:{R=x:{n:*3|int,_h:n,"_h":71},y:R._h,q:x["_h"]}',
         [('out:#A & {x:{n:11,_h:99}}', {"out":{"x":{"n":11,"_h":71},"y":11,"q":71}}),
          ("out:#A & {x:n:11,y:99}", "conflicting values"), ("out:#A.x._h", "field")]),
        # A value-only import still retains its delayed concrete-key binder.
        ("frozen", 'import "strings"\nmarker:strings.ToUpper("z")\n#T:{base:*2|int,mirror:base,[K= =~"^p"]:{name:K,n:base}}',
         [('out:#A & {base:9,px:{}}', {"out":{"base":9,"mirror":2,"px":{"name":"px","n":2}}}),
          ('out:#A & {base:9,px:{name:"py"}}', "conflicting values")]),
        # An imported disjunction (as a Value rather than a live plan) must
        # remain in the same state; selecting its default alone is not enough.
        ("choice", 'import "strings"\nmarker:strings.ToUpper("z")\n#T:*{u:2}|{v:"q"}',
         [('out:#A',{"out":{"u":2}}),('out:#A & {}',"mismatched types disjunction and struct"),
          ('out:#A & {u:2}',"mismatched types disjunction and struct")]),
    ]
    for name, library, probes in cases:
        area = tmp / ("def_owner_" + name)
        module = area / "module"
        standalone = area / "standalone"
        for folder in (module/"cue.mod", module/"lib", module/"app", standalone):
            folder.mkdir(parents=True,exist_ok=True)
        (module/"cue.mod/module.cue").write_text('module: "example.org/ownership@v0"\nlanguage:{version:"v0.9.0"}\n', encoding="utf-8")
        (module/"lib/types.cue").write_text("package lib\n" + library + "\n",encoding="utf-8")
        (module/"app/schema.cue").write_text('package app\nimport lib "example.org/ownership/lib"\n#A:lib.#T\n',encoding="utf-8")
        doc=run_cli(binary, ["def","./app"],cwd=module)
        assert doc.returncode==0,doc.stderr
        (standalone/"first.cue").write_bytes(doc.stdout)
        doc2=run_cli(binary,["def","first.cue"],cwd=standalone)
        assert doc2.returncode==0,doc2.stderr
        (standalone/"second.cue").write_bytes(doc2.stdout)
        for instance,expected in probes:
            text="package app\n"+instance+"\n"
            (module/"app/instance.cue").write_text(text,encoding="utf-8")
            (standalone/"instance.cue").write_text(text,encoding="utf-8")
            for label,args,wd in (("source",["export","./app"],module),("first",["export","first.cue","instance.cue"],standalone),("second",["export","second.cue","instance.cue"],standalone)):
                got=run_cli(binary,args,cwd=wd)
                if isinstance(expected,dict):
                    assert got.returncode==0 and json.loads(got.stdout)==expected,(name,label,got.stdout,got.stderr)
                else:
                    assert got.returncode!=0 and expected in got.stderr.decode(errors="replace").lower(),(name,label,got.stdout,got.stderr)


def test_definition_document_roundtrip(binary: Path, tmp: Path) -> None:
    """Use the shipped process, two document generations, and external inputs."""
    work = tmp / "def_document_roundtrip"
    work.mkdir()
    # The two optional declarations must stay inside the owning conjunction.
    # Merely conjoining the two close() calls plus floating both optional
    # fields to document level still incorrectly accepts j or k.
    cases = [
        (["port:*80|int\nmirror:port"], "port:443", {"port": 443, "mirror": 443}, None),
        (["port:*80|int\nmirror:port"], "port:443\nmirror:80", None, b"conflicting"),
        (["#T:{n:int,twice:n*2}"], "out:#T & {n:8}", {"out":{"n":8,"twice":16}}, None),
        (["{#Private:int}"], "out:#Private & 2", None, b"undefined reference"),
        (['"n":3'], "out:n", None, b"undefined reference"),
        (["n:3"], "out:n", {"n":3,"out":3}, None),
        (["close({x:int,a?:int})\nk?:int", "close({x:int,b?:int})\nj?:string"],
         "x:1", {"x":1}, None),
        (["close({x:int,a?:int})\nk?:int", "close({x:int,b?:int})\nj?:string"],
         'x:1\nj:"q"', None, b"not allowed"),
        (["close({x:int,a?:int})\nk?:int", "close({x:int,b?:int})\nj?:string"],
         'x:1\na:7', None, b"not allowed"),
        (["let A=1\nleft:A", "let A=2\nright:A"], 'sum:left+right',
         {"left":1,"right":2,"sum":3}, None),
    ]
    for ci, (texts, data, value, reason) in enumerate(cases):
        names = []
        for fi, text in enumerate(texts):
            name = f"s{ci}-{fi}.cue"
            (work / name).write_text(text + "\n", encoding="utf-8")
            names.append(name)
        instance = f"i{ci}.cue"
        (work / instance).write_text(data + "\n", encoding="utf-8")
        for generation in range(3):
            p = run_cli(binary, ["export", *names, instance], cwd=work)
            if reason is None:
                assert p.returncode == 0, (ci, generation, p.stderr)
                assert json.loads(p.stdout) == value, (ci, generation, p.stdout)
            else:
                assert p.returncode == 1 and reason in p.stderr.lower(), (ci, generation, p.stderr)
            if generation < 2:
                doc = run_cli(binary, ["def", *names], cwd=work)
                assert doc.returncode == 0 and not doc.stderr, (ci, generation, doc.stderr)
                name = f"d{ci}-{generation}.cue"
                (work / name).write_bytes(doc.stdout)
                names = [name]


def test_definition_absolute_predeclared(binary: Path, tmp: Path) -> None:
    """Preserve original predeclared identity, not merely the shadow-free text."""
    types = [
        ("string", '"ok"', "1"), ("bytes", "'ok'", "1"), ("bool", "true", "1"),
        ("number", "2.5", '"x"'), ("int", "5", "2.5"), ("float", "2.5", "5"),
        ("uint", "5", "-1"), ("rune", "32", "1114112"),
        ("int8", "3", "128"), ("uint8", "3", "256"),
        ("int16", "3", "32768"), ("uint16", "3", "65536"),
        ("int32", "3", "2147483648"), ("uint32", "3", "4294967296"),
        ("int64", "3", "9223372036854775808"), ("uint64", "3", "18446744073709551616"),
        ("int128", "3", "170141183460469231731687303715884105728"),
        ("uint128", "3", "340282366920938463463374607431768211456"),
        ("float32", "2.5", "1e40"), ("float64", "3.5", "1e320"),
    ]
    funcs = [
        ("len", "len([1,2])", "2", "42"),
        ("close", "close({a:1})", "{a:1}", "{a:1,z:2}"),
        ("and", "and([>=0,<=5])", "2", "9"), ("or", "or([1,2])", "1", "8"),
        ("div", "div(7,2)", "3", "8"), ("mod", "mod(7,2)", "1", "8"),
        ("quo", "quo(7,2)", "3", "8"), ("rem", "rem(7,2)", "1", "8"),
        ("matchN", "matchN(1,[1,2])", "1", "7"),
    ]
    cases = [(name, name, good, bad) for name, good, bad in types] + funcs
    for name, expr, good, bad in cases:
        for topology in ("live", "frozen", "transitive"):
            area = tmp / f"def_prelude_{name}_{topology}"
            module = area / "module"
            stand = area / "stand"
            for folder in (module/"cue.mod", module/"lib", module/"base", module/"app", stand):
                folder.mkdir(parents=True, exist_ok=True)
            (module/"cue.mod/module.cue").write_text(
                'module: "example.org/prelude@v0"\nlanguage:{version:"v0.9.0"}\n',encoding="utf-8"
            )
            text = f"#T:{{s:{expr}}}\n"
            if topology == "frozen":
                text = 'import "math"\nmarker: math.Pi\n' + text
            if topology == "transitive":
                (module/"base/a.cue").write_text("package base\n"+text,encoding="utf-8")
                text = 'import "example.org/prelude/base"\n#T:base.#T\n'
            (module/"lib/a.cue").write_text("package lib\n"+text,encoding="utf-8")
            (module/"app/a.cue").write_text(
                'package app\nimport "example.org/prelude/lib"\n#A:lib.#T\n', encoding="utf-8"
            )
            first=run_cli(binary,["def","./app"],cwd=module)
            assert first.returncode==0, (name,topology,first.stderr)
            assert ("__"+name).encode() in first.stdout, (name,topology,first.stdout)
            (stand/"d.cue").write_bytes(first.stdout)
            second=run_cli(binary,["def","d.cue"],cwd=stand)
            assert second.returncode==0 and ("__"+name).encode() in second.stdout, (name,topology,second.stderr,second.stdout)
            (stand/"dd.cue").write_bytes(second.stdout)
            for value,expected in ((good,0),(bad,1)):
                inst=f"package app\n{name}: {bad if any(name == t[0] for t in types) else 7}\nout:#A & {{s:{value}}}\n"
                for dest in (module/"app/i.cue",stand/"i.cue"):
                    dest.write_text(inst,encoding="utf-8")
                src=run_cli(binary,["export","./app","-e","out"],cwd=module)
                assert src.returncode==expected,(name,topology,value,src.stderr)
                for doc in ("d.cue","dd.cue"):
                    got=run_cli(binary,["export",doc,"i.cue","-e","out"],cwd=stand)
                    assert got.returncode==expected,(name,topology,value,doc,got.stderr)
                    if expected==0:
                        assert json.loads(src.stdout)==json.loads(got.stdout),(name,topology,value,doc,got.stdout)
    # True builtin call vs same spelling as imported package selector: the
    # source evaluator treats the former as a builtin, not the import itself.
    area=tmp/"prelude_import_call"
    area.mkdir()
    root=area/"root.cue"
    root.write_text('package p\nimport len "list"\n#T:{n:len([1,2]), x:len.MinItems(0)}\n',encoding="utf-8")
    d=run_cli(binary,["def","root.cue"],cwd=area)
    assert d.returncode==0 and b"len([1, 2])" in d.stdout and b"list.MinItems" in d.stdout,d.stderr
    (area/"d.cue").write_bytes(d.stdout)
    (area/"i.cue").write_text("package p\nout:#T & {x:[]}\n",encoding="utf-8")
    for doc in ("root.cue","d.cue"):
        got=run_cli(binary,["export",doc,"i.cue","-e","out"],cwd=area)
        assert got.returncode==0 and json.loads(got.stdout)=={"n":2,"x":[]},got.stderr
    # Ordinary root references remain late-bound, whereas explicit absolute
    # references reject the poison type. Quoted labels remain ordinary data.
    root.write_text('package p\n#T:{n:string, s:__string, "_":7, "__private":8}\n',encoding="utf-8")
    d=run_cli(binary,["def","root.cue"],cwd=area)
    assert d.returncode==0 and b"n: string" in d.stdout and b"s: __string" in d.stdout,d.stderr
    (area/"d.cue").write_bytes(d.stdout)
    (area/"i.cue").write_text('package p\nstring:1\nout:#T & {n:1,s:"ok"}\n',encoding="utf-8")
    for doc in ("root.cue","d.cue"):
        got=run_cli(binary,["export",doc,"i.cue","-e","out"],cwd=area)
        assert got.returncode==0 and json.loads(got.stdout)=={"n":1,"s":"ok","_":7,"__private":8},got.stderr
    for bad in ('_: 5', '__int: 5', '#T:{__unknown: 5}', 'x: __unknown'):
        got=run_cli(binary,["eval","-"],stdin_bytes=bad.encode(),cwd=area)
        assert got.returncode!=0,(bad,got.stdout)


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

    # Symlink & special-file rejection across all CLI file-reading commands
    _test_nofollow_and_special_files(binary, tmp)

    if os.name == "nt":
        _test_fmt_windows_acl_and_rollback(binary, tmp)


def _test_nofollow_and_special_files(binary: Path, tmp: Path) -> None:
    sub = tmp / "nofollow_sec"
    sub.mkdir(exist_ok=True)
    schema = sub / "schema.cue"
    schema.write_bytes(b"x: int\ny: int\n")

    formatted_target = sub / "formatted_target.cue"
    formatted_bytes = b"x: 1\ny: 2\n"
    formatted_target.write_bytes(formatted_bytes)

    unformatted_target = sub / "unformatted_target.cue"
    unformatted_bytes = b"x:1\ny:  2\n"
    unformatted_target.write_bytes(unformatted_bytes)

    data_target = sub / "data_target.json"
    data_bytes = b'{"x": 1, "y": 2}\n'
    data_target.write_bytes(data_bytes)

    # Regular files and stdin pipes must continue working cleanly
    assert run_cli(binary, ["fmt", "--check", str(formatted_target)], cwd=sub).returncode == 0
    assert run_cli(binary, ["eval", str(formatted_target)], cwd=sub).returncode == 0
    assert run_cli(binary, ["vet", str(schema), str(data_target)], cwd=sub).returncode == 0
    assert run_cli(binary, ["export", str(formatted_target)], cwd=sub).returncode == 0
    p_stdin_eval = run_cli(binary, ["eval", "-"], stdin_bytes=b"x: 1 + 2\n", cwd=sub)
    assert p_stdin_eval.returncode == 0 and b"x: 3" in p_stdin_eval.stdout, p_stdin_eval.stderr
    p_stdin_fmt = run_cli(binary, ["fmt", "-"], stdin_bytes=b"x:1\n", cwd=sub)
    assert p_stdin_fmt.returncode == 0 and p_stdin_fmt.stdout == b"x: 1\n", p_stdin_fmt.stderr
    p_stdin_exp = run_cli(binary, ["export", "-"], stdin_bytes=b"x: 1\n", cwd=sub)
    assert p_stdin_exp.returncode == 0 and b'"x": 1' in p_stdin_exp.stdout, p_stdin_exp.stderr

    # Valid symlinks (formatted, unformatted, JSON data) & broken symlink
    link_fmt = sub / "link_formatted.cue"
    link_unfmt = sub / "link_unformatted.cue"
    link_data = sub / "link_data.json"
    link_broken = sub / "link_broken.cue"
    symlink_created = False
    try:
        os.symlink(formatted_target, link_fmt)
        os.symlink(unformatted_target, link_unfmt)
        os.symlink(data_target, link_data)
        os.symlink(sub / "does_not_exist.cue", link_broken)
        symlink_created = True
    except OSError as exc:
        if os.name == "nt" and getattr(exc, "winerror", None) == 1314:
            print("NOTE: Windows symlink privilege unavailable; skipping file-symlink check")
        else:
            raise

    if symlink_created:
        for label, cmd, target_file, expected_bytes, link_path in [
            ("fmt unformatted symlink", ["fmt", str(link_unfmt)], unformatted_target, unformatted_bytes, link_unfmt),
            ("fmt formatted symlink", ["fmt", str(link_fmt)], formatted_target, formatted_bytes, link_fmt),
            ("fmt --check formatted symlink", ["fmt", "--check", str(link_fmt)], formatted_target, formatted_bytes, link_fmt),
            ("fmt --check unformatted symlink", ["fmt", "--check", str(link_unfmt)], unformatted_target, unformatted_bytes, link_unfmt),
            ("eval symlink", ["eval", str(link_fmt)], formatted_target, formatted_bytes, link_fmt),
            ("export symlink", ["export", str(link_fmt)], formatted_target, formatted_bytes, link_fmt),
            ("vet schema symlink", ["vet", str(link_fmt), str(data_target)], formatted_target, formatted_bytes, link_fmt),
            ("vet data symlink", ["vet", str(schema), str(link_data)], data_target, data_bytes, link_data),
        ]:
            p = run_cli(binary, cmd, cwd=sub)
            assert p.returncode == 2, f"{label}: expected exit 2, got {p.returncode}: {p.stderr}"
            assert b"symlink" in p.stderr.lower(), f"{label}: missing symlink error: {p.stderr}"
            assert link_path.is_symlink(), f"{label}: symlink was replaced!"
            assert target_file.read_bytes() == expected_bytes, f"{label}: target modified!"

        for label, cmd in [
            ("fmt broken symlink", ["fmt", str(link_broken)]),
            ("fmt --check broken symlink", ["fmt", "--check", str(link_broken)]),
            ("eval broken symlink", ["eval", str(link_broken)]),
            ("export broken symlink", ["export", str(link_broken)]),
            ("vet broken symlink", ["vet", str(link_broken)]),
        ]:
            p = run_cli(binary, cmd, cwd=sub)
            assert p.returncode == 2, f"{label}: expected exit 2, got {p.returncode}: {p.stderr}"
            assert b"symlink" in p.stderr.lower(), f"{label}: missing symlink error: {p.stderr}"
            assert link_broken.is_symlink(), f"{label}: broken symlink altered!"

    if os.name == "nt":
        # Windows: NUL character device must be rejected as special file by fmt / fmt --check
        for label, cmd in [
            ("fmt --check NUL", ["fmt", "--check", "NUL"]),
            ("fmt NUL", ["fmt", "NUL"]),
        ]:
            p = run_cli(binary, cmd, cwd=sub)
            assert p.returncode == 2, f"{label}: expected exit 2, got {p.returncode}: {p.stderr}"
            assert b"special" in p.stderr.lower(), f"{label}: expected special file error: {p.stderr}"

        # Windows: Real named pipe with .cue / .json suffix must be rejected via GetFileType != FILE_TYPE_DISK
        import ctypes
        from ctypes import wintypes

        kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
        kernel32.CreateNamedPipeW.argtypes = [
            wintypes.LPCWSTR,
            wintypes.DWORD,
            wintypes.DWORD,
            wintypes.DWORD,
            wintypes.DWORD,
            wintypes.DWORD,
            wintypes.DWORD,
            ctypes.c_void_p,
        ]
        kernel32.CreateNamedPipeW.restype = wintypes.HANDLE
        kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
        kernel32.CloseHandle.restype = wintypes.BOOL
        INVALID_HANDLE_VALUE = ctypes.c_void_p(-1).value
        PIPE_ACCESS_OUTBOUND = 0x00000002
        PIPE_TYPE_BYTE = 0x00000000
        PIPE_NOWAIT = 0x00000001

        for ext, cmds in [
            ("cue", [
                ("eval named pipe", ["eval"]),
                ("export named pipe", ["export"]),
                ("fmt --check named pipe", ["fmt", "--check"]),
                ("fmt named pipe", ["fmt"]),
            ]),
            ("json", [
                ("vet data named pipe", ["vet", str(schema)]),
            ]),
        ]:
            for idx, (label, prefix_cmd) in enumerate(cmds):
                pipe_name = f"\\\\.\\pipe\\cuesmith_test_{os.getpid()}_{ext}_{idx}.{ext}"
                h_pipe = kernel32.CreateNamedPipeW(
                    pipe_name,
                    PIPE_ACCESS_OUTBOUND,
                    PIPE_TYPE_BYTE | PIPE_NOWAIT,
                    1,
                    4096,
                    4096,
                    0,
                    None,
                )
                assert h_pipe != INVALID_HANDLE_VALUE, f"CreateNamedPipeW failed: {ctypes.get_last_error()}"
                try:
                    p = run_cli(binary, [*prefix_cmd, pipe_name], cwd=sub, timeout=5.0)
                    assert p.returncode == 2, f"{label}: expected exit 2, got {p.returncode}: {p.stderr}"
                    assert b"special" in p.stderr.lower(), f"{label}: expected special file error: {p.stderr}"
                finally:
                    kernel32.CloseHandle(h_pipe)

        # Windows: NTFS directory junction (requires no admin/Developer Mode) must be rejected as reparse point
        jtarget = sub / "jtarget_dir"
        jtarget.mkdir(exist_ok=True)
        jlink = sub / "junction_dir.cue"
        mkj = subprocess.run(
            ["cmd", "/c", "mklink", "/J", str(jlink), str(jtarget)],
            capture_output=True,
            text=True,
            cwd=sub,
        )
        if mkj.returncode != 0:
            # Query volume filesystem type; fail loudly on NTFS or CI instead of silently skipping
            fs_buf = ctypes.create_unicode_buffer(64)
            root_path = str(sub.resolve().anchor)
            kernel32.GetVolumeInformationW.argtypes = [
                wintypes.LPCWSTR,
                wintypes.LPWSTR,
                wintypes.DWORD,
                ctypes.c_void_p,
                ctypes.c_void_p,
                ctypes.c_void_p,
                wintypes.LPWSTR,
                wintypes.DWORD,
            ]
            kernel32.GetVolumeInformationW.restype = wintypes.BOOL
            got_fs = kernel32.GetVolumeInformationW(
                root_path, None, 0, None, None, None, fs_buf, len(fs_buf)
            )
            if not got_fs:
                raise AssertionError(
                    f"mklink /J failed ({mkj.returncode}) and GetVolumeInformationW failed "
                    f"(winerror={ctypes.get_last_error()}): stdout={mkj.stdout!r}, stderr={mkj.stderr!r}"
                )
            fs_name = fs_buf.value.upper()
            if os.environ.get("GITHUB_ACTIONS") == "true" or fs_name in ("NTFS", "REFS"):
                raise AssertionError(
                    f"mklink /J failed on {fs_name} ({mkj.returncode}): "
                    f"stdout={mkj.stdout!r}, stderr={mkj.stderr!r}"
                )
            print(
                f"NOTE: skipping Windows junction check on non-NTFS filesystem "
                f"({fs_name}): {mkj.stderr.strip() or mkj.stdout.strip()}"
            )
        else:
            try:
                for label, cmd in [
                    ("eval junction", ["eval", str(jlink)]),
                    ("export junction", ["export", str(jlink)]),
                    ("fmt --check junction", ["fmt", "--check", str(jlink)]),
                    ("fmt junction", ["fmt", str(jlink)]),
                    ("vet junction", ["vet", str(jlink), str(data_target)]),
                ]:
                    p_j = run_cli(binary, cmd, cwd=sub)
                    assert p_j.returncode == 2, f"{label}: expected exit 2, got {p_j.returncode}: {p_j.stderr}"
                    assert b"symlink" in p_j.stderr.lower(), f"{label}: expected symlink/reparse error: {p_j.stderr}"
            finally:
                subprocess.run(["cmd", "/c", "rmdir", str(jlink)], capture_output=True, cwd=sub)
    else:
        # POSIX: FIFO (named pipe) with .cue/.json extension and no writer must fail immediately (O_NONBLOCK)
        fifo_cue = sub / "no_writer.cue"
        fifo_json = sub / "no_writer.json"
        os.mkfifo(fifo_cue)
        os.mkfifo(fifo_json)
        for label, cmd in [
            ("eval FIFO", ["eval", str(fifo_cue)]),
            ("export FIFO", ["export", str(fifo_cue)]),
            ("fmt --check FIFO", ["fmt", "--check", str(fifo_cue)]),
            ("fmt FIFO", ["fmt", str(fifo_cue)]),
            ("vet schema FIFO", ["vet", str(fifo_cue), str(data_target)]),
            ("vet data FIFO", ["vet", str(schema), str(fifo_json)]),
        ]:
            p = run_cli(binary, cmd, cwd=sub, timeout=5.0)
            assert p.returncode == 2, f"{label}: expected exit 2, got {p.returncode}: {p.stderr}"
            assert b"path is not a regular file" in p.stderr.lower(), f"{label}: expected read-stage regular-file error: {p.stderr}"
        assert stat.S_ISFIFO(os.lstat(fifo_cue).st_mode), "FIFO cue was modified"
        assert stat.S_ISFIFO(os.lstat(fifo_json).st_mode), "FIFO json was modified"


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


def _assert_no_cuesmith_temp_files(directory: Path, label: str) -> None:
    leftovers = [
        p.name
        for p in directory.iterdir()
        if p.name.startswith(".cuesmith_tmp_")
        or p.name.startswith(".cuesmith_bak_")
        or p.name.startswith("cuesmith_")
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
    _assert_no_cuesmith_temp_files(acl_dir, "win_acl_dir")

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
        _assert_no_cuesmith_temp_files(lock_dir, "win_lock_dir")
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
        _assert_no_cuesmith_temp_files(ro_dir, "win_ro_dir")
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


def test_schema_commands(binary: Path, tmp: Path) -> None:
    schema_dir = tmp / "schema_cmds"
    schema_dir.mkdir()
    root = repo_root()

    # help topics
    p_h_imp = run_cli(binary, ["help", "import-schema"], cwd=schema_dir)
    assert p_h_imp.returncode == 0, p_h_imp.stderr
    assert b"cuesmith import-schema" in p_h_imp.stdout
    assert_lf_only(p_h_imp.stdout, "help import-schema")

    p_h_exp = run_cli(binary, ["help", "export-schema"], cwd=schema_dir)
    assert p_h_exp.returncode == 0, p_h_exp.stderr
    assert b"cuesmith export-schema" in p_h_exp.stdout
    assert_lf_only(p_h_exp.stdout, "help export-schema")

    # 1. import-schema examples/json-schema-import/service.schema.json -d #Service -o <tmp>/service.cue
    #    then vet valid.json (exit 0) and invalid.json (exit 1)
    example_dir = root / "examples" / "json-schema-import"
    service_schema = example_dir / "service.schema.json"
    valid_json = example_dir / "valid.json"
    invalid_json = example_dir / "invalid.json"
    out_cue = schema_dir / "service.cue"

    p_imp = run_cli(
        binary,
        ["import-schema", str(service_schema), "-d", "#Service", "-o", str(out_cue)],
        cwd=schema_dir,
    )
    assert p_imp.returncode == 0, p_imp.stderr
    assert p_imp.stdout == b"", p_imp.stdout
    assert p_imp.stderr == b"", p_imp.stderr
    assert out_cue.is_file(), "import-schema -o did not create output file"
    cue_bytes = out_cue.read_bytes()
    assert_lf_only(cue_bytes, "import-schema -o file")
    assert b"#Service:" in cue_bytes, cue_bytes
    _assert_no_cuesmith_temp_files(schema_dir, "import-schema -o")

    p_vet_ok = run_cli(
        binary,
        ["vet", str(out_cue), "-d", "#Service", str(valid_json)],
        cwd=schema_dir,
    )
    assert p_vet_ok.returncode == 0, (
        f"expected vet on valid.json to exit 0, got {p_vet_ok.returncode}: {p_vet_ok.stderr}"
    )
    assert p_vet_ok.stdout == b"", p_vet_ok.stdout

    p_vet_bad = run_cli(
        binary,
        ["vet", str(out_cue), "-d", "#Service", str(invalid_json)],
        cwd=schema_dir,
    )
    assert p_vet_bad.returncode == 1, (
        f"expected vet on invalid.json to exit 1, got {p_vet_bad.returncode}: {p_vet_bad.stderr}"
    )
    assert len(p_vet_bad.stderr) > 0

    # 2. import-schema from stdin (`-`), plus failure leaving existing `-o` file untouched
    stdin_schema = b'{"type":"object","required":["id"],"properties":{"id":{"type":"integer","minimum":1}}}\n'
    p_imp_stdin = run_cli(
        binary,
        ["import-schema", "-"],
        stdin_bytes=stdin_schema,
        cwd=schema_dir,
    )
    assert p_imp_stdin.returncode == 0, p_imp_stdin.stderr
    assert_lf_only(p_imp_stdin.stdout, "import-schema stdin")
    assert b"#Schema:" in p_imp_stdin.stdout

    keep_cue = schema_dir / "keep_import.cue"
    sentinel_cue = b"#Original: {\n\tok: true\n}\n"
    keep_cue.write_bytes(sentinel_cue)
    p_imp_fail = run_cli(
        binary,
        ["import-schema", "-o", str(keep_cue), "-"],
        stdin_bytes=b'{"type":"object","unevaluatedProperties":false}',
        cwd=schema_dir,
    )
    assert p_imp_fail.returncode == 1, (
        f"expected unsupported keyword exit 1, got {p_imp_fail.returncode}: {p_imp_fail.stderr}"
    )
    assert b"unevaluatedProperties" in p_imp_fail.stderr, p_imp_fail.stderr
    assert keep_cue.read_bytes() == sentinel_cue, (
        "import-schema failure clobbered existing -o target!"
    )
    p_imp_items_fail = run_cli(
        binary,
        ["import-schema", "-"],
        stdin_bytes=b'{"type":"array","unevaluatedItems":false}',
        cwd=schema_dir,
    )
    assert p_imp_items_fail.returncode == 1, (
        f"expected unsupported keyword exit 1, got {p_imp_items_fail.returncode}: {p_imp_items_fail.stderr}"
    )
    assert b"unevaluatedItems" in p_imp_items_fail.stderr, p_imp_items_fail.stderr
    _assert_no_cuesmith_temp_files(schema_dir, "import-schema fail")

    # 3. export-schema on multi-file CUE with separate per-file imports & `let` bindings
    #    using `-d #Def --indent 2 -o <tmp>/out.schema.json`
    mf_a = schema_dir / "part_a.cue"
    mf_b = schema_dir / "part_b.cue"
    mf_a.write_bytes(
        b'import s "strings"\n'
        b"let limit = 12\n"
        b"#Def: {\n"
        b"\tname: s.MinRunes(3) & s.MaxRunes(limit)\n"
        b"}\n"
    )
    mf_b.write_bytes(
        b'import s "list"\n'
        b"let limit = 4\n"
        b"#Def: {\n"
        b"\ttags: s.MaxItems(limit) & [...string]\n"
        b"}\n"
    )
    out_schema = schema_dir / "out.schema.json"
    p_exp = run_cli(
        binary,
        [
            "export-schema",
            "-d",
            "#Def",
            "--indent",
            "2",
            "-o",
            str(out_schema),
            str(mf_a),
            str(mf_b),
        ],
        cwd=schema_dir,
    )
    assert p_exp.returncode == 0, p_exp.stderr
    assert p_exp.stdout == b"", p_exp.stdout
    assert p_exp.stderr == b"", p_exp.stderr
    assert out_schema.is_file(), "export-schema -o did not create output file"
    schema_bytes = out_schema.read_bytes()
    assert_lf_only(schema_bytes, "export-schema -o file")
    schema_text = schema_bytes.decode("utf-8")
    assert "\n  " in schema_text, f"expected 2-space indented JSON:\n{schema_text}"
    parsed_schema = json.loads(schema_text)
    assert parsed_schema["$schema"] == "https://json-schema.org/draft/2020-12/schema", (
        parsed_schema
    )
    assert parsed_schema["type"] == "object", parsed_schema
    assert parsed_schema["properties"]["name"]["minLength"] == 3, parsed_schema
    assert parsed_schema["properties"]["name"]["maxLength"] == 12, parsed_schema
    assert parsed_schema["properties"]["tags"]["maxItems"] == 4, parsed_schema
    _assert_no_cuesmith_temp_files(schema_dir, "export-schema -o")

    # 4. export-schema fail-closed on `bytes` returns exit 1 without clobbering `-o`
    bytes_cue = schema_dir / "bytes_only.cue"
    bytes_cue.write_bytes(b"#Bin: {\n\tpayload: bytes\n}\n")
    sentinel_json = b'{"keep": true}\n'
    keep_schema = schema_dir / "keep_export.schema.json"
    keep_schema.write_bytes(sentinel_json)
    p_exp_fail = run_cli(
        binary,
        ["export-schema", "-d", "#Bin", "-o", str(keep_schema), str(bytes_cue)],
        cwd=schema_dir,
    )
    assert p_exp_fail.returncode == 1, (
        f"expected export-schema fail-closed bytes exit 1, got {p_exp_fail.returncode}: {p_exp_fail.stderr}"
    )
    assert b"bytes" in p_exp_fail.stderr.lower(), p_exp_fail.stderr
    assert keep_schema.read_bytes() == sentinel_json, (
        "export-schema failure clobbered existing -o target!"
    )
    _assert_no_cuesmith_temp_files(schema_dir, "export-schema fail")

    # 5. Usage/prefix errors -> exit 2
    p_u1 = run_cli(binary, ["import-schema"], cwd=schema_dir)
    assert p_u1.returncode == 2, f"expected exit 2, got {p_u1.returncode}"
    p_u2 = run_cli(binary, ["import-schema", f"cue:{mf_a}"], cwd=schema_dir)
    assert p_u2.returncode == 2, f"expected exit 2, got {p_u2.returncode}"
    p_u3 = run_cli(binary, ["export-schema"], cwd=schema_dir)
    assert p_u3.returncode == 2, f"expected exit 2, got {p_u3.returncode}"
    p_u4 = run_cli(binary, ["export-schema", f"json:{valid_json}"], cwd=schema_dir)
    assert p_u4.returncode == 2, f"expected exit 2, got {p_u4.returncode}"

    # 6. POSIX non-regular file (FIFO) atomic write rejection
    if hasattr(os, "mkfifo"):
        import stat

        fifo_dir = schema_dir / "posix_fifo"
        fifo_dir.mkdir()
        fifo_path = fifo_dir / "pipe.cue"
        os.mkfifo(fifo_path)
        assert stat.S_ISFIFO(os.lstat(fifo_path).st_mode)

        # export-schema -o <fifo> -> exit 2, FIFO remains a FIFO
        p_fifo_exp = run_cli(
            binary,
            ["export-schema", "-d", "#Def", "-o", str(fifo_path), str(mf_a)],
            cwd=fifo_dir,
        )
        assert p_fifo_exp.returncode == 2, (
            f"expected export-schema -o <fifo> exit 2, got {p_fifo_exp.returncode}: {p_fifo_exp.stderr}"
        )
        assert b"non-regular" in p_fifo_exp.stderr.lower(), p_fifo_exp.stderr
        assert stat.S_ISFIFO(os.lstat(fifo_path).st_mode), (
            "export-schema replaced FIFO instead of preserving it"
        )
        _assert_no_cuesmith_temp_files(fifo_dir, "posix_fifo export-schema")

        # fmt <fifo>: with uniform no-follow / O_NONBLOCK regular-file reads,
        # fmt rejects the FIFO immediately at read time without blocking or
        # touching the FIFO -> exit 2, FIFO remains a FIFO, zero temp files.
        p_fifo_fmt = run_cli(
            binary,
            ["fmt", str(fifo_path)],
            cwd=fifo_dir,
            timeout=5.0,
        )
        assert p_fifo_fmt.returncode == 2, (
            f"expected fmt <fifo> exit 2, got {p_fifo_fmt.returncode}: {p_fifo_fmt.stderr}"
        )
        assert b"path is not a regular file" in p_fifo_fmt.stderr.lower(), p_fifo_fmt.stderr
        assert stat.S_ISFIFO(os.lstat(fifo_path).st_mode), (
            "fmt replaced FIFO instead of preserving it"
        )
        _assert_no_cuesmith_temp_files(fifo_dir, "posix_fifo fmt")
    else:
        print(
            "NOTE: os.mkfifo unavailable on this platform; skipping POSIX FIFO atomic-write check"
        )


def test_modsys_packages(binary: Path, tmp: Path) -> None:
    # 1. examples/multi-pkg-mod/ end-to-end workflow
    multi_ex = repo_root() / "examples" / "multi-pkg-mod"
    p_ex_exp = run_cli(binary, ["export", "./app"], cwd=multi_ex)
    assert p_ex_exp.returncode == 0, p_ex_exp.stderr
    assert_lf_only(p_ex_exp.stdout, "multi-pkg-mod export ./app")
    ex_data = json.loads(p_ex_exp.stdout.decode("utf-8"))
    assert ex_data == {
        "services": {
            "api": {
                "name": "gateway-api",
                "port": 8443,
                "replicas": 3,
                "timeout": "30s",
                "tls": {"enabled": True, "cert": "/etc/certs/api.pem"},
                "labels": {"env": "prod", "tier": "edge"},
            },
            "worker": {
                "name": "billing-worker",
                "port": 9090,
                "replicas": 4,
                "timeout": "30s",
                "labels": {"env": "prod", "tier": "async"},
            },
        }
    }, ex_data

    p_ex_vet = run_cli(binary, ["vet", "./app"], cwd=multi_ex)
    assert p_ex_vet.returncode == 0, p_ex_vet.stderr
    assert p_ex_vet.stdout == b"", p_ex_vet.stdout

    p_ex_def = run_cli(binary, ["def", "./schema"], cwd=multi_ex)
    assert p_ex_def.returncode == 0, p_ex_def.stderr
    assert_lf_only(p_ex_def.stdout, "multi-pkg-mod def ./schema")
    def_text = p_ex_def.stdout.decode("utf-8")
    assert "#Service:" in def_text and "#Port:" in def_text, def_text

    p_ex_schema = run_cli(
        binary, ["export-schema", "-d", "#Service", "./schema"], cwd=multi_ex
    )
    assert p_ex_schema.returncode == 0, p_ex_schema.stderr
    assert_lf_only(p_ex_schema.stdout, "multi-pkg-mod export-schema ./schema")
    svc_schema = json.loads(p_ex_schema.stdout.decode("utf-8"))
    assert svc_schema["$schema"] == "https://json-schema.org/draft/2020-12/schema", (
        svc_schema
    )
    assert svc_schema["type"] == "object", svc_schema
    assert set(svc_schema["required"]) >= {"name", "port", "replicas", "timeout"}, (
        svc_schema
    )

    # 2. Temp workspace cue.mod suite
    mod_ws = tmp / "modsys_ws"
    (mod_ws / "cue.mod" / "pkg" / "example.com" / "lib").mkdir(parents=True)
    (mod_ws / "multi").mkdir(parents=True)
    (mod_ws / "schema").mkdir(parents=True)
    (mod_ws / "app").mkdir(parents=True)
    (mod_ws / "bad_hidden").mkdir(parents=True)

    (mod_ws / "cue.mod" / "module.cue").write_bytes(
        b'module: "example.com/ws@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n'
    )

    # Multi-file root package `.` unification + package-local `_hidden`
    (mod_ws / "root_a.cue").write_bytes(
        b"package ws\n\n_secretPort: 8443\n#Endpoint: {\n\thost: string\n\tport: int | *_secretPort\n}\n"
    )
    (mod_ws / "root_b.cue").write_bytes(
        b'package ws\n\napi: #Endpoint & {\n\thost: "api.internal"\n}\n'
    )
    p_dot = run_cli(binary, ["export", "."], cwd=mod_ws)
    assert p_dot.returncode == 0, p_dot.stderr
    assert_lf_only(p_dot.stdout, "export .")
    assert json.loads(p_dot.stdout.decode("utf-8")) == {
        "api": {"host": "api.internal", "port": 8443}
    }

    # Explicit `:pkg` qualifier (`./multi:alpha` vs `./multi:beta`)
    (mod_ws / "multi" / "a.cue").write_bytes(
        b'package alpha\n\nrole: "alpha"\nreplicas: 2\n'
    )
    (mod_ws / "multi" / "b.cue").write_bytes(
        b'package beta\n\nrole: "beta"\nreplicas: 5\n'
    )
    p_alpha = run_cli(binary, ["export", "./multi:alpha"], cwd=mod_ws)
    assert p_alpha.returncode == 0, p_alpha.stderr
    assert json.loads(p_alpha.stdout.decode("utf-8")) == {
        "role": "alpha",
        "replicas": 2,
    }
    p_beta = run_cli(binary, ["export", "./multi:beta"], cwd=mod_ws)
    assert p_beta.returncode == 0, p_beta.stderr
    assert json.loads(p_beta.stdout.decode("utf-8")) == {
        "role": "beta",
        "replicas": 5,
    }

    # Cross-pkg import + explicit alias + quoted field + deferred optional + aliased pattern
    # + vendored cue.mod/pkg/example.com/lib import
    (mod_ws / "schema" / "svc.cue").write_bytes(
        b'package schema\n\n'
        b'_hiddenSecret: "must-stay-private"\n'
        b'"api-version": "v2"\n'
        b"#Service: {\n"
        b"\tname: string\n"
        b"\ttls?: {\n"
        b"\t\tenabled: bool\n"
        b"\t\tcert: string\n"
        b"\t}\n"
        b"\troutes?: [Name=string]: {\n"
        b"\t\tname: Name\n"
        b"\t\tpath: string\n"
        b"\t}\n"
        b"}\n"
    )
    (mod_ws / "cue.mod" / "pkg" / "example.com" / "lib" / "lib.cue").write_bytes(
        b"package lib\n\n#Tag: {\n\tkey: string\n\tval: string\n}\n"
    )
    (mod_ws / "app" / "main.cue").write_bytes(
        b'package app\n\n'
        b'import (\n'
        b'\ts "example.com/ws/schema"\n'
        b'\t"example.com/lib"\n'
        b')\n\n'
        b'ver: s."api-version"\n'
        b'svc: s.#Service & {\n'
        b'\tname: "edge"\n'
        b"\ttls: {\n"
        b"\t\tenabled: true\n"
        b'\t\tcert: "/etc/tls.crt"\n'
        b"\t}\n"
        b"\troutes: health: {\n"
        b'\t\tpath: "/healthz"\n'
        b"\t}\n"
        b"}\n"
        b'tag: lib.#Tag & {\n\tkey: "env"\n\tval: "prod"\n}\n'
    )
    expected_app = {
        "ver": "v2",
        "svc": {
            "name": "edge",
            "tls": {"enabled": True, "cert": "/etc/tls.crt"},
            "routes": {"health": {"name": "health", "path": "/healthz"}},
        },
        "tag": {"key": "env", "val": "prod"},
    }
    p_app = run_cli(binary, ["export", "./app"], cwd=mod_ws)
    assert p_app.returncode == 0, p_app.stderr
    assert_lf_only(p_app.stdout, "export ./app")
    assert json.loads(p_app.stdout.decode("utf-8")) == expected_app

    # Explicit `.cue` file arg (`app/main.cue`) resolving `cue.mod` upward
    p_file_arg = run_cli(binary, ["export", "app/main.cue"], cwd=mod_ws)
    assert p_file_arg.returncode == 0, p_file_arg.stderr
    assert_lf_only(p_file_arg.stdout, "export app/main.cue")
    assert json.loads(p_file_arg.stdout.decode("utf-8")) == expected_app

    # Hidden cross-pkg reference -> exit 1
    (mod_ws / "bad_hidden" / "main.cue").write_bytes(
        b'package bad_hidden\n\nimport "example.com/ws/schema"\n\nleak: schema._hiddenSecret\n'
    )
    p_hidden = run_cli(binary, ["export", "./bad_hidden"], cwd=mod_ws)
    assert p_hidden.returncode == 1, (
        f"expected hidden cross-pkg ref exit 1, got {p_hidden.returncode}: {p_hidden.stderr}"
    )
    assert len(p_hidden.stderr) > 0

    # Import cycle (`a -> b -> a`) -> exit 1 with "cycle" in stderr
    cyc_ws = tmp / "modsys_cycle_ws"
    (cyc_ws / "cue.mod").mkdir(parents=True)
    (cyc_ws / "a").mkdir(parents=True)
    (cyc_ws / "b").mkdir(parents=True)
    (cyc_ws / "cue.mod" / "module.cue").write_bytes(
        b'module: "example.com/cyc@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n'
    )
    (cyc_ws / "a" / "a.cue").write_bytes(
        b'package a\n\nimport "example.com/cyc/b"\n\nx: b.y\n'
    )
    (cyc_ws / "b" / "b.cue").write_bytes(
        b'package b\n\nimport "example.com/cyc/a"\n\ny: a.x\n'
    )
    p_cyc = run_cli(binary, ["export", "./a"], cwd=cyc_ws)
    assert p_cyc.returncode == 1, (
        f"expected import cycle exit 1, got {p_cyc.returncode}: {p_cyc.stderr}"
    )
    assert b"cycle" in p_cyc.stderr.lower(), p_cyc.stderr

    # Missing target dir `./nonexistent` -> exit 2
    p_missing = run_cli(binary, ["export", "./nonexistent"], cwd=mod_ws)
    assert p_missing.returncode == 2, (
        f"expected missing target dir exit 2, got {p_missing.returncode}: {p_missing.stderr}"
    )
    assert len(p_missing.stderr) > 0

    # Traversal / invalid `:pkg` arg (`../escape`, `app:`) -> exit 2
    p_trav = run_cli(binary, ["export", "../escape"], cwd=mod_ws)
    assert p_trav.returncode == 2, (
        f"expected traversal arg exit 2, got {p_trav.returncode}: {p_trav.stderr}"
    )
    assert len(p_trav.stderr) > 0

    p_bad_pkg = run_cli(binary, ["export", "app:"], cwd=mod_ws)
    assert p_bad_pkg.returncode == 2, (
        f"expected invalid :pkg arg exit 2, got {p_bad_pkg.returncode}: {p_bad_pkg.stderr}"
    )
    assert len(p_bad_pkg.stderr) > 0

    # OS symlink rejection: symlink dir -> exit 2; symlink .cue / symlink cue.mod -> non-zero ("symlink")
    sym_ws = tmp / "modsys_symlink_ws"
    (sym_ws / "dir_case" / "cue.mod").mkdir(parents=True)
    (sym_ws / "dir_case" / "real_pkg").mkdir(parents=True)
    (sym_ws / "dir_case" / "cue.mod" / "module.cue").write_bytes(
        b'module: "example.com/sym@v0"\n'
    )
    (sym_ws / "dir_case" / "real_pkg" / "main.cue").write_bytes(
        b"package real_pkg\n\nx: 1\n"
    )
    link_dir = sym_ws / "dir_case" / "link_pkg"

    (sym_ws / "file_case" / "cue.mod").mkdir(parents=True)
    (sym_ws / "file_case" / "app").mkdir(parents=True)
    (sym_ws / "file_case" / "cue.mod" / "module.cue").write_bytes(
        b'module: "example.com/symfile@v0"\n'
    )
    outside_cue = sym_ws / "file_case" / "outside.cue"
    outside_cue.write_bytes(b"package app\n\nx: 1\n")
    link_cue = sym_ws / "file_case" / "app" / "link.cue"

    (sym_ws / "cuemod_case" / "real_cuemod").mkdir(parents=True)
    (sym_ws / "cuemod_case" / "app").mkdir(parents=True)
    (sym_ws / "cuemod_case" / "schema").mkdir(parents=True)
    (sym_ws / "cuemod_case" / "real_cuemod" / "module.cue").write_bytes(
        b'module: "example.com/symmod@v0"\n'
    )
    (sym_ws / "cuemod_case" / "schema" / "s.cue").write_bytes(
        b"package schema\n\nval: 1\n"
    )
    (sym_ws / "cuemod_case" / "app" / "main.cue").write_bytes(
        b'package app\n\nimport "example.com/symmod/schema"\n\nout: schema.val\n'
    )
    link_cuemod = sym_ws / "cuemod_case" / "cue.mod"

    symlink_created = False
    try:
        os.symlink(
            sym_ws / "dir_case" / "real_pkg", link_dir, target_is_directory=True
        )
        os.symlink(outside_cue, link_cue)
        os.symlink(
            sym_ws / "cuemod_case" / "real_cuemod",
            link_cuemod,
            target_is_directory=True,
        )
        symlink_created = True
    except OSError as exc:
        if os.name == "nt" and (
            getattr(exc, "winerror", None) == 1314 or isinstance(exc, PermissionError)
        ):
            print(
                "NOTE: Windows symlink privilege unavailable; skipping modsys symlink checks"
            )
        else:
            raise

    if symlink_created:
        p_sym_dir = run_cli(binary, ["export", "./link_pkg"], cwd=sym_ws / "dir_case")
        assert p_sym_dir.returncode == 2, (
            f"expected symlink dir export exit 2, got {p_sym_dir.returncode}: {p_sym_dir.stderr}"
        )
        assert b"symlink" in p_sym_dir.stderr.lower(), p_sym_dir.stderr

        p_sym_file = run_cli(binary, ["export", "./app"], cwd=sym_ws / "file_case")
        assert p_sym_file.returncode != 0, (
            f"expected symlink .cue file inside package to fail, got 0: {p_sym_file.stdout}"
        )
        assert b"symlink" in p_sym_file.stderr.lower(), p_sym_file.stderr

        p_sym_mod = run_cli(binary, ["export", "./app"], cwd=sym_ws / "cuemod_case")
        assert p_sym_mod.returncode != 0, (
            f"expected symlink cue.mod inside module to fail, got 0: {p_sym_mod.stdout}"
        )
        assert b"symlink" in p_sym_mod.stderr.lower(), p_sym_mod.stderr


def test_trim_command(binary: Path, tmp: Path) -> None:
    trim_dir = tmp / "trim_cmds"
    trim_dir.mkdir()

    # 0. help trim -> exit 0
    p_help = run_cli(binary, ["help", "trim"], cwd=trim_dir)
    assert p_help.returncode == 0, p_help.stderr
    assert b"cuesmith trim" in p_help.stdout
    assert_lf_only(p_help.stdout, "help trim")

    sample_src = (
        b"#Service: {\n"
        b"\tname: string\n"
        b"\tport: *8080 | int\n"
        b"}\n"
        b"api: #Service & {\n"
        b'\tname: "api"\n'
        b"\tport: 8080\n"
        b"}\n"
    )

    # 1. Stdin `cuesmith trim -` prints trimmed CUE (`port: 8080` removed, `name: "api"` kept, LF-only)
    p_stdin = run_cli(binary, ["trim", "-"], stdin_bytes=sample_src, cwd=trim_dir)
    assert p_stdin.returncode == 0, p_stdin.stderr
    assert_lf_only(p_stdin.stdout, "trim stdin")
    stdin_text = p_stdin.stdout.decode("utf-8")
    assert 'name: "api"' in stdin_text, stdin_text
    assert "port: 8080" not in stdin_text, stdin_text

    # 2. Single file `cuesmith trim main.cue` prints trimmed CUE to stdout and leaves disk unchanged
    main_cue = trim_dir / "main.cue"
    main_cue.write_bytes(sample_src)
    p_stdout = run_cli(binary, ["trim", str(main_cue)], cwd=trim_dir)
    assert p_stdout.returncode == 0, p_stdout.stderr
    assert_lf_only(p_stdout.stdout, "trim stdout")
    stdout_text = p_stdout.stdout.decode("utf-8")
    assert 'name: "api"' in stdout_text, stdout_text
    assert "port: 8080" not in stdout_text, stdout_text
    assert main_cue.read_bytes() == sample_src, "trim without --write modified disk!"

    # 3. `--diff` emits unified diff (`--- `, `+++ `, `-`) and leaves disk unchanged
    p_diff = run_cli(binary, ["trim", "--diff", str(main_cue)], cwd=trim_dir)
    assert p_diff.returncode == 0, p_diff.stderr
    assert_lf_only(p_diff.stdout, "trim --diff")
    diff_text = p_diff.stdout.decode("utf-8")
    assert "--- " in diff_text and "+++ " in diff_text and "\n-" in diff_text, diff_text
    assert main_cue.read_bytes() == sample_src, "trim --diff modified disk!"

    # 4. `--check` -> exit 1 & lists filename, disk unchanged; `--write` -> exit 0, disk updated;
    #    `--check` again -> exit 0 & empty stdout
    p_chk1 = run_cli(binary, ["trim", "--check", str(main_cue)], cwd=trim_dir)
    assert p_chk1.returncode == 1, f"expected trim --check exit 1, got {p_chk1.returncode}"
    assert_lf_only(p_chk1.stdout, "trim --check (dirty)")
    assert str(main_cue).encode("utf-8") in p_chk1.stdout, p_chk1.stdout
    assert main_cue.read_bytes() == sample_src, "trim --check modified disk!"

    p_write = run_cli(binary, ["trim", "--write", str(main_cue)], cwd=trim_dir)
    assert p_write.returncode == 0, p_write.stderr
    _assert_no_cuesmith_temp_files(trim_dir, "trim --write")
    written_bytes = main_cue.read_bytes()
    assert_lf_only(written_bytes, "trim --write file")
    written_text = written_bytes.decode("utf-8")
    assert 'name: "api"' in written_text, written_text
    assert "port: 8080" not in written_text, written_text

    p_chk2 = run_cli(binary, ["trim", "--check", str(main_cue)], cwd=trim_dir)
    assert p_chk2.returncode == 0, f"expected trim --check exit 0 after --write, got {p_chk2.returncode}: {p_chk2.stderr}"
    assert p_chk2.stdout == b"", f"expected empty stdout on clean trim --check, got {p_chk2.stdout!r}"

    # 5. Multi-file schema + data preserving duplicate concrete siblings (`a.cue` + `b.cue`),
    #    `#Def`, `_hidden`, `?`, `!`, `@attr`, and comments (`// header`, `// inline`)
    mf_dir = trim_dir / "multifile"
    mf_dir.mkdir()
    schema_cue = mf_dir / "schema.cue"
    data_cue = mf_dir / "data.cue"
    schema_src = (
        b"#Service: {\n"
        b"\tname:    string\n"
        b"\tport:    *8080 | int\n"
        b'\tenv:     *"prod" | string\n'
        b'\t_hidden: "keep"\n'
        b"\t#Inner: {\n"
        b"\t\tv: int\n"
        b"\t}\n"
        b'\topt?:    "x"\n'
        b"\treq!:    string\n"
        b"}\n"
    )
    data_src = (
        b"// header\n"
        b"api: #Service & {\n"
        b'\tname:    "api" // inline\n'
        b"\tport:    8080\n"
        b'\tenv:     "prod" @keep()\n'
        b'\t_hidden: "keep"\n'
        b"\t#Inner: {\n"
        b"\t\tv: 1\n"
        b"\t}\n"
        b'\topt?: "x"\n'
        b"\treq!: string\n"
        b'\treq:  "ok"\n'
        b"}\n"
    )
    schema_cue.write_bytes(schema_src)
    data_cue.write_bytes(data_src)

    p_mf_before = run_cli(binary, ["export", str(schema_cue), str(data_cue)], cwd=mf_dir)
    assert p_mf_before.returncode == 0, p_mf_before.stderr
    mf_json_before = json.loads(p_mf_before.stdout.decode("utf-8"))

    p_mf_write = run_cli(
        binary, ["trim", "--write", str(schema_cue), str(data_cue)], cwd=mf_dir
    )
    assert p_mf_write.returncode == 0, p_mf_write.stderr
    assert schema_cue.read_bytes() == schema_src, "schema.cue should remain untouched"
    data_trimmed = data_cue.read_bytes().decode("utf-8")
    for preserved in (
        "// header",
        "// inline",
        'name:',
        '"api"',
        "@keep()",
        "_hidden:",
        "#Inner:",
        "opt?:",
        "req!:",
        'req:',
        '"ok"',
    ):
        assert preserved in data_trimmed, f"missing {preserved!r} in:\n{data_trimmed}"
    assert "port:" not in data_trimmed and "8080" not in data_trimmed, data_trimmed

    p_mf_after = run_cli(binary, ["export", str(schema_cue), str(data_cue)], cwd=mf_dir)
    assert p_mf_after.returncode == 0, p_mf_after.stderr
    assert json.loads(p_mf_after.stdout.decode("utf-8")) == mf_json_before

    sib_dir = trim_dir / "siblings"
    sib_dir.mkdir()
    sib_a = sib_dir / "a.cue"
    sib_b = sib_dir / "b.cue"
    sib_a_src = b'x: 1\na: "left"\n'
    sib_b_src = b'x: 1\nb: "right"\n'
    sib_a.write_bytes(sib_a_src)
    sib_b.write_bytes(sib_b_src)
    p_sib_chk = run_cli(binary, ["trim", "--check", str(sib_a), str(sib_b)], cwd=sib_dir)
    assert p_sib_chk.returncode == 0, (
        f"duplicate concrete siblings should not be trimmed, got {p_sib_chk.returncode}: {p_sib_chk.stdout}"
    )
    p_sib_w = run_cli(binary, ["trim", "--write", str(sib_a), str(sib_b)], cwd=sib_dir)
    assert p_sib_w.returncode == 0, p_sib_w.stderr
    assert sib_a.read_bytes() == sib_a_src and sib_b.read_bytes() == sib_b_src

    # 6. `cue.mod` package trim: --check ./app (exit 1) -> --write ./app (exit 0) ->
    #    export ./app JSON strictly unchanged AND trim --check ./app exits 0
    mod_trim = trim_dir / "mod_trim"
    (mod_trim / "cue.mod").mkdir(parents=True)
    (mod_trim / "schema").mkdir(parents=True)
    (mod_trim / "app").mkdir(parents=True)
    (mod_trim / "cue.mod" / "module.cue").write_bytes(
        b'module: "example.com/trimmod@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n'
    )
    schema_pkg_src = (
        b"package schema\n\n"
        b"#Service: {\n"
        b"\tname: string\n"
        b"\tport: *8080 | int\n"
        b"}\n"
    )
    (mod_trim / "schema" / "service.cue").write_bytes(schema_pkg_src)
    app_main = mod_trim / "app" / "main.cue"
    app_main_src = (
        b"package app\n\n"
        b'import "example.com/trimmod/schema"\n\n'
        b"service: schema.#Service & {\n"
        b'\tname: "orders"\n'
        b"\tport: 8080\n"
        b"}\n"
    )
    app_main.write_bytes(app_main_src)

    p_mod_exp_before = run_cli(binary, ["export", "./app"], cwd=mod_trim)
    assert p_mod_exp_before.returncode == 0, p_mod_exp_before.stderr
    mod_json_before = json.loads(p_mod_exp_before.stdout.decode("utf-8"))
    assert mod_json_before == {"service": {"name": "orders", "port": 8080}}

    p_mod_chk1 = run_cli(binary, ["trim", "--check", "./app"], cwd=mod_trim)
    assert p_mod_chk1.returncode == 1, f"expected mod trim --check exit 1, got {p_mod_chk1.returncode}"
    assert "main.cue" in p_mod_chk1.stdout.decode("utf-8"), p_mod_chk1.stdout
    assert app_main.read_bytes() == app_main_src, "mod trim --check modified disk!"

    p_mod_write = run_cli(binary, ["trim", "--write", "./app"], cwd=mod_trim)
    assert p_mod_write.returncode == 0, p_mod_write.stderr
    assert (mod_trim / "schema" / "service.cue").read_bytes() == schema_pkg_src, (
        "imported dependency package should stay read-only"
    )
    app_trimmed = app_main.read_bytes().decode("utf-8")
    assert '"orders"' in app_trimmed and "8080" not in app_trimmed, app_trimmed

    p_mod_exp_after = run_cli(binary, ["export", "./app"], cwd=mod_trim)
    assert p_mod_exp_after.returncode == 0, p_mod_exp_after.stderr
    assert json.loads(p_mod_exp_after.stdout.decode("utf-8")) == mod_json_before

    p_mod_chk2 = run_cli(binary, ["trim", "--check", "./app"], cwd=mod_trim)
    assert p_mod_chk2.returncode == 0, f"expected mod trim --check exit 0, got {p_mod_chk2.returncode}"
    assert p_mod_chk2.stdout == b"", p_mod_chk2.stdout

    # 7. Usage/error guardrails: `trim --write -` (exit 2), `trim --check --write main.cue` (exit 2),
    #    broken file `trim --write broken.cue` (exit 1, disk unchanged!)
    p_u_write_stdin = run_cli(
        binary, ["trim", "--write", "-"], stdin_bytes=b"a: 1\n", cwd=trim_dir
    )
    assert p_u_write_stdin.returncode == 2, (
        f"expected trim --write - exit 2, got {p_u_write_stdin.returncode}"
    )
    assert len(p_u_write_stdin.stderr) > 0

    p_u_conflict = run_cli(
        binary, ["trim", "--check", "--write", str(main_cue)], cwd=trim_dir
    )
    assert p_u_conflict.returncode == 2, (
        f"expected trim --check --write exit 2, got {p_u_conflict.returncode}"
    )
    assert len(p_u_conflict.stderr) > 0

    broken_cue = trim_dir / "broken.cue"
    broken_src = b"a: 1 & 2\n"
    broken_cue.write_bytes(broken_src)
    p_broken = run_cli(binary, ["trim", "--write", str(broken_cue)], cwd=trim_dir)
    assert p_broken.returncode == 1, (
        f"expected trim --write broken.cue exit 1, got {p_broken.returncode}: {p_broken.stderr}"
    )
    assert len(p_broken.stderr) > 0
    assert broken_cue.read_bytes() == broken_src, "broken.cue was modified on error!"


def test_diff_schema_command(binary: Path, tmp: Path) -> None:
    diff_dir = tmp / "diff_schema_cmds"
    diff_dir.mkdir()
    root = repo_root()

    # 0. help diff-schema -> exit 0
    p_help = run_cli(binary, ["help", "diff-schema"], cwd=diff_dir)
    assert p_help.returncode == 0, p_help.stderr
    assert b"cuesmith diff-schema" in p_help.stdout
    assert_lf_only(p_help.stdout, "help diff-schema")

    # 1. examples/schema-compat-gate/openapi-v1.yaml vs openapi-v2.yaml
    gate_dir = root / "examples" / "schema-compat-gate"
    oa_v1 = gate_dir / "openapi-v1.yaml"
    oa_v2 = gate_dir / "openapi-v2.yaml"

    p_oa_text = run_cli(
        binary,
        ["diff-schema", "--format", "text", str(oa_v1), str(oa_v2)],
        cwd=diff_dir,
    )
    assert p_oa_text.returncode == 0, p_oa_text.stderr
    assert_lf_only(p_oa_text.stdout, "diff-schema openapi text")
    oa_text = p_oa_text.stdout.decode("utf-8")
    assert "BREAKING" in oa_text and "COMPATIBLE" in oa_text, oa_text
    for sym in ("Order", "LineItem", "Money", "AuditMeta"):
        assert sym in oa_text, f"missing {sym!r} in text diff:\n{oa_text}"

    p_oa_json = run_cli(
        binary,
        ["diff-schema", "--format", "json", str(oa_v1), str(oa_v2)],
        cwd=diff_dir,
    )
    assert p_oa_json.returncode == 0, p_oa_json.stderr
    assert_lf_only(p_oa_json.stdout, "diff-schema openapi json")
    oa_json = json.loads(p_oa_json.stdout.decode("utf-8"))
    assert oa_json["compatible"] is False, oa_json
    assert oa_json["breaking_count"] >= 4, oa_json
    assert oa_json["compatible_count"] >= 2, oa_json

    p_oa_sarif = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "sarif",
            "--fail-on-breaking",
            str(oa_v1),
            str(oa_v2),
        ],
        cwd=diff_dir,
    )
    assert p_oa_sarif.returncode == 1, (
        f"expected sarif --fail-on-breaking exit 1, got {p_oa_sarif.returncode}: {p_oa_sarif.stderr}"
    )
    assert_lf_only(p_oa_sarif.stdout, "diff-schema openapi sarif")
    sarif = json.loads(p_oa_sarif.stdout.decode("utf-8"))
    assert sarif["version"] == "2.1.0", sarif
    assert sarif["$schema"] == "https://json.schemastore.org/sarif-2.1.0.json", sarif
    driver = sarif["runs"][0]["tool"]["driver"]
    assert driver["name"] == "CueSmith", driver
    assert len(driver["rules"]) > 0, driver
    results = sarif["runs"][0]["results"]
    assert len(results) > 0, sarif
    assert any(r.get("level") == "error" for r in results), results

    p_oa_md = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "markdown",
            "--fail-on-breaking",
            str(oa_v1),
            str(oa_v2),
        ],
        cwd=diff_dir,
    )
    assert p_oa_md.returncode == 1, (
        f"expected markdown --fail-on-breaking exit 1, got {p_oa_md.returncode}: {p_oa_md.stderr}"
    )
    assert_lf_only(p_oa_md.stdout, "diff-schema openapi markdown")
    oa_md = p_oa_md.stdout.decode("utf-8")
    assert "## CueSmith Schema Compatibility Report" in oa_md, oa_md
    assert "BREAKING" in oa_md, oa_md
    assert "| Severity | Rule | Path | Old | New | Details |" in oa_md, oa_md
    for sym in ("Order", "LineItem", "Money"):
        assert sym in oa_md, f"missing {sym!r} in markdown diff:\n{oa_md}"

    # 2. examples/schema-compat-gate/schema-v1.cue vs schema-v2.cue with --fail-on-breaking
    #    and -o report.sarif writes valid SARIF atomically while still returning exit 1
    cue_gate_v1 = gate_dir / "schema-v1.cue"
    cue_gate_v2 = gate_dir / "schema-v2.cue"
    report_sarif = diff_dir / "report.sarif"
    p_cue_sarif = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "sarif",
            "--fail-on-breaking",
            "-o",
            str(report_sarif),
            str(cue_gate_v1),
            str(cue_gate_v2),
        ],
        cwd=diff_dir,
    )
    assert p_cue_sarif.returncode == 1, (
        f"expected cue -o report.sarif --fail-on-breaking exit 1, got {p_cue_sarif.returncode}: {p_cue_sarif.stderr}"
    )
    assert p_cue_sarif.stdout == b"", p_cue_sarif.stdout
    assert report_sarif.is_file(), "diff-schema -o report.sarif did not create output file"
    _assert_no_cuesmith_temp_files(diff_dir, "diff-schema -o report.sarif")
    sarif_bytes = report_sarif.read_bytes()
    assert_lf_only(sarif_bytes, "diff-schema -o report.sarif")
    cue_sarif = json.loads(sarif_bytes.decode("utf-8"))
    assert cue_sarif["version"] == "2.1.0", cue_sarif
    assert cue_sarif["$schema"] == "https://json.schemastore.org/sarif-2.1.0.json", cue_sarif
    assert cue_sarif["runs"][0]["tool"]["driver"]["name"] == "CueSmith", cue_sarif
    assert len(cue_sarif["runs"][0]["tool"]["driver"]["rules"]) > 0, cue_sarif
    assert any(
        r.get("level") == "error" for r in cue_sarif["runs"][0]["results"]
    ), cue_sarif

    # 3. testdata/compat/ JSON Schema compatible vs breaking
    compat_dir = root / "testdata" / "compat"
    js_v1 = compat_dir / "jsonschema_v1.json"
    js_v2_compat = compat_dir / "jsonschema_v2_compat.json"
    js_v2_breaking = compat_dir / "jsonschema_v2_breaking.json"

    p_js_ok = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "json",
            "--fail-on-breaking",
            str(js_v1),
            str(js_v2_compat),
        ],
        cwd=diff_dir,
    )
    assert p_js_ok.returncode == 0, p_js_ok.stderr
    assert_lf_only(p_js_ok.stdout, "diff-schema jsonschema compat")
    js_ok_payload = json.loads(p_js_ok.stdout.decode("utf-8"))
    assert js_ok_payload["compatible"] is True, js_ok_payload

    p_js_brk = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "json",
            "--fail-on-breaking",
            str(js_v1),
            str(js_v2_breaking),
        ],
        cwd=diff_dir,
    )
    assert p_js_brk.returncode == 1, (
        f"expected jsonschema breaking exit 1, got {p_js_brk.returncode}: {p_js_brk.stderr}"
    )
    js_brk_payload = json.loads(p_js_brk.stdout.decode("utf-8"))
    assert js_brk_payload["compatible"] is False, js_brk_payload

    # 4. testdata/compat/ OpenAPI JSON vs YAML
    td_oa_v1 = compat_dir / "openapi_v1.json"
    td_oa_v2_ok = compat_dir / "openapi_v2_compat.yaml"
    td_oa_v2_brk = compat_dir / "openapi_v2_breaking.json"

    p_td_oa_ok = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "json",
            "--fail-on-breaking",
            str(td_oa_v1),
            str(td_oa_v2_ok),
        ],
        cwd=diff_dir,
    )
    assert p_td_oa_ok.returncode == 0, p_td_oa_ok.stderr
    assert json.loads(p_td_oa_ok.stdout.decode("utf-8"))["compatible"] is True

    p_td_oa_brk = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "json",
            "--fail-on-breaking",
            str(td_oa_v1),
            str(td_oa_v2_brk),
        ],
        cwd=diff_dir,
    )
    assert p_td_oa_brk.returncode == 1, (
        f"expected openapi breaking exit 1, got {p_td_oa_brk.returncode}: {p_td_oa_brk.stderr}"
    )
    assert json.loads(p_td_oa_brk.stdout.decode("utf-8"))["compatible"] is False

    # 5. Mixed CUE vs JSON Schema
    cue_v1 = compat_dir / "cue_v1.cue"
    p_mix_ok = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "json",
            "--fail-on-breaking",
            str(cue_v1),
            str(js_v2_compat),
        ],
        cwd=diff_dir,
    )
    assert p_mix_ok.returncode == 0, p_mix_ok.stderr
    assert json.loads(p_mix_ok.stdout.decode("utf-8"))["compatible"] is True

    p_mix_brk = run_cli(
        binary,
        [
            "diff-schema",
            "--format",
            "json",
            "--fail-on-breaking",
            str(cue_v1),
            str(js_v2_breaking),
        ],
        cwd=diff_dir,
    )
    assert p_mix_brk.returncode == 1, (
        f"expected mixed CUE vs JSON Schema breaking exit 1, got {p_mix_brk.returncode}: {p_mix_brk.stderr}"
    )
    assert json.loads(p_mix_brk.stdout.decode("utf-8"))["compatible"] is False

    # 6. CUE directory package diff inside temp cue.mod (./v1 ./v2)
    mod_diff = diff_dir / "mod_diff"
    (mod_diff / "cue.mod").mkdir(parents=True)
    (mod_diff / "common").mkdir(parents=True)
    (mod_diff / "v1").mkdir(parents=True)
    (mod_diff / "v2").mkdir(parents=True)
    (mod_diff / "cue.mod" / "module.cue").write_bytes(
        b'module: "example.com/diffmod@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n'
    )
    (mod_diff / "common" / "types.cue").write_bytes(
        b"package common\n\n#Port: int & >=1 & <=65535\n"
    )
    (mod_diff / "v1" / "service.cue").write_bytes(
        b'package v1\n\nimport "example.com/diffmod/common"\n\n'
        b'#Service: close({\n\tport: common.#Port\n\tmode: "http" | "https"\n})\n'
    )
    v2_service = mod_diff / "v2" / "service.cue"
    v2_service.write_bytes(
        b'package v2\n\nimport "example.com/diffmod/common"\n\n'
        b'#Service: close({\n\tport: common.#Port\n\tmode: "http" | "https" | "grpc"\n\ttls?: bool\n})\n'
    )
    p_pkg_ok = run_cli(
        binary,
        ["diff-schema", "--fail-on-breaking", "./v1", "./v2"],
        cwd=mod_diff,
    )
    assert p_pkg_ok.returncode == 0, p_pkg_ok.stderr

    v2_service.write_bytes(
        b'package v2\n\nimport "example.com/diffmod/common"\n\n'
        b'#Service: close({\n\tport: common.#Port & >=1024\n\tmode: "https"\n\tregion: string\n})\n'
    )
    p_pkg_brk = run_cli(
        binary,
        ["diff-schema", "--fail-on-breaking", "./v1", "./v2"],
        cwd=mod_diff,
    )
    assert p_pkg_brk.returncode == 1, (
        f"expected package breaking diff exit 1, got {p_pkg_brk.returncode}: {p_pkg_brk.stderr}"
    )

    # 7. Usage / IO guardrails -> exit 2
    p_one_arg = run_cli(binary, ["diff-schema", str(cue_gate_v1)], cwd=diff_dir)
    assert p_one_arg.returncode == 2, (
        f"expected 1-arg diff-schema exit 2, got {p_one_arg.returncode}"
    )

    p_bad_fmt = run_cli(
        binary,
        ["diff-schema", "--format", "xml", str(cue_gate_v1), str(cue_gate_v2)],
        cwd=diff_dir,
    )
    assert p_bad_fmt.returncode == 2, (
        f"expected --format xml exit 2, got {p_bad_fmt.returncode}"
    )

    p_bad_indent = run_cli(
        binary,
        [
            "diff-schema",
            "--indent",
            "4",
            "--format",
            "text",
            str(cue_gate_v1),
            str(cue_gate_v2),
        ],
        cwd=diff_dir,
    )
    assert p_bad_indent.returncode == 2, (
        f"expected --indent 4 --format text exit 2, got {p_bad_indent.returncode}"
    )

    p_bad_indent_md = run_cli(
        binary,
        [
            "diff-schema",
            "--indent",
            "2",
            "--format",
            "markdown",
            str(cue_gate_v1),
            str(cue_gate_v2),
        ],
        cwd=diff_dir,
    )
    assert p_bad_indent_md.returncode == 2, (
        f"expected --indent 2 --format markdown exit 2, got {p_bad_indent_md.returncode}"
    )

    p_missing = run_cli(
        binary,
        ["diff-schema", str(diff_dir / "missing_v1.cue"), str(cue_gate_v2)],
        cwd=diff_dir,
    )
    assert p_missing.returncode == 2, (
        f"expected missing file exit 2, got {p_missing.returncode}"
    )


def test_graph_command(binary: Path, tmp: Path) -> None:
    graph_dir = tmp / "graph_cmds"
    graph_dir.mkdir()
    mod_dir = repo_root() / "examples" / "multi-pkg-mod"

    # 0. help graph -> exit 0
    p_help = run_cli(binary, ["help", "graph"], cwd=graph_dir)
    assert p_help.returncode == 0, p_help.stderr
    assert b"cuesmith graph" in p_help.stdout
    assert_lf_only(p_help.stdout, "help graph")

    # 1. Default mermaid on examples/multi-pkg-mod/app (without stdlib)
    p_mmd = run_cli(binary, ["graph", "./app"], cwd=mod_dir)
    assert p_mmd.returncode == 0, p_mmd.stderr
    assert_lf_only(p_mmd.stdout, "graph mermaid")
    mmd_out = p_mmd.stdout.decode("utf-8")
    assert mmd_out.startswith("graph TD\n"), mmd_out
    for expected in (
        "example.com/platform/app",
        "example.com/platform/defaults",
        "example.com/platform/schema",
        " --> ",
    ):
        assert expected in mmd_out, f"missing {expected!r} in mermaid:\n{mmd_out}"
    assert "strings" not in mmd_out, mmd_out

    # 2. Mermaid with --include-stdlib
    p_mmd_std = run_cli(
        binary, ["graph", "--include-stdlib", "./app"], cwd=mod_dir
    )
    assert p_mmd_std.returncode == 0, p_mmd_std.stderr
    assert_lf_only(p_mmd_std.stdout, "graph mermaid --include-stdlib")
    mmd_std_out = p_mmd_std.stdout.decode("utf-8")
    assert "strings" in mmd_std_out and "-.->" in mmd_std_out, mmd_std_out

    # 3. DOT with --include-stdlib
    p_dot = run_cli(
        binary,
        ["graph", "--format", "dot", "--include-stdlib", "./app"],
        cwd=mod_dir,
    )
    assert p_dot.returncode == 0, p_dot.stderr
    assert_lf_only(p_dot.stdout, "graph dot --include-stdlib")
    dot_out = p_dot.stdout.decode("utf-8")
    assert dot_out.startswith("digraph cuesmith_deps {\n"), dot_out
    assert '"example.com/platform/app"' in dot_out, dot_out
    assert '"strings"' in dot_out and "[style=dashed]" in dot_out, dot_out

    # 4. JSON with --include-stdlib (and -o atomic write check)
    out_json = graph_dir / "deps.json"
    p_json = run_cli(
        binary,
        [
            "graph",
            "--format",
            "json",
            "--include-stdlib",
            "--indent",
            "2",
            "-o",
            str(out_json),
            str(mod_dir / "app"),
        ],
        cwd=graph_dir,
    )
    assert p_json.returncode == 0, p_json.stderr
    assert p_json.stdout == b"", p_json.stdout
    assert out_json.is_file(), "graph -o deps.json did not create output file"
    _assert_no_cuesmith_temp_files(graph_dir, "graph -o deps.json")
    json_bytes = out_json.read_bytes()
    assert_lf_only(json_bytes, "graph -o deps.json")
    payload = json.loads(json_bytes.decode("utf-8"))
    assert payload["module"] == "example.com/platform@v0", payload
    assert payload["root"] == "example.com/platform/app", payload
    node_ids = {n["id"]: n for n in payload["nodes"]}
    assert "example.com/platform/app" in node_ids, node_ids
    assert "example.com/platform/defaults" in node_ids, node_ids
    assert "example.com/platform/schema" in node_ids, node_ids
    assert "strings" in node_ids and node_ids["strings"]["is_stdlib"] is True, node_ids
    edges = {(e["from"], e["to"], e["is_stdlib"]) for e in payload["edges"]}
    assert ("example.com/platform/app", "example.com/platform/defaults", False) in edges, edges
    assert ("example.com/platform/defaults", "example.com/platform/schema", False) in edges, edges
    assert ("example.com/platform/app", "strings", True) in edges, edges

    # 5. Usage / missing target guardrails -> exit 2
    p_bad_indent = run_cli(
        binary, ["graph", "--indent", "4", "./app"], cwd=mod_dir
    )
    assert p_bad_indent.returncode == 2, (
        f"expected graph --indent 4 on mermaid exit 2, got {p_bad_indent.returncode}"
    )

    p_missing = run_cli(binary, ["graph", "./missing_pkg"], cwd=mod_dir)
    assert p_missing.returncode == 2, (
        f"expected graph missing dir exit 2, got {p_missing.returncode}"
    )

    p_extra = run_cli(binary, ["graph", "./app", "./defaults"], cwd=mod_dir)
    assert p_extra.returncode == 2, (
        f"expected graph extra arg exit 2, got {p_extra.returncode}"
    )


def test_tags_and_direct_schema_vet(binary: Path, tmp: Path) -> None:
    tag_dir = tmp / "tags_and_vet"
    tag_dir.mkdir()

    # 1. Explicit @tag injection via -t / --inject across eval, def, export, vet
    cfg_cue = tag_dir / "cfg.cue"
    cfg_cue.write_bytes(
        b'env: *"dev" | string @tag(env,short=prod|staging)\n'
        b"port: int & >0 @tag(port,type=int)\n"
        b"tls: *false | bool @tag(tls,type=bool)\n"
    )
    pe = run_cli(
        binary,
        ["eval", "--out", "json", "-t", "prod", "-t", "port=8443", "--inject", "tls", str(cfg_cue)],
        cwd=tag_dir,
    )
    assert pe.returncode == 0, pe.stderr
    assert_lf_only(pe.stdout, "eval -t")
    payload = json.loads(pe.stdout.decode("utf-8"))
    assert payload == {"env": "prod", "port": 8443, "tls": True}, payload

    px = run_cli(
        binary,
        ["export", "-t", "staging", "-t", "port=9000", str(cfg_cue)],
        cwd=tag_dir,
    )
    assert px.returncode == 0, px.stderr
    assert json.loads(px.stdout.decode("utf-8")) == {
        "env": "staging",
        "port": 9000,
        "tls": False,
    }

    p_bad_tag = run_cli(binary, ["eval", "-t", "port=bad", str(cfg_cue)], cwd=tag_dir)
    assert p_bad_tag.returncode == 1, f"expected bad tag int exit 1, got {p_bad_tag.returncode}"

    # 2. Direct JSON Schema vet (auto detection and explicit --schema-format json-schema)
    pay_schema = tag_dir / "payment.schema.json"
    pay_schema.write_bytes(
        json.dumps(
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "type": "object",
                "propertyNames": {"pattern": "^[a-z_]+$"},
                "properties": {
                    "credit_card": {"type": ["string", "null"]},
                    "billing_address": {"type": "string"},
                },
                "if": {"properties": {"credit_card": {"type": "string"}}, "required": ["credit_card"]},
                "then": {"required": ["billing_address"]},
            }
        ).encode("utf-8")
    )
    pay_ok = tag_dir / "pay_ok.json"
    pay_ok.write_bytes(b'{"credit_card": null}\n')
    pay_bad = tag_dir / "pay_bad.json"
    pay_bad.write_bytes(b'{"credit_card": "4111-1111"}\n')
    pay_bad_key = tag_dir / "pay_bad_key.json"
    pay_bad_key.write_bytes(b'{"creditCard": null}\n')

    assert run_cli(binary, ["vet", str(pay_schema), str(pay_ok)], cwd=tag_dir).returncode == 0
    assert run_cli(binary, ["vet", str(pay_schema), str(pay_bad)], cwd=tag_dir).returncode == 1
    assert run_cli(binary, ["vet", str(pay_schema), str(pay_bad_key)], cwd=tag_dir).returncode == 1
    assert (
        run_cli(
            binary,
            ["vet", "--schema-format", "json-schema", str(pay_schema), str(pay_ok)],
            cwd=tag_dir,
        ).returncode
        == 0
    )

    # 3. Direct OpenAPI vet (auto single schema & explicit --schema-format openapi -d #Order)
    oa_yaml = tag_dir / "api.yaml"
    oa_yaml.write_bytes(
        b"openapi: '3.1.0'\n"
        b"components:\n"
        b"  schemas:\n"
        b"    Order:\n"
        b"      type: object\n"
        b"      required: [id, items]\n"
        b"      properties:\n"
        b"        id: { type: integer, minimum: 1 }\n"
        b"        items: { type: array, contains: { type: string }, minContains: 1 }\n"
        b"    Other:\n"
        b"      type: object\n"
    )
    ord_ok = tag_dir / "ord_ok.json"
    ord_ok.write_bytes(b'{"id": 10, "items": [1, "sku-1"]}\n')
    ord_bad = tag_dir / "ord_bad.json"
    ord_bad.write_bytes(b'{"id": 10, "items": [1, 2]}\n')
    assert (
        run_cli(
            binary,
            ["vet", "--schema-format", "openapi", "-d", "#Order", str(oa_yaml), str(ord_ok)],
            cwd=tag_dir,
        ).returncode
        == 0
    )
    assert (
        run_cli(
            binary,
            ["vet", "-d", "#Order", str(oa_yaml), str(ord_bad)],
            cwd=tag_dir,
        ).returncode
        == 1
    )
    assert (
        run_cli(binary, ["vet", str(oa_yaml), str(ord_ok)], cwd=tag_dir).returncode == 1
    )
    # Bypass / non-schema expressions via -d must fail closed on OpenAPI inputs
    for bad_sel in ["_", "#Order | _", "#Missing"]:
        bypass = run_cli(
            binary,
            ["vet", "--schema-format", "openapi", "-d", bad_sel, str(oa_yaml), str(ord_bad)],
            cwd=tag_dir,
        )
        assert bypass.returncode == 1, f"{bad_sel}: expected rc=1, got {bypass.returncode}"

    # OpenAPI schema names colliding under CUE sanitization (A-B vs A_B) and dotted names (Order.v2)
    oa_coll = tag_dir / "coll.yaml"
    oa_coll.write_bytes(
        b"openapi: '3.1.0'\n"
        b"components:\n"
        b"  schemas:\n"
        b"    A-B:\n"
        b"      type: string\n"
        b"    A_B:\n"
        b"      type: integer\n"
        b"    Order.v2:\n"
        b"      type: object\n"
        b"      required: [code]\n"
        b"      properties:\n"
        b"        code: { type: integer }\n"
    )
    str_ok = tag_dir / "str_ok.json"
    str_ok.write_bytes(b'"hello"\n')
    int_ok = tag_dir / "int_ok.json"
    int_ok.write_bytes(b'42\n')
    v2_ok = tag_dir / "v2_ok.json"
    v2_ok.write_bytes(b'{"code": 7}\n')
    assert run_cli(binary, ["vet", "--schema-format", "openapi", "-d", "#A-B", str(oa_coll), str(str_ok)], cwd=tag_dir).returncode == 0
    assert run_cli(binary, ["vet", "--schema-format", "openapi", "-d", "#A-B", str(oa_coll), str(int_ok)], cwd=tag_dir).returncode == 1
    assert run_cli(binary, ["vet", "--schema-format", "openapi", "-d", "#A_B", str(oa_coll), str(int_ok)], cwd=tag_dir).returncode == 0
    assert run_cli(binary, ["vet", "--schema-format", "openapi", "-d", "#A_B", str(oa_coll), str(str_ok)], cwd=tag_dir).returncode == 1
    assert run_cli(binary, ["vet", "--schema-format", "openapi", "-d", "#Order.v2", str(oa_coll), str(v2_ok)], cwd=tag_dir).returncode == 0

    # Recursive vet -d "#Schema" & --schema-format json-schema (ref.json G0 + multi-doc order)
    ref_sch = tag_dir / "ref_root.schema.json"
    ref_sch.write_bytes(
        b'{\n'
        b'  "$schema": "https://json-schema.org/draft/2020-12/schema",\n'
        b'  "properties": { "foo": { "$ref": "#" } },\n'
        b'  "additionalProperties": false\n'
        b'}\n'
    )
    ref_cue = tag_dir / "ref_root.cue"
    imp_cue = run_cli(binary, ["import-schema", "-d", "#Schema", str(ref_sch)], cwd=tag_dir)
    assert imp_cue.returncode == 0, imp_cue.stderr
    ref_cue.write_bytes(imp_cue.stdout)
    g0_good = tag_dir / "g0_good.json"
    g0_good.write_bytes(b'{"foo":{"foo":false}}\n')
    g0_bad = tag_dir / "g0_bad.json"
    g0_bad.write_bytes(b'{"foo":{"bar":false}}\n')
    assert run_cli(binary, ["vet", "-d", "#Schema", str(ref_cue), str(g0_good)], cwd=tag_dir).returncode == 0
    assert run_cli(binary, ["vet", "-d", "#Schema", str(ref_cue), str(g0_bad)], cwd=tag_dir).returncode == 1
    p_bg = run_cli(
        binary,
        ["vet", "--schema-format", "json-schema", "--json", str(ref_sch), str(g0_bad), str(g0_good)],
        cwd=tag_dir,
    )
    assert p_bg.returncode == 1
    bg_json = json.loads(p_bg.stdout.decode("utf-8"))
    assert not bg_json["ok"]
    assert all("g0_bad.json" in e["file"] for e in bg_json["errors"]), bg_json
    p_gb = run_cli(
        binary,
        ["vet", "--schema-format", "json-schema", "--json", str(ref_sch), str(g0_good), str(g0_bad)],
        cwd=tag_dir,
    )
    assert p_gb.returncode == 1
    gb_json = json.loads(p_gb.stdout.decode("utf-8"))
    assert not gb_json["ok"]
    assert all("g0_bad.json" in e["file"] for e in gb_json["errors"]), gb_json

    # 4. Direct JSON Schema vet for unevaluatedProperties / unevaluatedItems (JSON & YAML)
    uneval_props_sch = tag_dir / "uneval_props.schema.json"
    uneval_props_sch.write_bytes(
        json.dumps(
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "type": "object",
                "allOf": [{"properties": {"a": {"type": "integer"}}}],
                "properties": {"b": {"type": "string"}},
                "unevaluatedProperties": False,
            }
        ).encode("utf-8")
    )
    uneval_props_yaml = tag_dir / "uneval_props.yaml"
    uneval_props_yaml.write_bytes(
        b'$schema: "https://json-schema.org/draft/2020-12/schema"\n'
        b"type: object\n"
        b"allOf:\n"
        b"  - properties:\n"
        b"      a:\n"
        b"        type: integer\n"
        b"properties:\n"
        b"  b:\n"
        b"    type: string\n"
        b"unevaluatedProperties: false\n"
    )
    up_ok = tag_dir / "up_ok.json"
    up_ok.write_bytes(b'{"a": 1, "b": "hi"}\n')
    up_bad = tag_dir / "up_bad.json"
    up_bad.write_bytes(b'{"a": 1, "extra": true}\n')
    up_ok_yaml = tag_dir / "up_ok.yaml"
    up_ok_yaml.write_bytes(b"a: 2\nb: ok\n")
    up_bad_yaml = tag_dir / "up_bad.yaml"
    up_bad_yaml.write_bytes(b"a: 2\nextra: true\n")

    assert (
        run_cli(
            binary,
            ["vet", "--schema-format", "json-schema", str(uneval_props_sch), str(up_ok), str(up_ok_yaml)],
            cwd=tag_dir,
        ).returncode
        == 0
    )
    assert run_cli(binary, ["vet", str(uneval_props_sch), str(up_ok)], cwd=tag_dir).returncode == 0
    assert (
        run_cli(
            binary,
            ["vet", "--schema-format", "json-schema", str(uneval_props_yaml), str(up_ok_yaml)],
            cwd=tag_dir,
        ).returncode
        == 0
    )
    p_up_mix = run_cli(
        binary,
        [
            "vet",
            "--schema-format",
            "json-schema",
            "--json",
            str(uneval_props_sch),
            str(up_ok),
            str(up_bad),
            str(up_ok_yaml),
            str(up_bad_yaml),
        ],
        cwd=tag_dir,
    )
    assert p_up_mix.returncode == 1
    up_mix_json = json.loads(p_up_mix.stdout.decode("utf-8"))
    assert not up_mix_json["ok"]
    up_err_files = {Path(e["file"]).name for e in up_mix_json["errors"]}
    assert up_err_files == {"up_bad.json", "up_bad.yaml"}, up_mix_json

    uneval_items_sch = tag_dir / "uneval_items.schema.json"
    uneval_items_sch.write_bytes(
        json.dumps(
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "type": "array",
                "prefixItems": [{"type": "string"}],
                "contains": {"type": "integer", "minimum": 10},
                "unevaluatedItems": False,
            }
        ).encode("utf-8")
    )
    ui_ok = tag_dir / "ui_ok.json"
    ui_ok.write_bytes(b'["head", 15]\n')
    ui_bad = tag_dir / "ui_bad.json"
    ui_bad.write_bytes(b'["head", 15, "stray"]\n')
    assert (
        run_cli(
            binary,
            ["vet", "--schema-format", "json-schema", str(uneval_items_sch), str(ui_ok)],
            cwd=tag_dir,
        ).returncode
        == 0
    )
    p_ui_bad = run_cli(
        binary,
        ["vet", "--schema-format", "json-schema", "--json", str(uneval_items_sch), str(ui_ok), str(ui_bad)],
        cwd=tag_dir,
    )
    assert p_ui_bad.returncode == 1
    ui_bad_json = json.loads(p_ui_bad.stdout.decode("utf-8"))
    assert {Path(e["file"]).name for e in ui_bad_json["errors"]} == {"ui_bad.json"}, ui_bad_json

    # Draft-07 unevaluatedProperties must fail closed on schema file (not per data file)
    d07_uneval = tag_dir / "d07_uneval.schema.json"
    d07_uneval.write_bytes(
        json.dumps(
            {
                "$schema": "http://json-schema.org/draft-07/schema#",
                "type": "object",
                "unevaluatedProperties": False,
            }
        ).encode("utf-8")
    )
    p_d07 = run_cli(
        binary,
        ["vet", "--schema-format", "json-schema", "--json", str(d07_uneval), str(up_ok), str(up_bad)],
        cwd=tag_dir,
    )
    assert p_d07.returncode == 1
    d07_json = json.loads(p_d07.stdout.decode("utf-8"))
    assert {Path(e["file"]).name for e in d07_json["errors"]} == {"d07_uneval.schema.json"}, d07_json
    assert all(e["kind"] == "InvalidArg" for e in d07_json["errors"]), d07_json


def _verify_cross_doc_resmap_e2e(binary: Path, res_dir: Path, ok_data: Path) -> None:
    xref_sch = res_dir / "xref.schema.json"
    xref_sch.write_bytes(
        json.dumps(
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "type": "object",
                "required": ["id"],
                "properties": {"id": {"$ref": "http://example.com/schemas/a.json"}},
                "additionalProperties": False,
            }
        ).encode("utf-8")
    )
    bad_xref = res_dir / "bad_xref.json"
    bad_xref.write_bytes(b'{"id": "not-an-int"}\n')
    assert (
        run_cli(
            binary,
            ["vet", "--schema-format", "json-schema", "--schema-resource-map", "maps/manifest.json", str(xref_sch), str(ok_data)],
            cwd=res_dir,
        ).returncode
        == 0
    )
    assert (
        run_cli(
            binary,
            ["vet", "--schema-format", "json-schema", "--schema-resource-map", "maps/manifest.json", str(xref_sch), str(bad_xref)],
            cwd=res_dir,
        ).returncode
        == 1
    )
    p_imp_xref = run_cli(
        binary,
        ["import-schema", "--schema-resource-map", "maps/manifest.json", str(xref_sch)],
        cwd=res_dir,
    )
    assert p_imp_xref.returncode == 0, p_imp_xref.stderr
    imp_cue = res_dir / "xref_imported.cue"
    imp_cue.write_bytes(p_imp_xref.stdout)
    assert run_cli(binary, ["vet", "-d", "#Schema", str(imp_cue), str(ok_data)], cwd=res_dir).returncode == 0
    assert run_cli(binary, ["vet", "-d", "#Schema", str(imp_cue), str(bad_xref)], cwd=res_dir).returncode == 1

    # Cross-doc unguarded cycle -> CycleError (exit 1)
    cyc_a = res_dir / "cyc_a.json"
    cyc_b = res_dir / "cyc_b.json"
    cyc_a.write_bytes(json.dumps({"$schema": "https://json-schema.org/draft/2020-12/schema", "$ref": "http://example.com/cyc_b"}).encode("utf-8"))
    cyc_b.write_bytes(json.dumps({"$schema": "https://json-schema.org/draft/2020-12/schema", "$ref": "http://example.com/cyc_a"}).encode("utf-8"))
    p_cyc = run_cli(
        binary,
        [
            "vet",
            "--schema-format",
            "json-schema",
            "--json",
            "--schema-resource",
            f"http://example.com/cyc_a={cyc_a}",
            "--schema-resource",
            f"http://example.com/cyc_b={cyc_b}",
            str(cyc_a),
            str(ok_data),
        ],
        cwd=res_dir,
    )
    assert p_cyc.returncode == 1, p_cyc.stderr
    assert json.loads(p_cyc.stdout.decode("utf-8"))["errors"][0]["kind"] == "CycleError"
    assert (
        run_cli(
            binary,
            [
                "import-schema",
                "--schema-resource",
                f"http://example.com/cyc_a={cyc_a}",
                "--schema-resource",
                f"http://example.com/cyc_b={cyc_b}",
                str(cyc_a),
            ],
            cwd=res_dir,
        ).returncode
        == 1
    )


def test_schema_resource_maps(binary: Path, tmp: Path) -> None:
    res_dir = tmp / "schema_resmap"
    res_dir.mkdir()
    sub_dir = res_dir / "maps" / "nested"
    sub_dir.mkdir(parents=True)

    # 1. Help text exposes --schema-resource and --schema-resource-map
    for subcmd in ["vet", "import-schema"]:
        ph = run_cli(binary, ["help", subcmd], cwd=res_dir)
        assert ph.returncode == 0, ph.stderr
        assert b"--schema-resource" in ph.stdout, ph.stdout
        assert b"--schema-resource-map" in ph.stdout, ph.stdout

    # 2. Valid repeatable --schema-resource and --schema-resource-map with relative paths
    res_a = sub_dir / "a.json"
    res_a.write_bytes(b'{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"integer"}\n')
    res_b = res_dir / "b=val.json"
    res_b.write_bytes(b'{"$schema":"https://json-schema.org/draft/2020-12/schema","type":"string"}\n')
    manifest = res_dir / "maps" / "manifest.json"
    manifest.write_bytes(
        json.dumps(
            {
                "http://example.com/schemas/a.json#": "nested/a.json",
            }
        ).encode("utf-8")
    )
    main_sch = res_dir / "main.schema.json"
    main_sch.write_bytes(
        json.dumps(
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "type": "object",
                "required": ["id"],
                "properties": {"id": {"type": "integer"}},
            }
        ).encode("utf-8")
    )
    ok_data = res_dir / "ok.json"
    ok_data.write_bytes(b'{"id": 7}\n')
    bad_data = res_dir / "bad.json"
    bad_data.write_bytes(b'{"id": "bad"}\n')

    p_vet_ok = run_cli(
        binary,
        [
            "vet",
            "--schema-format",
            "json-schema",
            "--schema-resource",
            f"urn:example:b={res_b.name}",
            "--schema-resource-map",
            "maps/manifest.json",
            "--json",
            str(main_sch),
            str(ok_data),
        ],
        cwd=res_dir,
    )
    assert p_vet_ok.returncode == 0, p_vet_ok.stderr
    assert json.loads(p_vet_ok.stdout.decode("utf-8")) == {"ok": True, "errors": []}

    p_vet_bad = run_cli(
        binary,
        [
            "vet",
            "--schema-format",
            "json-schema",
            f"--schema-resource=urn:example:b={res_b.name}",
            "--schema-resource-map=maps/manifest.json",
            str(main_sch),
            str(bad_data),
        ],
        cwd=res_dir,
    )
    assert p_vet_bad.returncode == 1, p_vet_bad.stderr

    p_imp_ok = run_cli(
        binary,
        [
            "import-schema",
            "--schema-resource",
            f"urn:example:b={res_b.name}",
            "--schema-resource-map",
            "maps/manifest.json",
            str(main_sch),
        ],
        cwd=res_dir,
    )
    assert p_imp_ok.returncode == 0, p_imp_ok.stderr
    assert b"#Schema:" in p_imp_ok.stdout

    # 3. CLI flag validation errors -> exit 2
    bad_inline = [
        "missing-eq",
        "=b=val.json",
        "http://example.com/a=",
        "relative/path=b=val.json",
        "http://example.com/a#frag=b=val.json",
    ]
    for val in bad_inline:
        pv = run_cli(
            binary,
            ["vet", "--schema-resource", val, str(main_sch), str(ok_data)],
            cwd=res_dir,
        )
        assert pv.returncode == 2, f"vet {val}: got {pv.returncode}"
        assert len(pv.stderr) > 0
        pi = run_cli(
            binary,
            ["import-schema", "--schema-resource", val, str(main_sch)],
            cwd=res_dir,
        )
        assert pi.returncode == 2, f"import-schema {val}: got {pi.returncode}"
        assert len(pi.stderr) > 0

    # Duplicate URI across --schema-resource and --schema-resource-map -> exit 2
    p_dup = run_cli(
        binary,
        [
            "vet",
            "--schema-resource",
            f"http://example.com/schemas/a.json={res_b.name}",
            "--schema-resource-map",
            "maps/manifest.json",
            str(main_sch),
            str(ok_data),
        ],
        cwd=res_dir,
    )
    assert p_dup.returncode == 2, p_dup.stderr

    # Missing map file and missing mapped file -> exit 2 (with valid JSON under --json)
    p_miss_map = run_cli(
        binary,
        [
            "vet",
            "--json",
            "--schema-resource-map",
            "maps/no_such_map.json",
            str(main_sch),
            str(ok_data),
        ],
        cwd=res_dir,
    )
    assert p_miss_map.returncode == 2, p_miss_map.stderr
    miss_map_json = json.loads(p_miss_map.stdout.decode("utf-8"))
    assert not miss_map_json["ok"]
    assert miss_map_json["errors"][0]["kind"] == "IoError"

    bad_ref_map = res_dir / "maps" / "bad_ref_map.json"
    bad_ref_map.write_bytes(json.dumps({"http://example.com/miss": "nested/missing.json"}).encode("utf-8"))
    p_miss_entry = run_cli(
        binary,
        ["import-schema", "--schema-resource-map", "maps/bad_ref_map.json", str(main_sch)],
        cwd=res_dir,
    )
    assert p_miss_entry.returncode == 2, p_miss_entry.stderr

    # Invalid manifest JSON & duplicate keys -> exit 2
    for name, raw in [
        ("bad_json.json", b"{not valid json"),
        ("not_obj.json", b"[\"a.json\"]"),
        ("dup_key.json", b'{"http://example.com/a":"nested/a.json","http://example.com/a":"nested/a.json"}'),
        ("bad_uri.json", b'{"http://example.com/a#frag":"nested/a.json"}'),
        ("empty_val.json", b'{"http://example.com/a":""}'),
    ]:
        mf = res_dir / "maps" / name
        mf.write_bytes(raw)
        p_mf = run_cli(
            binary,
            ["vet", "--schema-resource-map", f"maps/{name}", str(main_sch), str(ok_data)],
            cwd=res_dir,
        )
        assert p_mf.returncode == 2, f"{name}: expected 2, got {p_mf.returncode}"

    # 4. Incompatibilities in vet -> exit 2
    cue_sch = res_dir / "s.cue"
    cue_sch.write_bytes(b"id: int\n")
    oa_sch = res_dir / "api.yaml"
    oa_sch.write_bytes(b"openapi: '3.1.0'\ncomponents:\n  schemas:\n    A:\n      type: integer\n")
    for incompat_args in [
        ["vet", "--schema-format", "cue", "--schema-resource", f"urn:example:b={res_b.name}", str(main_sch), str(ok_data)],
        ["vet", "--schema-format", "openapi", "--schema-resource", f"urn:example:b={res_b.name}", str(oa_sch), str(ok_data)],
        ["vet", "--schema-resource", f"urn:example:b={res_b.name}", str(cue_sch), str(ok_data)],
        ["vet", "--schema-resource", f"urn:example:b={res_b.name}", str(oa_sch), str(ok_data)],
    ]:
        p_inc = run_cli(binary, incompat_args, cwd=res_dir)
        assert p_inc.returncode == 2, f"{incompat_args}: got {p_inc.returncode}"

    # 5. Fail-closed security: unmapped remote / file:// URI must NOT fetch network or read local disk
    secret_file = res_dir / "secret.json"
    secret_file.write_bytes(b'{"type":"integer"}\n')
    for uri in ["http://localhost:1234/secret.json", secret_file.as_uri()]:
        unmapped_sch = res_dir / "unmapped_ref.schema.json"
        unmapped_sch.write_bytes(
            json.dumps(
                {
                    "$schema": "https://json-schema.org/draft/2020-12/schema",
                    "$ref": uri,
                }
            ).encode("utf-8")
        )
        p_sec_vet = run_cli(
            binary,
            ["vet", "--schema-format", "json-schema", "--json", str(unmapped_sch), str(ok_data)],
            cwd=res_dir,
        )
        assert p_sec_vet.returncode == 1, p_sec_vet.stderr
        sec_json = json.loads(p_sec_vet.stdout.decode("utf-8"))
        assert sec_json["errors"][0]["kind"] == "InvalidArg", sec_json

        p_sec_imp = run_cli(binary, ["import-schema", str(unmapped_sch)], cwd=res_dir)
        assert p_sec_imp.returncode == 1, p_sec_imp.stderr

    _verify_cross_doc_resmap_e2e(binary, res_dir, ok_data)


def test_regex_fail_closed(binary: Path, tmp: Path) -> None:
    regex_dir = tmp / "regex_fail_closed"
    regex_dir.mkdir()
    sentinel = b"#Sentinel: true\n"
    sentinel_json = b'{"sentinel":true}\n'

    invalid_patterns = [
        r"^\p{^L}+$",
        r"^\pL+$",
        r"^\p{Latin}+$",
        r"^\p{letter}+$",
        r"^\c1$",
        r"^\p{Emoji}+$",
        r"^[\p{^L}]$",
        r"^[\p{letter}]$",
        r"^[\c1]$",
    ]
    dialects = [
        "https://json-schema.org/draft/2020-12/schema",
        "http://json-schema.org/draft-07/schema#",
    ]

    sample_str = regex_dir / "sample_str.json"
    sample_str.write_bytes(b'"abc"\n')
    sample_obj = regex_dir / "sample_obj.json"
    sample_obj.write_bytes(b'{"abc": "ok"}\n')
    out_cue = regex_dir / "out.cue"

    for d_idx, dialect in enumerate(dialects):
        for p_idx, pat in enumerate(invalid_patterns):
            for kind, schema_obj, data_file in [
                (
                    "pattern",
                    {"$schema": dialect, "type": "string", "pattern": pat},
                    sample_str,
                ),
                (
                    "patternProperties",
                    {
                        "$schema": dialect,
                        "type": "object",
                        "patternProperties": {pat: {"type": "string"}},
                    },
                    sample_obj,
                ),
            ]:
                sch = regex_dir / f"bad_{d_idx}_{p_idx}_{kind}.schema.json"
                sch.write_bytes(json.dumps(schema_obj).encode("utf-8"))

                p_vet = run_cli(
                    binary,
                    ["vet", "--schema-format", "json-schema", "--json", str(sch), str(data_file)],
                    cwd=regex_dir,
                )
                assert p_vet.returncode == 1, (
                    f"{kind} {pat} ({dialect}): expected vet exit 1, got {p_vet.returncode}: {p_vet.stderr}"
                )
                assert p_vet.stderr == b"", p_vet.stderr
                payload = json.loads(p_vet.stdout.decode("utf-8"))
                assert payload["ok"] is False, payload
                assert payload["errors"][0]["kind"] == "InvalidArg", payload

                out_cue.write_bytes(sentinel)
                p_imp = run_cli(
                    binary,
                    ["import-schema", "-o", str(out_cue), str(sch)],
                    cwd=regex_dir,
                )
                assert p_imp.returncode == 1, (
                    f"{kind} {pat} ({dialect}): expected import-schema exit 1, got {p_imp.returncode}"
                )
                assert len(p_imp.stderr) > 0, p_imp.stderr
                assert out_cue.read_bytes() == sentinel, "import-schema clobbered -o target"
                _assert_no_cuesmith_temp_files(regex_dir, f"import-schema fail {kind}")

    # export-schema regression: non-ECMA RE2 escapes must still fail closed
    out_exp = regex_dir / "out.schema.json"
    for e_idx, bad_cue in enumerate(
        [
            b'#S: { a: =~"\\\\Aabc\\\\z" }\n',
            b'#S: { a: =~"\\\\p{^L}" }\n',
            b'#S: { a: =~"\\\\pL" }\n',
            b'#S: { a: =~"[[:alpha:]]" }\n',
            b'#S: { a: =~"^\\\\s$" }\n',
            b'#S: { a: =~"^.$" }\n',
            b'#S: { m: { [=~"^a.b$"]: int } }\n',
        ]
    ):
        cue_file = regex_dir / f"bad_exp_{e_idx}.cue"
        cue_file.write_bytes(bad_cue)
        out_exp.write_bytes(sentinel_json)
        p_exp = run_cli(
            binary,
            ["export-schema", "-d", "#S", "-o", str(out_exp), str(cue_file)],
            cwd=regex_dir,
        )
        assert p_exp.returncode == 1, (
            f"export-schema bad_exp_{e_idx}: expected exit 1, got {p_exp.returncode}"
        )
        assert len(p_exp.stderr) > 0, p_exp.stderr
        assert out_exp.read_bytes() == sentinel_json, "export-schema clobbered -o target"
        _assert_no_cuesmith_temp_files(regex_dir, f"export-schema fail {e_idx}")

    ok_exp_cue = regex_dir / "ok_exp.cue"
    ok_exp_cue.write_bytes(b'#S: { a: =~"^[a-z0-9]+$", m: { [=~"^x_"]: int } }\n')
    p_exp_ok = run_cli(
        binary,
        ["export-schema", "-d", "#S", str(ok_exp_cue)],
        cwd=regex_dir,
    )
    assert p_exp_ok.returncode == 0, p_exp_ok.stderr
    assert b'"pattern": "^[a-z0-9]+$"' in p_exp_ok.stdout, p_exp_ok.stdout


def wave5_ecmascript_regex_e2e_checks(cuesmith_exe: Path | str) -> None:
    exe = Path(cuesmith_exe)
    dialects = [
        ("d2020", "https://json-schema.org/draft/2020-12/schema"),
        ("d07", "http://json-schema.org/draft-07/schema#"),
    ]
    positive_specs = [
        (
            "letter",
            lambda d: {"$schema": d, "type": "string", "pattern": r"^\p{Letter}+$"},
            ["hello", "café", "αβ"],
            ["abc1", "", "hello!"],
        ),
        (
            "digit",
            lambda d: {"$schema": d, "type": "string", "pattern": r"^\p{digit}+$"},
            ["042", "9"],
            ["42a", ""],
        ),
        (
            "ctrl_upper",
            lambda d: {"$schema": d, "type": "string", "pattern": r"^\cC$"},
            ["\u0003"],
            ["C", "c", "\u0004"],
        ),
        (
            "ctrl_lower",
            lambda d: {"$schema": d, "type": "string", "pattern": r"^\cc$"},
            ["\u0003"],
            ["C", "c", "\u0004"],
        ),
        (
            "not_ascii",
            lambda d: {"$schema": d, "type": "string", "pattern": r"^\P{ASCII}+$"},
            ["éα中"],
            ["a", "aé", "0"],
        ),
        (
            "script_latin",
            lambda d: {"$schema": d, "type": "string", "pattern": r"^\p{Script=Latin}+$"},
            ["Hello", "café"],
            ["αβ", "123"],
        ),
        (
            "class_letter",
            lambda d: {"$schema": d, "type": "string", "pattern": r"^[-\p{Letter}]+$"},
            ["foo-bar", "café-noir", "-"],
            ["foo_bar", "a1"],
        ),
        (
            "pattern_props",
            lambda d: {
                "$schema": d,
                "type": "object",
                "patternProperties": {
                    r"^\p{Letter}+$": {"type": "integer"},
                    r"^\p{digit}+$": {"type": "string"},
                },
                "additionalProperties": False,
            },
            [{"alpha": 1, "café": 2, "42": "ok"}],
            [{"alpha": "bad"}, {"42": 99}, {"bad_key": 1}],
        ),
        (
            "pattern_props_mixed_open",
            lambda d: {
                "$schema": d,
                "type": "object",
                "patternProperties": {
                    r"^\p{Letter}+$": {"type": "integer"},
                },
            },
            [{"αβ": 1, "café": 2, "123": "hello"}, {"123": "hello"}],
            [{"αβ": "bad", "123": "hello"}, {"foo": "bad", "123": "hello"}],
        ),
    ]
    negative_patterns = [r"^\p{Latin}+$", r"^\p{letter}+$", r"^\c1$", r"^\p{^L}+$"]

    with tempfile.TemporaryDirectory(prefix="cuesmith_wave5_regex_") as td:
        wdir = Path(td)
        for d_tag, dialect in dialects:
            for name, make_schema, good_vals, bad_vals in positive_specs:
                sch_file = wdir / f"{d_tag}_{name}.schema.json"
                sch_file.write_bytes(
                    json.dumps(make_schema(dialect), ensure_ascii=False).encode("utf-8")
                )
                p_imp = run_cli(exe, ["import-schema", str(sch_file)], cwd=wdir)
                assert p_imp.returncode == 0, (
                    f"{d_tag}/{name} import-schema failed: {p_imp.stderr}"
                )
                assert b"#Schema:" in p_imp.stdout, p_imp.stdout
                cue_file = wdir / f"{d_tag}_{name}.cue"
                cue_file.write_bytes(p_imp.stdout)

                for g_idx, g_val in enumerate(good_vals):
                    gf = wdir / f"{d_tag}_{name}_good_{g_idx}.json"
                    gf.write_bytes(json.dumps(g_val, ensure_ascii=False).encode("utf-8"))
                    p_dv = run_cli(
                        exe,
                        ["vet", "--schema-format", "json-schema", str(sch_file), str(gf)],
                        cwd=wdir,
                    )
                    assert p_dv.returncode == 0, (
                        f"{d_tag}/{name} direct vet rejected valid {g_val!r}: {p_dv.stderr}"
                    )
                    p_iv = run_cli(
                        exe,
                        ["vet", "-d", "#Schema", str(cue_file), str(gf)],
                        cwd=wdir,
                    )
                    assert p_iv.returncode == 0, (
                        f"{d_tag}/{name} imported vet rejected valid {g_val!r}: {p_iv.stderr}"
                    )

                for b_idx, b_val in enumerate(bad_vals):
                    bf = wdir / f"{d_tag}_{name}_bad_{b_idx}.json"
                    bf.write_bytes(json.dumps(b_val, ensure_ascii=False).encode("utf-8"))
                    p_dv = run_cli(
                        exe,
                        ["vet", "--schema-format", "json-schema", "--json", str(sch_file), str(bf)],
                        cwd=wdir,
                    )
                    assert p_dv.returncode == 1, (
                        f"{d_tag}/{name} direct vet accepted invalid {b_val!r}"
                    )
                    assert json.loads(p_dv.stdout.decode("utf-8"))["ok"] is False
                    p_iv = run_cli(
                        exe,
                        ["vet", "-d", "#Schema", "--json", str(cue_file), str(bf)],
                        cwd=wdir,
                    )
                    assert p_iv.returncode == 1, (
                        f"{d_tag}/{name} imported vet accepted invalid {b_val!r}"
                    )
                    assert json.loads(p_iv.stdout.decode("utf-8"))["ok"] is False

            sample_str = wdir / f"{d_tag}_neg_str.json"
            sample_str.write_bytes(b'"abc"\n')
            sample_obj = wdir / f"{d_tag}_neg_obj.json"
            sample_obj.write_bytes(b'{"abc":"ok"}\n')
            for n_idx, npat in enumerate(negative_patterns):
                for kind, obj, df in [
                    ("pattern", {"$schema": dialect, "type": "string", "pattern": npat}, sample_str),
                    (
                        "patternProperties",
                        {"$schema": dialect, "type": "object", "patternProperties": {npat: {"type": "string"}}},
                        sample_obj,
                    ),
                ]:
                    nsch = wdir / f"{d_tag}_neg_{n_idx}_{kind}.schema.json"
                    nsch.write_bytes(json.dumps(obj).encode("utf-8"))
                    p_nv = run_cli(
                        exe,
                        ["vet", "--schema-format", "json-schema", "--json", str(nsch), str(df)],
                        cwd=wdir,
                    )
                    assert p_nv.returncode == 1, f"{d_tag} {kind} {npat} unexpectedly passed vet"
                    assert json.loads(p_nv.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"
                    p_ni = run_cli(exe, ["import-schema", str(nsch)], cwd=wdir)
                    assert p_ni.returncode == 1, f"{d_tag} {kind} {npat} unexpectedly passed import-schema"
                    assert len(p_ni.stderr) > 0
    print("PASS wave5_ecmascript_regex_e2e_checks")


def test_content_assertion_guardrails(binary: Path, tmp: Path) -> None:
    wdir = tmp / "content_assertion_guardrails"
    wdir.mkdir(parents=True, exist_ok=True)
    p_help = run_cli(binary, ["help", "vet"], cwd=wdir)
    assert p_help.returncode == 0, p_help.stderr
    assert b"--content-assertion" in p_help.stdout, p_help.stdout

    schema_cue = wdir / "schema.cue"
    schema_cue.write_text("x: string\n", encoding="utf-8")
    data_cue = wdir / "data.cue"
    data_cue.write_text('x: "ok"\n', encoding="utf-8")
    schema_json = wdir / "schema.json"
    schema_json.write_text('{"type":"string"}\n', encoding="utf-8")
    data_json = wdir / "data.json"
    data_json.write_text('"ok"\n', encoding="utf-8")
    oa_yaml = wdir / "oa.yaml"
    oa_yaml.write_text(
        "openapi: '3.1.0'\ncomponents:\n  schemas:\n    A:\n      type: string\n",
        encoding="utf-8",
    )

    pkg_dir = wdir / "pkg_mod"
    (pkg_dir / "cue.mod").mkdir(parents=True, exist_ok=True)
    (pkg_dir / "cue.mod" / "module.cue").write_text(
        'module: "example.com/app@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n',
        encoding="utf-8",
    )
    (pkg_dir / "app").mkdir(parents=True, exist_ok=True)
    (pkg_dir / "app" / "main.cue").write_text("package app\nx: 1\n", encoding="utf-8")

    exit2_cases = [
        ["vet", "--content-assertion=foo", str(schema_json), str(data_json)],
        ["vet", "--content-assertion"],
        ["vet", "--content-assertion", str(schema_json)],
        ["vet", "--content-assertion", str(schema_cue), str(data_cue)],
        ["vet", "--content-assertion", str(schema_cue), str(data_json)],
        ["vet", "--content-assertion", str(schema_json), str(data_cue)],
        ["vet", "--schema-format", "cue", "--content-assertion"],
        [
            "vet",
            "--schema-format",
            "cue",
            "--content-assertion",
            str(schema_json),
            str(data_json),
        ],
        ["vet", "--schema-format", "openapi", "--content-assertion"],
        [
            "vet",
            "--schema-format",
            "openapi",
            "--content-assertion",
            str(oa_yaml),
            str(data_json),
        ],
        ["vet", "--content-assertion", str(oa_yaml), str(data_json)],
        ["vet", "--content-assertion", str(pkg_dir / "app"), str(data_json)],
        ["import-schema", "--content-assertion", str(schema_json)],
    ]
    for args in exit2_cases:
        p = run_cli(binary, args, cwd=wdir)
        assert p.returncode == 2, (
            f"expected exit 2 for {args}, got {p.returncode}\nstdout={p.stdout}\nstderr={p.stderr}"
        )
        assert len(p.stderr) > 0, f"expected stderr for {args}"

    # import-schema fails closed (exit 1) on contentEncoding / contentMediaType / contentSchema
    for idx, sch_obj in enumerate(
        [
            {"contentEncoding": "base64"},
            {"contentMediaType": "application/json"},
            {"contentSchema": {"type": "object"}},
            {
                "$schema": "http://json-schema.org/draft-07/schema#",
                "contentEncoding": "base64",
            },
            {
                "$schema": "http://json-schema.org/draft-07/schema#",
                "contentMediaType": "application/json",
            },
        ]
    ):
        sf = wdir / f"content_imp_{idx}.schema.json"
        sf.write_text(json.dumps(sch_obj), encoding="utf-8")
        p_imp = run_cli(binary, ["import-schema", str(sf)], cwd=wdir)
        assert p_imp.returncode == 1, (
            f"expected exit 1 for import-schema {sch_obj}, got {p_imp.returncode}\n{p_imp.stderr}"
        )
        assert len(p_imp.stderr) > 0


def wave6_content_keywords_e2e_checks(cuesmith_exe: Path | str) -> None:
    exe = Path(cuesmith_exe)
    d20_dialect = "https://json-schema.org/draft/2020-12/schema"
    d07_dialect = "http://json-schema.org/draft-07/schema#"

    with tempfile.TemporaryDirectory(prefix="cuesmith_wave6_content_") as td:
        wdir = Path(td)

        def write_json(name: str, val: object) -> Path:
            p = wdir / name
            p.write_bytes(json.dumps(val, ensure_ascii=False).encode("utf-8"))
            return p

        # 1. Draft 2020-12 default mode (annotation-only): invalid base64, invalid JSON, schema mismatch, non-strings all PASS
        d20_sch = write_json(
            "d20_content.schema.json",
            {
                "$schema": d20_dialect,
                "contentEncoding": "base64",
                "contentMediaType": "application/json",
                "contentSchema": {
                    "type": "object",
                    "required": ["id"],
                    "properties": {"id": {"type": "integer"}},
                },
            },
        )
        valid_b64_json = base64.b64encode(b'{"id": 42}').decode("ascii")
        mismatch_b64_json = base64.b64encode(b'{"id": "oops"}').decode("ascii")
        invalid_json_b64 = base64.b64encode(b"{not-json").decode("ascii")
        invalid_utf8_b64 = base64.b64encode(b"\xff\xfe").decode("ascii")

        for tag, payload in [
            ("valid", valid_b64_json),
            ("bad_b64", "not-base64!"),
            ("bad_json", invalid_json_b64),
            ("bad_schema", mismatch_b64_json),
            ("non_str_int", 123),
            ("non_str_obj", {"raw": True}),
        ]:
            df = write_json(f"d20_{tag}.json", payload)
            p_def = run_cli(exe, ["vet", str(d20_sch), str(df)], cwd=wdir)
            assert p_def.returncode == 0, (
                f"default mode rejected {tag}: {p_def.stderr}"
            )

        # 2. Draft 2020-12 --content-assertion: pass valid & non-strings, reject invalid base64/JSON/contentSchema/UTF-8
        for tag, payload in [
            ("ok", valid_b64_json),
            ("int_ignored", 123),
            ("obj_ignored", {"raw": True}),
        ]:
            df = write_json(f"d20_assert_{tag}.json", payload)
            p_ok = run_cli(
                exe,
                ["vet", "--content-assertion", str(d20_sch), str(df)],
                cwd=wdir,
            )
            assert p_ok.returncode == 0, (
                f"--content-assertion rejected {tag}: {p_ok.stderr}"
            )

        for tag, payload in [
            ("bad_b64", "not-base64!"),
            ("bad_pad_bits", "AR=="),
            ("bad_utf8", invalid_utf8_b64),
            ("bad_json", invalid_json_b64),
            ("bad_schema", mismatch_b64_json),
        ]:
            df = write_json(f"d20_fail_{tag}.json", payload)
            p_fail = run_cli(
                exe,
                ["vet", "--content-assertion", "--json", str(d20_sch), str(df)],
                cwd=wdir,
            )
            assert p_fail.returncode == 1, (
                f"--content-assertion accepted {tag}: rc={p_fail.returncode}"
            )
            out = json.loads(p_fail.stdout.decode("utf-8"))
            assert out["ok"] is False and len(out["errors"]) > 0, out

        # 2b. base64url, 7bit, and +json media type with charset=utf-8
        b64url_sch = write_json(
            "b64url.schema.json",
            {
                "$schema": d20_dialect,
                "contentEncoding": "base64url",
                "contentMediaType": "application/problem+json; charset=utf-8",
                "contentSchema": {"type": "object", "required": ["title"]},
            },
        )
        b64url_ok = write_json(
            "b64url_ok.json",
            base64.urlsafe_b64encode(b'{"title":"ok>>?"}').decode("ascii").rstrip("="),
        )
        p_url_ok = run_cli(
            exe, ["vet", "--content-assertion", str(b64url_sch), str(b64url_ok)], cwd=wdir
        )
        assert p_url_ok.returncode == 0, p_url_ok.stderr

        sevenbit_sch = write_json(
            "sevenbit.schema.json",
            {"$schema": d20_dialect, "contentEncoding": "7bit"},
        )
        sevenbit_ok = write_json("sevenbit_ok.json", "plain-ascii-123")
        sevenbit_bad = write_json("sevenbit_bad.json", "caf\u00e9")
        assert (
            run_cli(
                exe, ["vet", "--content-assertion", str(sevenbit_sch), str(sevenbit_ok)], cwd=wdir
            ).returncode
            == 0
        )
        assert (
            run_cli(
                exe, ["vet", "--content-assertion", str(sevenbit_sch), str(sevenbit_bad)], cwd=wdir
            ).returncode
            == 1
        )

        # 2c. Unsupported media type / encoding fails with InvalidArg under --content-assertion
        bad_mt_sch = write_json(
            "bad_mt.schema.json",
            {"$schema": d20_dialect, "contentMediaType": "text/plain"},
        )
        str_df = write_json("plain.json", "hello")
        p_bad_mt = run_cli(
            exe,
            ["vet", "--content-assertion", "--json", str(bad_mt_sch), str(str_df)],
            cwd=wdir,
        )
        assert p_bad_mt.returncode == 1, p_bad_mt.stdout
        assert json.loads(p_bad_mt.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"

        # 3. Draft-07 default fail-closed vs --content-assertion pass/fail
        d07_sch = write_json(
            "d07_content.schema.json",
            {
                "$schema": d07_dialect,
                "contentEncoding": "base64",
                "contentMediaType": "application/json",
            },
        )
        d07_ok = write_json("d07_ok.json", base64.b64encode(b'{"a":"b"}').decode("ascii"))
        d07_bad = write_json("d07_bad.json", "not-base64!")
        p_d07_def = run_cli(exe, ["vet", "--json", str(d07_sch), str(d07_ok)], cwd=wdir)
        assert p_d07_def.returncode == 1, p_d07_def.stdout
        assert json.loads(p_d07_def.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"

        p_d07_ok = run_cli(
            exe, ["vet", "--content-assertion", str(d07_sch), str(d07_ok)], cwd=wdir
        )
        assert p_d07_ok.returncode == 0, p_d07_ok.stderr
        p_d07_fail = run_cli(
            exe, ["vet", "--content-assertion", "--json", str(d07_sch), str(d07_bad)], cwd=wdir
        )
        assert p_d07_fail.returncode == 1, p_d07_fail.stdout
        assert json.loads(p_d07_fail.stdout.decode("utf-8"))["errors"][0]["kind"] == "ValueConflict"

        d07_cs_sch = write_json(
            "d07_cs.schema.json",
            {"$schema": d07_dialect, "contentSchema": {"type": "object"}},
        )
        p_d07_cs = run_cli(
            exe, ["vet", "--content-assertion", "--json", str(d07_cs_sch), str(str_df)], cwd=wdir
        )
        assert p_d07_cs.returncode == 1
        assert json.loads(p_d07_cs.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"

        # 4. import-schema non-lossless InvalidArg rejection
        for idx, sch_obj in enumerate(
            [
                {"$schema": d20_dialect, "contentEncoding": "base64"},
                {"$schema": d20_dialect, "contentMediaType": "application/json"},
                {"$schema": d20_dialect, "contentSchema": {"type": "object"}},
                {"$schema": d07_dialect, "contentEncoding": "base64"},
            ]
        ):
            sf = write_json(f"imp_reject_{idx}.schema.json", sch_obj)
            p_imp = run_cli(exe, ["import-schema", str(sf)], cwd=wdir)
            assert p_imp.returncode == 1, f"expected exit 1 for {sch_obj}"
            err_txt = p_imp.stderr.decode("utf-8", errors="replace")
            assert "lossless static CUE AST" in err_txt, err_txt

        # 5. Exit-2 flag misuse
        test_content_assertion_guardrails(exe, wdir)
    print("PASS wave6_content_keywords_e2e_checks")


def test_custom_schema_vocab_fail_closed(binary: Path, tmp: Path) -> None:
    wdir = tmp / "wave7_fail_closed"
    wdir.mkdir(parents=True, exist_ok=True)
    ok_data = wdir / "ok.json"
    ok_data.write_text('{"id": 1}\n', encoding="utf-8")

    # (a) Unmapped custom $schema without --schema-resource / --schema-resource-map -> exit 1 (InvalidArg)
    unmapped_sch = wdir / "unmapped_custom.schema.json"
    unmapped_sch.write_text(
        json.dumps(
            {
                "$schema": "https://example.com/meta/custom-2020-12.json",
                "type": "object",
                "properties": {"id": {"type": "integer", "minimum": 10}},
            }
        ),
        encoding="utf-8",
    )
    p_uv = run_cli(
        binary, ["vet", "--json", str(unmapped_sch), str(ok_data)], cwd=wdir
    )
    assert p_uv.returncode == 1, f"expected exit 1 for unmapped custom $schema vet, got {p_uv.returncode}: {p_uv.stderr}"
    assert json.loads(p_uv.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"

    p_ui = run_cli(binary, ["import-schema", str(unmapped_sch)], cwd=wdir)
    assert p_ui.returncode == 1, f"expected exit 1 for unmapped custom $schema import-schema, got {p_ui.returncode}"
    assert len(p_ui.stderr) > 0

    # (b) Unmapped file:/// custom $schema (even when file exists on disk) -> exit 1 (InvalidArg)
    local_meta = wdir / "local_meta.json"
    local_meta.write_text(
        json.dumps(
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "$vocabulary": {
                    "https://json-schema.org/draft/2020-12/vocab/core": True,
                    "https://json-schema.org/draft/2020-12/vocab/applicator": True,
                },
            }
        ),
        encoding="utf-8",
    )
    file_sch = wdir / "file_custom.schema.json"
    file_sch.write_text(
        json.dumps(
            {
                "$schema": local_meta.as_uri(),
                "type": "object",
            }
        ),
        encoding="utf-8",
    )
    p_fv = run_cli(binary, ["vet", "--json", str(file_sch), str(ok_data)], cwd=wdir)
    assert p_fv.returncode == 1, f"expected exit 1 for unmapped file:// $schema vet, got {p_fv.returncode}: {p_fv.stderr}"
    assert json.loads(p_fv.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"

    p_fi = run_cli(binary, ["import-schema", str(file_sch)], cwd=wdir)
    assert p_fi.returncode == 1, f"expected exit 1 for unmapped file:// $schema import-schema, got {p_fi.returncode}"
    assert len(p_fi.stderr) > 0

    # (c) Custom meta-schema declaring an unrecognized required vocabulary (`true`) via --schema-resource -> exit 1
    unrec_uri = "http://example.com/meta/unrec-required.json"
    unrec_meta = wdir / "unrec_meta.json"
    unrec_meta.write_text(
        json.dumps(
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "$id": unrec_uri,
                "$vocabulary": {
                    "https://json-schema.org/draft/2020-12/vocab/core": True,
                    "https://example.com/vocab/unknown-required": True,
                },
            }
        ),
        encoding="utf-8",
    )
    unrec_sch = wdir / "unrec.schema.json"
    unrec_sch.write_text(json.dumps({"$schema": unrec_uri, "type": "object"}), encoding="utf-8")
    p_rv = run_cli(
        binary,
        ["vet", "--json", "--schema-resource", f"{unrec_uri}={unrec_meta}", str(unrec_sch), str(ok_data)],
        cwd=wdir,
    )
    assert p_rv.returncode == 1, p_rv.stderr
    assert json.loads(p_rv.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"
    p_ri = run_cli(
        binary,
        ["import-schema", "--schema-resource", f"{unrec_uri}={unrec_meta}", str(unrec_sch)],
        cwd=wdir,
    )
    assert p_ri.returncode == 1, p_ri.stderr
    assert len(p_ri.stderr) > 0

    # (d) Custom meta-schema declaring vocab/format-assertion (`true` and `false`):
    #     vet executes format-assertion (0 valid, 1 ValueConflict invalid); lossless import-schema stays exit 1
    bad_email_data = wdir / "bad_email.json"
    bad_email_data.write_text('"not-an-email"\n', encoding="utf-8")
    for flag_val in (True, False):
        tag = "true" if flag_val else "false"
        fmt_uri = f"http://example.com/meta/fmt-assert-{tag}.json"
        fmt_meta = wdir / f"fmt_meta_{tag}.json"
        fmt_meta.write_text(
            json.dumps(
                {
                    "$schema": "https://json-schema.org/draft/2020-12/schema",
                    "$id": fmt_uri,
                    "$vocabulary": {
                        "https://json-schema.org/draft/2020-12/vocab/core": True,
                        "https://json-schema.org/draft/2020-12/vocab/format-assertion": flag_val,
                    },
                }
            ),
            encoding="utf-8",
        )
        fmt_sch = wdir / f"fmt_{tag}.schema.json"
        fmt_sch.write_text(json.dumps({"$schema": fmt_uri, "format": "email"}), encoding="utf-8")
        p_fmv_ok = run_cli(
            binary,
            ["vet", "--json", "--schema-resource", f"{fmt_uri}={fmt_meta}", str(fmt_sch), str(ok_data)],
            cwd=wdir,
        )
        assert p_fmv_ok.returncode == 0, p_fmv_ok.stderr
        p_fmv_bad = run_cli(
            binary,
            ["vet", "--json", "--schema-resource", f"{fmt_uri}={fmt_meta}", str(fmt_sch), str(bad_email_data)],
            cwd=wdir,
        )
        assert p_fmv_bad.returncode == 1, p_fmv_bad.stderr
        assert json.loads(p_fmv_bad.stdout.decode("utf-8"))["errors"][0]["kind"] == "ValueConflict"
        p_fmi = run_cli(
            binary,
            ["import-schema", "--schema-resource", f"{fmt_uri}={fmt_meta}", str(fmt_sch)],
            cwd=wdir,
        )
        assert p_fmi.returncode == 1, p_fmi.stderr
        assert len(p_fmi.stderr) > 0


def wave7_custom_schema_vocab_e2e_checks(cuesmith_exe: Path | str) -> None:
    exe = Path(cuesmith_exe)
    with tempfile.TemporaryDirectory(prefix="cuesmith_wave7_vocab_") as td:
        wdir = Path(td)

        def write_json(name: str, val: object) -> Path:
            p = wdir / name
            p.write_bytes(json.dumps(val, ensure_ascii=False).encode("utf-8"))
            return p

        # Third-Party Test Fixtures Notice (SPDX-License-Identifier: MIT):
        # `no_val_meta`, `no_val_schema`, and `opt_meta` below are adapted from
        # `JSON-Schema-Test-Suite@55719286` (`remotes/draft2020-12/metaschema-no-validation.json`,
        # `remotes/draft2020-12/metaschema-optional-vocabulary.json`, and
        # `tests/draft2020-12/vocabulary.json`; Copyright (c) 2012 Julian Berman,
        # MIT; see `NOTICE` and `LICENSES/JSON-Schema-Test-Suite-MIT.txt`).
        # Distributed in Git source only (`scripts/` is excluded from Mooncakes `.zip`).
        # 1. metaschema-no-validation style: applicator=true, core=true (validation omitted per Core §8.1.2)
        no_val_uri = "http://localhost:1234/draft2020-12/metaschema-no-validation.json"
        no_val_meta = write_json(
            "metaschema-no-validation.json",
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "$id": no_val_uri,
                "$vocabulary": {
                    "https://json-schema.org/draft/2020-12/vocab/core": True,
                    "https://json-schema.org/draft/2020-12/vocab/applicator": True,
                },
            },
        )
        no_val_schema = write_json(
            "no_val.schema.json",
            {
                "$schema": no_val_uri,
                "properties": {
                    "badProperty": False,
                    "numberProperty": {"minimum": 10},
                },
            },
        )
        ok_num_5 = write_json("ok_num_5.json", {"numberProperty": 5})
        bad_prop = write_json("bad_prop.json", {"badProperty": "nope"})

        p_nv_ok = run_cli(
            exe,
            ["vet", "--schema-resource", f"{no_val_uri}={no_val_meta}", str(no_val_schema), str(ok_num_5)],
            cwd=wdir,
        )
        assert p_nv_ok.returncode == 0, p_nv_ok.stderr
        p_nv_bad = run_cli(
            exe,
            ["vet", "--schema-resource", f"{no_val_uri}={no_val_meta}", str(no_val_schema), str(bad_prop)],
            cwd=wdir,
        )
        assert p_nv_bad.returncode == 1, p_nv_bad.stderr

        imp_no_val_cue = wdir / "no_val.cue"
        p_nv_imp = run_cli(
            exe,
            [
                "import-schema",
                "--schema-resource",
                f"{no_val_uri}={no_val_meta}",
                "-o",
                str(imp_no_val_cue),
                str(no_val_schema),
            ],
            cwd=wdir,
        )
        assert p_nv_imp.returncode == 0, p_nv_imp.stderr
        cue_text = imp_no_val_cue.read_text(encoding="utf-8")
        assert ">=10" not in cue_text, cue_text
        assert run_cli(exe, ["vet", "-d", "#Schema", str(imp_no_val_cue), str(ok_num_5)], cwd=wdir).returncode == 0
        assert run_cli(exe, ["vet", "-d", "#Schema", str(imp_no_val_cue), str(bad_prop)], cwd=wdir).returncode == 1

        # 2. metaschema-optional-vocabulary style via --schema-resource-map
        opt_uri = "http://localhost:1234/draft2020-12/metaschema-optional-vocabulary.json"
        opt_meta = write_json(
            "metaschema-optional-vocabulary.json",
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "$id": opt_uri,
                "$vocabulary": {
                    "https://json-schema.org/draft/2020-12/vocab/core": True,
                    "https://json-schema.org/draft/2020-12/vocab/validation": True,
                    "http://localhost:1234/draft/2020-12/vocab/custom": False,
                },
            },
        )
        res_map = write_json("vocab_map.json", {opt_uri: opt_meta.name})
        opt_schema = write_json(
            "opt_vocab.schema.json",
            {"$schema": opt_uri, "type": "number", "minimum": 5},
        )
        opt_ok = write_json("opt_ok.json", 10)
        opt_bad_type = write_json("opt_bad_type.json", "bad")
        opt_bad_min = write_json("opt_bad_min.json", 2)

        assert (
            run_cli(
                exe,
                ["vet", "--schema-resource-map", str(res_map), str(opt_schema), str(opt_ok)],
                cwd=wdir,
            ).returncode
            == 0
        )
        for bad_f in (opt_bad_type, opt_bad_min):
            assert (
                run_cli(
                    exe,
                    ["vet", "--schema-resource-map", str(res_map), str(opt_schema), str(bad_f)],
                    cwd=wdir,
                ).returncode
                == 1
            )
        imp_opt_cue = wdir / "opt_vocab.cue"
        p_opt_imp = run_cli(
            exe,
            [
                "import-schema",
                "--schema-resource-map",
                str(res_map),
                "-o",
                str(imp_opt_cue),
                str(opt_schema),
            ],
            cwd=wdir,
        )
        assert p_opt_imp.returncode == 0, p_opt_imp.stderr
        assert run_cli(exe, ["vet", "-d", "#Schema", str(imp_opt_cue), str(opt_ok)], cwd=wdir).returncode == 0
        assert run_cli(exe, ["vet", "-d", "#Schema", str(imp_opt_cue), str(opt_bad_type)], cwd=wdir).returncode == 1
        assert run_cli(exe, ["vet", "-d", "#Schema", str(imp_opt_cue), str(opt_bad_min)], cwd=wdir).returncode == 1

        # 3. Fail-closed InvalidArg (exit 1) for vocab/core: false and missing vocab/core, plus exit 2 for missing resource file
        core_false_uri = "http://example.com/meta/core-false.json"
        core_false_meta = write_json(
            "core_false_meta.json",
            {
                "$schema": "https://json-schema.org/draft/2020-12/schema",
                "$id": core_false_uri,
                "$vocabulary": {
                    "https://json-schema.org/draft/2020-12/vocab/core": False,
                    "https://json-schema.org/draft/2020-12/vocab/validation": True,
                },
            },
        )
        core_false_sch = write_json("core_false.schema.json", {"$schema": core_false_uri, "type": "number"})
        p_cf_v = run_cli(
            exe,
            ["vet", "--json", "--schema-resource", f"{core_false_uri}={core_false_meta}", str(core_false_sch), str(opt_ok)],
            cwd=wdir,
        )
        assert p_cf_v.returncode == 1, p_cf_v.stderr
        assert json.loads(p_cf_v.stdout.decode("utf-8"))["errors"][0]["kind"] == "InvalidArg"
        assert (
            run_cli(
                exe,
                ["import-schema", "--schema-resource", f"{core_false_uri}={core_false_meta}", str(core_false_sch)],
                cwd=wdir,
            ).returncode
            == 1
        )

        p_miss_res = run_cli(
            exe,
            ["vet", "--schema-resource", f"{no_val_uri}=missing_meta.json", str(no_val_schema), str(ok_num_5)],
            cwd=wdir,
        )
        assert p_miss_res.returncode == 2, p_miss_res.stderr
        p_miss_imp = run_cli(
            exe,
            ["import-schema", "--schema-resource-map", "missing_map.json", str(no_val_schema)],
            cwd=wdir,
        )
        assert p_miss_imp.returncode == 2, p_miss_imp.stderr
    print("PASS wave7_custom_schema_vocab_e2e_checks")


def test_format_assertion_guardrails(binary: Path, tmp: Path) -> None:
    wdir = tmp / "format_assertion_guardrails"
    wdir.mkdir(parents=True, exist_ok=True)
    p_help = run_cli(binary, ["help", "vet"], cwd=wdir)
    assert p_help.returncode == 0, p_help.stderr
    assert b"--format-assertion" in p_help.stdout, p_help.stdout

    schema_cue = wdir / "schema.cue"
    schema_cue.write_text("x: string\n", encoding="utf-8")
    data_cue = wdir / "data.cue"
    data_cue.write_text('x: "ok"\n', encoding="utf-8")
    schema_json = wdir / "schema.json"
    schema_json.write_text('{"type":"string"}\n', encoding="utf-8")
    data_json = wdir / "data.json"
    data_json.write_text('"ok"\n', encoding="utf-8")
    oa_yaml = wdir / "oa.yaml"
    oa_yaml.write_text(
        "openapi: '3.1.0'\ncomponents:\n  schemas:\n    A:\n      type: string\n",
        encoding="utf-8",
    )

    pkg_dir = wdir / "pkg_mod"
    (pkg_dir / "cue.mod").mkdir(parents=True, exist_ok=True)
    (pkg_dir / "cue.mod" / "module.cue").write_text(
        'module: "example.com/app@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n',
        encoding="utf-8",
    )
    (pkg_dir / "app").mkdir(parents=True, exist_ok=True)
    (pkg_dir / "app" / "main.cue").write_text("package app\nx: 1\n", encoding="utf-8")

    exit2_cases = [
        ["vet", "--format-assertion=foo", str(schema_json), str(data_json)],
        ["vet", "--format-assertion=true", str(schema_json), str(data_json)],
        ["vet", "--format-assertion"],
        ["vet", "--format-assertion", str(schema_json)],
        ["vet", "--format-assertion", str(schema_cue), str(data_cue)],
        ["vet", "--format-assertion", str(schema_cue), str(data_json)],
        ["vet", "--format-assertion", str(schema_json), str(data_cue)],
        ["vet", "--schema-format", "cue", "--format-assertion"],
        [
            "vet",
            "--schema-format",
            "cue",
            "--format-assertion",
            str(schema_json),
            str(data_json),
        ],
        ["vet", "--schema-format", "openapi", "--format-assertion"],
        [
            "vet",
            "--schema-format",
            "openapi",
            "--format-assertion",
            str(oa_yaml),
            str(data_json),
        ],
        ["vet", "--format-assertion", str(oa_yaml), str(data_json)],
        [
            "vet",
            "--format-assertion",
            "--content-assertion",
            str(oa_yaml),
            str(data_json),
        ],
        [
            "vet",
            "--format-assertion",
            "--content-assertion",
            str(schema_cue),
            str(data_json),
        ],
        ["vet", "--format-assertion", "--content-assertion", str(schema_json)],
        ["vet", "--format-assertion", str(pkg_dir / "app"), str(data_json)],
        ["import-schema", "--format-assertion", str(schema_json)],
    ]
    for args in exit2_cases:
        p = run_cli(binary, args, cwd=wdir)
        assert p.returncode == 2, (
            f"expected exit 2 for {args}, got {p.returncode}\nstdout={p.stdout}\nstderr={p.stderr}"
        )
        assert len(p.stderr) > 0, f"expected stderr for {args}"


def wave8_format_assertion_e2e_checks(cuesmith_exe: Path | str) -> None:
    exe = Path(cuesmith_exe)
    d20_dialect = "https://json-schema.org/draft/2020-12/schema"
    d07_dialect = "http://json-schema.org/draft-07/schema#"
    with tempfile.TemporaryDirectory(prefix="cuesmith_wave8_format_") as td:
        wdir = Path(td)
        def write_json(name: str, val: object) -> Path:
            p = wdir / name
            p.write_bytes(json.dumps(val, ensure_ascii=False).encode("utf-8"))
            return p
        # 1. --format-assertion valid vs invalid across supported formats vs default annotation-only
        format_vectors = [
            ("date", "2026-12-07", "2026-02-29"),
            ("time", "23:59:60Z", "23:59:60+01:00"),
            ("date-time", "2026-12-07T10:00:00Z", "2026-12-07 10:00:00Z"),
            ("duration", "P1Y2M3DT4H5M6S", "P1Y2D"),
            ("uuid", "f81d4fae-7dec-11d0-a765-00a0c91e6bf6", "f81d4fae-7dec-11d0-a765-00a0c91e6bfg"),
            ("ipv4", "192.0.2.1", "01.0.0.1"),
            ("ipv6", "2001:db8::192.0.2.1", "1:2:3:4:5:6:7:8::"),
            ("email", '"user.name"@example.com', "user..name@example.com"),
            ("uri", "https://example.com/a?b=1#c", "/relative/path"),
            ("uri-reference", "/relative/path?x=1#frag", "http://example.com/bad\\path"),
            ("iri", "https://example.com/caf\u00e9", "not-an-iri"),
            ("iri-reference", "/caf\u00e9?q=1", "/bad<char>"),
            ("uri-template", "https://example.com/{id}/items{?q*,lang:2}", "https://example.com/{bad:0}"),
            ("json-pointer", "/foo~1bar/0", "no-leading-slash"),
            ("relative-json-pointer", "1/foo~0bar", "01/foo"),
            ("regex", "^(?<word>[a-z]+)$", "(?P<word>[a-z]+)"),
        ]
        for fmt_name, ok_val, bad_val in format_vectors:
            sch = write_json(f"fmt_{fmt_name}.schema.json", {"$schema": d20_dialect, "format": fmt_name})
            ok_df = write_json(f"fmt_{fmt_name}_ok.json", ok_val)
            bad_df = write_json(f"fmt_{fmt_name}_bad.json", bad_val)
            p_def = run_cli(exe, ["vet", str(sch), str(bad_df)], cwd=wdir)
            assert p_def.returncode == 0, f"default mode rejected {fmt_name}: {p_def.stderr}"
            p_ok = run_cli(exe, ["vet", "--format-assertion", str(sch), str(ok_df)], cwd=wdir)
            assert p_ok.returncode == 0, f"--format-assertion rejected valid {fmt_name}: {p_ok.stderr}"
            p_bad = run_cli(exe, ["vet", "--format-assertion", "--json", str(sch), str(bad_df)], cwd=wdir)
            assert p_bad.returncode == 1, f"--format-assertion accepted invalid {fmt_name}"
            out_bad = json.loads(p_bad.stdout.decode("utf-8"))
            assert out_bad["errors"][0]["kind"] == "ValueConflict", out_bad
        # Draft-07 unknown format pass-through for duration and uuid under --format-assertion
        for d07_fmt in ("duration", "uuid"):
            d07_sch = write_json(f"d07_{d07_fmt}.schema.json", {"$schema": d07_dialect, "format": d07_fmt})
            any_str = write_json(f"d07_{d07_fmt}_any.json", "not-a-2020-12-format")
            p_d07 = run_cli(exe, ["vet", "--format-assertion", str(d07_sch), str(any_str)], cwd=wdir)
            assert p_d07.returncode == 0, p_d07.stderr
        # 2. vocab/format-assertion (true and false) direct vet vs import-schema fail-closed
        ok_email = write_json("ok_email.json", "user@example.com")
        bad_email = write_json("bad_email.json", "not-an-email")
        for flag_val in (True, False):
            tag = "true" if flag_val else "false"
            meta_uri = f"http://example.com/meta/wave8-fmt-{tag}.json"
            meta_path = write_json(
                f"wave8_meta_{tag}.json",
                {
                    "$schema": d20_dialect,
                    "$id": meta_uri,
                    "$vocabulary": {
                        "https://json-schema.org/draft/2020-12/vocab/core": True,
                        "https://json-schema.org/draft/2020-12/vocab/format-assertion": flag_val,
                    },
                },
            )
            v_sch = write_json(f"wave8_sch_{tag}.json", {"$schema": meta_uri, "format": "email"})
            p_v_ok = run_cli(
                exe,
                ["vet", "--schema-resource", f"{meta_uri}={meta_path}", str(v_sch), str(ok_email)],
                cwd=wdir,
            )
            assert p_v_ok.returncode == 0, p_v_ok.stderr
            p_v_bad = run_cli(
                exe,
                ["vet", "--json", "--schema-resource", f"{meta_uri}={meta_path}", str(v_sch), str(bad_email)],
                cwd=wdir,
            )
            assert p_v_bad.returncode == 1, p_v_bad.stdout
            assert json.loads(p_v_bad.stdout.decode("utf-8"))["errors"][0]["kind"] == "ValueConflict"
            p_imp = run_cli(
                exe,
                ["import-schema", "--schema-resource", f"{meta_uri}={meta_path}", str(v_sch)],
                cwd=wdir,
            )
            assert p_imp.returncode == 1, p_imp.stdout
            assert "vocab/format-assertion" in p_imp.stderr.decode("utf-8", errors="replace")
        # 3. --format-assertion + --content-assertion composability
        combo_sch = write_json(
            "combo.schema.json",
            {
                "$schema": d20_dialect,
                "type": "object",
                "properties": {
                    "when": {"type": "string", "format": "date"},
                    "payload": {
                        "type": "string",
                        "contentEncoding": "base64",
                        "contentMediaType": "application/json",
                        "contentSchema": {
                            "type": "object",
                            "required": ["id"],
                            "properties": {"id": {"type": "integer"}},
                        },
                    },
                },
            },
        )
        ok_b64 = base64.b64encode(b'{"id": 1}').decode("ascii")
        combo_ok = write_json("combo_ok.json", {"when": "2026-12-07", "payload": ok_b64})
        combo_bad_fmt = write_json("combo_bad_fmt.json", {"when": "2026-02-29", "payload": ok_b64})
        combo_bad_cnt = write_json("combo_bad_cnt.json", {"when": "2026-12-07", "payload": "not-base64!"})
        assert run_cli(exe, ["vet", "--format-assertion", "--content-assertion", str(combo_sch), str(combo_ok)], cwd=wdir).returncode == 0
        assert run_cli(exe, ["vet", "--content-assertion", str(combo_sch), str(combo_bad_fmt)], cwd=wdir).returncode == 0
        assert run_cli(exe, ["vet", "--format-assertion", "--content-assertion", str(combo_sch), str(combo_bad_fmt)], cwd=wdir).returncode == 1
        assert run_cli(exe, ["vet", "--format-assertion", str(combo_sch), str(combo_bad_cnt)], cwd=wdir).returncode == 0
        assert run_cli(exe, ["vet", "--format-assertion", "--content-assertion", str(combo_sch), str(combo_bad_cnt)], cwd=wdir).returncode == 1
        # 4. IDNA 2008 formats (hostname, idn-hostname, idn-email): annotation-only default vs --format-assertion
        for idna_fmt, ok_v, bad_v in (
            ("hostname", "example.com", "-bad"),
            ("idn-hostname", "example.com", "-bad"),
            ("idn-email", "a@b.com", "not_an_email"),
        ):
            idna_sch = write_json(f"idna_{idna_fmt}.schema.json", {"$schema": d20_dialect, "format": idna_fmt})
            idna_ok = write_json(f"idna_{idna_fmt}_ok.json", ok_v)
            idna_bad = write_json(f"idna_{idna_fmt}_bad.json", bad_v)
            assert run_cli(exe, ["vet", str(idna_sch), str(idna_bad)], cwd=wdir).returncode == 0
            assert run_cli(exe, ["vet", "--format-assertion", str(idna_sch), str(idna_ok)], cwd=wdir).returncode == 0
            p_idna = run_cli(exe, ["vet", "--format-assertion", "--json", str(idna_sch), str(idna_bad)], cwd=wdir)
            assert p_idna.returncode == 1, p_idna.stdout
            assert json.loads(p_idna.stdout.decode("utf-8"))["errors"][0]["kind"] == "ValueConflict"
    print("PASS wave8_format_assertion_e2e_checks")


def wave9_idna_format_e2e_checks(cuesmith_exe: Path | str) -> None:
    exe = Path(cuesmith_exe)
    d20_dialect = "https://json-schema.org/draft/2020-12/schema"
    with tempfile.TemporaryDirectory(prefix="cuesmith_wave9_idna_") as td:
        wdir = Path(td)

        def write_json(name: str, val: object) -> Path:
            p = wdir / name
            p.write_bytes(json.dumps(val, ensure_ascii=False).encode("utf-8"))
            return p

        idna_cases: list[tuple[str, list[str], list[str]]] = [
            (
                "hostname",
                ["www.example.com", "xn--9n2bp8q.xn--9t4b11yi5a"],
                ["xn--X", "xn--07jt112bpxg.xn--9t4b11yi5a", "host_name"],
            ),
            (
                "idn-hostname",
                [
                    "\uc2e4\ub840.\ud14c\uc2a4\ud2b8",
                    "cafe\u0301.com",
                    "a\u3002b",
                    "\uff11\uff12\uff13",
                    "a\u200bb",
                ],
                [
                    "\u302e\uc2e4\ub840.\ud14c\uc2a4\ud2b8",
                    "0a.\u05d0",
                    "a..b",
                    "xn---9uc",
                ],
            ),
            (
                "idn-email",
                [
                    "\uc2e4\ub840@\uc2e4\ub840.\ud14c\uc2a4\ud2b8",
                    "user@cafe\u0301.com",
                    "\U0001d54f@example.com",
                ],
                [
                    "user\uff20example.com",
                    "\u03b4\u03bf\u03ba\u03b9\u03bc\u03ae@-example.com",
                ],
            ),
        ]
        for fmt_name, valid_vals, invalid_vals in idna_cases:
            sch = write_json(
                f"idna_{fmt_name}.schema.json",
                {"$schema": d20_dialect, "format": fmt_name},
            )
            for idx, ok_val in enumerate(valid_vals):
                ok_df = write_json(f"idna_{fmt_name}_ok_{idx}.json", ok_val)
                p_ok = run_cli(exe, ["vet", "--format-assertion", str(sch), str(ok_df)], cwd=wdir)
                assert p_ok.returncode == 0, f"{fmt_name} valid {ok_val!r} failed: {p_ok.stderr}"
            for idx, bad_val in enumerate(invalid_vals):
                bad_df = write_json(f"idna_{fmt_name}_bad_{idx}.json", bad_val)
                p_def = run_cli(exe, ["vet", str(sch), str(bad_df)], cwd=wdir)
                assert p_def.returncode == 0, f"{fmt_name} default mode rejected {bad_val!r}: {p_def.stderr}"
                p_bad = run_cli(exe, ["vet", "--format-assertion", "--json", str(sch), str(bad_df)], cwd=wdir)
                assert p_bad.returncode == 1, f"{fmt_name} accepted invalid {bad_val!r}"
                out_bad = json.loads(p_bad.stdout.decode("utf-8"))
                assert out_bad["errors"][0]["kind"] == "ValueConflict", out_bad

        meta_uri = "http://example.com/meta/wave9-idna-fmt.json"
        meta_path = write_json(
            "wave9_idna_meta.json",
            {
                "$schema": d20_dialect,
                "$id": meta_uri,
                "$vocabulary": {
                    "https://json-schema.org/draft/2020-12/vocab/core": True,
                    "https://json-schema.org/draft/2020-12/vocab/format-assertion": True,
                },
            },
        )
        vocab_sch = write_json(
            "wave9_idna_vocab.schema.json",
            {"$schema": meta_uri, "format": "idn-hostname"},
        )
        ok_idn_df = write_json("wave9_vocab_ok.json", "\uc2e4\ub840.\ud14c\uc2a4\ud2b8")
        bad_idn_df = write_json("wave9_vocab_bad.json", "\u302e\uc2e4\ub840.\ud14c\uc2a4\ud2b8")
        p_v_ok = run_cli(
            exe,
            ["vet", "--schema-resource", f"{meta_uri}={meta_path}", str(vocab_sch), str(ok_idn_df)],
            cwd=wdir,
        )
        assert p_v_ok.returncode == 0, p_v_ok.stderr
        p_v_bad = run_cli(
            exe,
            ["vet", "--json", "--schema-resource", f"{meta_uri}={meta_path}", str(vocab_sch), str(bad_idn_df)],
            cwd=wdir,
        )
        assert p_v_bad.returncode == 1, p_v_bad.stdout
        assert json.loads(p_v_bad.stdout.decode("utf-8"))["errors"][0]["kind"] == "ValueConflict"
        p_imp = run_cli(
            exe,
            ["import-schema", "--schema-resource", f"{meta_uri}={meta_path}", str(vocab_sch)],
            cwd=wdir,
        )
        assert p_imp.returncode == 1, p_imp.stdout
        assert "vocab/format-assertion" in p_imp.stderr.decode("utf-8", errors="replace")
    print("PASS wave9_idna_format_e2e_checks")


def main() -> int:
    if not __debug__:
        raise SystemExit("test_cli_native.py requires Python assertions enabled")

    configured_binary = os.environ.get("CUESMITH_BIN")
    if configured_binary:
        binary = Path(configured_binary).absolute()
        if binary.is_symlink() or not binary.is_file():
            raise SystemExit(f"invalid CUESMITH_BIN: {binary}")
    else:
        binary = build_native_cli()
    exe = binary
    tests = [
        test_meta_and_usage,
        test_eval,
        test_vet,
        test_export,
        test_def_stdlib_validators,
        test_definition_document_roundtrip,
        test_definition_imported_owners,
        test_definition_absolute_predeclared,
        test_fmt,
        test_unicode_and_error_edges,
        test_schema_commands,
        test_modsys_packages,
        test_trim_command,
        test_diff_schema_command,
        test_graph_command,
        test_tags_and_direct_schema_vet,
        test_schema_resource_maps,
        test_regex_fail_closed,
        test_content_assertion_guardrails,
        test_format_assertion_guardrails,
        test_custom_schema_vocab_fail_closed,
    ]
    with tempfile.TemporaryDirectory(prefix="cuesmith_cli_e2e_") as td:
        tmp = Path(td)
        for fn in tests:
            fn(binary, tmp)
            print(f"PASS {fn.__name__}")
    wave5_ecmascript_regex_e2e_checks(binary)
    wave6_content_keywords_e2e_checks(binary)
    wave7_custom_schema_vocab_e2e_checks(binary)
    wave8_format_assertion_e2e_checks(binary)
    wave9_idna_format_e2e_checks(binary)
    print(f"ALL {len(tests)} E2E TEST GROUPS PASSED ({binary})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
