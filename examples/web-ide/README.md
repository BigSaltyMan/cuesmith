# CueSmith Zero-Backend Web IDE

An offline, zero-backend browser studio with built-in **EN / 中文** language switching, powered by CueSmith compiled directly from MoonBit to a standard ES Module (`cmd/studio`) and isolated inside a Module Web Worker.

- **Live Online Deployment**: [https://bigsaltyman.github.io/cuesmith/](https://bigsaltyman.github.io/cuesmith/) (deployed automatically after all CI checks pass via `.github/workflows/ci.yml::deploy-pages`, with manual fallback in `.github/workflows/pages.yml`).

## Features

1. **Multi-File `cue.mod` IDE (LSP 3.17, Trim Proof & Interactive Dependency Graph)**:
   - In-memory multi-file `cue.mod` workspaces (`Multi-Package cue.mod`, `Redundant Fields (Trim Proof)`, `Diagnostics & Navigation`), with **Reset Workspace** and **Add File** controls.
   - Live LSP 3.17 session running inside the Web Worker (`initialize`, `textDocument/didOpen`, `textDocument/didChange`, `textDocument/publishDiagnostics`, `textDocument/documentSymbol`, `workspace/symbol` via `Ctrl+Shift+O`, `textDocument/hover`, `textDocument/definition` with cross-file tab navigation, `textDocument/references`, `textDocument/completion`, `textDocument/formatting`, `textDocument/prepareRename` & atomic `textDocument/rename` via `F2` / `Enter`, and live `textDocument/semanticTokens/full` syntax highlighting).
   - Workspace-wide `cuesmith trim` with **Trim Equivalence Proof** (`subsumes` equivalence verification badge + unified diff) and guarded **Apply Trimmed** write-back.
   - Interactive **Package Dependency Graph** (`dep_graph_workspace`): DOM-safe zero-`innerHTML` SVG visualization with click-to-jump verified package nodes, `Include stdlib` toggle, and Mermaid / Graphviz DOT / RFC 8259 JSON export views.
2. **Cross-Format Schema Diff & SARIF 2.1.0 Audit**:
   - Lattice-backed compatibility analysis (`diff_schemas_api`) across **OpenAPI 3.0/3.1**, **CUE**, and **JSON Schema** (`Auto`, `CUE`, `JSON Schema`, `OpenAPI`) with optional `-d Def` selection.
   - Built-in presets (`OpenAPI 3.0 Breaking Change`, `CUE Schema Evolution`, `JSON Schema Draft 2020-12 Compat`), structured change severity table (`breaking`, `compatible`, `info`), and **Human Report** / **Markdown PR** / **SARIF 2.1.0** toggle with one-click copy.
3. **Live `vet` & Export Workbench**:
   - Built-in templates for **Kubernetes Deployment**, **Microservice Config**, and **API Validation**.
   - Live validation of **JSON**, **YAML**, or **CUE** data against CUE schemas (with optional `-d #Def` target and `-e` expression extraction).
   - Canonical CUE formatting (`cue fmt`-style with comment preservation) and deterministic JSON / YAML / CUE export.
4. **Lattice Convergence Inspector**:
   - Side-by-side editors for two independent CUE files (`Config A` and `Config B`), preserving each file's own `import` and `let` bindings.
   - Color-coded field-by-field convergence across all 5 lattice states (`absent`, `top`, `constraint`, `concrete`, `conflict`).
5. **JSON Schema ↔ CUE & Guardrail Stress Lab**:
   - JSON Schema forward import (Draft-07 / Draft 2020-12) to CUE `#Definition`s and reverse Draft 2020-12 export from lossless CUE, with one-click **Load CUE into Live vet**.
   - Four built-in adversarial guardrail presets (`Disjunction Bomb`, `Cycle Loop`, `Deep Nesting`, `ReDoS NFA`) executed inside the Web Worker under `EvalLimits::default()`, plus a **Cancel / Restart Worker** control.

## Build & Run Locally

Build the static bundle into `_build/web-ide/` (generated `cuesmith-studio.js` is intentionally kept out of git):

```bash
python scripts/build_studio.py
```

Serve the assembled static directory locally (ES modules + module Web Workers require HTTP rather than `file://`):

```bash
python -m http.server 8080 --directory _build/web-ide
```

Then open <http://127.0.0.1:8080/> in any modern browser. Zero CDN calls or external network access are needed.

## Automated Acceptance Tests

Run the Node ESM & bundle verification suite:

```bash
python scripts/test_studio.py
```
