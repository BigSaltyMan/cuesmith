# Security Policy & Trust Boundaries

## Supported Versions

| Version | Status | Notes |
| --- | --- | --- |
| `0.4.x` | Supported | Current release line, latest release `v0.4.0` |
| `0.3.x` | Supported | Previous release line |
| `< 0.3.0` | Unsupported | Please upgrade to the latest supported release |

## Reporting a Vulnerability

If you discover a security bug, resource-exhaustion bypass, path-traversal issue, or licensing/integrity defect in CueSmith:

- Please open a report through the repository's GitHub issue tracker at <https://github.com/BigSaltyMan/cuesmith/issues> (or, if GitHub Private Vulnerability Reporting is enabled on the repository Security tab at the time you report, submit an advisory there).
- Avoid including sensitive production credentials, proprietary schemas, or personal data in public issue reports. Provide a minimal synthetic reproducer, the affected `cuesmith version` / git commit, target platform (`wasm`, `wasm-gc`, `js`, `native`), and observed vs. expected behavior.

---

## Security Model & Trust Boundaries

CueSmith is designed as an **offline-by-default, fail-closed** configuration evaluation, validation, formatting, trimming, schema-diff, and LSP toolchain.

### 1. CLI File I/O, Symlinks & Atomic Writes

- **No-follow regular-file reads (`cmd/cuesmith/io_native.c`)**: All explicit CLI file-reading subcommands (`eval`, `vet`, `export`, `def`, `fmt`, `trim`, `import-schema`, `export-schema`, `diff-schema`) open file arguments through `cuesmith_read_file_nofollow`:
  - **POSIX**: `open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)` followed by `fstat(fd)` verifying `S_ISREG(st.st_mode)` on the opened descriptor before bounded chunked reading. Final-component symlinks, FIFOs/named pipes, sockets, character/block devices, and directories are rejected without blocking (`exit 2`).
  - **Windows**: `CreateFileW` with `FILE_FLAG_OPEN_REPARSE_POINT`, rejecting reparse points, directories, and non-disk handles (`GetFileType(h) != FILE_TYPE_DISK`) on the opened handle (`exit 2`).
  - **Scope note**: `O_NOFOLLOW` / `FILE_FLAG_OPEN_REPARSE_POINT` protects the final path component of explicit CLI file arguments; it does not provide race-free ancestor-directory confinement outside `modsys`. Standard input (`-`) intentionally remains a streaming pipe.
- **Symlink-safe atomic file replacement (`fmt`, `trim --write`, `-o`)**:
  - **POSIX**: creates a unique sibling temporary file via `openat(dirfd, ..., O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC)`, copies permissions with `fchmod`, and replaces the target with `renameat`.
  - **Windows**: creates a sibling temporary file via `CreateFileW(..., CREATE_NEW)` preserving target DACL, flushes with `FlushFileBuffers`, and replaces existing targets with `ReplaceFileW` (or `MoveFileExW(..., MOVEFILE_WRITE_THROUGH)` for new targets).
  - **Durability note**: atomic replacement prevents partial/truncated writes during normal execution and rejects symlink targets, but does not promise full power-loss transactional filesystem durability.

### 2. Offline-by-Default JSON Schema & OpenAPI Resolution

- CueSmith performs **zero network I/O** and **zero ambient `file:///` reads** during JSON Schema or OpenAPI validation, import, export, or compatibility diffing.
- Official Draft-07 and Draft 2020-12 meta-schemas are embedded verbatim offline (`codec/json_schema_metaschema.mbt`).
- Cross-document `$ref` / `$dynamicRef` and custom Draft 2020-12 `$schema` meta-schemas resolve **only** against caller-supplied read-only maps (`external_resources?` in MoonBit; `--schema-resource` / `--schema-resource-map` in the CLI). Unmapped remote URIs, unmapped `file:///` URIs, unsupported dialects, and unguarded `$ref` cycles fail closed (`InvalidArg`, exit `1`).

### 3. Module System & `@embed` Sandboxing (`modsys/`)

- Core library packages have zero ambient OS filesystem access; module resolution runs over an explicit `@modsys.ModuleFs` (or in-memory `@modsys.MemoryFs`).
- Every path segment traversed during `cue.mod/module.cue` discovery, ancestor package inheritance, import resolution, and `@extern(embed)` + `@embed(...)` loading is checked via `path_kind` without following symlinks (`SymlinkRejected`).
- `modsys` rejects NUL bytes, `..` traversal (`PathEscape`), backslashes, relative imports, `**` recursive globs, nested submodules, and imports escaping into `cue.mod`, bounded by `ModLimits::default()` (`max_files = 256`, `max_packages = 64`, `max_import_depth = 32`, `max_dir_entries = 4,096`). `@embed(glob=...)` pre-compiles glob segments before directory traversal, matches via a linear-memory 2-row rolling DP (`O(|tokens| * |name|)`, zero exponential backtracking, with pre-allocation lower-bound work checks), and enforces a `32`-segment depth cap plus shared cumulative directory (`min(1024, max_files * 2)`), entry (`min(262,144, dirs * max_dir_entries)`), and match-work (`min(1,000,000, entries * 64)`) budgets across all `@embed` attributes in a module load.
- CLI exit codes are unified across direct file I/O, external schema resources, and `modsys` package traversal (including `trim`, `diff-schema`, `graph`, `export`, and `vet`): filesystem/host boundary errors (`IoError`, `SymlinkRejected`, host/CLI argument or `ModuleFs` `PathEscape`, `NotFound`) exit `2`, while invalid UTF-8 (`InvalidUtf8`) and in-source language/validation/module-diagnostic/limit errors (including in-source `@embed(file="../...")` and `import "../..."` path-escape diagnostics) exit `1`.

### 4. Evaluator, Regex & CLI Input Budgets

- **RE2-style linear-time regex engine (`eval/regex.mbt`)**: pure-MoonBit Thompson NFA and PikeVM submatch simulation execute in strict `O(states * chars)` time with zero exponential backtracking (no ReDoS). Non-RE2 lookarounds and backreferences fail closed. Compile-time caps enforce `MAX_PATTERN_CHARS = 4,096`, `MAX_NFA_STATES = 4,096`, `MAX_REPEAT_COUNT = 1,000`, `MAX_GROUP_DEPTH = 64`, and `MAX_COMPILE_OPS = 16,384`.
- **Default `EvalLimits` (`eval/limits.mbt`)**:
  - `max_source_bytes`: `1,048,576` bytes (`1 MiB`) — cumulative input cap across files/stdin/flags in CLI commands, and per-file cap in LSP workspaces.
  - `max_ast_nodes`: `100,000`
  - `max_eval_steps`: `200,000`
  - `max_depth`: `128`
  - `max_disjunction_branches`: `256`
  - `max_output_bytes`: `4,194,304` bytes (`4 MiB`)
  - CLI file count cap: `MAX_CLI_FILES = 256`.

### 5. LSP 3.17 & Web IDE Resource Governance

| Resource | Default Cap | Enforcement Behavior |
| --- | ---: | --- |
| JSON-RPC header bytes | `8,192` B (`8 KiB`) | Bounded incremental header scanning, one-time pending-frame header canonicalization (`canonicalize_pending_frame`), and a zero-allocation canonical `Content-Length:<decimal>\r\n\r\n` fast path prevent `O(body * header)` fragmented-frame rescanning; over-limit rejects frame (`exit 1`) |
| JSON-RPC payload frame bytes | `4,194,304` B (`4 MiB`) | Rejects frame with transport error (`exit 1`) |
| JSON-RPC object nesting depth | `64` | Rejects payload (`-32700` parse error) |
| JSON-RPC parsed value nodes | `262,144` | Rejects payload; linear-expected object key map eliminates `O(N^2)` key DoS |
| Simultaneously open LSP documents | `64` | Distinct from 512 on-disk workspace files; `didSave` on non-open URIs is ignored; over-budget fails closed |
| Single open document / workspace file | `limits.max_source_bytes` (`1 MiB`) | Over-budget fails closed |
| Cumulative open LSP document UTF-8 bytes | `16 MiB` (`16,777,216` B) | Shared across `didOpen`, `didChange`, and open-doc `didSave`; fails closed |
| Single `didChange` `contentChanges` entries | `1,024` | Atomic all-or-nothing validation; violation terminates session cleanly to prevent stale edits |
| Workspace scan files / directories / entries per dir | `512` / `512` / `4,096` | Shared `WorkspaceScanBudget` (bytes, read-work, two-layer token+AST cap, root-cached manifests); truncated snapshots refuse cross-file rename (`-32803`) |
| Workspace scan & `references` cumulative UTF-8 bytes | `16 MiB` (`16,777,216` B) | Decoupled from per-file `1 MiB` limit; `references` is confined to `workspace_roots`/module boundaries under a full-request budget and fails closed (`-32803`) |
| Request-level binding risk/inheritance work | `2,000,000` work units | Marks index incomplete and refuses unsafe rename (`-32803`) |
| LSP formatting & Studio compat output bytes | `limits.max_output_bytes` (`4 MiB`) | Bounded `@syntax.format_file_with_comments_bounded` (`-32803` on overflow) and sequential remaining-budget `@compat.format_{text,markdown,sarif}_bounded` |
| Semantic tokens per response | `50,000` tokens | Bounded emission |
| Web IDE virtual workspace files (`cmd/studio`) | `64` files | Isolated browser Module Web Worker, zero CDN, zero `innerHTML`, `8,000 ms` watchdog |

### 6. Logical Budgets vs. OS Memory & CPU Isolation

> **Important distinction**: CueSmith's logical byte, AST-node, evaluation-step, and work-unit limits bound input sizes and algorithmic complexity inside the pure MoonBit engine, but **do not constitute an operating-system guarantee on resident memory (RSS / Working Set), wall-clock CPU time, or OOM prevention**.

For example, in measured 20-run native LSP benchmarks (`docs/benchmarks.md`, `testdata/benchmarks/v0.3.4.json`), a 500-file `large-source` workspace totaling `2.89 MiB` of logical UTF-8 CUE source observed a Windows Peak Working Set of `1,377.34 MiB` across repeated in-request AST/token/index passes.

When running CueSmith CLI or LSP against untrusted or adversarially large inputs in multi-tenant or CI environments, combine CueSmith's built-in limits with OS-level process isolation (for example Linux cgroups / `ulimit` / container memory & CPU quotas, Windows Job Objects, and wall-clock command timeouts).

### 7. Release Artifact Integrity (`SHA256SUMS`)

- Every tagged GitHub Release publishes platform CLI archives, the offline Web IDE bundle, `SHA256SUMS`, and `build-info.json` (recording exact toolchain versions, target triples, and dynamic-linker inspection results).
- Always verify downloaded archives against `SHA256SUMS` before unpacking (see [`docs/cli-install.md`](./docs/cli-install.md)).
- **Scope note**: Verifying an archive against the same-origin `SHA256SUMS` file guards against corrupted or truncated downloads; it does not by itself provide independent third-party cryptographic attestation (such as Sigstore or detached GPG signatures).
