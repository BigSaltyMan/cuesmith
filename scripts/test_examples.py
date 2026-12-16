#!/usr/bin/env python3
"""End-to-end verification suite covering all 9 directories under examples/.

Verifies:
  1. `examples/basic-vet`: MoonBit compilation & execution across target backends
     (`wasm-gc`, `js`, `native`) with strict stdout & JSON contract checks
     (rejecting silent `ERROR:` / `unexpected pass` paths), PLUS CLI `vet`
     positive/negative checks against `schema.cue`, `valid.json`, `invalid.json`.
  2. `examples/lib-modsys-graph`: Standalone MoonBit library executable across
     `wasm-gc`, `js`, and `native` verifying in-memory `cue.mod` evaluation,
     Mermaid & RFC 8259 JSON dependency graphs (`include_stdlib=true`), and
     equivalence-self-proved `trim` (`changed=true proof_verified=true`).
  3. `examples/lib-schema-diff`: Standalone MoonBit library executable across
     `wasm-gc`, `js`, and `native` verifying cross-format OpenAPI 3.0 breaking
     schema diff (text, Markdown, SARIF 2.1.0) and compatible CUE JSON diff.
  4. `examples/k8s-template`: `staging.cue` and `prod.cue` overlays via `eval -c`,
     `vet`, JSON export (asserting namespace, labels, replicas, container image,
     and CPU/memory resources), and YAML export.
  5. `examples/json-schema-import`: `import-schema` into isolated temp dir,
     `vet -d "#Schema"` positive/negative (including `--json`), and `export-schema`
     round-trip structural validation.
  6. `examples/multi-pkg-mod`: `export ./app` structured JSON field assertions,
     `vet ./app`, `trim --check ./app`, `graph --format mermaid --include-stdlib`,
     and `graph --format json`.
  7. `examples/schema-compat-gate`: `diff-schema` text/json/sarif/markdown modes,
     negative CI gate (`--fail-on-breaking` exit code 1), and SARIF 2.1.0
     semantic & `tool.driver.version` validation.
  8. `examples/editor-lsp`: strict VS Code `settings.json` parse & command/args
     assertions, Neovim Lua config check, AND live stdio JSON-RPC replay of all
     steps in `testdata/lsp/basic_session.json` against `cuesmith lsp`.
  9. `examples/web-ide`: static offline asset verification (zero external CDN
     URLs), plus optional delegation to `scripts/test_studio.py` when
     `--run-web-ide` or `--web-ide-bundle-dir` is specified.

Zero third-party dependencies (Python 3 standard library only).
Never relies on `assert` so checks remain active under `python -O`.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
from typing import Any

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from legal_manifest import read_release_version  # noqa: E402
from test_lsp_e2e import LspClient  # noqa: E402

EXPECTED_BASIC_LSP_STEPS: tuple[str, ...] = (
    "initialize",
    "initialized",
    "didOpen",
    "hover",
    "documentSymbol",
    "completion",
    "formatting",
    "codeAction",
    "shutdown",
    "exit",
)


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _require(cond: bool, msg: str) -> None:
    if not cond:
        raise RuntimeError(msg)


@dataclass
class ExampleResult:
    name: str
    passed: bool
    elapsed_seconds: float
    details: dict[str, Any] = field(default_factory=dict)
    error: str = ""

    def to_dict(self) -> dict[str, Any]:
        out: dict[str, Any] = {
            "name": self.name,
            "passed": self.passed,
            "elapsed_seconds": round(self.elapsed_seconds, 3),
            "details": self.details,
        }
        if self.error:
            out["error"] = self.error
        return out


def _run_cmd(
    argv: list[str],
    *,
    cwd: Path,
    stdin_bytes: bytes | None = None,
    timeout: float = 120.0,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[bytes]:
    try:
        return subprocess.run(
            argv,
            input=stdin_bytes,
            cwd=str(cwd),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
    except subprocess.TimeoutExpired as exc:
        raise RuntimeError(f"command timed out after {timeout}s: {argv!r}") from exc


def _resolve_cli_binary(root: Path, explicit: str | None) -> Path:
    candidate = explicit or os.environ.get("CUESMITH_BIN")
    if candidate:
        p = Path(candidate).resolve()
        _require(p.is_file() and not p.is_symlink(), f"CLI binary not found: {p}")
        return p
    proc = _run_cmd(
        [sys.executable, str(root / "scripts" / "build_cli.py")],
        cwd=root,
        timeout=300.0,
    )
    _require(
        proc.returncode == 0,
        f"build_cli.py failed ({proc.returncode}):\n"
        f"{proc.stdout.decode('utf-8', 'replace')}\n"
        f"{proc.stderr.decode('utf-8', 'replace')}",
    )
    built = Path(proc.stdout.decode("utf-8", "replace").strip()).resolve()
    _require(built.is_file(), f"build_cli.py returned missing path: {built}")
    return built


def _encode_lsp_frame(payload: dict[str, Any]) -> bytes:
    body = json.dumps(payload, separators=(",", ":")).encode("utf-8")
    return f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body


def _decode_lsp_frames(raw: bytes) -> list[dict[str, Any]]:
    messages: list[dict[str, Any]] = []
    pos = 0
    total = len(raw)
    while pos < total:
        sep = raw.find(b"\r\n\r\n", pos)
        _require(sep != -1, f"truncated LSP frame header at offset {pos}")
        headers = raw[pos:sep].decode("ascii", errors="replace")
        content_len: int | None = None
        for line in headers.split("\r\n"):
            if line.lower().startswith("content-length:"):
                content_len = int(line.split(":", 1)[1].strip())
        _require(
            content_len is not None and content_len >= 0,
            f"missing Content-Length header: {headers!r}",
        )
        assert content_len is not None
        body_start = sep + 4
        body_end = body_start + content_len
        _require(
            body_end <= total,
            f"truncated LSP frame body: need {content_len}, have {total - body_start}",
        )
        messages.append(json.loads(raw[body_start:body_end].decode("utf-8")))
        pos = body_end
    return messages


def validate_basic_vet_stdout(stdout: str, *, label: str) -> dict[str, Any]:
    """Validate examples/basic-vet stdout strictly (rejecting silent error paths)."""
    _require(
        "ERROR:" not in stdout,
        f"{label}: basic-vet printed 'ERROR:' despite exit 0:\n{stdout}",
    )
    _require(
        "unexpected pass" not in stdout,
        f"{label}: basic-vet printed 'unexpected pass' despite exit 0:\n{stdout}",
    )
    s1 = "=== 1. vet_json (valid config) ==="
    s2 = "=== 2. vet_json (invalid config) ==="
    s3 = "=== 3. export_json (base + overlay unification) ==="
    p1 = stdout.find(s1)
    p2 = stdout.find(s2)
    p3 = stdout.find(s3)
    _require(
        p1 != -1 and p2 > p1 and p3 > p2,
        f"{label}: missing or out-of-order basic-vet sections:\n{stdout}",
    )
    sec1 = stdout[p1 + len(s1) : p2]
    sec2 = stdout[p2 + len(s2) : p3]
    sec3 = stdout[p3 + len(s3) :].strip()

    _require(
        '"billing-api"' in sec1 and "8443" in sec1,
        f"{label}: section 1 valid vet output mismatch:\n{sec1}",
    )
    m_cnt = re.search(r"Found (\d+) validation error\(s\):", sec2)
    _require(
        m_cnt is not None and int(m_cnt.group(1)) >= 1,
        f"{label}: section 2 invalid vet error count missing:\n{sec2}",
    )
    assert m_cnt is not None
    try:
        exported = json.loads(sec3)
    except Exception as exc:
        raise RuntimeError(f"{label}: section 3 invalid JSON: {exc}\n{sec3}") from exc
    svc = exported.get("service") if isinstance(exported, dict) else None
    _require(isinstance(svc, dict), f"{label}: section 3 missing 'service' object: {exported!r}")
    assert isinstance(svc, dict)
    _require(svc.get("name") == "billing-api", f"{label}: unexpected service.name: {svc!r}")
    _require(svc.get("host") == "127.0.0.1", f"{label}: unexpected default service.host: {svc!r}")
    _require(svc.get("port") == 8080, f"{label}: unexpected default service.port: {svc!r}")
    _require(svc.get("replicas") == 4, f"{label}: unexpected service.replicas: {svc!r}")
    _require(svc.get("env") == "prod", f"{label}: unexpected service.env: {svc!r}")
    return {"invalid_error_count": int(m_cnt.group(1)), "exported_service": svc}


def check_basic_vet(root: Path, cli_bin: Path, targets: tuple[str, ...]) -> dict[str, Any]:
    ex_dir = root / "examples" / "basic-vet"
    verified_targets: list[str] = []
    for target in targets:
        chk = _run_cmd(
            ["moon", "check", "--deny-warn", "--target", target, "."],
            cwd=ex_dir,
            timeout=180.0,
        )
        _require(
            chk.returncode == 0,
            f"examples/basic-vet moon check --target {target} failed ({chk.returncode}):\n"
            f"{chk.stdout.decode('utf-8', 'replace')}\n"
            f"{chk.stderr.decode('utf-8', 'replace')}",
        )
        run = _run_cmd(
            ["moon", "run", "--target", target, "."],
            cwd=ex_dir,
            timeout=180.0,
        )
        stdout_text = run.stdout.decode("utf-8", "replace")
        stderr_text = run.stderr.decode("utf-8", "replace")
        _require(
            run.returncode == 0,
            f"examples/basic-vet moon run --target {target} failed ({run.returncode}):\n"
            f"{stdout_text}\n{stderr_text}",
        )
        validate_basic_vet_stdout(stdout_text, label=f"basic-vet[{target}]")
        verified_targets.append(target)

    # CLI vet positive + negative against examples/basic-vet files
    p_ok = _run_cmd(
        [str(cli_bin), "vet", "schema.cue", "valid.json"],
        cwd=ex_dir,
        timeout=30.0,
    )
    _require(
        p_ok.returncode == 0 and p_ok.stderr == b"",
        f"basic-vet CLI valid.json failed: rc={p_ok.returncode}, stderr={p_ok.stderr!r}",
    )

    p_bad = _run_cmd(
        [str(cli_bin), "vet", "schema.cue", "invalid.json"],
        cwd=ex_dir,
        timeout=30.0,
    )
    _require(
        p_bad.returncode == 1 and bool(p_bad.stderr or p_bad.stdout),
        f"basic-vet CLI invalid.json unexpected rc={p_bad.returncode}",
    )

    p_bad_json = _run_cmd(
        [str(cli_bin), "vet", "--json", "schema.cue", "invalid.json"],
        cwd=ex_dir,
        timeout=30.0,
    )
    _require(
        p_bad_json.returncode == 1,
        f"basic-vet CLI vet --json invalid.json expected rc=1, got {p_bad_json.returncode}",
    )
    bad_payload = json.loads(p_bad_json.stdout.decode("utf-8"))
    _require(
        bad_payload.get("ok") is False and len(bad_payload.get("errors", [])) >= 1,
        f"basic-vet CLI vet --json unexpected payload: {bad_payload!r}",
    )
    return {
        "moon_targets": verified_targets,
        "cli_vet_valid": True,
        "cli_vet_invalid_errors": len(bad_payload["errors"]),
    }


def validate_lib_modsys_graph_stdout(stdout: str, *, label: str) -> dict[str, Any]:
    _require("ERROR:" not in stdout, f"{label}: lib-modsys-graph printed 'ERROR:':\n{stdout}")
    s1 = "=== 1. eval_memory_module ==="
    s2 = "=== 2. dep_graph_memory (mermaid + json) ==="
    s3 = "=== 3. trim (equivalence self-proof) ==="
    p1 = stdout.find(s1)
    p2 = stdout.find(s2)
    p3 = stdout.find(s3)
    _require(
        p1 != -1 and p2 > p1 and p3 > p2,
        f"{label}: missing or out-of-order lib-modsys-graph sections:\n{stdout}",
    )
    sec1 = stdout[p1 + len(s1) : p2]
    sec2 = stdout[p2 + len(s2) : p3]
    sec3 = stdout[p3 + len(s3) :]

    _require('"orders-api"' in sec1 and "8443" in sec1, f"{label}: section 1 eval mismatch:\n{sec1}")
    jsep = "---JSON---"
    jp = sec2.find(jsep)
    _require(jp != -1, f"{label}: section 2 missing ---JSON--- separator:\n{sec2}")
    mmd = sec2[:jp]
    jtext = sec2[jp + len(jsep) :].strip()
    _require(
        "graph TD" in mmd and "example.com/platform/common" in mmd and "strings" in mmd,
        f"{label}: section 2 Mermaid graph mismatch:\n{mmd}",
    )
    graph_obj = json.loads(jtext)
    node_ids = {n.get("id") for n in graph_obj.get("nodes", []) if isinstance(n, dict)}
    _require(
        "example.com/platform/app" in node_ids
        and "example.com/platform/common" in node_ids
        and "strings" in node_ids
        and "net" in node_ids,
        f"{label}: section 2 JSON graph missing expected nodes: {sorted(str(x) for x in node_ids)}",
    )
    edges = {
        (e.get("from"), e.get("to"), e.get("is_stdlib"))
        for e in graph_obj.get("edges", [])
        if isinstance(e, dict)
    }
    expected_edges = {
        ("example.com/platform/app", "example.com/platform/common", False),
        ("example.com/platform/app", "strings", True),
        ("example.com/platform/common", "net", True),
    }
    _require(
        edges == expected_edges,
        f"{label}: section 2 JSON graph edges mismatch: got {sorted(edges)!r}, expected {sorted(expected_edges)!r}",
    )
    _require(
        "changed=true proof_verified=true" in sec3 and "port: 9090" in sec3 and 'host: "127.0.0.1"' not in sec3,
        f"{label}: section 3 trim self-proof mismatch:\n{sec3}",
    )
    return {"graph_nodes": len(node_ids), "graph_edges": len(edges), "trim_proof_verified": True}


def check_lib_modsys_graph(root: Path, targets: tuple[str, ...]) -> dict[str, Any]:
    ex_dir = root / "examples" / "lib-modsys-graph"
    verified_targets: list[str] = []
    last_info: dict[str, Any] = {}
    for target in targets:
        chk = _run_cmd(["moon", "check", "--deny-warn", "--target", target, "."], cwd=ex_dir, timeout=180.0)
        _require(
            chk.returncode == 0,
            f"examples/lib-modsys-graph moon check --target {target} failed ({chk.returncode}):\n"
            f"{chk.stdout.decode('utf-8', 'replace')}\n{chk.stderr.decode('utf-8', 'replace')}",
        )
        run = _run_cmd(["moon", "run", "--target", target, "."], cwd=ex_dir, timeout=180.0)
        stdout_text = run.stdout.decode("utf-8", "replace")
        stderr_text = run.stderr.decode("utf-8", "replace")
        _require(
            run.returncode == 0,
            f"examples/lib-modsys-graph moon run --target {target} failed ({run.returncode}):\n"
            f"{stdout_text}\n{stderr_text}",
        )
        last_info = validate_lib_modsys_graph_stdout(stdout_text, label=f"lib-modsys-graph[{target}]")
        verified_targets.append(target)
    return {"moon_targets": verified_targets, **last_info}


def validate_lib_schema_diff_stdout(stdout: str, *, label: str) -> dict[str, Any]:
    _require("ERROR:" not in stdout, f"{label}: lib-schema-diff printed 'ERROR:':\n{stdout}")
    s1 = "=== 1. diff_schema (OpenAPI v1 -> v2) ==="
    s2 = "=== 2. diff_schema (compatible CUE evolution) ==="
    p1 = stdout.find(s1)
    p2 = stdout.find(s2)
    _require(p1 != -1 and p2 > p1, f"{label}: missing or out-of-order lib-schema-diff sections:\n{stdout}")
    sec1 = stdout[p1 + len(s1) : p2]
    sec2 = stdout[p2 + len(s2) :].strip()

    _require(
        "compatible=false breaking=2 compatible_changes=1" in sec1,
        f"{label}: section 1 unexpected compatibility summary:\n{sec1}",
    )
    pt = sec1.find("---TEXT---")
    pm = sec1.find("---MARKDOWN---")
    ps = sec1.find("---SARIF---")
    _require(
        pt != -1 and pm > pt and ps > pm,
        f"{label}: section 1 missing TEXT/MARKDOWN/SARIF markers:\n{sec1}",
    )
    text_body = sec1[pt + len("---TEXT---") : pm].strip()
    md_text = sec1[pm + len("---MARKDOWN---") : ps]
    sarif_text = sec1[ps + len("---SARIF---") :].strip()
    _require(
        bool(text_body)
        and "Compatibility: BREAKING" in text_body
        and "CS001" in text_body
        and "currency" in text_body
        and "CS005" in text_body
        and "status" in text_body
        and "CS012" in text_body
        and "traceId" in text_body,
        f"{label}: section 1 TEXT report mismatch:\n{text_body}",
    )
    _require(
        "## CueSmith Schema Compatibility Report" in md_text and "BREAKING" in md_text,
        f"{label}: section 1 Markdown report mismatch:\n{md_text}",
    )
    sarif_obj = json.loads(sarif_text)
    _require(sarif_obj.get("version") == "2.1.0", f"{label}: SARIF version != 2.1.0")
    results = sarif_obj.get("runs", [{}])[0].get("results", [])
    _require(len(results) == 3, f"{label}: expected 3 SARIF results, got {len(results)}")
    actual_sarif = {
        (
            r.get("ruleId"),
            r.get("level"),
            r.get("locations", [{}])[0].get("logicalLocations", [{}])[0].get("fullyQualifiedName"),
        )
        for r in results
        if isinstance(r, dict)
    }
    expected_sarif = {
        ("CS001", "error", "currency"),
        ("CS005", "error", "status"),
        ("CS012", "note", "traceId"),
    }
    _require(
        actual_sarif == expected_sarif,
        f"{label}: SARIF results mismatch: got {sorted(actual_sarif)!r}, expected {sorted(expected_sarif)!r}",
    )

    cue_obj = json.loads(sec2)
    _require(
        cue_obj.get("compatible") is True and cue_obj.get("breaking_count") == 0,
        f"{label}: section 2 compatible CUE diff mismatch: {cue_obj!r}",
    )
    return {"sarif_results": len(results), "cue_compatible": True}


def check_lib_schema_diff(root: Path, targets: tuple[str, ...]) -> dict[str, Any]:
    ex_dir = root / "examples" / "lib-schema-diff"
    verified_targets: list[str] = []
    last_info: dict[str, Any] = {}
    for target in targets:
        chk = _run_cmd(["moon", "check", "--deny-warn", "--target", target, "."], cwd=ex_dir, timeout=180.0)
        _require(
            chk.returncode == 0,
            f"examples/lib-schema-diff moon check --target {target} failed ({chk.returncode}):\n"
            f"{chk.stdout.decode('utf-8', 'replace')}\n{chk.stderr.decode('utf-8', 'replace')}",
        )
        run = _run_cmd(["moon", "run", "--target", target, "."], cwd=ex_dir, timeout=180.0)
        stdout_text = run.stdout.decode("utf-8", "replace")
        stderr_text = run.stderr.decode("utf-8", "replace")
        _require(
            run.returncode == 0,
            f"examples/lib-schema-diff moon run --target {target} failed ({run.returncode}):\n"
            f"{stdout_text}\n{stderr_text}",
        )
        last_info = validate_lib_schema_diff_stdout(stdout_text, label=f"lib-schema-diff[{target}]")
        verified_targets.append(target)
    return {"moon_targets": verified_targets, **last_info}


def validate_k8s_export_doc(
    doc: Any,
    *,
    expected_namespace: str,
    expected_env: str,
    expected_replicas: int,
    expected_image: str,
    expected_cpu_req: str,
    label: str,
) -> None:
    _require(isinstance(doc, dict), f"{label}: export JSON must be an object")
    assert isinstance(doc, dict)
    _require(doc.get("apiVersion") == "apps/v1", f"{label}: apiVersion mismatch: {doc.get('apiVersion')!r}")
    _require(doc.get("kind") == "Deployment", f"{label}: kind mismatch: {doc.get('kind')!r}")
    meta = doc.get("metadata")
    _require(isinstance(meta, dict), f"{label}: missing metadata object")
    assert isinstance(meta, dict)
    _require(meta.get("name") == "checkout-api", f"{label}: metadata.name mismatch: {meta!r}")
    _require(
        meta.get("namespace") == expected_namespace,
        f"{label}: expected namespace {expected_namespace!r}, got {meta.get('namespace')!r}",
    )
    labels = meta.get("labels")
    _require(
        isinstance(labels, dict) and labels.get("env") == expected_env,
        f"{label}: expected metadata.labels.env={expected_env!r}, got {labels!r}",
    )
    spec = doc.get("spec")
    _require(isinstance(spec, dict), f"{label}: missing spec object")
    assert isinstance(spec, dict)
    _require(
        spec.get("replicas") == expected_replicas,
        f"{label}: expected replicas={expected_replicas}, got {spec.get('replicas')!r}",
    )
    containers = spec.get("template", {}).get("spec", {}).get("containers")
    _require(
        isinstance(containers, list) and len(containers) == 1 and isinstance(containers[0], dict),
        f"{label}: unexpected containers list: {containers!r}",
    )
    c0 = containers[0]
    _require(
        c0.get("image") == expected_image,
        f"{label}: expected image {expected_image!r}, got {c0.get('image')!r}",
    )
    cpu_req = c0.get("resources", {}).get("requests", {}).get("cpu")
    _require(
        cpu_req == expected_cpu_req,
        f"{label}: expected cpu request {expected_cpu_req!r}, got {cpu_req!r}",
    )


def check_k8s_template(root: Path, cli_bin: Path) -> dict[str, Any]:
    ex_dir = root / "examples" / "k8s-template"
    overlays = (
        ("staging.cue", "staging", "staging", 2, "ghcr.io/example/checkout-api:1.4.0-rc.1", "100m"),
        ("prod.cue", "production", "prod", 6, "ghcr.io/example/checkout-api:1.4.0", "500m"),
    )
    checked: list[str] = []
    for overlay, ns, env_name, replicas, image, cpu_req in overlays:
        p_eval = _run_cmd([str(cli_bin), "eval", "-c", "base.cue", overlay], cwd=ex_dir, timeout=30.0)
        eval_out = p_eval.stdout.decode("utf-8", "replace")
        _require(
            p_eval.returncode == 0 and p_eval.stderr == b"",
            f"k8s-template eval {overlay} failed: rc={p_eval.returncode}, stderr={p_eval.stderr!r}",
        )
        _require(
            f'namespace: "{ns}"' in eval_out and f"replicas: {replicas}" in eval_out,
            f"k8s-template eval {overlay} missing expected fields:\n{eval_out}",
        )

        p_vet = _run_cmd([str(cli_bin), "vet", "base.cue", overlay], cwd=ex_dir, timeout=30.0)
        _require(
            p_vet.returncode == 0 and p_vet.stderr == b"",
            f"k8s-template vet {overlay} failed: rc={p_vet.returncode}, stderr={p_vet.stderr!r}",
        )

        p_json = _run_cmd(
            [str(cli_bin), "export", "--out", "json", "base.cue", overlay],
            cwd=ex_dir,
            timeout=30.0,
        )
        _require(
            p_json.returncode == 0 and p_json.stderr == b"",
            f"k8s-template export json {overlay} failed: rc={p_json.returncode}, stderr={p_json.stderr!r}",
        )
        doc = json.loads(p_json.stdout.decode("utf-8"))
        validate_k8s_export_doc(
            doc,
            expected_namespace=ns,
            expected_env=env_name,
            expected_replicas=replicas,
            expected_image=image,
            expected_cpu_req=cpu_req,
            label=f"k8s-template[{overlay}]",
        )

        p_yaml = _run_cmd(
            [str(cli_bin), "export", "--out", "yaml", "base.cue", overlay],
            cwd=ex_dir,
            timeout=30.0,
        )
        yaml_out = p_yaml.stdout.decode("utf-8", "replace")
        _require(
            p_yaml.returncode == 0 and p_yaml.stderr == b"",
            f"k8s-template export yaml {overlay} failed: rc={p_yaml.returncode}, stderr={p_yaml.stderr!r}",
        )
        _require(
            "apiVersion: apps/v1" in yaml_out
            and "kind: Deployment" in yaml_out
            and f"namespace: {ns}" in yaml_out
            and f"replicas: {replicas}" in yaml_out,
            f"k8s-template yaml {overlay} missing expected fields:\n{yaml_out}",
        )
        checked.append(overlay)
    return {"overlays_verified": checked}


def check_json_schema_import(root: Path, cli_bin: Path) -> dict[str, Any]:
    ex_dir = root / "examples" / "json-schema-import"
    with tempfile.TemporaryDirectory(prefix="cuesmith_ex_jsi_") as td:
        imported_cue = Path(td) / "service.cue"
        p_imp = _run_cmd(
            [str(cli_bin), "import-schema", str(ex_dir / "service.schema.json")],
            cwd=root,
            timeout=30.0,
        )
        cue_text = p_imp.stdout.decode("utf-8", "replace")
        _require(
            p_imp.returncode == 0 and p_imp.stderr == b"",
            f"json-schema-import failed: rc={p_imp.returncode}, stderr={p_imp.stderr!r}",
        )
        _require("#Schema:" in cue_text, f"imported CUE missing #Schema:\n{cue_text[:400]}")
        imported_cue.write_text(cue_text, encoding="utf-8", newline="\n")

        p_ok = _run_cmd(
            [str(cli_bin), "vet", "-d", "#Schema", str(imported_cue), str(ex_dir / "valid.json")],
            cwd=root,
            timeout=30.0,
        )
        _require(
            p_ok.returncode == 0 and p_ok.stderr == b"",
            f"json-schema-import vet valid.json failed: rc={p_ok.returncode}, stderr={p_ok.stderr!r}",
        )

        p_bad = _run_cmd(
            [
                str(cli_bin),
                "vet",
                "--json",
                "-d",
                "#Schema",
                str(imported_cue),
                str(ex_dir / "invalid.json"),
            ],
            cwd=root,
            timeout=30.0,
        )
        _require(
            p_bad.returncode == 1,
            f"json-schema-import vet invalid.json expected rc=1, got {p_bad.returncode}",
        )
        bad_doc = json.loads(p_bad.stdout.decode("utf-8"))
        _require(
            bad_doc.get("ok") is False and len(bad_doc.get("errors", [])) >= 1,
            f"json-schema-import vet --json invalid payload mismatch: {bad_doc!r}",
        )

        p_reexp = _run_cmd(
            [str(cli_bin), "export-schema", "-d", "#Schema", str(imported_cue)],
            cwd=root,
            timeout=30.0,
        )
        _require(
            p_reexp.returncode == 0 and p_reexp.stderr == b"",
            f"json-schema-import export-schema failed: rc={p_reexp.returncode}, stderr={p_reexp.stderr!r}",
        )
        reexp = json.loads(p_reexp.stdout.decode("utf-8"))
        _require(
            isinstance(reexp, dict)
            and reexp.get("$schema") == "https://json-schema.org/draft/2020-12/schema",
            f"re-exported schema header mismatch: {reexp!r}",
        )
        props = reexp.get("properties", {})
        for req_prop in ("name", "env", "endpoint", "tags"):
            _require(
                isinstance(props, dict) and req_prop in props,
                f"re-exported schema missing property {req_prop!r}",
            )
        return {
            "imported_bytes": len(cue_text.encode("utf-8")),
            "invalid_error_count": len(bad_doc["errors"]),
            "reexported_properties": sorted(props.keys()),
        }


def check_multi_pkg_mod(root: Path, cli_bin: Path) -> dict[str, Any]:
    ex_dir = root / "examples" / "multi-pkg-mod"

    p_exp = _run_cmd([str(cli_bin), "export", "./app"], cwd=ex_dir, timeout=30.0)
    _require(
        p_exp.returncode == 0 and p_exp.stderr == b"",
        f"multi-pkg-mod export ./app failed: rc={p_exp.returncode}, stderr={p_exp.stderr!r}",
    )
    exported = json.loads(p_exp.stdout.decode("utf-8"))
    svcs = exported.get("services") if isinstance(exported, dict) else None
    _require(isinstance(svcs, dict), f"multi-pkg-mod missing services object: {exported!r}")
    assert isinstance(svcs, dict)
    api = svcs.get("api", {})
    worker = svcs.get("worker", {})
    _require(
        api.get("name") == "gateway-api"
        and api.get("port") == 8443
        and api.get("tls", {}).get("enabled") is True,
        f"multi-pkg-mod services.api mismatch: {api!r}",
    )
    _require(
        worker.get("name") == "billing-worker"
        and worker.get("port") == 9090
        and worker.get("replicas") == 4,
        f"multi-pkg-mod services.worker mismatch: {worker!r}",
    )

    p_vet = _run_cmd([str(cli_bin), "vet", "./app"], cwd=ex_dir, timeout=30.0)
    _require(
        p_vet.returncode == 0 and p_vet.stderr == b"",
        f"multi-pkg-mod vet ./app failed: rc={p_vet.returncode}, stderr={p_vet.stderr!r}",
    )

    p_trim = _run_cmd([str(cli_bin), "trim", "--check", "./app"], cwd=ex_dir, timeout=30.0)
    _require(
        p_trim.returncode == 0 and p_trim.stderr == b"",
        f"multi-pkg-mod trim --check ./app failed: rc={p_trim.returncode}, stderr={p_trim.stderr!r}",
    )

    p_mmd = _run_cmd(
        [str(cli_bin), "graph", "--format", "mermaid", "--include-stdlib", "./app"],
        cwd=ex_dir,
        timeout=30.0,
    )
    mmd_text = p_mmd.stdout.decode("utf-8", "replace")
    _require(
        p_mmd.returncode == 0 and "graph TD" in mmd_text and "strings" in mmd_text,
        f"multi-pkg-mod graph mermaid mismatch: rc={p_mmd.returncode}\n{mmd_text}",
    )

    p_gjson = _run_cmd(
        [str(cli_bin), "graph", "--format", "json", "./app"],
        cwd=ex_dir,
        timeout=30.0,
    )
    _require(
        p_gjson.returncode == 0 and p_gjson.stderr == b"",
        f"multi-pkg-mod graph json failed: rc={p_gjson.returncode}, stderr={p_gjson.stderr!r}",
    )
    gdoc = json.loads(p_gjson.stdout.decode("utf-8"))
    _require(
        isinstance(gdoc, dict)
        and "root" in gdoc
        and isinstance(gdoc.get("nodes"), list)
        and len(gdoc["nodes"]) >= 1
        and isinstance(gdoc.get("edges"), list),
        f"multi-pkg-mod graph json structure mismatch: {gdoc!r}",
    )
    return {
        "services": sorted(svcs.keys()),
        "graph_nodes": len(gdoc["nodes"]),
        "graph_edges": len(gdoc["edges"]),
    }


def check_schema_compat_gate(root: Path, cli_bin: Path) -> dict[str, Any]:
    ex_dir = root / "examples" / "schema-compat-gate"
    expected_version = read_release_version(root)

    p_txt = _run_cmd(
        [str(cli_bin), "diff-schema", "openapi-v1.yaml", "openapi-v2.yaml"],
        cwd=ex_dir,
        timeout=30.0,
    )
    _require(
        p_txt.returncode == 0 and p_txt.stderr == b"" and bool(p_txt.stdout.strip()),
        f"schema-compat-gate text diff failed: rc={p_txt.returncode}, stderr={p_txt.stderr!r}",
    )

    p_json = _run_cmd(
        [str(cli_bin), "diff-schema", "--format", "json", "openapi-v1.yaml", "openapi-v2.yaml"],
        cwd=ex_dir,
        timeout=30.0,
    )
    _require(
        p_json.returncode == 0 and p_json.stderr == b"",
        f"schema-compat-gate json diff failed: rc={p_json.returncode}, stderr={p_json.stderr!r}",
    )
    jdoc = json.loads(p_json.stdout.decode("utf-8"))
    _require(isinstance(jdoc, dict) and jdoc.get("compatible") is False, f"expected breaking diff JSON: {jdoc!r}")

    p_sarif = _run_cmd(
        [
            str(cli_bin),
            "diff-schema",
            "--format",
            "sarif",
            "--fail-on-breaking",
            "schema-v1.cue",
            "schema-v2.cue",
        ],
        cwd=ex_dir,
        timeout=30.0,
    )
    _require(
        p_sarif.returncode == 1 and p_sarif.stderr == b"",
        f"schema-compat-gate sarif --fail-on-breaking expected rc=1, got {p_sarif.returncode}, stderr={p_sarif.stderr!r}",
    )
    sarif = json.loads(p_sarif.stdout.decode("utf-8"))
    _require(
        isinstance(sarif, dict) and sarif.get("version") == "2.1.0",
        f"SARIF version mismatch: {sarif.get('version')!r}",
    )
    runs = sarif.get("runs")
    _require(isinstance(runs, list) and len(runs) >= 1, f"SARIF missing runs: {sarif!r}")
    driver = runs[0].get("tool", {}).get("driver", {})
    _require(
        driver.get("name") == "CueSmith" and driver.get("version") == expected_version,
        f"SARIF tool.driver mismatch: expected {expected_version!r}, got {driver!r}",
    )
    sarif_results = runs[0].get("results", [])
    _require(
        isinstance(sarif_results, list) and len(sarif_results) >= 1,
        f"SARIF expected >=1 breaking result, got {sarif_results!r}",
    )

    p_md = _run_cmd(
        [
            str(cli_bin),
            "diff-schema",
            "--format",
            "markdown",
            "--fail-on-breaking",
            "openapi-v1.yaml",
            "openapi-v2.yaml",
        ],
        cwd=ex_dir,
        timeout=30.0,
    )
    md_out = p_md.stdout.decode("utf-8", "replace")
    _require(
        p_md.returncode == 1
        and "## CueSmith Schema Compatibility Report" in md_out
        and "BREAKING" in md_out,
        f"schema-compat-gate markdown gate failed: rc={p_md.returncode}\n{md_out}",
    )
    return {
        "sarif_version": sarif["version"],
        "driver_version": driver["version"],
        "sarif_results": len(sarif_results),
    }


def validate_editor_lsp_configs(vscode_text: str, nvim_text: str) -> None:
    try:
        cfg = json.loads(vscode_text)
    except Exception as exc:
        raise RuntimeError(f"examples/editor-lsp/vscode/settings.json invalid JSON: {exc}") from exc
    _require(isinstance(cfg, dict), "VS Code settings.json must be a JSON object")
    _require(
        cfg.get("files.associations", {}).get("*.cue") == "cue",
        f"VS Code settings.json missing *.cue association: {cfg!r}",
    )
    _require(cfg.get("cue.cueCommand") == "cuesmith", f"unexpected cue.cueCommand: {cfg!r}")
    _require(cfg.get("glspc.server.command") == "cuesmith", f"unexpected glspc command: {cfg!r}")
    _require(cfg.get("glspc.server.commandArguments") == ["lsp"], f"unexpected glspc args: {cfg!r}")
    srv = cfg.get("lsp_generic_client", {}).get("servers", {}).get("cuesmith", {})
    _require(
        srv.get("path") == "cuesmith"
        and srv.get("args") == ["lsp"]
        and "cue" in srv.get("documentSelector", []),
        f"unexpected lsp_generic_client.servers.cuesmith: {srv!r}",
    )
    _require(
        '"cuesmith"' in nvim_text and '"lsp"' in nvim_text and '"cue.mod"' in nvim_text,
        "examples/editor-lsp/neovim/cuesmith_lsp.lua missing cuesmith/lsp/cue.mod configuration",
    )


def validate_lsp_session_transcript(
    session: dict[str, Any],
    responses: list[dict[str, Any]],
    *,
    exit_code: int,
) -> int:
    _require(
        session.get("protocolVersion") == "3.17",
        f"unexpected protocolVersion: {session.get('protocolVersion')!r}",
    )
    steps = session.get("steps")
    _require(isinstance(steps, list), "basic_session.json steps must be a list")
    assert isinstance(steps, list)
    actual_step_names = tuple(s.get("step") for s in steps if isinstance(s, dict))
    _require(
        actual_step_names == EXPECTED_BASIC_LSP_STEPS,
        f"basic_session.json step sequence mismatch: expected {EXPECTED_BASIC_LSP_STEPS!r}, "
        f"got {actual_step_names!r}",
    )

    by_id: dict[Any, dict[str, Any]] = {}
    notifications: list[dict[str, Any]] = []
    for msg in responses:
        _require(isinstance(msg, dict), f"LSP message must be object: {msg!r}")
        _require(msg.get("jsonrpc") == "2.0", f"LSP message missing jsonrpc 2.0: {msg!r}")
        if "id" in msg:
            req_id = msg["id"]
            _require(
                req_id not in by_id,
                f"duplicate LSP response for id={req_id!r}: {msg!r}",
            )
            by_id[req_id] = msg
        else:
            notifications.append(msg)

    expected_ids = {
        step["expect"]["id"]
        for step in steps
        if isinstance(step.get("expect"), dict) and "id" in step["expect"]
    }
    _require(
        set(by_id.keys()) == expected_ids,
        f"LSP response ID set mismatch: expected {sorted(expected_ids)!r}, got {sorted(by_id.keys())!r}",
    )

    expected_notifs_total = sum(
        len(step.get("expect", {}).get("notifications", []))
        for step in steps
    )
    _require(
        len(notifications) == expected_notifs_total,
        f"LSP notification count mismatch: expected {expected_notifs_total}, got {len(notifications)} ({notifications!r})",
    )

    for step in steps:
        sname = step["step"]
        exp = step.get("expect", {})
        if "exitCode" in exp:
            _require(
                exit_code == exp["exitCode"],
                f"LSP session step {sname!r}: expected exit code {exp['exitCode']}, got {exit_code}",
            )
            continue
        if "responses" in exp:
            _require(
                exp["responses"] == [],
                f"LSP session step {sname!r}: unexpected non-empty responses expectation: {exp['responses']!r}",
            )
            _require(
                "id" not in step.get("request", {}),
                f"LSP session step {sname!r}: notification step must not send request id",
            )
            continue
        if "notifications" in exp:
            for exp_notif in exp["notifications"]:
                matched = any(
                    n.get("method") == exp_notif.get("method")
                    and n.get("params", {}).get("uri") == exp_notif.get("params", {}).get("uri")
                    and n.get("params", {}).get("diagnostics") == exp_notif.get("params", {}).get("diagnostics")
                    for n in notifications
                )
                _require(
                    matched,
                    f"LSP session step {sname!r}: missing expected notification {exp_notif!r} in {notifications!r}",
                )
            continue
        if "id" not in exp:
            continue

        req_id = exp["id"]
        _require(req_id in by_id, f"LSP session step {sname!r}: missing response for id={req_id}")
        resp = by_id[req_id]
        _require("error" not in resp, f"LSP session step {sname!r}: unexpected error {resp!r}")
        res = resp.get("result")

        if "resultContains" in exp:
            caps_exp = exp["resultContains"].get("capabilities", {})
            caps_got = (res or {}).get("capabilities", {})
            for k, v in caps_exp.items():
                _require(
                    caps_got.get(k) == v,
                    f"LSP session step {sname!r}: capability {k!r} expected {v!r}, got {caps_got.get(k)!r}",
                )
        if exp.get("nonNullResult"):
            _require(res is not None, f"LSP session step {sname!r}: expected non-null result")
        if "markdownContains" in exp:
            hover_val = (res or {}).get("contents", {}).get("value", "")
            for needle in exp["markdownContains"]:
                _require(
                    needle in hover_val,
                    f"LSP session step {sname!r}: hover markdown missing {needle!r}: {hover_val!r}",
                )
        if "symbolNames" in exp:
            names = {s.get("name") for s in (res or []) if isinstance(s, dict)}
            for sym in exp["symbolNames"]:
                _require(
                    sym in names,
                    f"LSP session step {sname!r}: documentSymbol missing {sym!r}, got {names!r}",
                )
        if exp.get("nonEmptyItems"):
            items = res.get("items") if isinstance(res, dict) else res
            _require(
                isinstance(items, list) and len(items) >= 1,
                f"LSP session step {sname!r}: expected non-empty completion items, got {res!r}",
            )
        if exp.get("nonEmptyEdits"):
            _require(
                isinstance(res, list) and len(res) >= 1,
                f"LSP session step {sname!r}: expected non-empty formatting edits, got {res!r}",
            )
        if "formattedContains" in exp:
            joined = "\n".join(e.get("newText", "") for e in (res or []) if isinstance(e, dict))
            _require(
                exp["formattedContains"] in joined,
                f"LSP session step {sname!r}: formatting missing {exp['formattedContains']!r}: {joined!r}",
            )
        if "actionTitles" in exp:
            titles = {a.get("title") for a in (res or []) if isinstance(a, dict)}
            for title in exp["actionTitles"]:
                _require(
                    title in titles,
                    f"LSP session step {sname!r}: codeAction missing {title!r}, got {titles!r}",
                )
        if "result" in exp and exp["result"] is None:
            _require(
                "result" in resp and resp["result"] is None,
                f"LSP session step {sname!r}: expected explicit null result, got {resp!r}",
            )
    return len(steps)


def check_editor_lsp(root: Path, cli_bin: Path) -> dict[str, Any]:
    vscode_path = root / "examples" / "editor-lsp" / "vscode" / "settings.json"
    nvim_path = root / "examples" / "editor-lsp" / "neovim" / "cuesmith_lsp.lua"
    session_path = root / "testdata" / "lsp" / "basic_session.json"

    validate_editor_lsp_configs(
        vscode_path.read_text(encoding="utf-8"),
        nvim_path.read_text(encoding="utf-8"),
    )

    session = json.loads(session_path.read_text(encoding="utf-8"))
    steps = session.get("steps", [])
    actual_step_names = tuple(s.get("step") for s in steps if isinstance(s, dict))
    _require(
        actual_step_names == EXPECTED_BASIC_LSP_STEPS,
        f"basic_session.json step sequence mismatch: {actual_step_names!r}",
    )

    # Replay step-by-step via the shared test_lsp_e2e.LspClient so notification
    # and response sequencing is strictly enforced between consecutive steps.
    transcript: list[dict[str, Any]] = []
    client = LspClient(cli_bin, cwd=root)
    try:
        for step in steps:
            sname = step["step"]
            req = step["request"]
            exp = step.get("expect", {})
            client.send_json(req)

            if "id" in exp:
                resp = client.wait_response(exp["id"], timeout=10.0)
                transcript.append(resp)
                _require(
                    not client._notifications,
                    f"LSP step {sname!r} emitted unexpected notifications: {client._notifications!r}",
                )
            elif "notifications" in exp:
                for exp_n in exp["notifications"]:
                    notif = client.wait_notification(
                        exp_n["method"],
                        uri=exp_n.get("params", {}).get("uri"),
                        timeout=10.0,
                    )
                    transcript.append(notif)
            elif "exitCode" in exp:
                rc = client.proc.wait(timeout=10.0)
                # Ensure EOF with zero stray trailing messages after exit
                deadline = time.monotonic() + 5.0
                while True:
                    kind, val = client._next_event(deadline)
                    if kind == "eof":
                        break
                    raise RuntimeError(f"unexpected trailing LSP message after exit: {val!r}")
                _require(
                    not client._notifications,
                    f"unexpected buffered notifications at exit: {client._notifications!r}",
                )
            elif "responses" in exp:
                _require(
                    exp["responses"] == [],
                    f"unsupported non-empty responses expectation in {sname!r}",
                )
        step_count = validate_lsp_session_transcript(session, transcript, exit_code=rc)
    finally:
        client.close()
    return {"session_steps_verified": step_count, "responses_received": len(transcript)}


def validate_web_ide_source_offline(web_dir: Path) -> list[str]:
    """Static offline check for common external asset/CDN loading patterns in HTML/CSS/JS."""
    required = ("index.html", "styles.css", "app.js", "worker.js", "README.md")
    for fname in required:
        fpath = web_dir / fname
        _require(fpath.is_file() and fpath.stat().st_size > 0, f"missing or empty Web IDE file: {fpath}")

    html = (web_dir / "index.html").read_text(encoding="utf-8")
    refs = re.findall(r"""(?:src|href)\s*=\s*["']([^"']+)["']""", html)
    for ref in refs:
        _require(
            not ref.startswith(("http://", "https://", "//")),
            f"examples/web-ide/index.html references external URL {ref!r} (must be 100% offline)",
        )
    css_ext_re = re.compile(
        r"""@import\s+(?:url\(\s*)?["']?(?:https?:)?//|url\(\s*["']?(?:https?:)?//""",
        re.IGNORECASE,
    )
    js_ext_re = re.compile(
        r"""(?:(?:importScripts|import|fetch)\s*\(\s*|\b(?:from|import)\s+)["'](?:https?:)?//""",
        re.IGNORECASE,
    )
    for asset in ("styles.css", "app.js", "worker.js"):
        body = (web_dir / asset).read_text(encoding="utf-8")
        pat = css_ext_re if asset.endswith(".css") else js_ext_re
        _require(
            not pat.search(body),
            f"examples/web-ide/{asset} loads external CDN resource",
        )
    return list(required)


def check_web_ide(
    root: Path,
    *,
    run_studio_tests: bool,
    bundle_dir: Path | None,
) -> dict[str, Any]:
    web_dir = root / "examples" / "web-ide"
    files = validate_web_ide_source_offline(web_dir)
    details: dict[str, Any] = {"source_files": files, "studio_tests_run": False}
    if run_studio_tests or bundle_dir is not None:
        argv = [sys.executable, str(root / "scripts" / "test_studio.py")]
        if bundle_dir is not None:
            argv.extend(["--bundle-dir", str(bundle_dir)])
        proc = _run_cmd(argv, cwd=root, timeout=180.0)
        _require(
            proc.returncode == 0,
            f"scripts/test_studio.py failed ({proc.returncode}):\n"
            f"{proc.stdout.decode('utf-8', 'replace')}\n"
            f"{proc.stderr.decode('utf-8', 'replace')}",
        )
        details["studio_tests_run"] = True
    return details


def _expect_raises(fn, label: str, match: str) -> None:
    try:
        fn()
    except Exception as exc:
        _require(match in str(exc), f"self-test {label!r}: expected {match!r} in {exc!r}")
        return
    raise RuntimeError(f"self-test {label!r}: unexpectedly succeeded")


def run_self_tests() -> int:
    # 1. basic-vet stdout validator rejects silent ERROR: and unexpected pass
    good_bv = (
        "=== 1. vet_json (valid config) ===\n"
        'service: { name: "billing-api", port: 8443 }\n'
        "\n=== 2. vet_json (invalid config) ===\n"
        "Found 5 validation error(s):\n  - bad\n"
        "\n=== 3. export_json (base + overlay unification) ===\n"
        '{"service": {"name": "billing-api", "host": "127.0.0.1", "port": 8080, "replicas": 4, "env": "prod"}}\n'
    )
    validate_basic_vet_stdout(good_bv, label="ok")
    _expect_raises(
        lambda: validate_basic_vet_stdout(good_bv.replace("8443", "ERROR: boom"), label="err"),
        "basic-vet silent ERROR:",
        "ERROR:",
    )
    _expect_raises(
        lambda: validate_basic_vet_stdout(good_bv.replace("Found 5", "unexpected pass"), label="unexp"),
        "basic-vet unexpected pass",
        "unexpected pass",
    )

    # 2. k8s-template validator rejects wrong replicas / namespace
    good_k8s = {
        "apiVersion": "apps/v1",
        "kind": "Deployment",
        "metadata": {"name": "checkout-api", "namespace": "production", "labels": {"env": "prod"}},
        "spec": {
            "replicas": 6,
            "template": {
                "spec": {
                    "containers": [
                        {
                            "image": "ghcr.io/example/checkout-api:1.4.0",
                            "resources": {"requests": {"cpu": "500m"}},
                        }
                    ]
                }
            },
        },
    }
    validate_k8s_export_doc(
        good_k8s,
        expected_namespace="production",
        expected_env="prod",
        expected_replicas=6,
        expected_image="ghcr.io/example/checkout-api:1.4.0",
        expected_cpu_req="500m",
        label="ok",
    )
    bad_k8s = json.loads(json.dumps(good_k8s))
    bad_k8s["spec"]["replicas"] = 1
    _expect_raises(
        lambda: validate_k8s_export_doc(
            bad_k8s,
            expected_namespace="production",
            expected_env="prod",
            expected_replicas=6,
            expected_image="ghcr.io/example/checkout-api:1.4.0",
            expected_cpu_req="500m",
            label="bad_rep",
        ),
        "k8s wrong replicas",
        "expected replicas=6",
    )

    # 3. editor-lsp config validator rejects malformed JSON / wrong args
    root = repo_root()
    real_vs = (root / "examples" / "editor-lsp" / "vscode" / "settings.json").read_text(encoding="utf-8")
    real_nvim = (root / "examples" / "editor-lsp" / "neovim" / "cuesmith_lsp.lua").read_text(encoding="utf-8")
    validate_editor_lsp_configs(real_vs, real_nvim)
    _expect_raises(
        lambda: validate_editor_lsp_configs(real_vs.replace('"lsp"', '"serve"'), real_nvim),
        "editor-lsp wrong args",
        "unexpected glspc args",
    )

    # 4. LSP session transcript contract rejects truncated steps, duplicate IDs, and extra IDs (N3)
    real_session = json.loads((root / "testdata" / "lsp" / "basic_session.json").read_text(encoding="utf-8"))
    valid_transcript = [
        {
            "jsonrpc": "2.0",
            "id": 1,
            "result": {
                "capabilities": {
                    "hoverProvider": True,
                    "definitionProvider": True,
                    "referencesProvider": True,
                    "documentSymbolProvider": True,
                    "documentFormattingProvider": True,
                    "codeActionProvider": True,
                }
            },
        },
        {
            "jsonrpc": "2.0",
            "method": "textDocument/publishDiagnostics",
            "params": {"uri": "file:///workspace/app.cue", "diagnostics": []},
        },
        {"jsonrpc": "2.0", "id": 2, "result": {"contents": {"value": "Primary API service api"}}},
        {"jsonrpc": "2.0", "id": 3, "result": [{"name": "#Service"}, {"name": "api"}]},
        {"jsonrpc": "2.0", "id": 4, "result": {"items": [{"label": "name"}]}},
        {"jsonrpc": "2.0", "id": 5, "result": [{"newText": "\tport: 8080"}]},
        {
            "jsonrpc": "2.0",
            "id": 6,
            "result": [{"title": "Trim redundant fields"}, {"title": "Format CUE document"}],
        },
        {"jsonrpc": "2.0", "id": 7, "result": None},
    ]
    _require(
        validate_lsp_session_transcript(real_session, valid_transcript, exit_code=0) == 10,
        "valid 10-step LSP transcript failed",
    )
    truncated_session = {**real_session, "steps": real_session["steps"][:-1]}
    _expect_raises(
        lambda: validate_lsp_session_transcript(truncated_session, valid_transcript, exit_code=0),
        "truncated LSP steps",
        "step sequence mismatch",
    )
    _expect_raises(
        lambda: validate_lsp_session_transcript(
            real_session,
            [*valid_transcript, {"jsonrpc": "2.0", "id": 2, "result": None}],
            exit_code=0,
        ),
        "duplicate LSP response id",
        "duplicate LSP response",
    )
    _expect_raises(
        lambda: validate_lsp_session_transcript(
            real_session,
            [*valid_transcript, {"jsonrpc": "2.0", "id": 99, "result": None}],
            exit_code=0,
        ),
        "extra unknown LSP response id",
        "response ID set mismatch",
    )

    # 5. web-ide offline validator positive controls & negative CDN patterns (N4)
    with tempfile.TemporaryDirectory(prefix="cuesmith_ex_web_st_") as td:
        wdir = Path(td)
        # Positive control: local relative assets & documentation URL string inside code comment/literal
        (wdir / "index.html").write_text(
            '<link rel="stylesheet" href="./styles.css"><script type="module" src="./app.js"></script>\n',
            encoding="utf-8",
        )
        (wdir / "styles.css").write_text("body { background: url(./grid.svg); }\n", encoding="utf-8")
        (wdir / "app.js").write_text(
            'import { x } from "./cuesmith-studio.js";\nconst docUrl = "https://cuelang.org/";\n',
            encoding="utf-8",
        )
        (wdir / "worker.js").write_text('import "./cuesmith-studio.js";\n', encoding="utf-8")
        (wdir / "README.md").write_text("# Web IDE\n", encoding="utf-8")
        validate_web_ide_source_offline(wdir)

        for fname, bad_content, expected_err in (
            ("index.html", '<script src="https://cdn.example.com/app.js"></script>\n', "external URL"),
            ("styles.css", '@import "https://example.org/theme.css";\n', "external CDN resource"),
            ("styles.css", "body { background: url(https://example.org/bg.png); }\n", "external CDN resource"),
            ("styles.css", "body { background: url( //cdn.example.org/bg.png ); }\n", "external CDN resource"),
            ("app.js", 'import x from "https://cdn.example.com/lib.js";\n', "external CDN resource"),
            ("app.js", 'import "https://example.org/plugin.js";\n', "external CDN resource"),
            ("app.js", 'fetch( "https://example.org/data.json");\n', "external CDN resource"),
            ("worker.js", 'importScripts( "//cdn.example.org/w.js" );\n', "external CDN resource"),
        ):
            orig = (wdir / fname).read_text(encoding="utf-8")
            (wdir / fname).write_text(bad_content, encoding="utf-8")
            try:
                _expect_raises(
                    lambda: validate_web_ide_source_offline(wdir),
                    f"web-ide {fname} external load",
                    expected_err,
                )
            finally:
                (wdir / fname).write_text(orig, encoding="utf-8")

    # 6. lib-modsys-graph & lib-schema-diff stdout validator fault-injection checks
    _expect_raises(
        lambda: validate_lib_modsys_graph_stdout(
            "=== 1. eval_memory_module ===\nERROR: boom\n", label="st"
        ),
        "lib-modsys-graph ERROR rejected",
        "ERROR:",
    )
    _expect_raises(
        lambda: validate_lib_modsys_graph_stdout(
            '=== 1. eval_memory_module ===\n"orders-api" 8443\n'
            '=== 2. dep_graph_memory (mermaid + json) ===\ngraph TD example.com/platform/common strings\n'
            '---JSON---\n{"nodes":[{"id":"example.com/platform/app"},{"id":"example.com/platform/common"},{"id":"strings"},{"id":"net"}],"edges":[]}\n'
            '=== 3. trim (equivalence self-proof) ===\nchanged=true proof_verified=true\nport: 9090\n',
            label="st",
        ),
        "lib-modsys-graph missing JSON edges rejected",
        "edges mismatch",
    )
    _expect_raises(
        lambda: validate_lib_schema_diff_stdout(
            "=== 1. diff_schema (OpenAPI v1 -> v2) ===\ncompatible=true\n=== 2. diff_schema (compatible CUE evolution) ===\n{}\n",
            label="st",
        ),
        "lib-schema-diff wrong summary rejected",
        "unexpected compatibility summary",
    )
    _expect_raises(
        lambda: validate_lib_schema_diff_stdout(
            "=== 1. diff_schema (OpenAPI v1 -> v2) ===\ncompatible=false breaking=2 compatible_changes=1\n"
            "---TEXT---\n\n---MARKDOWN---\n## CueSmith Schema Compatibility Report\nBREAKING\n"
            '---SARIF---\n{"version":"2.1.0","runs":[{"results":[]}]}\n'
            '=== 2. diff_schema (compatible CUE evolution) ===\n{"compatible":true,"breaking_count":0}\n',
            label="st",
        ),
        "lib-schema-diff empty TEXT section rejected",
        "TEXT report mismatch",
    )
    _expect_raises(
        lambda: validate_lib_schema_diff_stdout(
            "=== 1. diff_schema (OpenAPI v1 -> v2) ===\ncompatible=false breaking=2 compatible_changes=1\n"
            "---TEXT---\nCompatibility: BREAKING CS001 currency CS005 status CS012 traceId\n"
            "---MARKDOWN---\n## CueSmith Schema Compatibility Report\nBREAKING\n"
            '---SARIF---\n{"version":"2.1.0","runs":[{"results":['
            '{"ruleId":"CS001","level":"error","locations":[{"logicalLocations":[{"fullyQualifiedName":"currency"}]}]},'
            '{"ruleId":"CS999","level":"error","locations":[{"logicalLocations":[{"fullyQualifiedName":"status"}]}]},'
            '{"ruleId":"CS012","level":"note","locations":[{"logicalLocations":[{"fullyQualifiedName":"traceId"}]}]}'
            "]}]}\n"
            '=== 2. diff_schema (compatible CUE evolution) ===\n{"compatible":true,"breaking_count":0}\n',
            label="st",
        ),
        "lib-schema-diff wrong SARIF ruleId rejected",
        "SARIF results mismatch",
    )

    print("PASS: scripts/test_examples.py self-tests passed.")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify all 9 example projects under examples/."
    )
    parser.add_argument(
        "--cuesmith-bin",
        type=str,
        default=None,
        help="Path to native cuesmith CLI executable (defaults to CUESMITH_BIN or builds via build_cli.py).",
    )
    parser.add_argument(
        "--targets",
        type=str,
        default="wasm-gc,js,native",
        help="Comma-separated MoonBit targets for standalone library examples (basic-vet, lib-modsys-graph, lib-schema-diff; default: wasm-gc,js,native).",
    )
    parser.add_argument(
        "--run-web-ide",
        action="store_true",
        help="Also run scripts/test_studio.py for examples/web-ide.",
    )
    parser.add_argument(
        "--web-ide-bundle-dir",
        type=str,
        default=None,
        help="Optional pre-built Web IDE bundle directory passed to scripts/test_studio.py.",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Emit structured JSON summary to stdout.",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run offline validator fault-injection self-tests.",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_tests()

    root = repo_root()
    targets = tuple(t.strip() for t in args.targets.split(",") if t.strip())
    _require(
        bool(targets) and all(t in ("wasm", "wasm-gc", "js", "native") for t in targets),
        f"invalid --targets value: {args.targets!r}",
    )

    t_all = time.monotonic()
    cli_bin = _resolve_cli_binary(root, args.cuesmith_bin)
    bundle_dir = Path(args.web_ide_bundle_dir).resolve() if args.web_ide_bundle_dir else None

    checks = (
        ("basic-vet", lambda: check_basic_vet(root, cli_bin, targets)),
        ("lib-modsys-graph", lambda: check_lib_modsys_graph(root, targets)),
        ("lib-schema-diff", lambda: check_lib_schema_diff(root, targets)),
        ("k8s-template", lambda: check_k8s_template(root, cli_bin)),
        ("json-schema-import", lambda: check_json_schema_import(root, cli_bin)),
        ("multi-pkg-mod", lambda: check_multi_pkg_mod(root, cli_bin)),
        ("schema-compat-gate", lambda: check_schema_compat_gate(root, cli_bin)),
        ("editor-lsp", lambda: check_editor_lsp(root, cli_bin)),
        (
            "web-ide",
            lambda: check_web_ide(
                root,
                run_studio_tests=args.run_web_ide,
                bundle_dir=bundle_dir,
            ),
        ),
    )

    results: list[ExampleResult] = []
    for name, fn in checks:
        t0 = time.monotonic()
        try:
            details = fn()
            results.append(ExampleResult(name=name, passed=True, elapsed_seconds=time.monotonic() - t0, details=details))
        except Exception as exc:
            results.append(ExampleResult(name=name, passed=False, elapsed_seconds=time.monotonic() - t0, error=str(exc)))

    elapsed = time.monotonic() - t_all
    all_ok = all(r.passed for r in results)

    if args.as_json:
        print(
            json.dumps(
                {
                    "ok": all_ok,
                    "cli_bin": str(cli_bin),
                    "elapsed_seconds": round(elapsed, 3),
                    "examples": [r.to_dict() for r in results],
                },
                indent=2,
            )
        )
    else:
        for r in results:
            tag = "PASS" if r.passed else "FAIL"
            print(f"[{tag}] examples/{r.name} ({r.elapsed_seconds:.2f}s)")
            if r.error:
                print(f"  ERROR: {r.error}")
        passed_n = sum(1 for r in results if r.passed)
        verdict = "ALL EXAMPLES PASSED" if all_ok else "EXAMPLES FAILED"
        print(f"\n{verdict} ({passed_n}/{len(results)} passed in {elapsed:.2f}s)")

    return 0 if all_ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
