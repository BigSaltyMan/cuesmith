# CueSmith Architecture Guide

This guide describes the internal architecture of **CueSmith (`BigSaltyMan/cuesmith`)**: package layering, the value lattice representation, AND-of-ORs closedness propagation, disjunction distribution and default resolution, two-phase comprehension evaluation, cycle detection, the linear-time RE2-style NFA + Unicode 16.0.0 regex engine, the layered pure-MoonBit CLI + thin native C11 I/O shim, JSON Schema forward import (Draft-07/2020-12), lossless-subset Draft 2020-12 reverse export, and OpenAPI 3.0/3.1 import (`codec/`), the sandboxed `cue.mod` module system & dependency graph (`modsys/`), lattice subsumption + equivalence-verified trimming (`eval/subsumes.mbt`, `trim/`), lattice-backed schema compatibility, Markdown PR summary & SARIF 2.1.0 analysis (`compat/`), and the pure 3-target LSP 3.17 language server (`lsp/`).

---

## 1. Repository Package Layering

CueSmith is structured as a strict, acyclic dependency DAG with **zero external library dependencies** beyond `moonbitlang/core`. All **10** core library packages (`BigSaltyMan/cuesmith`, `syntax`, `eval`, `codec`, `builtins`, `modsys`, `trim`, `compat`, `lsp`, `cli`) expose locked `.mbti` interfaces and compile and pass identical test suites across `wasm-gc`, `js`, and `native`.

```mermaid
flowchart TD
    syntax["syntax\n(lexer, AST, parser, comment-preserving fmt)"]
    eval["eval\n(lattice Value, bounds, unify, disjunction,\nsubsumes, comprehensions, RE2 NFA + UCD 16.0.0, limits)"]
    codec["codec\n(concreteness, strict JSON, YAML 1.2,\nJSON Schema Draft-07/2020-12, OpenAPI 3.0/3.1, format_value)"]
    builtins["builtins\n(unified registry + 22 stdlib packages)"]
    modsys["modsys\n(ModuleFs, MemoryFs, cue.mod discovery,\nDFS package graph, dep graph Mermaid/DOT/JSON, symlink guards)"]
    trim["trim\n(subsumes-backed redundant field pruning,\nequivalence self-proof, unified_diff)"]
    compat["compat\n(subsumes-backed schema diff,\nCUE / JSON Schema / OpenAPI, text/JSON/Markdown/SARIF 2.1.0)"]
    lsp["lsp\n(pure 3-target LSP 3.17 engine:\nposition, jsonrpc, analysis, server)"]
    root["BigSaltyMan/cuesmith\n(root facade: cuesmith.mbt)"]
    cli["cli\n(pure 3-target CLI dispatcher + CliIo / LspStdio)"]
    cmd_cli["cmd/cuesmith\n(native executable + io_native.c C11 shim)"]
    cmd_studio["cmd/studio\n(browser JS/ESM 13-export studio bridge)"]

    eval --> syntax
    codec --> eval
    codec --> syntax
    builtins --> eval
    builtins --> codec
    builtins --> syntax
    modsys --> builtins
    modsys --> eval
    modsys --> syntax
    trim --> modsys
    trim --> builtins
    trim --> eval
    trim --> syntax
    compat --> modsys
    compat --> codec
    compat --> builtins
    compat --> eval
    compat --> syntax
    lsp --> trim
    lsp --> modsys
    lsp --> builtins
    lsp --> codec
    lsp --> eval
    lsp --> syntax
    root --> compat
    root --> trim
    root --> modsys
    root --> syntax
    root --> eval
    root --> codec
    root --> builtins
    cli --> lsp
    cli --> compat
    cli --> root
    cli --> trim
    cli --> modsys
    cli --> builtins
    cli --> codec
    cli --> eval
    cli --> syntax
    cmd_cli --> cli
    cmd_studio --> lsp
    cmd_studio --> compat
    cmd_studio --> trim
    cmd_studio --> modsys
    cmd_studio --> root
```

```text
                       ┌────────────────────┐     ┌────────────────────────┐
                       │    cmd/cuesmith    │     │       cmd/studio       │
                       │ (native + C11 I/O) │     │  (browser JS/ESM, 13)  │
                       └─────────┬──────────┘     └──────┬──────────┬──────┘
                                 │                       │          │
                       ┌─────────▼──────────┐            │          │
                       │        cli         │            │          │
                       │ (pure 3-target CLI)│            │          │
                       └────┬──────────┬────┘            │          │
                            │          │                 │          │
                       ┌────▼────┐ ┌───▼─────────────────▼──────────▼───────┐
                       │   lsp   │ │     BigSaltyMan/cuesmith (facade)      │
                       │(LSP3.17)│ │ compat + trim + modsys + codec + ...   │
                       └──┬─┬─┬──┘ └──┬──────┬──────┬──────────┬────────────┘
                          │ │ │       │      │      │          │
                          │ │ │       │  ┌───▼──────▼───┐  ┌───▼──────┐
                          │ │ │       │  │     trim     │  │  compat  │
                          │ │ │       │  │ (self-proof) │  │ (SARIF)  │
                          │ │ │       │  └───┬───┬──────┘  └─┬───┬────┘
                          │ │ │       │      │   │           │   │
                          │ │ └───────┼──────┼─┐ │           │   │
                          │ │         │      │ │▼───────────▼─┐  │
                          │ └─────────┼──────┼─┤    modsys     │ │
                          │           │      │ │  (cue.mod)    │ │
                          │           │      │ └──┬───┬───┬────┘ │
                          │           │      │    │   │ ┌─▼──────▼───┐
                          │           │      │    │   │ │  builtins  │
                          │           │      │    │   │ │(22 stdlib) │
                          │           │      │    │   │ └─┬──┬───┬───┘
                          │           │      │    │   │   │  │   │
                          │           │      │    │   │   │ ┌▼───▼──────┐
                          │           │      │    │   │   │ │   codec   │
                          │           │      │    │   │   │ │JSON/YAML/ │
                          │           │      │    │   │   │ │Schema/OA  │
                          │           │      │    │   │   │ └─┬───────┬─┘
                          │           │      │ ┌──▼───▼───▼───▼┐      │
                          │           │      │ │     eval      │      │
                          │           │      │ │ (lattice+sub) │      │
                          │           │      │ └──────┬────────┘      │
                       ┌──▼───────────▼──────▼────────▼───────────────▼────┐
                       │                      syntax                       │
                       │     lexer · token · ast · parser · formatter      │
                       └───────────────────────────────────────────────────┘
```

**Why `eval` does not import `builtins`**: `eval` exposes callback hooks on `@eval.EvalConfig` (`pkg_resolver`, `pkg_value_resolver`, `validator_resolver`). This breaks any dependency cycle while allowing `builtins` (specifically `encoding/json` and `encoding/yaml`) to reuse `@codec` parsers/serializers directly, and lets embedders supply custom or sandboxed standard library subsets.

---

## 2. Value Lattice Representation (`eval/value.mbt`, `eval/bounds.mbt`)

Every CUE expression evaluates to a canonical `@eval.Value` forming a bounded meet-semilattice with Top (`_`) as identity and Bottom (`_|_`) as annihilator:

```moonbit
pub(all) enum Value {
  Top
  Bottom(Array[CueError])
  Null
  BoolKind
  Bool(Bool)
  NumKind(NumBounds)
  Int(BigInt)
  Float(Decimal)
  StringKind(StringBounds, RegexConstraints)
  String(String)
  BytesKind(BytesBounds)
  Bytes(Bytes)
  Struct(StructValue)
  List(ListValue)
  Disjunction(DisjunctionValue)
  Constrained(Value, Array[ValidatorConstraint])
}
```

### Key Design Properties

1. **Exact Arbitrary-Precision Numeric Representation (`eval/decimal.mbt`)**:
   - Concrete integers use arbitrary-precision `BigInt`; floats use normalized arbitrary-precision base-10 `Decimal { coeff: BigInt, exp: Int32 }` (`Value::decimal` / `Value::float` reject `NaN`/`±Inf`, normalize `-0.0` to `0.0`, bound exponents to `[DECIMAL_MIN_EXP, DECIMAL_MAX_EXP]` = `[-100_000, 100_000]` and scale ops to `DECIMAL_MAX_SCALE_OP = 4096`, and round `/` half-away-from-zero at `DECIMAL_DIV_PRECISION = 34` significant digits aligned with `cue v0.12.1`).
   - `NumBounds` tracks `(kind: Number | Int | Float, lower, upper, excluded)` and performs O(1)-magnitude cross-type comparison (`compare_num(Int, Float)`) without allocating `pow10`, plus exact integer tightening (`Decimal::{floor, ceil}`), so `int & >1.00000000000000001 & <1.99999999999999999` immediately simplifies to `Bottom(BoundsConflict)`.
2. **Canonical Structural Ordering (`write_value_key`)**:
   - Struct fields are normalized in deterministic `(IdentKind, name)` order; patterns, closedness rules, disjunction branches, and errors are sorted and deduplicated via canonical keys (`StructValue::normalized`, `dedup_sorted_errors`).
   - This makes unification (`&`) structurally commutative, associative, and idempotent without depending on declaration order.
3. **Structured Multi-Error Diagnostics (`CueError`)**:
   - `Bottom(Array[CueError])` carries 14 typed `CueErrorKind` variants (`SyntaxError`, `TypeConflict`, `ValueConflict`, `BoundsConflict`, `RegexConflict`, `FieldNotAllowed`, `MissingRequired`, `Incomplete`, `AmbiguousDefault`, `CycleError`, `UndefinedRef`, `InvalidOp`, `ResourceLimit`, `InvalidArg`), raw path segment arrays (`Array[String]`), and optional `@syntax.Span`.
   - `collect_errors` walks the value tree **iteratively** with an explicit `CollectFrame` stack (`Visit`, `PushSeg`, `PopSeg`) so deep error trees cannot overflow the call stack.
   - `ResourceLimit` errors always take priority and short-circuit immediately across unification, disjunctions, comprehensions, and builtins.
4. **Deferred Validator Constraints (`Constrained`)**:
   - `ValidatorConstraint::MatchN(count_constraint, patterns)` and `ValidatorConstraint::Builtin(pkg, name, args)` attach to a base lattice value (`Top`, `StringKind`, `NumKind`, open `List`, open `Struct`, etc.).
   - Unifying two `Constrained` values meets their base values and unions their constraint arrays; determined checks run in `validate_determined_constraints`, while full concrete checks run in `resolve_default` and `codec/check_concrete`.

---

## 3. AND-of-ORs Closedness Propagation (`eval/value.mbt`, `eval/unify.mbt`, `eval/eval.mbt`)

CUE's struct closedness semantics distinguish between **conjoining** two closed structs (`#A & #B`, where a field must be permitted by **both** `#A` **and** `#B`) and **embedding** structs inside a closed definition (`#C: { #A, #B, c: int }`, where a field is permitted if allowed by `#A` **or** `#B` **or** `#C`'s own literal fields).

CueSmith models this directly as a conjunction (AND) of disjunctions (OR) on every `StructValue`:

```moonbit
pub(all) struct AllowedSet {
  fields : Array[String]    // sorted, deduplicated literal regular field names
  patterns : Array[Value]   // key constraints from pattern fields [pat]: T
  allow_all : Bool          // true when struct has explicit `...`
}

pub(all) struct StructValue {
  fields : Array[StructField]
  patterns : Array[PatternConstraint]
  closed_rules : Array[AllowedSet]  // AND across every AllowedSet; OR within each AllowedSet
  allow_ellipsis : Bool
  deferred_ids : Array[Int32]
}
```

- **Closing (`#Def` / `close(...)`)**: `close_value` recursively walks regular fields, lists, disjunctions, pattern values, and constrained values. On every `Struct` without `allow_ellipsis`, it appends `s.allowed_set_from_literal()` to `closed_rules`. Definitions (`#Def`) and hidden fields (`_x`) are exempt.
- **Unification (`&`, `unify_structs`)**: Concatenates `a.closed_rules` and `b.closed_rules` (AND of rules) and sets `allow_ellipsis = a.allow_ellipsis && b.allow_ellipsis`.
- **Embedding (`combine_closed_rules_or`)**: When combining an embedded closed struct with sibling declarations/embeddings inside a struct literal, CueSmith distributes OR across the AND-of-ORs clauses (`(R1 ∧ R2) ∨ S = (R1 ∨ S) ∧ (R2 ∨ S)`), checking the product against `budget.limits().max_disjunction_branches` before allocating.
- **Enforcement (`check_struct_closedness`)**: Every regular non-optional field `f.name` must satisfy **every** `AllowedSet` in `closed_rules` — checked in `O(log N)` via binary search (`sorted_strings_contain`) over `rule.fields`, falling back to `key_matches(pat_key, f.name)` for pattern constraints. Rejected fields emit `FieldNotAllowed` prefixed with `f.name`.

---

## 4. Disjunction Distribution & Default Resolution (`eval/disjunction.mbt`)

Disjunctions track both their surviving branches and whether any marked default (`*`) was present and subsequently eliminated by conflict:

```moonbit
pub(all) struct Disjunct {
  value : Value
  is_default : Bool
}

pub(all) struct DisjunctionValue {
  items : Array[Disjunct]
  default_eliminated : Bool
}
```

1. **Normalization (`make_disjunction_with_flag`)**:
   - Flattens nested disjunctions (propagating outer `*` down only when an inner disjunction has no defaults of its own).
   - Discards `Bottom` branches (immediately propagating any `ResourceLimit`, and merging all branch errors if zero branches survive).
   - Deduplicates structurally identical branches by `value_sort_key_checked`, OR-ing their `is_default` flags, and sorts branches canonically.
   - Tracks `default_eliminated = had_default && !has_any_default(surviving)` so a single surviving non-default branch does **not** silently behave as if it had never lost a default during further distribution.
2. **Distributive Unification (`unify_disjunction`)**:
   - Computes `(A | B) & C = (A & C) | (B & C)` with an upfront `left.length() * right.length() <= max_disjunction_branches` overflow-safe check (`right > limit / left`).
   - Preserves CUE's exact default algebra `default(D1 & D2) = default(D1) & default(D2)`: a Cartesian product branch `(l, r)` is marked default iff `any_def && (!left_has_def || l.is_default) && (!right_has_def || r.is_default)`.
3. **Default Resolution (`resolve_default`)**:
   - Before discarding any non-default branch, runs iterative `scan_resource_limit` over **all** branches so a `ResourceLimit` hidden inside a non-default branch can never be silently dropped.
   - Evaluates concrete validator constraints (`validate_matchn_value`) on candidate branches so validator-failing default branches are pruned cleanly.
   - Resolves to the unique surviving marked default; if two or more distinct marked defaults survive, returns `Bottom(AmbiguousDefault)`; if no marked defaults survive, retains the resolved disjunction.

---

## 5. Comprehension Two-Phase Evaluation (`eval/comprehension.mbt`, `eval/eval.mbt`)

Because CUE struct fields can reference fields emitted by sibling comprehensions — and comprehensions can iterate over sibling fields or fields emitted by *other* comprehensions — `Evaluator::eval_struct_decls_raw` evaluates struct bodies in two phases:

1. **Phase 1 — Discovery & Fixpoint Comprehension Expansion**:
   - `register_decls_scoped` registers all static fields, `let` bindings, aliases, and embeddings into the struct's `Scope` (desugaring chained labels `a: b: v`).
   - If sibling declarations coexist with AST disjunction embeddings, `collect_ast_disj_embeds` distributes pinned embed branches first (`build_embed_pin_combinations`) so comprehension guards and sibling lookups see the exact per-branch environment.
   - `expand_struct_comprehensions_multi` runs a bounded fixpoint worklist (`PendingCompWork`):
     - Evaluates `for` (iterating regular normal struct fields or list elements), `if` (requiring concrete `Bool`), and `let` clauses in chained child scopes.
     - Emits discovered fields, dynamic labels, patterns, and embeddings directly into `field_scope` and `scoped_decls`.
     - Whenever a clause encounters a retryable `UndefinedRef` or `Incomplete` error, it is pushed onto `next_deferred`.
     - Whenever any pass emits new declarations or extends an existing `FieldGroup`, `reset_evaluated_scope_states` invalidates cached `Evaluated(_)` states on affected scopes and re-runs deferred comprehensions until either all resolve or a pass makes zero progress (at which point remaining errors are reported).
2. **Phase 2 — Field Unification, Pattern Instantiation & Closedness**:
   - Evaluates embeddings, static/dynamic fields, and pattern constraints in the complete discovered scope.
   - Registers deferred optional field templates (`deferred_opt_templates`) and aliased raw patterns (`aliased_raw_patterns`) by integer `deferred_ids` on `StructValue` so subsequent `&` unifications (`unify_with_deferred`) lazily instantiate optional defaults and `[K=pat]: expr` templates when concrete fields arrive.
   - Applies pattern constraints to matching regular fields and runs `check_struct_closedness`.

List comprehensions (`eval_list_comp_clauses`) follow the same chained `for`/`if`/`let` scope machinery directly into a concrete `ListValue`, charging every emitted element against `max_eval_steps` and `max_output_bytes`.

---

## 6. Cycle Detection (`eval/eval.mbt`)

Every lazy binding in a `Scope` (`FieldGroup`, `LetBinding`, `AliasBinding`, `EmbedEntry`) carries a 3-state memoization machine:

```moonbit
priv enum EvalState {
  Unstarted
  Evaluating
  Evaluated(Value, Array[CueError]?)
}
```

In addition, `Evaluator` maintains:
- `active_keys : Array[(Int, String)]` — stack of currently evaluating `(scope_id, key)` pairs tagged by namespace (`R:` regular field, `D:` definition, `H:` hidden field, `HD:` hidden def, `E:` embed, `C:` comprehension).
- `min_cycle_depth : Int` — lowest stack index targeted by a detected cycle during the current evaluation subtree.

When evaluation re-enters an active `(scope_id, key)`:
1. `enter_active` / `record_cycle_target` updates `min_cycle_depth` and immediately returns `Bottom(CycleError)`.
2. As the call stack unwinds, any intermediate node at depth `my_depth` where `min_cycle_depth >= 0 && min_cycle_depth < my_depth` (`hit_outer_cycle`) resets its `EvalState` back to `Unstarted` instead of memoizing a poisoned `CycleError`. This ensures that sibling evaluations referencing that intermediate node from outside the cycle still succeed cleanly.
3. All recursive evaluation paths also consume `EvalBudget` steps and `enter_depth` / `leave_depth`, guaranteeing bounded termination on pathological inputs.

---

## 7. RE2-Style NFA & Unicode 16.0.0 Regex Engine (`eval/regex.mbt`, `eval/regex_unicode.mbt`)

Regular expressions (`=~`, `!~`, `regexp.Match`, `regexp.Find`, `regexp.FindSubmatch`, `regexp.FindAllSubmatch`, `regexp.FindNamedSubmatch`, `regexp.FindAllNamedSubmatch`, `regexp.ReplaceAll`, `regexp.Valid`) are compiled and executed in pure MoonBit with **zero backtracking** (using Thompson NFA and PikeVM submatch simulation):

- **Thompson NFA Architecture**:
  - Patterns parse into a compact regex AST supporting literals, `.`, character classes `[...]` / `[^...]`, POSIX classes `[:alnum:]`..`[:xdigit:]`, Unicode properties `\p{...}` / `\P{...}` (including `\p{^...}` / `\P{^...}`), RE2 inline flags `(?i)`, `(?m)`, `(?s)`, `(?U)` (including negated `(?-...)` and scoped `(?flags:...)`; non-RE2 backreferences and lookarounds fail closed), anchors `^`, `$`, `\A`, `\z`, `\b`, `\B`, alternation `|`, non-capturing/capturing groups, and greedy/lazy quantifiers `*`, `+`, `?`, `{m}`, `{m,}`, `{m,n}`.
  - Compiled into a flat array of `NfaState` (`Match(Matcher, Int32)`, `Assert(AnchorKind, Int32)`, `Split(Int32, Int32)`, `Save(Int32, Int32)`, `Accept`).
  - Simulation advances the active state set one Unicode scalar value at a time in strict `O(states * chars)` time, completely eliminating exponential ReDoS backtracking on patterns like `(a+)+b`.
  - Bounded at compile time by `MAX_PATTERN_CHARS = 4096`, `MAX_NFA_STATES = 4096`, `MAX_REPEAT_COUNT = 1000`, `MAX_GROUP_DEPTH = 64`, `MAX_COMPILE_OPS = 16384`, `MAX_CAPTURE_GROUPS = 64`, and charged against `EvalBudget` at runtime (`*_with_budget`).
- **Reproducible Unicode 16.0.0 Table Generation (`scripts/gen_regex_unicode.py`)**:
  - Fetches (or reads from a local UCD directory) and SHA-256-verifies three official Unicode 16.0.0 files: `CaseFolding.txt`, `UnicodeData.txt`, and `Scripts.txt` (under Unicode License v3).
  - Generates `eval/regex_unicode.mbt` containing:
    - Compact step-encoded Simple Case Folding (`C+S` status only) ranges (`unicode_fold_ranges`, `O(log N)` binary search with ASCII fast path).
    - All **37** Unicode General Category tables (30 subcategories `Cc..Zs`, 7 major categories `C, L, M, N, P, S, Z`), plus `Any` and `ASCII` (**39** property tables total).
    - All **171** Unicode Script tables (`Latin`, `Greek`, `Han`, `Hiragana`, `Katakana`, `Arabic`, etc.).

---

## 8. Layered Pure `cli` + Thin Native C11 I/O Shim (`cli/`, `cmd/cuesmith/`)

To keep 100% of CLI argument parsing, command orchestration, formatting, and error rendering testable across `wasm-gc`, `js`, and `native` without touching the OS filesystem:

1. **Pure Dispatcher (`cli/cli.mbt`)**:
   - Exposes `run_cli(args : Array[String], io : CliIo, limits?, fs?, cwd?, lsp_stdio?) -> Int32`, taking a pure callback struct `CliIo { read_file, write_file_atomic, read_stdin, write_stdout, write_stderr }` and an optional `LspStdio { read_chunk, write_bytes }` transport for `cuesmith lsp`.
   - Tracks a shared `ByteBudget` across all files, stdin, and `-e`/`-d` expressions (`EvalLimits::default().max_source_bytes`, `MAX_CLI_FILES = 256`), passing `remaining_int()` down to each `read_file`/`read_stdin` call.
   - Implements input format inference (`.cue`, `.json`, `.yaml`/`.yml`) and explicit prefixes (`cue:`, `json:`, `yaml:`) while preserving Windows drive letters (`C:\...`).
   - Enforces independent per-file validation in multi-data `vet`, raw path-segment arrays in `vet --json`, deterministic `def` self-contained import synthesis, and chunked `LspServer::feed_bytes` dispatch for `cuesmith lsp`.
2. **Native Entrypoint & Strict UTF-8 Bridge (`cmd/cuesmith/main.mbt`)**:
   - Implements `CliIo`, `LspStdio`, and `@modsys.ModuleFs` over minimal `extern "C"` FFI functions using a 1-byte tagged `Bytes` response protocol (`0 = OK`, `1 = NotFound`, `2 = TooLarge`, `3 = IoFailure`).
   - Decodes raw OS bytes with a strict UTF-8 validator rejecting invalid leading/continuation bytes, overlong sequences, UTF-16 surrogates, and out-of-range code points (while passing raw byte chunks directly to `@lsp.LspServer::feed_bytes` for frame-level UTF-8 validation).
3. **Portable C11 OS Shim (`cmd/cuesmith/io_native.c`)**:
   - **Windows binary stdio & unbuffered LSP chunk reads**: `cuesmith_init_stdio` sets `_O_BINARY` on stdin/stdout/stderr so output LF (`\n`) endings and LSP `\r\n\r\n` frames match Linux and macOS byte-for-byte. `cuesmith_read_stdin_chunk` performs a single unbuffered OS read (`ReadFile` on `STD_INPUT_HANDLE` / `read(STDIN_FILENO, ...)` retrying only on `EINTR`, clamped to `64 KiB`) so interactive LSP requests arriving on pipes never block waiting for `fread()` buffer-fill or EOF, and `cuesmith_write_stdout` flushes every write (`fflush(stdout)`).
   - **Streaming bounded no-follow reads**: Every explicit CLI file read uses `cuesmith_read_file_nofollow` (`open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)` + `fstat` `S_ISREG` on POSIX; `CreateFileW` with `FILE_FLAG_OPEN_REPARSE_POINT` + `GetFileType(h) == FILE_TYPE_DISK` on Windows), reading in `8192`-byte chunks (`CUESMITH_CHUNK_SIZE`) and aborting with `CUESMITH_TAG_TOO_LARGE` at `max_bytes + 1` before allocating oversized buffers while rejecting final-component symlinks, reparse points, FIFOs/devices, and directories without blocking.
   - **Module filesystem & directory FFI**: Provides `cuesmith_path_kind` (`0 = Missing`, `1 = File`, `2 = Dir`, `3 = SymlinkOrSpecial`, `4 = Error` via `lstat` / `GetFileAttributesW` without following symlinks), `cuesmith_list_dir` (`O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC` on POSIX / `FindFirstFileW` with reparse-point check on Windows, bounded by `max_entries`), `cuesmith_getcwd`, and `cuesmith_read_file_nofollow`.
   - **Symlink-safe atomic `fmt` writes**:
     - *POSIX*: opens parent directory fd, creates unique temp file via `openat(..., O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)`, copies permissions via `fchmod`, and replaces target with `renameat`.
     - *Windows*: creates temp file via `CreateFileW(..., CREATE_NEW)` preserving target DACL, flushes via `FlushFileBuffers`, and swaps via `ReplaceFileW` with a same-directory backup and structured rollback/recovery diagnostics (new targets use `MoveFileExW` with `MOVEFILE_WRITE_THROUGH`).

---

## 9. JSON Schema (Draft-07/2020-12 Direct Validation & Import, Draft 2020-12 Export) & OpenAPI 3.0/3.1 Import (`codec/json_schema.mbt`, `codec/json_schema_eval.mbt`, `codec/json_schema_format.mbt`, `codec/json_schema_idna.mbt`, `codec/openapi.mbt`)

1. **JSON Schema -> Direct Validation & CUE (`vet_json_schema`, `import_json_schema`)**:
   - Runs a dedicated strict RFC 8259 parser inside `codec/json_schema.mbt` enforcing `EvalBudget`, preserving exact decimal lexemes, and rejecting duplicate object keys with JSON Pointer paths.
   - Detects dialect (`Draft07` vs `Draft2020_12` or offline custom `$schema` with Core §8.1.2 `$vocabulary`), validates keyword types/ranges, and fails closed on unmapped remote `$schema`/`$ref`, unguarded direct cycles, or non-lossless CUE AST conversions (`unevaluated*`, `content*`, `vocab/format-assertion` under `import_json_schema`, directing callers to `vet_json_schema`).
   - Resolves local `$defs`/`definitions` references via percent-decoding + RFC 6901 JSON Pointer unescaping (`~1`/`~0`), embedded `$id` subresources, local `$anchor` (and Draft-07 `$id: "#anchor"`), `$dynamicAnchor`/`$dynamicRef`, built-in offline official Draft-07/2020-12 meta-schemas, and explicit caller-provided read-only `external_resources?`, plus Draft 2020-12 `unevaluatedProperties`/`unevaluatedItems` annotation propagation and all 20 standard format validators (including UCD 16.0.0 IDNA 2008 / UTS #46 in `codec/json_schema_idna.mbt` / `json_schema_idna_tables.mbt`) in direct validation (`codec/json_schema_eval.mbt`, `codec/json_schema_format.mbt`).
   - Partitions keywords by JSON type branch so typeless schemas preserve exact JSON Schema semantics, wraps `const`/`enum` object literals recursively in `close({...})`, emits exact bounded tuple disjunctions for `prefixItems` / Draft-07 tuple `items`, tracks output bytes against `max_output_bytes`, and formats the final CUE file via `@syntax.format`.
2. **CUE -> JSON Schema Draft 2020-12 (`export_json_schema*`)**:
   - Evaluates single or multi-file `@syntax.File` inputs via `@eval.eval_files_with_config`, preserving per-file imports and `let` scopes.
   - Combines evaluated `@eval.Value` inspection with AST-assisted `#Def` tracking so definitions (including recursive definitions) emit clean `"$defs"` + `"$ref": "#/$defs/..."` structures.
   - Distinguishes explicit conflict `_|_` (exported as `false`) from runtime/syntax/cycle/limit errors (returned as `Err`), and fails closed with exact CUE field-path `InvalidArg` on any non-lossless CUE construct (`Bytes`, string inequality bounds, unmapped validators, or `matchN` with count not `0`/`1`/`>=1`).
3. **OpenAPI 3.0 / 3.1 `components.schemas` Compiler (`codec/openapi.mbt`, `@cuesmith.import_openapi_schemas`)**:
   - Exposes `is_openapi_document(source, limits?)`, `import_openapi_schemas(source, schema_name?, limits?)`, and `import_openapi_schema_map(source, limits?)` (returning sorted `(name, standalone_cue)` pairs defining `#Schema`), re-exported via `@cuesmith.import_openapi_schemas`.
   - Reuses `codec/json_schema.mbt`'s strict JSON parser (`parse_strict_json_schema`) and `codec/yaml.mbt`'s YAML 1.2 parser (`parse_yaml_node_with_budget`, supporting scalar mapping keys and explicit `?` keys while rejecting duplicate YAML/JSON keys, collection `!!seq`/`!!map` and alias mapping keys, and non-finite `NaN`/`±Inf` floats) under `EvalBudget`.
   - Validates `"openapi"` (`3.0.x` mapped to `Draft07`, `3.1.x` mapped to `Draft2020_12`; Swagger `2.0` and missing `"openapi"` fail closed with `InvalidArg`) and extracts `components.schemas`.
   - Normalizes OpenAPI 3.0 extensions before delegating to `SchemaImporter`: `nullable: false` is stripped, `nullable: true` adds `null` to the `type` branch only when `type` is explicitly declared on the same Schema Object (preserving sibling constraints such as `enum`, `const`, `anyOf`, `oneOf`, `not`, and Draft-07 `$ref` per OAS 3.0.3), boolean `exclusiveMinimum`/`exclusiveMaximum` pairs (`true` + `minimum`/`maximum`) are normalized to numeric Draft 2020-12 bounds (`false` stripped; `true` without base bound fails closed with `InvalidArg`), and OpenAPI schema annotations (`example`, `xml`, `externalDocs`, `discriminator`, `x-*`) are stripped cleanly without touching property names or `default`/`enum`/`const`/`examples` values.
   - Preserves normalized `components.schemas` so `#/components/schemas/<Name>` `$ref`s resolve cleanly (supporting guarded recursive types) while failing closed on external/file `$ref`, dangling pointers, and unguarded cycles.

---

## 10. Module System & Cross-Package Resolution (`modsys/`, `eval/eval.mbt`, `cuesmith.mbt`)

CueSmith implements multi-file package aggregation, `cue.mod/module.cue` module discovery, cross-package imports, and vendored `cue.mod/pkg` dependency resolution in pure 3-target MoonBit with **zero ambient OS side effects** inside core packages:

1. **Abstract Sandboxed Filesystem (`modsys/modsys.mbt`)**:
   - `ModuleFs { read_file, list_dir, path_kind }` decouples package discovery from OS APIs, allowing identical resolution across native CLI (`cmd/cuesmith`) and deterministic in-memory evaluation (`MemoryFs::new`, `MemoryFs::from_files`, `add_dir`, `add_file`, `add_symlink`, `to_module_fs`).
   - Root facade helpers `@cuesmith.eval_module_package(fs, target_dir, pkg_name?, expr?, cwd~, limits?)`, `@cuesmith.eval_memory_module(files, target_dir~, pkg_name?, expr?, limits?)`, `@cuesmith.dep_graph_package`, `@cuesmith.dep_graph_memory`, and `@cuesmith.format_dep_graph_{mermaid,dot,json}` wire `@builtins.default_eval_config` and `@modsys` directly for single-import consumers (alongside `@cuesmith.format_compat_{text,json,markdown,sarif}`).
2. **Module Manifest & Upward Discovery**:
   - `find_module_root` walks ancestor directories from the target directory (or explicit `.cue` file parent) to locate `cue.mod/module.cue`, checking every directory and `cue.mod` entry with `path_kind` so symlinks fail closed immediately.
   - `parse_module_manifest` parses `cue.mod/module.cue` via `@syntax.parse_file` + `@eval.eval_file_with_config`, validating `module` (with optional `@vN` major version suffix) and optional `language.version`.
3. **Directory Package Discovery, `:pkg` Qualifiers & Ancestor Inheritance**:
   - `resolve_package` (and `resolve_package_with_embed`) aggregates non-dot `.cue` files in `target_dir` (excluding `*_tool.cue` files and honoring file-level `@if(...)`/`@ignore()` build attributes), filters by matching `package <name>` clause, and respects explicit `:pkg` qualifiers (`./multi:alpha`, `./multi:beta`, parsed via `parse_package_target`). When multiple packages coexist in one directory without `:pkg`, CueSmith fails closed with `AmbiguousPackage` (matching `cue v0.12.1`).
   - For subdirectories inside a module root, `load_package_from_dir` collects matching-package `.cue` files from ancestor directories down to `target_dir` in parent-to-child order while verifying every intermediate segment against symlinks.
   - Module-sandboxed `@extern(embed)` + `@embed(file=..., glob=..., type=..., allowEmptyGlob)` (`modsys/embed.mbt`) validates package-header placement and module root containment, decodes JSON/YAML/text/binary embeds under `ModLimits`, and blocks `..` traversal, backslashes, `**`, symlinks, and nested submodules.
4. **Topological DFS Dependency Graph & Cross-Package Isolation**:
   - `DfsResolver` (used by `resolve_package` and `resolve_files_imports`) resolves non-stdlib imports first against local packages under `manifest.import_prefix` and then against vendored directories under `cue.mod/{pkg,gen,usr}/<import_path>`, producing topologically ordered `Array[@eval.PackageUnit]`.
   - Import cycles (self-imports, 2-node `a -> b -> a`, N-node, or unused cyclic imports) are detected on the active DFS stack and reported as `ModErrorKind::ImportCycle` with the exact cycle chain (`a -> b -> a`).
   - Inside `eval/eval.mbt`, `Evaluator::preload_package_deps` evaluates each `PackageUnit` in topological order, enforces cumulative AST node budgets across all dependencies + root files, runs `validate_determined_constraints`, and strips package-private `_hidden` and `_#HiddenDef` fields (`strip_hidden_fields`) so cross-package hidden references fail cleanly.
5. **Fail-Closed Path & Resource Guardrails (`ModLimits`)**:
   - Rejects NUL bytes, whitespace/backslashes in import paths, relative imports (`./...`), `..` traversal (`PathEscape`), imports escaping into `cue.mod`, and symlinks/reparse points (`SymlinkRejected`).
   - Enforces `ModLimits::default()`: `max_files = 256` (`DEFAULT_MAX_MOD_FILES`), `max_packages = 64` (`DEFAULT_MAX_PACKAGES`), `max_import_depth = 32` (`DEFAULT_MAX_IMPORT_DEPTH`), `max_dir_entries = 4096` (`DEFAULT_MAX_DIR_ENTRIES`), plus cumulative `EvalLimits::default().max_source_bytes` (`1 MiB`) and `max_ast_nodes` (`100,000`).
6. **Package Dependency Graph Builder & Formatters (`modsys/graph.mbt`)**:
   - Exposes `PackageGraphNode`, `PackageGraphEdge`, `PackageDepGraph`, `build_dep_graph(graph : ResolvedPackageGraph, include_stdlib? : Bool = false) -> PackageDepGraph`, `format_graph_mermaid(graph)`, `format_graph_dot(graph)`, and `format_graph_json(graph, indent? : Int32 = 2)`.
   - `build_dep_graph` resolves `:pkg` and default-package import targets across `graph.root` and `graph.deps`, optionally includes stdlib edges/nodes (`is_stdlib: true`) when `include_stdlib=true`, deduplicates nodes/edges, and sorts deterministically (root node first, remaining nodes sorted lexicographically by `id`, edges sorted by `(from, to)`).
   - `format_graph_mermaid` emits a `graph TD` flowchart with escaped labels, solid arrows (`-->`) for package imports, dashed arrows (`-.->`) for stdlib imports, and `root` / `stdlib` `classDef` styles; `format_graph_dot` emits a Graphviz `digraph cuesmith_deps` (`rankdir=LR;`); `format_graph_json` emits strict RFC 8259 JSON (`module`, `root`, `nodes`, `edges`) with indentation clamped to `[0, 16]`.

---

## 11. Lattice Subsumption & Equivalence-Verified Trimming (`eval/subsumes.mbt`, `trim/`)

### 11.1 Lattice Subsumption (`eval.subsumes`, `eval.subsumes_with_options`, `@cuesmith.subsumes`)

`eval/subsumes.mbt` decides the CUE lattice partial order $b \sqsubseteq a$ ("$a$ subsumes $b$", i.e., every concrete instance permitted by $b$ is also permitted by $a$) under an `EvalBudget`:

- **`SubsumesOptions`**:
  - `final_mode : Bool` (default `false`): when `true`, resolves disjunction defaults via `resolve_default` and collapses non-optional `Bottom`s (`collapse_bottoms_for_final`) on both `a` and `b` before checking subsumption.
  - `ignore_closed : Bool` (default `false`): when `true`, skips requiring `b` to carry matching closedness rules (`AllowedSet`) when `a` is closed, while still checking that every regular field present in `b` is permitted by `a`.
- **Discrete `Int` Normalization & Interval Coverage**:
  - `int_subsumes_num_bounds`, `num_bounds_subsumes`, and `disjunction_covers_int_bounds` normalize discrete `int` bounds (`normalize_int_bounds`, folding strict bounds `< 5` $\to$ `<= 4` and tightening floating bounds on `int`), allowing exact checks such as `(1 | 2 | 3) ⊒ (int & >=1 & <=3)` and `>=5 ⊒ (>4 & int)` while keeping continuous `float`/`number` intervals distinct.
- **Regex Conservatism (`string_kind_subsumes`)**:
  - Rather than attempting undecidable/exponential NFA language-inclusion between arbitrary regexes, `StringKind(sa, ra) ⊒ StringKind(sb, rb)` conservatively requires every positive regex in `ra.positive` to appear in `rb.positive` and every negative regex in `ra.negative` to appear in `rb.negative` (while matching concrete `String(y)` directly via `regex_constraints_match_with_budget` and checking excluded string values against `rb`).
- **Closedness & Pattern Subsumption (`subsumes_structs`)**:
  - Verifies regular/required/optional fields, pattern constraints (`[pat]: T`, including `extract_finite_string_keys` expansion and `struct_pattern_covers_closed_rule`), and `AllowedSet` subsumption (`allowed_set_subsumes`) over AND-of-ORs `closed_rules`, plus bounded `Constrained` validator checks.

### 11.2 Semantic-Equivalence-Verified Trimming (`trim/trim.mbt`, `@cuesmith.trim`, `@cuesmith.trim_against_schema`)

The `trim` package removes redundant concrete fields from CUE sources while guaranteeing semantic equivalence on every accepted edit:

- **Public APIs (`trim/pkg.generated.mbti`)**:
  - `trim_source(source, path?, options?) -> Result[TrimFileResult, Array[TrimError]]`
  - `trim_against_schema(schema, data, data_path?, options?) -> Result[TrimFileResult, Array[TrimError]]`
  - `trim_sources(sources, readonly_sources?, package_deps?, options?) -> Result[TrimResult, Array[TrimError]]`
  - `trim_package(fs, target_dir, pkg_name?, cwd?, options?, mod_limits?) -> Result[TrimResult, Array[TrimError]]` (treats target-directory files as writable and ancestor-inherited files + imported dependencies as read-only context)
  - `unified_diff(path, original, trimmed) -> String` (deterministic `--- a/<path>` / `+++ b/<path>` unified diff)
  - `TrimOptions { max_probes : Int32, limits : @eval.EvalLimits }` (`DEFAULT_MAX_TRIM_PROBES = 256`), `TrimError` / `TrimErrorKind`, `TrimFileResult`, `TrimResult`, plus root facade wrappers `@cuesmith.trim` and `@cuesmith.trim_against_schema`.
- **Fail-Closed Parse, Initial Eval & Probe Loop**:
  - Lexes (`@syntax.tokenize_with_comments`) and parses all writable and readonly inputs, checks cumulative UTF-8 bytes against `options.limits.max_source_bytes`, and evaluates the initial package with `validate_determined_constraints`. Any syntax or initial `Bottom` error aborts immediately.
  - Iterates AST candidate fields up to `options.max_probes`, probing each candidate removal with `values_semantically_equivalent` (requiring zero errors on the trial value, raw subsumption `trial_val ⊑ orig_val`, and bidirectional `final_mode: true` equivalence `orig_val ≡_final trial_val`).
- **Conservative Preservation Rules & Duplicate Concrete Sibling Guard**:
  - Never prunes `#Def`, `_hidden`, `_#HiddenDef`, optional (`?`), required (`!`), `@attr(...)`-annotated, aliased, dynamic, or pattern fields, `let` bindings, embeddings, ellipsis, comprehensions, standalone attributes, or non-plain-concrete schema expressions (`int`, `#Def`, `*8080 | int`, `>0`, `[...T]`, `lhs & {}` wrappers).
  - `SchemaContributors` builds exact/prefix contributor maps across readonly and non-plain-concrete AST nodes so **duplicate concrete siblings** across writable peer files (e.g., `x: 1` in both `a.cue` and `b.cue` with no schema contributor) are never arbitrarily deleted.
- **Comment-Preserving Formatting & Mandatory Post-Trim Self-Proof**:
  - Untouched files stay byte-for-byte identical. Modified files strip only comments exclusively owned by removed spans (`filter_comments_for_removed_spans`: inside removed span, inline trailing before any kept non-comma token, or contiguous doc comments directly above) and format via `@syntax.format_file_with_comments_bounded`.
  - Before returning `Ok`, `trim_sources` **re-parses** every trimmed string, **re-evaluates** the entire package, and verifies `values_semantically_equivalent(orig_val, proof_val)` — failing closed with `EquivalenceProofFailed` if any divergence occurs.

---

## 12. Schema Compatibility, Markdown PR Summary & SARIF 2.1.0 Analysis (`compat/`, `cuesmith.mbt`)

The `compat` package (`compat/compat.mbt`, `compat/pkg.generated.mbti`) implements cross-format backward-compatibility checking across **CUE**, **JSON Schema**, and **OpenAPI 3.0/3.1** (plus root facade wrappers `@cuesmith.diff_schema` and `@cuesmith.diff_schema_values`):

- **Public Types & Entrypoints**:
  - `SchemaFormat` (`Auto`, `Cue`, `JsonSchema`, `OpenApi`), `ChangeSeverity` (`Breaking`, `Compatible`, `Info`), `ChangeKind` (22 fine-grained variants mapped deterministically to rule IDs `CS001`–`CS022`: `RequiredFieldAdded`..`ValueNarrowed` as `Breaking`, `OptionalFieldAdded`..`ValueWidened` as `Compatible`), `SchemaChange`, `CompatReport`, `DiffOptions` (`DiffOptions::default()`).
  - `diff_schemas(old_source, new_source, options?) -> Result[CompatReport, Array[@eval.CueError]]`
  - `diff_values(old_val, new_val, old_label?, new_label?, limits?) -> Result[CompatReport, Array[@eval.CueError]]`
  - `diff_packages(fs, old_dir, new_dir, def_name?, old_pkg?, new_pkg?, cwd?, limits?) -> Result[CompatReport, Array[@eval.CueError]]`
  - `format_text(report)`, `format_json(report, indent?)`, `format_markdown(report)`, and `format_sarif(report, indent?)`.
- **Backward-Compatibility Soundness Invariant (`@eval.subsumes`)**:
  - At every compared schema node and at the root, `new_val` is backward-compatible with `old_val` iff `@eval.subsumes_with_options(new_val, old_val, budget, validator?)` returns `Ok(true)` (meaning every instance valid under `old_val` remains valid under `new_val`).
  - Recursively classifies structural differences across `Struct` (required/optional fields, `StructClosed`/`StructOpened`, pattern constraints), `List` (`ListLengthTightened`, `ListWidened`, elementwise diffs), `Disjunction` (`EnumValueRemoved`, `EnumValueAdded`, nullable pairs, `DefaultChanged`), `NumKind`/`StringKind`/`BytesKind` bounds & regexes, and `Constrained` validators.
  - **Per-Node Soundness Fallback**: If `@eval.subsumes_with_options` returns `Ok(false)` at any node and the recursive walk emitted zero `Breaking` changes beneath it, `compat` emits a `Breaking` `ValueNarrowed` (`CS011`) diagnostic at that path, guaranteeing `report.compatible == (report.breaking_count == 0)`.
- **Auto Format Detection, `#Def` Selection & Multi-Schema OpenAPI Comparison**:
  - `detect_format` classifies OpenAPI 3.0/3.1 (`@codec.is_openapi_document`), JSON/YAML JSON Schema (including plain `{}`), and CUE (preserving CUE `{ a: string }` literals).
  - Supports `-d`/`def_name` targeting (`#` automatically stripped when matching OpenAPI `components.schemas`), auto-selecting a single `#Def` (or `#Schema` when paired with JSON Schema), and diffing the sorted union of `components.schemas` across two OpenAPI documents (`OptionalFieldAdded` for new schemas, `FieldRemoved` for deleted schemas).
- **Markdown PR Summary (`format_markdown` / `format_markdown_bounded`)**:
  - Emits GitHub-Flavored Markdown (`## CueSmith Schema Compatibility Report`) suitable for `$GITHUB_STEP_SUMMARY` or PR comments, displaying `**Status:**` (`✅ COMPATIBLE` / `❌ BREAKING`), code-span-wrapped `**Schemas:**`, `**Summary:**` counts, and either `_No schema changes detected._` or a GFM table (`🔴 BREAKING` / `🟢 COMPATIBLE` / `ℹ️ INFO`, `` `<rule_id>` ``, `` `<dot_joined_path>` `` / `` `(root)` ``, `Old`, `New`, `Details`). Dynamic values are rendered inside adaptive-backtick GFM code spans (selecting a fence longer than the longest internal backtick run, padding with spaces when the content starts/ends with a backtick or leading+trailing space, escaping `|` as `\|` inside table cells, and normalizing `\r`/`\n` to spaces).
- **SARIF 2.1.0 CI Output (`format_sarif`)**:
  - Emits schema-valid **SARIF 2.1.0** (`"$schema": "https://json.schemastore.org/sarif-2.1.0.json"`, `"version": "2.1.0"`) under driver `"CueSmith"` with deduplicated `rules` (`CS001`–`CS022`), `results` mapping `Breaking -> "error"` and `Compatible`/`Info -> "note"`, `physicalLocation.artifactLocation.uri` (`report.new_source`), `logicalLocations[].fullyQualifiedName`, and `properties` (`severity`, `old`, `new`).

---

## 13. Pure 3-Target LSP 3.17 Engine (`lsp/`)

The `lsp` package (`BigSaltyMan/cuesmith/lsp`, `lsp/pkg.generated.mbti`) implements a core **LSP 3.17 / JSON-RPC 2.0** language server in pure 3-target MoonBit (`wasm-gc`, `js`, `native`) organized into modular source units (`position.mbt`, `jsonrpc.mbt`, `analysis.mbt`, `advanced.mbt`, `semantic_tokens.mbt`, `server.mbt`):

1. **Position, UTF-16 Offsets & URI Normalization (`lsp/position.mbt`)**:
   - `LspPosition` (0-based `line`, 0-based UTF-16 `character`) and `LspRange`.
   - `LineIndex::new(source)` precomputes UTF-8 byte offsets and UTF-16 code-unit offsets per line (handling `\n` and `\r\n`), converting `@syntax.Span` (`offset_to_position`, `span_to_range`) and cursor positions (`position_to_offset`, `position_to_utf16_offset`) with supplementary Unicode scalar surrogate-pair accounting (code points `>= 0x10000` count as 2 UTF-16 code units) and non-panicking out-of-range clamping.
   - `apply_text_change(source, range : LspRange?, new_text)` applies both full-document (positional `None`) and incremental UTF-16 range (`Some(r)`) edits.
   - `uri_to_path` and `path_to_uri` decode/encode `%XX`, normalize `file:///D:/...`, `file://localhost/...`, and Windows backslashes, while passing virtual non-`file://` URIs (such as `inmemory:///...`) through unchanged.
2. **Bounded Transport Framing & Strict JSON (`lsp/jsonrpc.mbt`)**:
   - `FrameReader` buffers arbitrary byte chunks (down to 1-byte reads and split multi-byte UTF-8 sequences) using bounded incremental header scanning, one-time pending-frame header canonicalization (`canonicalize_pending_frame`), and a zero-allocation canonical `Content-Length:<decimal>\r\n\r\n` fast path (avoiding repeated header rescanning/reparsing on fragmented frames), scans `\r\n\r\n` headers up to `DEFAULT_MAX_HEADER_BYTES = 8192`, validates case-insensitive `Content-Length` up to `DEFAULT_MAX_FRAME_BYTES = 4194304` (4 MiB), rejects negative/non-digit/overflow/conflicting headers, and decodes payload bytes with strict UTF-8 validation (`LspTransportError`). `encode_frame` emits `Content-Length: <utf8_bytes>\r\n\r\n` frames.
   - `JsonValue::parse` / `JsonValue::stringify` implement a dedicated strict RFC 8259 JSON parser/serializer with `MAX_JSON_DEPTH = 64`, `MAX_JSON_NODES = 262144` value-node budget, linear-expected `Map[String, Int32]` object key indexing (preserving first-appearance order while eliminating `O(N^2)` flat-object key DoS), and full `\uXXXX` + UTF-16 surrogate pair handling.
3. **Overlay Module Analyzer & Core Navigation (`lsp/analysis.mbt`)**:
   - `build_overlay_fs(docs, backing_fs)` overlays unsaved in-memory `OpenDoc` buffers on top of an optional `@modsys.ModuleFs` while preserving underlying `SymlinkOrSpecial` rejection checks.
   - `analyze_document` parses the active buffer, recovers mid-edit header/import tokens on syntax errors, resolves multi-file and cross-package `cue.mod` dependencies via `@modsys`, evaluates with `@eval` + `@builtins`, and maps diagnostics back to exact file URIs and `LspRange`s.
   - Implements `hover_at_position` (Markdown header, evaluated lattice value, resolved default for disjunctions, and `O(1)`-indexed leading `//` doc comments via `DocCommentIndex`), `definition_at_position` (local, same-package, and cross-package `cue.mod` jump-to-definition), `references_at_position` (public library API returning `Array[LspLocation]` and falling back to `[]` if an internal request budget is exhausted, while `LspServer`'s checked `textDocument/references` handler confines workspace scanning to `workspace_roots`/module boundaries under a shared `16 MiB` request budget and returns JSON-RPC `-32803` on exhaustion), `document_symbols` (fast pure-parse hierarchical `LspDocumentSymbol` without full module evaluation), `completions_at_position` (exact 22-package / 337-symbol stdlib catalog, imported user packages, unfilled schema fields with `!`/`?`, local declarations, and built-in types), bounded formatting (`compute_format_replacement_bounded` via `@syntax.format_file_with_comments_bounded`, returning `-32803` on output-limit overflow in `textDocument/formatting`), `compute_trim_replacement` (equivalence-verified `@trim`), and `inlay_hints_in_range` (range-filtered evaluated/default inline hints).
4. **Workspace Symbols, Safe Rename & Semantic Tokens (`lsp/advanced.mbt`, `lsp/semantic_tokens.mbt`)**:
   - `workspace_symbols` queries `#Def`, `_hidden`, and top-level symbols across open buffers and workspace packages (`LspWorkspaceSymbol`).
   - `prepare_rename_at_position` (`LspPrepareRenameResult`) validates safe renameable targets and `rename_at_position` produces atomic cross-file edits (`LspWorkspaceEdit` with `changes` and versioned `documentChanges`), decoupling per-file (`limits.max_source_bytes`, default `1 MiB`) from cumulative workspace scan (`16 MiB` accepted source, `read_work_bytes` cap, two-layer token + AST node cap, `512` files, `512` dirs, root-cached manifests) budgets, avoiding redundant comment-lexing passes, and enforcing a `2,000,000`-unit request-level binding work cap alongside 4-bucket `attach_binding_risks` indexing and iterative `And`-chain deduplication.
   - `semantic_tokens_full` and `semantic_tokens_range` emit delta-encoded semantic token arrays (`semantic_token_types()`, `semantic_token_modifiers()`) with `MAX_SEMANTIC_TOKENS = 50000` budget and UTF-16 surrogate-pair accuracy.
5. **Stateful Server & Dual-Target Reuse (`lsp/server.mbt`)**:
   - `LspServer` exposes both `feed_bytes(chunk) -> Result[Array[Bytes], LspTransportError]` (used by native `cuesmith lsp` over `LspStdio` + `cuesmith_read_stdin_chunk`) and `handle_json(payload) -> Array[String]` (enabling direct in-worker JSON-RPC dispatch on `wasm-gc` / `js` for the browser Web IDE over `@modsys.MemoryFs`).
   - Enforces the JSON-RPC 2.0 / LSP 3.17 lifecycle (`initialize` -> `initialized` -> `shutdown` -> `exit`), ignoring `textDocument/didSave` notifications for non-open URIs while sharing open-document budgets across `didOpen`, `didChange`, and open-doc `didSave` (`64` docs, `1 MiB` per doc, `16 MiB` cumulative UTF-8, `1,024` `contentChanges` per edit, failing closed and terminating the session on budget/edit-sync violation so stale edits can never be generated), standard error codes (`-32700`, `-32600`, `-32601`, `-32602`, `-32002`, `-32803`), `should_exit()` / `exit_code()` (`0` iff `shutdown` preceded `exit`), sibling diagnostic re-publishing on edits, and `didClose` clearing.

---

## 14. Zero-Backend Browser Web IDE & Studio ESM Bridge (`cmd/studio`, `examples/web-ide`)

`cmd/studio` (`cmd/studio/studio.mbt`, `supported_targets = "js"`, `pkgtype(kind: "foreign_library")`) compiles CueSmith's pure-MoonBit engine directly into a standalone ES Module (`cuesmith-studio.js`) executed client-side inside `examples/web-ide/worker.js` with zero backend server and zero external CDN requests.

### 14.1 13 JS ESM Exports & Guardrails (`cmd/studio/studio.mbt`)

Every exported function validates cumulative input UTF-8 bytes against `EvalLimits::default().max_source_bytes` (`check_sources_bytes`), bounds serialized JSON responses with `BoundedJsonWriter` against `max_output_bytes` (falling back to `OUTPUT_LIMIT_FALLBACK_JSON`), and sanitizes echoed argument previews (`sanitize_short_arg`):

| Export | Underlying Packages | Purpose |
| --- | --- | --- |
| `eval_cue(source, expr, concrete)` | `eval`, `builtins`, `codec` | Evaluate CUE (with optional `-e` expression & concreteness check) |
| `vet_data(schema, data, data_format, def_name)` | `cuesmith`, `codec`, `builtins` | Validate JSON / YAML / CUE data against a CUE schema (with optional `-d #Def`) |
| `export_cue(source, out_format, indent)` | `cuesmith`, `codec` | Export concretized CUE as `json`, `yaml`, or `cue` (bounded indent `0..16`) |
| `format_cue(source)` | `syntax`, `eval` | Comment-preserving `cue fmt` with AST node/depth caps & output-byte cap |
| `inspect_lattice(left, right)` | `eval`, `builtins`, `syntax` | Side-by-side 5-state (`absent`/`top`/`constraint`/`concrete`/`conflict`) inspection with `ErrorPathIndex` prefix trie |
| `import_json_schema_api(schema_json, def_name)` | `cuesmith`, `codec` | Convert JSON Schema Draft-07 / Draft 2020-12 to CUE `#Def` |
| `export_json_schema_api(cue_source, def_name)` | `cuesmith`, `codec` | Export CUE definition/value to JSON Schema Draft 2020-12 |
| `stress_preset(preset_name)` | `eval`, `builtins` | Run 4 adversarial guardrail presets (`disjunction_bomb`, `cycle_loop`, `deep_nesting`, `regex_redos`) |
| `lsp_reset(files_json, root_uri)` | `lsp`, `modsys` | Load up to `MAX_STUDIO_FILES = 64` virtual files into `@modsys.MemoryFs` and reset stateful `studio_lsp_server` |
| `lsp_handle_message(json_msg)` | `lsp` | Dispatch a JSON-RPC 2.0 / LSP 3.17 message to `studio_lsp_server.handle_json` |
| `trim_workspace(files_json, target_path)` | `trim`, `modsys`, `syntax` | Trim redundant fields in a virtual file or `cue.mod` package with `proof_verified`, `probes_used`, `removed_paths`, and `unified_diff` |
| `diff_schemas_api(old_source, new_source, old_format, new_format, def_name)` | `compat`, `codec`, `eval` | Compare OpenAPI 3.0/3.1, CUE, or JSON Schema compatibility and emit structured changes, Human Report, Markdown PR Summary, and SARIF 2.1.0 |
| `dep_graph_workspace(files_json, target_path, include_stdlib, format)` | `modsys`, `syntax`, `eval` | Resolve a virtual `cue.mod` package dependency graph and emit single-format bounded JSON (`graph` + AST-verified `node_files`), Mermaid, or Graphviz DOT |

### 14.2 5-View Web Worker IDE (`examples/web-ide/` & CI-Gated Pages Deployment)

`examples/web-ide/` presents an **Architectural Drafting Studio** interface with an **EN / 中文** switcher and manages an isolated Module Web Worker (`examples/web-ide/worker.js`) via `PlaygroundWorkerClient` (monotonic per-panel request IDs, per-editor/workspace revision guards, single-document `didChange` coalescing via `ensureIdeDocumentSynced`, trigger-context snapshots across cursor actions, `8000 ms` watchdog timeout with auto-respawn and sibling-request interruption, and bounded `MAX_AUTO_WORKER_RETRIES = 2`) across 5 interactive views, and is built and deployed on `master` only after all CI checks pass via `.github/workflows/ci.yml::deploy-pages` (with manual `workflow_dispatch` fallback in `.github/workflows/pages.yml`):

1. **Multi-File IDE (LSP, Trim & Dependency Graph)** (`panel-ide`): In-memory `cue.mod` workspaces (`multi_pkg`, `trim_redundant`, `broken_diag`) plus dynamic **Add File**; executes `lsp_reset`, LSP 3.17 (`initialize`, `initialized`, `didOpen`, `didChange`, `publishDiagnostics`, `documentSymbol`, `workspace/symbol` via `Ctrl+Shift+O`, `hover`, cross-file `definition` tab jump, `references`, `completion`, `formatting`, `F2`/`Enter`/`Escape` two-phase `prepareRename` + atomic `rename`, and DOM-coalesced `semanticTokens/full` live backdrop highlighting with `MAX_HIGHLIGHT_DOM_NODES = 12000` fallback), `trim_workspace` equivalence proof + guarded **Apply Trimmed**, and `dep_graph_workspace` (DOM-safe zero-`innerHTML` SVG with `MAX_GRAPH_SVG_NODES = 48` / `MAX_GRAPH_SVG_EDGES = 96`, click-to-jump verified local nodes, `Include stdlib` toggle, and Mermaid/DOT/JSON views) entirely in `worker.js`.
2. **Schema Diff & SARIF** (`panel-compat`): Runs `diff_schemas_api` across OpenAPI 3.0/3.1, CUE, and JSON Schema (`Auto`, `cue`, `json-schema`, `openapi`, `-d` def), displaying severity-tagged diffs, summary counts, and a **Human Report** / **Markdown PR** (`#btn-compat-view-markdown`) / **SARIF 2.1.0** toggle.
3. **Live `vet` & Export** (`panel-vet`): Validates JSON/YAML/CUE payloads with `-d #Def`, `-e` expression extraction, comment-preserving formatting, and JSON/YAML/CUE export.
4. **Lattice Inspector** (`panel-lattice`): Inspects `Config A` and `Config B` with independent `import`/`let` scopes across all 5 lattice states.
5. **JSON Schema & Stress Lab** (`panel-schema`): JSON Schema forward import (Draft-07 / Draft 2020-12) and Draft 2020-12 reverse export from lossless CUE with one-click **Load CUE into Live vet**, plus the 4 Web Worker guardrail stress presets.
