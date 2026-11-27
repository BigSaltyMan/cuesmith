# MoonCUE (`BigSaltyMan/mooncue`)

Pure MoonBit implementation of **CUE (Configure, Unify, Execute)**, a configuration and data constraint language engine.

See [`PLAN.md`](./PLAN.md) for the full project architecture and four-week roadmap.

## Current Scope (Phase 4 — Core Lattice, Stdlib, Codecs, Native CLI & Differential Oracle)

MoonCUE implements a pure-MoonBit CUE engine with zero external dependencies beyond `moonbitlang/core`:

- **Frontend (`syntax`)**:
  - Full CUE lexer (`syntax/token.mbt`, `syntax/lexer.mbt`) with UTF-8 byte-offset spans, CRLF-safe comment collection (`tokenize_with_comments`), numeric bases & SI/IEC multipliers, normal/multiline/raw strings & bytes, nested interpolation `\(...)`, and structured `LexError` diagnostics.
  - Complete recursive-descent CUE AST & parser (`syntax/ast.mbt`, `syntax/parser.mbt`) with JSON superset support, automatic comma insertion, definitions, hidden/optional/required/pattern/aliased fields, `let` bindings, embeddings, ellipsis, comprehensions, open lists, all 7 binary precedence levels, and bounded recursion depth.
  - Comment-preserving canonical `cue fmt`-style formatter (`syntax/format.mbt`: `format`, `format_file_with_comments`) preserving leading, inline, between-declaration, and EOF comments with strict idempotence.
- **Core Lattice Evaluator (`eval`)**:
  - Full CUE value lattice (`eval/value.mbt`): `Top` (`_`), `Bottom` (`_|_`) with structured multi-error `CueError` diagnostics and exact field dot-paths, `null`, `bool`, `int`/`float`/`number` (`BigInt` + finite `Double`), `string`, `bytes`, open/closed structs, open/closed lists, disjunctions (`|`) with defaults (`*`), and deferred validator constraints (`Constrained` / `matchN` / `ValidatorConstraint::Builtin`).
  - Exact numeric, string, and bytes bounds simplification & contradiction detection (`eval/bounds.mbt`), plus a pure-MoonBit RE2-compatible NFA regex engine (`eval/regex.mbt`, `eval/regex_unicode.mbt`, generated reproducibly from UCD 16.0.0 via `scripts/gen_regex_unicode.py`) supporting full Simple Case Folding (`C+S`), all 39 Unicode General Category tables, all 170 Unicode Scripts, and `\p{^...}` / `\P{^...}` negation for `=~` and `!~` constraints.
  - Commutative, associative, idempotent unification (`&`) and AND-of-ORs struct closedness propagation (`eval/unify.mbt`), disjunction distribution & default resolution (`eval/disjunction.mbt`), struct & list comprehensions with chained `for`/`if`/`let` clauses and two-phase field discovery (`eval/comprehension.mbt`), cycle detection, core builtins (`len`, `close`, `and`, `or`, `div`, `mod`, `quo`, `rem`, `matchN`), `EvalConfig` stdlib package resolver & validator hooks, and bounded `EvalLimits` resource guardrails (`eval/limits.mbt`).
- **Standard Library (`builtins`)**:
  - Unified registry (`builtins/registry.mbt`: `resolve_call`, `resolve_value`, `validate_builtin`, `default_eval_config`) wired automatically into the root facade across all supported CUE standard library packages:
    - `strings`: `HasPrefix`, `HasSuffix`, `Contains`, `Split`, `Join`, `ToLower`, `ToUpper`, `TrimSpace`, `Replace`, `MinRunes`, `MaxRunes`, `ByteSlice`
    - `list`: `Contains`, `Concat`, `FlattenN`, `Sort` (`list.Ascending`, `list.Descending`), `SortStrings`, `UniqueItems`, `MinItems`, `MaxItems`, `Slice`, `Repeat`
    - `math`: `Abs`, `Ceil`, `Floor`, `Round`, `Pow`, `Sqrt`, `MultipleOf`, constants (`Pi`, `E`, `Phi`, `Sqrt2`, `Ln2`, `Ln10`, `Log2E`, `Log10E`)
    - `struct`: `MinFields`, `MaxFields`
    - `regexp`: `Match`, `Find`, `Valid`
    - `encoding/json`: `Marshal`, `Unmarshal`, `Validate`, `Indent`
    - `encoding/yaml`: `Marshal`, `Unmarshal`, `Validate`
    - `encoding/base64`: `Encode`, `Decode`
    - `encoding/hex`: `Encode`, `Decode`
    - `net`: `IP`, `IPv4`, `IPv6`, `IPCIDR`, `FQDN`
    - `time`: `Time`, `Duration`, `Format`, plus standard Go/CUE layout constants (`RFC3339`, `RFC3339Nano`, `DateOnly`, `TimeOnly`, `DateTime`, `RFC822`, `RFC822Z`, `RFC850`, `RFC1123`, `RFC1123Z`, `ANSIC`, `UnixDate`, `RubyDate`, `Kitchen`, `Stamp`, `StampMilli`, `StampMicro`, `StampNano`)
- **Validation & Codecs (`codec`)**:
  - Concreteness checking (`check_concrete`), deterministic RFC 8259 JSON export (`export_json_value`, `export_json`) with compact or indented output and base64-encoded `bytes`, strict RFC 8259 JSON input validation (`validate_strict_json`), YAML 1.2 Core Schema parser & deterministic emitter (`vet_yaml`, `export_yaml`), `vet` / `vet_json` / `vet_yaml` (including `-d` definition targeting via `def_name`), and canonical evaluated-value formatting (`format_value`).
- **CLI & Differential Oracle (`cli`, `cmd/mooncue`, `testdata/oracle`)**:
  - Pure 3-target CLI dispatcher (`cli/cli.mbt`) + standalone native binary (`cmd/mooncue/main.mbt`, portable C11 OS I/O shim `cmd/mooncue/io_native.c`, cross-platform builder `scripts/build_cli.py`, real-subprocess E2E suite `scripts/test_cli_native.py`) providing `eval`, `vet` (with `-d`, multi-data isolation, and `--json`), `export`, `def`, comment-preserving atomic `fmt`, `version`, and `help` — see [`docs/cli.md`](./docs/cli.md).
  - 200+ vector differential oracle suite (`scripts/differential_oracle.py`, `testdata/oracle/`) validating MoonCUE against pinned official `cue v0.12.1`, backed by a 3-platform GitHub Actions CI matrix (`ubuntu-latest`, `windows-latest`, `macos-latest`).
- **Root Facade API (`mooncue.mbt`)**:
  - `@mooncue.tokenize(source)` — tokenize CUE source into `Array[@syntax.Token]`
  - `@mooncue.parse(source)` — parse a CUE file into `@syntax.File`
  - `@mooncue.parse_expr(source)` — parse a standalone CUE expression into `@syntax.Expr`
  - `@mooncue.format(source)` — format CUE source into canonical `cue fmt`-style text
  - `@mooncue.eval(source, limits?)` — evaluate a CUE source string into `@eval.Value` with stdlib support and determined builtin constraint checks
  - `@mooncue.eval_all(sources, limits?)` — evaluate and unify multiple CUE sources in one package scope
  - `@mooncue.vet(schema, data, def_name?, limits?)` — validate CUE data against a CUE schema and verify concreteness
  - `@mooncue.vet_json(schema, json_data, def_name?, limits?)` — validate strict JSON data against a CUE schema
  - `@mooncue.vet_yaml(schema, yaml_data, def_name?, limits?)` — validate YAML 1.2 Core Schema data against a CUE schema
  - `@mooncue.export_json(sources, limits?, indent?)` — unify CUE sources and export deterministic JSON
  - `@mooncue.export_yaml(sources, limits?)` — unify CUE sources and export deterministic YAML 1.2 Core Schema text
  - `@mooncue.format_value(val)` — format an evaluated `@eval.Value` as canonical CUE text

### Implementation & Scope Notes

- **YAML 1.2 Core Schema subset**: `vet_yaml`, `export_yaml`, and `encoding/yaml` support single-document YAML 1.2 Core Schema with string mapping keys; CUE `bytes` values export as base64-encoded strings and decode back as `string` (matching JSON round-trip behavior). Multi-document streams, anchors/aliases, and non-string mapping keys are out of scope.
- **`list.Sort`**: Supports `list.Ascending`, `list.Descending`, and `list.SortStrings`; custom CUE comparator structs (`{x: _, y: _, less: ...}`) are not yet supported.
- **`math.MultipleOf`**: Uses exact `BigInt` arithmetic for `int` inputs and IEEE-754 `Double` precision for `float` inputs.
- **Pre-1.0 enum note**: `@eval.ValidatorConstraint::Builtin(String, String, Array[Value])` is an additive pre-1.0 variant supporting deferred stdlib builtin validators alongside `MatchN`.

## Usage

```moonbit
// 1. Validate external JSON or YAML configuration against a CUE schema with stdlib validators
let schema =
  #|import (
  #|  "net"
  #|  "time"
  #|)
  #|#Server: {
  #|  host: net.IPv4 | *"127.0.0.1"
  #|  port: int & >=1 & <=65535
  #|  timeout: time.Duration | *"30s"
  #|  tls?: bool
  #|}
  #|server: #Server
let data =
  #|{"server": {"port": 8080}}

match @mooncue.vet_json(schema, data) {
  Ok(val) => println(@mooncue.format_value(val))
  Err(errs) =>
    for err in errs {
      println(err.format())
    }
}

let yaml_data =
  #|server:
  #|  host: 10.0.0.1
  #|  port: 8443
  #|  timeout: 1m
match @mooncue.vet_yaml(schema, yaml_data) {
  Ok(val) => println(@mooncue.format_value(val))
  Err(errs) =>
    for err in errs {
      println(err.format())
    }
}

// 2. Unify base configuration with an environment overlay and export JSON or YAML
let base_cue =
  #|#Service: {
  #|  name: string
  #|  replicas: int & >=1 | *1
  #|  env: "dev" | "staging" | "prod" | *"dev"
  #|}
  #|service: #Service & {name: "api"}
let prod_overlay_cue =
  #|service: {
  #|  replicas: 4
  #|  env: "prod"
  #|}

match @mooncue.export_json([base_cue, prod_overlay_cue], indent=2) {
  Ok(json_text) => println(json_text)
  Err(errs) =>
    for err in errs {
      println(err.format())
    }
}

match @mooncue.export_yaml([base_cue, prod_overlay_cue]) {
  Ok(yaml_text) => println(yaml_text)
  Err(errs) =>
    for err in errs {
      println(err.format())
    }
}
```

## Not Yet Implemented

The following roadmap items are planned for the final milestone (Commit 7) and are **not** yet implemented:

- Bidirectional `JSON Schema` import/export codec and `import-schema` CLI subcommand
- Zero-backend browser Lattice Playground (`cmd/playground`, `examples/web-playground`)
- Bilingual documentation, end-to-end examples, and final release audit

## Development Commands

Format code and check formatting without modifying files:

```sh
moon fmt
moon fmt --check
```

Run strict typechecking (`--deny-warn`) and tests across all 3 targets:

```sh
moon check --deny-warn --target wasm-gc
moon test --target wasm-gc

moon check --deny-warn --target js
moon test --target js

moon check --deny-warn --target native
moon test --target native
```

Build the native CLI, run real-subprocess E2E tests, and run the differential oracle (see [`docs/cli.md`](./docs/cli.md)):

```sh
python3 scripts/build_cli.py
python3 scripts/test_cli_native.py
python3 scripts/differential_oracle.py --mode self
```

## Toolchain

- Verified locally with `moon 0.1.20260915` / `moonc v0.10.13` (`rr_moon_mod,rr_moon_pkg`) across `wasm-gc`, `js`, and `native`.
- Final hackathon release targets `moonc >= 0.10.19` and multi-target (`wasm-gc`, `js`, `native`) builds as outlined in [`PLAN.md`](./PLAN.md).

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
