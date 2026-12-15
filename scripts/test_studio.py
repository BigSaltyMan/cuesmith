#!/usr/bin/env python3
"""Automated static bundle & Node ESM acceptance tests for CueSmith Web IDE."""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest.mock
from pathlib import Path

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from build_cli import git_build_identity  # noqa: E402
from legal_manifest import (  # noqa: E402
    APACHE_LICENSE_SHA256,
    LEGAL_BUNDLE_ASSETS,
    REQUIRED_LICENSE_SHA256,
    REQUIRED_NOTICE_MARKERS,
    read_release_version,
    validate_release_provenance,
    verify_notice_bytes,
)

REQUIRED_BUNDLE_FILES = (
    "index.html",
    "styles.css",
    "app.js",
    "worker.js",
    "cuesmith-studio.js",
    "build-manifest.json",
    *LEGAL_BUNDLE_ASSETS,
)

EXPECTED_EXPORTS = (
    "eval_cue",
    "vet_data",
    "export_cue",
    "format_cue",
    "inspect_lattice",
    "import_json_schema_api",
    "export_json_schema_api",
    "stress_preset",
    "lsp_reset",
    "lsp_handle_message",
    "trim_workspace",
    "diff_schemas_api",
    "dep_graph_workspace",
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def build_default_bundle() -> Path:
    build_script = repo_root() / "scripts" / "build_studio.py"
    proc = subprocess.run(
        [sys.executable, str(build_script), "--json"],
        cwd=str(repo_root()),
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise AssertionError(
            f"build_studio.py failed ({proc.returncode}):\n{proc.stdout}\n{proc.stderr}"
        )
    meta = json.loads(proc.stdout)
    out_dir = Path(meta["out_dir"])
    assert out_dir.is_dir(), f"assembled bundle dir does not exist: {out_dir}"
    assert meta["mode"] == "release", f"unexpected mode: {meta}"
    return out_dir


def resolve_relative_ref(bundle_dir: Path, ref: str, source_name: str) -> None:
    if ref.startswith(("http://", "https://", "//")):
        raise AssertionError(
            f"{source_name} references external URL {ref!r}; Web IDE must be 100% offline/zero-CDN"
        )
    if not ref.startswith(("./", "../")):
        return
    resolved = (bundle_dir / ref).resolve()
    try:
        resolved.relative_to(bundle_dir.resolve())
    except ValueError as exc:
        raise AssertionError(
            f"{source_name} reference {ref!r} escapes bundle directory {bundle_dir}"
        ) from exc
    assert resolved.is_file(), (
        f"{source_name} references missing file {ref!r} (resolved: {resolved})"
    )


def verify_static_bundle(bundle_dir: Path) -> list[str]:
    for fname in REQUIRED_BUNDLE_FILES:
        fpath = bundle_dir / fname
        assert fpath.is_file(), f"missing required bundle file: {fpath}"
        assert fpath.stat().st_size > 0, f"bundle file is empty: {fpath}"

    repo_licenses_dir = repo_root() / "LICENSES"
    actual_license_rels = sorted(
        f"LICENSES/{p.name}" for p in repo_licenses_dir.iterdir() if p.is_file()
    )
    assert actual_license_rels == sorted(REQUIRED_LICENSE_SHA256.keys()), (
        f"unexpected LICENSES/ inventory: {actual_license_rels!r}"
    )

    repo_notice_bytes = (repo_root() / "NOTICE").read_bytes()
    notice_errs = verify_notice_bytes(
        repo_notice_bytes, label="repo", repo_root=repo_root()
    )
    assert not notice_errs, "; ".join(notice_errs)

    for rel_lic, expected_sha in REQUIRED_LICENSE_SHA256.items():
        repo_lic_bytes = (repo_root() / rel_lic).read_bytes()
        assert b"\r" not in repo_lic_bytes, f"repo {rel_lic} must use LF-only"
        assert hashlib.sha256(repo_lic_bytes).hexdigest() == expected_sha, (
            f"repo {rel_lic} SHA-256 mismatch"
        )
        bundle_lic_bytes = (bundle_dir / rel_lic).read_bytes()
        assert bundle_lic_bytes == repo_lic_bytes, (
            f"bundle {rel_lic} does not match verbatim LF copy ({bundle_dir})"
        )

    bundle_notice_bytes = (bundle_dir / "NOTICE").read_bytes()
    assert b"\r" not in bundle_notice_bytes, "bundle NOTICE must use LF-only"
    assert bundle_notice_bytes == repo_notice_bytes, (
        f"bundle NOTICE does not match verbatim repo NOTICE ({bundle_dir})"
    )

    repo_apache_bytes = (repo_root() / "LICENSE").read_bytes()
    assert b"\r" not in repo_apache_bytes, "repo LICENSE must use LF-only"
    assert hashlib.sha256(repo_apache_bytes).hexdigest() == APACHE_LICENSE_SHA256, (
        "repo LICENSE SHA-256 mismatch"
    )
    bundle_apache_bytes = (bundle_dir / "LICENSE").read_bytes()
    assert b"\r" not in bundle_apache_bytes, "bundle LICENSE must use LF-only"
    assert bundle_apache_bytes == repo_apache_bytes, (
        f"bundle LICENSE does not match full Apache-2.0 text ({bundle_dir})"
    )

    manifest_path = bundle_dir / "build-manifest.json"
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))

    current_commit, current_dirty = git_build_identity(repo_root())
    allow_dirty = os.environ.get("CUESMITH_LOCAL_STUDIO_PREVIEW") == "1"

    if allow_dirty and os.environ.get("GITHUB_ACTIONS") == "true":
        raise AssertionError("dirty studio preview is forbidden in GitHub Actions")

    validate_release_provenance(
        manifest,
        version=read_release_version(repo_root()),
        commit=current_commit,
        target="js",
        label=str(manifest_path),
        allow_dirty=allow_dirty,
    )

    if manifest["git_dirty"] != current_dirty:
        raise AssertionError("studio source state changed after build")

    if current_dirty and not allow_dirty:
        raise AssertionError("studio release verification requires a clean checkout")

    actual_files: set[str] = set()
    for item in bundle_dir.rglob("*"):
        is_junction = getattr(os.path, "isjunction", lambda _: False)
        if item.is_symlink() or is_junction(item):
            raise AssertionError(f"unexpected bundle link: {item}")

        rel = item.relative_to(bundle_dir).as_posix()
        if item.is_dir():
            if rel != "LICENSES":
                raise AssertionError(f"unexpected bundle directory: {rel}")
            continue

        if not item.is_file():
            raise AssertionError(f"unexpected bundle object: {item}")

        actual_files.add(rel)

    optional_files = {"cuesmith-studio.d.ts", "moonbit.d.ts", ".nojekyll"}
    allowed_files = set(REQUIRED_BUNDLE_FILES) | optional_files
    if actual_files - allowed_files:
        raise AssertionError(f"unexpected bundle files: {sorted(actual_files - allowed_files)}")

    if ".nojekyll" in actual_files:
        if (bundle_dir / ".nojekyll").read_bytes() != b"":
            raise AssertionError(".nojekyll must be empty")

    expected_files = actual_files - {"build-manifest.json", ".nojekyll"}
    files_map = manifest.get("files")
    if not isinstance(files_map, dict) or set(files_map) != expected_files:
        raise AssertionError("build-manifest file inventory mismatch")

    for fname in sorted(expected_files):
        entry = files_map[fname]
        if not isinstance(entry, dict):
            raise AssertionError(f"invalid build-manifest entry for {fname!r}")

        actual_bytes = (bundle_dir / fname).read_bytes()
        if entry.get("bytes") != len(actual_bytes):
            raise AssertionError(f"build-manifest byte size mismatch for {fname!r}")

        actual_sha = hashlib.sha256(actual_bytes).hexdigest()
        if entry.get("sha256") != actual_sha:
            raise AssertionError(f"build-manifest SHA-256 mismatch for {fname!r}")

    # Verify index.html references resolve locally and have zero CDN links.
    html = (bundle_dir / "index.html").read_text(encoding="utf-8")
    html_refs = re.findall(r"""(?:src|href)\s*=\s*["']([^"']+)["']""", html)
    assert "./styles.css" in html_refs, f"index.html missing ./styles.css ref: {html_refs}"
    assert "./app.js" in html_refs, f"index.html missing ./app.js ref: {html_refs}"
    for ref in html_refs:
        resolve_relative_ref(bundle_dir, ref, "index.html")

    # Verify app.js relative Worker / module references resolve locally.
    app_js = (bundle_dir / "app.js").read_text(encoding="utf-8")
    worker_refs = re.findall(r"""new\s+Worker\(\s*["']([^"']+)["']""", app_js)
    assert "./worker.js" in worker_refs, f"app.js missing ./worker.js Worker ref: {worker_refs}"
    for ref in worker_refs:
        resolve_relative_ref(bundle_dir, ref, "app.js")
    for ref in re.findall(r"""\bfrom\s+["']([^"']+)["']""", app_js):
        resolve_relative_ref(bundle_dir, ref, "app.js")

    # Verify worker.js imports from ./cuesmith-studio.js and extract exact import names.
    worker_js = (bundle_dir / "worker.js").read_text(encoding="utf-8")
    worker_import_refs = re.findall(r"""\bfrom\s+["']([^"']+)["']""", worker_js)
    assert "./cuesmith-studio.js" in worker_import_refs, (
        f"worker.js missing ./cuesmith-studio.js import: {worker_import_refs}"
    )
    for ref in worker_import_refs:
        resolve_relative_ref(bundle_dir, ref, "worker.js")

    m = re.search(
        r"""import\s*\{([^}]+)\}\s*from\s*["']\./cuesmith-studio\.js["']""",
        worker_js,
        re.DOTALL,
    )
    assert m is not None, "could not parse named import list from worker.js"
    worker_imports = [
        item.strip().split(" as ")[0].strip()
        for item in m.group(1).split(",")
        if item.strip()
    ]
    assert sorted(worker_imports) == sorted(EXPECTED_EXPORTS), (
        f"worker.js imports {worker_imports} do not match expected {list(EXPECTED_EXPORTS)}"
    )

    # Syntax-check JS files using Node.
    for js_name in ("app.js", "worker.js", "cuesmith-studio.js"):
        proc = subprocess.run(
            ["node", "--check", str(bundle_dir / js_name)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        assert proc.returncode == 0, (
            f"node --check failed for {js_name}:\n{proc.stdout}\n{proc.stderr}"
        )

    return worker_imports


NODE_ESM_TEST_SCRIPT = r"""
import assert from "node:assert/strict";
import { performance } from "node:perf_hooks";
import { pathToFileURL } from "node:url";

const bundleJsPath = process.env.CUESMITH_BUNDLE_JS;
const workerImports = JSON.parse(process.env.CUESMITH_WORKER_IMPORTS);
assert.ok(bundleJsPath, "CUESMITH_BUNDLE_JS env var missing");

const mod = await import(pathToFileURL(bundleJsPath).href);

// 1. Export parity check against worker.js
const exportedNames = Object.keys(mod).sort();
const expectedNames = [...workerImports].sort();
assert.deepEqual(
  exportedNames,
  expectedNames,
  `ESM exports ${JSON.stringify(exportedNames)} != worker.js imports ${JSON.stringify(expectedNames)}`,
);
for (const name of expectedNames) {
  assert.equal(typeof mod[name], "function", `export ${name} must be a function`);
}

function parse(raw, label) {
  assert.equal(typeof raw, "string", `${label}: expected string JSON envelope`);
  return JSON.parse(raw);
}

// 2. eval_cue
{
  const rBasic = parse(mod.eval_cue("a: 1\nb: a + 2\n", "", false), "eval_cue basic");
  assert.equal(rBasic.ok, true);
  assert.match(rBasic.output, /a:\s*1/);
  assert.match(rBasic.output, /b:\s*3/);

  const rExpr = parse(mod.eval_cue("a: 10\nb: 32\n", "a + b", true), "eval_cue -e");
  assert.equal(rExpr.ok, true);
  assert.equal(rExpr.output.trim(), "42");

  const rInc = parse(mod.eval_cue("port: int\n", "", true), "eval_cue concrete fail");
  assert.equal(rInc.ok, false);
  assert.ok(rInc.errors.length >= 1);
  assert.equal(rInc.errors[0].kind, "Incomplete");
  assert.deepEqual(rInc.errors[0].path, ["port"]);

  const rSyn = parse(mod.eval_cue("a: [1, 2\n", "", false), "eval_cue syntax error");
  assert.equal(rSyn.ok, false);
  assert.equal(rSyn.errors[0].kind, "SyntaxError");
  assert.equal(typeof rSyn.errors[0].line, "number");
  assert.equal(typeof rSyn.errors[0].column, "number");
}

// 3. vet_data (json, yaml, cue, -d #Def, dotted key, invalid format)
{
  const schema = `
#Server: {
  host: string
  port: int & >=1 & <=65535
}
server: #Server
`;
  const rJsonOk = parse(
    mod.vet_data(schema, '{"server":{"host":"127.0.0.1","port":8080}}', "json", ""),
    "vet_data json ok",
  );
  assert.equal(rJsonOk.ok, true);
  assert.deepEqual(JSON.parse(rJsonOk.json), { server: { host: "127.0.0.1", port: 8080 } });
  assert.match(rJsonOk.cue, /8080/);

  const rJsonFail = parse(
    mod.vet_data(schema, '{"server":{"host":"127.0.0.1","port":70000}}', "JSON", ""),
    "vet_data json fail",
  );
  assert.equal(rJsonFail.ok, false);
  assert.deepEqual(rJsonFail.errors[0].path, ["server", "port"]);
  assert.equal(rJsonFail.errors[0].kind, "BoundsConflict");

  const rDottedFail = parse(
    mod.vet_data('"a.b": int & >0\n', '{"a.b": "nope"}', "json", ""),
    "vet_data dotted path",
  );
  assert.equal(rDottedFail.ok, false);
  assert.deepEqual(rDottedFail.errors[0].path, ["a.b"]);

  const rYamlOk = parse(
    mod.vet_data(schema, "server:\n  host: api.local\n  port: 443\n", "yaml", ""),
    "vet_data yaml ok",
  );
  assert.equal(rYamlOk.ok, true);

  const rYamlFail = parse(
    mod.vet_data(schema, "server:\n  host: api.local\n  port: -5\n", "yaml", ""),
    "vet_data yaml fail",
  );
  assert.equal(rYamlFail.ok, false);
  assert.deepEqual(rYamlFail.errors[0].path, ["server", "port"]);

  const rCueOk = parse(
    mod.vet_data(schema, 'server: { host: "cue.local", port: 9090 }\n', "cue", ""),
    "vet_data cue ok",
  );
  assert.equal(rCueOk.ok, true);

  const rCueFail = parse(
    mod.vet_data(schema, 'server: { host: 123, port: 9090 }\n', "cue", ""),
    "vet_data cue fail",
  );
  assert.equal(rCueFail.ok, false);
  assert.deepEqual(rCueFail.errors[0].path, ["server", "host"]);
  assert.equal(rCueFail.errors[0].kind, "TypeConflict");

  const rDefOk = parse(
    mod.vet_data(schema, '{"host":"edge","port":8443}', "json", "#Server"),
    "vet_data -d #Server ok",
  );
  assert.equal(rDefOk.ok, true);
  assert.deepEqual(JSON.parse(rDefOk.json), { host: "edge", port: 8443 });

  const rDefFail = parse(
    mod.vet_data(schema, '{"host":"edge","port":8443,"extra":1}', "json", "#Server"),
    "vet_data -d #Server closed fail",
  );
  assert.equal(rDefFail.ok, false);
  assert.equal(rDefFail.errors[0].kind, "FieldNotAllowed");

  const rBadFmt = parse(mod.vet_data(schema, "{}", "toml", ""), "vet_data invalid format");
  assert.equal(rBadFmt.ok, false);
  assert.equal(rBadFmt.errors[0].kind, "InvalidArg");
}

// 4. export_cue
{
  const src = 'env: "prod"\nreplicas: int | *3\n';
  const rJson = parse(mod.export_cue(src, "json", 2), "export_cue json");
  assert.equal(rJson.ok, true);
  assert.deepEqual(JSON.parse(rJson.output), { env: "prod", replicas: 3 });

  const rCompact = parse(mod.export_cue(src, "json", 0), "export_cue json indent=0");
  assert.equal(rCompact.ok, true);
  assert.equal(rCompact.output.includes("\n"), false);
  assert.deepEqual(JSON.parse(rCompact.output), { env: "prod", replicas: 3 });

  const rYaml = parse(mod.export_cue(src, "yaml", 2), "export_cue yaml");
  assert.equal(rYaml.ok, true);
  assert.match(rYaml.output, /env:\s*prod/);
  assert.match(rYaml.output, /replicas:\s*3/);

  const rCue = parse(mod.export_cue(src, "cue", 2), "export_cue cue");
  assert.equal(rCue.ok, true);
  assert.match(rCue.output, /env:\s*"prod"/);
  assert.match(rCue.output, /replicas:\s*3/);

  const rNegIndent = parse(mod.export_cue(src, "json", -1), "export_cue neg indent");
  assert.equal(rNegIndent.ok, false);
  assert.equal(rNegIndent.errors[0].kind, "InvalidArg");

  const rBadOut = parse(mod.export_cue(src, "xml", 2), "export_cue bad format");
  assert.equal(rBadOut.ok, false);
  assert.equal(rBadOut.errors[0].kind, "InvalidArg");
}

// 5. format_cue (comment preservation + idempotence + source limit)
{
  const raw = "// header comment\na:1 // inline comment\nb:   2\n// eof comment\n";
  const f1 = parse(mod.format_cue(raw), "format_cue 1");
  assert.equal(f1.ok, true);
  assert.ok(f1.output.includes("// header comment"));
  assert.ok(f1.output.includes("// inline comment"));
  assert.ok(f1.output.includes("// eof comment"));
  assert.ok(f1.output.includes("a: 1"));
  assert.ok(f1.output.includes("b: 2"));

  const f2 = parse(mod.format_cue(f1.output), "format_cue 2 (idempotence)");
  assert.equal(f2.ok, true);
  assert.equal(f2.output, f1.output);

  // Deeply nested parens and long 300-term binary '+' chain must return clean JSON errors.
  const deepParens = "a: " + "(".repeat(200) + "1" + ")".repeat(200) + "\n";
  const fParens = parse(mod.format_cue(deepParens), "format_cue deep parens");
  assert.equal(fParens.ok, false);
  assert.ok(
    ["SyntaxError", "ResourceLimit"].includes(fParens.errors[0].kind),
    `unexpected error kind for deep parens: ${JSON.stringify(fParens.errors)}`,
  );

  const longChain = "a: 1" + " + 1".repeat(300) + "\n";
  const fChain = parse(mod.format_cue(longChain), "format_cue 300-term + chain");
  assert.equal(fChain.ok, false);
  assert.ok(
    ["SyntaxError", "ResourceLimit"].includes(fChain.errors[0].kind),
    `unexpected error kind for 300-term + chain: ${JSON.stringify(fChain.errors)}`,
  );
}

// 6. inspect_lattice (all 5 states, independent lets/imports, conflict raw path, cross-file ref)
{
  const left = `import "strings"
let localTag = "left-tag"
onlyLeft: localTag
anyField: _
"a.b": int
server: {
  host: string & strings.MinRunes(3)
  port: 80
  mode: "http" | "https"
}
`;
  const right = `let localTag = "right-tag"
onlyRight: localTag
anyField: 42
"a.b": 7
server: {
  host: "api.local"
  port: 443
}
`;
  const r = parse(mod.inspect_lattice(left, right), "inspect_lattice 5-state");
  assert.equal(r.ok, true);
  assert.equal(r.unified_ok, false);

  const byPath = new Map(r.rows.map((row) => [JSON.stringify(row.path), row]));

  const rowAny = byPath.get(JSON.stringify(["anyField"]));
  assert.ok(rowAny, "missing anyField row");
  assert.equal(rowAny.left_state, "top");
  assert.equal(rowAny.right_state, "concrete");
  assert.equal(rowAny.unified_state, "concrete");
  assert.equal(rowAny.converged, true);

  const rowOnlyLeft = byPath.get(JSON.stringify(["onlyLeft"]));
  assert.ok(rowOnlyLeft);
  assert.equal(rowOnlyLeft.left_state, "concrete");
  assert.equal(rowOnlyLeft.right_state, "absent");
  assert.equal(rowOnlyLeft.left, '"left-tag"');

  const rowOnlyRight = byPath.get(JSON.stringify(["onlyRight"]));
  assert.ok(rowOnlyRight);
  assert.equal(rowOnlyRight.left_state, "absent");
  assert.equal(rowOnlyRight.right_state, "concrete");
  assert.equal(rowOnlyRight.right, '"right-tag"');

  const rowDotted = byPath.get(JSON.stringify(["a.b"]));
  assert.ok(rowDotted, "raw dotted path ['a.b'] must not be split");
  assert.deepEqual(rowDotted.path, ["a.b"]);
  assert.equal(rowDotted.left_state, "constraint");
  assert.equal(rowDotted.unified_state, "concrete");

  const rowPort = byPath.get(JSON.stringify(["server", "port"]));
  assert.ok(rowPort, "missing ['server', 'port'] conflict row");
  assert.deepEqual(rowPort.path, ["server", "port"]);
  assert.equal(rowPort.unified_state, "conflict");
  assert.equal(rowPort.converged, false);
  assert.ok(rowPort.errors.length >= 1);
  assert.deepEqual(rowPort.errors[0].path, ["server", "port"]);

  const rowMode = byPath.get(JSON.stringify(["server", "mode"]));
  assert.ok(rowMode);
  assert.equal(rowMode.left_state, "constraint");
  assert.equal(rowMode.right_state, "absent");
  assert.equal(rowMode.unified_state, "constraint");
  assert.equal(rowMode.converged, false);

  // Cross-file reference: right fails alone (UndefinedRef), merged A & B succeeds!
  const leftCross = `basePort: 8000
server: port: int & >=1 & <=65535
`;
  const rightCross = `server: port: basePort + 80
`;
  const rCross = parse(mod.inspect_lattice(leftCross, rightCross), "inspect_lattice cross-file");
  assert.equal(rCross.ok, true);
  assert.equal(rCross.unified_ok, true);
  assert.equal(rCross.unified_errors.length, 0);
  assert.ok(
    rCross.right_errors.some((e) => e.kind === "UndefinedRef"),
    `expected right_errors to include UndefinedRef, got ${JSON.stringify(rCross.right_errors)}`,
  );
  const crossPort = rCross.rows.find(
    (row) => JSON.stringify(row.path) === JSON.stringify(["server", "port"]),
  );
  assert.ok(crossPort, "missing ['server', 'port'] row in cross-file inspect");
  assert.equal(crossPort.left_state, "constraint");
  assert.equal(crossPort.right_state, "conflict");
  assert.equal(crossPort.unified_state, "concrete");
  assert.equal(crossPort.unified, "8080");
  assert.equal(crossPort.converged, true);

  // Collapsed unified struct must NOT inherit single-side UndefinedRef or duplicate ["x", "x"].
  const rCollapsed = parse(
    mod.inspect_lattice("x: y\nbad: 1\n", "y: 2\nbad: 3\n"),
    "inspect_lattice collapsed cross-ref + conflict",
  );
  assert.equal(rCollapsed.ok, true);
  assert.equal(rCollapsed.unified_ok, false);
  assert.equal(rCollapsed.unified_errors.length, 1);
  assert.deepEqual(rCollapsed.unified_errors[0].path, ["bad"]);
  assert.equal(rCollapsed.unified_errors[0].kind, "ValueConflict");
  const collapsedByPath = new Map(
    rCollapsed.rows.map((row) => [JSON.stringify(row.path), row]),
  );
  const rowX = collapsedByPath.get(JSON.stringify(["x"]));
  assert.ok(rowX, "missing ['x'] row");
  assert.equal(rowX.left_state, "conflict");
  assert.notEqual(rowX.unified_state, "conflict");
  assert.equal(rowX.unified, "(unavailable due to conflict)");
  assert.deepEqual(rowX.errors, []);
  const rowBad = collapsedByPath.get(JSON.stringify(["bad"]));
  assert.ok(rowBad, "missing ['bad'] row");
  assert.equal(rowBad.unified_state, "conflict");
  assert.deepEqual(rowBad.errors[0].path, ["bad"]);
  assert.ok(
    !JSON.stringify(rCollapsed).includes('["x","x"]'),
    "duplicated path ['x','x'] must never appear",
  );

  // List element conflicts must show concrete/constraint left & right values (not absent).
  const rListFixed = parse(
    mod.inspect_lattice("x: [1, 2]\n", "x: [1, 3]\n"),
    "inspect_lattice fixed list conflict",
  );
  assert.equal(rListFixed.ok, true);
  const rowList1 = rListFixed.rows.find(
    (row) => JSON.stringify(row.path) === JSON.stringify(["x", "1"]),
  );
  assert.ok(rowList1, "missing ['x', '1'] row");
  assert.equal(rowList1.left, "2");
  assert.equal(rowList1.left_state, "concrete");
  assert.equal(rowList1.right, "3");
  assert.equal(rowList1.right_state, "concrete");
  assert.equal(rowList1.unified_state, "conflict");

  const rListOpen = parse(
    mod.inspect_lattice("x: [...int]\n", 'x: [1, "bad"]\n'),
    "inspect_lattice open list tail conflict",
  );
  assert.equal(rListOpen.ok, true);
  const rowOpen1 = rListOpen.rows.find(
    (row) => JSON.stringify(row.path) === JSON.stringify(["x", "1"]),
  );
  assert.ok(rowOpen1, "missing ['x', '1'] open list row");
  assert.equal(rowOpen1.left, "int");
  assert.equal(rowOpen1.left_state, "constraint");
  assert.equal(rowOpen1.right, '"bad"');
  assert.equal(rowOpen1.right_state, "concrete");
  assert.equal(rowOpen1.unified_state, "conflict");

  // Open list tail with concrete scalar (`a: [...1]` vs `a: [2]`) MUST be "constraint", NEVER "concrete"!
  const rListTailLit = parse(
    mod.inspect_lattice("a: [...1]\n", "a: [2]\n"),
    "inspect_lattice open list tail literal conflict",
  );
  assert.equal(rListTailLit.ok, true);
  assert.equal(rListTailLit.unified_ok, false);
  const rowTailLit = rListTailLit.rows.find(
    (row) => JSON.stringify(row.path) === JSON.stringify(["a", "0"]),
  );
  assert.ok(rowTailLit, "missing ['a', '0'] open list tail literal row");
  assert.equal(rowTailLit.left, "1");
  assert.equal(rowTailLit.left_state, "constraint");
  assert.equal(rowTailLit.right, "2");
  assert.equal(rowTailLit.right_state, "concrete");
  assert.equal(rowTailLit.unified_state, "conflict");

  // Optional Bottom field (`a: { x?: _|_ }`) must NOT mark parent struct `a` as conflict.
  const rOptBottom = parse(
    mod.inspect_lattice("a: { x?: _|_ }\n", "a: 42\n"),
    "inspect_lattice optional bottom field",
  );
  assert.equal(rOptBottom.ok, true);
  const rowA = rOptBottom.rows.find(
    (row) => JSON.stringify(row.path) === JSON.stringify(["a"]),
  );
  assert.ok(rowA, "missing ['a'] row");
  assert.notEqual(rowA.left_state, "conflict");
  assert.equal(rowA.left_state, "constraint");
  assert.equal(rowA.right_state, "concrete");
  assert.equal(rowA.unified_state, "conflict");
}

// 7. import_json_schema_api & export_json_schema_api (round-trip vet accept/reject + fail-closed bytes)
{
  const schema2020 = JSON.stringify({
    $schema: "https://json-schema.org/draft/2020-12/schema",
    type: "object",
    additionalProperties: false,
    required: ["name", "port"],
    properties: {
      name: { type: "string", minLength: 3, pattern: "^[a-z][a-z0-9-]*$" },
      port: { type: "integer", minimum: 1, maximum: 65535 },
    },
  });
  const imp = parse(
    mod.import_json_schema_api(schema2020, "#Service"),
    "import_json_schema_api",
  );
  assert.equal(imp.ok, true);
  assert.ok(imp.cue.includes("#Service:"));

  // Round-trip vet: accept valid & reject invalid
  const vetOk = parse(
    mod.vet_data(imp.cue, '{"name":"billing-api","port":8080}', "json", "#Service"),
    "round-trip vet accept",
  );
  assert.equal(vetOk.ok, true);

  const vetBad = parse(
    mod.vet_data(imp.cue, '{"name":"X","port":70000}', "json", "#Service"),
    "round-trip vet reject",
  );
  assert.equal(vetBad.ok, false);
  assert.ok(vetBad.errors.length >= 2);

  // Export CUE -> JSON Schema Draft 2020-12
  const cueDef = `#App: {\n  name: string\n  port: int & >=1 & <=65535\n}\n`;
  const exp = parse(
    mod.export_json_schema_api(cueDef, "#App"),
    "export_json_schema_api",
  );
  assert.equal(exp.ok, true);
  const expObj = JSON.parse(exp.schema);
  assert.ok(String(expObj.$schema || "").includes("2020-12"));
  assert.ok(expObj.properties && expObj.properties.port);

  // Fail-closed on unsupported bytes type
  const expBytes = parse(
    mod.export_json_schema_api("#Raw: { blob: bytes }\n", "#Raw"),
    "export_json_schema_api fail-closed bytes",
  );
  assert.equal(expBytes.ok, false);
  assert.ok(expBytes.errors.length >= 1);
}

// 8. stress_preset (all 4 presets < 2s + guardrail_triggered + immediate valid follow-up)
{
  const cases = [
    ["disjunction_bomb", ["ResourceLimit"]],
    ["cycle_loop", ["CycleError"]],
    ["deep_nesting", ["SyntaxError", "ResourceLimit"]],
    ["regex_redos", ["RegexConflict"]],
  ];
  for (const [preset, allowedKinds] of cases) {
    const t0 = performance.now();
    const r = parse(mod.stress_preset(preset), `stress_preset(${preset})`);
    const elapsedMs = performance.now() - t0;
    assert.ok(
      elapsedMs < 2000,
      `stress_preset(${preset}) took ${elapsedMs.toFixed(1)}ms (>= 2000ms limit)`,
    );
    assert.equal(r.ok, false, `stress_preset(${preset}) must return ok: false`);
    assert.equal(r.preset, preset);
    assert.equal(r.guardrail_triggered, true);
    assert.ok(r.source.length > 0);
    assert.ok(r.errors.length >= 1);
    assert.ok(
      allowedKinds.includes(r.errors[0].kind),
      `stress_preset(${preset}) returned kind ${r.errors[0].kind}, expected one of ${allowedKinds.join(", ")}`,
    );

    // Immediately verify valid follow-up eval succeeds cleanly
    const follow = parse(
      mod.eval_cue("recovered: true\nvalue: 40 + 2\n", "", true),
      `follow-up after ${preset}`,
    );
    assert.equal(follow.ok, true);
    assert.match(follow.output, /value:\s*42/);
  }

  const unknown = parse(mod.stress_preset("does_not_exist"), "stress_preset unknown");
  assert.equal(unknown.ok, false);
  assert.equal(unknown.guardrail_triggered, false);
  assert.equal(unknown.errors[0].kind, "InvalidArg");
}

// 9. Upfront max_source_bytes guardrails on raw def_name / padded expr / format / preset_name
{
  const hugeDef = "#" + "a".repeat(1048586);
  const hugeExpr = "a" + " ".repeat(1048586);

  const rEval = parse(mod.eval_cue("a: 1", hugeExpr, true), "oversized padded expr");
  assert.equal(rEval.ok, false);
  assert.equal(rEval.errors[0].kind, "ResourceLimit");

  const rImp = parse(
    mod.import_json_schema_api('{"type":"integer"}', hugeDef),
    "oversized import def_name",
  );
  assert.equal(rImp.ok, false);
  assert.equal(rImp.errors[0].kind, "ResourceLimit");

  const rExpSchema = parse(
    mod.export_json_schema_api("#A: { a: int }", hugeDef),
    "oversized export_json_schema def_name",
  );
  assert.equal(rExpSchema.ok, false);
  assert.equal(rExpSchema.errors[0].kind, "ResourceLimit");

  const rVetDef = parse(
    mod.vet_data("a: 1", "{}", "json", hugeDef),
    "oversized vet def_name",
  );
  assert.equal(rVetDef.ok, false);
  assert.equal(rVetDef.errors[0].kind, "ResourceLimit");

  const rVetFmt = parse(
    mod.vet_data("a: 1", "{}", hugeDef, ""),
    "oversized vet data_format",
  );
  assert.equal(rVetFmt.ok, false);
  assert.equal(rVetFmt.errors[0].kind, "ResourceLimit");

  const rExpFmt = parse(
    mod.export_cue("a: 1", hugeDef, 2),
    "oversized export out_format",
  );
  assert.equal(rExpFmt.ok, false);
  assert.equal(rExpFmt.errors[0].kind, "ResourceLimit");

  const rawStress = mod.stress_preset(hugeDef);
  assert.ok(rawStress.length < 4096, "oversized preset_name must not be echoed verbatim");
  const rStress = parse(rawStress, "oversized stress preset_name");
  assert.equal(rStress.ok, false);
  assert.equal(rStress.guardrail_triggered, false);
  assert.equal(rStress.errors[0].kind, "ResourceLimit");

  // 750,000 NUL bytes (< max_source_bytes) must NOT expand into a 9 MB JSON error response.
  const nul750k = "\0".repeat(750000);
  const rawNulStress = mod.stress_preset(nul750k);
  assert.ok(
    Buffer.byteLength(rawNulStress, "utf8") < 4096,
    `750k NUL stress_preset response too large: ${Buffer.byteLength(rawNulStress, "utf8")} bytes`,
  );
  const rNulStress = parse(rawNulStress, "750k NUL stress_preset");
  assert.equal(rNulStress.ok, false);
  assert.ok(["InvalidArg", "ResourceLimit"].includes(rNulStress.errors[0].kind));
}

// 10. Worker client boot-error, crash-after-ready retry cap, timeout, and stale write-back behavioral tests
{
  const fs = await import("node:fs");
  const appPath = process.env.CUESMITH_APP_JS;
  assert.ok(appPath, "CUESMITH_APP_JS env var missing");
  const appSrc = fs.readFileSync(appPath, "utf8").replace(/\r\n/g, "\n");
  const startIdx = appSrc.indexOf("const MAX_AUTO_WORKER_RETRIES");
  const endIdx = appSrc.indexOf("// ============================================================================\n// DOM Helpers");
  assert.ok(startIdx >= 0 && endIdx > startIdx, "could not locate WorkerClient in app.js");
  const clientCode = appSrc.slice(startIdx, endIdx);

  function createFakeClock() {
    let now = 0;
    let nextTimerId = 1;
    const timers = new Map();
    return {
      setTimeout(fn, delay = 0) {
        const id = nextTimerId++;
        timers.set(id, { id, fn, runAt: now + Math.max(0, Number(delay) || 0) });
        return id;
      },
      clearTimeout(id) {
        timers.delete(id);
      },
      advance(ms) {
        const target = now + ms;
        while (true) {
          let earliest = null;
          for (const t of timers.values()) {
            if (t.runAt <= target && (!earliest || t.runAt < earliest.runAt)) {
              earliest = t;
            }
          }
          if (!earliest) {
            break;
          }
          timers.delete(earliest.id);
          now = earliest.runAt;
          earliest.fn();
        }
        now = target;
      },
      pendingCount() {
        return timers.size;
      },
    };
  }

  // 10a. Worker client pre-ready error + crash-right-after-ready retry cap + real-response reset
  {
    const clock = createFakeClock();
    let spawnCount = 0;
    let lastWorker = null;
    class FakeWorker {
      constructor() {
        spawnCount += 1;
        this.listeners = new Map();
        this.terminated = false;
        this.posted = [];
        lastWorker = this;
      }
      addEventListener(type, fn) {
        if (!this.listeners.has(type)) this.listeners.set(type, []);
        this.listeners.get(type).push(fn);
      }
      emit(type, ev) {
        for (const fn of this.listeners.get(type) || []) fn(ev);
      }
      postMessage(msg) {
        this.posted.push(msg);
      }
      terminate() {
        this.terminated = true;
      }
    }

    const statuses = [];
    const makeClient = new Function(
      "Worker",
      "WATCHDOG_TIMEOUT_MS",
      "setTimeout",
      "clearTimeout",
      `${clientCode}\nreturn typeof StudioWorkerClient === "function" ? StudioWorkerClient : PlaygroundWorkerClient;`,
    );
    const ClientClass = makeClient(FakeWorker, 5000, clock.setTimeout, clock.clearTimeout);
    const client = new ClientClass((kind, text) => statuses.push({ kind, text }));
    assert.equal(spawnCount, 1);

    // Trigger pre-ready load error -> must NOT auto-respawn, must remain in err state
    lastWorker.emit("error", { message: "Module not found", preventDefault() {} });
    assert.equal(spawnCount, 1, "pre-ready load error must not auto-respawn");
    assert.equal(client.worker, null);
    assert.equal(client.failed, true);
    assert.equal(statuses[statuses.length - 1].kind, "err");

    // Subsequent call while failed must NOT respawn or overwrite err status
    const callRes = await client.call("vet", "eval_cue", { source: "a: 1" });
    assert.equal(spawnCount, 1, "call() while failed must not respawn");
    assert.equal(callRes.result.ok, false);
    assert.equal(callRes.timedOut, false);
    assert.equal(statuses[statuses.length - 1].kind, "err");

    // Manual restart() resets failed state, then test crash-right-after-ready loop:
    // "ready" alone must NOT reset consecutiveErrors, so crashes hit MAX_AUTO_WORKER_RETRIES (2).
    client.restart();
    assert.equal(spawnCount, 2);
    assert.equal(client.failed, false);

    // Crash #1 after ready -> retry #1 scheduled (consecutiveErrors = 1)
    lastWorker.emit("message", { data: { type: "ready" } });
    assert.equal(client.ready, true);
    lastWorker.emit("error", { message: "crash 1", preventDefault() {} });
    assert.equal(client.failed, false);
    assert.equal(client.consecutiveErrors, 1);
    clock.advance(600);
    assert.equal(spawnCount, 3, "retry #1 should spawn");

    // Crash #2 right after ready -> consecutiveErrors must NOT have been reset by "ready"!
    lastWorker.emit("message", { data: { type: "ready" } });
    assert.equal(client.consecutiveErrors, 1, "ready must not reset consecutiveErrors");
    lastWorker.emit("error", { message: "crash 2", preventDefault() {} });
    assert.equal(client.failed, false);
    assert.equal(client.consecutiveErrors, 2);
    clock.advance(1100);
    assert.equal(spawnCount, 4, "retry #2 should spawn");

    // Crash #3 right after ready -> exceeds MAX_AUTO_WORKER_RETRIES (2) -> fatal failed state!
    lastWorker.emit("message", { data: { type: "ready" } });
    assert.equal(client.consecutiveErrors, 2);
    lastWorker.emit("error", { message: "crash 3", preventDefault() {} });
    assert.equal(client.failed, true, "3rd consecutive crash-after-ready must stop retrying");
    assert.equal(client.worker, null);
    clock.advance(5000);
    assert.equal(spawnCount, 4, "no further auto-respawns after retry cap");

    // Verify a real request response DOES reset consecutiveErrors back to 0.
    client.restart();
    assert.equal(spawnCount, 5);
    lastWorker.emit("message", { data: { type: "ready" } });
    lastWorker.emit("error", { message: "transient crash", preventDefault() {} });
    assert.equal(client.consecutiveErrors, 1);
    clock.advance(600);
    assert.equal(spawnCount, 6);
    lastWorker.emit("message", { data: { type: "ready" } });
    const okProm = client.call("vet", "eval_cue", { source: "a: 1" });
    const reqId = lastWorker.posted[0].id;
    lastWorker.emit("message", {
      data: { id: reqId, action: "eval_cue", result: { ok: true, output: "a: 1\n" }, durationMs: 1 },
    });
    const okResp = await okProm;
    assert.equal(okResp.result.ok, true);
    assert.equal(okResp.timedOut, false);
    assert.equal(okResp.interrupted, false);
    assert.equal(client.consecutiveErrors, 0, "real request response must reset consecutiveErrors");

    // Per-request watchdog timeout attribution: ONLY the timed-out request gets
    // timedOut: true; sibling queued/in-flight requests get interrupted: true.
    const slowReqProm = client.call("vet", "vet_data", { schema: "a: 1" }, 5000);
    clock.advance(1000);
    const peerReqProm = client.call("lattice", "inspect_lattice", { left: "a: 1", right: "b: 2" }, 5000);
    clock.advance(4000);
    const [slowResp, peerResp] = await Promise.all([slowReqProm, peerReqProm]);
    assert.equal(slowResp.timedOut, true, "timed-out request must have timedOut: true");
    assert.equal(slowResp.interrupted, false, "timed-out request must have interrupted: false");
    assert.equal(slowResp.cancelled, false, "timed-out request must have cancelled: false");
    assert.equal(peerResp.timedOut, false, "sibling queued request must NOT be blamed for timeout");
    assert.equal(peerResp.interrupted, true, "sibling queued request must have interrupted: true");
    assert.equal(peerResp.cancelled, false, "sibling queued request must have cancelled: false");
    assert.equal(peerResp.message, "Request interrupted by worker restart");

    client.terminate("done");
  }

  // 10b. Full app.js behavioral tests against mock DOM:
  //      - Stale format_cue / import_json_schema / export_json_schema write-back rejection
  //      - Watchdog timeout transitioning Schema / Vet / Lattice / Format / Stress panels out of "…"-states
  {
    const clock = createFakeClock();
    const elements = new Map();

    class FakeClassList {
      constructor(el) {
        this.el = el;
        this.set = new Set();
      }
      add(...cls) {
        for (const c of cls) this.set.add(c);
        this.el._className = [...this.set].join(" ");
      }
      remove(...cls) {
        for (const c of cls) this.set.delete(c);
        this.el._className = [...this.set].join(" ");
      }
      toggle(c, force) {
        const shouldHave = force === undefined ? !this.set.has(c) : Boolean(force);
        if (shouldHave) this.set.add(c);
        else this.set.delete(c);
        this.el._className = [...this.set].join(" ");
      }
      contains(c) {
        return this.set.has(c);
      }
    }

    class FakeElement {
      constructor(tag, id = "") {
        this.tagName = tag.toUpperCase();
        this.id = id;
        this.value = "";
        this.checked = false;
        this.hidden = false;
        this.disabled = false;
        this.selectionStart = 0;
        this.selectionEnd = 0;
        this.scrollTop = 0;
        this.scrollLeft = 0;
        this.clientWidth = 640;
        this.clientHeight = 500;
        this._textContent = "";
        this._className = "";
        this.classList = new FakeClassList(this);
        this.dataset = {};
        this.style = {};
        this.attributes = new Map();
        this.children = [];
        this.listeners = new Map();
      }
      focus() {
        fakeDocument.activeElement = this;
      }
      select() {
        this.selectionStart = 0;
        this.selectionEnd = String(this.value || "").length;
      }
      setSelectionRange(start, end) {
        this.selectionStart = Number(start) || 0;
        this.selectionEnd = Number(end) || 0;
      }
      get className() {
        return this._className;
      }
      set className(val) {
        this._className = String(val || "");
        this.classList.set = new Set(this._className.split(/\s+/).filter(Boolean));
      }
      get textContent() {
        if (this.children.length > 0) {
          return this.children.map((c) => c.textContent).join(" ");
        }
        return this._textContent;
      }
      set textContent(val) {
        this._textContent = String(val ?? "");
        this.children = [];
      }
      get childElementCount() {
        return this.children.length;
      }
      append(...nodes) {
        for (const n of nodes) {
          if (n && Array.isArray(n._fragChildren)) {
            this.children.push(...n._fragChildren);
          } else {
            this.children.push(n);
          }
        }
      }
      appendChild(node) {
        if (node && Array.isArray(node._fragChildren)) {
          this.children.push(...node._fragChildren);
          return node;
        }
        this.children.push(node);
        return node;
      }
      replaceChildren(...nodes) {
        this.children = [];
        this.append(...nodes);
      }
      setAttribute(k, v) {
        const s = String(v);
        this.attributes.set(k, s);
        if (k === "class") {
          this.className = s;
        }
      }
      getAttribute(k) {
        return this.attributes.has(k) ? this.attributes.get(k) : null;
      }
      addEventListener(type, fn) {
        if (!this.listeners.has(type)) this.listeners.set(type, []);
        this.listeners.get(type).push(fn);
      }
      dispatch(type, ev = {}) {
        for (const fn of this.listeners.get(type) || []) fn(ev);
      }
    }

    const tabBtns = ["ide", "compat", "vet", "lattice", "schema"].map((view) => {
      const btn = new FakeElement("button", `tab-${view}`);
      btn.dataset.view = view;
      if (view === "ide") {
        btn.classList.add("active");
      }
      elements.set(btn.id, btn);
      return btn;
    });
    const stressBtns = ["disjunction_bomb", "cycle_loop", "deep_nesting", "regex_redos"].map(
      (preset) => {
        const btn = new FakeElement("button", `btn-stress-${preset}`);
        btn.dataset.stress = preset;
        elements.set(btn.id, btn);
        return btn;
      },
    );

    const fakeDocument = {
      activeElement: null,
      getElementById(id) {
        if (!elements.has(id)) {
          elements.set(id, new FakeElement("div", id));
        }
        return elements.get(id);
      },
      querySelectorAll(sel) {
        if (sel === ".tab-btn") return tabBtns;
        if (sel === "[data-stress]") return stressBtns;
        if (sel === "[data-i18n]") {
          return [...elements.values()].filter((el) => el.attributes.has("data-i18n"));
        }
        if (sel === "[data-i18n-placeholder]") {
          return [...elements.values()].filter((el) => el.attributes.has("data-i18n-placeholder"));
        }
        if (sel === "[data-i18n-title]") {
          return [...elements.values()].filter((el) => el.attributes.has("data-i18n-title"));
        }
        if (sel === ".status-pill") {
          return [...elements.values()].filter((el) => el.classList.contains("status-pill"));
        }
        return [];
      },
      createElement(tag) {
        return new FakeElement(tag);
      },
      createDocumentFragment() {
        return {
          nodeType: 11,
          _fragChildren: [],
          appendChild(node) {
            this._fragChildren.push(node);
            return node;
          },
          append(...nodes) {
            for (const n of nodes) this._fragChildren.push(n);
          },
        };
      },
      createTextNode(text) {
        return { nodeType: 3, textContent: String(text ?? "") };
      },
      createElementNS(_ns, tag) {
        return new FakeElement(tag);
      },
    };

    // Pre-seed default select/input/panel classes matching index.html
    fakeDocument.getElementById("panel-ide").classList.add("active");
    fakeDocument.getElementById("ide-preset").value = "multi_pkg";
    fakeDocument.getElementById("btn-ide-apply-trim").disabled = true;
    fakeDocument.getElementById("ide-graph-stdlib").checked = false;
    fakeDocument.getElementById("btn-ide-graph-copy").disabled = true;
    fakeDocument.getElementById("ide-graph-output-pre").hidden = true;
    fakeDocument.getElementById("compat-preset").value = "openapi_breaking";
    fakeDocument.getElementById("compat-old-format").value = "openapi";
    fakeDocument.getElementById("compat-new-format").value = "openapi";
    fakeDocument.getElementById("compat-def-name").value = "";
    fakeDocument.getElementById("btn-compat-copy").disabled = true;
    fakeDocument.getElementById("vet-preset").value = "k8s";
    fakeDocument.getElementById("vet-data-format").value = "json";
    fakeDocument.getElementById("vet-export-format").value = "json";
    fakeDocument.getElementById("vet-indent").value = "2";
    fakeDocument.getElementById("lattice-preset").value = "overlay";
    fakeDocument.getElementById("schema-def-name").value = "#ServiceManifest";

    let activeWorker = null;
    const postedRequests = [];
    class ControllerFakeWorker {
      constructor() {
        this.listeners = new Map();
        this.terminated = false;
        activeWorker = this;
      }
      addEventListener(type, fn) {
        if (!this.listeners.has(type)) this.listeners.set(type, []);
        this.listeners.get(type).push(fn);
      }
      emit(type, ev) {
        for (const fn of this.listeners.get(type) || []) fn(ev);
      }
      postMessage(msg) {
        postedRequests.push({ worker: this, msg });
      }
      terminate() {
        this.terminated = true;
      }
    }

    const flushMicrotasks = async () => {
      for (let i = 0; i < 6; i++) {
        await Promise.resolve();
      }
    };

    const copiedTexts = [];
    const fakeNavigator = {
      clipboard: {
        writeText(text) {
          copiedTexts.push(text);
          return Promise.resolve();
        },
      },
    };

    const runApp = new Function(
      "document",
      "navigator",
      "Worker",
      "requestAnimationFrame",
      "setTimeout",
      "clearTimeout",
      appSrc,
    );
    runApp(
      fakeDocument,
      fakeNavigator,
      ControllerFakeWorker,
      () => {},
      clock.setTimeout,
      clock.clearTimeout,
    );

    activeWorker.emit("message", { data: { type: "ready" } });

    // Drain initial boot requests cleanly
    const respondLast = (action, result) => {
      for (let i = postedRequests.length - 1; i >= 0; i--) {
        const entry = postedRequests[i];
        if (entry.msg.action === action && !entry.replied && !entry.worker.terminated) {
          entry.replied = true;
          entry.worker.emit("message", {
            data: { id: entry.msg.id, action, result, durationMs: 2 },
          });
          return entry.msg.id;
        }
      }
      throw new Error(`No pending request found for action ${action}`);
    };

    respondLast("vet_data", { ok: true, cue: "ok: true\n", json: '{"ok":true}' });
    respondLast("inspect_lattice", {
      ok: true,
      unified_ok: true,
      unified_output: "ok: true\n",
      left_errors: [],
      right_errors: [],
      unified_errors: [],
      rows: [],
    });
    respondLast("import_json_schema", { ok: true, cue: "#ServiceManifest: {}\n" });
    respondLast("dep_graph_workspace", {
      ok: true,
      format: "json",
      graph: {
        module: "example.com/studio@v0",
        root: "example.com/studio/app",
        nodes: [
          {
            id: "example.com/studio/app",
            label: "example.com/studio/app",
            pkg_name: "app",
            is_root: true,
            is_stdlib: false,
            file_count: 1,
          },
          {
            id: "example.com/studio/schema",
            label: "example.com/studio/schema",
            pkg_name: "schema",
            is_root: false,
            is_stdlib: false,
            file_count: 1,
          },
        ],
        edges: [
          {
            from: "example.com/studio/app",
            to: "example.com/studio/schema",
            is_stdlib: false,
          },
        ],
      },
      node_files: {
        "example.com/studio/app": "/workspace/app/main.cue",
        "example.com/studio/schema": "/workspace/schema/service.cue",
      },
    });

    const findLastPending = (action) => {
      for (let i = postedRequests.length - 1; i >= 0; i--) {
        const entry = postedRequests[i];
        if (entry.msg.action === action && !entry.replied && !entry.worker.terminated) {
          return entry;
        }
      }
      return null;
    };

    const respondLastLsp = (handler) => {
      const entry = findLastPending("lsp_handle_message");
      assert.ok(entry, "No pending lsp_handle_message request found");
      entry.replied = true;
      const req = JSON.parse(entry.msg.payload.jsonMsg);
      const msgs = handler(req);
      const encoded = (Array.isArray(msgs) ? msgs : msgs ? [msgs] : []).map((m) =>
        typeof m === "string" ? m : JSON.stringify(m),
      );
      entry.worker.emit("message", {
        data: {
          id: entry.msg.id,
          action: "lsp_handle_message",
          result: { ok: true, messages: encoded, should_exit: false, exit_code: 1 },
          durationMs: 2,
        },
      });
      return req;
    };

    const drainIdeLspBootstrap = async (diagsByUri = {}) => {
      respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 4 });
      await flushMicrotasks();
      let safety = 0;
      while (findLastPending("lsp_handle_message")) {
        safety += 1;
        assert.ok(safety <= 20, "unexpected loop while draining IDE LSP bootstrap");
        respondLastLsp((req) => {
          if (req.method === "initialize") {
            return { jsonrpc: "2.0", id: req.id, result: { capabilities: {} } };
          }
          if (req.method === "initialized") {
            return [];
          }
          if (req.method === "textDocument/didOpen") {
            const uri = req.params.textDocument.uri;
            return {
              jsonrpc: "2.0",
              method: "textDocument/publishDiagnostics",
              params: { uri, diagnostics: diagsByUri[uri] || [] },
            };
          }
          if (req.method === "textDocument/documentSymbol") {
            return {
              jsonrpc: "2.0",
              id: req.id,
              result: [
                {
                  name: "prod",
                  detail: "field",
                  kind: 23,
                  range: { start: { line: 9, character: 0 }, end: { line: 10, character: 1 } },
                  selectionRange: { start: { line: 9, character: 0 }, end: { line: 9, character: 4 } },
                },
              ],
            };
          }
          throw new Error(`Unexpected LSP bootstrap method: ${req.method}`);
        });
        await flushMicrotasks();
      }
    };

    // Drain initial IDE LSP bootstrap + Compat initial run cleanly
    await drainIdeLspBootstrap();
    tabBtns[1].dispatch("click"); // switch to Compat once to verify initial diff_schemas drain
    respondLast("diff_schemas", {
      ok: true,
      compatible: false,
      breaking_count: 1,
      compatible_count: 1,
      info_count: 0,
      changes: [
        {
          severity: "breaking",
          kind: "RequiredFieldAdded",
          path: ["Order", "currency"],
          old_repr: "absent",
          new_repr: "string",
          message: "initial boot compat check",
        },
      ],
      text: "initial compat text",
      markdown: "## CueSmith Schema Compatibility Report\n\n**Status:** ❌ BREAKING\n",
      sarif: '{"version":"2.1.0","runs":[]}',
    });
    await flushMicrotasks();
    assert.equal(fakeDocument.getElementById("compat-status-pill").textContent, "BREAKING (1)");
    tabBtns[0].dispatch("click");
    await flushMicrotasks();

    // (1) Stale format_cue write-back in Live vet must be dropped when user edits before reply.
    const vetSchemaEl = fakeDocument.getElementById("vet-schema-editor");
    vetSchemaEl.value = "a:1";
    vetSchemaEl.dispatch("input");
    fakeDocument.getElementById("btn-vet-format").dispatch("click");
    // User types newer input before format_cue finishes!
    vetSchemaEl.value = "a: 999 // user newest edit";
    vetSchemaEl.dispatch("input");
    respondLast("format_cue", { ok: true, output: "a: 1\n" });
    await flushMicrotasks();
    assert.equal(
      vetSchemaEl.value,
      "a: 999 // user newest edit",
      "stale format_cue write-back must not overwrite newer vet schema input",
    );

    // (2) Stale import_json_schema write-back must be dropped when source OR target changes!
    const schemaJsonEl = fakeDocument.getElementById("schema-json-editor");
    const schemaCueEl = fakeDocument.getElementById("schema-cue-editor");
    const schemaStatusEl = fakeDocument.getElementById("schema-status-pill");
    const schemaErrorsWrapEl = fakeDocument.getElementById("schema-errors-wrap");
    const schemaErrorsBodyEl = fakeDocument.getElementById("schema-errors-body");

    // 2a. Source edited while importing
    schemaCueEl.value = "#KeepCue: { keep: 1 }\n";
    schemaCueEl.dispatch("input");
    fakeDocument.getElementById("btn-import-schema").dispatch("click");
    assert.equal(schemaStatusEl.textContent, "Importing…");
    schemaJsonEl.value = '{"type":"number"}';
    schemaJsonEl.dispatch("input");
    respondLast("import_json_schema", { ok: true, cue: "#StaleImport: {}\n" });
    await flushMicrotasks();
    assert.equal(
      schemaCueEl.value,
      "#KeepCue: { keep: 1 }\n",
      "stale import_json_schema must not overwrite target when source changed",
    );
    assert.notEqual(
      schemaStatusEl.textContent,
      "Importing…",
      "stale discarded import must not leave status stuck on Importing…",
    );

    // 2b. Target edited while importing
    fakeDocument.getElementById("btn-import-schema").dispatch("click");
    schemaCueEl.value = "#UserTypedCue: { v: 2 }\n";
    schemaCueEl.dispatch("input");
    respondLast("import_json_schema", { ok: true, cue: "#StaleImport2: {}\n" });
    await flushMicrotasks();
    assert.equal(
      schemaCueEl.value,
      "#UserTypedCue: { v: 2 }\n",
      "stale import_json_schema must not overwrite newer target editor edits",
    );

    // 2c. Stale export_json_schema write-back must be dropped when target changed
    fakeDocument.getElementById("btn-export-schema").dispatch("click");
    schemaJsonEl.value = '{"userNewest": true}';
    schemaJsonEl.dispatch("input");
    respondLast("export_json_schema", { ok: true, schema: '{"staleExport": true}' });
    await flushMicrotasks();
    assert.equal(
      schemaJsonEl.value,
      '{"userNewest": true}',
      "stale export_json_schema must not overwrite newer JSON schema edits",
    );

    // 2d. Stale import_json_schema & export_json_schema write-backs must be dropped
    //     when schema-def-name changes from #Old -> #New mid-flight!
    const schemaDefNameEl = fakeDocument.getElementById("schema-def-name");
    schemaDefNameEl.value = "#Old";
    schemaDefNameEl.dispatch("input");
    schemaCueEl.value = "#OriginalCue: { keep: 1 }\n";
    schemaCueEl.dispatch("input");
    fakeDocument.getElementById("btn-import-schema").dispatch("click");
    assert.equal(schemaStatusEl.textContent, "Importing…");
    // User changes defName from #Old -> #New while import is in flight
    schemaDefNameEl.value = "#New";
    schemaDefNameEl.dispatch("input");
    respondLast("import_json_schema", { ok: true, cue: "#Old: { stale: true }\n" });
    await flushMicrotasks();
    assert.equal(
      schemaCueEl.value,
      "#OriginalCue: { keep: 1 }\n",
      "stale import_json_schema must not write back #Old CUE after defName changed to #New",
    );
    assert.equal(schemaStatusEl.textContent, "Stale (discarded)");

    // Same for export_json_schema when defName changes #Old -> #New mid-flight
    schemaDefNameEl.value = "#Old";
    schemaDefNameEl.dispatch("input");
    schemaJsonEl.value = '{"keepJson": true}';
    schemaJsonEl.dispatch("input");
    fakeDocument.getElementById("btn-export-schema").dispatch("click");
    assert.equal(schemaStatusEl.textContent, "Exporting…");
    schemaDefNameEl.value = "#New";
    schemaDefNameEl.dispatch("input");
    respondLast("export_json_schema", { ok: true, schema: '{"title":"StaleOld"}' });
    await flushMicrotasks();
    assert.equal(
      schemaJsonEl.value,
      '{"keepJson": true}',
      "stale export_json_schema must not write back #Old schema after defName changed to #New",
    );
    assert.equal(schemaStatusEl.textContent, "Stale (discarded)");

    // 2e. Non-stale import_json_schema still writes back cleanly
    fakeDocument.getElementById("btn-import-schema").dispatch("click");
    respondLast("import_json_schema", { ok: true, cue: "#FreshImport: { ok: true }\n" });
    await flushMicrotasks();
    assert.equal(schemaCueEl.value, "#FreshImport: { ok: true }\n");
    assert.equal(schemaStatusEl.textContent, "Imported → CUE");

    // (3) Watchdog timeout must transition Schema panel OUT of "Importing…" into timeout error!
    fakeDocument.getElementById("btn-import-schema").dispatch("click");
    assert.equal(schemaStatusEl.textContent, "Importing…");
    clock.advance(8500);
    await flushMicrotasks();
    assert.notEqual(
      schemaStatusEl.textContent,
      "Importing…",
      "watchdog timeout must never leave schema panel stuck on Importing…",
    );
    assert.match(schemaStatusEl.textContent, /Timed Out/i);
    assert.ok(schemaStatusEl.classList.contains("status-err"));
    assert.equal(schemaErrorsWrapEl.classList.contains("hidden"), false);
    assert.match(schemaErrorsBodyEl.textContent, /timed out/i);

    // Also verify Export JSON Schema, Live vet, Lattice, Format, and Stress Lab on watchdog timeout!
    activeWorker.emit("message", { data: { type: "ready" } });
    fakeDocument.getElementById("btn-export-schema").dispatch("click");
    assert.equal(schemaStatusEl.textContent, "Exporting…");
    clock.advance(8500);
    await flushMicrotasks();
    assert.match(schemaStatusEl.textContent, /Timed Out/i);

    const vetStatusEl = fakeDocument.getElementById("vet-status-pill");
    fakeDocument.getElementById("btn-vet-run").dispatch("click");
    assert.equal(vetStatusEl.textContent, "Validating…");
    clock.advance(8500);
    await flushMicrotasks();
    assert.match(vetStatusEl.textContent, /Timed Out/i);

    const latticeSummaryEl = fakeDocument.getElementById("lattice-summary-pill");
    fakeDocument.getElementById("btn-lattice-run").dispatch("click");
    assert.equal(latticeSummaryEl.textContent, "Inspecting…");
    clock.advance(8500);
    await flushMicrotasks();
    assert.match(latticeSummaryEl.textContent, /Timed Out/i);

    const stressStatusEl = fakeDocument.getElementById("stress-status-pill");
    stressBtns[0].dispatch("click");
    assert.match(stressStatusEl.textContent, /Running/);
    clock.advance(8500);
    await flushMicrotasks();
    assert.match(stressStatusEl.textContent, /Timed Out/i);
    assert.match(fakeDocument.getElementById("stress-guardrail").textContent, /Timeout/i);

    // (4) Concurrent panel requests when one request hits watchdog:
    //     ONLY the timed-out panel reports Timed Out; sibling panels transition cleanly
    //     to "Interrupted" AND clear stale previous-run output so it cannot be copied!
    activeWorker.emit("message", { data: { type: "ready" } });

    // Seed both Vet and Lattice panels with valid prior outputs and verify Copy works before interrupt.
    const vetOutputPreEl = fakeDocument.getElementById("vet-output-pre");
    const vetCopyBtnEl = fakeDocument.getElementById("btn-vet-copy");
    const vetErrorsWrapEl = fakeDocument.getElementById("vet-errors-wrap");
    const vetErrorsBodyEl = fakeDocument.getElementById("vet-errors-body");
    const latticeUnifiedPreEl = fakeDocument.getElementById("lattice-unified-pre");
    const latticeRowsBodyEl = fakeDocument.getElementById("lattice-rows-body");
    const latticeCopyBtnEl = fakeDocument.getElementById("btn-lattice-copy");
    const latticeErrorsWrapEl = fakeDocument.getElementById("lattice-errors-wrap");
    const latticeErrorsBodyEl = fakeDocument.getElementById("lattice-errors-body");

    fakeDocument.getElementById("btn-vet-run").dispatch("click");
    respondLast("vet_data", { ok: true, cue: "stale_vet: 1\n", json: '{"stale_vet":1}' });
    fakeDocument.getElementById("btn-lattice-run").dispatch("click");
    respondLast("inspect_lattice", {
      ok: true,
      unified_ok: true,
      unified_output: "stale_lattice: 1\n",
      left_errors: [],
      right_errors: [],
      unified_errors: [],
      rows: [
        {
          path: ["a"],
          left: "1",
          right: "1",
          unified: "1",
          left_state: "concrete",
          right_state: "concrete",
          unified_state: "concrete",
          converged: true,
          errors: [],
        },
      ],
    });
    await flushMicrotasks();

    assert.equal(vetOutputPreEl.textContent, '{"stale_vet":1}');
    assert.equal(vetCopyBtnEl.disabled, false);
    assert.equal(latticeUnifiedPreEl.textContent, "stale_lattice: 1\n");
    assert.equal(latticeRowsBodyEl.childElementCount, 1);
    assert.equal(latticeCopyBtnEl.disabled, false);

    // 4a. Vet times out while Lattice + Schema are in flight -> Lattice interrupted clears stale output & blocks Copy.
    fakeDocument.getElementById("btn-vet-run").dispatch("click");
    assert.equal(vetStatusEl.textContent, "Validating…");
    clock.advance(2000);
    fakeDocument.getElementById("btn-lattice-run").dispatch("click");
    fakeDocument.getElementById("btn-import-schema").dispatch("click");
    assert.equal(latticeSummaryEl.textContent, "Inspecting…");
    assert.equal(schemaStatusEl.textContent, "Importing…");
    clock.advance(6500);
    await flushMicrotasks();
    assert.match(vetStatusEl.textContent, /Timed Out/i);
    assert.ok(vetStatusEl.classList.contains("status-err"));
    assert.equal(latticeSummaryEl.textContent, "Interrupted");
    assert.ok(latticeSummaryEl.classList.contains("status-warn"));
    assert.equal(
      latticeUnifiedPreEl.textContent,
      "",
      "interrupted Lattice panel must clear stale unified output",
    );
    assert.equal(
      latticeRowsBodyEl.childElementCount,
      0,
      "interrupted Lattice panel must clear stale rows",
    );
    assert.equal(latticeCopyBtnEl.disabled, true, "interrupted Lattice copy button must be disabled");
    assert.equal(latticeErrorsWrapEl.classList.contains("hidden"), false);
    assert.match(latticeErrorsBodyEl.textContent, /interrupted/i);
    const copiedBeforeLatticeClick = copiedTexts.length;
    latticeCopyBtnEl.dispatch("click");
    assert.equal(
      copiedTexts.length,
      copiedBeforeLatticeClick,
      "clicking Copy after interrupted Lattice must not copy stale output",
    );
    assert.equal(schemaStatusEl.textContent, "Interrupted");
    assert.ok(schemaStatusEl.classList.contains("status-warn"));

    // 4b. Re-seed Vet with output, then Lattice times out while Vet is in flight -> Vet interrupted clears stale output & blocks Copy.
    activeWorker.emit("message", { data: { type: "ready" } });
    fakeDocument.getElementById("btn-vet-run").dispatch("click");
    respondLast("vet_data", { ok: true, cue: "prior_vet: 42\n", json: '{"prior_vet":42}' });
    await flushMicrotasks();
    assert.equal(vetOutputPreEl.textContent, '{"prior_vet":42}');
    assert.equal(vetCopyBtnEl.disabled, false);

    fakeDocument.getElementById("btn-lattice-run").dispatch("click");
    assert.equal(latticeSummaryEl.textContent, "Inspecting…");
    clock.advance(2000);
    fakeDocument.getElementById("btn-vet-run").dispatch("click");
    assert.equal(vetStatusEl.textContent, "Validating…");
    clock.advance(6500);
    await flushMicrotasks();
    assert.match(latticeSummaryEl.textContent, /Timed Out/i);
    assert.equal(vetStatusEl.textContent, "Interrupted");
    assert.ok(vetStatusEl.classList.contains("status-warn"));
    assert.equal(
      vetOutputPreEl.textContent,
      "",
      "interrupted Live vet panel must clear stale export output",
    );
    assert.equal(vetCopyBtnEl.disabled, true, "interrupted Live vet copy button must be disabled");
    assert.equal(vetErrorsWrapEl.classList.contains("hidden"), false);
    assert.match(vetErrorsBodyEl.textContent, /interrupted/i);
    const copiedBeforeVetClick = copiedTexts.length;
    vetCopyBtnEl.dispatch("click");
    assert.equal(
      copiedTexts.length,
      copiedBeforeVetClick,
      "clicking Copy after interrupted Live vet must not copy stale output",
    );

    // 4c. Fresh subsequent run restores output and re-enables Copy cleanly.
    activeWorker.emit("message", { data: { type: "ready" } });
    fakeDocument.getElementById("btn-vet-run").dispatch("click");
    respondLast("vet_data", { ok: true, cue: "fresh: 99\n", json: '{"fresh":99}' });
    await flushMicrotasks();
    assert.equal(vetOutputPreEl.textContent, '{"fresh":99}');
    assert.equal(vetCopyBtnEl.disabled, false);
    vetCopyBtnEl.dispatch("click");
    assert.equal(copiedTexts[copiedTexts.length - 1], '{"fresh":99}');

    // (5) Multi-File IDE LSP flow + cross-tab definition jump + Trim Proof +
    //     stale format/trim/diff_schemas write-back rejection.
    const ideFileTabsEl = fakeDocument.getElementById("ide-file-tabs");
    const ideActivePathEl = fakeDocument.getElementById("ide-active-path");
    const ideCursorPosEl = fakeDocument.getElementById("ide-cursor-pos");
    const ideEditorEl = fakeDocument.getElementById("ide-editor");
    const ideStatusEl = fakeDocument.getElementById("ide-status-pill");
    const ideDiagnosticsBodyEl = fakeDocument.getElementById("ide-diagnostics-body");
    const ideSymbolsListEl = fakeDocument.getElementById("ide-symbols-list");
    const ideInspectorOutputEl = fakeDocument.getElementById("ide-inspector-output");
    const ideProofBadgeEl = fakeDocument.getElementById("ide-proof-badge");
    const ideTrimDiffPreEl = fakeDocument.getElementById("ide-trim-diff-pre");
    const ideApplyTrimBtnEl = fakeDocument.getElementById("btn-ide-apply-trim");

    // 5a. Reset workspace on the post-restart worker -> auto-syncs LSP cleanly
    fakeDocument.getElementById("btn-ide-reset").dispatch("click");
    await drainIdeLspBootstrap();
    if (findLastPending("dep_graph_workspace")) {
      respondLast("dep_graph_workspace", {
        ok: true,
        format: "json",
        graph: { module: "example.com/studio@v0", root: "example.com/studio/app", nodes: [], edges: [] },
        node_files: {},
      });
      await flushMicrotasks();
    }
    assert.equal(ideFileTabsEl.childElementCount, 4, "multi_pkg workspace must render 4 file tabs");
    assert.equal(ideActivePathEl.textContent, "/workspace/app/main.cue");
    assert.equal(ideStatusEl.textContent, "LSP Ready (0 err)");
    assert.ok(ideSymbolsListEl.childElementCount >= 1);

    // 5b. Live didChange -> publishDiagnostics marks tab & table; valid edit clears it
    ideEditorEl.value += "\n// edited\n";
    ideEditorEl.dispatch("input");
    clock.advance(200);
    await flushMicrotasks();
    const changeReq = respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/didChange");
      return {
        jsonrpc: "2.0",
        method: "textDocument/publishDiagnostics",
        params: {
          uri: "file:///workspace/app/main.cue",
          diagnostics: [
            {
              range: { start: { line: 9, character: 1 }, end: { line: 9, character: 10 } },
              severity: 1,
              source: "cuesmith",
              message: "port conflict",
            },
          ],
        },
      };
    });
    assert.equal(changeReq.method, "textDocument/didChange");
    await flushMicrotasks();
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/documentSymbol");
      return { jsonrpc: "2.0", id: req.id, result: [] };
    });
    await flushMicrotasks();
    assert.equal(ideStatusEl.textContent, "1 Diagnostic");
    assert.equal(ideDiagnosticsBodyEl.childElementCount, 1);
    assert.ok(
      ideFileTabsEl.children.some((b) => b.classList.contains("has-error")),
      "file tab with diagnostic must get has-error class",
    );

    // 5c. Cross-tab textDocument/definition jump from app/main.cue into schema/service.cue
    fakeDocument.getElementById("btn-ide-definition").dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/definition");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: [
          {
            uri: "file:///workspace/schema/service.cue",
            range: { start: { line: 5, character: 0 }, end: { line: 5, character: 8 } },
          },
        ],
      };
    });
    await flushMicrotasks();
    // Jumping to a new file triggers refreshActiveSymbols()
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/documentSymbol");
      assert.equal(req.params.textDocument.uri, "file:///workspace/schema/service.cue");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: [
          {
            name: "#Service",
            detail: "definition",
            kind: 23,
            range: { start: { line: 5, character: 0 }, end: { line: 14, character: 1 } },
            selectionRange: { start: { line: 5, character: 0 }, end: { line: 5, character: 8 } },
          },
        ],
      };
    });
    await flushMicrotasks();
    assert.equal(
      ideActivePathEl.textContent,
      "/workspace/schema/service.cue",
      "definition jump must switch active file tab to schema/service.cue",
    );
    assert.match(ideEditorEl.value, /#Service:/);
    assert.equal(ideCursorPosEl.textContent, "Ln 6, Col 1");
    assert.ok(ideEditorEl.selectionStart > 0, "definition jump must move editor cursor offset");
    assert.match(ideInspectorOutputEl.textContent, /\/workspace\/schema\/service\.cue:6:1/);

    // 5d. Stale IDE formatting write-back rejection
    fakeDocument.getElementById("btn-ide-format").dispatch("click");
    await flushMicrotasks();
    ideEditorEl.value = "package schema\n#Port: 9090 // user edit during format\n";
    ideEditorEl.dispatch("input");
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/formatting");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: [
          {
            range: { start: { line: 0, character: 0 }, end: { line: 1, character: 0 } },
            newText: "STALE_FORMATTED_TEXT\n",
          },
        ],
      };
    });
    await flushMicrotasks();
    assert.equal(
      ideEditorEl.value,
      "package schema\n#Port: 9090 // user edit during format\n",
      "stale ide formatting must not overwrite newer user edit",
    );
    assert.equal(ideStatusEl.textContent, "Format Stale (discarded)");
    clock.advance(200);
    await flushMicrotasks();
    respondLastLsp(() => []);
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();

    // 5e. Stale trim_workspace write-back rejection
    fakeDocument.getElementById("btn-ide-trim").dispatch("click");
    assert.equal(ideProofBadgeEl.textContent, "Trimming & Proving…");
    ideEditorEl.value = "package schema\n#Port: 9091 // user edit during trim\n";
    ideEditorEl.dispatch("input");
    respondLast("trim_workspace", {
      ok: true,
      changed: true,
      proof_verified: true,
      probes_used: 3,
      files: [
        {
          path: "/workspace/app/main.cue",
          changed: true,
          proof_verified: true,
          removed_paths: ["prod.port"],
          trimmed: "STALE_TRIMMED\n",
          diff: "--- stale\n+++ stale\n",
        },
      ],
    });
    await flushMicrotasks();
    assert.equal(ideProofBadgeEl.textContent, "Stale (discarded)");
    assert.equal(ideApplyTrimBtnEl.disabled, true);
    assert.ok(!ideTrimDiffPreEl.textContent.includes("STALE_TRIMMED"));
    clock.advance(200);
    await flushMicrotasks();
    respondLastLsp(() => []);
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();

    // 5f. Non-stale Trim Proof + Apply Trimmed flow (verify exact targetPath)
    fakeDocument.getElementById("btn-ide-trim").dispatch("click");
    const lastTrimReq = [...postedRequests].reverse().find(
      (r) => r.msg.action === "trim_workspace" && !r.replied,
    );
    assert.ok(lastTrimReq, "expected trim_workspace request");
    assert.equal(lastTrimReq.msg.payload.targetPath, "/workspace/schema/service.cue");
    respondLast("trim_workspace", {
      ok: true,
      changed: true,
      proof_verified: true,
      probes_used: 4,
      files: [
        {
          path: "/workspace/schema/service.cue",
          changed: true,
          proof_verified: true,
          removed_paths: ["prod.proto"],
          trimmed: "package schema\n#Port: 9091 // trimmed cleanly\n",
          diff: "--- a//workspace/schema/service.cue\n+++ b//workspace/schema/service.cue\n-proto: \"https\"\n",
        },
      ],
    });
    await flushMicrotasks();
    assert.equal(ideProofBadgeEl.textContent, "Equivalence Proven (4 probes)");
    assert.match(ideTrimDiffPreEl.textContent, /Removed: prod\.proto/);
    assert.equal(ideApplyTrimBtnEl.disabled, false);

    ideApplyTrimBtnEl.dispatch("click");
    assert.equal(ideProofBadgeEl.textContent, "Applied (1 file)");
    assert.equal(ideApplyTrimBtnEl.disabled, true);
    assert.equal(ideEditorEl.value, "package schema\n#Port: 9091 // trimmed cleanly\n");
    await drainIdeLspBootstrap();
    if (findLastPending("dep_graph_workspace")) {
      respondLast("dep_graph_workspace", {
        ok: true,
        format: "json",
        graph: { module: "example.com/studio@v0", root: "example.com/studio/schema", nodes: [], edges: [] },
        node_files: {},
      });
      await flushMicrotasks();
    }

    // 5f-2. Selecting cue.mod/module.cue falls back to preset defaultPath for trim_workspace
    const moduleTabBtn = fakeDocument
      .getElementById("ide-file-tabs")
      .children.find((b) => String(b.textContent || "").startsWith("cue.mod/module.cue"));
    assert.ok(moduleTabBtn, "expected cue.mod/module.cue file tab");
    moduleTabBtn.dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/documentSymbol");
      assert.equal(req.params.textDocument.uri, "file:///workspace/cue.mod/module.cue");
      return { jsonrpc: "2.0", id: req.id, result: [] };
    });
    await flushMicrotasks();
    fakeDocument.getElementById("btn-ide-trim").dispatch("click");
    const modTrimReq = [...postedRequests].reverse().find(
      (r) => r.msg.action === "trim_workspace" && !r.replied,
    );
    assert.ok(modTrimReq, "expected trim_workspace request when cue.mod/module.cue is active");
    assert.equal(modTrimReq.msg.payload.targetPath, "/workspace/app/main.cue");
    respondLast("trim_workspace", {
      ok: true,
      changed: false,
      proof_verified: true,
      probes_used: 2,
      files: [],
    });
    await flushMicrotasks();

    // 5h. Interactive Package Dependency Graph (SVG click jump, cache, Mermaid/DOT, stdlib, fallback, late stale error)
    const ideGraphSvgWrapEl = fakeDocument.getElementById("ide-graph-svg-wrap");
    const ideGraphOutputPreEl = fakeDocument.getElementById("ide-graph-output-pre");
    const ideGraphStatusEl = fakeDocument.getElementById("ide-graph-status");
    const ideGraphCopyBtnEl = fakeDocument.getElementById("btn-ide-graph-copy");
    const ideGraphStdlibEl = fakeDocument.getElementById("ide-graph-stdlib");

    // Reset to multi_pkg (active: /workspace/app/main.cue)
    fakeDocument.getElementById("btn-ide-reset").dispatch("click");
    await drainIdeLspBootstrap();
    respondLast("dep_graph_workspace", {
      ok: true,
      format: "json",
      graph: {
        module: "example.com/studio@v0",
        root: "example.com/studio/app",
        nodes: [
          {
            id: "example.com/studio/app",
            label: "example.com/studio/app",
            pkg_name: "app",
            is_root: true,
            is_stdlib: false,
            file_count: 1,
          },
          {
            id: "example.com/studio/schema",
            label: "example.com/studio/schema",
            pkg_name: "schema",
            is_root: false,
            is_stdlib: false,
            file_count: 1,
          },
        ],
        edges: [
          {
            from: "example.com/studio/app",
            to: "example.com/studio/schema",
            is_stdlib: false,
          },
        ],
      },
      node_files: {
        "example.com/studio/app": "/workspace/app/main.cue",
        "example.com/studio/schema": "/workspace/schema/service.cue",
      },
    });
    await flushMicrotasks();
    assert.equal(ideGraphSvgWrapEl.hidden, false);
    assert.equal(ideGraphOutputPreEl.hidden, true);
    assert.equal(ideGraphCopyBtnEl.disabled, false);
    assert.match(ideGraphStatusEl.textContent, /2 pkgs \/ 1 edge/);
    const svgEl = ideGraphSvgWrapEl.children[0];
    assert.ok(svgEl && svgEl.tagName === "SVG", "expected <svg> element inside graph wrap");
    const nodeGroup = svgEl.children[2];
    const schemaNodeG = nodeGroup.children.find(
      (g) => g.getAttribute("data-node-id") === "example.com/studio/schema",
    );
    assert.ok(schemaNodeG, "expected schema package node in SVG");
    assert.equal(schemaNodeG.getAttribute("data-file-target"), "/workspace/schema/service.cue");
    assert.ok(schemaNodeG.classList.contains("ide-graph-node-clickable"));

    // Click SVG schema node -> selects /workspace/schema/service.cue
    schemaNodeG.dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();
    assert.equal(ideActivePathEl.textContent, "/workspace/schema/service.cue");

    // Switch back to main tab, verify SVG -> JSON hits cache (zero new dep_graph_workspace calls)
    const mainTabBtn = fakeDocument
      .getElementById("ide-file-tabs")
      .children.find((b) => String(b.textContent || "").startsWith("app/main.cue"));
    assert.ok(mainTabBtn, "expected app/main.cue tab");
    mainTabBtn.dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();
    const graphCallsBeforeJson = postedRequests.filter(
      (r) => r.msg.action === "dep_graph_workspace",
    ).length;
    fakeDocument.getElementById("btn-ide-graph-json").dispatch("click");
    await flushMicrotasks();
    const graphCallsAfterJson = postedRequests.filter(
      (r) => r.msg.action === "dep_graph_workspace",
    ).length;
    assert.equal(
      graphCallsAfterJson,
      graphCallsBeforeJson,
      "SVG -> JSON must reuse cached JSON graph without extra worker request",
    );
    assert.equal(ideGraphSvgWrapEl.hidden, true);
    assert.equal(ideGraphOutputPreEl.hidden, false);
    assert.match(ideGraphOutputPreEl.textContent, /"node_files"/);
    assert.equal(ideGraphCopyBtnEl.disabled, false);

    // Mermaid and DOT views
    fakeDocument.getElementById("btn-ide-graph-mermaid").dispatch("click");
    const mmdReq = findLastPending("dep_graph_workspace");
    assert.ok(mmdReq && mmdReq.msg.payload.format === "mermaid");
    respondLast("dep_graph_workspace", {
      ok: true,
      format: "mermaid",
      output: "graph TD\n  n0[\"example.com/studio/app\"] --> n1[\"example.com/studio/schema\"]\n",
    });
    await flushMicrotasks();
    assert.match(ideGraphOutputPreEl.textContent, /^graph TD/);

    fakeDocument.getElementById("btn-ide-graph-dot").dispatch("click");
    const dotReq = findLastPending("dep_graph_workspace");
    assert.ok(dotReq && dotReq.msg.payload.format === "dot");
    respondLast("dep_graph_workspace", {
      ok: true,
      format: "dot",
      output: "digraph cuesmith_deps {\n  n0 -> n1;\n}\n",
    });
    await flushMicrotasks();
    assert.match(ideGraphOutputPreEl.textContent, /digraph cuesmith_deps/);

    // Switch back to SVG & toggle Include stdlib (stdlib node must NEVER be clickable even if spoofed)
    fakeDocument.getElementById("btn-ide-graph-svg").dispatch("click");
    await flushMicrotasks();
    ideGraphStdlibEl.checked = true;
    ideGraphStdlibEl.dispatch("change");
    const stdReq = findLastPending("dep_graph_workspace");
    assert.ok(stdReq && stdReq.msg.payload.includeStdlib === true);
    respondLast("dep_graph_workspace", {
      ok: true,
      format: "json",
      graph: {
        module: "example.com/studio@v0",
        root: "example.com/studio/app",
        nodes: [
          {
            id: "example.com/studio/app",
            label: "example.com/studio/app",
            pkg_name: "app",
            is_root: true,
            is_stdlib: false,
            file_count: 1,
          },
          {
            id: "strings",
            label: "strings",
            pkg_name: "strings",
            is_root: false,
            is_stdlib: true,
            file_count: 0,
          },
        ],
        edges: [
          {
            from: "example.com/studio/app",
            to: "strings",
            is_stdlib: true,
          },
        ],
      },
      node_files: {
        "example.com/studio/app": "/workspace/app/main.cue",
        strings: "/workspace/spoofed.cue",
      },
    });
    await flushMicrotasks();
    const stdSvg = ideGraphSvgWrapEl.children[0];
    const stdG = stdSvg.children[2].children.find((g) => g.getAttribute("data-node-id") === "strings");
    assert.ok(stdG, "expected strings stdlib node");
    assert.equal(stdG.getAttribute("data-file-target"), null, "stdlib node must never be clickable");
    assert.equal(stdG.classList.contains("ide-graph-node-clickable"), false);

    // Selecting cue.mod/module.cue falls back to preset defaultPath (/workspace/app/main.cue)
    const modTabForGraph = fakeDocument
      .getElementById("ide-file-tabs")
      .children.find((b) => String(b.textContent || "").startsWith("cue.mod/module.cue"));
    assert.ok(modTabForGraph);
    modTabForGraph.dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();
    // Keep ideGraphStdlibEl.checked = true and request DOT so cacheKey (1:dot) misses & sends targetPath
    fakeDocument.getElementById("btn-ide-graph-dot").dispatch("click");
    const modGraphReq = findLastPending("dep_graph_workspace");
    assert.ok(modGraphReq);
    assert.equal(modGraphReq.msg.payload.targetPath, "/workspace/app/main.cue");
    assert.equal(modGraphReq.msg.payload.includeStdlib, true);
    respondLast("dep_graph_workspace", { ok: true, format: "dot", output: "digraph cuesmith_deps {}\n" });
    await flushMicrotasks();

    // Switching active file to /workspace/schema/service.cue misses app/main.cue cache & sends schema/service.cue
    ideGraphStdlibEl.checked = false;
    const schemaTabForGraph = fakeDocument
      .getElementById("ide-file-tabs")
      .children.find((b) => String(b.textContent || "").startsWith("schema/service.cue"));
    assert.ok(schemaTabForGraph);
    schemaTabForGraph.dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();
    fakeDocument.getElementById("btn-ide-graph-mermaid").dispatch("click");
    const schemaGraphReq = findLastPending("dep_graph_workspace");
    assert.ok(schemaGraphReq);
    assert.equal(schemaGraphReq.msg.payload.targetPath, "/workspace/schema/service.cue");
    respondLast("dep_graph_workspace", { ok: true, format: "mermaid", output: "graph TD\n  n0[\"schema\"]\n" });
    await flushMicrotasks();

    // Late-failing stale dep_graph_workspace response must NOT clobber newer success
    fakeDocument.getElementById("btn-ide-graph-dot").dispatch("click");
    const staleGraphReq = [...postedRequests].reverse().find(
      (r) => r.msg.action === "dep_graph_workspace" && !r.replied,
    );
    assert.ok(staleGraphReq, "expected initial graph request to make stale");
    fakeDocument.getElementById("btn-ide-graph-json").dispatch("click");
    const freshGraphReq = [...postedRequests].reverse().find(
      (r) => r.msg.action === "dep_graph_workspace" && r.msg.id !== staleGraphReq.msg.id && !r.replied,
    );
    assert.ok(freshGraphReq, "expected newer graph request");
    freshGraphReq.replied = true;
    freshGraphReq.worker.emit("message", {
      data: {
        id: freshGraphReq.msg.id,
        action: "dep_graph_workspace",
        result: {
          ok: true,
          format: "json",
          graph: {
            module: "example.com/studio@v0",
            root: "example.com/studio/schema",
            nodes: [
              {
                id: "example.com/studio/schema",
                label: "example.com/studio/schema",
                pkg_name: "schema",
                is_root: true,
                is_stdlib: false,
                file_count: 1,
              },
            ],
            edges: [],
          },
          node_files: { "example.com/studio/schema": "/workspace/schema/service.cue" },
        },
        durationMs: 2,
      },
    });
    await flushMicrotasks();
    assert.ok(ideGraphStatusEl.classList.contains("status-ok"));
    assert.match(ideGraphOutputPreEl.textContent, /"example\.com\/studio\/schema"/);
    staleGraphReq.replied = true;
    staleGraphReq.worker.emit("message", {
      data: {
        id: staleGraphReq.msg.id,
        action: "dep_graph_workspace",
        result: {
          ok: false,
          errors: [{ path: [], kind: "InvalidArg", message: "LATE_STALE_ERROR", line: null, col: null }],
        },
        durationMs: 2,
      },
    });
    await flushMicrotasks();
    assert.ok(ideGraphStatusEl.classList.contains("status-ok"), "late stale graph error must not overwrite status-ok");
    assert.ok(!ideGraphOutputPreEl.textContent.includes("LATE_STALE_ERROR"));
    assert.match(ideGraphOutputPreEl.textContent, /"example\.com\/studio\/schema"/);

    // Cache-hit SVG switch while DOT request is in flight must invalidate the in-flight DOT response
    fakeDocument.getElementById("btn-ide-graph-svg").dispatch("click");
    await flushMicrotasks();
    assert.equal(ideGraphSvgWrapEl.hidden, false);
    assert.equal(ideGraphOutputPreEl.hidden, true);
    fakeDocument.getElementById("btn-ide-graph-dot").dispatch("click");
    const inflightDotReq = findLastPending("dep_graph_workspace");
    assert.ok(inflightDotReq && inflightDotReq.msg.payload.format === "dot");
    fakeDocument.getElementById("btn-ide-graph-svg").dispatch("click");
    await flushMicrotasks();
    assert.equal(ideGraphSvgWrapEl.hidden, false);
    assert.equal(ideGraphOutputPreEl.hidden, true);
    inflightDotReq.replied = true;
    inflightDotReq.worker.emit("message", {
      data: {
        id: inflightDotReq.msg.id,
        action: "dep_graph_workspace",
        result: { ok: true, format: "dot", output: "digraph STALE_DOT_CLOBBER {}\n" },
        durationMs: 2,
      },
    });
    await flushMicrotasks();
    assert.equal(ideGraphSvgWrapEl.hidden, false, "cache-hit SVG must stay visible after late DOT response");
    assert.equal(ideGraphOutputPreEl.hidden, true, "late DOT response must not reveal pre output");
    assert.ok(!ideGraphOutputPreEl.textContent.includes("STALE_DOT_CLOBBER"));
    ideGraphCopyBtnEl.dispatch("click");
    assert.ok(!copiedTexts[copiedTexts.length - 1].includes("STALE_DOT_CLOBBER"));

    // 5i. Web IDE LSP 3.17 Rename sync barrier, stale response discard, atomic rollback, Workspace Symbols & Semantic Tokens
    fakeDocument.getElementById("btn-ide-reset").dispatch("click");
    await drainIdeLspBootstrap();
    if (findLastPending("dep_graph_workspace")) {
      respondLast("dep_graph_workspace", {
        ok: true,
        format: "json",
        graph: { module: "example.com/studio@v0", root: "example.com/studio/app", nodes: [], edges: [] },
        node_files: {},
      });
      await flushMicrotasks();
    }
    const ideRenameInputEl = fakeDocument.getElementById("ide-rename-input");
    const ideWsQueryEl = fakeDocument.getElementById("ide-ws-symbol-query");
    const ideWsSymbolsListEl = fakeDocument.getElementById("ide-ws-symbols-list");

    // Edit active main.cue and immediately switch tab to schema/service.cue BEFORE 180ms debounce fires,
    // then click Rename: sync barrier must cancel debounce and full-sync modified content before prepareRename!
    const editedMainContent = ideEditorEl.value.replace("8443", "9090");
    ideEditorEl.value = editedMainContent;
    ideEditorEl.dispatch("input");
    const schemaTabForRename = fakeDocument
      .getElementById("ide-file-tabs")
      .children.find((b) => String(b.textContent || "").startsWith("schema/service.cue"));
    assert.ok(schemaTabForRename, "expected schema/service.cue tab");
    schemaTabForRename.dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();

    ideEditorEl.selectionStart = 0;
    ideEditorEl.selectionEnd = 0;
    ideRenameInputEl.value = "#AppSvc";
    fakeDocument.getElementById("btn-ide-rename").dispatch("click");
    await flushMicrotasks();

    // Sync barrier must trigger lsp_reset containing the unsynced edit to main.cue!
    const resetBeforeRename = findLastPending("lsp_reset");
    assert.ok(resetBeforeRename, "sync barrier must reset LSP with dirty modified workspace");
    const syncedMainFile = JSON.parse(resetBeforeRename.msg.payload.files ? JSON.stringify(resetBeforeRename.msg.payload.files) : resetBeforeRename.msg.payload.files_json || "[]")
      .find((f) => f.path === "/workspace/app/main.cue");
    assert.ok(syncedMainFile && syncedMainFile.content.includes("9090"), "sync barrier must flush edited main.cue");
    respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 4 });
    await flushMicrotasks();
    let syncStep = 0;
    const syncedVersions = {};
    while (findLastPending("lsp_handle_message")) {
      const pending = findLastPending("lsp_handle_message");
      const peekReq = JSON.parse(pending.msg.payload.jsonMsg);
      if (peekReq.method === "textDocument/prepareRename") {
        break;
      }
      syncStep += 1;
      assert.ok(syncStep <= 20, "unexpected loop during rename sync barrier");
      respondLastLsp((req) => {
        if (req.method === "initialize") {
          assert.equal(req.params.capabilities.textDocument.rename.prepareSupport, true);
          assert.equal(req.params.capabilities.workspace.workspaceEdit.documentChanges, true);
          return {
            jsonrpc: "2.0",
            id: req.id,
            result: {
              capabilities: {
                semanticTokensProvider: {
                  legend: { tokenTypes: ["namespace", "type"], tokenModifiers: ["declaration", "definition"] },
                },
              },
            },
          };
        }
        if (req.method === "initialized") return [];
        if (req.method === "textDocument/didOpen") {
          syncedVersions[req.params.textDocument.uri] = req.params.textDocument.version;
          return {
            jsonrpc: "2.0",
            method: "textDocument/publishDiagnostics",
            params: { uri: req.params.textDocument.uri, diagnostics: [] },
          };
        }
        if (req.method === "textDocument/documentSymbol") {
          return { jsonrpc: "2.0", id: req.id, result: [] };
        }
        return [];
      });
      await flushMicrotasks();
    }

    // Respond prepareRename + atomic multi-file rename (first test rollback on version mismatch!)
    const prepReq = respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/prepareRename");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 5, character: 0 }, end: { line: 5, character: 8 } }, placeholder: "#Service" },
      };
    });
    assert.equal(prepReq.method, "textDocument/prepareRename");
    await flushMicrotasks();

    const preRollbackEditor = ideEditorEl.value;
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/rename");
      assert.equal(req.params.newName, "#AppSvc");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: {
          documentChanges: [
            {
              textDocument: { uri: "file:///workspace/schema/service.cue", version: syncedVersions["file:///workspace/schema/service.cue"] },
              edits: [{ range: { start: { line: 5, character: 0 }, end: { line: 5, character: 8 } }, newText: "#AppSvc" }],
            },
            {
              textDocument: { uri: "file:///workspace/app/main.cue", version: 9999 },
              edits: [{ range: { start: { line: 4, character: 12 }, end: { line: 4, character: 20 } }, newText: "#AppSvc" }],
            },
          ],
        },
      };
    });
    await flushMicrotasks();
    assert.equal(ideStatusEl.textContent, "Rename Aborted", "version mismatch in second file must roll back atomically");
    assert.equal(ideEditorEl.value, preRollbackEditor, "atomic rollback must leave schema/service.cue untouched");

    // Now test stale rename discard when user edits mid-RPC
    fakeDocument.getElementById("btn-ide-rename").dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => ({
      jsonrpc: "2.0",
      id: req.id,
      result: { range: { start: { line: 5, character: 0 }, end: { line: 5, character: 8 } }, placeholder: "#Service" },
    }));
    await flushMicrotasks();
    const userEditDuringRename = ideEditorEl.value + "\n// concurrent edit\n";
    ideEditorEl.value = userEditDuringRename;
    ideEditorEl.dispatch("input");
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/rename");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: {
          documentChanges: [
            {
              textDocument: { uri: "file:///workspace/schema/service.cue", version: syncedVersions["file:///workspace/schema/service.cue"] },
              edits: [{ range: { start: { line: 0, character: 0 }, end: { line: 1, character: 0 } }, newText: "STALE_OVERWRITE\n" }],
            },
          ],
        },
      };
    });
    await flushMicrotasks();
    assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)");
    assert.equal(ideEditorEl.value, userEditDuringRename);

    // Cancel debounce via sync barrier on semanticTokens + workspace/symbol
    ideWsQueryEl.value = "Service";
    fakeDocument.getElementById("btn-ide-ws-symbols").dispatch("click");
    await flushMicrotasks();
    respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 4 });
    await flushMicrotasks();
    let wsSyncStep = 0;
    while (findLastPending("lsp_handle_message")) {
      const pending = findLastPending("lsp_handle_message");
      const peekReq = JSON.parse(pending.msg.payload.jsonMsg);
      if (peekReq.method === "workspace/symbol") {
        break;
      }
      wsSyncStep += 1;
      assert.ok(wsSyncStep <= 20, "unexpected loop during workspace/symbol sync barrier");
      respondLastLsp((req) => {
        if (req.method === "initialize") {
          return { jsonrpc: "2.0", id: req.id, result: { capabilities: {} } };
        }
        if (req.method === "initialized") return [];
        if (req.method === "textDocument/didOpen") {
          return {
            jsonrpc: "2.0",
            method: "textDocument/publishDiagnostics",
            params: { uri: req.params.textDocument.uri, diagnostics: [] },
          };
        }
        if (req.method === "textDocument/documentSymbol") {
          return { jsonrpc: "2.0", id: req.id, result: [] };
        }
        return [];
      });
      await flushMicrotasks();
    }
    respondLastLsp((req) => {
      assert.equal(req.method, "workspace/symbol");
      assert.equal(req.params.query, "Service");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: [
          {
            name: "#Service",
            kind: 23,
            location: {
              uri: "file:///workspace/schema/service.cue",
              range: { start: { line: 5, character: 0 }, end: { line: 5, character: 8 } },
            },
          },
        ],
      };
    });
    await flushMicrotasks();
    assert.ok(ideWsSymbolsListEl.childElementCount >= 1);

    fakeDocument.getElementById("btn-ide-tokens").dispatch("click");
    await flushMicrotasks();
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/semanticTokens/full");
      return { jsonrpc: "2.0", id: req.id, result: { data: [0, 0, 7, 1, 3] } };
    });
    await flushMicrotasks();
    assert.match(ideInspectorOutputEl.textContent, /Semantic Tokens \(1\)/);

    // R21 (B8 regression): Edit A -> switch B immediately -> let 180ms debounce sync B ONLY ->
    // clicking Rename on B MUST still trigger full lsp_reset containing A's unsynced edit!
    fakeDocument.getElementById("btn-ide-reset").dispatch("click");
    await drainIdeLspBootstrap();
    if (findLastPending("dep_graph_workspace")) {
      respondLast("dep_graph_workspace", {
        ok: true,
        format: "json",
        graph: { module: "example.com/studio@v0", root: "example.com/studio/app", nodes: [], edges: [] },
        node_files: {},
      });
      await flushMicrotasks();
    }
    const r21MainEdit = ideEditorEl.value.replace("8443", "7777");
    ideEditorEl.value = r21MainEdit;
    ideEditorEl.dispatch("input"); // arms debounce timer
    const r21SchemaTab = fakeDocument
      .getElementById("ide-file-tabs")
      .children.find((b) => String(b.textContent || "").startsWith("schema/service.cue"));
    r21SchemaTab.dispatch("click"); // switch to B while debounce timer still armed!
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();

    // Let debounce fire & complete didChange on B (service.cue) ONLY!
    clock.advance(200);
    await flushMicrotasks();
    const r21DidChange = respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/didChange");
      assert.equal(req.params.textDocument.uri, "file:///workspace/schema/service.cue");
      return [];
    });
    assert.equal(r21DidChange.method, "textDocument/didChange");
    await flushMicrotasks();
    respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
    await flushMicrotasks();

    // Now click Rename on B: B8 fix requires sync barrier NOT trust B's didChange as full workspace sync!
    ideRenameInputEl.value = "#ServiceV2";
    fakeDocument.getElementById("btn-ide-rename").dispatch("click");
    await flushMicrotasks();
    const r21Reset = findLastPending("lsp_reset");
    assert.ok(r21Reset, "B8: single-file didChange on B must NOT suppress full workspace lsp_reset before rename");
    const r21SyncedMain = JSON.parse(JSON.stringify(r21Reset.msg.payload.files || [])).find(
      (f) => f.path === "/workspace/app/main.cue",
    );
    assert.ok(r21SyncedMain && r21SyncedMain.content.includes("7777"), "B8: full reset must include earlier A edit");
    respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 4 });
    await flushMicrotasks();
    let r21Step = 0;
    while (findLastPending("lsp_handle_message")) {
      const p = findLastPending("lsp_handle_message");
      if (JSON.parse(p.msg.payload.jsonMsg).method === "textDocument/prepareRename") break;
      r21Step += 1;
      assert.ok(r21Step <= 20);
      respondLastLsp((req) => {
        if (req.method === "initialize") return { jsonrpc: "2.0", id: req.id, result: { capabilities: {} } };
        if (req.method === "initialized") return [];
        if (req.method === "textDocument/didOpen") {
          return { jsonrpc: "2.0", method: "textDocument/publishDiagnostics", params: { uri: req.params.textDocument.uri, diagnostics: [] } };
        }
        return { jsonrpc: "2.0", id: req.id, result: [] };
      });
      await flushMicrotasks();
    }

    // R22: Switch active tab while rename is in flight -> stale response discarded!
    respondLastLsp((req) => ({
      jsonrpc: "2.0",
      id: req.id,
      result: { range: { start: { line: 5, character: 0 }, end: { line: 5, character: 8 } }, placeholder: "#Service" },
    }));
    await flushMicrotasks();
    const r22MainTab = fakeDocument
      .getElementById("ide-file-tabs")
      .children.find((b) => String(b.textContent || "").startsWith("app/main.cue"));
    r22MainTab.dispatch("click");
    await flushMicrotasks();
    if (findLastPending("lsp_handle_message") && JSON.parse(findLastPending("lsp_handle_message").msg.payload.jsonMsg).method === "textDocument/documentSymbol") {
      respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
      await flushMicrotasks();
    }
    respondLastLsp((req) => {
      assert.equal(req.method, "textDocument/rename");
      return {
        jsonrpc: "2.0",
        id: req.id,
        result: {
          changes: {
            "file:///workspace/schema/service.cue": [
              { range: { start: { line: 0, character: 0 }, end: { line: 1, character: 0 } }, newText: "SHOULD_NOT_APPLY\n" },
            ],
          },
        },
      };
    });
    await flushMicrotasks();
    assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)");
    assert.ok(ideEditorEl.value.includes("7777"), "switching tab mid-rename must discard rename cleanly");





    // R36: Adding a file while an older file has pending edits must sync both
    // before the next workspace-wide request and open the new file only once.
    const r36Start = postedRequests.length;
    ideEditorEl.value = ideEditorEl.value.replace("7777", "6666");
    ideEditorEl.dispatch("input");
    fakeDocument.getElementById("btn-ide-add-file").dispatch("click");
    await flushMicrotasks();
    const r36Reset = findLastPending("lsp_reset");
    assert.ok(r36Reset, "adding a file must sync the entire workspace");
    const r36Files = r36Reset.msg.payload.files;
    assert.match(r36Files.find((f) => f.path === "/workspace/app/main.cue").content, /6666/);
    const r36New = r36Files.find((f) => /^\/workspace\/app\/extra_\d+\.cue$/.test(f.path));
    assert.ok(r36New, "workspace reset must include the new file");
    await drainIdeLspBootstrap();
    const r36Opens = postedRequests.slice(r36Start)
      .filter((entry) => entry.msg.action === "lsp_handle_message")
      .map((entry) => JSON.parse(entry.msg.payload.jsonMsg))
      .filter((req) => req.method === "textDocument/didOpen" &&
        req.params.textDocument.uri === "file://" + r36New.path);
    assert.equal(r36Opens.length, 1);
    fakeDocument.getElementById("btn-ide-ws-symbols").dispatch("click");
    await flushMicrotasks();
    assert.ok(!findLastPending("lsp_reset"), "fully synced add must not cause a second reset");
    respondLastLsp((req) => {
      assert.equal(req.method, "workspace/symbol");
      return { jsonrpc: "2.0", id: req.id, result: [] };
    });
    await flushMicrotasks();

    // R36-N2: Creating a new file on an unbootstrapped/fresh worker and editing
    // during async bootstrap MUST NOT overwrite `syncedRev = workspaceRev`; subsequent rename
    // must trigger a fresh `lsp_reset` carrying the mid-bootstrap edit!
    {
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await flushMicrotasks();
      respondLast("lsp_reset", { ok: false, error: "simulated offline reset" });
      await flushMicrotasks();
      if (findLastPending("dep_graph_workspace")) {
        respondLast("dep_graph_workspace", {
          ok: true,
          format: "json",
          graph: { module: "example.com/studio@v0", root: "example.com/studio/app", nodes: [], edges: [] },
          node_files: {},
        });
        await flushMicrotasks();
      }
      fakeDocument.getElementById("btn-ide-add-file").dispatch("click");
      await flushMicrotasks();
      assert.ok(findLastPending("lsp_reset"), "addIdeExtraFile on fresh worker must start bootstrap lsp_reset");
      respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 5 });
      await flushMicrotasks();
      let r36SawDidOpen = false;
      let r36N2Boot = 0;
      while (findLastPending("lsp_handle_message")) {
        r36N2Boot += 1;
        assert.ok(r36N2Boot <= 20, "unexpected bootstrap loop in R36-N2");
        const req = respondLastLsp((m) => {
          if (m.method === "initialize") return { jsonrpc: "2.0", id: m.id, result: { capabilities: {} } };
          if (m.method === "initialized") return [];
          if (m.method === "textDocument/didOpen") {
            return { jsonrpc: "2.0", method: "textDocument/publishDiagnostics", params: { uri: m.params.textDocument.uri, diagnostics: [] } };
          }
          return { jsonrpc: "2.0", id: m.id, result: [] };
        });
        if (!r36SawDidOpen && req.method === "textDocument/didOpen") {
          r36SawDidOpen = true;
          ideEditorEl.value = ideEditorEl.value.replace("8080", "9292");
          ideEditorEl.dispatch("input");
        }
        await flushMicrotasks();
      }
      assert.ok(r36SawDidOpen, "R36-N2 must send didOpen during fresh add-file bootstrap");

      ideRenameInputEl.value = "#ServiceV3";
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      const r36N2Reset = findLastPending("lsp_reset");
      assert.ok(r36N2Reset, "N2: edit during fresh addIdeExtraFile bootstrap MUST force full lsp_reset before rename");
      const r36N2Files = JSON.parse(JSON.stringify(r36N2Reset.msg.payload.files || []));
      const r36N2Extra = r36N2Files.find((f) => f.content && f.content.includes("9292"));
      assert.ok(r36N2Extra, "N2: lsp_reset before rename must carry the mid-bootstrap edit (9292)");
      respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: r36N2Files.length });
      await flushMicrotasks();
      let r36N2SyncStep = 0;
      while (findLastPending("lsp_handle_message")) {
        const p = findLastPending("lsp_handle_message");
        if (JSON.parse(p.msg.payload.jsonMsg).method === "textDocument/prepareRename") break;
        r36N2SyncStep += 1;
        assert.ok(r36N2SyncStep <= 25);
        respondLastLsp((req) => {
          if (req.method === "initialize") return { jsonrpc: "2.0", id: req.id, result: { capabilities: {} } };
          if (req.method === "initialized") return [];
          if (req.method === "textDocument/didOpen") {
            return { jsonrpc: "2.0", method: "textDocument/publishDiagnostics", params: { uri: req.params.textDocument.uri, diagnostics: [] } };
          }
          return { jsonrpc: "2.0", id: req.id, result: [] };
        });
        await flushMicrotasks();
      }
      respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: null }));
      await flushMicrotasks();
    }

    // 5h. Live Semantic Highlighting Backdrop & Keyboard Workflows (A1-A6)
    {
      const ideStageEl = fakeDocument.getElementById("ide-editor-stage");
      const ideBackdropEl = fakeDocument.getElementById("ide-highlight-backdrop");
      const ideHighlightToggleEl = fakeDocument.getElementById("ide-highlight-toggle");
      const advLegend = {
        tokenTypes: [
          "namespace", "type", "struct", "property", "variable", "function",
          "keyword", "string", "number", "operator", "comment", "decorator",
        ],
        tokenModifiers: ["declaration", "definition", "readonly", "defaultLibrary"],
      };
      const drainWithAdvCaps = async () => {
        let safety = 0;
        let sawSemanticTokens = false;
        while (true) {
          await flushMicrotasks();
          const pReset = findLastPending("lsp_reset");
          if (pReset) {
            respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 4 });
            continue;
          }
          const pGraph = findLastPending("dep_graph_workspace");
          if (pGraph) {
            respondLast("dep_graph_workspace", {
              ok: true,
              format: "json",
              graph: { module: "example.com/studio@v0", root: "example.com/studio/app", nodes: [], edges: [] },
              node_files: {},
            });
            continue;
          }
          const pLsp = findLastPending("lsp_handle_message");
          if (!pLsp) break;
          safety += 1;
          assert.ok(safety <= 30, "unexpected bootstrap loop with semantic highlight enabled");
          respondLastLsp((req) => {
            if (req.method === "initialize") {
              return {
                jsonrpc: "2.0",
                id: req.id,
                result: { capabilities: { semanticTokensProvider: { legend: advLegend } } },
              };
            }
            if (req.method === "initialized") return [];
            if (req.method === "textDocument/didOpen") {
              return {
                jsonrpc: "2.0",
                method: "textDocument/publishDiagnostics",
                params: { uri: req.params.textDocument.uri, diagnostics: [] },
              };
            }
            if (req.method === "textDocument/documentSymbol") {
              return { jsonrpc: "2.0", id: req.id, result: [] };
            }
            if (req.method === "textDocument/semanticTokens/full") {
              sawSemanticTokens = true;
              // Encode 'package' (len 7 on line 0 col 0, type keyword=6, mod=0) -> triggers valid span
              return { jsonrpc: "2.0", id: req.id, result: { data: [0, 0, 7, 6, 0] } };
            }
            return { jsonrpc: "2.0", id: req.id, result: [] };
          });
        }
        return sawSemanticTokens;
      };

      // A1: Enabling toggle during bootstrap completes cleanly without deadlock or extra reset,
      //     and renders backdrop with exact lossless text & no innerHTML.
      ideHighlightToggleEl.checked = true;
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      const sawSemInit = await drainWithAdvCaps();
      assert.equal(sawSemInit, true, "A1: initial bootstrap must trigger background semanticTokens/full");
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true);
      assert.equal(ideBackdropEl.children[0].className, "tok-keyword");
      assert.equal(ideBackdropEl.children[0].textContent, "package");
      const resetCountBeforeEdit = postedRequests.filter((e) => e.msg.action === "lsp_reset").length;

      // Scroll sync check (A4)
      ideEditorEl.scrollTop = 48;
      ideEditorEl.scrollLeft = 12;
      ideEditorEl.dispatch("scroll");
      assert.equal(ideBackdropEl.scrollTop, 48);
      assert.equal(ideBackdropEl.scrollLeft, 12);

      // A5: Background semantic token error MUST NOT overwrite inspector or status pill!
      const prevInspector = ideInspectorOutputEl.textContent;
      const prevStatus = ideStatusEl.textContent;
      ideEditorEl.value = 'x: "🚀hello"\n';
      ideEditorEl.dispatch("input");
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false, "input clears highlight");
      clock.advance(200);
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange");
        return [];
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/documentSymbol");
        return { jsonrpc: "2.0", id: req.id, result: [] };
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/semanticTokens/full");
        return { jsonrpc: "2.0", id: req.id, error: { code: -32603, message: "bg failure" } };
      });
      await flushMicrotasks();
      assert.equal(ideInspectorOutputEl.textContent, prevInspector, "A5: bg error keeps inspector");
      assert.equal(ideStatusEl.textContent, prevStatus, "A5: bg error keeps status pill");
      assert.equal(
        postedRequests.filter((e) => e.msg.action === "lsp_reset").length,
        resetCountBeforeEdit,
        "A1: continuous edit must NOT trigger extra lsp_reset",
      );

      // A6: Surrogate pair safety + lossless rendering for Emoji line ('x: "🚀hello"\n')
      ideHighlightToggleEl.dispatch("change");
      await flushMicrotasks();
      // Try splitting inside 🚀 (at UTF-16 offset 5, which is between high/low surrogates of 'x: "🚀')
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/semanticTokens/full");
        return { jsonrpc: "2.0", id: req.id, result: { data: [0, 3, 2, 7, 0] } };
      });
      await flushMicrotasks();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false, "A6: surrogate split must fall back to plain text");

      // Valid emoji string token covering full '"🚀hello"' (offset 3, len 9) -> renders cleanly + trailing blank node
      ideHighlightToggleEl.dispatch("change");
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { data: [0, 0, 1, 4, 0, 0, 3, 9, 7, 0] },
      }));
      await flushMicrotasks();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true);
      assert.ok(String(ideBackdropEl.children.at(-1)?.textContent || "").endsWith("\u200b"), "trailing newline spacer");

      // A2 Race 1: on -> off -> in-flight token reply arrives -> MUST stay disabled!
      ideHighlightToggleEl.checked = false;
      ideHighlightToggleEl.dispatch("change");
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false);
      ideHighlightToggleEl.checked = true;
      ideHighlightToggleEl.dispatch("change");
      await flushMicrotasks();
      const firstToggleReq = findLastPending("lsp_handle_message");
      ideHighlightToggleEl.checked = false;
      ideHighlightToggleEl.dispatch("change");
      // Deliver old firstToggleReq reply after toggle turned OFF:
      firstToggleReq.replied = true;
      firstToggleReq.worker.emit("message", {
        data: {
          id: firstToggleReq.msg.id,
          action: "lsp_handle_message",
          durationMs: 1,
          result: {
            ok: true,
            messages: [
              JSON.stringify({
                jsonrpc: "2.0",
                id: JSON.parse(firstToggleReq.msg.payload.jsonMsg).id,
                result: { data: [0, 0, 1, 4, 0] },
              }),
            ],
          },
        },
      });
      await flushMicrotasks();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false, "A2: stale reply after toggle OFF must stay hidden");

      // A6: Manual Tokens click while toggle is OFF keeps backdrop disabled and does not mutate toggle
      fakeDocument.getElementById("btn-ide-tokens").dispatch("click");
      await flushMicrotasks();
      assert.ok(findLastPending("lsp_reset"), "unsynced workspace triggers full sync for manual Tokens");
      respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 4 });
      await flushMicrotasks();
      while (findLastPending("lsp_handle_message")) {
        const p = findLastPending("lsp_handle_message");
        const m = JSON.parse(p.msg.payload.jsonMsg);
        if (m.method === "textDocument/semanticTokens/full") {
          respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: { data: [0, 0, 1, 4, 0] } }));
          await flushMicrotasks();
          break;
        }
        respondLastLsp((req) => {
          if (req.method === "initialize") {
            return { jsonrpc: "2.0", id: req.id, result: { capabilities: { semanticTokensProvider: { legend: advLegend } } } };
          }
          if (req.method === "initialized") return [];
          if (req.method === "textDocument/documentSymbol") return { jsonrpc: "2.0", id: req.id, result: [] };
          return [];
        });
        await flushMicrotasks();
      }
      assert.equal(ideHighlightToggleEl.checked, false, "A6: manual Tokens must not force toggle ON");
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false, "A6: backdrop stays hidden when toggle is OFF");
      assert.match(ideInspectorOutputEl.textContent, /Semantic Tokens \(1\)/);

      // A2 Race 2 + B1: A -> edit A (debounce armed) -> switch B -> switch back A -> didChange precedes documentSymbol & semanticTokens/full!
      ideHighlightToggleEl.checked = true;
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.value = ideEditorEl.value.replace("8443", "9191");
      ideEditorEl.dispatch("input"); // edits A, debounce armed
      const tabB = fakeDocument
        .getElementById("ide-file-tabs")
        .children.find((b) => String(b.textContent || "").startsWith("schema/service.cue"));
      tabB.dispatch("click");
      await drainWithAdvCaps();
      const tabA = fakeDocument
        .getElementById("ide-file-tabs")
        .children.find((b) => String(b.textContent || "").startsWith("app/main.cue"));
      tabA.dispatch("click");
      await flushMicrotasks();
      const seqDidChangeReq = respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange", "B1/A2: switching back to dirty A must sync didChange before documentSymbol");
        assert.equal(req.params.textDocument.uri, "file:///workspace/app/main.cue");
        assert.ok(req.params.contentChanges[0].text.includes("9191"));
        return [];
      });
      assert.equal(seqDidChangeReq.method, "textDocument/didChange");
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/documentSymbol");
        return { jsonrpc: "2.0", id: req.id, result: [] };
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/semanticTokens/full");
        return { jsonrpc: "2.0", id: req.id, result: { data: [0, 0, 7, 6, 0] } };
      });
      await flushMicrotasks();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true);

      // B1 extra: Format with highlight OFF right after dirty edit A -> B -> A must flush didChange before formatting
      ideHighlightToggleEl.checked = false;
      ideEditorEl.value = ideEditorEl.value.replace("9191", "9292");
      ideEditorEl.dispatch("input");
      tabB.dispatch("click");
      await drainWithAdvCaps();
      tabA.dispatch("click");
      await flushMicrotasks();
      // Respond to tabA's sync+documentSymbol cleanly or test direct dirty edit -> immediate Format:
      await drainWithAdvCaps();
      ideEditorEl.value = ideEditorEl.value.replace("9292", "9393");
      ideEditorEl.dispatch("input"); // debounce armed, NOT fired
      fakeDocument.getElementById("btn-ide-format").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange", "B1: Format with armed debounce must send didChange before formatting");
        assert.ok(req.params.contentChanges[0].text.includes("9393"));
        return [];
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/formatting");
        return {
          jsonrpc: "2.0",
          id: req.id,
          result: [{ range: { start: { line: 0, character: 0 }, end: { line: 10, character: 0 } }, newText: "package app\nport: 9393\n" }],
        };
      });
      await flushMicrotasks();
      assert.ok(ideEditorEl.value.includes("9393"));
      await drainWithAdvCaps();

      // N3: Blank lines coalescing + empty semanticTokens fallback
      ideHighlightToggleEl.checked = true;
      ideEditorEl.value = "\n".repeat(30000) + "package app\n";
      ideEditorEl.dispatch("input");
      clock.advance(200);
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange");
        return [];
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/documentSymbol");
        return { jsonrpc: "2.0", id: req.id, result: [] };
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/semanticTokens/full");
        return { jsonrpc: "2.0", id: req.id, result: { data: [30000, 0, 7, 6, 0] } };
      });
      await flushMicrotasks();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true);
      assert.ok(ideBackdropEl.children.length <= 5, `N3: expected coalesced backdrop nodes <= 5, got ${ideBackdropEl.children.length}`);
      // Empty tokens data: [] falls back without enabling .has-semantic-tokens
      ideHighlightToggleEl.dispatch("change");
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/semanticTokens/full");
        return { jsonrpc: "2.0", id: req.id, result: { data: [] } };
      });
      await flushMicrotasks();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false, "N3: empty data fallback keeps backdrop hidden");

      // N1: Manual Tokens click succeeds without false Stale when background semanticTokens/full is active
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideHighlightToggleEl.checked = true;
      ideHighlightToggleEl.dispatch("change");
      await flushMicrotasks();
      const bgTokReq = findLastPending("lsp_handle_message");
      assert.ok(bgTokReq);
      fakeDocument.getElementById("btn-ide-tokens").dispatch("click");
      await flushMicrotasks();
      // Finish manual Tokens request first, then arrive stale bgTokReq:
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/semanticTokens/full");
        return { jsonrpc: "2.0", id: req.id, result: { data: [0, 0, 7, 6, 0] } };
      });
      await flushMicrotasks();
      assert.match(ideInspectorOutputEl.textContent, /Semantic Tokens \(1\)/, "N1: manual Tokens succeeds cleanly");
      assert.notEqual(ideStatusEl.textContent, "Tokens Stale (discarded)");
      bgTokReq.replied = true;
      bgTokReq.worker.emit("message", {
        data: {
          id: bgTokReq.msg.id,
          action: "lsp_handle_message",
          durationMs: 1,
          result: {
            ok: true,
            messages: [
              JSON.stringify({
                jsonrpc: "2.0",
                id: JSON.parse(bgTokReq.msg.payload.jsonMsg).id,
                result: { data: [0, 0, 7, 6, 0] },
              }),
            ],
          },
        },
      });
      await flushMicrotasks();
      assert.match(ideInspectorOutputEl.textContent, /Semantic Tokens \(1\)/);
      assert.notEqual(ideStatusEl.textContent, "Tokens Stale (discarded)");

      // A6: Large file (> 100,000 chars) skips semanticTokens/full request cleanly
      ideEditorEl.value = "a: 1\n".repeat(20500);
      ideEditorEl.dispatch("input");
      assert.ok(ideEditorEl.value.length > 100000);
      assert.equal(await drainWithAdvCaps(), false, "A6: >100k char document skips semanticTokens request");

      // A2 Race 3: Format invalidates in-flight semantic token reply & clears highlight before applying edit
      ideHighlightToggleEl.checked = false;
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideHighlightToggleEl.checked = true;
      ideHighlightToggleEl.dispatch("change");
      await flushMicrotasks();
      const preFmtTok = findLastPending("lsp_handle_message");
      fakeDocument.getElementById("btn-ide-format").dispatch("click");
      await flushMicrotasks();
      const fmtReq = respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/formatting");
        return {
          jsonrpc: "2.0",
          id: req.id,
          result: [{ range: { start: { line: 0, character: 0 }, end: { line: 10, character: 0 } }, newText: "package app\n" }],
        };
      });
      assert.equal(fmtReq.method, "textDocument/formatting");
      await flushMicrotasks();
      // Now deliver stale preFmtTok reply after Format changed text!
      preFmtTok.replied = true;
      preFmtTok.worker.emit("message", {
        data: {
          id: preFmtTok.msg.id,
          action: "lsp_handle_message",
          durationMs: 1,
          result: {
            ok: true,
            messages: [
              JSON.stringify({
                jsonrpc: "2.0",
                id: JSON.parse(preFmtTok.msg.payload.jsonMsg).id,
                result: { data: [0, 0, 3, 6, 0] },
              }),
            ],
          },
        },
      });
      await flushMicrotasks();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false, "A2: stale pre-format token reply must not render");
      await drainWithAdvCaps();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true, "post-format fresh tokens render");

      // A3: Bound F2 -> Enter / cursor-move rejection / IME / repeat / Escape / Ctrl+Shift+O
      ideHighlightToggleEl.checked = false;
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideRenameInputEl.value = "STALE_OLD_INPUT";
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      // F2 ignores stale input text and only prepares target at cursor
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/prepareRename");
        return {
          jsonrpc: "2.0",
          id: req.id,
          result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
        };
      });
      await flushMicrotasks();
      assert.equal(ideRenameInputEl.value, "#Service", "F2 replaces stale rename input with placeholder");
      assert.equal(fakeDocument.activeElement, ideRenameInputEl, "F2 focuses rename input");

      // Moving cursor in editor clears bound pendingRename so Enter refuses stale execution
      ideEditorEl.selectionStart = 0;
      ideEditorEl.selectionEnd = 0;
      ideEditorEl.dispatch("click");
      ideRenameInputEl.value = "#RenamedBad";
      ideRenameInputEl.dispatch("keydown", { key: "Enter", isComposing: false, repeat: false, preventDefault() {} });
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Target Unprepared", "A3: cursor move invalidates F2 binding");
      assert.equal(findLastPending("lsp_handle_message"), null);

      // B2 Race: Moving cursor WHILE F2 prepareRename is in flight must discard stale reply
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideRenameInputEl.value = "";
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      ideEditorEl.selectionStart = 0;
      ideEditorEl.selectionEnd = 0;
      ideEditorEl.dispatch("click");
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/prepareRename");
        return {
          jsonrpc: "2.0",
          id: req.id,
          result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#StaleTarget" },
        };
      });
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)", "B2: cursor move during prepareRename discards reply");
      assert.equal(ideRenameInputEl.value, "", "B2: stale prepareRename must not populate input");

      // Re-prepare via F2, test cursor-move stale lock against #btn-ide-rename click
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      ideRenameInputEl.value = "#SvcNew";
      ideRenameInputEl.dispatch("keydown", { key: "Enter", isComposing: true, repeat: false, preventDefault() {} });
      ideRenameInputEl.dispatch("keydown", { key: "Enter", isComposing: false, repeat: true, preventDefault() {} });
      await flushMicrotasks();
      assert.equal(findLastPending("lsp_handle_message"), null, "A3: IME composing and key repeat ignored");
      // Moving cursor while #SvcNew was typed locks #SvcNew so #btn-ide-rename won't accidentally rename new cursor!
      ideEditorEl.selectionStart = 20;
      ideEditorEl.selectionEnd = 20;
      ideEditorEl.dispatch("click");
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)", "B2: abandoned #SvcNew cannot rename moved cursor");
      assert.equal(ideRenameInputEl.value, "", "B2: abandoned rename input is cleared after stale discard");
      assert.equal(findLastPending("lsp_handle_message"), null);

      // Escape clears input & pendingRename and returns focus to editor
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      ideRenameInputEl.value = "#SvcEsc";
      ideRenameInputEl.dispatch("keydown", { key: "Escape", preventDefault() {} });
      assert.equal(ideRenameInputEl.value, "", "Escape clears rename input");
      assert.equal(fakeDocument.activeElement, ideEditorEl, "Escape returns focus to editor");
      ideRenameInputEl.dispatch("keydown", { key: "Enter", isComposing: false, repeat: false, preventDefault() {} });
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Target Unprepared", "Escape cleared pendingRename");

      // B2 Race: Switching file while F2 lsp_reset is in flight must abort before prepareRename in B
      ideEditorEl.value += "\n# dirty\n";
      ideEditorEl.dispatch("input"); // invalidates syncedRev
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      assert.ok(findLastPending("lsp_reset"));
      tabB.dispatch("click");
      respondLast("lsp_reset", { ok: true, root_uri: "file:///workspace", file_count: 4 });
      await drainWithAdvCaps();
      assert.equal(ideRenameInputEl.value, "", "B2: file switch during F2 reset must not prepare symbol in B");
      tabA.dispatch("click");
      await drainWithAdvCaps();

      // Full valid F2 -> Enter bound rename restores focus to editor
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      ideRenameInputEl.value = "#ServiceRenamed";
      ideRenameInputEl.dispatch("keydown", { key: "Enter", isComposing: false, repeat: false, preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/prepareRename");
        return {
          jsonrpc: "2.0",
          id: req.id,
          result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
        };
      });
      await flushMicrotasks();
      const firstLineEnd = ideEditorEl.value.indexOf("\n");
      const targetText = ideEditorEl.value.slice(0, firstLineEnd);
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/rename");
        assert.equal(req.params.newName, "#ServiceRenamed");
        return {
          jsonrpc: "2.0",
          id: req.id,
          result: {
            changes: {
              [ideEditorEl ? "file:///workspace/app/main.cue" : ""]: [
                { range: { start: { line: 0, character: 0 }, end: { line: 0, character: targetText.length } }, newText: "package app_renamed" },
              ],
            },
          },
        };
      });
      await flushMicrotasks();
      assert.equal(fakeDocument.activeElement, ideEditorEl, "A3: successful Enter rename restores editor focus");
      await drainWithAdvCaps();

      // B2 residual tests: switch file / edit / jump / reset clear F2 binding cleanly and protect old rename input
      // 1) F2 -> fill -> switch B -> Rename refuses stale input and sends NO textDocument/rename
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      ideRenameInputEl.value = "#FooSwitch";
      tabB.dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.selectionStart = 4;
      ideEditorEl.selectionEnd = 4;
      const beforeSwitchRenameCount = postedRequests.length;
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)", "B2: switching file after F2 input must lock & discard stale Rename click");
      assert.equal(ideRenameInputEl.value, "");
      assert.equal(
        postedRequests.slice(beforeSwitchRenameCount).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/rename"),
        false,
      );

      // 2) F2 -> fill -> edit doc -> move to another position -> click Rename refuses stale input
      tabA.dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      ideRenameInputEl.value = "#FooEdited";
      ideEditorEl.value += "\nportExtra: 1\n";
      ideEditorEl.dispatch("input");
      ideEditorEl.selectionStart = 2;
      ideEditorEl.selectionEnd = 2;
      ideEditorEl.dispatch("click");
      const beforeEditRenameCount = postedRequests.length;
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)", "B2: editing after F2 input must lock & discard stale Rename click");
      assert.equal(ideRenameInputEl.value, "");
      assert.equal(
        postedRequests.slice(beforeEditRenameCount).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/rename"),
        false,
      );

      // 3) F2 -> fill -> workspace reset -> click Rename sends NO textDocument/rename (clean reset)
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      ideRenameInputEl.value = "#FooReset";
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      assert.equal(ideRenameInputEl.value, "", "B2: preset reset clears stale rename input");
      const beforeResetRenameCount = postedRequests.length;
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/prepareRename", "B2: after reset, Rename safely enters prepare mode");
        return { jsonrpc: "2.0", id: req.id, result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" } };
      });
      await flushMicrotasks();
      assert.equal(
        postedRequests.slice(beforeResetRenameCount).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/rename"),
        false,
      );

      // 3b) F2 -> fill -> jump via workspace symbol -> click Rename refuses stale input!
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      ideRenameInputEl.value = "#FooJump";
      ideWsQueryEl.value = "Service";
      fakeDocument.getElementById("btn-ide-ws-symbols").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: [
          {
            name: "#Service",
            kind: 23,
            location: { uri: "file:///workspace/schema/service.cue", range: { start: { line: 2, character: 0 }, end: { line: 2, character: 8 } } },
          },
        ],
      }));
      await flushMicrotasks();
      ideWsSymbolsListEl.children[0].dispatch("click");
      await drainWithAdvCaps();
      const beforeJumpRenameCount = postedRequests.length;
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)", "B2: workspace jump after F2 input locks & discards stale Rename click");
      assert.equal(ideRenameInputEl.value, "");
      assert.equal(
        postedRequests.slice(beforeJumpRenameCount).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/rename"),
        false,
      );
      tabA.dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/prepareRename");
        return { jsonrpc: "2.0", id: req.id, result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" } };
      });
      await flushMicrotasks();

      // 4) B2 direct-input compatibility: re-typing #DirectNew in input + clicking Rename still executes rename
      ideRenameInputEl.value = "#DirectNew";
      ideRenameInputEl.dispatch("input");
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
      }));
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/rename");
        assert.equal(req.params.newName, "#DirectNew");
        return { jsonrpc: "2.0", id: req.id, result: { changes: {} } };
      });
      await flushMicrotasks();
      assert.equal(ideRenameInputEl.value, "", "no-op rename clears input cleanly");

      // N1: should_exit: true from lsp_handle_message must NOT confirm syncedDocVersions and must force lsp_reset on next action
      {
        tabA.dispatch("click");
        await drainWithAdvCaps();
        ideEditorEl.value += "\n// trigger terminated didChange\n";
        ideEditorEl.dispatch("input");
        clock.advance(400);
        await flushMicrotasks();
        const termPending = findLastPending("lsp_handle_message");
        assert.ok(termPending, "expected didChange lsp_handle_message after edit");
        assert.equal(JSON.parse(termPending.msg.payload.jsonMsg).method, "textDocument/didChange");
        termPending.replied = true;
        termPending.worker.emit("message", {
          data: {
            id: termPending.msg.id,
            action: "lsp_handle_message",
            durationMs: 1,
            result: {
              ok: true,
              should_exit: true,
              exit_code: 1,
              messages: [
                JSON.stringify({
                  jsonrpc: "2.0",
                  method: "window/showMessage",
                  params: { type: 1, message: "CueSmith LSP session terminated: resource limit test." },
                }),
              ],
            },
          },
        });
        await flushMicrotasks();
        assert.equal(ideStatusEl.textContent, "LSP Reset Required", "N1: should_exit must surface reset-required status");
        assert.match(ideInspectorOutputEl.textContent, /session terminated/i);
        // No auto-infinite lsp_reset loop should have fired yet
        assert.equal(findLastPending("lsp_reset"), null, "N1: termination must not spin an infinite lsp_reset loop");
        // Next explicit IDE action (e.g. Format) MUST trigger a fresh controlled lsp_reset (proving sync state was cleared!)
        fakeDocument.getElementById("btn-ide-format").dispatch("click");
        await flushMicrotasks();
        const recoveryReset = findLastPending("lsp_reset");
        assert.ok(recoveryReset, "N1: next action after should_exit must trigger controlled lsp_reset");
        await drainWithAdvCaps();
        const fmtPending = findLastPending("lsp_handle_message");
        if (fmtPending && JSON.parse(fmtPending.msg.payload.jsonMsg).method === "textDocument/formatting") {
          respondLastLsp((req) => ({ jsonrpc: "2.0", id: req.id, result: [] }));
          await flushMicrotasks();
        }
      }

      // B3 tests: position-based LSP actions capture trigger context across async sync & RPC boundaries
      const ideCompletionsEl = fakeDocument.getElementById("ide-completions-list");
      const ideActivePathEl = fakeDocument.getElementById("ide-active-path");

      // B3 (1): Dirty A -> Complete -> switch B while A's didChange is pending -> Complete must NOT request for B!
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.value = ideEditorEl.value.replace("8443", "8555");
      ideEditorEl.dispatch("input");
      const b3ReqBefore = postedRequests.length;
      fakeDocument.getElementById("btn-ide-complete").dispatch("click");
      await flushMicrotasks();
      tabB.dispatch("click");
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange");
        return [];
      });
      await drainWithAdvCaps();
      assert.equal(
        postedRequests.slice(b3ReqBefore).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/completion"),
        false,
        "B3: switching to B during A didChange must not issue completion for B",
      );

      // B3 (2): Clean A -> Complete in flight -> switch B -> late completion reply must NOT populate list!
      tabA.dispatch("click");
      await drainWithAdvCaps();
      ideCompletionsEl.textContent = "";
      fakeDocument.getElementById("btn-ide-complete").dispatch("click");
      await flushMicrotasks();
      const pendingCompReq = findLastPending("lsp_handle_message");
      assert.equal(JSON.parse(pendingCompReq.msg.payload.jsonMsg).method, "textDocument/completion");
      tabB.dispatch("click");
      await drainWithAdvCaps();
      pendingCompReq.replied = true;
      pendingCompReq.worker.emit("message", {
        data: {
          id: pendingCompReq.msg.id,
          action: "lsp_handle_message",
          durationMs: 1,
          result: {
            ok: true,
            messages: [
              JSON.stringify({
                jsonrpc: "2.0",
                id: JSON.parse(pendingCompReq.msg.payload.jsonMsg).id,
                result: [{ label: "staleItemA", insertText: "staleItemA" }],
              }),
            ],
          },
        },
      });
      await flushMicrotasks();
      assert.equal(ideCompletionsEl.childElementCount, 0, "B3: late completion response after file switch must not render buttons");

      // B3 (3): Rendered completion button from A -> click after switch or keep ref -> must NOT mutate B!
      tabA.dispatch("click");
      await drainWithAdvCaps();
      fakeDocument.getElementById("btn-ide-complete").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/completion");
        return { jsonrpc: "2.0", id: req.id, result: [{ label: "portFromA", insertText: "portFromA" }] };
      });
      await flushMicrotasks();
      assert.equal(ideCompletionsEl.childElementCount, 1);
      const staleCompBtn = ideCompletionsEl.children[0];
      tabB.dispatch("click");
      await drainWithAdvCaps();
      assert.equal(ideCompletionsEl.childElementCount, 0, "switching tab clears completion buttons");
      const bContentBeforeClick = ideEditorEl.value;
      staleCompBtn.dispatch("click");
      assert.equal(ideEditorEl.value, bContentBeforeClick, "B3: clicking retained completion button from A must not mutate B");

      // B3 (4): Clean A -> Definition in flight -> switch B -> late Definition reply must NOT jump away from B!
      tabA.dispatch("click");
      await drainWithAdvCaps();
      fakeDocument.getElementById("btn-ide-definition").dispatch("click");
      await flushMicrotasks();
      const pendingDefReq = findLastPending("lsp_handle_message");
      assert.equal(JSON.parse(pendingDefReq.msg.payload.jsonMsg).method, "textDocument/definition");
      tabB.dispatch("click");
      await drainWithAdvCaps();
      pendingDefReq.replied = true;
      pendingDefReq.worker.emit("message", {
        data: {
          id: pendingDefReq.msg.id,
          action: "lsp_handle_message",
          durationMs: 1,
          result: {
            ok: true,
            messages: [
              JSON.stringify({
                jsonrpc: "2.0",
                id: JSON.parse(pendingDefReq.msg.payload.jsonMsg).id,
                result: { uri: "file:///workspace/app/main.cue", range: { start: { line: 0, character: 0 }, end: { line: 0, character: 7 } } },
              }),
            ],
          },
        },
      });
      await flushMicrotasks();
      assert.equal(ideActivePathEl.textContent, "/workspace/schema/service.cue", "B3: stale Definition reply must not force jump away from B");

      // N4 test: Highlight ON -> edit -> immediately Hover before debounce fires -> Hover finishes & restores highlight without extra reset!
      tabA.dispatch("click");
      await drainWithAdvCaps();
      ideHighlightToggleEl.checked = true;
      ideHighlightToggleEl.dispatch("change");
      await drainWithAdvCaps();
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true);
      const resetsBeforeN4 = postedRequests.filter((e) => e.msg.action === "lsp_reset").length;
      const didChangesBeforeN4 = postedRequests.filter(
        (e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/didChange",
      ).length;
      ideEditorEl.value = ideEditorEl.value.replace("8443", "8666");
      ideEditorEl.dispatch("input"); // clears highlight, arms debounce
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), false);
      fakeDocument.getElementById("btn-ide-hover").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange");
        return [];
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/hover");
        return { jsonrpc: "2.0", id: req.id, result: { contents: { value: "port: int" } } };
      });
      await drainWithAdvCaps();
      assert.equal(ideInspectorOutputEl.textContent, "port: int", "N4: Hover completes cleanly");
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true, "N4: post-sync refresh restores semantic highlight");
      clock.advance(200);
      await flushMicrotasks();
      assert.equal(
        postedRequests.filter((e) => e.msg.action === "lsp_reset").length,
        resetsBeforeN4,
        "N4: zero extra lsp_reset",
      );
      assert.equal(
        postedRequests.filter(
          (e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/didChange",
        ).length,
        didChangesBeforeN4 + 1,
        "N4: debounce cancelled cleanly so only 1 didChange was sent",
      );

      // B2 Round-3 residual tests:
      // 1) Non-empty direct input -> Rename -> cursor move WHILE prepareRename in flight -> old reply discarded -> second Rename click refuses old input!
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideRenameInputEl.value = "#LockDirectInFlight";
      ideRenameInputEl.dispatch("input");
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      const pendingDirectPrep = findLastPending("lsp_handle_message");
      assert.equal(JSON.parse(pendingDirectPrep.msg.payload.jsonMsg).method, "textDocument/prepareRename");
      // Move cursor to bar while prepareRename is in flight:
      ideEditorEl.selectionStart = 0;
      ideEditorEl.selectionEnd = 0;
      ideEditorEl.dispatch("click");
      pendingDirectPrep.replied = true;
      pendingDirectPrep.worker.emit("message", {
        data: {
          id: pendingDirectPrep.msg.id,
          action: "lsp_handle_message",
          durationMs: 1,
          result: {
            ok: true,
            messages: [
              JSON.stringify({
                jsonrpc: "2.0",
                id: JSON.parse(pendingDirectPrep.msg.payload.jsonMsg).id,
                result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
              }),
            ],
          },
        },
      });
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)");
      const beforeInFlightLockCount = postedRequests.length;
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)", "B2: direct rename cursor move during prepareRename locks old input");
      assert.equal(ideRenameInputEl.value, "");
      assert.equal(
        postedRequests.slice(beforeInFlightLockCount).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/rename"),
        false,
      );
      // Actively typing a fresh name still allows direct rename
      ideRenameInputEl.value = "#FreshAfterLock";
      ideRenameInputEl.dispatch("input");
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      respondLastLsp((req) => ({
        jsonrpc: "2.0",
        id: req.id,
        result: { range: { start: { line: 0, character: 0 }, end: { line: 0, character: 7 } }, placeholder: "app" },
      }));
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/rename");
        assert.equal(req.params.newName, "#FreshAfterLock");
        return { jsonrpc: "2.0", id: req.id, result: { changes: {} } };
      });
      await flushMicrotasks();

      // 2) Non-empty old input -> F2 -> cursor move WHILE prepareRename in flight -> second Rename click refuses old input!
      ideEditorEl.selectionStart = 12;
      ideEditorEl.selectionEnd = 12;
      ideRenameInputEl.value = "#PreExistingName";
      ideEditorEl.dispatch("keydown", { key: "F2", preventDefault() {} });
      await flushMicrotasks();
      const pendingF2NonEmpty = findLastPending("lsp_handle_message");
      assert.equal(JSON.parse(pendingF2NonEmpty.msg.payload.jsonMsg).method, "textDocument/prepareRename");
      ideEditorEl.selectionStart = 2;
      ideEditorEl.selectionEnd = 2;
      ideEditorEl.dispatch("click");
      pendingF2NonEmpty.replied = true;
      pendingF2NonEmpty.worker.emit("message", {
        data: {
          id: pendingF2NonEmpty.msg.id,
          action: "lsp_handle_message",
          durationMs: 1,
          result: {
            ok: true,
            messages: [
              JSON.stringify({
                jsonrpc: "2.0",
                id: JSON.parse(pendingF2NonEmpty.msg.payload.jsonMsg).id,
                result: { range: { start: { line: 1, character: 0 }, end: { line: 1, character: 8 } }, placeholder: "#Service" },
              }),
            ],
          },
        },
      });
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)");
      const beforeF2NonEmptyCount = postedRequests.length;
      fakeDocument.getElementById("btn-ide-rename").dispatch("click");
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Rename Stale (discarded)");
      assert.equal(ideRenameInputEl.value, "");
      assert.equal(
        postedRequests.slice(beforeF2NonEmptyCount).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/rename"),
        false,
      );

      // N4 Format continuous-edit test: edit A -> Format -> edit A again while first didChange is in flight -> Format goes stale -> latest highlight restores!
      ideHighlightToggleEl.checked = true;
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideEditorEl.value = ideEditorEl.value.replace("8443", "8777");
      ideEditorEl.dispatch("input");
      const fmtCountBefore = postedRequests.length;
      fakeDocument.getElementById("btn-ide-format").dispatch("click");
      await flushMicrotasks();
      // Edit again while first didChange is in flight:
      const latestContinuousText = ideEditorEl.value.replace("8777", "8888");
      ideEditorEl.value = latestContinuousText;
      ideEditorEl.dispatch("input");
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange");
        return [];
      });
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "textDocument/didChange");
        assert.ok(req.params.contentChanges[0].text.includes("8888"));
        return [];
      });
      await flushMicrotasks();
      assert.equal(ideStatusEl.textContent, "Format Stale (discarded)", "N4: continuous edits during Format sync abort stale Format cleanly");
      assert.equal(
        postedRequests.slice(fmtCountBefore).some((e) => e.msg.action === "lsp_handle_message" && JSON.parse(e.msg.payload.jsonMsg).method === "textDocument/formatting"),
        false,
      );
      await drainWithAdvCaps();
      assert.equal(ideEditorEl.value, latestContinuousText, "latest user edit preserved");
      assert.equal(ideStageEl.classList.contains("has-semantic-tokens"), true, "N4: highlight restores after stale Format abort");

      // Ctrl+Shift+O workspace symbol shortcut & Escape
      fakeDocument.getElementById("btn-ide-reset").dispatch("click");
      await drainWithAdvCaps();
      ideWsQueryEl.value = "";
      ideEditorEl.dispatch("keydown", { key: "o", ctrlKey: true, shiftKey: true, preventDefault() {} });
      assert.equal(fakeDocument.activeElement, ideWsQueryEl);
      await flushMicrotasks();
      respondLastLsp((req) => {
        assert.equal(req.method, "workspace/symbol");
        return { jsonrpc: "2.0", id: req.id, result: [] };
      });
      await flushMicrotasks();
      ideWsQueryEl.dispatch("keydown", { key: "Escape", preventDefault() {} });
      assert.equal(fakeDocument.activeElement, ideEditorEl);

      // Leave highlight toggle OFF for subsequent panel tests
      ideHighlightToggleEl.checked = false;
    }

    // 5i. Bilingual EN / 中文 Interface Language Toggle
    {
      const langEnBtn = fakeDocument.getElementById("btn-lang-en");
      const langZhBtn = fakeDocument.getElementById("btn-lang-zh");
      const trimBtn = fakeDocument.getElementById("btn-ide-trim");
      const renameInput = fakeDocument.getElementById("ide-rename-input");
      const vetHeading = fakeDocument.getElementById("vet-data-heading");
      tabBtns[0].textContent = "Multi-File IDE";
      tabBtns[0].setAttribute("data-i18n", "tab.ide");
      trimBtn.textContent = "Trim workspace";
      trimBtn.setAttribute("data-i18n", "ide.trim");
      renameInput.setAttribute("placeholder", "New symbol name");
      renameInput.setAttribute("data-i18n-placeholder", "ide.renamePlaceholder");

      // N2: Stress diagnostic message in #stress-message is NOT overwritten on language switch
      const stressMsgEl = fakeDocument.getElementById("stress-message");
      stressMsgEl.textContent = "path: AST node count exceeded";

      langZhBtn.dispatch("click");
      assert.equal(langZhBtn.getAttribute("aria-pressed"), "true");
      assert.equal(langEnBtn.getAttribute("aria-pressed"), "false");
      assert.equal(tabBtns[0].textContent, "多文件 IDE");
      assert.equal(trimBtn.textContent, "裁剪工作区");
      assert.equal(renameInput.getAttribute("placeholder"), "输入新符号名");
      assert.equal(fakeDocument.getElementById("worker-status").textContent, "Worker：就绪");
      assert.equal(stressMsgEl.textContent, "path: AST node count exceeded");
      assert.match(vetHeading.textContent, /^数据输入/);

      langEnBtn.dispatch("click");
      assert.equal(langEnBtn.getAttribute("aria-pressed"), "true");
      assert.equal(langZhBtn.getAttribute("aria-pressed"), "false");
      assert.equal(tabBtns[0].textContent, "Multi-File IDE");
      assert.equal(trimBtn.textContent, "Trim workspace");
      assert.equal(renameInput.getAttribute("placeholder"), "New symbol name");
      assert.equal(fakeDocument.getElementById("worker-status").textContent, "Worker: Ready");
      assert.equal(stressMsgEl.textContent, "path: AST node count exceeded");
      assert.match(vetHeading.textContent, /^Data Input/);
    }

    // 5g. Stale diff_schemas write-back rejection & SARIF view toggle
    const compatStatusEl = fakeDocument.getElementById("compat-status-pill");
    const compatNewEl = fakeDocument.getElementById("compat-new-editor");
    const compatOutputPreEl = fakeDocument.getElementById("compat-output-pre");
    const compatChangesBodyEl = fakeDocument.getElementById("compat-changes-body");
    const compatCopyBtnEl = fakeDocument.getElementById("btn-compat-copy");

    tabBtns[1].dispatch("click");
    const priorCompatOutput = compatOutputPreEl.textContent;
    fakeDocument.getElementById("btn-compat-run").dispatch("click");
    assert.equal(compatStatusEl.textContent, "Comparing…");
    compatNewEl.value += "\n# edited during diff\n";
    compatNewEl.dispatch("input");
    respondLast("diff_schemas", {
      ok: true,
      compatible: true,
      breaking_count: 0,
      compatible_count: 0,
      info_count: 0,
      changes: [],
      text: "STALE_COMPAT_OUTPUT",
      markdown: "STALE_MARKDOWN_OUTPUT",
      sarif: '{"stale":true}',
    });
    await flushMicrotasks();
    assert.equal(compatStatusEl.textContent, "Stale (discarded)");
    assert.equal(
      compatOutputPreEl.textContent,
      priorCompatOutput,
      "stale diff_schemas must not overwrite compat output pane",
    );

    // Debounced latest diff_schemas completes cleanly & toggles Human/Markdown/SARIF
    clock.advance(200);
    await flushMicrotasks();
    const freshMarkdown =
      "## CueSmith Schema Compatibility Report\n\n**Status:** ❌ BREAKING\n";
    respondLast("diff_schemas", {
      ok: true,
      compatible: false,
      breaking_count: 1,
      compatible_count: 1,
      info_count: 0,
      changes: [
        {
          severity: "breaking",
          kind: "RequiredFieldAdded",
          path: ["Order", "currency"],
          old_repr: "absent",
          new_repr: "string",
          message: "required field added",
        },
      ],
      text: "FRESH_HUMAN_REPORT",
      markdown: freshMarkdown,
      sarif: '{"version":"2.1.0","runs":[]}',
    });
    await flushMicrotasks();
    assert.equal(compatStatusEl.textContent, "BREAKING (1)");
    assert.equal(compatChangesBodyEl.childElementCount, 1);
    assert.equal(compatOutputPreEl.textContent, "FRESH_HUMAN_REPORT");
    const compatTextBtnEl = fakeDocument.getElementById("btn-compat-view-text");
    const compatMdBtnEl = fakeDocument.getElementById("btn-compat-view-markdown");
    const compatSarifBtnEl = fakeDocument.getElementById("btn-compat-view-sarif");

    compatMdBtnEl.dispatch("click");
    assert.equal(compatOutputPreEl.textContent, freshMarkdown);
    assert.equal(compatMdBtnEl.className, "btn btn-sm btn-primary");
    assert.equal(compatTextBtnEl.className, "btn btn-sm btn-secondary");
    assert.equal(compatSarifBtnEl.className, "btn btn-sm btn-secondary");
    assert.equal(compatCopyBtnEl.disabled, false);
    compatCopyBtnEl.dispatch("click");
    assert.equal(copiedTexts[copiedTexts.length - 1], freshMarkdown);

    compatSarifBtnEl.dispatch("click");
    assert.equal(compatOutputPreEl.textContent, '{"version":"2.1.0","runs":[]}');
    assert.equal(compatSarifBtnEl.className, "btn btn-sm btn-primary");
    assert.equal(compatMdBtnEl.className, "btn btn-sm btn-secondary");
    assert.equal(compatCopyBtnEl.disabled, false);
    compatCopyBtnEl.dispatch("click");
    assert.equal(copiedTexts[copiedTexts.length - 1], '{"version":"2.1.0","runs":[]}');

    compatTextBtnEl.dispatch("click");
    assert.equal(compatOutputPreEl.textContent, "FRESH_HUMAN_REPORT");
    assert.equal(compatTextBtnEl.className, "btn btn-sm btn-primary");
    assert.equal(compatSarifBtnEl.className, "btn btn-sm btn-secondary");

    // 6b. Editing Schema immediately disables stale copy during debounce and in-flight run
    const copyCountBeforeEdit = copiedTexts.length;
    compatNewEl.value = "#S: close({ a: int & >=100 })";
    compatNewEl.dispatch("input");
    assert.equal(compatCopyBtnEl.disabled, true, "copy must be disabled right after editing");
    compatCopyBtnEl.dispatch("click");
    assert.equal(copiedTexts.length, copyCountBeforeEdit, "stale copy click must be ignored during debounce");
    clock.advance(200);
    await flushMicrotasks();
    assert.equal(compatCopyBtnEl.disabled, true, "copy must stay disabled while diff_schemas is in flight");
    respondLast("diff_schemas", {
      ok: true,
      compatible: false,
      breaking_count: 1,
      compatible_count: 0,
      info_count: 0,
      changes: [],
      text: "NEW_AFTER_EDIT",
      markdown: "## Updated\n",
      sarif: "{}",
    });
    await flushMicrotasks();
    assert.equal(compatCopyBtnEl.disabled, false);
    compatCopyBtnEl.dispatch("click");
    assert.equal(copiedTexts[copiedTexts.length - 1], "NEW_AFTER_EDIT");
  }
}

// 11. lsp_reset + lsp_handle_message (multi-file cue.mod LSP 3.17 + guardrails)
{
  const lspFiles = [
    {
      path: "/workspace/cue.mod/module.cue",
      content: 'module: "example.com/studio@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n',
    },
    {
      path: "/workspace/schema/service.cue",
      content: [
        "package schema",
        "",
        "// #Port constrains TCP port.",
        "#Port: int & >=1 & <=65535",
        "",
        "// #Service defines base service contract.",
        "#Service: {",
        "\tname: string",
        "\tport: *8080 | #Port",
        "}",
        "",
      ].join("\n"),
    },
    {
      path: "/workspace/app/main.cue",
      content: [
        "package app",
        "",
        'import "example.com/studio/schema"',
        "",
        "svc: schema.#Service & {",
        '\tname: "orders-api"',
        "\tport: 8080",
        "}",
        "",
      ].join("\n"),
    },
  ];
  const rReset = parse(
    mod.lsp_reset(JSON.stringify(lspFiles), "file:///workspace"),
    "lsp_reset multi-file cue.mod",
  );
  assert.equal(rReset.ok, true);
  assert.equal(rReset.root_uri, "file:///workspace");
  assert.equal(rReset.file_count, 3);

  const rpc = (payload, label) => {
    const env = parse(mod.lsp_handle_message(JSON.stringify(payload)), label);
    assert.equal(env.ok, true, `${label}: envelope ok`);
    return env.messages;
  };

  const initMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { rootUri: "file:///workspace", capabilities: {} },
    },
    "lsp initialize",
  );
  const initReply = initMsgs.find((m) => m.id === 1);
  assert.ok(initReply && initReply.result && initReply.result.capabilities);
  assert.equal(initReply.result.capabilities.hoverProvider, true);
  assert.equal(initReply.result.capabilities.definitionProvider, true);
  assert.equal(initReply.result.capabilities.referencesProvider, true);
  assert.equal(initReply.result.capabilities.documentSymbolProvider, true);
  assert.equal(initReply.result.capabilities.documentFormattingProvider, true);
  assert.equal(initReply.result.capabilities.codeActionProvider, true);

  const initedMsgs = rpc({ jsonrpc: "2.0", method: "initialized", params: {} }, "lsp initialized");
  assert.equal(initedMsgs.length, 0);

  for (const f of lspFiles.slice(1)) {
    const openMsgs = rpc(
      {
        jsonrpc: "2.0",
        method: "textDocument/didOpen",
        params: {
          textDocument: {
            uri: `file://${f.path}`,
            languageId: "cue",
            version: 1,
            text: f.content,
          },
        },
      },
      `lsp didOpen ${f.path}`,
    );
    const diagNotif = openMsgs.find((m) => m.method === "textDocument/publishDiagnostics");
    assert.ok(diagNotif, `expected publishDiagnostics for ${f.path}`);
    assert.equal(diagNotif.params.diagnostics.length, 0, `expected 0 diagnostics for ${f.path}`);
  }

  // Hover on schema.#Service
  const hoverMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 2,
      method: "textDocument/hover",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue" },
        position: { line: 4, character: 13 },
      },
    },
    "lsp hover",
  );
  const hoverReply = hoverMsgs.find((m) => m.id === 2);
  assert.ok(hoverReply && hoverReply.result && hoverReply.result.contents);
  assert.equal(hoverReply.result.contents.kind, "markdown");
  assert.match(hoverReply.result.contents.value, /#Service/);
  assert.match(hoverReply.result.contents.value, /defines base service contract/);

  // Cross-file definition jump into schema/service.cue
  const defMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 3,
      method: "textDocument/definition",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue" },
        position: { line: 4, character: 13 },
      },
    },
    "lsp definition",
  );
  const defReply = defMsgs.find((m) => m.id === 3);
  assert.ok(Array.isArray(defReply.result) && defReply.result.length >= 1);
  assert.equal(defReply.result[0].uri, "file:///workspace/schema/service.cue");
  assert.equal(defReply.result[0].range.start.line, 6);

  // References across schema/service.cue and app/main.cue
  const refMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 4,
      method: "textDocument/references",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue" },
        position: { line: 4, character: 13 },
        context: { includeDeclaration: true },
      },
    },
    "lsp references",
  );
  const refReply = refMsgs.find((m) => m.id === 4);
  assert.ok(Array.isArray(refReply.result) && refReply.result.length >= 2);
  const refUris = new Set(refReply.result.map((loc) => loc.uri));
  assert.ok(refUris.has("file:///workspace/schema/service.cue"));
  assert.ok(refUris.has("file:///workspace/app/main.cue"));

  // Document symbols
  const symMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 5,
      method: "textDocument/documentSymbol",
      params: { textDocument: { uri: "file:///workspace/app/main.cue" } },
    },
    "lsp documentSymbol",
  );
  const symReply = symMsgs.find((m) => m.id === 5);
  assert.ok(Array.isArray(symReply.result) && symReply.result.length >= 1);
  assert.equal(symReply.result[0].name, "svc");

  // Completion
  const compMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 6,
      method: "textDocument/completion",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue" },
        position: { line: 5, character: 1 },
      },
    },
    "lsp completion",
  );
  const compReply = compMsgs.find((m) => m.id === 6);
  const compLabels = new Set(compReply.result.items.map((it) => it.label));
  assert.ok(compLabels.has("schema"));
  assert.ok(compLabels.has("svc"));

  // didChange: inject conflict -> error diagnostic, then valid unformatted -> 0 diagnostics
  const badChangeMsgs = rpc(
    {
      jsonrpc: "2.0",
      method: "textDocument/didChange",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue", version: 2 },
        contentChanges: [
          {
            text: 'package app\n\nimport "example.com/studio/schema"\n\nsvc:schema.#Service&{name:"orders-api",port:70000}\n',
          },
        ],
      },
    },
    "lsp didChange invalid",
  );
  const badDiag = badChangeMsgs.find(
    (m) => m.method === "textDocument/publishDiagnostics" && m.params.uri === "file:///workspace/app/main.cue",
  );
  assert.ok(badDiag && badDiag.params.diagnostics.length >= 1, "didChange invalid must emit diagnostic");

  const unformattedText =
    'package app\n\nimport "example.com/studio/schema"\n\nsvc:schema.#Service&{\nname:"orders-api"\nport:8080\n}\n';
  const okChangeMsgs = rpc(
    {
      jsonrpc: "2.0",
      method: "textDocument/didChange",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue", version: 3 },
        contentChanges: [{ text: unformattedText }],
      },
    },
    "lsp didChange valid unformatted",
  );
  const okDiag = okChangeMsgs.find(
    (m) => m.method === "textDocument/publishDiagnostics" && m.params.uri === "file:///workspace/app/main.cue",
  );
  assert.ok(okDiag && okDiag.params.diagnostics.length === 0, "didChange valid must clear diagnostics");

  // Formatting
  const fmtMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 7,
      method: "textDocument/formatting",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue" },
        options: { tabSize: 2, insertSpaces: false },
      },
    },
    "lsp formatting",
  );
  const fmtReply = fmtMsgs.find((m) => m.id === 7);
  assert.ok(Array.isArray(fmtReply.result) && fmtReply.result.length === 1);
  assert.match(fmtReply.result[0].newText, /svc: schema\.#Service & \{/);

  // CodeAction (both Trim redundant fields & Format CUE document)
  const caMsgs = rpc(
    {
      jsonrpc: "2.0",
      id: 8,
      method: "textDocument/codeAction",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue" },
        range: { start: { line: 0, character: 0 }, end: { line: 8, character: 0 } },
        context: { diagnostics: [] },
      },
    },
    "lsp codeAction",
  );
  const caReply = caMsgs.find((m) => m.id === 8);
  assert.ok(Array.isArray(caReply.result));
  const trimAct = caReply.result.find((a) => a.title === "Trim redundant fields");
  const fmtAct = caReply.result.find((a) => a.title === "Format CUE document");
  assert.ok(trimAct, "codeAction must include Trim redundant fields");
  assert.ok(fmtAct, "codeAction must include Format CUE document");

  // LSP 3.17 advanced methods in WASM Studio (workspace/symbol, prepareRename, rename, semanticTokens)
  {
    const advFiles = [
      { path: "/workspace/cue.mod/module.cue", content: 'module: "example.com/studio@v0"\n' },
      { path: "/workspace/schema/service.cue", content: "package schema\n\n#Service: {\n\tname: string\n\tport: int\n}\n" },
      { path: "/workspace/app/main.cue", content: 'package app\n\nimport "example.com/studio/schema"\n\nsvc: schema.#Service & {\n\tname: "orders"\n\tport: 8080\n}\n' },
    ];
    assert.equal(parse(mod.lsp_reset(JSON.stringify(advFiles), "file:///workspace"), "lsp_reset adv").ok, true);
    const advInit = rpc({
      jsonrpc: "2.0",
      id: 20,
      method: "initialize",
      params: {
        rootUri: "file:///workspace",
        capabilities: {
          textDocument: { rename: { prepareSupport: true } },
          workspace: { workspaceEdit: { documentChanges: true } },
        },
      },
    }, "lsp adv init").find((m) => m.id === 20);
    assert.deepEqual(advInit.result.capabilities.renameProvider, { prepareProvider: true });
    assert.equal(advInit.result.capabilities.workspaceSymbolProvider, true);
    assert.equal(advInit.result.capabilities.semanticTokensProvider.legend.tokenTypes.length, 12);
    assert.equal(rpc({ jsonrpc: "2.0", method: "initialized", params: {} }, "lsp adv initialized").length, 0);
    rpc({
      jsonrpc: "2.0",
      method: "textDocument/didOpen",
      params: { textDocument: { uri: "file:///workspace/app/main.cue", languageId: "cue", version: 2, text: advFiles[2].content } },
    }, "lsp adv open main");

    const wsSym = rpc({ jsonrpc: "2.0", id: 21, method: "workspace/symbol", params: { query: "Service" } }, "ws sym").find((m) => m.id === 21);
    assert.ok(wsSym.result.some((s) => s.name === "#Service" && s.location.uri === "file:///workspace/schema/service.cue"));
    const wsBad = rpc({ jsonrpc: "2.0", id: 22, method: "workspace/symbol", params: {} }, "ws sym bad").find((m) => m.id === 22);
    assert.equal(wsBad.error.code, -32602);

    const prepOk = rpc({
      jsonrpc: "2.0",
      id: 23,
      method: "textDocument/prepareRename",
      params: { textDocument: { uri: "file:///workspace/app/main.cue" }, position: { line: 4, character: 12 } },
    }, "prepareRename ok").find((m) => m.id === 23);
    assert.equal(prepOk.result.placeholder, "#Service");

    const renOk = rpc({
      jsonrpc: "2.0",
      id: 24,
      method: "textDocument/rename",
      params: { textDocument: { uri: "file:///workspace/app/main.cue" }, position: { line: 4, character: 12 }, newName: "#MicroService" },
    }, "rename ok").find((m) => m.id === 24);
    assert.equal(renOk.result.changes, undefined);
    assert.equal(renOk.result.documentChanges.length, 2);
    const closedEntry = renOk.result.documentChanges.find((d) => d.textDocument.uri === "file:///workspace/schema/service.cue");
    assert.equal(closedEntry.textDocument.version, null);

    const renInvalid = rpc({
      jsonrpc: "2.0",
      id: 25,
      method: "textDocument/rename",
      params: { textDocument: { uri: "file:///workspace/app/main.cue" }, position: { line: 4, character: 12 }, newName: "let" },
    }, "rename invalid name").find((m) => m.id === 25);
    assert.equal(renInvalid.error.code, -32602);

    const semFull = rpc({
      jsonrpc: "2.0",
      id: 26,
      method: "textDocument/semanticTokens/full",
      params: { textDocument: { uri: "file:///workspace/app/main.cue" } },
    }, "sem full").find((m) => m.id === 26);
    assert.ok(Array.isArray(semFull.result.data) && semFull.result.data.length >= 15);
    const semRng = rpc({
      jsonrpc: "2.0",
      id: 27,
      method: "textDocument/semanticTokens/range",
      params: {
        textDocument: { uri: "file:///workspace/app/main.cue" },
        range: { start: { line: 4, character: 0 }, end: { line: 5, character: 0 } },
      },
    }, "sem range").find((m) => m.id === 27);
    assert.ok(semRng.result.data.length > 0 && semRng.result.data.length < semFull.result.data.length);
  }

  // Regression B11: dynamic-index self-recursion in Studio WASM JS must fail closed without RangeError
  {
    const b11Files = [
      {
        path: "/workspace/b11.cue",
        content: 'package p\nobj: { port: 80 }\nk: "first"\nxs: { first: obj, second?: xs[k] }\na: xs[k] & { port: int }\n',
      },
      {
        path: "/workspace/ok.cue",
        content: "package q\nobj: { port: 80 }\nx: obj.port\n",
      },
    ];
    assert.equal(parse(mod.lsp_reset(JSON.stringify(b11Files), "file:///workspace"), "lsp_reset b11").ok, true);
    rpc({
      jsonrpc: "2.0",
      id: 28,
      method: "initialize",
      params: {
        rootUri: "file:///workspace",
        capabilities: {
          textDocument: { rename: { prepareSupport: true } },
          workspace: { workspaceEdit: { documentChanges: true } },
        },
      },
    }, "lsp b11 init");
    rpc({ jsonrpc: "2.0", method: "initialized", params: {} }, "lsp b11 initialized");
    rpc({
      jsonrpc: "2.0",
      method: "textDocument/didOpen",
      params: { textDocument: { uri: "file:///workspace/b11.cue", languageId: "cue", version: 1, text: b11Files[0].content } },
    }, "lsp b11 open");
    const b11Ren = rpc({
      jsonrpc: "2.0",
      id: 29,
      method: "textDocument/rename",
      params: { textDocument: { uri: "file:///workspace/b11.cue" }, position: { line: 1, character: 7 }, newName: "newport" },
    }, "lsp b11 rename").find((m) => m.id === 29);
    assert.equal(b11Ren.error.code, -32803);

    rpc({
      jsonrpc: "2.0",
      method: "textDocument/didOpen",
      params: { textDocument: { uri: "file:///workspace/ok.cue", languageId: "cue", version: 1, text: b11Files[1].content } },
    }, "lsp b11 ok open");
    const okRen = rpc({
      jsonrpc: "2.0",
      id: 30,
      method: "textDocument/rename",
      params: { textDocument: { uri: "file:///workspace/ok.cue" }, position: { line: 1, character: 7 }, newName: "newport" },
    }, "lsp b11 recovery rename").find((m) => m.id === 30);
    assert.ok(okRen.result && okRen.result.documentChanges && okRen.result.documentChanges.length === 1);
    assert.equal(okRen.result.documentChanges[0].edits.length, 2);
  }

  // Guardrails: invalid JSON, >64 files, oversized payload
  const rBadJson = parse(mod.lsp_reset("{bad json", "file:///workspace"), "lsp_reset invalid json");
  assert.equal(rBadJson.ok, false);
  assert.equal(rBadJson.errors[0].kind, "InvalidArg");

  const tooManyFiles = Array.from({ length: 65 }, (_, i) => ({
    path: `/workspace/f${i}.cue`,
    content: "a: 1\n",
  }));
  const rTooMany = parse(
    mod.lsp_reset(JSON.stringify(tooManyFiles), "file:///workspace"),
    "lsp_reset >64 files",
  );
  assert.equal(rTooMany.ok, false);
  assert.equal(rTooMany.errors[0].kind, "ResourceLimit");

  const rHugeRoot = parse(
    mod.lsp_reset("[]", "file:///" + "a".repeat(1048586)),
    "lsp_reset oversized root_uri",
  );
  assert.equal(rHugeRoot.ok, false);
  assert.equal(rHugeRoot.errors[0].kind, "ResourceLimit");

  const rBadRpc = parse(mod.lsp_handle_message("{not-json"), "lsp_handle_message invalid json");
  assert.equal(rBadRpc.ok, true);
  const badRpcErr = typeof rBadRpc.messages[0] === "string" ? JSON.parse(rBadRpc.messages[0]) : rBadRpc.messages[0];
  assert.equal(badRpcErr.error.code, -32700);

  const rHugeRpc = parse(
    mod.lsp_handle_message(" ".repeat(1048586)),
    "lsp_handle_message oversized payload",
  );
  assert.equal(rHugeRpc.ok, false);
  assert.equal(rHugeRpc.errors[0].kind, "ResourceLimit");

  // B3.1: JSON node-count bomb (262,145 values, ~524 KiB < 1 MiB) with NO open docs returns -32700 without exiting
  assert.equal(parse(mod.lsp_reset("[]", "file:///workspace"), "lsp_reset clean for node bomb").ok, true);
  const nodeBomb = "[" + "0,".repeat(262144) + "0]";
  const rNodeBomb = parse(mod.lsp_handle_message(nodeBomb), "lsp_handle_message JSON node bomb (no open docs)");
  assert.equal(rNodeBomb.ok, true);
  assert.equal(rNodeBomb.should_exit, false);
  const nodeBombErr = typeof rNodeBomb.messages[0] === "string" ? JSON.parse(rNodeBomb.messages[0]) : rNodeBomb.messages[0];
  assert.equal(nodeBombErr.error.code, -32700);

  // B2 (Round 2): JSON node-count bomb WITH an open doc returns -32700 + window/showMessage and terminates session
  assert.equal(parse(mod.lsp_reset("[]", "file:///workspace"), "lsp_reset for open-doc node bomb").ok, true);
  parse(
    mod.lsp_handle_message(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: { rootUri: "file:///workspace", capabilities: {} } })),
    "lsp init for open-doc node bomb",
  );
  parse(
    mod.lsp_handle_message(
      JSON.stringify({
        jsonrpc: "2.0",
        method: "textDocument/didOpen",
        params: { textDocument: { uri: "file:///workspace/a.cue", languageId: "cue", version: 1, text: "a: 1\n" } },
      }),
    ),
    "lsp didOpen before node bomb",
  );
  const rNodeBombOpen = parse(mod.lsp_handle_message(nodeBomb), "lsp_handle_message JSON node bomb (open doc)");
  assert.equal(rNodeBombOpen.ok, true);
  assert.equal(rNodeBombOpen.should_exit, true);
  assert.equal(rNodeBombOpen.exit_code, 1);
  assert.equal(rNodeBombOpen.messages.length, 2);
  const openBombErr = typeof rNodeBombOpen.messages[0] === "string" ? JSON.parse(rNodeBombOpen.messages[0]) : rNodeBombOpen.messages[0];
  const openBombNotif = typeof rNodeBombOpen.messages[1] === "string" ? JSON.parse(rNodeBombOpen.messages[1]) : rNodeBombOpen.messages[1];
  assert.equal(openBombErr.error.code, -32700);
  assert.equal(openBombNotif.method, "window/showMessage");
  assert.equal(openBombNotif.params.type, 1);
  // Subsequent formatting request must fail closed (-32600), and lsp_reset restores a fresh session
  const rAfterBomb = parse(
    mod.lsp_handle_message(JSON.stringify({ jsonrpc: "2.0", id: 77, method: "textDocument/formatting", params: { textDocument: { uri: "file:///workspace/a.cue" } } })),
    "lsp formatting after open-doc node bomb",
  );
  const afterBombErr = typeof rAfterBomb.messages[0] === "string" ? JSON.parse(rAfterBomb.messages[0]) : rAfterBomb.messages[0];
  assert.equal(afterBombErr.error.code, -32600);
  assert.equal(parse(mod.lsp_reset("[]", "file:///workspace"), "lsp_reset recovery after open-doc node bomb").ok, true);

  // B3.2: Exceeding 64 open LSP docs terminates session fail-closed, then lsp_reset recovers cleanly
  assert.equal(parse(mod.lsp_reset("[]", "file:///workspace"), "lsp_reset for doc-limit").ok, true);
  parse(
    mod.lsp_handle_message(JSON.stringify({ jsonrpc: "2.0", id: 1, method: "initialize", params: { rootUri: "file:///workspace", capabilities: {} } })),
    "lsp init for doc-limit",
  );
  for (let i = 0; i < 64; i += 1) {
    const rOpen = parse(
      mod.lsp_handle_message(
        JSON.stringify({
          jsonrpc: "2.0",
          method: "textDocument/didOpen",
          params: {
            textDocument: {
              uri: `file:///workspace/d${i}.cue`,
              languageId: "cue",
              version: 1,
              text: `a: ${i}\n`,
            },
          },
        }),
      ),
      `lsp didOpen ${i}`,
    );
    assert.equal(rOpen.should_exit, false);
  }
  const rOverflow = parse(
    mod.lsp_handle_message(
      JSON.stringify({
        jsonrpc: "2.0",
        method: "textDocument/didOpen",
        params: {
          textDocument: {
            uri: "file:///workspace/d64.cue",
            languageId: "cue",
            version: 1,
            text: "a: 64\n",
          },
        },
      }),
    ),
    "lsp didOpen 65th overflow",
  );
  assert.equal(rOverflow.ok, true);
  assert.equal(rOverflow.should_exit, true);
  assert.equal(rOverflow.exit_code, 1);
  const ovfNotif = typeof rOverflow.messages[0] === "string" ? JSON.parse(rOverflow.messages[0]) : rOverflow.messages[0];
  assert.equal(ovfNotif.method, "window/showMessage");
  assert.equal(ovfNotif.params.type, 1);

  const rAfterTerm = parse(
    mod.lsp_handle_message(
      JSON.stringify({
        jsonrpc: "2.0",
        id: 99,
        method: "textDocument/formatting",
        params: { textDocument: { uri: "file:///workspace/d0.cue" } },
      }),
    ),
    "lsp request after budget termination",
  );
  const afterTermErr = typeof rAfterTerm.messages[0] === "string" ? JSON.parse(rAfterTerm.messages[0]) : rAfterTerm.messages[0];
  assert.equal(afterTermErr.error.code, -32600);

  // Clean recovery via lsp_reset
  assert.equal(parse(mod.lsp_reset("[]", "file:///workspace"), "lsp_reset recovery").ok, true);
  const rRecovered = parse(
    mod.lsp_handle_message(JSON.stringify({ jsonrpc: "2.0", id: 2, method: "initialize", params: { rootUri: "file:///workspace", capabilities: {} } })),
    "lsp re-init after reset",
  );
  assert.equal(rRecovered.ok, true);
  assert.equal(rRecovered.should_exit, false);
}

// 12. trim_workspace (single-file + multi-file cue.mod package + guardrails)
{
  const singleFiles = [
    {
      path: "single.cue",
      content: '#Base: {\n\thost: string\n\tport: *8080 | int\n}\nsvc: #Base & {\n\thost: "api"\n\tport: 8080\n}\n',
    },
  ];
  const tSingle = parse(
    mod.trim_workspace(JSON.stringify(singleFiles), "single.cue"),
    "trim_workspace single file",
  );
  assert.equal(tSingle.ok, true);
  assert.equal(tSingle.changed, true);
  assert.equal(tSingle.proof_verified, true);
  assert.ok(tSingle.probes_used >= 1);
  assert.equal(tSingle.files.length, 1);
  assert.equal(tSingle.files[0].changed, true);
  assert.equal(tSingle.files[0].proof_verified, true);
  assert.ok(tSingle.files[0].removed_paths.includes("svc.port"));
  assert.ok(!tSingle.files[0].trimmed.includes("port: 8080"));
  assert.ok(tSingle.files[0].diff.includes("--- a/single.cue"));
  assert.ok(tSingle.files[0].diff.includes("+++ b/single.cue"));

  const multiFiles = [
    {
      path: "/workspace/cue.mod/module.cue",
      content: 'module: "example.com/studio@v0"\nlanguage: {\n\tversion: "v0.9.0"\n}\n',
    },
    {
      path: "/workspace/schema/service.cue",
      content: "package schema\n\n#Service: {\n\tname: string\n\tport: *8080 | int\n}\n",
    },
    {
      path: "/workspace/app/main.cue",
      content: 'package app\n\nimport "example.com/studio/schema"\n\nprod: schema.#Service & {\n\tname: "billing"\n\tport: 8080\n}\n',
    },
  ];
  const tMulti = parse(
    mod.trim_workspace(JSON.stringify(multiFiles), "/workspace/app"),
    "trim_workspace cue.mod package",
  );
  assert.equal(tMulti.ok, true);
  assert.equal(tMulti.changed, true);
  assert.equal(tMulti.proof_verified, true);
  const mainTrimmed = tMulti.files.find((f) => f.path.endsWith("/app/main.cue"));
  assert.ok(mainTrimmed, "missing /workspace/app/main.cue in trim_workspace result");
  assert.equal(mainTrimmed.changed, true);
  assert.equal(mainTrimmed.proof_verified, true);
  assert.ok(mainTrimmed.removed_paths.includes("prod.port"));
  assert.ok(mainTrimmed.diff.includes("--- "));
  assert.ok(mainTrimmed.diff.includes("+++ "));

  // Guardrails: bad JSON, invalid target, oversized payload
  const tBadJson = parse(mod.trim_workspace("{bad", "single.cue"), "trim_workspace bad json");
  assert.equal(tBadJson.ok, false);
  assert.equal(tBadJson.errors[0].kind, "InvalidArg");

  const tBadTarget = parse(
    mod.trim_workspace(JSON.stringify(singleFiles), "does_not_exist.cue"),
    "trim_workspace invalid target",
  );
  assert.equal(tBadTarget.ok, false);
  assert.equal(tBadTarget.errors[0].kind, "InvalidArg");

  const tHuge = parse(
    mod.trim_workspace("[]", "a".repeat(1048586)),
    "trim_workspace oversized payload",
  );
  assert.equal(tHuge.ok, false);
  assert.equal(tHuge.errors[0].kind, "ResourceLimit");
}

// 13. diff_schemas_api (OpenAPI 3.0 breaking + SARIF 2.1.0, CUE compat, JSON Schema -d, guardrails)
{
  const oaOld = [
    'openapi: "3.0.3"',
    "info:",
    "  title: Order API",
    '  version: "1.0.0"',
    "paths: {}",
    "components:",
    "  schemas:",
    "    Order:",
    "      type: object",
    "      additionalProperties: false",
    "      required: [id, status]",
    "      properties:",
    "        id: { type: string }",
    "        status: { type: string, enum: [PENDING, CONFIRMED] }",
  ].join("\n");
  const oaNew = [
    'openapi: "3.0.3"',
    "info:",
    "  title: Order API",
    '  version: "2.0.0"',
    "paths: {}",
    "components:",
    "  schemas:",
    "    Order:",
    "      type: object",
    "      additionalProperties: false",
    "      required: [id, status, currency]",
    "      properties:",
    "        id: { type: string }",
    "        status: { type: string, enum: [CONFIRMED] }",
    "        currency: { type: string }",
  ].join("\n");
  const dOa = parse(
    mod.diff_schemas_api(oaOld, oaNew, "openapi", "openapi", ""),
    "diff_schemas_api openapi breaking",
  );
  assert.equal(dOa.ok, true);
  assert.equal(dOa.compatible, false);
  assert.ok(dOa.breaking_count >= 1);
  assert.ok(dOa.changes.some((c) => c.severity === "breaking"));
  assert.ok(typeof dOa.text === "string" && dOa.text.length > 0);
  assert.ok(
    typeof dOa.markdown === "string" &&
      dOa.markdown.includes("## CueSmith Schema Compatibility Report") &&
      dOa.markdown.includes("BREAKING"),
  );
  const sarif = JSON.parse(dOa.sarif);
  assert.equal(sarif.version, "2.1.0");
  assert.ok(Array.isArray(sarif.runs) && sarif.runs.length === 1);
  assert.equal(sarif.runs[0].tool.driver.name, "CueSmith");
  assert.ok(sarif.runs[0].results.some((r) => r.level === "error"));

  // CUE compatible evolution
  const cueOld = '#Svc: close({ name: string, port: int & >=1024 })\n';
  const cueNew = '#Svc: close({ name: string, port: int & >=1, env?: "dev" | "prod" })\n';
  const dCue = parse(
    mod.diff_schemas_api(cueOld, cueNew, "cue", "cue", "#Svc"),
    "diff_schemas_api cue compatible",
  );
  assert.equal(dCue.ok, true);
  assert.equal(dCue.compatible, true);
  assert.equal(dCue.breaking_count, 0);
  assert.ok(dCue.compatible_count >= 1);
  assert.ok(
    typeof dCue.markdown === "string" &&
      dCue.markdown.includes("## CueSmith Schema Compatibility Report") &&
      dCue.markdown.includes("COMPATIBLE"),
  );

  // JSON Schema -d diff
  const jsOld = JSON.stringify({
    $schema: "https://json-schema.org/draft/2020-12/schema",
    type: "object",
    properties: { endpoint: { $ref: "#/$defs/Endpoint" } },
    $defs: {
      Endpoint: {
        type: "object",
        additionalProperties: false,
        required: ["host"],
        properties: { host: { type: "string" } },
      },
    },
  });
  const jsNew = JSON.stringify({
    $schema: "https://json-schema.org/draft/2020-12/schema",
    type: "object",
    properties: { endpoint: { $ref: "#/$defs/Endpoint" } },
    $defs: {
      Endpoint: {
        type: "object",
        additionalProperties: false,
        required: ["host"],
        properties: { host: { type: "string" }, tls: { type: "boolean" } },
      },
    },
  });
  const dJs = parse(
    mod.diff_schemas_api(jsOld, jsNew, "json-schema", "json-schema", "#Endpoint"),
    "diff_schemas_api json-schema -d #Endpoint",
  );
  assert.equal(dJs.ok, true);
  assert.equal(dJs.compatible, true);
  assert.ok(dJs.compatible_count >= 1);
  assert.ok(dJs.changes.some((c) => c.path.includes("tls")));
  assert.ok(
    typeof dJs.markdown === "string" &&
      dJs.markdown.includes("## CueSmith Schema Compatibility Report") &&
      dJs.markdown.includes("COMPATIBLE"),
  );

  // Guardrails: invalid format, oversized payload
  const dBadFmt = parse(
    mod.diff_schemas_api("a: 1", "a: 1", "graphql", "cue", ""),
    "diff_schemas_api invalid format",
  );
  assert.equal(dBadFmt.ok, false);
  assert.equal(dBadFmt.errors[0].kind, "InvalidArg");

  const dHuge = parse(
    mod.diff_schemas_api("a: 1", "a: " + "1".repeat(1048586), "cue", "cue", ""),
    "diff_schemas_api oversized payload",
  );
  assert.equal(dHuge.ok, false);
  assert.equal(dHuge.errors[0].kind, "ResourceLimit");
}

// 14. dep_graph_workspace (json w/ node_files, stdlib toggle, mermaid, dot, guardrails)
{
  const graphFiles = JSON.stringify({
    "cue.mod/module.cue": "module: \"example.com/demo@v0\"\nlanguage: { version: \"v0.16.0\" }\n",
    "app/main.cue": "package app\n\nimport (\n  \"strings\"\n  \"example.com/demo/lib\"\n)\n\nout: strings.ToUpper(lib.msg)\n",
    "lib/lib.cue": "package lib\n\nmsg: \"ok\"\n",
  });

  const gJson = parse(
    mod.dep_graph_workspace(graphFiles, "app/main.cue", false, "json"),
    "dep_graph_workspace json no stdlib",
  );
  assert.equal(gJson.ok, true);
  assert.equal(gJson.format, "json");
  assert.ok(gJson.graph && Array.isArray(gJson.graph.nodes));
  assert.equal(gJson.graph.nodes.some((n) => n.id === "strings"), false);
  assert.equal(gJson.node_files["example.com/demo/lib"], "lib/lib.cue");

  const gStd = parse(
    mod.dep_graph_workspace(graphFiles, "app/main.cue", true, "json"),
    "dep_graph_workspace json include_stdlib",
  );
  assert.equal(gStd.ok, true);
  assert.equal(gStd.graph.nodes.some((n) => n.id === "strings" && n.is_stdlib === true), true);
  assert.equal(gStd.node_files["strings"], undefined);

  const gMmd = parse(
    mod.dep_graph_workspace(graphFiles, "app/main.cue", true, "mermaid"),
    "dep_graph_workspace mermaid",
  );
  assert.equal(gMmd.ok, true);
  assert.equal(gMmd.format, "mermaid");
  assert.ok(gMmd.output.startsWith("graph TD\n"));
  assert.equal(gMmd.graph, undefined);

  const gDot = parse(
    mod.dep_graph_workspace(graphFiles, "app/main.cue", false, "dot"),
    "dep_graph_workspace dot",
  );
  assert.equal(gDot.ok, true);
  assert.equal(gDot.format, "dot");
  assert.ok(gDot.output.startsWith("digraph "));

  // Explicit syntax error preserves filename
  const badFiles = JSON.stringify({
    "cue.mod/module.cue": "module: \"example.com/demo@v0\"\n",
    "app/main.cue": "package app\nimport \"example.com/demo/bad\"\nx: bad.v\n",
    "bad/broken.cue": "package bad\nv: {\n",
  });
  const gSynErr = parse(
    mod.dep_graph_workspace(badFiles, "app/main.cue", false, "json"),
    "dep_graph_workspace syntax error",
  );
  assert.equal(gSynErr.ok, false);
  assert.ok(JSON.stringify(gSynErr.errors).includes("bad/broken.cue"));

  // cue.mod target, duplicate normalized path, invalid format
  const gCueMod = parse(
    mod.dep_graph_workspace(graphFiles, "cue.mod/module.cue", false, "json"),
    "dep_graph_workspace cue.mod reject",
  );
  assert.equal(gCueMod.ok, false);
  assert.equal(gCueMod.errors[0].kind, "InvalidArg");

  const dupFiles = JSON.stringify({
    "app.cue": "package app\na: 1\n",
    "./app.cue": "package app\nb: 2\n",
  });
  const gDup = parse(
    mod.dep_graph_workspace(dupFiles, "app.cue", false, "json"),
    "dep_graph_workspace dup path reject",
  );
  assert.equal(gDup.ok, false);
  assert.equal(gDup.errors[0].kind, "InvalidArg");

  const gBadFmt = parse(
    mod.dep_graph_workspace(graphFiles, "app/main.cue", false, "svg"),
    "dep_graph_workspace invalid format",
  );
  assert.equal(gBadFmt.ok, false);
  assert.equal(gBadFmt.errors[0].kind, "InvalidArg");
}

console.log(
  `PASS: All ${expectedNames.length} ESM exports, LSP 3.17 multi-file workspace, trim equivalence proof, schema diff & SARIF 2.1.0, lattice inspector, schema round-trips, input/output byte limits, format depth guards, stale write-back rejection, timeout recovery, worker retry cap, and 4 guardrail stress presets verified.`,
);
"""


def verify_build_script_guardrails() -> None:
    build_script = repo_root() / "scripts" / "build_studio.py"
    with tempfile.TemporaryDirectory(prefix="cuesmith-studio-guard-") as tmp:
        tmp_path = Path(tmp)

        # 1. Pre-existing directory at <out_dir>/cuesmith-studio.js must fail closed
        #    without copying into a subdirectory or populating sibling assets.
        out_dir_js = tmp_path / "out-dir-js"
        (out_dir_js / "cuesmith-studio.js").mkdir(parents=True)
        proc = subprocess.run(
            [sys.executable, str(build_script), "--out-dir", str(out_dir_js)],
            cwd=str(repo_root()),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        assert proc.returncode != 0, (
            "build_studio.py must fail when <out_dir>/cuesmith-studio.js is a directory"
        )
        assert "directory" in (proc.stderr + proc.stdout).lower(), (
            f"expected clear directory error, got: {proc.stdout}\n{proc.stderr}"
        )
        assert not (out_dir_js / "cuesmith-studio.js" / "studio.js").exists(), (
            "build_studio.py must never copy studio.js inside pre-existing directory"
        )
        assert not (out_dir_js / "index.html").exists(), (
            "pre-check must fail closed before copying any sibling web assets"
        )

        # 2. Pre-existing regular file at --out-dir must fail closed.
        out_as_file = tmp_path / "not-a-dir"
        out_as_file.write_text("file", encoding="utf-8")
        proc_file = subprocess.run(
            [sys.executable, str(build_script), "--out-dir", str(out_as_file)],
            cwd=str(repo_root()),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        assert proc_file.returncode != 0, (
            "build_studio.py must fail when --out-dir is an existing regular file"
        )

        # 3. Symlink destination inside out_dir (when OS permits creating symlinks).
        out_dir_sym = tmp_path / "out-dir-sym"
        out_dir_sym.mkdir()
        outside_target = tmp_path / "outside.txt"
        outside_target.write_text("keep-me", encoding="utf-8")
        sym_dst = out_dir_sym / "cuesmith-studio.js"
        try:
            os.symlink(outside_target, sym_dst)
        except OSError:
            sym_dst = None
        if sym_dst is not None:
            proc_sym = subprocess.run(
                [sys.executable, str(build_script), "--out-dir", str(out_dir_sym)],
                cwd=str(repo_root()),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            assert proc_sym.returncode != 0, (
                "build_studio.py must fail when destination is a symlink"
            )
            assert outside_target.read_text(encoding="utf-8") == "keep-me", (
                "symlink target outside out_dir must never be overwritten"
            )

        # 4. Pre-existing hardlink inside out_dir must be replaced atomically via a
        #    brand-new inode so the external hardlinked file keeps its exact original bytes.
        out_dir_hl = tmp_path / "out-dir-hardlink"
        out_dir_hl.mkdir()
        external_file = tmp_path / "external-hardlink-target.txt"
        original_bytes = b"EXTERNAL-HARDLINK-ORIGINAL-BYTES-DO-NOT-MUTATE\n"
        external_file.write_bytes(original_bytes)
        hl_dst = out_dir_hl / "cuesmith-studio.js"
        os.link(external_file, hl_dst)
        proc_hl = subprocess.run(
            [sys.executable, str(build_script), "--out-dir", str(out_dir_hl)],
            cwd=str(repo_root()),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        assert proc_hl.returncode == 0, (
            f"build_studio.py failed on hardlink destination ({proc_hl.returncode}):\n"
            f"{proc_hl.stdout}\n{proc_hl.stderr}"
        )
        assert external_file.read_bytes() == original_bytes, (
            "hardlinked external file was mutated in-place instead of atomic os.replace!"
        )
        assert hl_dst.is_file() and not hl_dst.is_symlink(), (
            "replaced destination must be a regular non-symlink file"
        )
        assert hl_dst.read_bytes() != original_bytes, (
            "destination cuesmith-studio.js was not updated with built bundle"
        )
        assert not os.path.samefile(external_file, hl_dst), (
            "destination must point to a fresh inode detached from external_file"
        )
        stray_tmps = list(out_dir_hl.glob(".cuesmith_studio_*"))
        assert not stray_tmps, f"stray temp files left behind: {stray_tmps}"

        # 5. Private staging dir (mkdtemp 0700) + fd-based fchmod (never shutil.copymode)
        #    + tamper/external-temp resilience in build_studio._atomic_copy_file.
        build_src = build_script.read_text(encoding="utf-8")
        assert "copymode" not in build_src, (
            "build_studio.py must never use path-based shutil.copymode"
        )
        assert "os.chmod(" not in build_src, (
            "build_studio.py must never use path-based os.chmod"
        )
        spec = importlib.util.spec_from_file_location("cuesmith_build_studio_test", build_script)
        assert spec is not None and spec.loader is not None
        bp = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(bp)

        stage_out = tmp_path / "stage-out"
        stage_out.mkdir()
        src_asset = tmp_path / "source_asset.js"
        src_bytes = b"export const ok = 42;\n"
        src_asset.write_bytes(src_bytes)
        if os.name == "posix":
            os.chmod(src_asset, 0o640)
        expected_mode = stat.S_IMODE(src_asset.stat().st_mode)

        outside_secret = tmp_path / "outside_secret.txt"
        outside_secret_bytes = b"OUTSIDE-SECRET-MUST-NEVER-CHANGE\n"
        outside_secret.write_bytes(outside_secret_bytes)
        if os.name == "posix":
            os.chmod(outside_secret, 0o600)
        outside_mode_before = stat.S_IMODE(outside_secret.stat().st_mode)

        # Pre-plant decoy temp entries in stage_out pointing outside stage_out.
        (stage_out / ".cuesmith_studio_decoy").write_bytes(b"decoy")
        try:
            os.symlink(outside_secret, stage_out / ".cuesmith_studio_stage_decoy")
        except OSError:
            pass

        observed_stage_dirs: list[tuple[Path, int]] = []
        observed_replace_calls: list[tuple[Path, dict[str, object]]] = []
        observed_fchmod_calls: list[tuple[int, int]] = []
        real_mkdtemp = tempfile.mkdtemp
        real_replace = os.replace
        real_fchmod = getattr(os, "fchmod", None)

        def tracking_mkdtemp(*args, **kwargs):
            d = Path(real_mkdtemp(*args, **kwargs))
            observed_stage_dirs.append((d, stat.S_IMODE(d.stat().st_mode)))
            return str(d)

        def tracking_replace(s, d, **kwargs):
            observed_replace_calls.append((Path(s), dict(kwargs)))
            return real_replace(s, d, **kwargs)

        def tracking_fchmod(fd, mode):
            observed_fchmod_calls.append((fd, mode))
            if real_fchmod is not None:
                real_fchmod(fd, mode)

        def forbid_copymode(*_args, **_kwargs):
            raise AssertionError("path-based shutil.copymode must never be called")

        dst_asset = stage_out / "app.js"
        with (
            unittest.mock.patch.object(bp.tempfile, "mkdtemp", side_effect=tracking_mkdtemp),
            unittest.mock.patch.object(bp.os, "replace", side_effect=tracking_replace),
            unittest.mock.patch.object(bp.os, "fchmod", side_effect=tracking_fchmod, create=True),
            unittest.mock.patch.object(bp.shutil, "copymode", side_effect=forbid_copymode),
        ):
            bp.safe_copy_file(src_asset, dst_asset)

        assert dst_asset.read_bytes() == src_bytes
        assert len(observed_stage_dirs) == 1, f"expected 1 private staging dir, got {observed_stage_dirs}"
        stage_dir_path, stage_dir_mode = observed_stage_dirs[0]
        assert stage_dir_path.parent.resolve() == stage_out.resolve()
        assert stage_dir_path.name.startswith(".cuesmith_studio_stage_")
        assert len(observed_replace_calls) == 1
        replace_src, replace_kwargs = observed_replace_calls[0]
        if os.name == "posix":
            assert stage_dir_mode == 0o700, f"staging dir mode must be 0o700, got {oct(stage_dir_mode)}"
            assert stat.S_IMODE(dst_asset.stat().st_mode) == 0o640, (
                f"copied file mode was not preserved: {oct(stat.S_IMODE(dst_asset.stat().st_mode))}"
            )
            expected_dir_fd = (
                os.open in os.supports_dir_fd
                and os.rename in os.supports_dir_fd
                and os.stat in os.supports_dir_fd
                and os.stat in os.supports_follow_symlinks
                and os.unlink in os.supports_dir_fd
                and os.rmdir in os.supports_dir_fd
            )
            assert bp._supports_dir_fd_atomic_copy() == expected_dir_fd, (
                "POSIX _supports_dir_fd_atomic_copy() must match CPython supports_dir_fd (rename/stat)"
            )
            assert bp._supports_dir_fd_atomic_copy(), (
                "POSIX builds must enable the dir_fd-pinned atomic copy path"
            )
            assert replace_src == Path("app.js.tmp"), (
                f"dir_fd os.replace must use bare filename inside stage_dir_fd, got {replace_src}"
            )
            assert isinstance(replace_kwargs.get("src_dir_fd"), int)
            assert isinstance(replace_kwargs.get("dst_dir_fd"), int)
        else:
            assert replace_src.parent.resolve() == stage_dir_path.resolve(), (
                f"staged file must live inside private staging dir, got {replace_src}"
            )
            # Cross-platform regression: verify CPython POSIX `os.supports_dir_fd` capability
            # detection succeeds when only `rename`/`stat` (NOT `replace`/`lstat`) are listed.
            cpython_posix_dir_fd = {os.open, os.rename, os.stat, os.unlink, os.rmdir}
            cpython_posix_follow = {os.stat}
            with (
                unittest.mock.patch.object(bp.os, "name", "posix"),
                unittest.mock.patch.object(bp.os, "supports_dir_fd", cpython_posix_dir_fd),
                unittest.mock.patch.object(
                    bp.os, "supports_follow_symlinks", cpython_posix_follow
                ),
            ):
                assert bp._supports_dir_fd_atomic_copy() is True, (
                    "_supports_dir_fd_atomic_copy() must return True when CPython supports_dir_fd "
                    "lists os.rename/os.stat without os.replace/os.lstat"
                )
        assert len(observed_fchmod_calls) == 1, f"expected 1 fd-based fchmod call, got {observed_fchmod_calls}"
        assert isinstance(observed_fchmod_calls[0][0], int) and observed_fchmod_calls[0][0] >= 0
        assert observed_fchmod_calls[0][1] == expected_mode
        assert not stage_dir_path.exists(), "private staging dir must be cleaned up after os.replace"
        assert outside_secret.read_bytes() == outside_secret_bytes
        assert stat.S_IMODE(outside_secret.stat().st_mode) == outside_mode_before

        # 5b. Simulated mid-flight destination tampering (destination swapped into a dir/symlink
        #     during fsync) must fail closed, leave outside_secret untouched, and clean up stage_dir.
        dst_race = stage_out / "race_target.js"
        real_fsync = os.fsync

        def tamper_dst_during_fsync(fd):
            real_fsync(fd)
            try:
                os.symlink(outside_secret, dst_race)
            except OSError:
                dst_race.mkdir()

        race_failed = False
        with unittest.mock.patch.object(bp.os, "fsync", side_effect=tamper_dst_during_fsync):
            try:
                bp.safe_copy_file(src_asset, dst_race)
            except SystemExit:
                race_failed = True
        assert race_failed, "mid-flight destination swap to symlink/dir must fail closed"
        assert outside_secret.read_bytes() == outside_secret_bytes, (
            "mid-flight destination tampering must never corrupt files outside out_dir"
        )
        leftover_stages = [
            p for p in stage_out.glob(".cuesmith_studio_stage_*") if p.name != ".cuesmith_studio_stage_decoy"
        ]
        assert not leftover_stages, f"staging dir leaked after failed copy: {leftover_stages}"

        # 5c. Mid-flight staging directory rename/replacement defense:
        #     - On Windows, the pinned directory handle (no FILE_SHARE_DELETE) must block
        #       concurrent rename/rmdir of stage_dir while staging & os.replace are in flight.
        #     - On POSIX (dir_fd), even if stage_dir is renamed aside and replaced by a decoy
        #       directory mid-flight, dir_fd-pinned os.replace must still commit authentic bytes.
        dst_pinned = stage_out / "pinned_target.js"
        pinned_stage_dirs: list[Path] = []
        rename_blocked = False
        rmdir_blocked = False
        swapped_aside: Path | None = None
        decoy_dir_planted: Path | None = None

        def track_pinned_mkdtemp(*args, **kwargs):
            d = Path(real_mkdtemp(*args, **kwargs))
            pinned_stage_dirs.append(d)
            return str(d)

        def tamper_stage_dir_during_fsync(fd):
            nonlocal rename_blocked, rmdir_blocked, swapped_aside, decoy_dir_planted
            real_fsync(fd)
            assert len(pinned_stage_dirs) == 1
            sdir = pinned_stage_dirs[0]
            if os.name == "nt":
                try:
                    os.rename(sdir, stage_out / ".cuesmith_studio_hijacked")
                except OSError:
                    rename_blocked = True
                try:
                    sdir.rmdir()
                except OSError:
                    rmdir_blocked = True
            elif bp._supports_dir_fd_atomic_copy():
                swapped_aside = stage_out / ".cuesmith_studio_swapped_aside"
                os.rename(sdir, swapped_aside)
                sdir.mkdir(mode=0o700)
                decoy_dir_planted = sdir
                (sdir / f"{dst_pinned.name}.tmp").write_bytes(b"DECOY-ATTACKER-PAYLOAD\n")

        with (
            unittest.mock.patch.object(bp.tempfile, "mkdtemp", side_effect=track_pinned_mkdtemp),
            unittest.mock.patch.object(bp.os, "fsync", side_effect=tamper_stage_dir_during_fsync),
        ):
            bp.safe_copy_file(src_asset, dst_pinned)

        assert dst_pinned.read_bytes() == src_bytes, (
            "pinned staging directory copy must commit exact authentic source bytes"
        )
        if os.name == "nt":
            assert rename_blocked, (
                "Windows pinned staging directory handle must block mid-flight os.rename(stage_dir)"
            )
            assert rmdir_blocked, (
                "Windows pinned staging directory handle must block mid-flight stage_dir.rmdir()"
            )
            assert not pinned_stage_dirs[0].exists(), (
                "Windows staging directory must be removed after handle close"
            )
        elif bp._supports_dir_fd_atomic_copy():
            if swapped_aside is not None and swapped_aside.exists():
                shutil.rmtree(swapped_aside, ignore_errors=True)
            if decoy_dir_planted is not None and decoy_dir_planted.exists():
                shutil.rmtree(decoy_dir_planted, ignore_errors=True)
    print("PASS: build_studio.py destination directory/file/symlink/hardlink/private-staging guardrails verified.")


def run_node_esm_tests(bundle_dir: Path, worker_imports: list[str]) -> None:
    env_bundle_js = str((bundle_dir / "cuesmith-studio.js").resolve())
    proc = subprocess.run(
        ["node", "--input-type=module"],
        input=NODE_ESM_TEST_SCRIPT,
        cwd=str(repo_root()),
        env={
            **os.environ,
            "CUESMITH_BUNDLE_JS": env_bundle_js,
            "CUESMITH_APP_JS": str((bundle_dir / "app.js").resolve()),
            "CUESMITH_WORKER_IMPORTS": json.dumps(worker_imports),
        },
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if proc.returncode != 0:
        raise AssertionError(
            f"Node ESM test suite failed ({proc.returncode}):\n"
            f"STDOUT:\n{proc.stdout}\nSTDERR:\n{proc.stderr}"
        )
    if proc.stdout.strip():
        print(proc.stdout.strip())


def main(argv: list[str] | None = None) -> int:
    if not __debug__:
        raise SystemExit("test_studio.py requires Python assertions enabled")
    parser = argparse.ArgumentParser(
        description="Verify the assembled CueSmith Web IDE static bundle and JS ESM exports."
    )
    parser.add_argument(
        "--bundle-dir",
        type=str,
        default=None,
        help="Path to an existing assembled bundle directory (default: builds into _build/web-ide).",
    )
    args = parser.parse_args(argv)

    verify_build_script_guardrails()
    bundle_dir = (
        Path(args.bundle_dir).resolve()
        if args.bundle_dir is not None
        else build_default_bundle()
    )
    worker_imports = verify_static_bundle(bundle_dir)

    # Independent negative test: swapping cuesmith-studio.js MUST fail build-manifest SHA-256 verification.
    with tempfile.TemporaryDirectory(prefix="cuesmith_studio_tamper_") as td:
        tampered = Path(td) / "web-ide"
        shutil.copytree(bundle_dir, tampered)
        js_copy = tampered / "cuesmith-studio.js"
        changed = bytearray(js_copy.read_bytes())
        changed[len(changed) // 2] ^= 1
        js_copy.write_bytes(changed)
        tamper_caught = False
        try:
            verify_static_bundle(tampered)
        except AssertionError as exc:
            tamper_caught = "SHA-256 mismatch" in str(exc)
        assert tamper_caught, "tampered cuesmith-studio.js failed to trigger build-manifest rejection"
        js_copy.write_bytes((bundle_dir / "cuesmith-studio.js").read_bytes())
        (tampered / "unexpected.js").write_text("// unexpected\n", encoding="utf-8")
        try:
            verify_static_bundle(tampered)
        except AssertionError as exc:
            assert "unexpected bundle files" in str(exc), str(exc)
        else:
            raise AssertionError("unlisted bundle file was accepted")

    run_node_esm_tests(bundle_dir, worker_imports)
    print(f"ALL STUDIO CHECKS PASSED ({bundle_dir})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
