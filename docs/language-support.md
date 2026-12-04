# CueSmith Language Support Matrix

This document compares **CueSmith (`BigSaltyMan/cuesmith` v0.1.2)** feature-by-feature against the official [CUE Language Specification](https://cuelang.org/docs/reference/spec/), records all exact runtime/parser/regex guardrails, details bidirectional JSON Schema Draft-07 / Draft 2020-12, OpenAPI 3.0/3.1 schema import, and lattice-backed schema compatibility diffing (`compat/`) coverage, and documents every known behavioral difference observed against the pinned official `cue v0.12.1` differential oracle.

**Status Legend**

- **Supported** — Implemented and tested across `wasm-gc`, `js`, and `native` (verified by unit tests and/or differential oracle vectors).
- **Partial** — Core subset implemented with explicit, documented boundaries.
- **Out of Scope** — Intentionally excluded from v0.1.2 (fails closed or ignored as pure syntax metadata where noted).

---

## 1. CUE Language Specification Coverage

### 1.1 Lexical Elements & Literals (`syntax/lexer.mbt`, `syntax/token.mbt`)

| Feature | Status | Notes |
| --- | --- | --- |
| Line comments (`//`) | Supported | CRLF-safe comment collection (`tokenize_with_comments`) preserved idempotently by `syntax/format.mbt`. |
| Identifiers (`foo`, `#Def`, `_hidden`, `_#HiddenDef`) | Supported | Unicode identifiers and quoted field labels (`"a.b"`, `"key with space"`). |
| JSON superset | Supported | Every RFC 8259 JSON document is valid CUE. |
| Automatic comma insertion | Supported | Spec-compliant newline-triggered comma insertion (`syntax/parser.mbt`). |
| `null`, `bool` (`true`, `false`) | Supported | Full lattice support (`Null`, `BoolKind`, `Bool(Bool)`). |
| Integer literals | Supported | Arbitrary-precision `BigInt`; decimal, `_` separators, hex (`0x`), octal (`0o`), binary (`0b`), and SI/IEC multipliers (`K`/`M`/`G`/`T`/`P`, `Ki`/`Mi`/`Gi`/`Ti`/`Pi`) including decimal multiplier forms (`1.5K`, `1.5Ki`, `.5K`, `256Mi`). |
| Floating-point literals | Partial | Parsed and evaluated as finite IEEE-754 `Double` (`NaN` and `±Inf` rejected; `-0.0` normalized to `0.0`). Official CUE uses arbitrary-precision decimal floats (`apd.Decimal`). |
| String literals | Supported | Single-line `"..."`, multiline `"""..."""`, raw `#"..."#` / `##"..."##` (arbitrary `#` depth), full CUE escape sequences (`\a`, `\b`, `\f`, `\n`, `\r`, `\t`, `\v`, `\/`, `\\`, `\'`, `\"`, `\xNN`, `\NNN`, `\uNNNN`, `\UNNNNNNNN`). |
| Bytes literals | Supported | Single-line `'...'`, multiline `'''...'''`, raw `#'...'#` (arbitrary `#` depth), raw byte escapes (`\xNN`, `\NNN`). |
| String & bytes interpolation | Supported | `"\(expr)"` and `'\(expr)'` including arbitrarily nested interpolations and dynamic interpolated labels (`"\(k)": v`). |

### 1.2 Predeclared Types & Value Lattice (`eval/value.mbt`, `eval/bounds.mbt`)

| Feature | Status | Notes |
| --- | --- | --- |
| Top (`_`) and Bottom (`_|_`) | Supported | Explicit `_|_` literals and structured multi-error `Bottom(Array[CueError])` with exact field paths. |
| Predeclared scalar types | Supported | `null`, `bool`, `number`, `int`, `float`, `string`, `bytes`. |
| Predeclared numeric bound aliases | Supported | `uint`, `int8`, `uint8`, `int16`, `uint16`, `int32`, `uint32`, `rune`, `int64`, `uint64`, `int128`, `uint128`, `float32`, `float64` (`eval/bounds.mbt`). |
| Unification (`&`) | Supported | Commutative, associative, idempotent deep recursive lattice meet across scalars, bounds, regexes, structs, lists, disjunctions, and constrained values. |
| Lattice subsumption (`eval.subsumes`) | Supported | Partial-order check $b \sqsubseteq a$ (`subsumes`, `subsumes_with_options`, `SubsumesOptions { final_mode, ignore_closed }`, `@cuesmith.subsumes`) with discrete `int` interval normalization & disjunction coverage, conservative NFA regex-subset checks, closedness/`AllowedSet` checks, and `Constrained` validation. |
| Numeric bounds (`<`, `<=`, `>`, `>=`, `!=`) | Supported | Exact `BigInt` / finite `Double` comparison (`compare_num`), interval tightening, integer bound rounding (e.g. `int & >1.2 & <1.8 -> _|_`), and excluded-value tracking (`!=`). |
| String & bytes bounds (`<`, `<=`, `>`, `>=`, `!=`) | Supported | Lexicographic UTF-8 / byte-order interval simplification and contradiction detection. |
| Regex constraints (`=~`, `!~`) | Supported | Pure-MoonBit RE2-compatible Thompson NFA (`eval/regex.mbt`) with Unicode 16.0.0 tables (`eval/regex_unicode.mbt`): Simple Case Folding (`C+S`), all 39 General Categories (`\p{L}`, `\p{Lu}`, etc.), all 171 Unicode Scripts (`\p{Greek}`, etc.), `\p{^...}` / `\P{^...}` negation, inline flags `(?i)`, `(?m)`, `(?s)`, POSIX classes `[:...:]`, `\b`/`\B`, `\A`/`\z`. Backreferences and lookarounds are rejected to guarantee linear-time ReDoS safety. |
| Disjunctions (`\|`) & defaults (`*v`) | Supported | Distributive meet `(A \| B) & C`, dead-branch elimination, CUE default rule `default(D1 & D2) = default(D1) & default(D2)`, `default_eliminated` tracking, validator-aware branch pruning, and `AmbiguousDefault` diagnostics. |

### 1.3 Structs, Closedness, Lists & Comprehensions (`eval/unify.mbt`, `eval/comprehension.mbt`)

| Feature | Status | Notes |
| --- | --- | --- |
| Regular, optional (`?:`), required (`!:`) fields | Supported | Optional fields do not trigger concreteness errors when absent; required fields must be filled with a concrete value for `vet` / `export`. |
| Definitions (`#Def`) & hidden definitions (`_#Def`) | Supported | Recursively close regular structs inside definitions; omitted from concrete JSON/YAML export. |
| Hidden fields (`_x`) | Supported | Accessible lexically; excluded from closedness checks and JSON/YAML export. |
| Explicit `close(...)` and open ellipsis `...` | Supported | Full AND-of-ORs closedness propagation (`StructValue.closed_rules`) across embeddings, definitions, and `&`. |
| Chained field labels (`a: b: c: 1`) | Supported | Desugared cleanly during scope registration. |
| Dynamic field labels (`(expr): v`, `"\(k)": v`) | Supported | Evaluated in lexical scope (including inside comprehensions). |
| Pattern constraints (`[key]: val`) & key aliases (`[K=string]: ...`) | Supported | Applies constraints to matching regular fields; aliased patterns instantiate per matched field key. |
| Embeddings | Supported | Struct, definition, disjunction, and scalar embeddings with full sibling interaction. |
| `let` bindings & aliases (`X=expr`, `X={...}`, `X=f: v`) | Supported | Lexical scoping with lazy memoized evaluation and cycle tracking. |
| Lists & open lists (`[a, b]`, `[a, ...T]`, `[...T]`) | Supported | Element-wise unification, length compatibility checks, and tail constraint propagation. |
| Indexing (`xs[i]`, `s["k"]`), selectors (`a.b`, `a."b-c"`), slicing (`xs[lo:hi]`) | Supported | Slicing requires closed lists; open-list indexing beyond fixed prefix returns the tail constraint. |
| Struct & list comprehensions (`for`, `if`, `let`) | Supported | Arbitrary chained `for`/`if`/`let` clauses over structs and lists; two-phase struct field discovery with retry passes for comprehension dependencies. |
| Cycle detection | Supported | Active evaluation stack with `min_cycle_depth` outer-cycle unpoisoning; distinguishes valid structural references from illegal `CycleError` value loops. |
| Attributes (`@attr(body)`) | Partial | Parsed into `@syntax.Attribute` and preserved by `syntax/format.mbt`, but not executed during evaluation (`@if`, `@tag`, `@embed`, `@ignore` are not evaluated). |

### 1.4 Operators, Built-ins, Packages & Tooling

| Feature | Status | Notes |
| --- | --- | --- |
| All 7 binary precedence levels | Supported | `\|`, `&`, `\|\|`, `&&`, `== != < <= > >= =~ !~`, `+ -`, `* / div mod quo rem`. `+` supports arithmetic and string/bytes/closed-list concatenation; `*` supports arithmetic and string/bytes/list repetition. |
| Global built-ins (9) | Supported | `len`, `close`, `and`, `or`, `div`, `mod`, `quo`, `rem`, `matchN` — see [`docs/builtins.md`](./builtins.md). |
| Standard library packages (11) | Partial | Curated high-frequency functions/validators in `strings`, `list`, `math`, `struct`, `regexp`, `encoding/json`, `encoding/yaml`, `encoding/base64`, `encoding/hex`, `net`, `time` — see [`docs/builtins.md`](./builtins.md). Custom `list.Sort` comparator structs and non-`null` `encoding/base64` encodings return `InvalidArg`. Other CUE packages (`crypto/*`, `encoding/protobuf`, `encoding/csv`, `encoding/toml`, `html`, `path`, `strconv`, `uuid`, `tool/*`) are out of scope. |
| `package`, `cue.mod`, & multi-package imports | Supported | `modsys/` implements `cue.mod/module.cue` upward discovery, directory package aggregation (`./app`, `./multi:alpha`), `_tool.cue` exclusion, ancestor directory package inheritance, cross-package imports (including explicit aliases, quoted labels, deferred optionals, and aliased patterns), vendored `cue.mod/{pkg,gen,usr}/...` resolution, package-private `_hidden` / `_#HiddenDef` stripping, and import cycle detection (`ImportCycle`). |
| Remote modules (OCI registries) | Out of Scope | Local `cue.mod/module.cue` and vendored `cue.mod/pkg/...` packages are supported offline; network registry fetches remain out of scope. |
| Tooling / Workflow layer (`cue cmd`, `tool/*`) | Out of Scope | Pure deterministic evaluation only; zero ambient filesystem/network/exec side effects in the evaluator. |
| YAML 1.2 codec (`vet_yaml`, `export_yaml`, `encoding/yaml`) | Partial | Single-document YAML 1.2 Core Schema with string mapping keys (`codec/yaml.mbt`). Multi-document streams (`---`/`...`), anchors/aliases (`&`/`*`), merge keys (`<<`), and non-string mapping keys are out of scope and fail closed. |
| Native CLI (`cuesmith`) | Supported | `eval`, `vet` (with `-d`, multi-data isolation, `--json`), `export`, `def`, comment-preserving atomic `fmt` (with `--check`), semantic-equivalence-verified `trim` (with `--diff`, `--check`, `-w`/`--write`), `import-schema`, `export-schema`, `diff-schema` (`text`/`json`/`sarif`, `--fail-on-breaking`, `--old-format`/`--new-format`, `-d`, `--indent`, `-o`), `lsp` (LSP 3.17 over `stdio`), `version`, `help`, plus directory/`cue.mod` package targets (`./app`, `./multi:alpha`) — see [`docs/cli.md`](./cli.md). |
| Redundant field trimming (`trim/`) | Supported | `trim_source`, `trim_against_schema`, `trim_sources`, `trim_package`, `unified_diff`, `@cuesmith.trim`, `@cuesmith.trim_against_schema`: subsumes-verified pruning, duplicate concrete sibling guard, conservative `#Def`/`_hidden`/`?`/`!`/`@attr`/`& {}` preservation, comment-preserving formatting, and mandatory fail-closed post-trim re-parse + re-eval equivalence self-proof. |
| Schema compatibility & SARIF (`compat/`) | Supported | `diff_schemas`, `diff_values`, `diff_packages`, `format_text`, `format_json`, `format_sarif` (SARIF 2.1.0), `SchemaFormat`, `ChangeSeverity`, `ChangeKind` (`CS001`–`CS022`), `@cuesmith.diff_schema`, `@cuesmith.diff_schema_values`: backward-compatibility invariant enforced via `@eval.subsumes_with_options` across CUE, JSON Schema, and OpenAPI 3.0/3.1 (`testdata/compat/`, `examples/schema-compat-gate/`). |

### 1.5 LSP 3.17 Language Server (`lsp/`, `cuesmith lsp`)

| Feature | Status | Notes |
| --- | --- | --- |
| JSON-RPC 2.0 `Content-Length` Transport & Lifecycle | Supported | Pure 3-target `FrameReader` / `encode_frame` + strict RFC 8259 `JsonValue` (`lsp/jsonrpc.mbt`), unbuffered native chunk I/O (`cuesmith_read_stdin_chunk`), lifecycle enforcement (`initialize`, `initialized`, `shutdown`, `exit`), and standard error codes (`-32700`, `-32600`, `-32601`, `-32602`, `-32002`). |
| Document Sync & UTF-16 Positions | Supported | `textDocument/didOpen`, full & incremental `textDocument/didChange`, `textDocument/didSave`, `textDocument/didClose`; `LineIndex` maps UTF-8 byte offsets <-> UTF-16 code units with supplementary Unicode surrogate-pair accuracy (`>= 0x10000` = 2 code units) and `\r\n`/`\n` safety; `build_overlay_fs` overlays unsaved buffers onto `cue.mod` while preserving symlink checks. |
| `textDocument/publishDiagnostics` | Supported | Live syntax, module-resolution, and lattice evaluation diagnostics mapped to exact UTF-16 ranges; re-publishes diagnostics for open sibling files in the same package and clears diagnostics on `didClose`. |
| `textDocument/hover` | Supported | Markdown hover cards with declaration constraint (`!` / `?`), evaluated lattice value, resolved default for disjunctions (`Default: \`...\``), and leading `//` doc comments. |
| `textDocument/definition` & `textDocument/references` | Supported | Local, same-package, and cross-package `cue.mod` definition jump and reference search (honoring `context.includeDeclaration`). |
| `textDocument/documentSymbol` | Supported | Hierarchical `DocumentSymbol` trees (`#Def`, `_hidden`, `let`, regular fields, nested structs) with `selectionRange` inside `range`. |
| `textDocument/completion` | Supported | Context-aware completions for all 11 stdlib packages, imported user packages, unfilled schema fields (`!` / `?`), local declarations/`let`s, and built-in types/globals. |
| `textDocument/formatting` & `textDocument/codeAction` | Supported | Comment-preserving `@syntax.format` edits (`[]` when canonical), proof-verified `"Trim redundant fields"` (`@trim`) quick-fix, and `"Format CUE document"` action. |
| Workspace-wide rename / semantic tokens / inlay hints | Out of Scope | Core 7 LSP 3.17 capabilities above are supported in v0.1.2; workspace symbol search, rename, semantic tokens, and inlay hints are deferred beyond v0.1.2. |

---

## 2. Resource Guardrails & `EvalLimits` Defaults

CueSmith enforces deterministic resource budgets everywhere to prevent DoS attacks (disjunction blowup, ReDoS, stack overflow on Windows 1 MiB debug stacks, oversized allocations).

### 2.1 `EvalLimits::default()` (`eval/limits.mbt`)

| Field | Default Value | Enforces |
| --- | --- | --- |
| `max_source_bytes` | `1_048_576` (1 MiB) | Cumulative UTF-8 input bytes across source files, data files, stdin, and CLI expressions. |
| `max_ast_nodes` | `100_000` | Total AST node count checked iteratively via an explicit worklist (`count_file_ast_nodes`, `count_expr_ast_nodes`) and YAML parser node counter. |
| `max_eval_steps` | `200_000` | Evaluation, unification, comprehension, builtin, and string/list operation step counter. |
| `max_depth` | `128` | Maximum nesting depth for evaluation, unification, default resolution, concreteness checking, JSON/YAML serialization, and recursive builtins. |
| `max_disjunction_branches` | `256` | Maximum branches produced by disjunction flattening, Cartesian distribution (`(A \| B) & (C \| D)`), and OR-combining closedness rules. |
| `max_output_bytes` | `4_194_304` (4 MiB) | Cap on serialized JSON/YAML/CUE output, string/list/bytes concatenation/repetition, `BigInt` arithmetic bit growth, and base64/hex expansion. |

### 2.2 Additional Hard Guardrails

| Subsystem | Constant | Default | Location |
| --- | --- | --- | --- |
| Recursive-descent parser | `MAX_PARSE_DEPTH` | `128` | `syntax/parser.mbt` |
| Regex pattern length | `MAX_PATTERN_CHARS` | `4096` | `eval/regex.mbt` |
| Regex NFA state count | `MAX_NFA_STATES` | `4096` | `eval/regex.mbt` |
| Regex explicit repeat `{m,n}` | `MAX_REPEAT_COUNT` | `1000` | `eval/regex.mbt` |
| Regex group nesting depth | `MAX_GROUP_DEPTH` | `64` | `eval/regex.mbt` |
| Regex compile work units | `MAX_COMPILE_OPS` | `16384` | `eval/regex.mbt` |
| CLI max inputs per invocation | `MAX_CLI_FILES` | `256` | `cli/cli.mbt` |
| Native C11 read chunk size | `CUESMITH_CHUNK_SIZE` | `8192` bytes | `cmd/cuesmith/io_native.c` |
| Module loaded file cap | `DEFAULT_MAX_MOD_FILES` | `256` | `modsys/modsys.mbt` |
| Module loaded package cap | `DEFAULT_MAX_PACKAGES` | `64` | `modsys/modsys.mbt` |
| Module import DFS depth cap | `DEFAULT_MAX_IMPORT_DEPTH` | `32` | `modsys/modsys.mbt` |
| Directory listing entry cap | `DEFAULT_MAX_DIR_ENTRIES` | `4096` | `modsys/modsys.mbt` |
| Trim equivalence probe cap | `DEFAULT_MAX_TRIM_PROBES` | `256` | `trim/trim.mbt` |
| LSP max JSON-RPC frame size | `DEFAULT_MAX_FRAME_BYTES` | `4_194_304` (4 MiB) | `lsp/jsonrpc.mbt` |
| LSP max header block size | `DEFAULT_MAX_HEADER_BYTES` | `8192` bytes | `lsp/jsonrpc.mbt` |
| LSP JSON parser nesting depth | `MAX_JSON_DEPTH` | `64` | `lsp/jsonrpc.mbt` |

---

## 3. JSON Schema (Draft-07 / Draft 2020-12) Support & Fail-Closed Boundaries

CueSmith provides bidirectional JSON Schema translation (`codec/json_schema.mbt`, root facade `@cuesmith.import_json_schema` / `@cuesmith.export_json_schema`). Rather than silently dropping unsupported validation keywords (which would weaken validation), translation is strictly **fail-closed** with exact JSON Pointer or CUE field-path `InvalidArg` diagnostics.

### 3.1 JSON Schema Import (`import_json_schema`)

#### Supported Dialects & Parser Contract

- **Dialects**:
  - Draft 2020-12 (`https://json-schema.org/draft/2020-12/schema`, with or without trailing `#`) — also the default when `$schema` is omitted.
  - Draft-07 (`http://json-schema.org/draft-07/schema` or `https://json-schema.org/draft-07/schema`, with or without trailing `#`).
  - Unknown or non-string `$schema` fails closed (`InvalidArg` at `["$schema"]`).
- **Strict RFC 8259 JSON input**: Enforces `EvalBudget` (`max_source_bytes`, `max_depth`, `max_eval_steps`), preserves exact decimal number lexemes (rejecting excessive exponents `|exp| > 1000`), and **rejects duplicate object keys** with path-annotated errors.
- **Definition name validation**: `def_name` (default `"#Schema"`) must be a valid CUE definition identifier (`#Ident` or `_#Ident`).

#### Supported Keywords

| Category | Keywords | CUE Lowering Semantics |
| --- | --- | --- |
| Boolean schemas | `true`, `false` | `_`, `_|_` |
| Type selection | `type` (string or unique array of valid type names) | Single type emits direct CUE; omitted or multi-type schemas apply type-specific keywords **only** to matching type branches while preserving unconstrained sibling branches. `integer` lowers to `number & math.MultipleOf(1)` so JSON `1`, `1.0`, and `1e0` all pass while `1.5` and `"1"` fail. |
| Constants & enums | `const`, `enum` | Object literals inside `const`/`enum` are wrapped recursively in `close({...})` so extra keys are rejected even inside open parents. Empty `enum: []` lowers to `_|_`. |
| Numeric | `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf` | Exact lexical bounds (`>=`, `<=`, `>`, `<`) and `math.MultipleOf(...)`. Rejects `multipleOf <= 0` and fails closed on non-integer decimals whose IEEE-754 `Double` representation would drift. |
| String | `minLength`, `maxLength`, `pattern` | `strings.MinRunes(n)`, `strings.MaxRunes(n)`, `=~"..."`. Regexes are validated against the verified ECMAScript/RE2 common subset. |
| Object | `properties`, `required`, `additionalProperties` (`true`/`false`/schema), `patternProperties`, `minProperties`, `maxProperties` | Required keys emit `"k"!: T`, optional keys `"k"?: T`. Omitted/`true` `additionalProperties` emits `...`; `false` emits closed struct (and detects unsatisfiable orphan `required` keys); schema `additionalProperties` excludes explicit `properties` and sibling `patternProperties` via negative regex key constraints. `minProperties`/`maxProperties` lower to `struct.MinFields`/`struct.MaxFields`. |
| Array & tuples | `items`, `prefixItems` (2020-12), array `items` + `additionalItems` (Draft-07), `minItems`, `maxItems`, `uniqueItems` | Tuples lower to exact bounded length disjunctions (`[] \| [A] \| [A, B, ...tail]`) charged against `max_disjunction_branches`. `minItems`/`maxItems`/`uniqueItems` lower to `list.MinItems`/`list.MaxItems`/`list.UniqueItems`. |
| Combinators | `allOf`, `anyOf`, `oneOf`, `not` | `A & B`, `A \| B`, `matchN(1, [A, B, ...])` (preserving duplicate branches), `matchN(0, [A])`. |
| References | `$defs`, `definitions`, local `#/...` `$ref` | Decodes URI `%XX` and RFC 6901 (`~1` -> `/`, `~0` -> `~`). Draft-07 ignores sibling keywords alongside `$ref`; Draft 2020-12 unifies `$ref` with siblings. Supports guarded recursive object/array definitions (`#Node`); emits collision-free `#Def` names. |
| Annotations | `title`, `description`, `default`, `examples`, `$comment`, `readOnly`, `writeOnly`, `deprecated`, `format` | Accepted cleanly without altering validation semantics (`title`/`description` emitted as sanitized `//` comments; `default` is never turned into `*default`). |

#### Fail-Closed Import Boundaries

Import rejects the following with structured `InvalidArg` (or `CycleError`) diagnostics and exact JSON Pointer paths:

- Remote, file, or non-fragment `$ref` (anything not starting with `#`) and dangling `$ref` targets.
- Unguarded direct self-cycles (`#A -> #A`, reported as `CycleError`).
- Base-changing `$id` declarations.
- Unsupported validation-affecting keywords: `if`, `then`, `else`, `dependentRequired`, `dependentSchemas`, `dependencies`, `unevaluatedProperties`, `unevaluatedItems`, `contains`, `minContains`, `maxContains`, `propertyNames`, `contentSchema`, `$dynamicRef`, `$dynamicAnchor`, `$recursiveRef`, `$recursiveAnchor`, and Draft-04 boolean `exclusiveMinimum`/`exclusiveMaximum`.
- Regex patterns using constructs outside the verified ECMAScript/RE2 common subset (backreferences `\1..\9`, lookarounds `(?=...)` / `(?!...)` / `(?<=...)` / `(?<!...)`, inline flags `(?...)`, `\A`/`\z`, JS-only `\u{...}` escapes, or invalid syntax).

### 3.2 Reverse JSON Schema Export (`export_json_schema`)

Exports evaluated CUE values/definitions to deterministic **JSON Schema Draft 2020-12** (`"$schema": "https://json-schema.org/draft/2020-12/schema"`):

- **Supported mappings**: `Top` (`{}`), `Null`, `BoolKind`/`Bool`, `Int`/`Float`/`String`, `NumKind` bounds & `not: {enum: [...]}`, `StringKind` positive/negative regexes & exclusions, `Struct` (`properties`, `required`, `additionalProperties`, `patternProperties`), `List` (uniform `[...T]`, closed tuple `[A, B]`, open tuple `[A, ...T]`), `Disjunction` (`enum` for scalar constants / `anyOf` + `default`), `Constrained` (`strings.MinRunes`/`MaxRunes`, `list.MinItems`/`MaxItems`/`UniqueItems`, `math.MultipleOf`, `struct.MinFields`/`MaxFields`, `matchN(0|1, [...])`), AST-assisted `$defs`/`$ref` export (including recursive `#Def`), and explicit conflict `_|_` -> `false`.
- **Fail-closed export boundaries**:
  - Evaluation/runtime errors (`SyntaxError`, `UndefinedRef`, `CycleError`, `ResourceLimit`, `InvalidArg`, `InvalidOp`) always return `Err(errs)`, never `false`.
  - Non-lossless CUE constructs fail closed with `InvalidArg` and exact CUE field path: `Bytes`/`BytesKind`, lexicographic string inequality bounds (`<`/`<=`/`>`/`>=`), unmapped stdlib validators (such as `net.IPv4` or `time.Duration`), `matchN` with count other than `0` or `1`, and non-translatable pattern key constraints or multi-clause closedness rules.

### 3.3 OpenAPI 3.0 / 3.1 Schema Import (`codec/openapi.mbt`)

CueSmith imports `components.schemas` from OpenAPI 3.0.x (mapped to Draft-07) and 3.1.x (mapped to Draft 2020-12) JSON or YAML documents via `is_openapi_document`, `import_openapi_schemas` (`@cuesmith.import_openapi_schemas`), and `import_openapi_schema_map`:

- **Supported features**:
  - JSON (`parse_strict_json_schema`) and single-document YAML 1.2 (`parse_yaml_node_with_budget`) inputs under `EvalBudget` (duplicate keys, non-string YAML map keys, and `NaN`/`±Inf` floats fail closed).
  - OpenAPI 3.0 `nullable` (`false` stripped, `true` normalized to `anyOf: [<schema>, {"type": "null"}]`) and OpenAPI 3.0 boolean `exclusiveMinimum` / `exclusiveMaximum` (`true` + `minimum`/`maximum` normalized to numeric Draft 2020-12 bounds; `false` stripped; `true` without base bound fails closed with `InvalidArg`).
  - Local `#/components/schemas/<Name>` `$ref` resolution (including guarded recursive definitions) and safe stripping of OpenAPI schema annotations (`example`, `xml`, `externalDocs`, `discriminator`, `x-*`).
- **Fail-closed boundaries**: Swagger `2.0` or missing/unsupported `"openapi"` version, missing `components.schemas`, external/remote/dangling `$ref`, unguarded `$ref` cycles, and all fail-closed JSON Schema boundaries above.

### 3.4 Schema Compatibility Analysis (`compat/`)

`compat/` (`diff_schemas`, `diff_values`, `diff_packages`, `format_text`, `format_json`, `format_sarif`, plus `@cuesmith.diff_schema` / `@cuesmith.diff_schema_values`) classifies evolution changes across `SchemaFormat` (`Auto`, `Cue`, `JsonSchema`, `OpenApi`) into `ChangeSeverity` (`Breaking`, `Compatible`, `Info`) and 22 `ChangeKind` variants (`CS001`–`CS022`), preserving the soundness invariant that `report.compatible` (`report.breaking_count == 0`) holds iff `@eval.subsumes_with_options(new_val, old_val, ...)` returns `Ok(true)`. See `testdata/compat/` and [`examples/schema-compat-gate/`](../examples/schema-compat-gate/README.md).

---

## 4. Differential Oracle & Known Version Diffs (`testdata/oracle/`)

CueSmith's differential oracle suite (`scripts/differential_oracle.py`, `testdata/oracle/01_scalars_bounds.json` through `10_trim.json`) contains **303** structured test vectors verified against pinned official **`cue v0.12.1`**:

| Scope | Count | Purpose |
| --- | ---: | --- |
| `common` | 276 | Direct semantic equivalence against `cue v0.12.1` (`export` JSON equality, `vet` error path parity, `fmt` idempotence & comment/semantic preservation, `cue.mod` multi-package workflows, and `trim` equivalence & sibling/annotation/comment preservation). |
| `cuesmith_ext` | 22 | CueSmith-specific CLI and module contracts (`vet --json` raw segment path arrays, `fmt --check`, `trim --check`/`--diff`/stdin/error guardrails, strict exit code `2` flag/stdin/missing-file checks, vendored `cue.mod/pkg` & fail-closed module diagnostics). |
| `known_diff` | 5 | Explicitly tracked, intentional or version-specific behavioral differences vs `cue v0.12.1`. |
| **Total** | **303** | All 303 vectors pass in CI (`--mode self` across Linux/macOS/Windows and `--mode oracle` vs `cue v0.12.1` on Linux). |

### Documented Known Version Diffs

| Vector ID | File | CueSmith Behavior | Official `cue v0.12.1` Behavior | Rationale & Mitigation |
| --- | --- | --- | --- | --- |
| `s02_list_add_legacy_diff` | `testdata/oracle/02_lattice_unify.json` | `[1, 2] + [3]` concatenates lists and exports `[1, 2, 3]`. | Fails with `Addition of lists is superseded by list.Concat` (`cue` v0.11+). | CueSmith preserves legacy CUE list `+` concatenation for backward compatibility alongside `list.Concat`; portable configs should prefer `list.Concat([[1, 2], [3]])`. |
| `s05_cycle_comp_self_err` | `testdata/oracle/05_comprehensions_cycles.json` | Fails closed on `x: {for k, v in x {(k): v}}` with `CycleError` at path `x` (exit `1`). | Evaluates `x` to `{}` and exits `0`. | CueSmith treats self-referential comprehension iteration over the enclosing field as an evaluation cycle (`CycleError`) instead of silently producing an empty struct. |
| `s06_yaml_marshal_trailing_newline_diff` | `testdata/oracle/06_builtins_stdlib.json` | `yaml.Marshal({a: 1})` returns `"a: 1"` (no trailing `\n`). | `yaml.Marshal({a: 1})` returns `"a: 1\n"` (Go `gopkg.in/yaml.v3` appends a trailing newline). | CueSmith's YAML emitter (`codec/yaml.mbt`) produces canonical document text without a forced trailing newline (CLI `export --out yaml` appends `\n` at the stream boundary). Round-tripping via `yaml.Unmarshal(yaml.Marshal(v))` or normalizing with `strings.TrimSpace(yaml.Marshal(v))` matches `cue v0.12.1` identically (verified by `s06_yaml_marshal_unmarshal_ok`). |
| `s09_dir_basename_disambiguates_multi_pkg` | `testdata/oracle/09_modsys_packages.json` | Loading `./alpha` when directory contains both `package alpha` and `package beta` selects the directory basename package (`alpha`). | Fails with `found packages "beta" (...) and "alpha" (...)` unless qualified as `./alpha:alpha`. | CueSmith applies a directory-basename fallback for ergonomic unqualified directory targets; pass explicit `:pkg` qualifiers (`./alpha:alpha`) when targeting strict `cue` v0.12.1 compatibility. |
| `s09_err_bare_pkg_ref_as_value` | `testdata/oracle/09_modsys_packages.json` | Rejects bare imported package identifier referenced directly as a struct value (`x: schema`) at path `x` (exit `1`). | Evaluates `x: schema` to `{"x": {"port": 8080}}` and exits `0`. | CueSmith treats imported package identifiers strictly as selector namespaces (`schema.#Def` / `schema.field`) rather than first-class struct values; reference exported fields or definitions explicitly. |
