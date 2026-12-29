# CueSmith CLI Reference

`cuesmith` is the standalone native command-line interface for CueSmith. Its command dispatcher (`cli/`) is pure, target-agnostic MoonBit (tested across `wasm-gc`, `js`, and `native`), paired with a minimal C11 OS I/O shim (`cmd/cuesmith/io_native.c`) for native binaries with zero external runtime dependencies.

## Building the Native Binary

Use the cross-platform build helper (Python 3 standard library only):

```sh
# Linux / macOS
python3 scripts/build_cli.py

# Windows
python scripts/build_cli.py
```

By default, `scripts/build_cli.py` removes any stale binary, builds `cmd/cuesmith` in `--release` mode for the `native` target, verifies the output timestamp, and prints the resolved executable path:

| Platform | Default Release Output Path |
| --- | --- |
| Linux / macOS | `_build/native/release/build/cmd/cuesmith/cuesmith` |
| Windows | `_build/native/release/build/cmd/cuesmith/cuesmith.exe` |

Useful helper flags:

- `--debug`: build under `_build/native/debug/build/cmd/cuesmith/` instead of `release`.
- `--out PATH`: copy the built executable to file path `PATH` (preserving executable bits on POSIX; rejects directories, trailing path separators, and `.`/`..` path targets).
- `--json`: emit build metadata (`{"binary": "...", "mode": "...", "platform": "..."}`) on stdout.

Stdio streams are initialized in binary mode on Windows (`_O_BINARY`), ensuring consistent LF (`\n`) line endings across Linux, macOS, and Windows.

---

## Subcommands & Flags

General synopsis:

```text
cuesmith <command> [flags] [inputs...]
```

Flag-bearing subcommands accept `-h` / `--help`, `--flag=value` syntax, and (where file/package inputs are accepted) `--` to terminate flag parsing (`help [COMMAND]` prints general or subcommand help; `version` and `help` reject unexpected flags or `--` tokens with exit code `2`).

### Directory & Module Package Targets (`cue.mod`)

`eval`, `vet`, `export`, `def`, `export-schema`, `trim`, `diff-schema`, and `graph` accept CUE directory/package targets in addition to individual files and stdin (`graph` operates exclusively on a single directory/package target):

- `cuesmith export ./app` — discovers `cue.mod/module.cue` upward, unifies all matching-package `.cue` files in `./app` (plus matching-package ancestor files within the module, honoring `@if(...)`/`@ignore()` build attributes and module-sandboxed `@extern(embed)` + `@embed(...)` files), and resolves cross-package local and vendored (`cue.mod/pkg/...`) imports. Unqualified directories containing multiple packages fail closed (`AmbiguousPackage`), matching `cue v0.12.1`.
- `cuesmith eval ./multi:alpha`, `cuesmith export ./multi:beta` — selects a specific package when a directory contains multiple CUE packages.
- `cuesmith export app/main.cue` — explicit `.cue` file arguments also resolve `cue.mod/module.cue` upward when they contain non-stdlib imports.
- `cuesmith vet ./schema data.json` / `cuesmith vet -d "#Service" ./schema data.json` — validates JSON/YAML data inputs against a module package schema.
- `cuesmith def ./schema` / `cuesmith export-schema -d "#Service" ./schema` — emits normalized definitions or JSON Schema Draft 2020-12 from a module package.
- `cuesmith trim --check ./app` / `cuesmith trim --write ./app` — removes redundant concrete fields in `./app` while keeping ancestor-inherited files and imported dependencies read-only.
- `cuesmith diff-schema --fail-on-breaking ./v1 ./v2` — evaluates two `cue.mod` package directories and reports backward-compatibility changes.
- `cuesmith graph --format mermaid ./app` — resolves a `cue.mod` package's import DAG and renders Mermaid, Graphviz DOT, or JSON dependency graphs.

### `cuesmith eval`

Evaluate CUE files, a module package directory (e.g. `./app`, `./multi:alpha`), or stdin in a unified package scope.

```text
cuesmith eval [-c|--concrete] [-e|--expression EXPR] [-t|--inject K=V|K ...] [--out cue|json|yaml] [--indent N] [INPUTS...]
```

- `-c`, `--concrete`: require the evaluated result to be fully concrete (fails with exit code `1` on incomplete values).
- `-e`, `--expression EXPR`: evaluate a specific CUE expression against the loaded package/files (e.g. `-e "a + b"`, `-e "#Server"`).
- `-t`, `--inject K=V|K`: deterministically inject values for fields annotated with `@tag(K[,type=string|int|number|bool][,short=...])` (repeatable).
- `--out cue|json|yaml`: output format (default: `cue`). Choosing `json` or `yaml` implicitly requires concreteness.
- `--indent N`: non-negative integer indentation width; applies only to `--out json` (default: `2`; `0` produces compact single-line JSON; rejected with exit code `2` for `--out cue` or `--out yaml`).
- `INPUTS...`: CUE files or a directory/package target (`./app`, `./multi:alpha`); defaults to `-` (stdin) when omitted.

### `cuesmith vet`

Validate CUE, JSON, or YAML data inputs against CUE schemas, module package targets, or JSON Schema / OpenAPI documents directly, and check concreteness.

```text
cuesmith vet [-d|--schema EXPR] [--schema-format auto|cue|json-schema|openapi] [--schema-resource URI=PATH ...] [--schema-resource-map FILE.json ...] [--content-assertion] [--format-assertion] [-t|--inject K=V|K ...] [--json] [INPUTS...]
```

- `-d`, `--schema EXPR`: validate data inputs against a specific schema/definition expression (e.g. `-d "#Server"`, `-d "#Order"` for OpenAPI `components.schemas`).
- `--schema-format auto|cue|json-schema|openapi`: control how the first schema input is interpreted (`auto` detects JSON Schema `$schema`—including custom Draft 2020-12 meta-schema URIs—and schema keywords, or OpenAPI 3.0/3.1 `components.schemas` JSON/YAML, compiling them directly before validating subsequent data inputs; passing `--schema-resource`/`--schema-resource-map`, `--content-assertion`, or `--format-assertion` defaults `auto` to `json-schema` unless the schema is OpenAPI).
- `--schema-resource URI=PATH`: bind an explicit external schema or Draft 2020-12 meta-schema document URI (no non-empty `#fragment`) to a local file path for offline cross-document `$ref`/`$dynamicRef` and custom `$schema` resolution (repeatable; split on the first `=`).
- `--schema-resource-map FILE.json`: load an explicit caller-provided JSON object mapping external schema or custom `$schema` meta-schema URIs (`{ "<uri>": "<file_path>" }`) to local files (relative paths resolve against the manifest directory; repeatable). CueSmith performs zero network access and zero ambient `file:///` reads: Draft 2020-12 custom `$schema` meta-schemas and `$vocabulary` keyword enabling/disabling work only when every custom meta-schema is explicitly mapped via `--schema-resource` / `--schema-resource-map` (or uses built-in official Draft-07 / Draft 2020-12 meta-schema URIs). Unmapped custom `$schema` URIs, unmapped `file:///` URIs, missing/`false` `vocab/core`, and unrecognized `true` vocabularies fail closed with exit code `1` (`InvalidArg`). Per JSON Schema Draft 2020-12 Core §8.1.2, every recognized standard vocabulary present in `$vocabulary` (whether `true` or `false`, including `vocab/format-assertion` in direct `vet`) is enabled, while omitted standard vocabularies are disabled. Rejects combining resource maps with CUE/OpenAPI schemas (exit `2`), duplicate URI keys (exit `2`), or missing mapped files (exit `2`).
- `--content-assertion`: opt into runtime assertion of JSON Schema `contentEncoding` (`base64`, `base64url`, `7bit` case-insensitive), `contentMediaType` (`application/json` or `<type>/<subtype>+json` with optional `; charset=utf-8`), and Draft 2020-12 `contentSchema` (validated against the decoded JSON payload when `contentMediaType` is present; non-strings are ignored per spec, and unsupported encodings/media types fail closed with `InvalidArg`; skipped when the Draft 2020-12 `content` vocabulary is omitted from custom `$vocabulary`). By default (without `--content-assertion`), Draft 2020-12 treats `content*` keywords as annotations only (validating schema syntax and `contentSchema` upfront without rejecting instance strings), while Draft-07 rejects `contentEncoding`/`contentMediaType` unless `--content-assertion` is passed (`contentSchema` is Draft 2020-12 only). Composable with `--format-assertion`. Rejected with exit code `2` when combined with CUE files/packages, `--schema-format cue|openapi`, OpenAPI schemas, missing data files, or an inline `=...` value.
- `--format-assertion`: opt into runtime assertion of JSON Schema `format` keywords (composable with `--content-assertion`). By default (without `--format-assertion`), `format` is treated as an annotation only in Draft-07 and Draft 2020-12, unless a custom Draft 2020-12 meta-schema declares `https://json-schema.org/draft/2020-12/vocab/format-assertion` (`true` or `false` presence semantics per Core §8.1.2), which enables format assertion automatically in direct `vet`. Under format assertion, CueSmith provides 100% coverage across all 20 standard JSON Schema formats in pure MoonBit backed by offline SHA-256-verified Unicode 16.0.0 tables (`date`, `time`, `date-time`, `duration` [Draft 2020-12 only], `uuid` [Draft 2020-12 only], `ipv4`, `ipv6`, `hostname` [RFC 1123/5890], `idn-hostname` [UTS #46 + NFC + IDNA 2008 + Bidi], `email`, `idn-email` [RFC 6531], `uri`, `uri-reference`, `iri`, `iri-reference`, `uri-template`, `json-pointer`, `relative-json-pointer`, and `regex` [ECMA-262]), plus unknown-format pass-through (including `duration` and `uuid` in Draft-07). Rejected with exit code `2` when combined with CUE files/packages, `--schema-format cue|openapi`, OpenAPI schemas, missing data files, or an inline `=...` value.
- `-t`, `--inject K=V|K`: deterministically inject `@tag(...)` field values (repeatable).
- `--json`: emit structured validation results as JSON on stdout (see [Structured `--json` Error Schema](#structured---json-error-schema)).
- `INPUTS...`: at least one file, directory/package target, or `-` is required (missing inputs exit `2`). On success without `--json`, stdout and stderr are silent and exit code is `0`.

### `cuesmith export`

Unify CUE packages/files, JSON, and YAML inputs and export concrete data.

```text
cuesmith export [-e|--expression EXPR] [-t|--inject K=V|K ...] [--out json|yaml|cue] [--indent N] [INPUTS...]
```

- `-e`, `--expression EXPR`: extract and export a specific CUE expression.
- `-t`, `--inject K=V|K`: deterministically inject `@tag(...)` field values (repeatable).
- `--out json|yaml|cue`: output format (default: `json`). Always enforces concreteness.
- `--indent N`: non-negative integer indentation width; applies only to `--out json` (default: `2`; `0` emits compact single-line JSON; rejected with exit code `2` for `--out cue` or `--out yaml`).
- `INPUTS...`: CUE directory/package target or CUE/JSON/YAML files; defaults to `-` (stdin) when omitted.

### `cuesmith def`

Evaluate CUE files or a module package directory and print normalized definitions and constraints with deterministic self-contained stdlib `import` headers so emitted definitions can be re-evaluated standalone.

```text
cuesmith def [-e|--expression EXPR] [-t|--inject K=V|K ...] [INPUTS...]
```

- `-e`, `--expression EXPR`: extract a specific definition or expression.
- `-t`, `--inject K=V|K`: deterministically inject `@tag(...)` field values (repeatable).
- `INPUTS...`: CUE files or a directory/package target (`./schema`); defaults to `-` (stdin) when omitted.

### `cuesmith fmt`

Format CUE source files (or stdin) into canonical, comment-preserving CUE syntax.

```text
cuesmith fmt [--check] [-w|--write] [FILES...]
```

- `--check`: do not modify files; print each unformatted input path to stdout (one per line) and exit `1` if any input needs formatting (`0` if all are already canonical). Note: canonical output always uses LF (`\n`); on Windows checkouts with `core.autocrlf=true`, CRLF `.cue` files are therefore reported as needing formatting (`exit 1`) until normalized to LF or checked out with LF endings.
- `-w`, `--write`: write formatted changes in-place (default behavior for file arguments; accepted for flag compatibility).
- `FILES...`: CUE inputs only (`cue:<path>` and `cue:-` prefixes are accepted; `json:` and `yaml:` prefixes are rejected with exit code `2`). Defaults to `-` (stdin), which writes formatted CUE to stdout. File arguments are formatted in-place atomically; already-canonical files are skipped without rewriting or changing mtime.

### `cuesmith trim`

Remove redundant concrete fields implied by schemas, defaults, patterns, or comprehensions while preserving comments and verifying semantic equivalence before and after re-parsing.

```text
cuesmith trim [--diff] [--check] [-w|--write] [INPUTS...]
```

- Default mode (no `--diff`, `--check`, or `-w`/`--write`): writes trimmed CUE to **stdout** without modifying files on disk.
- `--diff`: prints deterministic unified diffs (`--- a/...`, `+++ b/...`) to stdout without modifying files on disk.
- `--check`: does not modify files; prints each trimmable file path to stdout (one per line) and exits `1` if any file has redundant fields (`0` with empty stdout if already minimal).
- `-w`, `--write`: atomically updates modified CUE files in-place (skipping unchanged files); incompatible with stdin (`-`, `cue:-`), `--check`, and `--diff` (rejected with exit code `2`).
- `INPUTS...`: CUE files (`<path>.cue`, `cue:<path>`), stdin (`-`, `cue:-`; defaults to `-` when omitted), or a `cue.mod` package target (`./app`, `./multi:alpha`). For package targets, only files in the target directory are writable while ancestor files and imported dependencies remain read-only. Broken/conflicting files fail with exit code `1` and leave disk untouched.

### `cuesmith import-schema`

Import a JSON Schema (Draft-07 or Draft 2020-12, including Draft 2020-12 custom `$schema` meta-schemas with `$vocabulary` keyword enabling/disabling when mapped explicitly offline, lossless base-10 `Decimal` numeric bounds/`multipleOf`, Draft 2020-12 `dependentRequired`/`dependentSchemas`, Draft-07 `dependencies`, `if`/`then`/`else` conditionals, built-in offline official Draft-07/2020-12 meta-schemas, and explicit offline cross-document `$ref`/`$dynamicRef`) into a canonical, self-contained CUE definition. Omitted standard vocabularies in a custom `$vocabulary` are skipped during CUE import without lowering their keywords (while present `true`/`false` `unevaluated*`, `content*`, or `format-assertion` keywords remain rejected as non-lossless per Core §8.1.2). CueSmith performs zero network access and zero ambient `file:///` reads: unmapped custom `$schema` or `file:///` URIs, missing/`false` `vocab/core`, unrecognized `true` vocabularies, `vocab/format-assertion` (`true` or `false` on schemas using `format`; use `cuesmith vet --schema-format json-schema` directly instead), unknown dialects, enabled `unevaluatedProperties`/`unevaluatedItems` or `contentEncoding`/`contentMediaType`/`contentSchema` (use `cuesmith vet --schema-format json-schema` optionally with `--content-assertion`/`--format-assertion` for direct validation), unmapped external/dangling `$ref`s, unguarded `$ref` cycles, and malformed JSON all fail closed with exit code `1` (`InvalidArg`). See [`docs/language-support.md`](./language-support.md) for the exact compatibility matrix.

```text
cuesmith import-schema [-d|--def NAME] [-o|--out FILE] [--schema-resource URI=PATH ...] [--schema-resource-map FILE.json ...] <SCHEMA.json | ->
```

- `-d`, `--def NAME`: target CUE definition name (default: `#Schema`; must be a valid `#Ident` or `_#Ident`).
- `-o`, `--out FILE`: write the generated CUE schema atomically to `FILE` only after translation succeeds (leaving any existing file at `FILE` completely untouched on error). When omitted, writes to stdout.
- `--schema-resource URI=PATH`: bind an explicit external schema or custom `$schema` meta-schema URI to a local file path for offline cross-document `$ref`/`$dynamicRef` and custom dialect resolution (repeatable).
- `--schema-resource-map FILE.json`: load an explicit `{ "<uri>": "<file_path>" }` JSON manifest for offline cross-document `$ref`/`$dynamicRef` and custom `$schema` meta-schema resolution (repeatable; relative paths resolve relative to `FILE.json`).
- `<SCHEMA.json | ->`: accepts exactly one JSON Schema input (`<path>`, `json:<path>`, `-`, or `json:-`). Passing 0 inputs, >1 inputs, duplicate stdin, or `cue:`/`yaml:` inputs exits `2`.

Examples:

```sh
# Import a JSON Schema into a #Service definition and validate payloads
cuesmith import-schema examples/json-schema-import/service.schema.json -d "#Service" -o service.cue
cuesmith vet -d "#Service" service.cue examples/json-schema-import/valid.json

# Validate or import a multi-file JSON Schema using an explicit offline resource map
cuesmith vet --schema-format json-schema --schema-resource-map remotes.json root.schema.json data.json
cuesmith import-schema --schema-resource http://example.com/common.json=./common.json root.schema.json -o out.cue

# Read JSON Schema from stdin and print generated CUE to stdout
cat schema.json | cuesmith import-schema -
```

**Uniqueness conversion:** JSON Schema `uniqueItems` treats `1` and `1.0` as equal, while CUE `list.UniqueItems` preserves their numeric kinds and can distinguish separate composite schema providers. When the whole element and constraint context cannot be proven equivalent, `import-schema` / `export-schema` return `InvalidArg` at the relevant `uniqueItems` path, with exit status `1`; they do not emit a weaker schema. Composed or reused schema providers can affect uniqueness even for strings and finite enumerations; a max-one restriction also does not make a reachable CUE integer/decimal kind restriction losslessly portable. When a static conversion carries uniqueness, a reachable nonportable count matcher (such as a positive `contains` count on an open homogeneous CUE list), an ambiguous enclosing compound disjunction, or a sibling CUE numeric-kind restriction also requires a whole-schema proof; these combinations are declined if no proof is available. Explicit finite scalar JSON Schema domains can use `list.MatchN` for each mathematical value class on import; reverse conversion of that generated validator is not generally supported. Use `cuesmith vet --schema-format json-schema original.schema.json data.json` or `cuesmith vet -d '#Schema' original.cue data.json` to validate directly in the original language. Native JSON Schema validation and offline resources remain unchanged. A nondefault `-d` or tag-injection option may select static schema compilation instead of native validation, and `diff-schema` can also require static compilation; these paths report the same conversion error.

### `cuesmith export-schema`

Evaluate CUE files, a module package directory (e.g. `./schema`), or stdin in a unified package scope and export a deterministic **JSON Schema Draft 2020-12** document. Each CUE input file is parsed individually so per-file `import` aliases and `let` bindings remain strictly scoped to their own file. Fails closed with exit code `1` on CUE constructs without a sound JSON Schema equivalent (such as `bytes`, `net.IPv4`, or non-JSON-Schema string bounds).

```text
cuesmith export-schema [-d|--def NAME] [--indent N] [-o|--out FILE] <INPUTS...>
```

- `-d`, `--def NAME`: optional CUE definition name (e.g. `-d "#Server"`) to export from the unified package. When omitted, exports the package root value.
- `--indent N`: non-negative integer JSON indentation width (default: `2`; `0` emits compact single-line JSON; negative or non-integer values exit `2`).
- `-o`, `--out FILE`: write the generated JSON Schema atomically to `FILE` only after conversion succeeds (leaving any existing file at `FILE` completely untouched on error). When omitted, writes to stdout.
- `<INPUTS...>`: requires `1..MAX_CLI_FILES` CUE inputs (`<path>.cue`, `cue:<path>`, `-`, `cue:-`, or a directory/package target such as `./schema` or `./multi:alpha`; `json:` and `yaml:` inputs exit `2`).

Examples:

```sh
# Export a #Server definition across multiple CUE files to a formatted JSON Schema file
cuesmith export-schema -d "#Server" --indent 2 -o server.schema.json base.cue limits.cue

# Export #Service from a multi-package module directory
cuesmith export-schema -d "#Service" ./schema

# Export compact single-line JSON Schema from stdin
cuesmith export-schema --indent 0 - < schema.cue
```

### `cuesmith diff-schema`

Compare two schemas (**CUE**, **JSON Schema Draft-07 / 2020-12**, **OpenAPI 3.0 / 3.1 JSON & YAML**, or two `cue.mod` package directories) for backward compatibility using CueSmith's lattice subsumption engine (`@eval.subsumes`) and emit human-readable text, structured JSON, GitHub-Flavored **Markdown** PR summaries (`@compat.format_markdown`), or **SARIF 2.1.0** for CI code-scanning gates.

```text
cuesmith diff-schema [-d|--def NAME] [--format text|json|markdown|sarif] [--old-format auto|cue|json-schema|openapi] [--new-format auto|cue|json-schema|openapi] [--fail-on-breaking] [--indent N] [-o|--out FILE] <OLD> <NEW>
```

- `-d`, `--def NAME`: target CUE definition (e.g. `-d "#Service"`) or OpenAPI schema name (leading `#` is stripped when matching `components.schemas`). Required when comparing a multi-schema OpenAPI document against a single CUE or JSON Schema target.
- `--format text|json|markdown|sarif`: report output format (default: `text`). `--format markdown` renders a GitHub-Flavored Markdown report (`## CueSmith Schema Compatibility Report`) suitable for `$GITHUB_STEP_SUMMARY` or PR comments.
- `--old-format auto|cue|json-schema|openapi`: override input format detection for `<OLD>` (default: `auto`). Directory package targets reject explicit non-`auto`/non-`cue` overrides with exit code `2`.
- `--new-format auto|cue|json-schema|openapi`: override input format detection for `<NEW>` (default: `auto`).
- `--fail-on-breaking`: exit with code `1` whenever any breaking change is detected (`!report.compatible`). Report output (stdout or `-o`) is written **before** returning exit code `1` so CI pipelines retain the full JSON/Markdown/SARIF report alongside the non-zero gate status.
- `--indent N`: non-negative integer JSON indentation width (default: `2`); valid only with `--format json` or `--format sarif` (rejected with `--format text` or `--format markdown` -> exit `2`).
- `-o`, `--out FILE`: atomically write the report to `FILE` after analysis succeeds (leaving any existing file untouched on failure).
- `<OLD> <NEW>`: requires **exactly two** positional targets (`.cue`, `.json`, `.yaml`/`.yml`, `cue:`/`json:`/`yaml:` prefixes, at most one `-` stdin, or two `cue.mod` package targets such as `./v1 ./v2`). Fewer or more than 2 positional args, duplicate stdin, invalid formats, or missing/symlink targets exit `2`.

Examples:

```sh
# Human-readable OpenAPI 3.0.3 compatibility report
cuesmith diff-schema examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml

# Structured JSON report
cuesmith diff-schema --format json examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml

# GitHub-Flavored Markdown PR summary (for $GITHUB_STEP_SUMMARY or PR comments)
cuesmith diff-schema --format markdown \
  examples/schema-compat-gate/openapi-v1.yaml examples/schema-compat-gate/openapi-v2.yaml

# SARIF 2.1.0 CI gate writing report.sarif atomically and exiting 1 on breaking changes
cuesmith diff-schema --format sarif --fail-on-breaking -o report.sarif \
  examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue

# Cross-format CUE vs JSON Schema and cue.mod directory package diffs
cuesmith diff-schema --fail-on-breaking testdata/compat/cue_v1.cue testdata/compat/jsonschema_v2_compat.json
cuesmith diff-schema --fail-on-breaking ./v1 ./v2
```

### `cuesmith graph`

Resolve a `cue.mod` package directory target (`<DIR[:PKG]>`) via `@modsys.resolve_package` + `@modsys.build_dep_graph` and render its deterministic package dependency graph as **Mermaid**, **Graphviz DOT**, or **RFC 8259 JSON**.

```text
cuesmith graph [--format mermaid|dot|json] [--include-stdlib] [--indent N] [-o|--out FILE] <DIR[:PKG]>
```

- `--format mermaid|dot|json`: graph output format (default: `mermaid`). Uses `@modsys.format_graph_mermaid`, `@modsys.format_graph_dot`, or `@modsys.format_graph_json`. Unknown formats exit `2`.
- `--include-stdlib`: include CUE standard library imports (e.g. `"strings"`, `"net"`) as styled stdlib nodes and dashed edges (default: omitted). Rejects inline `=...` values with exit `2`.
- `--indent N`: non-negative integer JSON indentation width (default: `2`, clamped to `0..16`); valid **only** with `--format json` (rejected with `--format mermaid` or `--format dot` -> exit `2`).
- `-o`, `--out FILE`: atomically write the rendered graph to `FILE` after resolution succeeds (leaving any existing file untouched on failure; rejects empty or NUL-containing paths with exit `2`).
- `--`: terminates flag parsing before `<DIR[:PKG]>`.
- `<DIR[:PKG]>`: requires **exactly one** directory/package target (e.g. `./app`, `./multi:alpha`). Missing `0` args, `>1` positional args, embedded NUL bytes, symlinks/reparse points, or missing/non-directory paths exit `2`.

Examples:

```sh
# Render Mermaid flowchart (user/vendored packages only)
cuesmith graph --format mermaid examples/multi-pkg-mod/app

# Include CUE standard library nodes/edges
cuesmith graph --format mermaid --include-stdlib examples/multi-pkg-mod/app

# Render Graphviz DOT digraph to a file
cuesmith graph --format dot -o deps.dot examples/multi-pkg-mod/app

# Render compact RFC 8259 JSON dependency graph for a specific :pkg qualifier
cuesmith graph --format json --indent 0 ./multi:alpha
```

### `cuesmith lsp`

Start the built-in **LSP 3.17** language server over `stdio` using binary JSON-RPC 2.0 `Content-Length` framing (`BigSaltyMan/cuesmith/lsp` + unbuffered `cuesmith_read_stdin_chunk` I/O).

```text
cuesmith lsp
```

- Accepts `-h` / `--help` (exit `0`). Any unknown flag or unexpected positional argument is rejected on stderr with exit code `2`.
- **Supported LSP 3.17 Capabilities (11)**:
  1. `textDocument/publishDiagnostics`: live syntax, `cue.mod` resolution, and lattice evaluation diagnostics on `didOpen`, incremental/full `didChange` (UTF-16 offsets), and `didSave` (for open documents; `didSave` on non-open URIs is ignored without inserting into the open-document set); clears diagnostics on `didClose` and re-publishes diagnostics for open sibling files in the same package.
  2. `textDocument/hover`: Markdown hover cards displaying declaration kind (`!` / `?`), evaluated lattice value, resolved default value for disjunctions, and leading `//` doc comments.
  3. `textDocument/definition` & `textDocument/references`: `definition` jumps to declarations within a file, across files in the same package, and across `cue.mod` package imports; `references` searches references honoring `context.includeDeclaration`, confined to `workspace_roots`/module boundaries under a shared `16 MiB` full-request budget returning JSON-RPC `-32803` on exhaustion.
  4. `textDocument/documentSymbol`: hierarchical `DocumentSymbol` outlines for `#Def`, `_hidden`, `let`, and concrete fields.
  5. `workspace/symbol`: case-insensitive workspace-wide `#Def`, `_hidden`, and top-level symbol search across open documents and `cue.mod` packages (`SymbolInformation[]`).
  6. `textDocument/completion`: context-aware completions for all 22 pure CUE `v0.12.1` stdlib packages (337 symbols, including `strings.`, `list.`, `math.`, `math/bits.`, `struct.`, `encoding/json.`, `encoding/yaml.`, `encoding/base64.`, `encoding/hex.`, `encoding/csv.`, `net.`, `time.`, `regexp.`, `strconv.`, `path.`, `crypto/md5.`, `crypto/sha1.`, `crypto/sha256.`, `crypto/sha512.`, `crypto/hmac.`, `uuid.`, `html.`), imported user packages, unfilled schema fields (`!` / `?`), local declarations, and built-in types.
  7. `textDocument/formatting`: canonical, comment-preserving, output-bounded CUE formatting (`@syntax.format_file_with_comments_bounded`) returning a full-document edit when changes are needed (`[]` when already canonical or unparseable; JSON-RPC `-32803` when formatted output would exceed `max_output_bytes`).
  8. `textDocument/codeAction`: proof-verified `"Trim redundant fields"` quick-fix (`@trim`) and bounded `"Format CUE document"` when unformatted (omitted if formatted output would exceed `max_output_bytes`).
  9. `textDocument/inlayHint`: range-filtered compact inline hints showing resolved defaults (`= ...`) or evaluated/constrained values (`: ...`) for computed/referenced/constrained fields.
  10. `textDocument/prepareRename` & `textDocument/rename`: two-phase safe rename guard and atomic cross-file `WorkspaceEdit` (`changes` or versioned `documentChanges`) across same-package and `cue.mod` cross-package references.
  11. `textDocument/semanticTokens/full` & `textDocument/semanticTokens/range`: relative delta-encoded semantic token arrays using the fixed 12-type / 4-modifier legend (`namespace`, `type`, `struct`, `property`, `variable`, `function`, `keyword`, `string`, `number`, `operator`, `comment`, `decorator`) with UTF-16 surrogate-pair accuracy and `MAX_SEMANTIC_TOKENS = 50000` budget.
- **Multi-file `cue.mod` overlays**: Unsaved open editor buffers are overlaid on top of on-disk workspace files (while preserving symlink rejection checks), updating cross-file diagnostics, navigation, and completions immediately without saving to disk.
- **Exit code contract**: Exits `0` only when `shutdown` was received before `exit`; exits `1` on `exit` without `shutdown`, malformed/oversized `Content-Length` framing errors, or fail-closed open-document/sync session termination.
- **Editor setup & protocol reference**: See [`examples/editor-lsp/README.md`](../examples/editor-lsp/README.md) (with ready-to-use [`vscode/settings.json`](../examples/editor-lsp/vscode/settings.json) and [`neovim/cuesmith_lsp.lua`](../examples/editor-lsp/neovim/cuesmith_lsp.lua)) and [`testdata/lsp/basic_session.json`](../testdata/lsp/basic_session.json).

### `cuesmith version` and `cuesmith help`

- `cuesmith version` (aliases: `--version`, `-V`): prints `cuesmith <version>` (matching `moon.mod`, e.g. `cuesmith 0.3.5`) to stdout and exits `0`. Extra arguments are validated and rejected with exit code `2`.
- `cuesmith help [COMMAND]` (aliases: `--help`, `-h`): prints global usage or subcommand usage to stdout and exits `0`. Accepts at most one valid subcommand name; unknown subcommands or extra arguments exit `2`.

---

## Exit Code Contract

| Exit Code | Meaning |
| --- | --- |
| `0` | Success (`vet` passed, `eval`/`export`/`def`/`import-schema`/`export-schema`/`graph` produced output, `diff-schema` completed without `--fail-on-breaking` or with zero breaking changes, `fmt`/`trim` succeeded or `--check` found no drift, `lsp` completed `shutdown` + `exit`, `version`/`help`). |
| `1` | Language, data, module-eval, schema-translation, schema-compatibility, trim-proof, LSP lifecycle/framing/session-termination, or limit error: CUE/JSON/YAML syntax error, `InvalidUtf8` input bytes (across direct file reads, `--schema-resource*`, and `modsys` package/embed traversal), evaluation/unification/bounds/regex/closedness conflict, incomplete concrete check, cross-package `ImportCycle` / hidden-field / manifest / missing-import / ambiguous-package / in-source `@embed` or `import` path-escape diagnostic (including in `graph`), fail-closed `vet`/`import-schema`/`export-schema`/`diff-schema` schema error (unsupported keyword/construct, unknown or unmapped custom/$`file:///` `$schema` dialect, invalid/unsupported `$vocabulary` such as missing/`false` `vocab/core` or unrecognized `true` vocabulary, `import-schema` on `vocab/format-assertion`, missing `-d` definition, invalid definition name, external `$ref` or unguarded `$ref` cycle), `diff-schema --fail-on-breaking` when any breaking change is detected, `trim` initial-eval/equivalence-proof failure, `lsp` `exit` without prior `shutdown`, invalid/oversized `Content-Length` frame, or fail-closed session termination, `ResourceLimit` (source bytes, AST nodes, eval steps, depth, disjunction branches, output bytes, `> MAX_CLI_FILES`, `DEFAULT_MAX_TRIM_PROBES`, or `ModLimits`), or `fmt --check` / `trim --check` detecting drift. |
| `2` | CLI usage or host I/O / filesystem boundary error: missing subcommand, unknown command/flag, unexpected positional argument on `lsp`, conflicting flags (e.g. `trim --check --write`), `trim --write -`, `diff-schema` with `!= 2` positional arguments or `--indent` combined with `--format text`/`--format markdown`, `graph` with `!= 1` positional argument, `--include-stdlib=...`, or `--indent` combined with `--format mermaid`/`--format dot`, invalid `--format`/`--old-format`/`--new-format`, missing or invalid flag value, invalid `:pkg` qualifier (`app:`), unsupported file extension, non-CUE input to `eval`/`def`/`fmt`/`trim`/`export-schema`, non-JSON input or wrong input count to `import-schema`, missing inputs to `vet`/`export-schema`, `--content-assertion` or `--format-assertion` combined with CUE/OpenAPI/missing data files or inline values, duplicate stdin (`-`), embedded NUL byte in path, missing file or target directory (`NotFound`), host/CLI path escape (`PathEscape` on CLI target paths, `cwd`, or `ModuleFs` escapes across all subcommands including `trim`, `diff-schema`, `graph`, `export`, `vet`), directory passed to `fmt` or file-only position, file passed where `graph` expects a directory, symlink / Windows reparse point / special-file rejection (`SymlinkRejected`, both on explicit targets and during `modsys` traversal), or OS read/write/atomic-rename `IoFailure`. |

---

## Structured `--json` Error Schema

`cuesmith vet --json` always writes a single JSON document followed by `\n` to **stdout** for validation results (exit codes `0` and `1`) as well as file read / host I/O errors (while exiting `2`); CLI flag/usage parsing errors with exit code `2` remain plain-text diagnostics on stderr.

Success (`exit 0`):

```json
{"ok":true,"errors":[]}
```

Validation failure (`exit 1`):

```json
{
  "ok": false,
  "errors": [
    {
      "file": "bad.json",
      "path": ["a.b"],
      "kind": "TypeConflict",
      "message": "conflicting values int and \"not-an-int\"",
      "line": 1,
      "column": 1
    }
  ]
}
```

Field contract:

- `file`: display path of the offending input (`<stdin>`, `json:-`, `-d`, file path, or `""` for multi-file scope errors).
- `path`: **raw JSON array of field-name strings** (e.g. `["a.b"]` vs `["a", "b"]`). Because CUE field labels can contain dots, spaces, or quotes, storing `path` as an unjoined string array avoids ambiguous dot-splitting and lets downstream tooling match keys losslessly.
- `kind`: machine-readable `@eval.CueErrorKind` variant name (`SyntaxError`, `TypeConflict`, `ValueConflict`, `BoundsConflict`, `RegexConflict`, `FieldNotAllowed`, `MissingRequired`, `Incomplete`, `AmbiguousDefault`, `CycleError`, `UndefinedRef`, `InvalidOp`, `ResourceLimit`, `InvalidArg`) or module/host boundary kinds (`IoError`, `SymlinkRejected`, `PathEscape`, `InvalidPath`, `InvalidManifest`, `AmbiguousPackage`, `EmptyPackage`, `PackageMismatch`, `InvalidImport`).
- `message`: human-readable diagnostic message.
- `line`, `column`: 1-based start position, included whenever the underlying diagnostic carries a source span.

---

## Input Handling, Safety & Guardrails

### Format Prefixes & Windows Drive Letters

Input formats are inferred from case-insensitive extensions (`.cue`, `.json`, `.yaml`, `.yml`) or overridden with an explicit prefix:

- `cue:<path>` — parse as CUE (e.g. `cue:-`, `cue:config.txt`)
- `json:<path>` — parse as strict RFC 8259 JSON (e.g. `json:-`, `json:payload.dat`)
- `yaml:<path>` — parse as YAML 1.2 Core Schema (e.g. `yaml:-`, `yaml:values.txt`)

Only the exact prefixes `cue:`, `json:`, and `yaml:` are stripped. Single-letter Windows drive paths such as `C:\configs\app.json` or `D:/schemas/service.cue` are preserved verbatim and never misclassified as format prefixes.

### Single-Stdin Rule

Stdin (`-`, `cue:-`, `json:-`, or `yaml:-`) may be specified at most once per CLI invocation. Passing stdin more than once fails immediately with exit code `2`.

### Multi-Data `vet` Independence

When multiple JSON or YAML data files are passed to `cuesmith vet`, each data file is validated **independently** against the CUE schema (or `-d` expression). Data files are never unified with one another, so a valid field in `data1.json` cannot mask a missing or conflicting field in `data2.json`.

### No-Follow File Reading & Comment-Preserving Atomic Writes

- **Uniform no-follow file reads**: Every explicit CLI file argument (`eval`, `vet`, `export`, `def`, `fmt`, `trim`, `import-schema`, `export-schema`, `diff-schema`) is opened via `cuesmith_read_file_nofollow` (`O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC` + `fstat` `S_ISREG` on POSIX; `FILE_FLAG_OPEN_REPARSE_POINT` + `GetFileType == FILE_TYPE_DISK` on Windows). Final-component symlinks, Windows reparse points, FIFOs/sockets/devices, and directories fail closed with exit code `2` without blocking or mutating targets. Standard input (`-`) remains a streaming pipe. See [`SECURITY.md`](../SECURITY.md) for the complete trust boundary model.
- Preserves leading, inline, between-declaration, nested/empty-struct, list, and EOF `//` comments idempotently (`trim` removes only comments exclusively attached to pruned declarations).
- Skips rewriting files whose formatted content already matches disk bytes (preserving mtime).
- Writes atomically via a uniquely named temporary file in the target's parent directory:
  - **POSIX**: opens the target parent directory fd, creates the temporary file with `openat(..., O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)`, preserves existing permission bits with `fchmod`, and atomically replaces the target with `renameat`.
  - **Windows**: creates the temporary file with `CreateFileW(..., CREATE_NEW)` preserving the existing target's DACL, flushes with `FlushFileBuffers`, and replaces existing targets with `ReplaceFileW` (`dwReplaceFlags = 0`) using a same-directory backup and rollback on failure; if rollback cannot restore the target (for example, when another process concurrently recreates it), the backup file is preserved on disk and its recovery path is reported in the error message (new targets use `MoveFileExW` with `MOVEFILE_WRITE_THROUGH`).
- Explicitly rejects symlinks / Windows reparse points and directories with exit code `2`, leaving both the link and its target untouched.

### Streaming `EvalLimits`, LSP Governance & UTF-8 Guardrails

- **File count cap**: `MAX_CLI_FILES = 256` inputs per invocation (exceeding exits `1`).
- **Streaming byte cap**: cumulative input bytes across all files, stdin, and `-e`/`-d` expressions (including bytes read from inputs that fail UTF-8 validation) are capped by `EvalLimits::default().max_source_bytes` (`1,048,576` bytes / 1 MiB). The native C shim reads in 8 KiB chunks and stops at `remaining_budget + 1` bytes before allocating oversized buffers.
- **Evaluation guardrails** (`EvalLimits::default()`): `max_ast_nodes = 100,000`, `max_eval_steps = 200,000`, `max_depth = 128`, `max_disjunction_branches = 256`, `max_output_bytes = 4,194,304` (4 MiB).
- **LSP session & workspace budgets**: JSON-RPC headers (`8 KiB`), payload frames (`4 MiB`), JSON nesting (`64`), JSON value nodes (`262,144`), open documents (`64` docs / `1 MiB` per doc / `16 MiB` cumulative UTF-8 / `1,024` `contentChanges` per notification, failing closed on violation), and workspace scans (`512` files / `512` dirs / `4,096` entries per dir / `16 MiB` cumulative UTF-8 decoupled from the per-file `1 MiB` limit / `2,000,000` binding work units). See [`SECURITY.md`](../SECURITY.md) for the distinction between logical budgets and OS memory limits.
- **Cumulative output budget & multi-file write atomicity**: `eval`, `vet --json`, `export`, `import-schema`, `export-schema`, `fmt`, and `trim` enforce `max_output_bytes` cumulatively across stdout emissions and multi-file write-backs. In multi-file `fmt` and `trim --write` / `--check` / `--diff`, all files are formatted or trimmed and checked against the cumulative byte budget in memory **before** any file on disk is overwritten; exceeding the budget fails with exit code `1` and writes zero files.
- **Strict UTF-8 decoding**: rejects invalid leading/continuation bytes, overlong encodings, UTF-16 surrogates, code points above `U+10FFFF`, and truncated multi-byte sequences with exit code `1`.

---

## Testing & Differential Oracle

### Native CLI End-to-End Tests

Builds a fresh release binary and executes all real-subprocess E2E suites (meta/usage, `eval`, `vet`, `export`, `def` validator round-trip, `fmt` comments/idempotence/symlink safety, Unicode/UTF-8/oversized/error edges, `import-schema`/`export-schema` round-trip & atomic write safety, `cue.mod` multi-package module resolution & symlink rejection, `graph` Mermaid/DOT/JSON/`--include-stdlib`, `trim` stdout/`--diff`/`--check`/`--write`/multi-file/`cue.mod`/guardrails, and `diff-schema` OpenAPI/CUE/JSON Schema/mixed/package/Markdown/SARIF 2.1.0 & atomic `-o` gate):

```sh
python3 scripts/test_cli_native.py
```

### LSP 3.17 End-to-End Tests (`scripts/test_lsp_e2e.py`)

Builds (or accepts `--cuesmith-bin`) the native `cuesmith` binary and drives real `cuesmith lsp` stdio subprocesses through timeout-safe binary `Content-Length` framing across all **12/12** E2E test groups (CLI flags, `initialize` capabilities, incremental `didChange` diagnostics, UTF-16 `🚀` surrogate-pair offsets, Markdown `hover`, multi-file `cue.mod` `definition` & `references`, `documentSymbol`, `workspace/symbol`, stdlib/package/schema `completion`, bounded `formatting`, `codeAction` (`"Trim redundant fields"` + `"Format CUE document"`), `inlayHint`, two-phase `prepareRename`/`rename`, `semanticTokens/full` & `semanticTokens/range`, JSON-RPC error resilience (`-32700`, `-32600`, `-32601`), clean `shutdown` + `exit` (`0`), `exit` without `shutdown` (`1`), malformed/oversized `Content-Length` framing, and fail-closed resource/session termination guardrails):

```sh
python3 scripts/test_lsp_e2e.py
```

### Differential Oracle (`scripts/differential_oracle.py`)

Runs the **357** structured test vectors in `testdata/oracle/` (`01_scalars_bounds.json` through `10_trim.json`: `334 common`, `23 cuesmith_ext`, `0 known_diff`) covering scalars/bounds, 34-digit half-away-from-zero `Decimal` division, RE2 `(?U)`/`(?-U)`/`(?U:...)` inline flags, lattice unification, disjunctions/defaults, closedness/patterns, comprehensions/cycles, all 22 stdlib packages (`337/337` symbols, incl. PikeVM `regexp` capture groups and custom `list` comparators), `vet`/JSON/YAML (incl. anchors/aliases `&`/`*`, merge keys `<<`, multi-document streams `---`/`...`, non-string scalar keys, and explicit `?` complex scalar keys), comment-preserving `fmt` idempotence & semantic invariance, `@if(...)`/`@ignore()`, sandboxed `@extern(embed)` + `@embed(...)`, `cue.mod` multi-file / cross-package / `:pkg` / vendored package workflows, and `trim` semantic-equivalence verification:

```sh
# Offline self-check (no Go or official `cue` binary required;
# reports self-check tallies separately from official oracle tallies)
python3 scripts/differential_oracle.py --mode self

# Strict differential check against pinned official `cue` v0.12.1
# (fails hard if `cue` is missing from PATH / --cue-bin)
python3 scripts/differential_oracle.py --mode oracle
```

Additional runner options:

- `--mode {auto,self,oracle}`: `auto` uses `oracle` if `cue` is found, else `self`; CI explicitly passes `--mode self` on the 3-OS matrix and `--mode oracle` against pinned `cue v0.12.1` on Linux.
- `--cuesmith-bin PATH`: use an existing `cuesmith` executable instead of auto-building via `scripts/build_cli.py`.
- `--cue-bin PATH`: path to the reference `cue` binary (default: `cue` in `PATH`).
- `--filter PATTERN`: run only vectors whose `id` contains `PATTERN`.
- `--report-json PATH`: write a structured JSON summary report to `PATH`.
- `--self-test`: run built-in unit tests for the differential harness itself (strict JSON/Decimal equality, boundary path matching, comment-drift detection, runtime-fault classification, and temp-dir path/collision safety).

### CLI Latency Benchmark (`scripts/bench.py`)

Measures reproducible end-to-end native CLI wall-clock latency (including OS process startup; build time excluded) across 6 immutable `examples/` workloads (`eval --out json`, `vet`, `diff-schema --format json --fail-on-breaking`, `trim --check`, `graph --format json --include-stdlib`, and stdin `fmt -`), verifying exact `Decimal` JSON, `vet` pass/fail, and `fmt` validity/idempotence/semantic equivalence when comparing against official `cue`:

```sh
python3 scripts/bench.py --self-test
python3 scripts/bench.py --runs 20 --warmup 3 --markdown
python3 scripts/bench.py --runs 20 --warmup 3 --compare-cue --cue-bin /path/to/cue --markdown
```

### Multi-File Workspace LSP 3.17 Benchmark (`scripts/bench_lsp.py`)

Generates deterministic synthetic multi-package `cue.mod` workspaces with exact business `.cue` file counts (`50`, `200`, `500`) across `standard`, `risk-dense`, and `large-source` (`0.28` / `1.15` / `2.89 MiB`, exercising the decoupled `16 MiB` cumulative workspace budget) workloads plus optional `>16 MiB` fail-closed over-budget verification (`--verify-over-budget`):

```sh
python3 scripts/bench_lsp.py --self-test
python3 scripts/bench_lsp.py --workload all --scales 50,200,500 --warmup 3 --runs 20 --verify-over-budget --markdown
python3 scripts/bench_lsp.py --workload all --scales 50,200,500 --compare-bin /path/to/cuesmith-v0.3.2 --markdown
```

See [`docs/benchmarks.md`](./benchmarks.md) for the complete 20-run CLI vs. `cue v0.12.1` and LSP 50/200/500-file tables (including full 64-char binary SHA-256 hashes, P50/P95 latencies, peak memory, and methodology notes), and [`docs/cli-install.md`](./cli-install.md) for prebuilt 4-platform installation and `SHA256SUMS` verification instructions.
