# MoonCUE (`BigSaltyMan/mooncue`)

Pure MoonBit implementation of **CUE (Configure, Unify, Execute)**, a configuration and data constraint language engine.

See [`PLAN.md`](./PLAN.md) for the full project architecture and four-week roadmap.

## Current Scope (Phase 2 Complete — Core Lattice Evaluator & JSON Export)

MoonCUE currently implements Phases 1 and 2 in pure MoonBit with zero external dependencies beyond `moonbitlang/core`:

- **Frontend (`syntax`)**:
  - Full CUE lexer (`syntax/token.mbt`, `syntax/lexer.mbt`) with UTF-8 byte-offset spans, numeric bases & SI/IEC multipliers, normal/multiline/raw strings & bytes, nested interpolation `\(...)`, and structured `LexError` diagnostics.
  - Complete recursive-descent CUE AST & parser (`syntax/ast.mbt`, `syntax/parser.mbt`) with JSON superset support, automatic comma insertion, definitions, hidden/optional/required/pattern/aliased fields, `let` bindings, embeddings, ellipsis, comprehensions (parsed), open lists, all 7 binary precedence levels, and bounded recursion depth.
  - Canonical `cue fmt`-style formatter (`syntax/format.mbt`) with idempotent output.
- **Core Lattice Evaluator (`eval`)**:
  - Full CUE value lattice (`eval/value.mbt`): `Top` (`_`), `Bottom` (`_|_`) with structured multi-error `CueError` diagnostics and exact field dot-paths, `null`, `bool`, `int`/`float`/`number` (`BigInt` + finite `Double`), `string`, `bytes`, open/closed structs, open/closed lists, disjunctions (`|`) with defaults (`*`), and deferred validator constraints (`Constrained` / `matchN`).
  - Exact numeric, string, and bytes bounds simplification & contradiction detection (`eval/bounds.mbt`), plus a pure-MoonBit NFA regex engine (`eval/regex.mbt`) for `=~` and `!~` constraints.
  - Commutative, associative, idempotent unification (`&`) and AND-of-ORs struct closedness propagation (`eval/unify.mbt`), disjunction distribution & default resolution (`eval/disjunction.mbt`), struct & list comprehensions with chained `for`/`if`/`let` clauses and two-phase field discovery (`eval/comprehension.mbt`), cycle detection, expression evaluation (arithmetic, comparisons, interpolation, selectors, indexing, slicing, core builtins `len`, `close`, `and`, `or`, `div`, `mod`, `quo`, `rem`, `matchN`), extensible `EvalOptions` stdlib package resolver hooks (`eval_*_with_options`), and bounded `EvalLimits` resource guardrails (`eval/limits.mbt`).
- **Validation & JSON Codec (`codec`)**:
  - Concreteness checking (`check_concrete`), deterministic RFC 8259 JSON export (`export_json_value`, `export_json`) with compact or indented output and base64-encoded `bytes`, strict RFC 8259 JSON input validation (`validate_strict_json`), `vet` / `vet_json` (including `-d` definition targeting via `def_name`), and canonical evaluated-value formatting (`format_value`).
- **Root Facade API (`mooncue.mbt`)**:
  - `@mooncue.tokenize(source)` — tokenize CUE source into `Array[@syntax.Token]`
  - `@mooncue.parse(source)` — parse a CUE file into `@syntax.File`
  - `@mooncue.parse_expr(source)` — parse a standalone CUE expression into `@syntax.Expr`
  - `@mooncue.format(source)` — format CUE source into canonical `cue fmt`-style text
  - `@mooncue.eval(source, limits?)` — evaluate a CUE source string into `@eval.Value`
  - `@mooncue.eval_all(sources, limits?)` — evaluate and unify multiple CUE sources in one package scope
  - `@mooncue.vet(schema, data, def_name?, limits?)` — validate CUE data against a CUE schema and verify concreteness
  - `@mooncue.vet_json(schema, json_data, def_name?, limits?)` — validate strict JSON data against a CUE schema
  - `@mooncue.export_json(sources, limits?, indent?)` — unify CUE sources and export deterministic JSON
  - `@mooncue.format_value(val)` — format an evaluated `@eval.Value` as canonical CUE text

## Usage

```moonbit
// 1. Validate external JSON configuration against a CUE schema
let schema =
  #|#Server: {
  #|  host: string | *"127.0.0.1"
  #|  port: int & >=1 & <=65535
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

// 2. Unify base configuration with an environment overlay and export JSON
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
```

## Not Yet Implemented

The following roadmap items are planned for Phases 3–4 and are **not** yet implemented:

- Standard library package implementations (`strings`, `list`, `math`, `struct`, `regexp`, `encoding/*`, `net`, `time` — evaluator `EvalOptions.pkg_resolver` slot is ready)
- Additional codecs (`YAML` export/import and `JSON Schema` bidirectional conversion)
- Official `cue` CLI differential oracle suite
- Native CLI (`cmd/mooncue`) and zero-backend browser Lattice Playground (`cmd/playground`, `examples/web-playground`)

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

## Toolchain

- Verified locally with `moon 0.1.20260915` / `moonc v0.10.13` (`rr_moon_mod,rr_moon_pkg`) across `wasm-gc`, `js`, and `native`.
- Final hackathon release targets `moonc >= 0.10.19` and multi-target (`wasm-gc`, `js`, `native`) builds as outlined in [`PLAN.md`](./PLAN.md).

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
