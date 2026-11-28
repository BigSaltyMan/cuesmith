# MoonCUE Zero-Backend Web Playground

An offline, zero-backend browser playground powered by MoonCUE compiled directly from MoonBit to a standard ES Module (`cmd/playground`) and isolated inside a Module Web Worker.

## Features

1. **Live `vet` & Export Workbench**:
   - Built-in templates for **Kubernetes Deployment**, **Microservice Config**, and **API Validation**.
   - Live validation of **JSON**, **YAML**, or **CUE** data against CUE schemas (with optional `-d #Def` target and `-e` expression extraction).
   - Canonical CUE formatting (`cue fmt`-style with comment preservation) and deterministic JSON / YAML / CUE export.
   - Structured diagnostics table displaying exact dot-paths, raw path segment arrays, error kinds, line/column spans, and messages.
2. **Lattice Convergence Inspector**:
   - Side-by-side editors for two independent CUE files (`Config A` and `Config B`), preserving each file's own `import` and `let` bindings.
   - Color-coded field-by-field convergence across all 5 lattice states (`absent`, `top`, `constraint`, `concrete`, `conflict`).
   - Supports cross-file references where one file alone fails (`UndefinedRef`) while merged `A & B` converges cleanly.
3. **JSON Schema ↔ CUE & Guardrail Stress Lab**:
   - Bidirectional conversion between JSON Schema (Draft-07 / Draft 2020-12) and CUE `#Definition`s, with one-click **Load CUE into Live vet**.
   - Four built-in adversarial guardrail presets (`Disjunction Bomb`, `Cycle Loop`, `Deep Nesting`, `ReDoS NFA`) executed inside the Web Worker under `EvalLimits::default()`, plus a **Cancel / Restart Worker** control.

## Build & Run Locally

Build the static bundle into `_build/web-playground/` (generated `mooncue-playground.js` is intentionally kept out of git):

```bash
python scripts/build_playground.py
```

Serve the assembled static directory locally (ES modules + module Web Workers require HTTP rather than `file://`):

```bash
python -m http.server 8080 --directory _build/web-playground
```

Then open <http://127.0.0.1:8080/> in any modern browser. Zero CDN calls or external network access are needed.

## Automated Acceptance Tests

Run the Node ESM & bundle verification suite:

```bash
python scripts/test_playground.py
```
