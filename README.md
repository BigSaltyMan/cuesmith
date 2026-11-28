# MoonCUE (`BigSaltyMan/mooncue`)

**English** | [简体中文](https://github.com/BigSaltyMan/mooncue/blob/master/README.zh-CN.md)

Pure MoonBit implementation of **[CUE (Configure, Unify, Execute)](https://cuelang.org/)** — a typed configuration, validation, and data constraint language engine built on a mathematical value lattice with **zero external library dependencies** beyond `moonbitlang/core`.

> **Release Status (`v0.1.0` — Unreleased / Ready for `mooncakes.io` Publish)**
>
> `BigSaltyMan/mooncue` v0.1.0 passes the full local Clean-Source release audit (`scripts/release_audit.py`), 3-target (`wasm-gc`, `js`, `native`) strict checks and tests, 3-OS native CLI E2E matrix, Web Playground ESM verification, and 236-vector differential oracle against pinned official `cue v0.12.1`. It is **prepared for `mooncakes.io` publication** and is **not yet published** as a live `mooncakes.io` release. Until published, consume it locally via a `moon.work` workspace (see [`examples/basic-vet`](https://github.com/BigSaltyMan/mooncue/tree/master/examples/basic-vet)).

---

## Highlights

- **Complete CUE Frontend & Comment-Preserving Formatter (`syntax`)**
  - UTF-8 byte-offset lexer (`tokenize`, `tokenize_with_comments`) with CRLF-safe comment tracking, hex/octal/binary numbers, `_` separators, SI/IEC multipliers (`K`–`P`, `Ki`–`Pi`), normal/multiline/raw strings & bytes, and nested `\(...)` interpolation.
  - Full recursive-descent parser with strict JSON superset support, automatic comma insertion, definitions (`#Def`), hidden/optional/required/dynamic/pattern/aliased fields, `let` bindings, embeddings, ellipsis, comprehensions, all 7 operator precedence levels, and `MAX_PARSE_DEPTH = 128`.
  - Canonical `cue fmt`-style formatter (`@mooncue.format`) preserving leading, inline, between-declaration, and EOF comments with verified idempotence.
- **Value Lattice Evaluator & Closedness Engine (`eval`)**
  - Commutative, associative, idempotent unification (`&`) across `Top` (`_`), `Bottom` (`_|_`) with 14 structured `CueErrorKind` variants & exact field paths, `null`, `bool`, arbitrary-precision `BigInt` integers, normalized finite IEEE-754 `Double` floats, `string`, `bytes`, open/closed structs, open/closed lists, disjunctions (`|`) with defaults (`*`), and deferred validators.
  - Exact numeric/string/bytes bounds simplification & contradiction detection, predeclared aliases (`uint`, `int8`..`int128`, `uint8`..`uint128`, `rune`, `float32`, `float64`), AND-of-ORs struct closedness propagation, two-phase struct & list comprehensions, outer-cycle-safe cycle detection, and bounded `EvalLimits` anti-DoS guardrails.
- **Linear-Time RE2 NFA Regex Engine (`UCD 16.0.0`)**
  - Pure-MoonBit Thompson NFA (`O(states * chars)`) with zero catastrophic backtracking, backed by SHA-256-verified Unicode 16.0.0 tables (`eval/regex_unicode.mbt`): Simple Case Folding (`C+S`), all 39 General Categories, all 170 Unicode Scripts, and `\p{^...}` / `\P{^...}` negation.
- **9 Global Built-ins & 11 Standard Library Packages (`builtins`)**
  - Global built-ins: `len`, `close`, `and`, `or`, `div`, `mod`, `quo`, `rem`, `matchN`.
  - Standard library: `strings`, `list`, `math`, `struct`, `regexp`, `encoding/json`, `encoding/yaml`, `encoding/base64`, `encoding/hex`, `net`, and `time`.
- **Validation, Codecs & Bidirectional JSON Schema (`codec`)**
  - Strict RFC 8259 JSON (`vet_json`, `export_json`), single-document YAML 1.2 Core Schema (`vet_yaml`, `export_yaml`), concreteness checking (`check_concrete`), canonical evaluated-value formatting (`format_value`), and fail-closed bidirectional **JSON Schema Draft-07 / Draft 2020-12 ↔ CUE** (`import_json_schema`, `export_json_schema`).
- **Pure 3-Target `cli` + Standalone Native `mooncue` Binary**
  - Target-agnostic CLI dispatcher (`BigSaltyMan/mooncue/cli`, published in the library package and tested on `wasm-gc`, `js`, and `native`) plus a zero-dependency native executable (`cmd/mooncue`) providing `eval`, `vet`, `export`, `def`, `fmt`, `import-schema`, `export-schema`, `version`, and `help`.
- **Zero-Backend Browser Web Playground**
  - Offline ES Module build (`cmd/playground` → `examples/web-playground`) executing inside a Module Web Worker with Live `vet` & Export, a 5-state Lattice Convergence Inspector, JSON Schema ↔ CUE conversion, and 4 adversarial guardrail stress presets.
- **Differential Oracle Verified Against Official `cue v0.12.1`**
  - 236 structured test vectors (`226 common`, `9 mooncue_ext`, `1 known_diff`) verified in CI against pinned `cue v0.12.1` on Linux plus 3-OS (`ubuntu-latest`, `windows-latest`, `macos-latest`) self-checks.

---

## Installation

Once `v0.1.0` is published to [mooncakes.io](https://mooncakes.io/):

```sh
moon add BigSaltyMan/mooncue
```

For local development before publication, link a cloned checkout of this repository in your project's `moon.work` and import `BigSaltyMan/mooncue@0.1.0` in `moon.mod` (see [`examples/basic-vet`](https://github.com/BigSaltyMan/mooncue/tree/master/examples/basic-vet) for a complete runnable setup):

```toml
# moon.pkg
import {
  "BigSaltyMan/mooncue",
}
```

The published package includes the pure 3-target library (`BigSaltyMan/mooncue`, `syntax`, `eval`, `builtins`, `codec`, `cli`) and excludes native/JS host entrypoints under `cmd/` so downstream `wasm-gc`, `js`, and `native` consumers build cleanly without target-specific stubs.

---

## Library Quickstart (MoonBit)

### 1. Validate JSON & YAML (`vet_json`, `vet_yaml`) and Export Unified Configs (`export_json`, `export_yaml`)

```moonbit
///|
fn demo_vet_and_export() -> Unit {
  let schema =
    #|import (
    #|  "net"
    #|  "time"
    #|)
    #|
    #|#Server: {
    #|  host:    net.IPv4 | *"127.0.0.1"
    #|  port:    int & >=1 & <=65535 | *8080
    #|  timeout: time.Duration | *"30s"
    #|  env:     "dev" | "staging" | "prod" | *"dev"
    #|  tls?:    bool
    #|}
    #|
    #|server: #Server

  let json_data =
    #|{"server": {"port": 8443, "env": "prod"}}

  match @mooncue.vet_json(schema, json_data) {
    Ok(val) => println(@mooncue.format_value(val))
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }

  let yaml_data =
    #|server:
    #|  host: 10.0.0.10
    #|  port: 8080
    #|  timeout: 1m

  match @mooncue.vet_yaml(schema, yaml_data) {
    Ok(val) => println(@mooncue.format_value(val))
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }

  let prod_overlay =
    #|server: {
    #|  host: "10.0.1.25"
    #|  env:  "prod"
    #|}

  match @mooncue.export_json([schema, prod_overlay], indent=2) {
    Ok(json_text) => println(json_text)
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }

  match @mooncue.export_yaml([schema, prod_overlay]) {
    Ok(yaml_text) => println(yaml_text)
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }
}
```

### 2. Format CUE (`format`) and Convert JSON Schema ↔ CUE (`import_json_schema`, `export_json_schema`)

```moonbit
///|
fn demo_format_and_schema() -> Unit {
  let raw_cue =
    #|// Service port constraint
    #|#Port:int&>=1&<=65535
    #|port:#Port| *8080

  match @mooncue.format(raw_cue) {
    Ok(formatted) => println(formatted)
    Err(err) => println(err.message())
  }

  let json_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "required": ["name", "replicas"],
    #|  "additionalProperties": false,
    #|  "properties": {
    #|    "name": { "type": "string", "minLength": 3, "pattern": "^[a-z][a-z0-9-]*$" },
    #|    "replicas": { "type": "integer", "minimum": 1, "maximum": 50 }
    #|  }
    #|}

  match @mooncue.import_json_schema(json_schema, def_name="#Service") {
    Ok(cue_schema) => {
      println(cue_schema)
      match
        @mooncue.export_json_schema(cue_schema, def_name="#Service", indent=2) {
        Ok(roundtrip_json) => println(roundtrip_json)
        Err(errs) =>
          for err in errs {
            println(err.format())
          }
      }
    }
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }
}
```

### Root Facade Summary (`mooncue.mbt`)

| Function | Purpose |
| --- | --- |
| `@mooncue.tokenize(source)` | Lex CUE source into `Array[@syntax.Token]` |
| `@mooncue.parse(source)` / `@mooncue.parse_expr(source)` | Parse a CUE file (`@syntax.File`) or standalone expression (`@syntax.Expr`) |
| `@mooncue.format(source)` | Format CUE source canonically while preserving comments |
| `@mooncue.eval(source, limits?)` / `@mooncue.eval_all(sources, limits?)` | Evaluate single or multi-file CUE into `@eval.Value` with full stdlib support |
| `@mooncue.vet(schema, data, def_name?, limits?)` | Validate CUE data against a CUE schema and verify concreteness |
| `@mooncue.vet_json(schema, json_data, def_name?, limits?)` | Validate strict RFC 8259 JSON data against a CUE schema |
| `@mooncue.vet_yaml(schema, yaml_data, def_name?, limits?)` | Validate YAML 1.2 Core Schema data against a CUE schema |
| `@mooncue.export_json(sources, limits?, indent?)` | Unify CUE sources and emit deterministic RFC 8259 JSON |
| `@mooncue.export_yaml(sources, limits?)` | Unify CUE sources and emit deterministic YAML 1.2 Core Schema |
| `@mooncue.import_json_schema(schema_json, def_name?, limits?)` | Import JSON Schema Draft-07 / Draft 2020-12 into self-contained CUE |
| `@mooncue.export_json_schema(cue_source, def_name?, limits?, indent?)` | Export CUE definitions/values to JSON Schema Draft 2020-12 |
| `@mooncue.format_value(val)` | Render an evaluated `@eval.Value` as canonical CUE text |

---

## Native CLI Quickstart (`mooncue`)

Build the standalone native binary from the repository root (Python 3 stdlib only):

```sh
# Linux / macOS
BIN="$(python3 scripts/build_cli.py)"

# Windows (PowerShell)
$BIN = (python scripts/build_cli.py).Trim()
```

Core subcommands (see the full [CLI Reference](https://github.com/BigSaltyMan/mooncue/blob/master/docs/cli.md)):

```sh
# Evaluate CUE files or expressions
"$BIN" eval examples/k8s-template/base.cue examples/k8s-template/staging.cue
"$BIN" eval -c --out json examples/k8s-template/base.cue examples/k8s-template/prod.cue

# Validate JSON, YAML, or CUE inputs against schemas (with optional -d and --json)
"$BIN" vet examples/basic-vet/schema.cue examples/basic-vet/valid.json
"$BIN" vet --json examples/basic-vet/schema.cue examples/basic-vet/invalid.json

# Export unified manifests as JSON, YAML, or CUE
"$BIN" export --out yaml examples/k8s-template/base.cue examples/k8s-template/prod.cue

# Print normalized, self-contained CUE definitions
"$BIN" def -e "#Deployment" examples/k8s-template/base.cue

# Format CUE files with comment preservation (--check for CI, -w for atomic in-place write)
"$BIN" fmt --check examples/basic-vet/schema.cue

# Bidirectional JSON Schema <-> CUE conversion
"$BIN" import-schema examples/json-schema-import/service.schema.json -d "#Service" -o /tmp/service.cue
"$BIN" vet -d "#Service" /tmp/service.cue examples/json-schema-import/valid.json
"$BIN" export-schema -d "#Service" /tmp/service.cue
```

---

## Zero-Backend Web Playground

Build the offline static bundle into `_build/web-playground/` (compiles `cmd/playground` to a standard ES Module and assembles HTML/CSS/Worker assets with zero CDN dependencies):

```sh
python3 scripts/build_playground.py
python3 -m http.server 8080 --directory _build/web-playground
```

Open `http://127.0.0.1:8080/` in any modern browser. See [`examples/web-playground`](https://github.com/BigSaltyMan/mooncue/tree/master/examples/web-playground) for details and automated Node ESM verification (`python3 scripts/test_playground.py`).

---

## Examples & Documentation

### Runnable Examples

- [`examples/basic-vet`](https://github.com/BigSaltyMan/mooncue/tree/master/examples/basic-vet) — CLI `vet` workflow + standalone MoonBit library consumer calling `@mooncue.vet_json` and `@mooncue.export_json` across all 3 targets.
- [`examples/k8s-template`](https://github.com/BigSaltyMan/mooncue/tree/master/examples/k8s-template) — Multi-environment Kubernetes `Deployment` base schema + `staging`/`prod` overlays exported to YAML/JSON.
- [`examples/json-schema-import`](https://github.com/BigSaltyMan/mooncue/tree/master/examples/json-schema-import) — Draft 2020-12 JSON Schema `$defs`/`$ref` import into CUE `#Schema` followed by `vet` validation.
- [`examples/web-playground`](https://github.com/BigSaltyMan/mooncue/tree/master/examples/web-playground) — Zero-backend browser Lattice Playground powered by `cmd/playground` in a Module Web Worker.

### Reference Documentation

- [Language Support Matrix & Guardrails](https://github.com/BigSaltyMan/mooncue/blob/master/docs/language-support.md) — Spec coverage, `EvalLimits` defaults, JSON Schema Draft-07/2020-12 fail-closed boundaries, and the 236-vector `cue v0.12.1` oracle summary.
- [Architecture Guide](https://github.com/BigSaltyMan/mooncue/blob/master/docs/architecture.md) — Package DAG, lattice representation, AND-of-ORs closedness, comprehensions, cycle detection, RE2 NFA + UCD 16.0.0 engine, and CLI layering.
- [Built-ins & Standard Library Reference](https://github.com/BigSaltyMan/mooncue/blob/master/docs/builtins.md) — Exact signatures and edge cases for all 9 global built-ins and 11 stdlib packages.
- [CLI Reference](https://github.com/BigSaltyMan/mooncue/blob/master/docs/cli.md) — Subcommands, flags, exit codes, structured `vet --json` schema, and atomic symlink-safe `fmt`.
- [Changelog](https://github.com/BigSaltyMan/mooncue/blob/master/CHANGELOG.md) — Version history and release notes.

---

## Development & Verification

```sh
# 1. Formatting and public interface (.mbti) baseline check
moon fmt --check
moon info && git diff --exit-code -- '*.mbti'

# 2. Strict typechecks (--deny-warn) and test suites across all 3 targets
moon check --deny-warn --target wasm-gc && moon test --target wasm-gc
moon check --deny-warn --target js      && moon test --target js
moon check --deny-warn --target native  && moon test --target native

# 3. Native CLI build, real-subprocess E2E tests, and 236-vector differential oracle
python3 scripts/build_cli.py
python3 scripts/test_cli_native.py
python3 scripts/differential_oracle.py --self-test
python3 scripts/differential_oracle.py --mode self

# 4. Web Playground static bundle & Node ESM acceptance suite
python3 scripts/build_playground.py
python3 scripts/test_playground.py

# 5. Full dual-artifact Clean-Source & Mooncakes package release audit
python3 scripts/release_audit.py
```

---

## License & Third-Party Notices

- **MoonCUE** is licensed under the [Apache License, Version 2.0](https://github.com/BigSaltyMan/mooncue/blob/master/LICENSE).
- Unicode character property tables in [`eval/regex_unicode.mbt`](https://github.com/BigSaltyMan/mooncue/blob/master/eval/regex_unicode.mbt) are generated reproducibly from Unicode Character Database (UCD) 16.0.0 and distributed under the [Unicode License v3 (`Unicode-3.0`)](https://www.unicode.org/license.txt).
