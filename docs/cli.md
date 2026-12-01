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
cuesmith <command> [flags] [files...]
```

All subcommands accept `-h` / `--help`, `--flag=value` syntax, and `--` to terminate flag parsing before positional file paths.

### `cuesmith eval`

Evaluate one or more CUE files (or stdin) in a unified package scope.

```text
cuesmith eval [-c|--concrete] [-e|--expression EXPR] [--out cue|json|yaml] [--indent N] [FILES...]
```

- `-c`, `--concrete`: require the evaluated result to be fully concrete (fails with exit code `1` on incomplete values).
- `-e`, `--expression EXPR`: evaluate a specific CUE expression against the loaded files (e.g. `-e "a + b"`, `-e "#Server"`).
- `--out cue|json|yaml`: output format (default: `cue`). Choosing `json` or `yaml` implicitly requires concreteness.
- `--indent N`: non-negative integer indentation width; applies only to `--out json` (default: `2`; `0` produces compact single-line JSON; rejected with exit code `2` for `--out cue` or `--out yaml`).
- `FILES...`: CUE inputs only; defaults to `-` (stdin) when omitted.

### `cuesmith vet`

Validate CUE, JSON, or YAML data inputs against CUE schemas and check concreteness.

```text
cuesmith vet [-d|--schema EXPR] [--json] [FILES...]
```

- `-d`, `--schema EXPR`: validate data inputs against a specific schema/definition expression (e.g. `-d "#Server"`).
- `--json`: emit structured validation results as JSON on stdout (see [Structured `--json` Error Schema](#structured---json-error-schema)).
- `FILES...`: at least one file or `-` is required (missing inputs exit `2`). On success without `--json`, stdout and stderr are silent and exit code is `0`.

### `cuesmith export`

Unify CUE, JSON, and YAML inputs and export concrete data.

```text
cuesmith export [-e|--expression EXPR] [--out json|yaml|cue] [--indent N] [FILES...]
```

- `-e`, `--expression EXPR`: extract and export a specific CUE expression.
- `--out json|yaml|cue`: output format (default: `json`). Always enforces concreteness.
- `--indent N`: non-negative integer indentation width; applies only to `--out json` (default: `2`; `0` emits compact single-line JSON; rejected with exit code `2` for `--out cue` or `--out yaml`).
- `FILES...`: CUE, JSON, and/or YAML inputs; defaults to `-` (stdin) when omitted.

### `cuesmith def`

Evaluate CUE files and print normalized definitions and constraints with deterministic self-contained stdlib `import` headers so emitted definitions can be re-evaluated standalone.

```text
cuesmith def [-e|--expression EXPR] [FILES...]
```

- `-e`, `--expression EXPR`: extract a specific definition or expression.
- `FILES...`: CUE inputs only; defaults to `-` (stdin) when omitted.

### `cuesmith fmt`

Format CUE source files (or stdin) into canonical, comment-preserving CUE syntax.

```text
cuesmith fmt [--check] [-w|--write] [FILES...]
```

- `--check`: do not modify files; print each unformatted input path to stdout (one per line) and exit `1` if any input needs formatting (`0` if all are already canonical).
- `-w`, `--write`: write formatted changes in-place (default behavior for file arguments; accepted for flag compatibility).
- `FILES...`: CUE inputs only (`cue:<path>` and `cue:-` prefixes are accepted; `json:` and `yaml:` prefixes are rejected with exit code `2`). Defaults to `-` (stdin), which writes formatted CUE to stdout. File arguments are formatted in-place atomically; already-canonical files are skipped without rewriting or changing mtime.

### `cuesmith import-schema`

Import a JSON Schema (Draft-07 or Draft 2020-12) document into a canonical, self-contained CUE definition. Fails closed with exit code `1` on unknown dialects, unsupported validation keywords, external/dangling `$ref`s, or malformed JSON.

```text
cuesmith import-schema [-d|--def NAME] [-o|--out FILE] <SCHEMA.json | ->
```

- `-d`, `--def NAME`: target CUE definition name (default: `#Schema`; must be a valid `#Ident` or `_#Ident`).
- `-o`, `--out FILE`: write the generated CUE schema atomically to `FILE` only after translation succeeds (leaving any existing file at `FILE` completely untouched on error). When omitted, writes to stdout.
- `<SCHEMA.json | ->`: accepts exactly one JSON Schema input (`<path>`, `json:<path>`, `-`, or `json:-`). Passing 0 inputs, >1 inputs, duplicate stdin, or `cue:`/`yaml:` inputs exits `2`.

Examples:

```sh
# Import a JSON Schema into a #Service definition and validate payloads
cuesmith import-schema examples/json-schema-import/service.schema.json -d "#Service" -o service.cue
cuesmith vet -d "#Service" service.cue examples/json-schema-import/valid.json

# Read JSON Schema from stdin and print generated CUE to stdout
cat schema.json | cuesmith import-schema -
```

### `cuesmith export-schema`

Evaluate one or more CUE files (or stdin) in a unified package scope and export a deterministic **JSON Schema Draft 2020-12** document. Each CUE input file is parsed individually so per-file `import` aliases and `let` bindings remain strictly scoped to their own file. Fails closed with exit code `1` on CUE constructs without a sound JSON Schema equivalent (such as `bytes`, `net.IPv4`, or non-JSON-Schema string bounds).

```text
cuesmith export-schema [-d|--def NAME] [--indent N] [-o|--out FILE] <FILES...>
```

- `-d`, `--def NAME`: optional CUE definition name (e.g. `-d "#Server"`) to export from the unified package. When omitted, exports the package root value.
- `--indent N`: non-negative integer JSON indentation width (default: `2`; `0` emits compact single-line JSON; negative or non-integer values exit `2`).
- `-o`, `--out FILE`: write the generated JSON Schema atomically to `FILE` only after conversion succeeds (leaving any existing file at `FILE` completely untouched on error). When omitted, writes to stdout.
- `<FILES...>`: requires `1..MAX_CLI_FILES` CUE inputs (`<path>.cue`, `cue:<path>`, `-`, or `cue:-`; `json:` and `yaml:` inputs exit `2`).

Examples:

```sh
# Export a #Server definition across multiple CUE files to a formatted JSON Schema file
cuesmith export-schema -d "#Server" --indent 2 -o server.schema.json base.cue limits.cue

# Export compact single-line JSON Schema from stdin
cuesmith export-schema --indent 0 - < schema.cue
```

### `cuesmith version` and `cuesmith help`

- `cuesmith version` (aliases: `--version`, `-V`): prints `cuesmith 0.1.0` to stdout and exits `0`. Extra arguments are validated and rejected with exit code `2`.
- `cuesmith help [COMMAND]` (aliases: `--help`, `-h`): prints global usage or subcommand usage to stdout and exits `0`. Accepts at most one valid subcommand name; unknown subcommands or extra arguments exit `2`.

---

## Exit Code Contract

| Exit Code | Meaning |
| --- | --- |
| `0` | Success (`vet` passed, `eval`/`export`/`def`/`import-schema`/`export-schema` produced output, `fmt` formatted or `--check` found no drift, `version`/`help`). |
| `1` | Language, data, schema-translation, or limit error: CUE/JSON/YAML syntax error, evaluation/unification/bounds/regex/closedness conflict, incomplete concrete check, fail-closed `import-schema`/`export-schema` diagnostic (unsupported keyword/construct, unknown dialect, missing `-d` definition, invalid definition name), `ResourceLimit` (source bytes, AST nodes, eval steps, depth, disjunction branches, output bytes, or `> MAX_CLI_FILES`), `InvalidUtf8` input bytes, or `fmt --check` detecting unformatted input(s). |
| `2` | CLI usage or host I/O error: missing subcommand, unknown command/flag, missing or invalid flag value, unsupported file extension, non-CUE input to `eval`/`def`/`fmt`/`export-schema`, non-JSON input or wrong input count to `import-schema`, missing inputs to `vet`/`export-schema`, duplicate stdin (`-`), embedded NUL byte in path, missing file (`NotFound`), directory passed as file, symlink overwrite refusal, or OS read/write/atomic-rename `IoFailure`. |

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
- `kind`: machine-readable `@eval.CueErrorKind` variant name (`SyntaxError`, `TypeConflict`, `ValueConflict`, `BoundsConflict`, `RegexConflict`, `FieldNotAllowed`, `MissingRequired`, `Incomplete`, `AmbiguousDefault`, `CycleError`, `UndefinedRef`, `InvalidOp`, `ResourceLimit`, `InvalidArg`) or `"IoError"` for file read / host I/O failures.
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

### Comment-Preserving Atomic `fmt`

- Preserves leading, inline, between-declaration, nested/empty-struct, list, and EOF `//` comments idempotently.
- Skips rewriting files whose formatted content already matches disk bytes (preserving mtime).
- Writes atomically via a uniquely named temporary file in the target's parent directory:
  - **POSIX**: opens the target parent directory fd, creates the temporary file with `openat(..., O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)`, preserves existing permission bits with `fchmod`, and atomically replaces the target with `renameat`.
  - **Windows**: creates the temporary file with `CreateFileW(..., CREATE_NEW)` preserving the existing target's DACL, flushes with `FlushFileBuffers`, and replaces existing targets with `ReplaceFileW` (`dwReplaceFlags = 0`) using a same-directory backup and rollback on failure; if rollback cannot restore the target (for example, when another process concurrently recreates it), the backup file is preserved on disk and its recovery path is reported in the error message (new targets use `MoveFileExW` with `MOVEFILE_WRITE_THROUGH`).
- Explicitly rejects symlinks / Windows reparse points and directories with exit code `2`, leaving both the link and its target untouched.

### Streaming `EvalLimits` & UTF-8 Guardrails

- **File count cap**: `MAX_CLI_FILES = 256` inputs per invocation (exceeding exits `1`).
- **Streaming byte cap**: cumulative input bytes across all files, stdin, and `-e`/`-d` expressions (including bytes read from inputs that fail UTF-8 validation) are capped by `EvalLimits::default().max_source_bytes` (`1,048,576` bytes / 1 MiB). The native C shim reads in 8 KiB chunks and stops at `remaining_budget + 1` bytes before allocating oversized buffers.
- **Evaluation guardrails** (`EvalLimits::default()`): `max_ast_nodes = 100,000`, `max_eval_steps = 200,000`, `max_depth = 128`, `max_disjunction_branches = 256`, `max_output_bytes = 4,194,304` (4 MiB).
- **Strict UTF-8 decoding**: rejects invalid leading/continuation bytes, overlong encodings, UTF-16 surrogates, code points above `U+10FFFF`, and truncated multi-byte sequences with exit code `1`.

---

## Testing & Differential Oracle

### Native CLI End-to-End Tests

Builds a fresh release binary and executes all 8 real-subprocess E2E suites (meta/usage, `eval`, `vet`, `export`, `def` validator round-trip, `fmt` comments/idempotence/symlink safety, Unicode/UTF-8/oversized/error edges, and `import-schema`/`export-schema` round-trip & atomic write safety):

```sh
python3 scripts/test_cli_native.py
```

### Differential Oracle (`scripts/differential_oracle.py`)

Runs the 200+ structured test vectors in `testdata/oracle/` (`01_scalars_bounds.json` through `08_fmt_idempotence.json`) covering scalars/bounds, lattice unification, disjunctions/defaults, closedness/patterns, comprehensions/cycles, builtins/stdlib, `vet`/JSON/YAML, and comment-preserving `fmt` idempotence & semantic invariance:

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
