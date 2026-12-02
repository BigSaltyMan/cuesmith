# Changelog

All notable changes to **CueSmith (`BigSaltyMan/cuesmith`)** are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.1.0] - Unreleased

Initial pre-release of **CueSmith**, a pure-MoonBit (`moonc >= 1.0.0-rc1`) implementation of the CUE (Configure, Unify, Execute) configuration and constraint language toolchain targeting `wasm-gc`, `js`, and `native` with zero external library dependencies beyond `moonbitlang/core`.

### Added

- **Frontend (`syntax`)**:
  - Complete CUE lexer (`syntax/token.mbt`, `syntax/lexer.mbt`) with UTF-8 byte-offset spans, CRLF-safe comment collection (`tokenize_with_comments`), numeric bases (`0x`/`0o`/`0b`), `_` digit separators, SI/IEC multipliers (`K`..`P`, `Ki`..`Pi`), single/multiline/raw strings and bytes, nested `\(...)` interpolation, and structured `LexError` diagnostics.
  - Full recursive-descent CUE parser & AST (`syntax/ast.mbt`, `syntax/parser.mbt`) with strict JSON superset compatibility, automatic comma insertion, definitions (`#Def`), hidden/optional/required/dynamic/pattern/aliased fields, `let` bindings, embeddings, ellipsis, struct & list comprehensions, all 7 binary operator precedence levels, and bounded recursion depth (`MAX_PARSE_DEPTH = 128`).
  - Comment-preserving canonical `cue fmt`-style formatter (`syntax/format.mbt`: `format`, `format_file`, `format_file_with_comments`, `format_expr`) with verified idempotence.
- **Core Value Lattice Evaluator (`eval`)**:
  - Full CUE value lattice (`eval/value.mbt`): `Top` (`_`), `Bottom` (`_|_`) with 14 structured `CueErrorKind` variants and iterative dot-path collection, `null`, `bool`, exact arbitrary-precision `int` (`BigInt`), normalized finite `float` (`Double`), `string`, `bytes`, open/closed structs, open/closed lists, disjunctions with defaults, and deferred `Constrained` validators (`MatchN` and `Builtin`).
  - Exact numeric, string, and bytes bounds simplification, predeclared numeric types (`uint`, `int8`..`int128`, `uint8`..`uint128`, `rune`, `float32`, `float64`), and contradiction detection (`eval/bounds.mbt`).
  - Pure-MoonBit RE2-compatible Thompson NFA regex engine (`eval/regex.mbt`, `eval/regex_unicode.mbt`, reproducible generator `scripts/gen_regex_unicode.py` from SHA-256-verified Unicode 16.0.0 UCD) with linear-time `O(states * chars)` execution, Simple Case Folding (`C+S`), all 39 General Categories, all 170 Unicode Scripts, and `\p{^...}` / `\P{^...}` negation.
  - Commutative, associative, idempotent unification (`&`) and AND-of-ORs struct closedness propagation (`eval/unify.mbt`), distributive disjunctions with default resolution and `AmbiguousDefault` detection (`eval/disjunction.mbt`), lattice subsumption (`eval/subsumes.mbt`: `subsumes`, `subsumes_with_options`, `SubsumesOptions { final_mode, ignore_closed }`, discrete `Int` normalization, conservative NFA regex checks, and closedness/`AllowedSet` subsumption), two-phase struct & list comprehensions with chained `for`/`if`/`let` clauses (`eval/comprehension.mbt`), cycle detection with outer-cycle cache unpoisoning (`eval/eval.mbt`), all 9 global built-ins (`len`, `close`, `and`, `or`, `div`, `mod`, `quo`, `rem`, `matchN`), and bounded `EvalLimits` guardrails (`eval/limits.mbt`).
- **Standard Library (`builtins`)**:
  - Unified stdlib registry (`builtins/registry.mbt`: `resolve_call`, `resolve_value`, `validate_builtin`, `default_eval_config`) covering 11 packages: `strings`, `list`, `math`, `struct`, `regexp`, `encoding/json`, `encoding/yaml`, `encoding/base64`, `encoding/hex`, `net`, and `time`.
- **Validation & Codecs (`codec`)**:
  - Concreteness checking (`check_concrete`), deterministic RFC 8259 JSON serialization and strict RFC 8259 input validation (`codec/export.mbt`), single-document YAML 1.2 Core Schema parser & deterministic emitter (`codec/yaml.mbt`), `vet` / `vet_json` / `vet_yaml` with `-d` definition targeting (`codec/vet.mbt`), canonical evaluated-value formatting (`format_value`), and bidirectional JSON Schema Draft-07 / Draft 2020-12 import & export (`codec/json_schema.mbt`).
- **Module System & Cross-Package Resolution (`modsys`, `eval`)**:
  - Added pure 3-target `modsys/` package (`modsys/modsys.mbt`) with sandboxed `ModuleFs`, in-memory `MemoryFs`, `cue.mod/module.cue` upward discovery and parsing, directory package aggregation (`_tool.cue` exclusion, `:pkg` qualifiers, basename disambiguation, ancestor directory inheritance), local and vendored `cue.mod/{pkg,gen,usr}/...` import resolution, DFS topological dependency ordering, `ImportCycle` chain diagnostics, fail-closed symlink/path-escape checks, and `ModLimits` resource caps (`DEFAULT_MAX_MOD_FILES = 256`, `DEFAULT_MAX_PACKAGES = 64`, `DEFAULT_MAX_IMPORT_DEPTH = 32`, `DEFAULT_MAX_DIR_ENTRIES = 4096`).
  - Extended `eval/eval.mbt` (`PackageUnit`, `EvalConfig::package_deps`, `eval_package_graph_with_config`, `preload_package_deps`, `strip_hidden_fields`) to evaluate topological dependency graphs with cumulative AST node accounting and package-private `_hidden` / `_#HiddenDef` isolation.
- **Equivalence-Verified Trimming (`trim`)**:
  - Added pure 3-target `trim/` package (`trim/trim.mbt`: `trim_source`, `trim_against_schema`, `trim_sources`, `trim_package`, `unified_diff`, `TrimOptions`, `DEFAULT_MAX_TRIM_PROBES = 256`, `TrimError`, `TrimErrorKind`, `TrimFileResult`, `TrimResult`) removing redundant concrete fields implied by schemas, defaults, patterns, or comprehensions.
  - Enforces Duplicate Concrete Sibling Guard (`SchemaContributors`), conservative preservation of `#Def`, `_hidden`, `_#HiddenDef`, `?`, `!`, `@attr`, aliases, dynamic/pattern labels, `let`, embeddings, ellipsis, comprehensions, and `lhs & {}` wrappers, comment-preserving formatting, and mandatory fail-closed post-trim re-parse + re-evaluation equivalence self-proof (`EquivalenceProofFailed`).
- **Root Facade (`cuesmith.mbt`)**:
  - High-level API across 8 public `.mbti` packages: `tokenize`, `parse`, `parse_expr`, `format`, `eval`, `eval_all`, `eval_module_package`, `eval_memory_module`, `subsumes`, `trim`, `trim_against_schema`, `vet`, `vet_json`, `vet_yaml`, `export_json`, `export_yaml`, `import_json_schema`, `export_json_schema`, and `format_value`.
- **Native CLI (`cli`, `cmd/cuesmith`)**:
  - Pure 3-target CLI dispatcher (`cli/cli.mbt`) + standalone native executable (`cmd/cuesmith/main.mbt`, portable C11 I/O shim `cmd/cuesmith/io_native.c` including `cuesmith_path_kind`, `cuesmith_list_dir`, `cuesmith_getcwd`, and `cuesmith_read_file_nofollow`, builder `scripts/build_cli.py`, real-subprocess E2E suite `scripts/test_cli_native.py`) providing `eval`, `vet` (`-d`, multi-data isolation, `--json`), `export`, `def`, comment-preserving symlink-safe atomic `fmt` (`--check`), semantic-equivalence-verified `trim` (`--diff`, `--check`, `-w`/`--write`), `import-schema`, `export-schema`, `version`, and `help`, with directory and `cue.mod` package target support (`./app`, `./multi:alpha`).
- **Differential Oracle, Red-Team Testing & CI**:
  - 302-vector differential oracle (`scripts/differential_oracle.py`, `testdata/oracle/01_scalars_bounds.json` through `10_trim.json`) verified against pinned official `cue v0.12.1` (`279 common`, `22 cuesmith_ext`, `1 known_diff`).
  - Multi-target (`wasm-gc`, `js`, `native`) and 3-OS (`ubuntu-latest`, `windows-latest`, `macos-latest`) GitHub Actions CI matrix.
- **Zero-Backend Web IDE (`cmd/studio`, `examples/web-ide`)**:
  - Foreign-library ESM bridge (`cmd/studio/studio.mbt`, `scripts/build_studio.py`, `scripts/test_studio.py`) powering the zero-backend browser CueSmith Web IDE inside a Module Web Worker.
- **Examples & Documentation**:
  - Runnable examples: `examples/basic-vet/` (CLI `vet` + standalone MoonBit consumer), `examples/k8s-template/` (multi-environment Kubernetes Deployment unification), `examples/json-schema-import/` (Draft 2020-12 JSON Schema import + `vet` workflow), `examples/multi-pkg-mod/` (multi-package `cue.mod` cross-package workflow), and `examples/web-ide/` (offline CueSmith Web IDE).
  - Reference documentation: `docs/language-support.md`, `docs/architecture.md`, `docs/builtins.md`, and `docs/cli.md`.
