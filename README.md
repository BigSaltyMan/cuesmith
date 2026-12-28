# CueSmith (`BigSaltyMan/cuesmith`)

**English** | [简体中文](https://github.com/BigSaltyMan/cuesmith/blob/master/README.zh-CN.md)

Pure MoonBit (`moonc >= 1.0.0-rc3`) implementation of **[CUE (Configure, Unify, Execute)](https://cuelang.org/)** — a typed configuration, validation, and data constraint language toolchain built on a mathematical value lattice with **zero external library dependencies** beyond `moonbitlang/core`, compiling cleanly across `wasm`, `wasm-gc`, `js`, and `native`.

> **CueSmith source candidate `v0.3.5` (unreleased); current public release remains `v0.3.4`**
>
> For this local checkout, follow the source-development instructions using `moon.work`; public installation/download and Web IDE links still describe the existing release. Legal links below are prepared for the intended `v0.3.5` tag, which is not live yet; consult the included `LICENSE`, `NOTICE`, and `LICENSES/` files in this candidate source or package until that tag exists.
>
> The previously frozen candidate (native SHA-256 `04f4ff2fc8d182023afd92a8157e624841f6bb94cf4de5eb5c3337b8bad2a8eb`) matched CUE v0.12.1 acceptance/rejection and successful JSON values on a fixed 30,000-case corpus. Diagnostic differences and 46 invalid generator relations remain; this is not universal CUE compatibility.
>
> Distribution entrypoints: MoonBit library on [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith) (`moon add BigSaltyMan/cuesmith`), prebuilt 4-platform native CLI archives on [GitHub Releases](https://github.com/BigSaltyMan/cuesmith/releases), and the zero-backend Web IDE at [bigsaltyman.github.io/cuesmith](https://bigsaltyman.github.io/cuesmith/). `v0.3.4` delivers incremental/canonical `FrameReader` framing, `workspace_roots`-confined `16 MiB` `textDocument/references` budgets, two-layer token+AST `WorkspaceScanBudget` with root-cached manifests & memoized `And`-chain/embedding rename indexing (**1.06x–1.37x** faster LSP `rename` vs. `v0.3.3`), linear-memory 2-row DP `@embed(glob=...)` matching, bounded LSP formatting & Studio compat output, unified CLI exit codes across direct I/O and `modsys` traversal, 2 new standalone 3-target MoonBit library examples (`lib-modsys-graph`, `lib-schema-diff`, 9 examples total), `scripts/verify_registry_consumer.py` (`--candidate` + zero-cache `--registry`), and sanitized 20-run benchmarks ([`testdata/benchmarks/v0.3.4.json`](https://github.com/BigSaltyMan/cuesmith/blob/master/testdata/benchmarks/v0.3.4.json)) — keeping **0 `.mbti` diffs** across all 10 library packages. All 10 library packages compile across 3 targets (`wasm-gc`, `js`, `native`, plus `wasm` for core packages; test counts differ by target because `native` adds `cmd/cuesmith` C11 shim tests and `js` adds `cmd/studio` Web IDE tests) with **357** differential oracle vectors (**334** `common` matching `cue v0.12.1` + **23** `cuesmith_ext`, `0` `known_diff`).

---

## Why CueSmith?

| Capability | Single-File CUE Port | Official Go `cue` CLI | CueSmith (`BigSaltyMan/cuesmith`) |
| --- | --- | --- | --- |
| **Runtime & Build Targets** | Single-target script / toy parser | Go runtime (no zero-dep MoonBit `wasm-gc` / JS library embedding) | **Pure 3-target MoonBit (`wasm-gc` / `js` / `native`)** — zero C runtime across all 10 library packages (only `moonbitlang/core`) |
| **Modules & Dependency Graph** | Single-file only | Full `cue.mod` evaluation (no built-in Mermaid/DOT/JSON graph) | **Sandboxed `cue.mod` + `:pkg` imports + `@embed` + `cuesmith graph`** (`mermaid` / `dot` / `json` + `--include-stdlib`) |
| **Equivalence-Verified `trim`** | Not supported | `cue trim` (Go-only; no MoonBit library API) | **`cuesmith trim` with mandatory Post-Trim Equivalence Self-Proof** (re-parse + re-eval + bidirectional `subsumes`) |
| **Cross-Format Schema Diff** | Not supported | Separate `vet`/`export`; no built-in cross-format CI gate | **OpenAPI 3.0/3.1 + JSON Schema + CUE `diff-schema`** emitting **Markdown PR summaries & SARIF 2.1.0** (`--fail-on-breaking`) |
| **LSP 3.17 & Zero-Backend IDE** | None | Go `cue lsp` (native only) | **Single pure-MoonBit 11-capability LSP 3.17 core** powering native `cuesmith lsp` (VS Code / Neovim) AND offline Web Worker IDE |
| **Regex & Oracle Parity** | Host regex / ad-hoc tests | Reference (`cue v0.12.1`) | **Linear-time Thompson NFA + UCD 16.0.0** (zero ReDoS) + **357-vector oracle** (`334/334` `common` matching `cue v0.12.1`, `0` `known_diff`) |

---

## Try Online — Zero-Backend Web IDE

Open **[https://bigsaltyman.github.io/cuesmith/](https://bigsaltyman.github.io/cuesmith/)** (EN / 中文 switcher, zero backend, zero CDN) to run CueSmith's pure-MoonBit `lsp/`, `modsys/`, `trim/`, and `compat/` engines directly in a browser Module Web Worker:

- **Multi-File `cue.mod` IDE**: live LSP 3.17 diagnostics, semantic highlighting, hover, cross-file `definition`/`references`, `Ctrl+Shift+O` workspace symbols, `F2` atomic cross-file `rename`, equivalence-verified `trim`, and interactive SVG/Mermaid/DOT/JSON package dependency graphs.
- **Schema Diff & SARIF 2.1.0**, **Live `vet` & Export**, **5-State Lattice Inspector**, and **JSON Schema ↔ CUE + 4 Guardrail Stress Presets**.

![CueSmith Web IDE — Multi-File LSP 3.17, Trim Proof & Dependency Graph](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-ide.png?raw=true)

![CueSmith Web IDE — Cross-Format OpenAPI Schema Diff & SARIF 2.1.0 Audit](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-compat.png?raw=true)

---

## Install CLI or MoonBit Library

### Prebuilt Native CLI (`linux-x86_64`, `linux-arm64`, `macos-arm64`, `windows-x86_64`)

Download verified zero-dependency binaries (`SHA256SUMS` + `build-info.json`) from [GitHub Releases](https://github.com/BigSaltyMan/cuesmith/releases) — see the full 4-platform download, checksum verification, and source-build instructions in [`docs/cli-install.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli-install.md).

Or build from a local checkout (Python 3 standard library only):

```sh
# Linux / macOS
BIN="$(python3 scripts/build_cli.py)"
```

```powershell
# Windows (PowerShell)
$BIN = (python scripts/build_cli.py).Trim()
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $BIN -PathType Leaf)) {
  throw "build_cli.py failed: $BIN"
}
```

### MoonBit Library (`mooncakes.io`)

Install the latest published package from [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith):

```sh
moon add BigSaltyMan/cuesmith
```

For local source development against this checkout, link the repository via `moon.work` and pin `BigSaltyMan/cuesmith@0.3.5` in `moon.mod` (see standalone MoonBit library examples [`examples/basic-vet`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/basic-vet), [`examples/lib-modsys-graph`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/lib-modsys-graph), and [`examples/lib-schema-diff`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/lib-schema-diff)). Import the library in your package's `moon.pkg`:

```text
import {
  "BigSaltyMan/cuesmith",
}
```

The Mooncakes package ships all **10** pure 3-target library packages (`BigSaltyMan/cuesmith`, `syntax`, `eval`, `modsys`, `trim`, `codec`, `builtins`, `compat`, `lsp`, `cli`) with locked `.mbti` interfaces and excludes `cmd/` host glue.

---

## 30-Second Flagship CLI Showcase

Full subcommand reference, flags, exit codes, and `--json` schemas live in [`docs/cli.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md). Set `BIN` from the source build above (or replace `"$BIN"` with `cuesmith` once installed on `PATH`):

```sh
# 1. Cross-format OpenAPI compatibility report (Markdown PR Summary)
"$BIN" diff-schema --format markdown examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml

# 2. Equivalence-self-proved trimming of redundant concrete fields (visible unified diff; Bash / POSIX sh)
printf '#Server: { host: string | *"127.0.0.1", port: int | *8080 }\nsrv: #Server & { host: "127.0.0.1", port: 9090 }\n' | "$BIN" trim --diff -
# PowerShell equivalent (with $BIN set above):
# "#Server: { host: string | *`"127.0.0.1`", port: int | *8080 }`nsrv: #Server & { host: `"127.0.0.1`", port: 9090 }`n" | & $BIN trim --diff -

# 3. Module dependency graph visualization (Mermaid / Graphviz DOT / RFC 8259 JSON)
"$BIN" graph --format mermaid examples/multi-pkg-mod/app
```

Expected-failure CI gate (writes SARIF 2.1.0 to a temp path without dirtying your checkout and intentionally exits `1` when breaking changes are detected):

```sh
"$BIN" diff-schema --format sarif --fail-on-breaking -o "${TMPDIR:-/tmp}/cuesmith-compat.sarif" examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue
```

Long-running pure-MoonBit LSP 3.17 language server over binary JSON-RPC 2.0 `stdio` (meant to be launched by VS Code / Neovim rather than an interactive terminal — see [`examples/editor-lsp`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/editor-lsp); run `"$BIN" lsp --help` for a non-blocking smoke check):

```sh
"$BIN" lsp --help
```

---

## Library Quickstart (MoonBit)

Both functions below are extracted verbatim and compiled/executed across `wasm-gc`, `js`, and `native` in CI via [`scripts/test_docs_examples.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/test_docs_examples.py).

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

  match @cuesmith.vet_json(schema, json_data) {
    Ok(val) => println(@cuesmith.format_value(val))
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

  match @cuesmith.vet_yaml(schema, yaml_data) {
    Ok(val) => println(@cuesmith.format_value(val))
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

  match @cuesmith.export_json([schema, prod_overlay], indent=2) {
    Ok(json_text) => println(json_text)
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }

  match @cuesmith.export_yaml([schema, prod_overlay]) {
    Ok(yaml_text) => println(yaml_text)
    Err(errs) =>
      for err in errs {
        println(err.format())
      }
  }
}
```

### 2. Format CUE (`format`), Import JSON Schema (Draft-07/2020-12), and Export Draft 2020-12 (`import_json_schema`, `export_json_schema`)

```moonbit
///|
fn demo_format_and_schema() -> Unit {
  let raw_cue =
    #|// Service port constraint
    #|#Port:int&>=1&<=65535
    #|port:#Port| *8080

  match @cuesmith.format(raw_cue) {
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

  match @cuesmith.import_json_schema(json_schema, def_name="#Service") {
    Ok(cue_schema) => {
      println(cue_schema)
      match
        @cuesmith.export_json_schema(cue_schema, def_name="#Service", indent=2) {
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

### Root Facade Summary (`cuesmith.mbt`)

| API Group | Exported Functions |
| --- | --- |
| **Syntax & Formatting** | `tokenize`, `parse`, `parse_expr`, `format`, `format_value` |
| **Evaluation & Modules** | `eval`, `eval_all`, `eval_module_package`, `eval_memory_module`, `dep_graph_package`, `dep_graph_memory`, `format_dep_graph_{mermaid,dot,json}` |
| **Validation & Codecs** | `vet`, `vet_json`, `vet_yaml`, `vet_json_schema(..., external_resources?, assert_content?, assert_format?)`, `export_json`, `export_yaml` |
| **Schema Interop** | `import_json_schema(schema_json, def_name?, limits?, external_resources?)`, `import_openapi_schemas`, `export_json_schema` |
| **Subsumption, Trim & Compat** | `subsumes`, `trim`, `trim_against_schema`, `diff_schema`, `diff_schema_values`, `format_compat_{text,json,markdown,sarif}` |

---

## Architecture, Capabilities & Boundaries

```text
  syntax ─► eval ─┬─► codec    ─┬─► compat ──┐
                  ├─► builtins ─┼─► modsys ──┼─► trim ──► lsp ──► cli ──┬─► cmd/cuesmith (native + C11 I/O)
                  └─────────────┴────────────┴──────────────────────────┴─► cmd/studio   (browser JS ESM)
                                   ▲
                    BigSaltyMan/cuesmith (root facade: cuesmith.mbt)
```

- **CUE Language & Lattice Engine (`syntax`, `eval`)**: Exact `BigInt` + 34-digit half-away-from-zero base-10 `Decimal`, AND-of-ORs struct closedness, disjunction/default algebra, two-phase comprehensions, outer-cycle-safe cycle detection, lattice `subsumes`, and linear-time RE2-style Thompson NFA + PikeVM regex backed by UCD 16.0.0.
- **100% Pure CUE `v0.12.1` Standard Library (`builtins`)**: All **9** global built-ins and all **22/22** pure stdlib packages (**`337/337` exported symbols**, see [`docs/builtins.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/builtins.md)).
- **JSON, YAML 1.2, JSON Schema & OpenAPI 3.0/3.1 (`codec`)**: Strict RFC 8259 JSON, YAML 1.2 Core Schema (anchors/aliases, `<<` merge keys, multi-doc streams, non-string/explicit `?` scalar keys), direct JSON Schema validation (**100%** on Draft 2020-12 Root `1,302/0/0`, Draft-07 Root `929/0/0`, and with `--format-assertion` on Draft 2020-12 `optional/format` `890/0/0` and Draft-07 `optional/format` `809/0/0`, all 20 formats incl. UCD 16.0.0 IDNA 2008, offline custom `$schema`/`$vocabulary`, explicit offline `external_resources?`), Draft-07/2020-12 import, lossless Draft 2020-12 export, and OpenAPI 3.0/3.1 import-only.
- **Sandboxed Modules, `trim`, `compat` & 11-Capability LSP 3.17 (`modsys`, `trim`, `compat`, `lsp`)**: `cue.mod` + `:pkg` + `@extern(embed)` + dependency graphs; equivalence-self-proved `trim`; OpenAPI/JSON Schema/CUE `diff-schema` (`CS001`–`CS022`, Markdown PR & SARIF 2.1.0); and 11-capability LSP 3.17 (`publishDiagnostics`, `hover`, `definition`, `references`, `documentSymbol`, `workspace/symbol`, `completion`, `formatting`, `codeAction`, `inlayHint`, `prepareRename`/`rename`, `semanticTokens/full` & `range`).
- **Documentation & Examples**: [`docs/architecture.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/architecture.md) · [`docs/language-support.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/language-support.md) · [`docs/cli.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md) · [`docs/cli-install.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli-install.md) · [`docs/builtins.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/builtins.md) · [`docs/benchmarks.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/benchmarks.md) · [`docs/contest-acceptance.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/contest-acceptance.md) · [`examples/`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples) (9 verified examples including 3 standalone MoonBit library executables: `basic-vet`, `lib-modsys-graph`, `lib-schema-diff`, plus `k8s-template`, `json-schema-import`, `multi-pkg-mod`, `schema-compat-gate`, `editor-lsp`, `web-ide`).

---

## Acceptance & Performance Summary

### 1-Command Reproducible Verification

Run the verification orchestrator (see [`docs/contest-acceptance.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/contest-acceptance.md) for the full 11-Point Acceptance Self-Check, 6 Excellence Signals, and public distribution verification):

```sh
# Fast check (~1–2 min): fmt/info/.mbti, wasm-gc unit tests, native CLI build + CLI/LSP E2E, all 9 examples (3 MoonBit library examples on wasm-gc; static Web IDE), wasm-gc Quickstart, 357-vector oracle (oracle if `cue` found on PATH, else self)
python3 scripts/acceptance.py --quick

# Full release gate: all 4 unit-test targets (wasm/wasm-gc/js/native), 3-target Quickstart & library examples, full Web IDE Node tests, oracle (auto-detects `cue` on PATH, or pass `--cue-bin <path>`), strict release_audit.py
python3 scripts/acceptance.py --full --json
```

### Fresh 20-Run Benchmark Snapshot (`Windows-11 AMD64`, `warmup=3`, `runs=20`)

Full environment provenance, 64-char binary SHA-256 hashes, all 9 LSP cells, Peak Working Set figures, sanitized benchmark results JSON ([`testdata/benchmarks/v0.3.4.json`](https://github.com/BigSaltyMan/cuesmith/blob/master/testdata/benchmarks/v0.3.4.json)), and methodology notes are published in [`docs/benchmarks.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/benchmarks.md). Speedup values below are consistently expressed as `baseline_median / cuesmith_median` (`> 1.00x` means CueSmith is faster).

| Benchmark | Workload | `cuesmith 0.3.4` Median / P95 | Comparison Baseline & Speedup | Notes |
| --- | --- | ---: | ---: | --- |
| **CLI** (`scripts/bench.py`) | `eval` (`./app` -> JSON) | **32.68** / 33.64 ms | `cue v0.12.1`: 50.87 ms (**1.56x faster**) | Verified exact `Decimal` JSON equality across all 20 runs |
| **CLI** (`scripts/bench.py`) | `vet` (`./app`) | **32.33** / 35.45 ms | `cue v0.12.1`: 51.13 ms (**1.58x faster**) | Verified exit pass/fail match across all 20 runs |
| **CLI** (`scripts/bench.py`) | `fmt -` (stdin) | **27.75** / 43.76 ms | `cue v0.12.1`: 46.10 ms (**1.66x faster**) | Verified valid, idempotent, bidirectional cross-parsed & 3×2 semantically equal |
| **LSP** (`scripts/bench_lsp.py`) | `standard` 500 files `rename` (501 edits) | **484.50** / 509.42 ms | `v0.3.3`: 522.64 ms (**1.08x faster**) | 64.73 MiB Peak WS vs. 84.36 MiB (`-23.3%`; 0.10 MiB source) |
| **LSP** (`scripts/bench_lsp.py`) | `risk-dense` 500 files `rename` (501 edits) | **742.72** / 774.57 ms | `v0.3.3`: 783.79 ms (**1.06x faster**) | 118.08 MiB Peak WS vs. 141.50 MiB (`-16.6%`; 0.23 MiB source) |
| **LSP** (`scripts/bench_lsp.py`) | `large-source` 500 files `rename` (2.89 MiB) | **7,363.14** / 8,324.82 ms | `v0.3.3`: 9,013.95 ms (**1.22x faster**) | `>16 MiB` rejected `-32803`; 1,377.34 MiB Peak WS (historical `v0.3.2` rejected `-32803`) |

---

## Security, License & Third-Party Notices

- **Security Policy & Trust Boundaries**: See [`SECURITY.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/SECURITY.md) for no-follow CLI I/O guarantees, offline-by-default JSON Schema & `modsys` sandboxing, LSP session/workspace budgets, logical-vs-OS memory disclosure, and `SHA256SUMS` integrity scope.

> **Release references**: The absolute license and notice links below identify the published `v0.3.4` tag. The current checkout has an updated RC3 toolchain and local notices; the archived tagged copies remain the historical RC1 record. Use `git checkout v0.3.4` before `scripts/release_audit.py --verify-remote` to compare that published release, not this unpublished candidate.

- **CueSmith** is licensed under the [Apache License, Version 2.0](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSE). See [`NOTICE`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/NOTICE) for section-scoped third-party copyright notices, applicable license texts, disclaimers, and per-artifact distribution mappings under Section 4(d) of Apache-2.0.
- **Unicode UCD 16.0.0 (`Unicode-3.0`)**: Derived tables/predicates in [`eval/regex_unicode.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/eval/regex_unicode.mbt) (`scripts/gen_regex_unicode.py`), [`builtins/strings.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/strings.mbt) (`str_lower_ranges`, `str_upper_ranges`, `str_char_to_title`, `str_is_space`), [`builtins/strconv.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/strconv.mbt) (`scv_cat_c_ranges`, `scv_is_non_ascii_zs`), and [`codec/json_schema_idna_tables.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_idna_tables.mbt) (`scripts/gen_idna_unicode.py`) are distributed under the [Unicode License v3 (`Unicode-3.0`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Unicode-3.0.txt) (canonical upstream: [`unicode.org/license.txt`](https://www.unicode.org/license.txt)).
- **WHATWG HTML Living Standard (`BSD-3-Clause`)**: The named character entity table in [`builtins/html_entities.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/html_entities.mbt) (`scripts/gen_html_entities.py`, matching CUE `v0.12.1` / Go `html/entity.go`) and the Windows-1252 C1 replacement table (`html_win1252_table`, `#numeric-character-reference-end-state`) in [`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/html.mbt) are distributed under the [WHATWG BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/WHATWG-BSD-3-Clause.txt).
- **JSON Schema Official Meta-Schemas (`BSD-3-Clause`)**: The 10 verbatim pinned Draft-07 (`567f768506aaa33a38e552c85bf0586029ef1b32`) and Draft 2020-12 (`601a66c8b0f25246bf0e1fb488c5b5f030a79b72`) official meta-schema documents in [`codec/json_schema_metaschema.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_metaschema.mbt) (upstream `json-schema-org/json-schema-spec`, dual-licensed `BSD-3-Clause OR AFL-3.0`) are redistributed under the [JSON Schema BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/JSON-Schema-BSD-3-Clause.txt).
- **JSON Schema Test Suite Vectors & Fixtures (`MIT`)**: Pinned commit `55719286` vectors and adapted test fixtures in [`codec/json_schema_wbtest.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_wbtest.mbt) (168 verbatim format vectors + adapted `metaschema-*.json` / `ref.json` URN), [`codec/json_schema_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/codec/json_schema_test.mbt), [`cli/cli_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/cli/cli_test.mbt), and [`scripts/test_cli_native.py`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/scripts/test_cli_native.py) (Git source only) are distributed under the [JSON Schema Test Suite MIT License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/JSON-Schema-Test-Suite-MIT.txt) (test sources only; not compiled into release binaries).
- **Go Stdlib / Google UUID / Sun fdlibm (1993 & 2004) / Cephes Derived Helpers**: `html_unescape_entity` in [`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/html.mbt) (`src/html/escape.go`), `net_split_host_port`/`net_should_escape_url`/`net_url_unescape_bytes`/`net_check_url_escapes`/`net_validate_url`/`tm_fmt_frac`/`tm_format_duration` in [`builtins/net_time_regexp.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/net_time_regexp.mbt) (`src/net/ipsock.go`, `src/net/url/url.go`, `src/time/time.go`), `uuid_parse_bytes` in [`builtins/uuid.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/uuid.mbt) (`google/uuid` v1.6.0), and `mth_ln`/`mth_exp`/`Jacobi`/`Frexp`/`Ilogb`/`Mod`/`Remainder`/`Erf`/`Erfc`/`Gamma` helpers in [`builtins/math_struct.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.4/builtins/math_struct.mbt) preserve the [Go BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Go-BSD-3-Clause.txt), [Google UUID BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Google-UUID-BSD-3-Clause.txt), [Sun fdlibm 1993 Notice](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/fdlibm-Sun.txt), [Sun fdlibm 2004 Notice](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/fdlibm-Sun-2004.txt), and [Cephes Notice](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/Cephes-Moshier.txt).
- **Compiled `moonbitlang/core`, MoonBit Native Runtime & Platform Runtime Libraries**: Release builds from this checkout use the pinned MoonBit toolchain `1.0.0-rc3+59b6157b9` (`scripts/install_moonbit_pinned.py`, SHA-256 verified) and local CLI build manifests, a separate release `build-info.json`, and a Web IDE `build-manifest.json`. Native CLI binaries compile `moonbitlang/core` (Apache-2.0 + [`LICENSES/MoonBit-Core-NOTICE.txt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/MoonBit-Core-NOTICE.txt), including Go-derived `bigint/arith_wide.mbt` and `bigint/bigint_wide.mbt` for native and wasm and Ryu `double_ryu_nonjs.mbt`; JS Web IDE bundles use JS `bigint_js.mbt` and exclude Ryu) and carry MoonBit runtime notices for [simdutf (`MIT`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/simdutf-MIT.txt), [GCC libbacktrace (`BSD-3-Clause`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/libbacktrace-BSD-3-Clause.txt), and [Microsoft mimalloc v2.1.7 (`MIT`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.5/LICENSES/mimalloc-MIT.txt), plus platform C/OS runtime disclosures in `NOTICE` Section 9d (Windows MSVC `/MT` static `libcmt.lib` under Microsoft Visual Studio / Visual C++ Redistributable terms; Linux/macOS host OS shared libs & `libgcc`/`compiler-rt`; checks for TinyCC dynamic dependencies). The published v0.3.4 artifacts retain their historical RC1 build record; for this checkout, see the current `LICENSES/MoonBit-Core-NOTICE.txt`. All source archives, CLI archives, and Web IDE bundles ship and SHA-256-verify `LICENSE`, `NOTICE`, and all 13 `LICENSES/*.txt` files.
