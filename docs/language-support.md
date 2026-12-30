# CueSmith Language Support Matrix

This document compares **CueSmith (`BigSaltyMan/cuesmith`)** feature-by-feature against the official [CUE Language Specification](https://cuelang.org/docs/reference/spec/) (differential verification against `cue v0.12.1`) and JSON Schema (Draft-07 & Draft 2020-12, verified per dialect against `JSON-Schema-Test-Suite@55719286`), explicitly distinguishes **Validation Completeness** from **Lossless CUE Conversion Expressibility**, and records advances through **`v0.3.4`** (building on `v0.3.0`/`v0.3.1`/`v0.3.2`/`v0.3.3`: CUE RE2 `(?U)` inline flags, 34-digit half-away-from-zero division, local `$anchor`, embedded `$id`, cross-resource `$dynamicAnchor`/`$dynamicRef`, direct Draft 2020-12 `unevaluatedProperties`/`unevaluatedItems`, explicit offline cross-document `$ref`/`$dynamicRef` via `external_resources?` / `--schema-resource` / `--schema-resource-map`, built-in offline official Draft-07/2020-12 meta-schemas, offline custom `$schema` & Core §8.1.2 `$vocabulary` execution, ECMA-262 `/u` regex lowering in JSON Schema import/direct validation while keeping CUE's RE2 engine unchanged, Draft 2020-12 `contentEncoding`/`contentMediaType`/`contentSchema` annotation-only default vs opt-in `--content-assertion` / `assert_content=true`, `--format-assertion` / `vocab/format-assertion` across all 20 standard JSON Schema formats backed by SHA-256-verified UCD 16.0.0 IDNA 2008 / UTS #46 tables for `hostname`/`idn-hostname`/`idn-email`, PikeVM capture-group matching for `regexp.FindSubmatch`/`FindAllSubmatch`/`FindNamedSubmatch`/`FindAllNamedSubmatch`/`ReplaceAll`, custom `list.Sort`/`list.SortStable`/`list.IsSorted` comparator structs, `@if(...)`/`@ignore()` file-level build attributes, **all 22 pure CUE `v0.12.1` standard library packages** reaching **337/337 (100.0%) symbol parity across all 22/22 packages**, YAML 1.2 anchors/aliases (`&`/`*`), merge keys (`<<`), native multi-document streams (`---`/`...`), non-string scalar keys & explicit `?` complex mapping keys across `codec/yaml.mbt`, `encoding/yaml`, and CLI `vet`/`export`, sandboxed `@extern(embed)` + `@embed(file=..., glob=..., type=...)` with linear-memory 2-row DP glob matching and **`334/334` `common` PASS (`0` `known_diff`)**, and full LSP 3.17 `workspace/symbol`, indexed large-workspace `prepareRename`/`rename`, bounded `references`/`formatting`, and `semanticTokens`), while tracking the remaining long-tail roadmap.

[CueSmith v0.4.0](release-0.4.0.md) preserves field registration order in comprehensions independently of the order used for JSON output. CUE list comparisons distinguish integer and decimal kinds. Native JSON Schema validation still compares numbers by mathematical value, including numbers nested inside lists and objects. Static import and export reject uniqueness mappings whose equivalence cannot be established. See the [migration notes](release-0.4.0.md#compatibility).

The table below records historical v0.3.4 feature classifications. [CueSmith v0.3.5](release-0.3.5.md) preserves these published boundaries while improving scoped constraint/lexical handling. The frozen native candidate `04f4ff2fc8d182023afd92a8157e624841f6bb94cf4de5eb5c3337b8bad2a8eb` matched acceptance/rejection and successful JSON values on the fixed 30,000-case CUE v0.12.1 corpus; diagnostic differences and 46 invalid generator relations remain. It does not establish universal specification parity or a rerun on the final release binary.

**Status Legend**

- **Supported** — Implemented and tested across `wasm-gc`, `js`, and `native` (verified by unit tests and/or differential oracle vectors).
- **Partial** — Core subset implemented with explicit fail-closed boundaries while remaining standard features are tracked on the roadmap.
- **Planned / Staged** — Standard-required behavior not yet completed in the current stage (fails closed cleanly today rather than silently weakening semantics).
- **Sandbox Boundary** — Host/environmental side effects (`tool/exec`, `tool/http`, ambient network fetches during evaluation) excluded by design to preserve deterministic 3-target library execution.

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
| Floating-point literals | Supported | Lossless arbitrary-precision base-10 `Decimal` (`eval/decimal.mbt`: `coeff: BigInt`, `exp: Int32`), aligned with Go CUE's decimal semantics (exact comparison/ordering/`+`/`-`/`*`, 34-significant-digit round-half-away-from-zero division `/`, bounded `\|exp\| <= 100_000` and scale diffs `<= 4096`, `NaN`/`±Inf` rejected, `-0.0` normalized to `0.0`). |
| String literals | Supported | Single-line `"..."`, multiline `"""..."""`, raw `#"..."#` / `##"..."##` (arbitrary `#` depth), full CUE escape sequences (`\a`, `\b`, `\f`, `\n`, `\r`, `\t`, `\v`, `\/`, `\\`, `\'`, `\"`, `\xNN`, `\NNN`, `\uNNNN`, `\UNNNNNNNN`). |
| Bytes literals | Supported | Single-line `'...'`, multiline `'''...'''`, raw `#'...'#` (arbitrary `#` depth), raw byte escapes (`\xNN`, `\NNN`). |
| String & bytes interpolation | Supported | `"\(expr)"` and `'\(expr)'` including arbitrarily nested interpolations and dynamic interpolated labels (`"\(k)": v`). |

### 1.2 Predeclared Types & Value Lattice (`eval/value.mbt`, `eval/bounds.mbt`)

| Feature | Status | Notes |
| --- | --- | --- |
| Top (`_`) and Bottom (`_\|_`) | Supported | Explicit `_\|_` literals and structured multi-error `Bottom(Array[CueError])` with exact field paths. |
| Predeclared scalar types | Supported | `null`, `bool`, `number`, `int`, `float`, `string`, `bytes`. |
| Predeclared numeric bound aliases | Supported | `uint`, `int8`, `uint8`, `int16`, `uint16`, `int32`, `uint32`, `rune`, `int64`, `uint64`, `int128`, `uint128`, `float32`, `float64` (`eval/bounds.mbt`). |
| Unification (`&`) | Supported | Commutative, associative, idempotent deep recursive lattice meet across scalars, bounds, regexes, structs, lists, disjunctions, and constrained values. |
| Lattice subsumption (`eval.subsumes`) | Supported | Partial-order check $b \sqsubseteq a$ (`subsumes`, `subsumes_with_options`, `SubsumesOptions { final_mode, ignore_closed }`, `@cuesmith.subsumes`) with discrete `int` interval normalization & disjunction coverage, conservative NFA regex-subset checks, closedness/`AllowedSet` checks, and `Constrained` validation. |
| Numeric bounds (`<`, `<=`, `>`, `>=`, `!=`) | Supported | Exact `BigInt` / base-10 `Decimal` comparison (`compare_num`), interval tightening, integer bound rounding (e.g. `int & >1.00000000000000001 & <1.99999999999999999 -> _\|_`), and excluded-value tracking (`!=`). |
| String & bytes bounds (`<`, `<=`, `>`, `>=`, `!=`) | Supported | Lexicographic UTF-8 / byte-order interval simplification and contradiction detection. |
| Regex constraints (`=~`, `!~`) | Supported | Pure-MoonBit RE2-style Thompson NFA (`eval/regex.mbt`) with Unicode 16.0.0 tables (`eval/regex_unicode.mbt`): Simple Case Folding (`C+S`), all 37 General Categories (`30` subcategories + `7` major categories) plus `ASCII` and `Any` (`39` property entries, `\p{L}`, `\p{Lu}`, etc.), all 171 Unicode Scripts (`\p{Greek}`, etc.), `\p{^...}` / `\P{^...}` negation, RE2 inline flags `(?i)`, `(?m)`, `(?s)`, `(?U)` (and negated `(?-...)` / scoped `(?flags:...)`), POSIX classes `[:...:]`, `\b`/`\B`, `\A`/`\z`. Non-RE2 PCRE backreferences and lookarounds are rejected fail-closed to guarantee linear-time ReDoS safety. |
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
| Attributes (`@attr(body)`) | Supported | Parsed into `@syntax.Attribute` and preserved by `syntax/format.mbt`. Deterministic `@tag(name[,type=string\|int\|number\|bool][,short=...])` value injection (`-t`/`--inject`, `@cuesmith.eval(..., tags~)`), file-level `@if(...)`/`@ignore()` build filtering, and module-sandboxed `@extern(embed)` + `@embed(file=..., glob=..., type=..., allowEmptyGlob)` (JSON/YAML/text/binary decoding via `ModuleFs` with traversal, symlink, nested-module, and `ModLimits` guards in `modsys/embed.mbt`) match `cue v0.12.1`. |

### 1.4 Operators, Built-ins, Packages & Tooling

| Feature | Status | Notes |
| --- | --- | --- |
| All 7 binary precedence levels | Supported | `\|`, `&`, `\|\|`, `&&`, `== != < <= > >= =~ !~`, `+ -`, `* / div mod quo rem`. `+` supports arithmetic and string/bytes concatenation (rejecting `list + list` per `cue v0.11+` / `v0.12.1` in favor of `list.Concat`); `*` supports arithmetic and string/bytes/list repetition. |
| Global built-ins (9) | Supported | `len`, `close`, `and`, `or`, `div`, `mod`, `quo`, `rem`, `matchN` — see [`docs/builtins.md`](./builtins.md). |
| Standard library packages (22) | Supported | All 22 pure CUE `v0.12.1` stdlib packages (**337/337 [100.0%] exported symbols**, **all 22/22 packages at 100%**: `strings`, `list`, `math`, `math/bits`, `struct`, `regexp`, `encoding/json`, `encoding/yaml`, `encoding/base64`, `encoding/hex`, `encoding/csv`, `net`, `time`, `strconv`, `path`, `crypto/md5`, `crypto/sha1`, `crypto/sha256`, `crypto/sha512`, `crypto/hmac`, `uuid`, `html` — see [`docs/builtins.md`](./builtins.md)), including all 5 PikeVM capture-group `regexp` functions (`FindSubmatch`, `FindAllSubmatch`, `FindNamedSubmatch`, `FindAllNamedSubmatch`, `ReplaceAll`) and full custom `list.Sort`/`list.SortStable`/`list.IsSorted` comparator structs (`{x: ..., y: ..., less: ...}` and `list.Comparer & {...}`). Non-`null` `encoding/base64` encodings fail closed with `InvalidArg` (matching `cue v0.12.1` itself). Side-effectful `tool/*` packages remain at the **Sandbox Boundary** below. |
| `package`, `cue.mod`, & multi-package imports | Supported | `modsys/` implements `cue.mod/module.cue` upward discovery, directory package aggregation (`./app`, `./multi:alpha`), `_tool.cue` exclusion, ancestor directory package inheritance, cross-package imports (including explicit aliases, quoted labels, deferred optionals, and aliased patterns), vendored `cue.mod/{pkg,gen,usr}/...` resolution, package-private `_hidden` / `_#HiddenDef` stripping, and import cycle detection (`ImportCycle`). |
| Remote modules (OCI registries) | Sandbox Boundary | Local `cue.mod/module.cue` and vendored `cue.mod/pkg/...` packages are supported offline; network registry fetches remain excluded from the pure deterministic sandbox. |
| Tooling / Workflow layer (`cue cmd`, `tool/*`) | Sandbox Boundary | Pure deterministic evaluation only; zero ambient filesystem/network/exec side effects in the evaluator (`tool/exec`, `tool/file`, `tool/http`, `tool/cli`, `tool/os` remain outside the sandbox). |
| YAML 1.2 codec (`vet_yaml`, `export_yaml`, `encoding/yaml`) | Supported | YAML 1.2 Core Schema with string mapping keys, non-string scalar keys (integers, floats, booleans, null -> stringified CUE field labels), explicit `?` scalar mapping keys & single-pair flow sequence maps, anchors/aliases (`&`/`*` with cycle and expansion-budget guards), merge keys (`<<` single/list/chained), and native multi-document streams (`---`/`...`) across `codec/yaml.mbt`, `encoding/yaml`, and CLI `vet`/`export`. Collection (`!!seq`/`!!map`) keys, alias keys, duplicate decoded keys, and non-finite `.inf`/`-.inf`/`.nan` floats fail closed cleanly. |
| Native CLI (`cuesmith`) | Supported | `eval` (with `-t`/`--inject`), `vet` (with `-d`, `--schema-format auto\|cue\|json-schema\|openapi`, `--schema-resource`, `--schema-resource-map`, `-t`/`--inject`, multi-data isolation, `--json`), `export` (with `-t`/`--inject`), `def` (with `-t`/`--inject`), comment-preserving atomic `fmt` (with `--check`), semantic-equivalence-verified `trim` (with `--diff`, `--check`, `-w`/`--write`), `import-schema` (with `--schema-resource`, `--schema-resource-map`), `export-schema`, `diff-schema` (`text`/`json`/`markdown`/`sarif`, `--fail-on-breaking`, `--old-format`/`--new-format`, `-d`, `--indent`, `-o`), `graph` (`mermaid`/`dot`/`json`), `lsp` (LSP 3.17 over `stdio`), `version`, `help`, plus directory/`cue.mod` package targets (`./app`, `./multi:alpha`) — see [`docs/cli.md`](./cli.md). |
| Redundant field trimming (`trim/`) | Supported | `trim_source`, `trim_against_schema`, `trim_sources`, `trim_package`, `unified_diff`, `@cuesmith.trim`, `@cuesmith.trim_against_schema`: subsumes-verified pruning, duplicate concrete sibling guard, conservative `#Def`/`_hidden`/`?`/`!`/`@attr`/`& {}` preservation, comment-preserving formatting, and mandatory fail-closed post-trim re-parse + re-eval equivalence self-proof. |
| Schema compatibility & SARIF (`compat/`) | Supported | `diff_schemas`, `diff_values`, `diff_packages`, `format_text`, `format_json`, `format_markdown`, `format_sarif` (SARIF 2.1.0), `SchemaFormat`, `ChangeSeverity`, `ChangeKind` (`CS001`–`CS022`), `@cuesmith.diff_schema`, `@cuesmith.diff_schema_values`: backward-compatibility invariant enforced via `@eval.subsumes_with_options` across CUE, JSON Schema, and OpenAPI 3.0/3.1 (`testdata/compat/`, `examples/schema-compat-gate/`). |

### 1.5 LSP 3.17 Language Server (`lsp/`, `cuesmith lsp`)

| Feature | Status | Notes |
| --- | --- | --- |
| JSON-RPC 2.0 `Content-Length` Transport & Lifecycle | Supported | Pure 3-target `FrameReader` / `encode_frame` + strict RFC 8259 `JsonValue` (`lsp/jsonrpc.mbt`, linear-expected object key map + `262,144` JSON node budget + `64` depth cap), unbuffered native chunk I/O (`cuesmith_read_stdin_chunk`), lifecycle enforcement (`initialize`, `initialized`, `shutdown`, `exit`), and standard error codes (`-32700`, `-32600`, `-32601`, `-32602`, `-32002`). |
| Document Sync & UTF-16 Positions | Supported | `textDocument/didOpen`, full & incremental `textDocument/didChange`, `textDocument/didSave`, `textDocument/didClose` (bounded by `64` open documents, `limits.max_source_bytes` per doc, `16 MiB` cumulative open-doc UTF-8 bytes, and `1,024` `contentChanges` per edit with fail-closed session termination on budget violation); `LineIndex` maps UTF-8 byte offsets <-> UTF-16 code units with supplementary Unicode surrogate-pair accuracy (`>= 0x10000` = 2 code units) and `\r\n`/`\n` safety; `build_overlay_fs` overlays unsaved buffers onto `cue.mod` while preserving symlink checks. |
| `textDocument/publishDiagnostics` | Supported | Live syntax, module-resolution, and lattice evaluation diagnostics mapped to exact UTF-16 ranges; re-publishes diagnostics for open sibling files in the same package and clears diagnostics on `didClose`. |
| `textDocument/hover` | Supported | Markdown hover cards with declaration constraint (`!` / `?`), evaluated lattice value, resolved default for disjunctions (`Default: \`...\``), and leading `//` doc comments. |
| `textDocument/definition` & `textDocument/references` | Supported | Local, same-package, and cross-package `cue.mod` definition jump and reference search (honoring `context.includeDeclaration`). |
| `textDocument/documentSymbol` | Supported | Hierarchical `DocumentSymbol` trees (`#Def`, `_hidden`, `let`, regular fields, nested structs) with `selectionRange` inside `range`. |
| `textDocument/completion` | Supported | Context-aware completions for all 22 stdlib packages, imported user packages, unfilled schema fields (`!` / `?`), local declarations/`let`s, and built-in types/globals. |
| `textDocument/formatting` & `textDocument/codeAction` | Supported | Comment-preserving `@syntax.format` edits (`[]` when canonical), proof-verified `"Trim redundant fields"` (`@trim`) quick-fix, and `"Format CUE document"` action. |
| `textDocument/inlayHint` | Supported | Range-filtered inline hints showing resolved defaults (`= ...`) or evaluated/constrained values (`: ...`) for computed, referenced, defaulted, or schema-constrained fields while skipping noisy plain literals. |
| Workspace symbols, rename & semantic tokens | Supported | `workspace/symbol`, two-phase `textDocument/prepareRename` + atomic cross-file `textDocument/rename` (`LspWorkspaceEdit`, decoupled `limits.max_source_bytes` per-file vs. `16 MiB` cumulative workspace budget, `512` files / `512` dirs / `2,000,000` binding work-unit cap), and `textDocument/semanticTokens/full` & `textDocument/semanticTokens/range` (fixed 12-type / 4-modifier legend, UTF-16 delta encoding with surrogate-pair safety, `MAX_SEMANTIC_TOKENS = 50000` cap) work identically in native `cuesmith lsp` and browser Web IDE. |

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
| Decimal exponent range | `DECIMAL_MIN_EXP` / `DECIMAL_MAX_EXP` | `[-100_000, 100_000]` | `eval/decimal.mbt` |
| Decimal division precision | `DECIMAL_DIV_PRECISION` | `34` sig. digits (half-away-from-zero) | `eval/decimal.mbt` |
| Decimal scale op bound | `DECIMAL_MAX_SCALE_OP` | `4096` digits (also caps `parse_decimal_literal` sig. digits and exact integer `math.Pow` `0 <= y <= 256`) | `eval/decimal.mbt` |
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

CueSmith provides two explicitly separated JSON Schema capabilities in `codec/`: **Direct Validation** (`codec/json_schema_eval.mbt`, `codec/vet.mbt`, root facade `@cuesmith.vet_json_schema`, CLI `cuesmith vet --schema-format json-schema`, supporting Draft 2020-12 `unevaluatedProperties`/`unevaluatedItems` annotation propagation) and **Lossless Static Translation** (`codec/json_schema.mbt`, root facade `@cuesmith.import_json_schema` for Draft-07 & Draft 2020-12 forward import and `@cuesmith.export_json_schema` for lossless-subset Draft 2020-12 reverse export). Rather than silently dropping unsupported validation keywords or pretending dynamic annotations can be flattened into static CUE AST, both paths are strictly **fail-closed** with exact JSON Pointer or CUE field-path `InvalidArg` diagnostics.

### 3.1 JSON Schema Direct Validation & Forward Import (`vet_json_schema`, `import_json_schema`)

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
| Boolean schemas | `true`, `false` | `_`, `_\|_` |
| Type selection | `type` (string or unique array of valid type names) | Single type emits direct CUE; omitted or multi-type schemas apply type-specific keywords **only** to matching type branches while preserving unconstrained sibling branches. `integer` lowers to `number & math.MultipleOf(1)` so JSON `1`, `1.0`, and `1e0` all pass while `1.5` and `"1"` fail. |
| Constants & enums | `const`, `enum` | Object literals inside `const`/`enum` are wrapped recursively in `close({...})` so extra keys are rejected even inside open parents. Empty `enum: []` fails closed in Draft-07 (`InvalidArg`) and lowers to `_\|_` in Draft 2020-12. |
| Numeric | `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf` | Exact base-10 `Decimal` bounds (`>=`, `<=`, `>`, `<`) and exact single-argument `math.MultipleOf(<decimal>)` with zero IEEE-754 precision loss. Rejects `multipleOf <= 0` and excessive JSON Schema exponents (`\|exp\| > 1000` per `JSON_SCHEMA_MAX_ABS_EXP`; CUE-side `Decimal` evaluation supports `\|exp\| <= 100_000`). |
| String | `minLength`, `maxLength`, `pattern` | `strings.MinRunes(n)`, `strings.MaxRunes(n)`, `=~"..."`. JSON Schema import & direct validation (`for_import = true`) validate case-sensitive ECMA-262 `/u` `\c[A-Za-z]` control escapes (`\xNN`) and `\p{...}` / `\P{...}` (`General_Category`/`gc`, lone `ASCII`/`Any`/`Assigned`, `LC`/`Cased_Letter`, `Script=`/`sc=`) into portable RE2 equivalents, failing closed on invalid ECMA-262 escapes (e.g., bare `\p{Latin}`, `\p{^L}`, `\pL`, `\p{letter}`, `\c1`), leaving CUE's own RE2 engine (`eval/regex.mbt`) and strict `export_json_schema` boundaries unchanged. |
| Object & dependencies | `properties`, `required`, `additionalProperties` (`true`/`false`/schema), `patternProperties`, `propertyNames`, `minProperties`, `maxProperties`, `dependentRequired` (2020-12), `dependentSchemas` (2020-12), `dependencies` (Draft-07) | Required keys emit `"k"!: T`, optional keys `"k"?: T`. Omitted/`true` `additionalProperties` emits `...`; `false` emits closed struct; schema `additionalProperties` excludes explicit `properties` and sibling `patternProperties` via negative regex key constraints. `propertyNames` lowers to `close({[string & pn]: _})` (propagating deferred validator constraints across pattern key matching and struct closedness). `minProperties`/`maxProperties` lower to `struct.MinFields`/`struct.MaxFields`. `dependentRequired`/`dependentSchemas` (2020-12) and `dependencies` (Draft-07 array & schema forms) lower to `matchN(1, [{trigger!: _, ...} & dep, matchN(0, [{trigger!: _, ...}])])`, triggering even when the trigger property's JSON value is `null`, rejecting cross-dialect misuse, and checking unguarded `$ref` cycles inside `dependentSchemas`. |
| Array & tuples | `items`, `prefixItems` (2020-12), array `items` + `additionalItems` (Draft-07), `minItems`, `maxItems`, `uniqueItems`, `contains`, `minContains`/`maxContains` (2020-12) | Tuples lower to exact bounded length disjunctions (`[] \| [A] \| [A, B, ...tail]`) charged against `max_disjunction_branches`. `minItems`/`maxItems` lower to `list.MinItems`/`list.MaxItems`. `uniqueItems: true` is converted only on a proven equivalent domain (number-free recursively constrained items, or vacuous uniqueness); explicit finite **scalar** `items.enum` / `items.const` with numeric values lower to exact `list.MatchN(<=1, class)` constraints. For proven unique tuples, a shape matcher avoids both the CUE v0.12.1 length-disjunction validator mismatch and independent composite-prefix provider identity leaking into equality. `contains` lowers to `list.MatchN(>=1, S)` (or `>=minContains & <=maxContains` / `>=minContains` in Draft 2020-12; `minContains`/`maxContains` are rejected fail-closed in Draft-07). |
| Combinators & conditionals | `allOf`, `anyOf`, `oneOf`, `not`, `if`, `then`, `else` | `A & B`, `matchN(>=1, [A, B, ...])` (matching official `cue v0.12.1` and safely hoisting when shadowed by a field named `matchN`), `matchN(1, [A, B, ...])` (preserving duplicate branches), `matchN(0, [A])`. Conditionals `if`/`then`/`else` (both dialects) hoist `if` into a top-level `#_Hoist_N` definition (keeping nested chains linear `O(N)`) and emit `matchN(1, [#_Hoist_N & then, matchN(0, [#_Hoist_N]) & else])`, safely avoiding `matchN` field shadowing and treating `if`-only or orphan `then`/`else` as non-constraining after schema validation. |
| References & Scopes | `$defs`, `definitions`, `$id`, local `$anchor` (2020-12) / `$id: "#anchor"` (Draft-07), `$dynamicAnchor`, `$dynamicRef` (2020-12), `$vocabulary` & custom `$schema` (2020-12), local `#/...`, embedded `$id`, built-in offline Draft-07/2020-12 meta-schemas, & caller-provided offline cross-doc `$ref` / `$dynamicRef` / custom meta-schemas (`external_resources?`) | Decodes URI `%XX` and RFC 6901 (`~1` -> `/`, `~0` -> `~`), resolves RFC 3986 embedded `$id`, caller-provided read-only `external_resources?` (with top override priority), and built-in read-only canonical Draft-07 (`http://` / `https://`) & Draft 2020-12 (`schema` + 8 `meta/*` vocabularies) meta-schemas under `EvalBudget`, resolves offline Draft 2020-12 custom `$schema` chains & executes `$vocabulary` per Core §8.1.2 (presence of recognized `core`/`applicator`/`unevaluated`/`validation`/`meta-data`/`format-annotation`/`format-assertion`/`content` enables them whether `true` or `false`, only omission disables them; missing/`false` `vocab/core`, unrecognized `true` vocabularies, non-bool values, unmapped URIs -> `InvalidArg`; cyclic `$schema` -> `CycleError`), rejects `$vocabulary` in Draft-07 fail-closed, supports guarded recursive definitions, and performs zero network / zero ambient `file:///` disk reads. |
| Annotation-based evaluation | `unevaluatedProperties`, `unevaluatedItems` (Draft 2020-12 only) | **Direct validation (`vet_json_schema` / `vet --schema-format json-schema`)** tracks per-location evaluated properties/indices with valid-only annotation propagation across `allOf`, non-short-circuiting `anyOf`, `oneOf`, `not` (zero outward leak), `if`/`then`/`else` (including `if`-only and orphan `then`/`else`), `dependentSchemas` (incl. `null` triggers), `prefixItems`/`items`/`contains` (`minContains: 0`), `propertyNames` non-marking, and cross-document/sibling `$ref`/`$dynamicRef` scopes (failing closed in Draft-07). **`import_json_schema` fails closed (`InvalidArg`)** because dynamic annotation tracking cannot be losslessly lowered to static CUE AST. |
| Annotations & Format Assertion | `title`, `description`, `default`, `examples`, `$comment`, `readOnly`, `writeOnly`, `deprecated`, `format` | Metadata annotations do not alter validation (`title`/`description` emitted as sanitized `//` comments; `default` never becomes `*default`). **Direct validation (`vet_json_schema` / `vet --schema-format json-schema`)** treats `format` as annotation-only by default (`root/format.json` `133/0/0`) and enforces **all 20 standard JSON Schema formats** (`date`, `time`, `date-time`, `duration` & `uuid` for 2020-12, `ipv4`, `ipv6`, `email`, `hostname` RFC 1123/5890, `idn-hostname` UTS #46 Non-Transitional + NFC + IDNA 2008 + RFC 5893 Bidi, `idn-email` RFC 6531, `uri`, `uri-reference`, `iri`, `iri-reference`, `uri-template`, `json-pointer`, `relative-json-pointer`, ECMA-262 `regex`, unknown pass-through) via SHA-256-verified UCD 16.0.0 tables (`codec/json_schema_idna_tables.mbt`, `codec/json_schema_idna.mbt`, `codec/json_schema_format.mbt`) when **`--format-assertion` / `assert_format=true`** OR Draft 2020-12 **`vocab/format-assertion`** (`true`/`false` per Core §8.1.2) is active (`optional/format-assertion.json` **`4/0/0`**, `d2020 optional/format` **`890/0/0`**, `d07 optional/format` **`809/0/0`** — **100.0% PASS**), while `import_json_schema` fails closed (`InvalidArg`) under `vocab/format-assertion`. |
| Content keywords | `contentEncoding`, `contentMediaType`, `contentSchema` (2020-12) | **Direct validation (`vet_json_schema` / `vet --schema-format json-schema`)**: Draft 2020-12 defaults to annotation-only behavior per §8 (`content.json` **`18/0/0`**, never decoding/rejecting instances or failing non-strings; `contentSchema` ignored unless sibling `contentMediaType` is present). Opt-in `assert_content=true` / `--content-assertion` enables strict `base64`/`base64url`/`7bit`, UTF-8, `application/json` / `+json`, and recursive `contentSchema` checking (also enabling Draft-07 `optional/content.json` **`10/0/0`** while rejecting `contentSchema` in Draft-07). **`import_json_schema` fails closed (`InvalidArg`)** because static CUE AST cannot losslessly preserve content annotations or opt-in decoding semantics. |

#### Validation Completeness vs Conversion Expressibility (Fail-Closed Boundaries)

CueSmith separates **Validation Completeness** (does a JSON Schema / OpenAPI / CUE validator accept/reject all standard instances accurately?) from **Conversion Expressibility** (can a schema or CUE type be converted losslessly into static CUE AST or Draft 2020-12 JSON Schema without altering semantics?). Whenever either guarantees cannot be met in the current stage, CueSmith fails closed with structured `InvalidArg` (or `CycleError`) diagnostics and exact JSON Pointer or CUE field paths rather than silently dropping constraints:

- **Remaining Validation-Completeness Gaps (Staged Targets — Fail Closed Today)**:
  - Unmapped external/remote `$ref` URIs beyond the built-in canonical Draft-07 / Draft 2020-12 meta-schemas when not supplied via `external_resources?`, `--schema-resource`, or `--schema-resource-map` (`0` network access and `0` ambient local `file:///` reads).
  - Draft-04 legacy boolean `exclusiveMinimum`/`exclusiveMaximum` (`InvalidArg`) and remaining cross-dialect/optional non-format exclusions (`unknownKeyword`, `refOfUnknownKeyword`, `cross-draft`, Draft-07 `dependencies-compatibility`). (All 20 standard JSON Schema `format` validators—including UCD 16.0.0 IDNA 2008 / UTS #46 `hostname`, `idn-hostname`, and `idn-email`—now pass **100.0%** in `--format-assertion` / `vocab/format-assertion` mode.)
- **Dialect Isolation & Conversion Expressibility Boundaries**:
  - Cross-dialect keyword misuse (`prefixItems`/`minContains`/`maxContains`/`$anchor`/`$dynamicAnchor`/`$dynamicRef`/`unevaluatedProperties`/`unevaluatedItems`/`contentSchema` in Draft-07; `dependencies`/`additionalItems` or Draft-07 sibling-ignoring rules in Draft 2020-12).
  - Unguarded direct/indirect self-cycles via `$ref` or `$dynamicRef` (`CycleError`).
  - **Uniqueness equality boundary:** native JSON Schema `uniqueItems` compares numbers mathematically (`1`, `1.0`, `1e0` and both signed zero spellings are equal; booleans are distinct), recursively in arrays and objects. Standard CUE `list.UniqueItems` compares typed values and distinguishes integer and decimal kinds (including within composite values). Separate compound schema providers can also affect CUE equality even for the same JSON-shaped data; reverse conversion does not guess erased source identity. A portable conversion must not silently weaken or strengthen that equality. Forward and reverse conversion now fail closed with `InvalidArg` and the `uniqueItems` path for unproven numeric, open, indirect, or independently sourced compound-prefix/alternative domains. The forward proof covers the full active constraint context, not only a local `items` node: independently refining `allOf`/reference siblings, `anyOf`/`oneOf`/`not`/conditional contexts, overlapping property patterns/schema dependencies, or an enclosing/contains matcher that may introduce another provider are declined if equivalence is not established. This applies even to primitive or finite-domain items. A clean reference and a single structural schema with only provider-neutral cardinality/annotation siblings remain supported. Reused reference definitions are checked against all active call sites, including late/transitive calls. A raw-list positive `matchN` shape constraint can prove a number-free domain from all its list patterns; direct list disjunctions with distributed uniqueness fail closed unless all alternatives have distinct fixed lengths of zero or one (a max-one limit alone does not resolve open-list ambiguity). A proven number-free closed domain or at-most-one list remains supported when the rest of the domain is representable. An at-most-one list removes the pairwise uniqueness test but not type restrictions: reverse CUE integer/integral-decimal kind restrictions (including nested/refined element schemas) may not be mapped faithfully to JSON numeric equality, so they are declined when reachable. At-most-zero lists never expose an element kind. A conversion carrying active uniqueness also requires proved portability of reachable `contains` count matchers (positive counts on an open homogeneous list may fail early against its empty prefix; closed scalar tuple and upper-only scalar controls can be supported when their full provider context is proven). Reverse export checks the selected value and reachable definitions for integral-kind restrictions in other fields, ambiguous overlapping compound disjunctions, and unproven exact-count compound `matchN` constraints. Unused definitions and excluded native validation branches do not impose these checks. `uniqueItems: false` and schemas without uniqueness are unchanged. Forward finite scalar enumeration uses standard CUE `list.MatchN` per mathematical equality class; the reverse exporter does not generally map `list.MatchN`, so this subset is not promised a round trip. Some built-in meta-schema conversions now fail closed when they contain unproven uniqueness domains, while native offline validation and supported resource fragments remain available. Use `vet_json_schema` / `cuesmith vet --schema-format json-schema` for the original JSON Schema or `cuesmith vet -d NAME` for the original CUE schema. Workflows that explicitly compile JSON Schema to CUE, including nondefault definition names or tag injection in CLI `vet`, and `diff-schema`/compatibility comparison, inherit these fail-closed conversion boundaries. Ordinary direct JSON/YAML validation with the default schema selection is unchanged.
- Static lossless CUE AST conversion (`import_json_schema` / `import-schema`) rejects Draft 2020-12 `unevaluatedProperties` / `unevaluatedItems`, `contentEncoding` / `contentMediaType` / `contentSchema`, and `vocab/format-assertion` `format` (`InvalidArg`) rather than silently dropping annotation, content, or format-assertion semantics, directing callers to `vet_json_schema` / `cuesmith vet --schema-format json-schema` (optionally with `--content-assertion` / `--format-assertion`), and enforces bounded resource limits (`\|exp\| > 1000`, excessive branching); reverse Draft 2020-12 export rejects non-lossless CUE constructs (`Bytes`, string `<`/`<=`/`>`/`>=`, unmapped stdlib validators, `propertyNames`, `list.MatchN`, non-`0\|1\|>=1` `matchN`) with explicit `InvalidArg`.

### 3.2 Reverse JSON Schema Export (`export_json_schema`)

Exports evaluated CUE values/definitions to deterministic **JSON Schema Draft 2020-12** (`"$schema": "https://json-schema.org/draft/2020-12/schema"`):

- **Supported mappings**: `Top` (`{}`), `Null`, `BoolKind`/`Bool`, `Int`/`Float`/`String`, `NumKind` bounds & `not: {enum: [...]}`, `StringKind` positive/negative regexes & exclusions, `Struct` (`properties`, `required`, `additionalProperties`, `patternProperties`), `List` (uniform `[...T]`, closed tuple `[A, B]`, open tuple `[A, ...T]`), `Disjunction` (`enum` for scalar constants / `anyOf` + `default`), `Constrained` (`strings.MinRunes`/`MaxRunes`, `list.MinItems`/`MaxItems`/`UniqueItems`, `math.MultipleOf`, `struct.MinFields`/`MaxFields`, `matchN(0|1|>=1, [...])`), AST-assisted `$defs`/`$ref` export (including recursive `#Def`), and explicit conflict `_|_` -> `false`.
- **Fail-closed export boundaries**:
  - Evaluation/runtime errors (`SyntaxError`, `UndefinedRef`, `CycleError`, `ResourceLimit`, `InvalidArg`, `InvalidOp`) always return `Err(errs)`, never `false`.
  - Non-lossless CUE constructs fail closed with `InvalidArg` and exact CUE field path: `Bytes`/`BytesKind`, lexicographic string inequality bounds (`<`/`<=`/`>`/`>=`), unmapped stdlib validators (such as `net.IPv4` or `time.Duration`), `matchN` with count other than `0`, `1`, or `>=1` (including `list.MatchN` / `contains` lowering), and non-translatable pattern key constraints (including `propertyNames` lowering) or multi-clause closedness rules.

### 3.3 OpenAPI 3.0 / 3.1 Schema Import (`codec/openapi.mbt`)

CueSmith imports `components.schemas` from OpenAPI 3.0.x (mapped to Draft-07) and 3.1.x (mapped to Draft 2020-12) JSON or YAML documents via `is_openapi_document`, `import_openapi_schemas` (`@cuesmith.import_openapi_schemas`), and `import_openapi_schema_map`:

- **Supported features**:
  - JSON (`parse_strict_json_schema`) and YAML 1.2 streams (`parse_yaml_stream_*` / `parse_yaml_node_with_budget` supporting anchors/aliases `&`/`*`, merge keys `<<`, multi-document `---`/`...` streams, non-string scalar keys, explicit `?` keys, and single-pair flow sequence maps under `EvalBudget`; duplicate decoded keys, collection `!!seq`/`!!map` keys, alias keys, alias cycles/expansion bombs, and `NaN`/`±Inf` floats fail closed).
  - OpenAPI 3.0 `nullable` (`false` stripped, `nullable: true` adds `null` to the allowed `type` branch only when `type` is explicitly specified on the same Schema Object, preserving sibling `enum`/`const`/`anyOf`/`oneOf`/`not`/`$ref` constraints per OAS 3.0.3) and OpenAPI 3.0 boolean `exclusiveMinimum` / `exclusiveMaximum` (`true` + `minimum`/`maximum` normalized to numeric Draft 2020-12 bounds; `false` stripped; `true` without base bound fails closed with `InvalidArg`).
  - Local `#/components/schemas/<Name>` `$ref` resolution (including guarded recursive definitions) and safe stripping of OpenAPI schema annotations (`example`, `xml`, `externalDocs`, `discriminator`, `x-*`).
- **Fail-closed boundaries**: Swagger `2.0` or missing/unsupported `"openapi"` version, missing `components.schemas`, external/remote/dangling `$ref`, unguarded `$ref` cycles, and all fail-closed JSON Schema boundaries above.

### 3.4 Schema Compatibility Analysis (`compat/`)

`compat/` (`diff_schemas`, `diff_values`, `diff_packages`, `format_text`, `format_json`, `format_markdown`, `format_sarif`, plus `format_*_bounded` variants and `@cuesmith.diff_schema` / `@cuesmith.diff_schema_values`) classifies evolution changes across `SchemaFormat` (`Auto`, `Cue`, `JsonSchema`, `OpenApi`) into `ChangeSeverity` (`Breaking`, `Compatible`, `Info`) and 22 `ChangeKind` variants (`CS001`–`CS022`), preserving the soundness invariant that `report.compatible` (`report.breaking_count == 0`) holds iff `@eval.subsumes_with_options(new_val, old_val, ...)` returns `Ok(true)`. Sandboxed `@embed(glob=...)` matches segments with a pre-compiled 2-row DP matcher (`O(|tokens| * |name|)`, zero backtracking) bounded by a `32`-segment depth cap and shared cumulative directory/entry/work budgets. See `testdata/compat/` and [`examples/schema-compat-gate/`](../examples/schema-compat-gate/README.md).

---

## 4. Staged Delivery, Per-Dialect Verification & Full-Compliance Roadmap

Prior **`v0.2.1` (`13ff8e5`)** served as an earlier staged deliverable; **`v0.3.0`** delivers complete core evaluation/stdlib parity against **CUE `v0.12.1`** and **100.0% root & format validation coverage for JSON Schema Draft-07 and Draft 2020-12** (verified independently per dialect against `cue v0.12.1` and `JSON-Schema-Test-Suite@55719286`), while keeping host OS/network side effects (`tool/exec`, `tool/http`, ambient registry fetches inside evaluators) outside the pure multi-target library sandbox.

### 4.1 Per-Dialect Stage Progress, Observed Counts (Pass / Fail / Unrun) & Remaining Gaps

| Standard / Dialect | Stage 1 (`v0.2.1` Baseline) | Waves 1–8 (`bbf1c55`) | Direct Validation (`v0.3.4`; `--content-assertion` / `--format-assertion` noted) | Lossless Conversion (`v0.3.4`: `import-schema` + `vet -d "#Schema"`) | Remaining Standard Gaps (Optional / Cross-Dialect) |
| --- | --- | --- | --- | --- | --- |
| **CUE `v0.12.1`** (`differential_oracle.py --mode oracle`) | **`286/286`** `common` (`312` total) | **`289/289`** `common` (`315` total) | Same engine (Waves 10–14 reached `325/325` `common` PASS; **Wave 15 / `v0.3.2`–`v0.3.4` reach `334/334` `common` PASS** with YAML scalar & explicit `?` keys, **`23/23`** `cuesmith_ext`, **`0` `known_diff`**, **`357`** total) | Same engine (**337/337 [100.0%]** pure CUE `v0.12.1` stdlib parity across **all 22/22 packages**; Wave 13 adds YAML 1.2 anchors/aliases, merge keys `<<`, and multi-document streams; Wave 14 adds sandboxed `@extern(embed)` + `@embed(...)` and converges **all 4** previously tracked `known_diff` vectors to **0**; **Wave 15 / `v0.3.2`+** adds YAML scalar/explicit `?` mapping keys, preserving signed numeric & tagged integral float lexical keys as CueSmith extensions and failing closed on `!!seq`/`!!map`/alias keys) | Non-finite YAML floats (`.inf`/`-.inf`/`.nan`), future CUE `v0.13+` (`encoding/toml`, etc.) |
| **JSON Schema Draft-07** (`tests/draft7/*.json`, 37 root / 929) | **`858 / 0 / 71`** (`P/F/U`) | `929/0/0` (Fmt `623/0/186`) | **`929 / 0 / 0`** (**100% PASS** across all 37 root files; `Optional(8)` default **`103/0/15`**, `--content-assertion` `optional/content` **`10/0/0`**; **`optional/format/*.json`** `--format-assertion` **`809 / 0 / 0`** [**100.0% PASS**, all 19/19 files!]) | **`929 / 0 / 0`** (**100% PASS** across all 37 root files; `Optional(8)` **`103/0/15`**; `content*` fail-closed `InvalidArg`) | Optional non-format `5` with content assertion (`unknownKeyword` `3`, `cross-draft` `2`) |
| **JSON Schema Draft 2020-12 Root** (`tests/draft2020-12/*.json`, 46 files / 1302) | **`939 / 0 / 363`** (`48`-file: `949/0/363`) | Direct `1302/0/0`, Import `1079/0/223` | **`1302 / 0 / 0`** (**100.0% PASS**; `48`-file **`1312 / 0 / 0`**; `format` **`133/0/0`**, `vocabulary` **`5/0/0`**, `content` **`18/0/0`**, `pattern` **`12/0/0`**, `patternProperties` **`26/0/0`**, `defs` **`2/0/0`**, `ref` **`79/0/0`**, `dynamicRef` **`44/0/0`**, `refRemote` **`31/0/0`**, `unevaluatedProperties` **`129/0/0`**, `unevaluatedItems` **`71/0/0`**, `not` **`40/0/0`**, `anchor` **`8/0/0`**) | **`1079 / 0 / 223`** (`48`-file **`1089 / 0 / 223`**; `vocabulary` **`5/0/0`**; `content*` & `unevaluated*` explicitly fail-closed `InvalidArg` — never pretending lossless) | **`0`** root unrun, **`0`** format unrun! Only non-format optional/cross-draft (`optional/cross-draft`, `unknownKeyword`, `refOfUnknownKeyword`) |
| **JSON Schema Draft 2020-12 Optional** (13 non-format files / 162; + 21 format files / 890) | **`83 / 0 / 79`** | Non-fmt `114/0/48`; Fmt `704/0/186` | Non-format **`114 / 0 / 48`** (`optional/format-assertion` **`4/0/0`**, `optional/ecmascript-regex` **`74/0/0`**, `optional/anchor` `4/0/0`, `optional/dynamicRef` `2/0/0`, `optional/id` `3/0/0`); **`optional/format/*.json`** `--format-assertion` **`890 / 0 / 0`** (**100.0% PASS**, all 21/21 files!) | Non-format **`110 / 0 / 52`** (`optional/format-assertion` **`0/0/4`** fail-closed `InvalidArg`; `optional/ecmascript-regex` **`74/0/0`**) | Cross-draft / `refOfUnknownKeyword` (`8`) / `unknownKeyword` (`3`) + Draft-07 cross-dialect isolation (`dependencies-compatibility` `36`) |

### 4.2 Target CUE & JSON Schema Compatibility Roadmap (No Excluded Required Standard Features)

| Area | Delivered in `v0.3.4` (Waves 1–15 + Large-Workspace LSP, `@embed` DP & Security Hardening) | Full-Compliance Target & Guardrails | Sandbox / Expressibility Boundary |
| --- | --- | --- | --- |
| CUE Syntax, Lattice, Comprehensions, Modules | Core syntax/fmt, AND-of-ORs closedness, `subsumes`, `trim`, `@tag`/`@if(...)`/`@ignore()`, sandboxed `@extern(embed)` + `@embed(...)`, YAML 1.2 anchors/merge/multi-doc streams & scalar/explicit `?` keys, local `cue.mod` + `:pkg` + `graph` (`334/334` `common` vs `cue v0.12.1`, **`0` `known_diff`**) | Maintain parity with `cue v0.12.1` core configuration profile, extending signed numeric YAML key ergonomics (`-5` -> `"-5"`, `!!float 42` -> `"42"`) while failing closed on `!!seq`/`!!map`/alias keys matching CUE's string-labeled struct model | Evaluator stays host-free (`tool/*`, network OCI pulls stay outside pure evaluator unless explicitly injected) |
| CUE Numeric & RE2 Regex Semantics | **34-digit half-away-from-zero** `Decimal` division (`DECIMAL_DIV_PRECISION = 34`, `\|exp\| <= 100_000`), `math.MultipleOf` GCD exactness; **RE2 NFA + UCD 16.0.0** supporting `(?i)`/`(?m)`/`(?s)`/**`(?U)`** and negated/scoped forms | Full parity with Go CUE `Decimal` rounding/division (`1/3`, `±2000000000000000000000000000000001 / 2` verified) and full linear-time RE2 flag set | Anti-DoS budgets (`DECIMAL_MAX_SCALE_OP`, `EvalLimits`); PCRE lookarounds/backreferences rejected to keep NFA `O(states * chars)` |
| JSON Schema Direct Validation & Forward Import | Dialect-strict **Draft-07** (`929/0/0` both paths) & **Draft 2020-12** (**`1302/0/0`** root direct), built-in offline canonical Draft-07 & Draft 2020-12 meta-schemas, **offline custom `$schema` & Core §8.1.2 `$vocabulary` execution** (`vocabulary.json` **`5/0/0`** both paths; **`optional/format-assertion.json` `4/0/0`** Direct), **all 20 standard format validators** incl. SHA-256-verified **UCD 16.0.0 IDNA 2008 / UTS #46** (`hostname`, `idn-hostname`, `idn-email` — **`d2020 optional/format 890/0/0`**, **`d07 optional/format 809/0/0`**), embedded **`$id`**, local **`$anchor`**, cross-doc **`$ref`** & **`$dynamicAnchor`/`$dynamicRef`** via explicit caller-provided read-only **`external_resources?` / `--schema-resource` / `--schema-resource-map`**, full Draft 2020-12 **`unevaluatedProperties` / `unevaluatedItems`** annotation tracking & **`contentEncoding` / `contentMediaType` / `contentSchema`** (annotation-only default + opt-in **`--content-assertion`** / `assert_content=true`) in **Direct Validation (`vet --schema-format json-schema`)**, `dependentRequired`/`dependentSchemas`/`dependencies`, `if`/`then`/`else`, `propertyNames`, `contains`/`minContains`/`maxContains`, exact `Decimal`, and ECMA-262 `/u` regex lowering (`\p{...}`, `\P{...}`, `\c[A-Za-z]`, `optional/ecmascript-regex` `74/0/0` in both dialects) | **100.0% reached across Draft-07 Root (`929/0/0`), Draft 2020-12 Root (`1302/0/0`), Draft 2020-12 `optional/format` (`890/0/0`), Draft-07 `optional/format` (`809/0/0`), and `optional/format-assertion` (`4/0/0`)**; future waves can tackle `non-bmp-regex` surrogate-pair details while maintaining 100% pure CUE `v0.12.1` stdlib parity without relaxing validation | **Security & Expressibility Boundary**: zero network and zero ambient `file:///` local file reads (unmapped external URIs & custom `$schema` beyond built-in official meta-schemas fail closed `InvalidArg`; missing/`false` `vocab/core` & unrecognized `true` vocabularies fail closed `InvalidArg`; cyclic `$schema` fails closed `CycleError`); `import_json_schema` explicitly rejects `unevaluated*`, `content*`, and `vocab/format-assertion` with `InvalidArg` rather than silently losing dynamic or assertion semantics |
| Reverse Export (`Draft 2020-12`) & OpenAPI (`3.0`/`3.1`) | Lossless CUE subset -> Draft 2020-12 export (`export_json_schema`); OpenAPI 3.0/3.1 JSON/YAML `components.schemas` import-only & `compat/` SARIF/Markdown diff | Expand lossless mapping rules while keeping explicit `InvalidArg` on genuinely unrepresentable CUE constructs (`Bytes`, arbitrary string inequalities, non-`0\|1\|>=1` `matchN`) | Never silently drops unrepresentable CUE constraints during reverse export |
| Stdlib (`builtins/`) & LSP (`lsp/`) | **9 globals + all 22 pure CUE `v0.12.1` stdlib packages** (**337/337 [100.0%] symbols**, **all 22/22 packages at 100%**, incl. PikeVM capture-group `regexp` functions & custom `list` comparator structs); pure 3-target LSP 3.17 (**11** feature groups incl. `workspace/symbol`, `prepareRename`/`rename`, and `semanticTokens/full` & `range`, plus 22-package / 337-symbol stdlib hover/completion incl. `uuid.ns.*` / `uuid.variants.*` and all 11 `regexp` functions) | Future CUE `v0.13+` pure packages & optional LSP extensions | Side-effectful `tool/exec`, `tool/file`, `tool/http` remain at the **Sandbox Boundary** |

### 4.3 Verified Case Studies (Reproducible CLI Output)

#### Case 1: High-Precision Numeric Conflict & Exact Decimal Validation (`cuesmith export`)

Because `eval/` evaluates non-integral numeric literals as normalized arbitrary-precision base-10 `Decimal` (`eval/decimal.mbt`) rather than 64-bit IEEE-754 `Double`, decimal differences beyond 53 bits or 17 decimal digits never silently round together, and decimal arithmetic (`0.1 + 0.2`) and `math.MultipleOf(0.01)` are exact:

```cue
// c1_conflict.cue — fails closed with exact ValueConflict
a: 1.00000000000000001 & 1.00000000000000002
b: 9007199254740993.0 & 9007199254740992.0
```

```text
$ cuesmith export c1_conflict.cue   # exit code 1
c1_conflict.cue: a: conflicting values 1.00000000000000001 and 1.00000000000000002
c1_conflict.cue: b: conflicting values 9007199254740992.0 and 9007199254740993.0
```

```cue
// c1_exact.cue — exact decimal arithmetic, 34-digit half-away-from-zero division, and multipleOf
import "math"

sum_exact: 0.1 + 0.2
sum_eq:    (0.1 + 0.2) == 0.3
div_34:    1 / 3
pos_half:  2000000000000000000000000000000001 / 2
neg_half:  -2000000000000000000000000000000001 / 2
mult_ok:   math.MultipleOf(0.01) & 10000000000000000.01
```

```json
$ cuesmith export c1_exact.cue   # exit code 0
{
  "div_34": 0.3333333333333333333333333333333333,
  "mult_ok": 10000000000000000.01,
  "neg_half": -1000000000000000000000000000000001.0,
  "pos_half": 1000000000000000000000000000000001.0,
  "sum_eq": true,
  "sum_exact": 0.3
}
```

And testing a non-multiple at 20 decimal digits (`math.MultipleOf(0.01) & 10000000000000000.005`) exits `1` with:
`math.MultipleOf: 10000000000000000.005 is not a multiple of 0.01`.

#### Case 2: Dependent-Field & Conditional JSON Schema Conversion and Validation (`cuesmith import-schema` + `cuesmith vet`)

Given Draft 2020-12 schema `payment.schema.json` combining `dependentRequired` and `if`/`then`/`else`:

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "type": "object",
  "properties": {
    "country": { "type": "string" },
    "postal_code": { "type": "string" },
    "credit_card": { "type": ["string", "null"] },
    "billing_address": { "type": "string" }
  },
  "required": ["country", "postal_code"],
  "dependentRequired": {
    "credit_card": ["billing_address"]
  },
  "if": { "properties": { "country": { "const": "US" } } },
  "then": { "properties": { "postal_code": { "pattern": "^[0-9]{5}$" } } },
  "else": { "properties": { "postal_code": { "pattern": "^[A-Z][0-9][A-Z]$" } } }
}
```

`cuesmith import-schema -d "#Payment" payment.schema.json -o payment.cue` compiles deterministically to:

```cue
#Payment: {
	billing_address?: string
	country!: string
	credit_card?: null | string
	postal_code!: string
	...
} & matchN(1, [
	{
		billing_address!: _
		credit_card!: _
		...
	},
	matchN(0, [
		{
			credit_card!: _
			...
		},
	]),
]) & matchN(1, [
	#_Hoist_1 & (null | bool | number | string | [...] | {
		postal_code?: null | bool | number | string & =~"^[0-9]{5}$" | [...] | {
			...
		}
		...
	}),
	matchN(0, [#_Hoist_1]) & (null | bool | number | string | [...] | {
		postal_code?: null | bool | number | string & =~"^[A-Z][0-9][A-Z]$" | [...] | {
			...
		}
		...
	}),
])
#_Hoist_1: null | bool | number | string | [...] | {
	country?: "US"
	...
}
```

Validation behavior (`cuesmith vet -d "#Payment" payment.cue <payload.json>`):

| Payload | Result | Verified Behavior |
| --- | --- | --- |
| `{"country":"US","postal_code":"94043","credit_card":"4111","billing_address":"1 Main St"}` | Pass (exit `0`) | Matches `if` -> `then` (`^[0-9]{5}$`) and satisfies `billing_address` required by `credit_card`. |
| `{"country":"CA","postal_code":"K1A"}` | Pass (exit `0`) | Fails `if` -> matches `else` (`^[A-Z][0-9][A-Z]$`); `credit_card` absent so `dependentRequired` passes. |
| `{"country":"US","postal_code":"94043","credit_card":null}` | Fail (exit `1`) | `matchN: matched 0 pattern(s), expected 1` — `null`-valued `credit_card` is present and still requires `billing_address`. |
| `{"country":"CA","postal_code":"94043"}` | Fail (exit `1`) | `matchN: matched 0 pattern(s), expected 1` — non-US country routes to `else`, rejecting 5-digit US zip code. |

Direct dependent-schema examples (`cuesmith vet --schema-format json-schema`):

- Draft 2020-12 `dependentSchemas` (`{"$schema":"https://json-schema.org/draft/2020-12/schema","dependentSchemas":{"card":{"properties":{"cvv":{"type":"integer"}},"required":["cvv"]}}}`): `{"card":null,"cvv":123}` -> exit `0`; `{"other":1}` -> exit `0`; `{"card":null}` and `{"card":null,"cvv":"abc"}` -> both exit `1` (`matchN: matched 0 pattern(s), expected 1`).
- Draft-07 `dependencies` (`{"$schema":"http://json-schema.org/draft-07/schema#","dependencies":{"token":["secret"],"mode":{"properties":{"level":{"type":"integer","minimum":1}},"required":["level"]}}}`): `{"token":null,"secret":"s","mode":true,"level":2}` -> exit `0`; `{"token":null}` and `{"mode":null,"level":0}` -> both exit `1` (`matchN: matched 0 pattern(s), expected 1`).

---

## 5. Differential Oracle & Known Version Diffs (`testdata/oracle/`)

CueSmith's differential oracle suite (`scripts/differential_oracle.py`, `testdata/oracle/01_scalars_bounds.json` through `10_trim.json`) contains **357** structured test vectors (**`334`** `common` vectors verified for direct equivalence against pinned official **`cue v0.12.1`**, including 34-digit half-away-from-zero division `1/3` / `±2000000000000000000000000000000001 / 2`, RE2 `(?U)`/`(?-U)`/`(?U:...)` flags, all 22 Wave 10–12 pure CUE `v0.12.1` stdlib packages at **337/337 [100.0%]** symbol parity, custom `list` comparators, `@if(...)`/`@ignore()` build attributes, Wave 13 YAML 1.2 anchors/aliases, merge keys `<<`, and multi-document stream parity, Wave 14 sandboxed `@extern(embed)` + `@embed(...)` plus full convergence of all 4 previously tracked `known_diff` vectors, and Wave 15 YAML 1.2 non-string scalar keys & explicit `?` complex mapping keys, **`23`** `cuesmith_ext` self-contracts, and **`0`** remaining `known_diff` divergences):

| Scope | Count | Purpose |
| --- | ---: | --- |
| `common` | 334 | Direct semantic equivalence against `cue v0.12.1` (`export` JSON equality, 34-digit half-away-from-zero `Decimal` / `math.MultipleOf` / RE2 `(?U)` inline flags / dependent-schema `vet` parity, all 22 pure stdlib packages at **`337/337` (100.0%)** parity, custom `list` comparators, `@if(...)`/`@ignore()` build attributes, Wave 13 YAML 1.2 anchors/aliases/merge keys/multi-document streams, Wave 14 sandboxed `@embed` + 100% convergence of `list+list`, self-referential comprehensions, `yaml.Marshal` newline, and unqualified multi-pkg ambiguity, Wave 15 YAML non-string scalar keys & explicit `?` complex keys, `v0.3.4` **`704`/`704`/`732`/`707`** 4-target local `wasm`/`wasm-gc`/`js`/`native` unit tests pass, bare imported package references, `fmt` idempotence & comment/semantic preservation, `cue.mod` multi-package workflows, and `trim` equivalence & sibling/annotation/comment preservation). |
| `cuesmith_ext` | 23 | CueSmith-specific CLI and module contracts (`vet --json` raw segment path arrays, `fmt --check`, `trim --check`/`--diff`/stdin/error guardrails, strict exit code `2` flag/stdin/missing-file checks, vendored `cue.mod/pkg` & fail-closed YAML/module diagnostics). |
| `known_diff` | 0 | Zero remaining tracked behavioral differences vs `cue v0.12.1` (all 4 prior Wave 1–13 `known_diff` vectors converged in Wave 14). |
| **Total** | **357** | **357/357** pass offline self-checks (`--mode self`); **`334/334`** `common` vectors match official `cue v0.12.1` identically in `--mode oracle`, with **`23/23`** `cuesmith_ext` self-contracts and **`0`** `known_diff` divergences. |

### Documented Known Version Diffs

All **4** previously tracked `known_diff` differences vs `cue v0.12.1` were converged to **0** in Wave 14 (`325/325` `common` PASS):

- `s02_list_add_legacy_diff` (`02_lattice_unify.json`): `[1, 2] + [3]` now fails closed with `InvalidOp` (`"addition of lists is superseded by list.Concat"`), matching `cue v0.11+` / `v0.12.1`.
- `s05_cycle_comp_self_err` (`05_comprehensions_cycles.json`): self-referential comprehensions (`x: {for k, v in x {(k): v}}`) now match `cue v0.12.1` snapshot/empty convergence (`{}`), while still rejecting brand-new fields introduced inside the loop and mutual comprehension cycles as `CycleError`.
- `s06_yaml_marshal_trailing_newline_diff` (`06_builtins_stdlib.json`): `encoding/yaml.Marshal` now appends a trailing `\n` (`"a: 1\n"`), matching `cue v0.12.1` (while low-level `@codec.export_yaml` keeps canonical document output unchanged).
- `s09_dir_basename_disambiguates_multi_pkg` (`09_modsys_packages.json`): unqualified multi-package directory targets (`./alpha` containing both `package alpha` and `package beta`) now fail closed with `AmbiguousPackage` unless qualified as `./alpha:alpha`, matching `cue v0.12.1`.
