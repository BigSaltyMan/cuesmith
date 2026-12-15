#!/usr/bin/env python3
"""Real-subprocess end-to-end tests for `cuesmith lsp` (LSP 3.17 over stdio)."""

from __future__ import annotations

import argparse
import json
import os
import queue
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from typing import Any
from urllib.parse import unquote


def repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def find_cuesmith_binary(cuesmith_bin: str | None = None) -> Path:
    if cuesmith_bin:
        p = Path(cuesmith_bin)
        if not p.is_file():
            raise AssertionError(f"--cuesmith-bin does not exist: {p}")
        return p.resolve()

    scripts_dir = str(Path(__file__).resolve().parent)
    if scripts_dir not in sys.path:
        sys.path.insert(0, scripts_dir)
    import build_cli  # noqa: E402

    binary = build_cli.build_cli()
    assert binary.is_file(), f"built binary does not exist: {binary}"
    expected_name = "cuesmith.exe" if os.name == "nt" else "cuesmith"
    assert binary.name == expected_name, f"unexpected binary name: {binary.name}"
    return binary


def path_to_uri(path: Path) -> str:
    return path.resolve().as_uri()


def norm_uri(uri: str) -> str:
    if uri.startswith("file:///") and len(uri) >= 10 and uri[9] == ":":
        return "file:///" + uri[8].upper() + ":" + unquote(uri[10:])
    return unquote(uri)


def run_cli(
    binary: Path,
    args: list[str],
    *,
    stdin_bytes: bytes | None = None,
    cwd: Path | None = None,
    timeout: float = 10.0,
) -> subprocess.CompletedProcess[bytes]:
    return subprocess.run(
        [str(binary), *args],
        input=stdin_bytes,
        cwd=str(cwd) if cwd is not None else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout,
    )


def encode_lsp_frame(payload: dict[str, Any] | str) -> bytes:
    body = (
        payload.encode("utf-8")
        if isinstance(payload, str)
        else json.dumps(payload, ensure_ascii=False).encode("utf-8")
    )
    header = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii")
    return header + body


class LspClient:
    """Timeout-safe binary Content-Length JSON-RPC 2.0 client over stdio."""

    def __init__(self, binary: Path, *, cwd: Path | None = None) -> None:
        self.proc = subprocess.Popen(
            [str(binary), "lsp"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            cwd=str(cwd) if cwd is not None else None,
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

        self._reader_thread = threading.Thread(
            target=self._read_stdout_loop, daemon=True
        )
        self._stderr_thread = threading.Thread(
            target=self._read_stderr_loop, daemon=True
        )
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
                            (
                                "err",
                                RuntimeError(
                                    f"trailing partial LSP frame at EOF: {bytes(buf)!r}"
                                ),
                            )
                        )
                    self._queue.put(("eof", None))
                    return
                buf.extend(chunk)
                while True:
                    sep = buf.find(b"\r\n\r\n")
                    if sep == -1:
                        break
                    header_bytes = bytes(buf[:sep])
                    content_length: int | None = None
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
                    payload_bytes = bytes(buf[sep + 4 : total_needed])
                    del buf[:total_needed]
                    msg = json.loads(payload_bytes.decode("utf-8"))
                    self._queue.put(("msg", msg))
        except Exception as exc:
            self._queue.put(("err", exc))

    def stderr_text(self) -> str:
        return b"".join(self._stderr_chunks).decode("utf-8", errors="replace")

    def send_raw(self, raw: bytes) -> None:
        assert self.proc.stdin is not None
        self.proc.stdin.write(raw)
        self.proc.stdin.flush()

    def send_json(self, obj: dict[str, Any]) -> None:
        self.send_raw(encode_lsp_frame(obj))

    def _next_event(self, deadline: float) -> tuple[str, Any]:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise TimeoutError(
                f"timed out waiting for LSP message; stderr={self.stderr_text()!r}"
            )
        try:
            kind, val = self._queue.get(timeout=remaining)
        except queue.Empty as exc:
            raise TimeoutError(
                f"timed out waiting for LSP message; stderr={self.stderr_text()!r}"
            ) from exc
        if kind == "err":
            raise RuntimeError(
                f"LSP reader error: {val}; stderr={self.stderr_text()!r}"
            )
        return kind, val

    def request(
        self, method: str, params: Any = None, *, timeout: float = 10.0
    ) -> dict[str, Any]:
        req_id = self._next_id
        self._next_id += 1
        payload: dict[str, Any] = {
            "jsonrpc": "2.0",
            "id": req_id,
            "method": method,
        }
        if params is not None:
            payload["params"] = params
        self.send_json(payload)
        return self.wait_response(req_id, timeout=timeout)

    def wait_response(self, req_id: Any, *, timeout: float = 10.0) -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        while True:
            kind, val = self._next_event(deadline)
            if kind == "eof":
                raise EOFError(
                    f"LSP server closed stdout before response id={req_id!r}; "
                    f"stderr={self.stderr_text()!r}"
                )
            if "id" in val and val["id"] == req_id and "method" not in val:
                return val
            if "method" in val and "id" not in val:
                self._notifications.append(val)
            else:
                raise AssertionError(f"unexpected JSON-RPC message while waiting for {req_id}: {val}")

    def notify(self, method: str, params: Any = None) -> None:
        payload: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if params is not None:
            payload["params"] = params
        self.send_json(payload)

    def wait_notification(
        self, method: str, *, uri: str | None = None, timeout: float = 10.0
    ) -> dict[str, Any]:
        for idx, msg in enumerate(self._notifications):
            if msg.get("method") != method:
                continue
            if uri is not None and norm_uri(msg.get("params", {}).get("uri", "")) != norm_uri(uri):
                continue
            return self._notifications.pop(idx)

        deadline = time.monotonic() + timeout
        while True:
            kind, val = self._next_event(deadline)
            if kind == "eof":
                raise EOFError(
                    f"LSP server closed stdout before notification {method!r}; "
                    f"stderr={self.stderr_text()!r}"
                )
            if val.get("method") == method and (
                uri is None
                or norm_uri(val.get("params", {}).get("uri", "")) == norm_uri(uri)
            ):
                return val
            if "method" in val and "id" not in val:
                self._notifications.append(val)
            else:
                raise AssertionError(f"unexpected message while waiting for {method}: {val}")

    def shutdown_and_exit(self, *, timeout: float = 10.0) -> int:
        resp = self.request("shutdown", None, timeout=timeout)
        assert resp.get("result") is None and "error" not in resp, resp
        self.notify("exit", None)
        rc = self.proc.wait(timeout=timeout)
        self._closed = True
        self._reader_thread.join(timeout=2.0)
        self._stderr_thread.join(timeout=2.0)
        return rc

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        try:
            if self.proc.stdin is not None:
                self.proc.stdin.close()
        except OSError:
            pass
        if self.proc.poll() is None:
            try:
                self.proc.wait(timeout=2.0)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=2.0)
        self._reader_thread.join(timeout=2.0)
        self._stderr_thread.join(timeout=2.0)

    def __enter__(self) -> LspClient:
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.close()


def initialize_client(
    client: LspClient, root_uri: str | None = None
) -> dict[str, Any]:
    params: dict[str, Any] = {
        "processId": os.getpid(),
        "rootUri": root_uri,
        "capabilities": {
            "textDocument": {
                "hover": {"contentFormat": ["markdown", "plaintext"]},
                "documentSymbol": {"hierarchicalDocumentSymbolSupport": True},
                "completion": {"completionItem": {"snippetSupport": False}},
                "codeAction": {},
            }
        },
    }
    resp = client.request("initialize", params)
    assert "error" not in resp, resp
    result = resp["result"]
    client.notify("initialized", {})
    return result


# ---------------------------------------------------------------------------
# Test 1: CLI help & flag validation
# ---------------------------------------------------------------------------
def test_cli_flags(binary: Path, tmp: Path) -> None:
    p_help = run_cli(binary, ["lsp", "--help"], cwd=tmp)
    assert p_help.returncode == 0, (p_help.returncode, p_help.stderr)
    assert b"lsp" in p_help.stdout.lower(), p_help.stdout
    assert p_help.stderr == b"", p_help.stderr

    p_subhelp = run_cli(binary, ["help", "lsp"], cwd=tmp)
    assert p_subhelp.returncode == 0, (p_subhelp.returncode, p_subhelp.stderr)
    assert b"lsp" in p_subhelp.stdout.lower(), p_subhelp.stdout

    p_bad = run_cli(binary, ["lsp", "--bad-flag"], cwd=tmp)
    assert p_bad.returncode == 2, (
        f"expected exit 2 for cuesmith lsp --bad-flag, got {p_bad.returncode}: "
        f"stdout={p_bad.stdout!r}, stderr={p_bad.stderr!r}"
    )
    assert p_bad.stdout == b"", p_bad.stdout
    assert len(p_bad.stderr) > 0

    p_pos = run_cli(binary, ["lsp", "unexpected.cue"], cwd=tmp)
    assert p_pos.returncode == 2, (
        f"expected exit 2 for positional arg on lsp, got {p_pos.returncode}"
    )
    assert p_pos.stdout == b"", p_pos.stdout
    assert len(p_pos.stderr) > 0


# ---------------------------------------------------------------------------
# Test 2: initialize capabilities & initialized
# ---------------------------------------------------------------------------
def test_initialize_capabilities(binary: Path, tmp: Path) -> None:
    with LspClient(binary, cwd=tmp) as client:
        init_res = initialize_client(client, root_uri=path_to_uri(tmp))
        caps = init_res["capabilities"]
        # LSP 3.17 defaults positionEncoding to "utf-16" when omitted or explicitly set
        assert caps.get("positionEncoding", "utf-16") == "utf-16", caps
        sync = caps["textDocumentSync"]
        assert isinstance(sync, dict), sync
        assert sync.get("openClose") is True, sync
        assert sync.get("change") == 2, f"expected incremental change=2, got {sync}"
        assert sync.get("save", {}).get("includeText") is True, sync

        # All capability providers enabled
        assert caps.get("hoverProvider") is True, caps
        assert caps.get("definitionProvider") is True, caps
        assert caps.get("referencesProvider") is True, caps
        assert caps.get("documentSymbolProvider") is True, caps
        assert caps.get("workspaceSymbolProvider") is True, caps
        comp = caps.get("completionProvider")
        assert isinstance(comp, dict) and "." in comp.get("triggerCharacters", []), caps
        assert caps.get("documentFormattingProvider") is True, caps
        assert caps.get("codeActionProvider") is True, caps
        assert caps.get("inlayHintProvider") is True, caps
        # Without client prepareSupport capability, renameProvider must be boolean True
        assert caps.get("renameProvider") is True, caps
        sem = caps.get("semanticTokensProvider")
        assert isinstance(sem, dict) and sem.get("range") is True, caps
        assert sem.get("full") == {"delta": False}, caps
        legend = sem.get("legend", {})
        assert len(legend.get("tokenTypes", [])) == 12, caps
        assert len(legend.get("tokenModifiers", [])) == 4, caps

        rc = client.shutdown_and_exit()
        assert rc == 0, f"expected exit 0, got {rc}; stderr={client.stderr_text()}"
        assert client.stderr_text() == "", client.stderr_text()

    with LspClient(binary, cwd=tmp) as client2:
        init_res2 = client2.request(
            "initialize",
            {
                "processId": None,
                "rootUri": path_to_uri(tmp),
                "capabilities": {
                    "textDocument": {"rename": {"prepareSupport": True}},
                    "workspace": {"workspaceEdit": {"documentChanges": True}},
                },
            },
        )["result"]
        client2.notify("initialized", {})
        assert init_res2["capabilities"].get("renameProvider") == {
            "prepareProvider": True
        }, init_res2
        assert client2.shutdown_and_exit() == 0


# ---------------------------------------------------------------------------
# Test 3: publishDiagnostics syntax -> fix -> lattice conflict -> fix
# ---------------------------------------------------------------------------
def test_diagnostics_incremental_lifecycle(binary: Path, tmp: Path) -> None:
    doc_path = tmp / "diag_test.cue"
    uri = path_to_uri(doc_path)
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))

        # 1. didOpen with syntax error
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": "a: {\n",
                }
            },
        )
        n1 = client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        assert len(n1["params"]["diagnostics"]) >= 1, n1

        # 2. Incremental didChange fixing syntax error -> []
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 2},
                "contentChanges": [
                    {
                        "range": {
                            "start": {"line": 0, "character": 3},
                            "end": {"line": 1, "character": 0},
                        },
                        "text": "1\n",
                    }
                ],
            },
        )
        n2 = client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        assert n2["params"]["diagnostics"] == [], n2

        # 3. Incremental didChange introducing lattice conflict -> non-empty diagnostics
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 3},
                "contentChanges": [
                    {
                        "range": {
                            "start": {"line": 1, "character": 0},
                            "end": {"line": 1, "character": 0},
                        },
                        "text": 'b: a & "bad"\n',
                    }
                ],
            },
        )
        n3 = client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        assert len(n3["params"]["diagnostics"]) >= 1, n3

        # 4. Incremental didChange fixing lattice conflict -> []
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 4},
                "contentChanges": [
                    {
                        "range": {
                            "start": {"line": 1, "character": 7},
                            "end": {"line": 1, "character": 12},
                        },
                        "text": "1",
                    }
                ],
            },
        )
        n4 = client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        assert n4["params"]["diagnostics"] == [], n4

        assert client.shutdown_and_exit() == 0


# ---------------------------------------------------------------------------
# Test 4: UTF-16 surrogate pair offsets (4-byte emoji 🚀 = 2 UTF-16 code units)
# ---------------------------------------------------------------------------
def test_utf16_surrogate_pairs(binary: Path, tmp: Path) -> None:
    uri = path_to_uri(tmp / "emoji.cue")
    # Line 1 UTF-16 offsets:
    #   #Tag: "  (0..6)
    #   🚀       (6..8 -> 2 UTF-16 code units)
    #   ",       (8..10)
    #   ' '      (10..11)  <-- space; scalar offset 11 would be 'p', UTF-16 offset 11 is ' '
    #   port     (11..15)
    # Wait: let's double-check exact characters of `#Tag: "🚀", port: int | *8080`:
    # 0:# 1:T 2:a 3:g 4:: 5:' ' 6:" 7,8:🚀 9:" 10:, 11:' ' 12..15:port
    hover_src = '// Rocket tag\n#Tag: "🚀", port: int | *8080\n'
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))

        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": hover_src,
                }
            },
        )
        diag_ok = client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        assert diag_ok["params"]["diagnostics"] == [], diag_ok

        # Hover at character 11 (space before `port` in UTF-16) must NOT hit `port`
        hov_space = client.request(
            "textDocument/hover",
            {"textDocument": {"uri": uri}, "position": {"line": 1, "character": 11}},
        )
        assert hov_space["result"] is None, f"expected null hover on space at char 11, got {hov_space}"

        # Hover at character 12 (start of `port` in UTF-16) MUST hit `port`
        hov_port = client.request(
            "textDocument/hover",
            {"textDocument": {"uri": uri}, "position": {"line": 1, "character": 12}},
        )
        assert hov_port["result"] is not None, hov_port
        md = hov_port["result"]["contents"]["value"]
        assert "port" in md and "8080" in md, md

        # Syntax error after emoji `🚀`: `#Tag: "🚀", bad: )`
        # 0..5:"#Tag: " 6:"\"" 7,8:🚀 9:"\"" 10:"," 11:" " 12..14:"bad" 15:":" 16:" " 17:")"
        bad_syntax = '// Rocket syntax\n#Tag: "🚀", bad: )\n'
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 2},
                "contentChanges": [{"text": bad_syntax}],
            },
        )
        diag_syn = client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        syn_diags = diag_syn["params"]["diagnostics"]
        assert len(syn_diags) >= 1, diag_syn
        syn_start = syn_diags[0]["range"]["start"]
        assert syn_start == {"line": 1, "character": 17}, (
            f"expected UTF-16 syntax diagnostic start at (1, 17), got {syn_start}"
        )

        # Conflict after emoji `🚀`: `#Tag: "🚀", bad: 1 & 2`
        # Verify diagnostic range start accounts for 2 UTF-16 code units on line 1
        bad_conflict = '// Rocket conflict\n#Tag: "🚀", bad: 1 & 2\n'
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 3},
                "contentChanges": [{"text": bad_conflict}],
            },
        )
        diag_conf = client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        conf_diags = diag_conf["params"]["diagnostics"]
        assert len(conf_diags) >= 1, diag_conf
        conf_start = conf_diags[0]["range"]["start"]
        assert conf_start["line"] == 1 and conf_start["character"] >= 12, (
            f"expected UTF-16 conflict diagnostic range on line 1 after emoji, got {conf_diags}"
        )

        assert client.shutdown_and_exit() == 0


# ---------------------------------------------------------------------------
# Test 5: hover (evaluated lattice value, disjunction default, leading // doc)
# ---------------------------------------------------------------------------
def test_hover_markdown(binary: Path, tmp: Path) -> None:
    uri = path_to_uri(tmp / "hover.cue")
    src = (
        "// Server configuration schema\n"
        "#Server: {\n"
        "\thost: string\n"
        "\t// Listening TCP port\n"
        "\tport: int | *8080\n"
        "}\n"
        "api: #Server & {\n"
        '\thost: "api.internal"\n'
        "}\n"
    )
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": src,
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)

        # Hover on `port` in `#Server` (line 4, char 2)
        hov_port = client.request(
            "textDocument/hover",
            {"textDocument": {"uri": uri}, "position": {"line": 4, "character": 2}},
        )
        md_port = hov_port["result"]["contents"]["value"]
        assert "Listening TCP port" in md_port, md_port
        assert "int" in md_port and "*8080" in md_port, md_port
        assert "Default: `8080`" in md_port, md_port

        # Hover on `api` (line 6, char 1) -> evaluated lattice value
        hov_api = client.request(
            "textDocument/hover",
            {"textDocument": {"uri": uri}, "position": {"line": 6, "character": 1}},
        )
        md_api = hov_api["result"]["contents"]["value"]
        assert "api.internal" in md_api and "8080" in md_api, md_api

        assert client.shutdown_and_exit() == 0


# ---------------------------------------------------------------------------
# Tests 6, 7, 8: Multi-file cue.mod workspace (definition, references,
# documentSymbol, completion)
# ---------------------------------------------------------------------------
def test_multifile_workspace_navigation_symbols_completion(
    binary: Path, _tmp: Path
) -> None:
    with tempfile.TemporaryDirectory(prefix="cuesmith_lsp_mod_") as ws_dir:
        ws = Path(ws_dir)
        (ws / "cue.mod").mkdir(parents=True)
        (ws / "schema").mkdir(parents=True)
        (ws / "app").mkdir(parents=True)

        (ws / "cue.mod" / "module.cue").write_text(
            'module: "example.com/e2ews"\n', encoding="utf-8", newline="\n"
        )
        types_path = ws / "schema" / "types.cue"
        types_src = (
            "package schema\n\n"
            "// Canonical service contract\n"
            "#Service: {\n"
            "\tname!: string\n"
            "\tport?: int | *8080\n"
            "\ttls: {\n"
            "\t\tenabled: bool | *false\n"
            "\t}\n"
            "}\n"
        )
        types_path.write_text(types_src, encoding="utf-8", newline="\n")

        main_path = ws / "app" / "main.cue"
        main_src = (
            "package app\n\n"
            "import (\n"
            '\t"strings"\n'
            '\t"example.com/e2ews/schema"\n'
            ")\n\n"
            "svc: schema.#Service & {\n"
            "\t\n"
            "}\n"
            'check: strings.HasPrefix("api-v1", "api-")\n'
        )
        main_path.write_text(main_src, encoding="utf-8", newline="\n")

        comp_path = ws / "app" / "comp.cue"
        comp_src = (
            "package app\n\n"
            "import (\n"
            '\t"strings"\n'
            '\t"example.com/e2ews/schema"\n'
            ")\n\n"
            "a: strings.\n"
            "b: schema.\n"
        )

        types_uri = path_to_uri(types_path)
        main_uri = path_to_uri(main_path)
        comp_uri = path_to_uri(comp_path)

        with LspClient(binary, cwd=ws) as client:
            initialize_client(client, root_uri=path_to_uri(ws))

            client.notify(
                "textDocument/didOpen",
                {
                    "textDocument": {
                        "uri": main_uri,
                        "languageId": "cue",
                        "version": 1,
                        "text": main_src,
                    }
                },
            )
            diag_main = client.wait_notification(
                "textDocument/publishDiagnostics", uri=main_uri
            )
            assert diag_main["params"]["diagnostics"] == [], diag_main

            # Test 6a: definition on `schema.#Service` in app/main.cue (line 7, char 14)
            def_resp = client.request(
                "textDocument/definition",
                {
                    "textDocument": {"uri": main_uri},
                    "position": {"line": 7, "character": 14},
                },
            )
            defs = def_resp["result"]
            assert len(defs) == 1, defs
            assert norm_uri(defs[0]["uri"]) == norm_uri(types_uri), defs
            assert defs[0]["range"]["start"]["line"] == 3, defs

            # Open schema/types.cue and query references with includeDeclaration=True
            client.notify(
                "textDocument/didOpen",
                {
                    "textDocument": {
                        "uri": types_uri,
                        "languageId": "cue",
                        "version": 1,
                        "text": types_src,
                    }
                },
            )
            client.wait_notification("textDocument/publishDiagnostics", uri=types_uri)

            # Test 6b: references on `#Service` (line 3, char 2)
            refs_resp = client.request(
                "textDocument/references",
                {
                    "textDocument": {"uri": types_uri},
                    "position": {"line": 3, "character": 2},
                    "context": {"includeDeclaration": True},
                },
            )
            refs = refs_resp["result"]
            ref_uris = {norm_uri(loc["uri"]) for loc in refs}
            assert len(refs) == 2, refs
            assert norm_uri(types_uri) in ref_uris and norm_uri(main_uri) in ref_uris, refs

            # Test 7: documentSymbol hierarchical tree with selectionRange inside range
            sym_resp = client.request(
                "textDocument/documentSymbol",
                {"textDocument": {"uri": types_uri}},
            )
            syms = sym_resp["result"]
            assert len(syms) == 1 and syms[0]["name"] == "#Service", syms
            children = syms[0].get("children", [])
            child_names = [c["name"] for c in children]
            assert "name!" in child_names and "port?" in child_names and "tls" in child_names, child_names
            tls_sym = next(c for c in children if c["name"] == "tls")
            assert [c["name"] for c in tls_sym.get("children", [])] == ["enabled"], tls_sym

            def check_symbol_ranges(sym: dict[str, Any]) -> None:
                r = sym["range"]
                sr = sym["selectionRange"]
                start_le = (r["start"]["line"], r["start"]["character"]) <= (
                    sr["start"]["line"],
                    sr["start"]["character"],
                )
                end_ge = (sr["end"]["line"], sr["end"]["character"]) <= (
                    r["end"]["line"],
                    r["end"]["character"],
                )
                assert start_le and end_ge, (
                    f"selectionRange outside range for {sym['name']}: r={r}, sr={sr}"
                )
                for ch in sym.get("children", []):
                    check_symbol_ranges(ch)

            for s in syms:
                check_symbol_ranges(s)

            # Test 8a: completion inside `#Service` struct (`svc: schema.#Service & {\n\t\n}`)
            comp_svc = client.request(
                "textDocument/completion",
                {
                    "textDocument": {"uri": main_uri},
                    "position": {"line": 8, "character": 1},
                },
            )
            svc_items = comp_svc["result"]["items"]
            svc_by_label = {it["label"]: it for it in svc_items}
            assert "name" in svc_by_label and "!" in svc_by_label["name"]["detail"], svc_items
            assert "port" in svc_by_label and "?" in svc_by_label["port"]["detail"], svc_items

            # Test 8b & 8c: completion after `strings.` and `schema.`
            client.notify(
                "textDocument/didOpen",
                {
                    "textDocument": {
                        "uri": comp_uri,
                        "languageId": "cue",
                        "version": 1,
                        "text": comp_src,
                    }
                },
            )
            comp_std = client.request(
                "textDocument/completion",
                {
                    "textDocument": {"uri": comp_uri},
                    "position": {"line": 7, "character": 11},
                },
            )
            std_labels = {it["label"] for it in comp_std["result"]["items"]}
            assert "HasPrefix" in std_labels and "TrimSpace" in std_labels, std_labels

            comp_pkg = client.request(
                "textDocument/completion",
                {
                    "textDocument": {"uri": comp_uri},
                    "position": {"line": 8, "character": 10},
                },
            )
            pkg_labels = {it["label"] for it in comp_pkg["result"]["items"]}
            assert "#Service" in pkg_labels, pkg_labels

            assert client.shutdown_and_exit() == 0


# ---------------------------------------------------------------------------
# Tests 9 & 10: formatting & codeAction ("Trim redundant fields", "Format CUE document")
# ---------------------------------------------------------------------------
def test_formatting_and_code_action(binary: Path, tmp: Path) -> None:
    uri = path_to_uri(tmp / "fmt_trim.cue")
    unformatted_redundant = (
        "#Server: {\n"
        "\tname: string\n"
        "\tport: int | *8080\n"
        "}\n"
        "api: #Server & {\n"
        '\tname: "edge"\n'
        "\tport:   8080\n"
        "}\n"
    )
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": unformatted_redundant,
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)

        # Test 10: codeAction offers both "Trim redundant fields" and "Format CUE document"
        ca_resp = client.request(
            "textDocument/codeAction",
            {
                "textDocument": {"uri": uri},
                "range": {
                    "start": {"line": 0, "character": 0},
                    "end": {"line": 7, "character": 1},
                },
                "context": {"diagnostics": []},
            },
        )
        actions = {act["title"]: act for act in ca_resp["result"]}
        assert "Trim redundant fields" in actions, actions
        assert "Format CUE document" in actions, actions

        trim_edit = actions["Trim redundant fields"]["edit"]["changes"][uri][0]
        trimmed_text = trim_edit["newText"]
        assert "port: 8080" not in trimmed_text and "port:   8080" not in trimmed_text, trimmed_text
        assert 'name: "edge"' in trimmed_text, trimmed_text

        # Test 9: formatting returns edit on unformatted CUE and [] on canonical CUE
        fmt_resp = client.request(
            "textDocument/formatting",
            {
                "textDocument": {"uri": uri},
                "options": {"tabSize": 4, "insertSpaces": False},
            },
        )
        fmt_edits = fmt_resp["result"]
        assert len(fmt_edits) == 1, fmt_edits
        canonical_text = fmt_edits[0]["newText"]
        assert "\tport: 8080\n" in canonical_text, canonical_text

        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 2},
                "contentChanges": [{"text": canonical_text}],
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)

        fmt_clean = client.request(
            "textDocument/formatting",
            {
                "textDocument": {"uri": uri},
                "options": {"tabSize": 4, "insertSpaces": False},
            },
        )
        assert fmt_clean["result"] == [], fmt_clean

        assert client.shutdown_and_exit() == 0


# ---------------------------------------------------------------------------
# Test 11: Protocol resilience (-32601, -32700, -32600 after shutdown, exit 0)
# ---------------------------------------------------------------------------
def test_protocol_resilience(binary: Path, tmp: Path) -> None:
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))

        # Unknown method -> -32601
        unknown_resp = client.request("workspace/nonexistentMethod", {})
        assert unknown_resp["error"]["code"] == -32601, unknown_resp

        # Invalid JSON -> -32700 (id: null)
        client.send_raw(encode_lsp_frame("{invalid json"))
        parse_err = client.wait_response(None)
        assert parse_err["error"]["code"] == -32700, parse_err

        # shutdown -> result: null
        shut_resp = client.request("shutdown", None)
        assert shut_resp.get("result") is None and "error" not in shut_resp, shut_resp

        # Request after shutdown -> -32600
        post_shut = client.request("textDocument/formatting", {"textDocument": {"uri": "inmemory:///a.cue"}})
        assert post_shut["error"]["code"] == -32600, post_shut

        # exit after shutdown -> returncode 0
        client.notify("exit", None)
        rc = client.proc.wait(timeout=5.0)
        client._closed = True
        assert rc == 0, f"expected exit 0 after shutdown+exit, got {rc}"


# ---------------------------------------------------------------------------
# Test 12: Separate short subprocess checks (exit without shutdown -> 1, bad framing)
# ---------------------------------------------------------------------------
def test_exit_without_shutdown_and_bad_framing(binary: Path, tmp: Path) -> None:
    # 1. exit without shutdown -> returncode 1
    exit_only = encode_lsp_frame({"jsonrpc": "2.0", "method": "exit", "params": None})
    p_exit = run_cli(binary, ["lsp"], stdin_bytes=exit_only, cwd=tmp, timeout=5.0)
    assert p_exit.returncode == 1, (
        f"expected exit 1 on exit without shutdown, got {p_exit.returncode}: "
        f"stdout={p_exit.stdout!r}, stderr={p_exit.stderr!r}"
    )

    # 2. Oversized, negative, and malformed Content-Length -> clean non-zero exit without hanging
    bad_frames = [
        ("oversized", b"Content-Length: 99999999\r\n\r\n"),
        ("negative", b"Content-Length: -5\r\n\r\n"),
        ("malformed", b"Content-Length: not-a-number\r\n\r\n"),
    ]
    for label, payload in bad_frames:
        p = run_cli(binary, ["lsp"], stdin_bytes=payload, cwd=tmp, timeout=5.0)
        assert p.returncode != 0, f"{label}: expected non-zero exit, got {p.returncode}"
        assert p.stdout == b"", f"{label}: framing errors must not corrupt stdout: {p.stdout!r}"
        assert len(p.stderr) > 0, f"{label}: expected diagnostic on stderr"


def test_inlay_hints(binary: Path, tmp: Path) -> None:
    doc_path = tmp / "inlay_e2e.cue"
    uri = path_to_uri(doc_path)
    src = (
        "package demo\n\n"
        "base: 8000\n"
        "svc: {\n"
        "\tport: base + 80\n"
        "\tretry: *3 | int\n"
        "\tplain: \"ok\"\n"
        "}\n"
    )
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": src,
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        hints_resp = client.request(
            "textDocument/inlayHint",
            {
                "textDocument": {"uri": uri},
                "range": {
                    "start": {"line": 0, "character": 0},
                    "end": {"line": 20, "character": 0},
                },
            },
        )
        hints = hints_resp["result"]
        assert isinstance(hints, list), hints_resp
        labels = [h["label"] for h in hints]
        assert ": 8080" in labels, hints
        assert "= 3" in labels, hints
        assert len(labels) == 2, hints
        err_resp = client.request(
            "textDocument/inlayHint",
            {"textDocument": {"uri": uri}},
        )
        assert err_resp.get("error", {}).get("code") == -32602, err_resp
        rc = client.shutdown_and_exit()
        assert rc == 0, f"expected exit 0, got {rc}; stderr={client.stderr_text()}"
        assert client.stderr_text() == "", client.stderr_text()


def test_lsp_317_advanced_e2e(binary: Path, tmp: Path) -> None:
    ws = tmp / "adv_ws"
    other_cwd = tmp / "other_cwd"
    other_cwd.mkdir(parents=True, exist_ok=True)
    (ws / "cue.mod").mkdir(parents=True, exist_ok=True)
    (ws / "schema").mkdir(parents=True, exist_ok=True)
    (ws / "app").mkdir(parents=True, exist_ok=True)

    (ws / "cue.mod" / "module.cue").write_text(
        'module: "example.com/adv@v0"\n', encoding="utf-8"
    )
    schema_path = ws / "schema" / "service.cue"
    schema_path.write_text(
        "package schema\n\n#Service: {\n\tname: string\n\tport: int\n}\n",
        encoding="utf-8",
    )
    main_path = ws / "app" / "main.cue"
    main_src = (
        'package app\n\nimport "example.com/adv/schema"\n\n'
        'svc: schema.#Service & {\n\tname: "api"\n\tport: 8080\n}\n'
    )
    main_path.write_text(main_src, encoding="utf-8")

    main_uri = path_to_uri(main_path)
    schema_uri = path_to_uri(schema_path)

    # Start server from unrelated cwd so initialize rootUri override is tested
    with LspClient(binary, cwd=other_cwd) as client:
        init_resp = client.request(
            "initialize",
            {
                "processId": None,
                "rootUri": path_to_uri(ws),
                "capabilities": {
                    "textDocument": {"rename": {"prepareSupport": True}},
                    "workspace": {"workspaceEdit": {"documentChanges": True}},
                },
            },
        )["result"]
        assert init_resp["capabilities"].get("renameProvider") == {
            "prepareProvider": True
        }, init_resp
        client.notify("initialized", {})

        # Open ONLY app/main.cue; leave schema/service.cue closed on disk
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": main_uri,
                    "languageId": "cue",
                    "version": 4,
                    "text": main_src,
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=main_uri)

        # workspace/symbol finds closed disk schema.#Service + package entries
        ws_syms = client.request("workspace/symbol", {"query": "Service"})["result"]
        assert any(
            s["name"] == "#Service" and s["location"]["uri"] == schema_uri
            for s in ws_syms
        ), ws_syms
        ws_err = client.request("workspace/symbol", {})
        assert ws_err.get("error", {}).get("code") == -32602, ws_err

        # prepareRename + rename on schema.#Service (`main.cue` line 4 col 12)
        prep = client.request(
            "textDocument/prepareRename",
            {
                "textDocument": {"uri": main_uri},
                "position": {"line": 4, "character": 12},
            },
        )["result"]
        assert prep is not None and prep["placeholder"] == "#Service", prep

        ren = client.request(
            "textDocument/rename",
            {
                "textDocument": {"uri": main_uri},
                "position": {"line": 4, "character": 12},
                "newName": "#AppService",
            },
        )["result"]
        assert "changes" not in ren, ren
        dcs = ren["documentChanges"]
        assert len(dcs) == 2, ren
        by_uri = {dc["textDocument"]["uri"]: dc for dc in dcs}
        assert by_uri[main_uri]["textDocument"]["version"] == 4, by_uri
        assert by_uri[schema_uri]["textDocument"]["version"] is None, by_uri

        # Apply edits to disk texts, verify exact sliced "#Service" spans, and re-verify definition after rename
        def apply_edits(src: str, edits: list[dict[str, Any]]) -> str:
            lines = src.splitlines(keepends=True)
            offsets: list[int] = [0]
            for ln in lines:
                offsets.append(offsets[-1] + len(ln))

            def to_off(pos: dict[str, int]) -> int:
                return offsets[pos["line"]] + pos["character"]

            resolved = sorted(
                [(to_off(e["range"]["start"]), to_off(e["range"]["end"]), e["newText"]) for e in edits],
                reverse=True,
            )
            cur = src
            for s_off, e_off, new_t in resolved:
                assert cur[s_off:e_off] == "#Service", f"unexpected old slice: {cur[s_off:e_off]!r}"
                cur = cur[:s_off] + new_t + cur[e_off:]
            return cur

        schema_after = apply_edits(schema_path.read_text(encoding="utf-8"), by_uri[schema_uri]["edits"])
        main_after = apply_edits(main_src, by_uri[main_uri]["edits"])
        assert "#AppService: {" in schema_after, schema_after
        assert "schema.#AppService & {" in main_after, main_after
        schema_path.write_text(schema_after, encoding="utf-8")
        main_path.write_text(main_after, encoding="utf-8")
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": main_uri, "version": 5},
                "contentChanges": [{"text": main_after}],
            },
        )
        post_diag = client.wait_notification("textDocument/publishDiagnostics", uri=main_uri)
        assert post_diag["params"]["diagnostics"] == [], post_diag
        post_def = client.request(
            "textDocument/definition",
            {"textDocument": {"uri": main_uri}, "position": {"line": 4, "character": 12}},
        )["result"]
        assert len(post_def) == 1 and post_def[0]["uri"] == schema_uri, post_def

        # semanticTokens/full & range + reversed range -32602
        sem_full = client.request(
            "textDocument/semanticTokens/full",
            {"textDocument": {"uri": main_uri}},
        )["result"]
        assert isinstance(sem_full.get("data"), list) and len(sem_full["data"]) >= 15
        sem_rng = client.request(
            "textDocument/semanticTokens/range",
            {
                "textDocument": {"uri": main_uri},
                "range": {
                    "start": {"line": 4, "character": 0},
                    "end": {"line": 5, "character": 0},
                },
            },
        )["result"]
        assert 0 < len(sem_rng["data"]) < len(sem_full["data"]), sem_rng
        sem_rev = client.request(
            "textDocument/semanticTokens/range",
            {
                "textDocument": {"uri": main_uri},
                "range": {
                    "start": {"line": 5, "character": 0},
                    "end": {"line": 4, "character": 0},
                },
            },
        )
        assert sem_rev.get("error", {}).get("code") == -32602, sem_rev

        rc = client.shutdown_and_exit()
        assert rc == 0, f"expected exit 0, got {rc}; stderr={client.stderr_text()}"
        assert client.stderr_text() == "", client.stderr_text()


def test_lsp_resource_guardrails_and_session_termination(binary: Path, tmp: Path) -> None:
    # 1. Flat 5,000-key JSON object + node-count bomb (-32700) without killing server
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        big_obj = {f"k{i}": i for i in range(5000)}
        client.notify("$/bigFlatObject", big_obj)
        # Node-count bomb (262,145 JSON values, ~524 KiB < 4 MiB frame limit)
        bomb_json = "[" + ",".join(["0"] * 262144) + "]"
        client.send_raw(encode_lsp_frame(bomb_json))
        err_resp = client.wait_response(None, timeout=10.0)
        assert err_resp["error"]["code"] == -32700, err_resp
        assert "JSON value count exceeds limit" in err_resp["error"]["message"], err_resp
        # Server stays alive after -32700 and shuts down cleanly with exit 0
        rc = client.shutdown_and_exit()
        assert rc == 0, f"expected exit 0 after -32700 recovery, got {rc}"

    # 2. Oversized didOpen (> 1 MiB) emits window/showMessage error and exits with code 1
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        huge_doc = "// " + ("x" * (1048576 + 16)) + "\na: 1\n"
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": path_to_uri(tmp / "huge.cue"),
                    "languageId": "cue",
                    "version": 1,
                    "text": huge_doc,
                }
            },
        )
        show_msg = client.wait_notification("window/showMessage", timeout=10.0)
        assert show_msg["params"]["type"] == 1, show_msg
        assert "max_source_bytes" in show_msg["params"]["message"], show_msg
        rc = client.proc.wait(timeout=5.0)
        client._closed = True
        assert rc == 1, f"expected exit 1 after oversized didOpen, got {rc}"

    # 3. didChange with > 1024 contentChanges emits window/showMessage and exits with code 1
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        uri = path_to_uri(tmp / "many_changes.cue")
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": "a: 1\n",
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 2},
                "contentChanges": [
                    {
                        "range": {
                            "start": {"line": 0, "character": 0},
                            "end": {"line": 0, "character": 0},
                        },
                        "text": "",
                    }
                    for _ in range(1025)
                ],
            },
        )
        show_msg = client.wait_notification("window/showMessage", timeout=10.0)
        assert show_msg["params"]["type"] == 1, show_msg
        assert "contentChanges" in show_msg["params"]["message"], show_msg
        rc = client.proc.wait(timeout=5.0)
        client._closed = True
        assert rc == 1, f"expected exit 1 after >1024 didChange, got {rc}"

    # 4. didSave with oversized text emits window/showMessage and exits with code 1
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        uri = path_to_uri(tmp / "save_huge.cue")
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": "a: 1\n",
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        huge_doc = "// " + ("z" * (1048576 + 16)) + "\na: 1\n"
        client.notify(
            "textDocument/didSave",
            {"textDocument": {"uri": uri}, "text": huge_doc},
        )
        show_msg = client.wait_notification("window/showMessage", timeout=10.0)
        assert show_msg["params"]["type"] == 1, show_msg
        assert "max_source_bytes" in show_msg["params"]["message"], show_msg
        rc = client.proc.wait(timeout=5.0)
        client._closed = True
        assert rc == 1, f"expected exit 1 after oversized didSave, got {rc}"

    # 5. Malformed didChange on an open document terminates session fail-closed (exit 1)
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        uri = path_to_uri(tmp / "malformed_change.cue")
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": "a:1\nb:a\n",
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        client.notify(
            "textDocument/didChange",
            {
                "textDocument": {"uri": uri, "version": 2},
                "contentChanges": [{"text": "x:2\ny:x\n"}, {"text": 123}],
            },
        )
        show_msg = client.wait_notification("window/showMessage", timeout=10.0)
        assert show_msg["params"]["type"] == 1, show_msg
        assert "invalid didChange" in show_msg["params"]["message"], show_msg
        rc = client.proc.wait(timeout=5.0)
        client._closed = True
        assert rc == 1, f"expected exit 1 after malformed didChange, got {rc}"

    # 6. JSON node-count bomb while a document is open returns -32700 + window/showMessage and exits 1
    with LspClient(binary, cwd=tmp) as client:
        initialize_client(client, root_uri=path_to_uri(tmp))
        uri = path_to_uri(tmp / "node_bomb_open.cue")
        client.notify(
            "textDocument/didOpen",
            {
                "textDocument": {
                    "uri": uri,
                    "languageId": "cue",
                    "version": 1,
                    "text": "a: 1\n",
                }
            },
        )
        client.wait_notification("textDocument/publishDiagnostics", uri=uri)
        bomb_json = (
            '{"jsonrpc":"2.0","method":"textDocument/didChange","params":{"extra":['
            + ",".join(["0"] * 262144)
            + "]}}"
        )
        client.send_raw(encode_lsp_frame(bomb_json))
        err_resp = client.wait_response(None, timeout=10.0)
        assert err_resp["error"]["code"] == -32700, err_resp
        show_msg = client.wait_notification("window/showMessage", timeout=10.0)
        assert show_msg["params"]["type"] == 1, show_msg
        assert "JSON resource limit" in show_msg["params"]["message"], show_msg
        rc = client.proc.wait(timeout=5.0)
        client._closed = True
        assert rc == 1, f"expected exit 1 after JSON node bomb with open doc, got {rc}"


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Run real-subprocess E2E tests for `cuesmith lsp`."
    )
    parser.add_argument(
        "--cuesmith-bin",
        type=str,
        default=None,
        help="Path to an existing cuesmith executable (builds via build_cli.py if omitted).",
    )
    args = parser.parse_args(argv)

    binary = find_cuesmith_binary(args.cuesmith_bin)
    tests = [
        test_cli_flags,
        test_initialize_capabilities,
        test_diagnostics_incremental_lifecycle,
        test_utf16_surrogate_pairs,
        test_hover_markdown,
        test_multifile_workspace_navigation_symbols_completion,
        test_formatting_and_code_action,
        test_inlay_hints,
        test_lsp_317_advanced_e2e,
        test_protocol_resilience,
        test_exit_without_shutdown_and_bad_framing,
        test_lsp_resource_guardrails_and_session_termination,
    ]
    with tempfile.TemporaryDirectory(prefix="cuesmith_lsp_e2e_") as td:
        tmp = Path(td)
        for fn in tests:
            fn(binary, tmp)
            print(f"PASS {fn.__name__}")
    print(f"ALL {len(tests)} LSP E2E TEST GROUPS PASSED ({binary})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
