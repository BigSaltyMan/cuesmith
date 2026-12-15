# CueSmith (`BigSaltyMan/cuesmith`)

**English** | [简体中文](https://github.com/BigSaltyMan/cuesmith/blob/master/README.zh-CN.md)

Pure MoonBit (`moonc >= 1.0.0-rc1`) implementation of **[CUE (Configure, Unify, Execute)](https://cuelang.org/)** — a typed configuration, validation, and data constraint language toolchain built on a mathematical value lattice with **zero external library dependencies** beyond `moonbitlang/core`.

> **Release Status (Published Baseline: `v0.3.2` | Current Source Tree: `v0.3.3` Release Candidate)**
>
> The latest published baseline on [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith) (`moon add BigSaltyMan/cuesmith`) and [GitHub Releases](https://github.com/BigSaltyMan/cuesmith/releases/tag/v0.3.2) is **`v0.3.2`** (`2dd2c2e`), with the zero-backend Web IDE live at [bigsaltyman.github.io/cuesmith](https://bigsaltyman.github.io/cuesmith/). This local source tree prepares the **`v0.3.3` release candidate** (indexed 4-bucket large-workspace LSP rename risk attachment + white-box equivalence suite, reproducible 50/200/500-file LSP workspace benchmarks, hardened SHA-256-verified GitHub Actions CI example in `examples/schema-compat-gate`, synced 11-capability `examples/editor-lsp` docs, and CI-compiled verbatim README Quickstart verification via `scripts/test_docs_examples.py`). Local multi-target strict `--frozen --deny-warn` checks and tests (`wasm` **682/682**, `wasm-gc` **682/682**, `js` **709/709**, `native` **685/685**, **0 `.mbti` diffs** across all 10 library packages), native CLI E2E, LSP 3.17 E2E, executable README Quickstart verification (`wasm-gc`/`js`/`native`), `cue v0.12.1` differential oracle (**`334/334`** `common` PASS + **`23/23`** `cuesmith_ext` PASS, **`0`** `known_diff`), and `release_audit.py`/`package_release.py` self-tests are verified locally; the committed candidate must pass strict clean-checkout source/legal/license audits and non-preview Web IDE bundle acceptance before release tagging or publishing `v0.3.3`.

---

## Why CueSmith?

| Capability | Single-File CUE Port | Official Go `cue` CLI | CueSmith (`BigSaltyMan/cuesmith`) |
| --- | --- | --- | --- |
| **Runtime & Build Targets** | Single-target script / toy parser | Go runtime (binary / Go-Wasm playground; no zero-dep MoonBit `wasm-gc` / JS library embedding) | **Pure 3-target MoonBit (`wasm-gc` / `js` / `native`)** — zero C runtime across all 10 library packages (only `moonbitlang/core`) |
| **Modules & Dependency Graph** | Single-file only; no `cue.mod` | Full `cue.mod` evaluation (no built-in Mermaid/DOT/JSON graph output) | **Sandboxed `cue.mod` + `:pkg` imports + `cuesmith graph`** (`mermaid` / `dot` / `json` + `--include-stdlib`) |
| **Equivalence-Verified `trim`** | Not supported | `cue trim` (Go-only; no MoonBit library API) | **`cuesmith trim` with Post-Trim Equivalence Self-Proof** (re-parse + re-eval + bidirectional subsumption) |
| **Cross-Format Schema Diff & CI Gates** | Not supported | Separate `vet`/`export`; no built-in cross-format `diff-schema` CI gate | **OpenAPI 3.0/3.1 + JSON Schema + CUE `diff-schema`** emitting **SARIF 2.1.0 & Markdown PR Summary** CI gates (`--fail-on-breaking`) |
| **LSP 3.17 & Zero-Backend IDE** | None | Go `cue lsp` (native only; no browser Web Worker IDE) | **Single pure-MoonBit LSP 3.17 core** powering BOTH native `cuesmith lsp` (VS Code / Neovim) AND zero-backend Web Worker **[CueSmith Web IDE](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/web-ide)** |
| **Regex & Differential Oracle** | Host regex / ad-hoc tests | Reference implementation (`cue v0.12.1`) | **Linear-time RE2-style Thompson NFA + UCD 16.0.0** (incl. `(?i)`/`(?m)`/`(?s)`/`(?U)`, zero ReDoS) + **357-vector differential oracle** (`334/334` `common` matching `cue v0.12.1`, `23` `cuesmith_ext`, `0` `known_diff`) |

### 30-Second Flagship CLI Showcase

```sh
# 1. Cross-format OpenAPI compatibility report (Markdown PR Summary)
cuesmith diff-schema --format markdown examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml

# 2. Equivalence-self-proved trimming of redundant concrete fields (visible unified diff; Bash / POSIX sh)
printf '#Server: { host: string | *"127.0.0.1", port: int | *8080 }\nsrv: #Server & { host: "127.0.0.1", port: 9090 }\n' | cuesmith trim --diff -
# PowerShell equivalent:
# "#Server: { host: string | *`"127.0.0.1`", port: int | *8080 }`nsrv: #Server & { host: `"127.0.0.1`", port: 9090 }`n" | cuesmith trim --diff -

# 3. Module dependency graph visualization (Mermaid / Graphviz DOT / RFC 8259 JSON)
cuesmith graph --format mermaid examples/multi-pkg-mod/app
```

Expected-failure CI gate (writes `compat.sarif` atomically and intentionally exits `1` when breaking changes are detected):

```sh
cuesmith diff-schema --format sarif --fail-on-breaking -o compat.sarif examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue
```

Long-running pure-MoonBit LSP 3.17 language server over binary JSON-RPC 2.0 `stdio` (launched by editors such as VS Code / Neovim rather than exiting immediately):

```sh
cuesmith lsp
```

### 10-Package Layered Architecture

```text
  syntax ─► eval ─┬─► codec    ─┬─► compat ──┐
                  ├─► builtins ─┼─► modsys ──┼─► trim ──► lsp ──► cli ──┬─► cmd/cuesmith (native + C11 I/O)
                  └─────────────┴────────────┴──────────────────────────┴─► cmd/studio   (browser JS ESM)
                                   ▲
                    BigSaltyMan/cuesmith (root facade: cuesmith.mbt)
```

All **10** library packages (`BigSaltyMan/cuesmith`, `syntax`, `eval`, `codec`, `builtins`, `modsys`, `trim`, `compat`, `lsp`, `cli`) expose locked `.mbti` interfaces and compile cleanly on `wasm-gc`, `js`, and `native`. Host OS/browser glue lives strictly in `cmd/cuesmith` and `cmd/studio` (see [Architecture Guide](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/architecture.md)).

---

## Highlights

- **Core CUE Frontend & Comment-Preserving Formatter (`syntax`)**
  - UTF-8 byte-offset lexer (`tokenize`, `tokenize_with_comments`) with CRLF-safe comment tracking, hex/octal/binary numbers, `_` separators, SI/IEC multipliers (`K`–`P`, `Ki`–`Pi`), normal/multiline/raw strings & bytes, and nested `\(...)` interpolation.
  - Core recursive-descent parser with strict JSON superset support, automatic comma insertion, definitions (`#Def`), hidden/optional/required/dynamic/pattern/aliased fields, `let` bindings, embeddings, ellipsis, comprehensions, all 7 operator precedence levels, and `MAX_PARSE_DEPTH = 128`.
  - Canonical `cue fmt`-style formatter (`@cuesmith.format`) preserving leading, inline, between-declaration, and EOF comments with verified idempotence.
- **Value Lattice Evaluator & Closedness Engine (`eval`)**
  - Commutative, associative, idempotent unification (`&`) across `Top` (`_`), `Bottom` (`_|_`) with 14 structured `CueErrorKind` variants & exact field paths, `null`, `bool`, arbitrary-precision `BigInt` integers, arbitrary-precision base-10 `Decimal` floats (`34`-digit round-half-away-from-zero division aligned with `cue v0.12.1`, `-0.0` normalized to `0.0`), `string`, `bytes`, open/closed structs, open/closed lists, disjunctions (`|`) with defaults (`*`), and deferred validators.
  - Exact numeric/string/bytes bounds simplification & contradiction detection, predeclared aliases (`uint`, `int8`..`int128`, `uint8`..`uint128`, `rune`, `float32`, `float64`), AND-of-ORs struct closedness propagation, lattice subsumption (`subsumes` / `subsumes_with_options` / `SubsumesOptions` with `final_mode`, `ignore_closed`, discrete `Int` normalization, conservative regex checks, and closedness), two-phase struct & list comprehensions, outer-cycle-safe cycle detection, and bounded `EvalLimits` anti-DoS guardrails.
- **Equivalence-Verified Trimming (`trim`)**
  - Removes redundant concrete fields implied by schemas, defaults, patterns, or comprehensions across single files, schema+data pairs, multi-file sets, and `cue.mod` packages (`trim_source`, `trim_against_schema`, `trim_sources`, `trim_package`, `unified_diff`, `TrimOptions`).
  - Enforces a Duplicate Concrete Sibling Guard, conservative `#Def`/`_hidden`/`?`/`!`/`@attr`/`& {}` preservation, comment-preserving formatting, and a mandatory fail-closed Post-Trim Equivalence Self-Proof (re-parse + re-eval + bidirectional subsumption).
- **Linear-Time RE2-Style NFA Regex Engine (`UCD 16.0.0`)**
  - Pure-MoonBit Thompson NFA (`O(states * chars)`) with zero catastrophic backtracking, backed by SHA-256-verified Unicode 16.0.0 tables (`eval/regex_unicode.mbt`): Simple Case Folding (`C+S`), all 37 General Categories (`30` subcategories + `7` major categories) plus `ASCII`/`Any` (`39` property entries), all 171 Unicode Scripts, `\p{^...}` / `\P{^...}` negation, and `(?i)`/`(?m)`/`(?s)`/`(?U)` (plus `(?-...)` / `(?flags:...)`) inline flags.
- **9 Global Built-ins & 22 Standard Library Packages (`builtins`)**
  - Global built-ins: `len`, `close`, `and`, `or`, `div`, `mod`, `quo`, `rem`, `matchN`.
  - Standard library (all 22 pure CUE `v0.12.1` packages, **337/337 [100.0%] symbols**, **all 22/22 packages at 100%**): `strings`, `list` (including `list.MatchN` and custom `list.Sort`/`list.SortStable`/`list.IsSorted` comparator structs), `math`, `math/bits`, `struct`, `regexp` (all 11 functions including PikeVM capture-group `FindSubmatch`/`FindAllSubmatch`/`FindNamedSubmatch`/`FindAllNamedSubmatch`/`ReplaceAll`), `encoding/json`, `encoding/yaml`, `encoding/base64`, `encoding/hex`, `encoding/csv`, `net`, `time`, `strconv`, `path`, `crypto/md5`, `crypto/sha1`, `crypto/sha256`, `crypto/sha512`, `crypto/hmac`, `uuid`, and `html`.
- **Validation, Codecs, JSON Schema & OpenAPI 3.0/3.1 (`codec`)**
  - Strict RFC 8259 JSON (`vet_json`, `export_json`), YAML 1.2 Core Schema with anchors/aliases (`&`/`*`), merge keys (`<<`), multi-document streams (`---`/`...`), non-string scalar keys, and explicit `?` complex scalar keys (`vet_yaml`, `export_yaml`), concreteness checking (`check_concrete`), canonical evaluated-value formatting (`format_value`), fail-closed **Direct JSON Schema validation** (`codec/json_schema_eval.mbt`, `codec/json_schema_format.mbt`, `codec/json_schema_idna.mbt`, `@cuesmith.vet_json_schema`, `cuesmith vet --schema-format json-schema [--content-assertion] [--format-assertion]`, achieving **100% (`1,302/0/0`)** on Draft 2020-12 Root, **`929/0/0`** on Draft-07 Root, **`890/0/0` (100%)** on Draft 2020-12 `optional/format`, and **`809/0/0` (100%)** on Draft-07 `optional/format`, with Draft 2020-12 `unevaluatedProperties`/`unevaluatedItems` annotation propagation, `contentEncoding`/`contentMediaType`/`contentSchema` annotation-only default plus opt-in `assert_content=true` / `--content-assertion`, `vocab/format-assertion` & opt-in `--format-assertion` / `assert_format=true` covering **all 20 standard format validators** including SHA-256-verified Unicode 16.0.0 IDNA 2008 / UTS #46 `hostname`, `idn-hostname`, and `idn-email`, offline custom `$schema` & Core §8.1.2 `$vocabulary` execution, embedded `$id`, `$anchor`, `$dynamicRef`/`$dynamicAnchor`, built-in offline canonical Draft-07 / Draft 2020-12 meta-schemas, ECMA-262 `/u` regex lowering for `\p{...}`/`\P{...}`/`\c[A-Za-z]`, and caller-provided offline cross-document `external_resources?` / `--schema-resource` / `--schema-resource-map`), fail-closed **JSON Schema Draft-07 / Draft 2020-12 import** (`import_json_schema`, supporting exact `Decimal` bounds/`multipleOf` within `|exp| <= 1000`, embedded `$id`, local `$anchor` / Draft-07 `$id: "#anchor"`, offline meta-schemas, offline custom `$schema` & `$vocabulary` execution, cross-document `$ref`/`$dynamicRef` via explicit offline `external_resources?`, ECMA-262 `/u` regex lowering, `propertyNames`, `contains`/`minContains`/`maxContains`, `dependentRequired`/`dependentSchemas`/`dependencies`, and `if`/`then`/`else`, while rejecting `unevaluated*`, `content*`, and `vocab/format-assertion` with `InvalidArg` because dynamic annotations and opt-in assertion semantics cannot be losslessly flattened to static CUE AST), fail-closed **Draft 2020-12 reverse export** (`export_json_schema` for the lossless CUE subset only), and fail-closed **OpenAPI 3.0 / 3.1 JSON & YAML import-only** `components.schemas` compilation (`codec/openapi.mbt`: `is_openapi_document`, `import_openapi_schemas`, `import_openapi_schema_map`). See [Language Support Matrix, Staged Roadmap & Guardrails](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/language-support.md) for dialect-split compatibility tables, per-dialect verification counts, and validation-vs-conversion boundaries.
- **Schema Compatibility, Markdown PR Summary & SARIF 2.1.0 Gate (`compat`)**
  - Subsumes-backed backward-compatibility analyzer (`diff_schemas`, `diff_values`, `diff_packages`, `format_text`, `format_json`, `format_markdown` GFM PR summary, `format_sarif` SARIF 2.1.0, `SchemaFormat`, `ChangeSeverity`, `ChangeKind` `CS001`–`CS022`) across CUE, JSON Schema, OpenAPI 3.0/3.1, and `cue.mod` package directories, enforcing the soundness invariant tied to `@eval.subsumes`.
- **Module System, Cross-Package Imports & Dependency Graph (`modsys`)**
  - Sandboxed `ModuleFs` & deterministic `MemoryFs` package resolution (`cue.mod/module.cue` upward discovery, directory package aggregation, `:pkg` qualifiers, ancestor directory inheritance, vendored `cue.mod/{pkg,gen,usr}/...` resolution, package-private `_hidden` stripping, `ImportCycle` diagnostics, module-sandboxed `@extern(embed)` + `@embed(file=..., glob=..., type=...)`, and fail-closed symlink/traversal/resource guardrails).
  - Deterministic package dependency graph builder and formatters (`build_dep_graph`, `PackageDepGraph`, `format_graph_mermaid`, `format_graph_dot`, `format_graph_json`) with optional stdlib edge visibility (`include_stdlib`).
- **Pure 3-Target `cli` + Standalone Native `cuesmith` Binary**
  - Target-agnostic CLI dispatcher (`BigSaltyMan/cuesmith/cli`, published in the library package and tested on `wasm-gc`, `js`, and `native`) plus a zero-dependency native executable (`cmd/cuesmith`) providing `eval` (`-t`/`--inject`), `vet` (`--schema-format auto|cue|json-schema|openapi`, `-t`/`--inject`), `export`, `def`, `fmt`, `trim`, `import-schema`, `export-schema`, `diff-schema` (`text|json|markdown|sarif`, `--fail-on-breaking`, `--old-format`, `--new-format`, `-d`, `--indent`, `-o`), `graph` (`mermaid|dot|json`, `--include-stdlib`, `--indent`, `-o`), `lsp`, `version`, and `help` (including directory/`cue.mod` package targets such as `./app` and `./multi:alpha`).
- **Pure MoonBit LSP 3.17 Language Server (`lsp`, `cuesmith lsp`)**
  - Zero-dependency LSP 3.17 / JSON-RPC 2.0 engine (`BigSaltyMan/cuesmith/lsp`, `lsp/server.mbt`) compiling on `wasm-gc`, `js`, and `native`, powering both `cuesmith lsp` over `stdio` (with unbuffered `cuesmith_read_stdin_chunk` pipe reads) and browser IDE integrations.
  - Supports UTF-16 surrogate-pair positions, incremental `didChange`, multi-file `cue.mod` in-memory overlays, and **11** core LSP 3.17 capabilities: live `publishDiagnostics` (including sibling re-publishing), Markdown `hover` (lattice value, disjunction defaults, `//` doc comments), cross-package `definition` & `references`, hierarchical `documentSymbol`, `workspace/symbol`, 22-package / 337-symbol stdlib + user/schema `completion`, comment-preserving `formatting`, `codeAction` (`"Trim redundant fields"` + `"Format CUE document"`), range-filtered `inlayHint`, `prepareRename`/`rename` (atomic cross-file `WorkspaceEdit`), and `semanticTokens/full` & `semanticTokens/range`, with ready-to-use VS Code & Neovim configs in [`examples/editor-lsp`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/editor-lsp).
- **Zero-Backend Browser CueSmith Web IDE**
  - Offline 5-view Architectural Drafting Studio ES Module build (`cmd/studio` 13 ESM exports → `examples/web-ide`, live at [bigsaltyman.github.io/cuesmith](https://bigsaltyman.github.io/cuesmith/)) with **EN / 中文** bilingual interface switcher executing inside an isolated Module Web Worker (`lsp/`, `modsys/`, `trim/`, `compat/` client-side): **Multi-File `cue.mod` IDE** (live LSP 3.17 diagnostics, semantic highlighting overlay, Markdown hover, cross-file `definition` jump, `references`, `documentSymbol`, `Ctrl+Shift+O` `workspace/symbol`, `F2`/`Enter` atomic `rename`, `completion`, formatting, plus Post-Trim Unified Diff & Equivalence Proof), **Cross-Format Schema Diff (Human Report / Markdown PR / SARIF 2.1.0 Audit)** (OpenAPI 3.0/3.1, CUE, JSON Schema), **Live `vet` & Export**, **5-State Lattice Convergence Inspector**, and **JSON Schema ↔ CUE + 4 Guardrail Stress Presets**.
- **Differential Oracle, Red-Team Hardening & Release Automation**
  - 357 structured differential test vectors (`357/357` offline `--mode self`; `334/334` `common` vectors match pinned `cue v0.12.1` identically in `--mode oracle`, plus `23/23` `cuesmith_ext` self-contracts and `0` `known_diff` divergences).
  - Dedicated adversarial red-team test suites covering [`modsys/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/modsys/redteam_test.mbt) (symlink escape, traversal/NUL-byte, case-collision/drive normalization, `ModLimits` bombs), [`lsp/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/lsp/redteam_test.mbt) (malformed framing, JSON depth/surrogate `-32700`, edit burst churn, adversarial CUE recovery, overlay symlink rejection), [`trim/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/trim/redteam_test.mbt) (24-case equivalence/idempotence suite, multi-file `cue.mod` trimming, tight budgets, combinatorial CRLF fuzz matrix), and [`compat/redteam_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/master/compat/redteam_test.mbt) (fail-closed OpenAPI 3.0/3.1 negative suite, 18 `subsumes_with_options` soundness pairs, strict JSON/SARIF 2.1.0 escaping).
  - Deterministic 4-platform release packaging via [`scripts/package_release.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/package_release.py) (`windows-x86_64`, `linux-x86_64`, `linux-arm64`, `macos-arm64` archives with `SHA256SUMS` & `build-info.json`), tag-triggered [`.github/workflows/release.yml`](https://github.com/BigSaltyMan/cuesmith/blob/master/.github/workflows/release.yml), and [`docs/release-checklist.md`](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/release-checklist.md).

---

## Installation

Install the latest published package from [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith):

```sh
moon add BigSaltyMan/cuesmith
```

For local source development against an unreleased checkout, you can also link a cloned repository via `moon.work` and pin `BigSaltyMan/cuesmith@0.3.3` in `moon.mod` (see [`examples/basic-vet`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/basic-vet) for a complete runnable setup). Then import the library in your package's `moon.pkg`:

```text
import {
  "BigSaltyMan/cuesmith",
}
```

The published package includes all **10** pure 3-target library packages (`BigSaltyMan/cuesmith`, `syntax`, `eval`, `modsys`, `trim`, `codec`, `builtins`, `compat`, `lsp`, `cli`, each with a locked `.mbti` interface) and excludes native/JS host entrypoints under `cmd/` so downstream `wasm-gc`, `js`, and `native` consumers build cleanly without target-specific stubs.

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

| Function | Purpose |
| --- | --- |
| `@cuesmith.tokenize(source)` | Lex CUE source into `Array[@syntax.Token]` |
| `@cuesmith.parse(source)` / `@cuesmith.parse_expr(source)` | Parse a CUE file (`@syntax.File`) or standalone expression (`@syntax.Expr`) |
| `@cuesmith.format(source)` | Format CUE source canonically while preserving comments |
| `@cuesmith.eval(source, limits?, tags?)` / `@cuesmith.eval_all(sources, limits?, tags?)` | Evaluate single or multi-file CUE into `@eval.Value` with all 22 supported stdlib packages, optional `@tag` injection, and `@if`/`@ignore` build tags |
| `@cuesmith.eval_module_package(fs, target_dir, pkg_name?, expr?, cwd?, limits?)` | Resolve and evaluate a `cue.mod` package against a sandboxed `@modsys.ModuleFs` |
| `@cuesmith.eval_memory_module(files, target_dir?, pkg_name?, expr?, limits?)` | Resolve and evaluate a multi-package `cue.mod` graph from in-memory `(path, source)` pairs |
| `@cuesmith.subsumes(a, b, limits?, final_mode?, ignore_closed?)` | Check CUE lattice subsumption `b ⊑ a` (`a` subsumes `b`) with stdlib validators |
| `@cuesmith.trim(source, path?, options?)` | Trim redundant concrete fields from a CUE source with post-trim equivalence self-proof |
| `@cuesmith.trim_against_schema(schema, data, data_path?, options?)` | Trim redundant concrete fields from `data` against a read-only `schema` |
| `@cuesmith.vet(schema, data, def_name?, limits?, tags?)` | Validate CUE data against a CUE schema and verify concreteness |
| `@cuesmith.vet_json(schema, json_data, def_name?, limits?, tags?)` | Validate strict RFC 8259 JSON data against a CUE schema |
| `@cuesmith.vet_yaml(schema, yaml_data, def_name?, limits?, tags?)` | Validate YAML 1.2 Core Schema data against a CUE schema |
| `@cuesmith.vet_json_schema(schema_json, data, def_name?, is_yaml_data?, limits?, tags?, external_resources?, assert_content?, assert_format?)` | Validate strict JSON or YAML data directly against a Draft-07 / 2020-12 JSON Schema |
| `@cuesmith.export_json(sources, limits?, indent?, tags?)` | Unify CUE sources and emit deterministic RFC 8259 JSON |
| `@cuesmith.export_yaml(sources, limits?, tags?)` | Unify CUE sources and emit deterministic YAML 1.2 Core Schema |
| `@cuesmith.import_json_schema(schema_json, def_name?, limits?)` | Import JSON Schema Draft-07 / Draft 2020-12 into self-contained CUE |
| `@cuesmith.import_openapi_schemas(source, schema_name?, limits?)` | Import OpenAPI 3.0 / 3.1 JSON or YAML `components.schemas` into CUE definitions |
| `@cuesmith.export_json_schema(cue_source, def_name?, limits?, indent?)` | Export CUE definitions/values to JSON Schema Draft 2020-12 |
| `@cuesmith.diff_schema(old_source, new_source, options?)` | Compare two CUE, JSON Schema, or OpenAPI 3.0/3.1 schemas for backward compatibility (`@compat.CompatReport`) |
| `@cuesmith.diff_schema_values(old_val, new_val, old_label?, new_label?, limits?)` | Compare two evaluated `@eval.Value` schemas for backward compatibility (`@compat.CompatReport`) |
| `@cuesmith.format_compat_text(report)` / `format_compat_json(report, indent?)` | Render a `@compat.CompatReport` as human text or deterministic JSON |
| `@cuesmith.format_compat_markdown(report)` / `format_compat_sarif(report, indent?)` | Render a `@compat.CompatReport` as a GitHub-Flavored Markdown PR summary or SARIF 2.1.0 |
| `@cuesmith.dep_graph_package(fs, target_dir, pkg_name?, cwd?, include_stdlib?, limits?)` / `dep_graph_memory(files, target_dir?, pkg_name?, include_stdlib?, limits?)` | Resolve and build a `@modsys.PackageDepGraph` from `ModuleFs` or in-memory files |
| `@cuesmith.format_dep_graph_mermaid(graph)` / `format_dep_graph_dot(graph)` / `format_dep_graph_json(graph, indent?)` | Format a `@modsys.PackageDepGraph` as Mermaid `graph TD`, Graphviz DOT, or RFC 8259 JSON |
| `@cuesmith.format_value(val)` | Render an evaluated `@eval.Value` as canonical CUE text |

---

## Native CLI Quickstart (`cuesmith`)

Build the standalone native binary from the repository root (Python 3 stdlib only):

```sh
# Linux / macOS
BIN="$(python3 scripts/build_cli.py)"

# Windows (PowerShell)
$BIN = (python scripts/build_cli.py).Trim()
```

Core subcommands (see the full [CLI Reference](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md)):

```sh
# Evaluate CUE files or expressions
"$BIN" eval examples/k8s-template/base.cue examples/k8s-template/staging.cue
"$BIN" eval -c --out json examples/k8s-template/base.cue examples/k8s-template/prod.cue

# Validate JSON, YAML, or CUE inputs against CUE, JSON Schema, or OpenAPI schemas (with -d / --schema-format / --json)
"$BIN" vet examples/basic-vet/schema.cue examples/basic-vet/valid.json
"$BIN" vet --schema-format json-schema examples/json-schema-import/service.schema.json examples/json-schema-import/valid.json
"$BIN" vet --json examples/basic-vet/schema.cue examples/basic-vet/invalid.json

# Export unified manifests as JSON, YAML, or CUE
"$BIN" export --out yaml examples/k8s-template/base.cue examples/k8s-template/prod.cue

# Print normalized, self-contained CUE definitions
"$BIN" def -e "#Deployment" examples/k8s-template/base.cue

# Format CUE files with comment preservation (--check for CI, -w for atomic in-place write)
"$BIN" fmt --check examples/basic-vet/schema.cue

# Trim redundant concrete fields (--diff to preview, --check for CI, -w for atomic in-place write)
"$BIN" trim --diff examples/k8s-template/base.cue examples/k8s-template/prod.cue

# JSON Schema forward import (Draft-07/2020-12) and Draft 2020-12 reverse export (lossless subset)
"$BIN" import-schema examples/json-schema-import/service.schema.json -d "#Service" -o /tmp/service.cue
"$BIN" vet -d "#Service" /tmp/service.cue examples/json-schema-import/valid.json
"$BIN" export-schema -d "#Service" /tmp/service.cue

# Schema compatibility, Markdown PR summary, and SARIF 2.1.0 CI gate (OpenAPI, CUE, JSON Schema, cue.mod)
"$BIN" diff-schema examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml
"$BIN" diff-schema --format markdown examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml
"$BIN" diff-schema --format sarif --fail-on-breaking -o /tmp/compat.sarif \
  examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue

# Visualize cue.mod package dependency graph (Mermaid, Graphviz DOT, or JSON)
"$BIN" graph --format mermaid examples/multi-pkg-mod/app
"$BIN" graph --format json --include-stdlib examples/multi-pkg-mod/app

# Start the built-in LSP 3.17 language server over stdio (for VS Code, Neovim, etc.)
"$BIN" lsp
```

---

## Zero-Backend CueSmith Web IDE

- **Live GitHub Pages Demo:** [`https://bigsaltyman.github.io/cuesmith/`](https://bigsaltyman.github.io/cuesmith/) — deployed automatically on every push to `master` by [`.github/workflows/pages.yml`](https://github.com/BigSaltyMan/cuesmith/blob/master/.github/workflows/pages.yml) (live static bundle built directly from `cmd/studio`).

Build the offline static 5-view studio bundle locally into `_build/web-ide/` (compiles `cmd/studio`'s 13 JS ESM exports and assembles HTML/CSS/Worker assets with zero CDN dependencies):

```sh
python3 scripts/build_studio.py
python3 -m http.server 8080 --directory _build/web-ide
```

Open `http://127.0.0.1:8080/` in any modern browser to explore the Multi-File `cue.mod` IDE (LSP 3.17, Post-Trim Diff/Equivalence Proof, and Interactive SVG / Mermaid / DOT / JSON Package Dependency Graph with click-to-jump and `Include stdlib`), Schema Diff (Human Report / Markdown PR / SARIF 2.1.0 Audit), Live `vet` & Export, 5-State Lattice Inspector, and JSON Schema (`import` Draft-07/2020-12 / `export` Draft 2020-12) + Guardrail Stress Lab inside a Module Web Worker. See [`examples/web-ide`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/web-ide) for details and automated Node ESM verification (`python3 scripts/test_studio.py`).

![CueSmith Web IDE — Multi-File LSP 3.17 Editor & Interactive Package Dependency Graph](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-ide.png?raw=true)

![CueSmith Web IDE — OpenAPI Schema Diff & Markdown PR Summary](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/assets/web-ide-compat.png?raw=true)

---

## Native CLI Benchmarks (`scripts/bench.py`)

Measured locally with [`scripts/bench.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/bench.py) (`python3 scripts/bench.py --runs 7 --markdown`):

- **Methodology:** End-to-end native CLI wall-clock latency (**includes OS process startup**; build time excluded, immutable `examples/` inputs)
- **Environment:** baseline commit `258ba5b` (Commit 16 CLI binary), OS `Windows-11-10.0.26300-SP0` (`AMD64`), Python `3.14.6`, warmup=2, runs=7

| Workload | Description | Min (ms) | Median (ms) | p95 (ms) | Mean (ms) |
| :--- | :--- | ---: | ---: | ---: | ---: |
| `eval` | Evaluate multi-pkg module `./app` to concrete JSON | 35.96 | **38.12** | 42.59 | 38.80 |
| `vet` | Validate multi-pkg module `./app` constraints | 36.64 | **42.63** | 50.69 | 43.02 |
| `diff-schema` | OpenAPI v1 vs v2 breaking schema diff (`--format json`) | 39.30 | **41.50** | 53.86 | 42.88 |
| `trim` | Equivalence-proven trim check on multi-pkg `./app` | 38.12 | **43.35** | 49.62 | 43.59 |
| `graph` | Resolve package dependency graph JSON (w/ stdlib) | 37.88 | **40.27** | 41.79 | 40.20 |
| `fmt` | Format CUE source via immutable stdin stream | 31.71 | **33.20** | 36.42 | 33.62 |

Compare against official `cue` if installed on `PATH` via `python3 scripts/bench.py --compare-cue`.

### Multi-File Workspace LSP 3.17 Benchmarks (`scripts/bench_lsp.py`)

Measured locally with [`scripts/bench_lsp.py`](https://github.com/BigSaltyMan/cuesmith/blob/master/scripts/bench_lsp.py) (`python3 scripts/bench_lsp.py --scales 50,200,500 --workload both --warmup 3 --runs 20 --compare-bin /path/to/cuesmith-v0.3.2 --markdown`) on exact `50` / `200` / `500` business `.cue` file `cue.mod` workspaces, comparing `cuesmith 0.3.3` (indexed risk attachment, 12-char SHA-256 prefix `91c566993e96`) against frozen published `cuesmith 0.3.2` (`2dd2c2e`, 12-char SHA-256 prefix `7f6bf368da80`) on `Windows-11-10.0.26300-SP0` (`AMD64`), Python `3.14.6`:

| Workload | `.cue` Files (Pkgs) | Rename Edits | Cold Open (ms) | `workspace/symbol` P50/P95 (ms) | `prepareRename` P50/P95 (ms) | `rename` P50/P95 (ms) | `v0.3.2` `rename` P50/P95 (ms) | `rename` Speedup | `semanticTokens` [1 file] P50/P95 (ms) | Peak WS |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `standard` | 50 (11) | 51 (50 URIs) | 29.16 | 23.60 / 25.22 | 33.44 / 36.64 | **55.43** / 57.55 | 52.92 / 56.27 | **0.95x** | 1.55 / 2.11 | 19.04 MiB |
| `standard` | 200 (41) | 201 (200 URIs) | 29.52 | 84.19 / 86.25 | 132.05 / 139.22 | **218.66** / 226.48 | 224.38 / 230.38 | **1.03x** | 1.47 / 1.84 | 40.47 MiB |
| `standard` | 500 (101) | 501 (500 URIs) | 30.13 | 204.40 / 215.54 | 337.28 / 356.00 | **560.54** / 598.47 | 549.94 / 567.43 | **0.98x** | 1.95 / 2.67 | 84.45 MiB |
| `risk-dense` | 50 (11) | 51 (50 URIs) | 31.27 | 29.09 / 31.08 | 45.71 / 48.70 | **79.49** / 84.87 | 81.39 / 88.16 | **1.02x** | 1.64 / 2.49 | 24.65 MiB |
| `risk-dense` | 200 (41) | 201 (200 URIs) | 30.03 | 107.89 / 111.07 | 187.32 / 196.18 | **330.82** / 345.64 | 342.75 / 359.59 | **1.04x** | 1.56 / 2.07 | 63.71 MiB |
| `risk-dense` | 500 (101) | 501 (500 URIs) | 29.47 | 264.10 / 279.76 | 468.10 / 503.76 | **858.32** / 912.30 | 925.17 / 959.30 | **1.08x** | 1.64 / 2.04 | 141.25 MiB |

In this 20-run local comparison, standard-workload rename median latency varied from `-2.55%` to `+4.74%` relative to `v0.3.2`, while risk-dense workloads showed measured median speedups of `1.02x`, `1.04x`, and `1.08x` at 50, 200, and 500 files respectively (`1.09x` for combined `prepareRename + rename` at 500 files). These results describe the measured environment and do not establish a universal performance guarantee. (`semanticTokens` measures single-file `schema/types.cue` [520 bytes, 69 tokens]; `workspace/symbol` caps responses at `MAX_WORKSPACE_SYMBOLS = 200`; `risk-dense` scales static string-index expressions linearly with workspace size while verifying fail-closed rejection on risky fields — see [CLI Reference](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md) for methodology and complexity notes.)

---

## Examples & Documentation

### Runnable Examples

- [`examples/basic-vet`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/basic-vet) — CLI `vet` workflow + standalone MoonBit library consumer calling `@cuesmith.vet_json` and `@cuesmith.export_json` across all 3 targets.
- [`examples/k8s-template`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/k8s-template) — Multi-environment Kubernetes `Deployment` base schema + `staging`/`prod` overlays exported to YAML/JSON.
- [`examples/json-schema-import`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/json-schema-import) — Draft 2020-12 JSON Schema `$defs`/`$ref` import into CUE `#Schema` followed by `vet` validation.
- [`examples/multi-pkg-mod`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/multi-pkg-mod) — Multi-package `cue.mod` module with cross-package schema/defaults imports, multi-file unification, and CLI `export`/`vet`/`def`/`export-schema`/`trim`/`graph` workflows.
- [`examples/schema-compat-gate`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/schema-compat-gate) — OpenAPI 3.0.3 (`openapi-v1.yaml`/`openapi-v2.yaml`) and CUE (`schema-v1.cue`/`schema-v2.cue`) compatibility diffing with Markdown PR summaries & SARIF 2.1.0 CI gate (`testdata/compat/` fixtures included in [`testdata/compat`](https://github.com/BigSaltyMan/cuesmith/tree/master/testdata/compat)).
- [`examples/editor-lsp`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/editor-lsp) — VS Code and Neovim 0.10+/0.11+ editor configurations for `cuesmith lsp` (plus canonical session walkthrough in [`testdata/lsp/basic_session.json`](https://github.com/BigSaltyMan/cuesmith/blob/master/testdata/lsp/basic_session.json)).
- [`examples/web-ide`](https://github.com/BigSaltyMan/cuesmith/tree/master/examples/web-ide) — Zero-backend 5-view browser CueSmith Web IDE (Multi-File `cue.mod` LSP 3.17, Trim Proof & Package Dependency Graph, Schema Diff with Human Report / Markdown PR / SARIF 2.1.0, Live `vet`, Lattice Inspector, JSON Schema ↔ CUE & Stress Lab) powered by `cmd/studio`'s 13 ESM exports in a Module Web Worker.

### Reference Documentation

- [Language Support Matrix, Staged Roadmap & Guardrails](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/language-support.md) — Explicit CUE & JSON Schema Draft-07/2020-12 compatibility matrix (`v0.3.3` candidate building on published `v0.3.2`, with full core validation & staged long-tail roadmap), per-dialect verification counts, reproducible 34-digit `Decimal` / RE2 `(?U)` / dependent-field Schema case studies, validation-vs-conversion boundaries, and the 357-vector `cue v0.12.1` oracle summary (`334/334` `common`, `23/23` `cuesmith_ext`, `0` `known_diff`).
- [Architecture Guide](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/architecture.md) — 10-package DAG, lattice representation, AND-of-ORs closedness, comprehensions, cycle detection, RE2 NFA + UCD 16.0.0 engine, lattice subsumption, `trim` self-proof, `modsys` graph builder, `compat` Markdown/SARIF 2.1.0 engine, `lsp` 3.17 engine, CLI layering, and the 13-export `cmd/studio` Web Worker Web IDE.
- [Built-ins & Standard Library Reference](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/builtins.md) — Exact signatures and edge cases for all 9 global built-ins and 22 stdlib packages (`337/337` CUE `v0.12.1` symbols, 100.0%).
- [CLI Reference](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli.md) — Subcommands (`eval`, `vet`, `export`, `def`, `fmt`, `trim`, `import-schema`, `export-schema`, `diff-schema`, `graph`, `lsp`), flags, exit codes, structured `vet --json` schema, and atomic writes.
- [Release Checklist](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/release-checklist.md) — Pre-flight checks, `release_audit.py` & `package_release.py` verification, `mooncakes.io` publish, and 4-platform GitHub Release workflow.
- [Changelog](https://github.com/BigSaltyMan/cuesmith/blob/master/CHANGELOG.md) — Version history and release notes.

---

## Development & Verification

Requires MoonBit toolchain `moonc >= 1.0.0-rc1`:

```sh
# 1. Formatting and public interface (.mbti) baseline check
moon fmt --check
moon info --frozen && git diff --exit-code -- '*.mbti'

# 2. Strict typechecks (--frozen --deny-warn) and test suites across all 3 targets
moon check --frozen --deny-warn --target wasm-gc && moon test --frozen --deny-warn --target wasm-gc
moon check --frozen --deny-warn --target js      && moon test --frozen --deny-warn --target js
moon check --frozen --deny-warn --target native  && moon test --frozen --deny-warn --target native

# 3. Native CLI build, real-subprocess CLI & LSP E2E tests, executable README Quickstart checks, and 357-vector differential oracle
python3 scripts/build_cli.py --self-test
python3 scripts/build_cli.py
python3 scripts/test_cli_native.py
python3 scripts/test_lsp_e2e.py
python3 scripts/test_docs_examples.py --self-test
python3 scripts/test_docs_examples.py
python3 scripts/differential_oracle.py --self-test
python3 scripts/differential_oracle.py --mode self

# 4. Web IDE static bundle, Node ESM acceptance suite, and CLI / LSP benchmarks
python3 scripts/build_studio.py
python3 scripts/test_studio.py
python3 scripts/bench.py --self-test
python3 scripts/bench.py --runs 7 --markdown
python3 scripts/bench_lsp.py --self-test
python3 scripts/bench_lsp.py --scales 50,200,500 --warmup 3 --runs 20 --markdown

# 5. Release packager self-tests and full dual-artifact Clean-Source & Mooncakes package release audit
python3 scripts/package_release.py --self-test
python3 scripts/release_audit.py --self-test
python3 scripts/release_audit.py
```

---

## License & Third-Party Notices

> **Release references**: The license and notice links below use the `v0.3.3` release reference matching `moon.mod`. While this candidate remains local, inspect the files in the current checkout. The optional `scripts/release_audit.py --verify-remote` check compares the remote release commit and legal files with the local checkout once published.

- **CueSmith** is licensed under the [Apache License, Version 2.0](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSE). See [`NOTICE`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/NOTICE) for section-scoped third-party copyright notices, applicable license texts, disclaimers, and per-artifact distribution mappings under Section 4(d) of Apache-2.0.
- **Unicode UCD 16.0.0 (`Unicode-3.0`)**: Derived tables/predicates in [`eval/regex_unicode.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/eval/regex_unicode.mbt) (`scripts/gen_regex_unicode.py`), [`builtins/strings.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/strings.mbt) (`str_lower_ranges`, `str_upper_ranges`, `str_char_to_title`, `str_is_space`), [`builtins/strconv.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/strconv.mbt) (`scv_cat_c_ranges`, `scv_is_non_ascii_zs`), and [`codec/json_schema_idna_tables.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_idna_tables.mbt) (`scripts/gen_idna_unicode.py`) are distributed under the [Unicode License v3 (`Unicode-3.0`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Unicode-3.0.txt) (canonical upstream: [`unicode.org/license.txt`](https://www.unicode.org/license.txt)).
- **WHATWG HTML Living Standard (`BSD-3-Clause`)**: The named character entity table in [`builtins/html_entities.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/html_entities.mbt) (`scripts/gen_html_entities.py`, matching CUE `v0.12.1` / Go `html/entity.go`) and the Windows-1252 C1 replacement table (`html_win1252_table`, `#numeric-character-reference-end-state`) in [`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/html.mbt) are distributed under the [WHATWG BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/WHATWG-BSD-3-Clause.txt).
- **JSON Schema Official Meta-Schemas (`BSD-3-Clause`)**: The 10 verbatim pinned Draft-07 (`567f768506aaa33a38e552c85bf0586029ef1b32`) and Draft 2020-12 (`601a66c8b0f25246bf0e1fb488c5b5f030a79b72`) official meta-schema documents in [`codec/json_schema_metaschema.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_metaschema.mbt) (upstream `json-schema-org/json-schema-spec`, dual-licensed `BSD-3-Clause OR AFL-3.0`) are redistributed under the [JSON Schema BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/JSON-Schema-BSD-3-Clause.txt).
- **JSON Schema Test Suite Vectors & Fixtures (`MIT`)**: Pinned commit `55719286` vectors and adapted test fixtures in [`codec/json_schema_wbtest.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_wbtest.mbt) (168 verbatim format vectors + adapted `metaschema-*.json` / `ref.json` URN), [`codec/json_schema_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/codec/json_schema_test.mbt), [`cli/cli_test.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/cli/cli_test.mbt), and [`scripts/test_cli_native.py`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/scripts/test_cli_native.py) (Git source only) are distributed under the [JSON Schema Test Suite MIT License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/JSON-Schema-Test-Suite-MIT.txt) (test sources only; not compiled into release binaries).
- **Go Stdlib / Google UUID / Sun fdlibm (1993 & 2004) / Cephes Derived Helpers**: `html_unescape_entity` in [`builtins/html.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/html.mbt) (`src/html/escape.go`), `net_split_host_port`/`net_should_escape_url`/`net_url_unescape_bytes`/`net_check_url_escapes`/`net_validate_url`/`tm_fmt_frac`/`tm_format_duration` in [`builtins/net_time_regexp.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/net_time_regexp.mbt) (`src/net/ipsock.go`, `src/net/url/url.go`, `src/time/time.go`), `uuid_parse_bytes` in [`builtins/uuid.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/uuid.mbt) (`google/uuid` v1.6.0), and `mth_ln`/`mth_exp`/`Jacobi`/`Frexp`/`Ilogb`/`Mod`/`Remainder`/`Erf`/`Erfc`/`Gamma` helpers in [`builtins/math_struct.mbt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/builtins/math_struct.mbt) preserve the [Go BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Go-BSD-3-Clause.txt), [Google UUID BSD 3-Clause License](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Google-UUID-BSD-3-Clause.txt), [Sun fdlibm 1993 Notice](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/fdlibm-Sun.txt), [Sun fdlibm 2004 Notice](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/fdlibm-Sun-2004.txt), and [Cephes Notice](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/Cephes-Moshier.txt).
- **Compiled `moonbitlang/core`, MoonBit Native Runtime & Platform Runtime Libraries**: Release binaries and Web IDE bundles are built with pinned MoonBit toolchain `1.0.0-rc1+3c0520448` (`scripts/install_moonbit_pinned.py`, SHA-256 verified) and local CLI build manifests, a separate release `build-info.json`, and a Web IDE `build-manifest.json`. Native CLI binaries compile `moonbitlang/core` (Apache-2.0 + [`LICENSES/MoonBit-Core-NOTICE.txt`](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/MoonBit-Core-NOTICE.txt), including Go-derived `bigint/arith_wide.mbt` and `bigint/bigint_wide.mbt` for native and wasm and Ryu `double_ryu_nonjs.mbt`; JS Web IDE bundles use JS `bigint_js.mbt` and exclude Ryu) and carry MoonBit runtime notices for [simdutf (`MIT`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/simdutf-MIT.txt), [GCC libbacktrace (`BSD-3-Clause`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/libbacktrace-BSD-3-Clause.txt), and [Microsoft mimalloc v2.1.7 (`MIT`)](https://github.com/BigSaltyMan/cuesmith/blob/v0.3.3/LICENSES/mimalloc-MIT.txt), plus platform C/OS runtime disclosures in `NOTICE` Section 9d (Windows MSVC `/MT` static `libcmt.lib` under Microsoft Visual Studio / Visual C++ Redistributable terms; Linux/macOS host OS shared libs & `libgcc`/`compiler-rt`; checks for TinyCC dynamic dependencies). All source archives, CLI archives, and Web IDE bundles ship and SHA-256-verify `LICENSE`, `NOTICE`, and all 13 `LICENSES/*.txt` files.
