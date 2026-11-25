# MoonCUE (`BigSaltyMan/mooncue`)

Pure MoonBit implementation of **CUE (Configure, Unify, Execute)**, a configuration and data constraint language engine.

See [`PLAN.md`](./PLAN.md) for the full project architecture and four-week roadmap.

## Current Scope (Phase 1 Complete — `syntax` Package & Root Facade)

Phase 1 implements the full pure-MoonBit CUE frontend with zero external dependencies beyond `moonbitlang/core`:

- **Full CUE lexer** (`syntax/token.mbt`, `syntax/lexer.mbt`):
  - Line comments (`//`), 0-based UTF-8 byte offsets with 1-based line/column spans (`Position`, `Span`), and structured lexical diagnostics (`LexError`, `LexErrorKind`)
  - Identifiers, definitions (`#Def`), hidden fields (`_hidden`), hidden definitions (`_#Def`), top (`_`), bottom (`_|_`), and keywords (`null`, `true`, `false`, `package`, `import`, `let`, `for`, `in`, `if`)
  - Numeric literals: decimal, `0x` hex, `0o` octal, `0b` binary (with `_` separators), SI/IEC multipliers (`K`, `M`, `G`, `T`, `P`, `Ki`, `Mi`, `Gi`, `Ti`, `Pi`), scientific notation, and leading/trailing-dot floats
  - Normal, multiline (`"""..."""`, `'''...'''` with CUE indentation stripping), and raw (`#"..."#`, `##"""..."""##`, `#'...'#`) strings & bytes literals, arbitrary nested string/bytes interpolation `\(...)`, and full Unicode (`\uXXXX`, `\UXXXXXXXX`) and byte (`\xXX`, `\NNN`) escape decoding
  - Operators (`&&`, `||`, `&`, `|`, bounds `< <= > >= !=`, regex `=~ !~`, arithmetic, defaults `*`) and attributes `@name(...)`
- **Complete CUE AST & recursive-descent parser** (`syntax/ast.mbt`, `syntax/parser.mbt`):
  - Strict JSON superset compatibility and automatic comma insertion from token line spans
  - File-level attributes, `package` clauses, and single/grouped/aliased `import` declarations
  - Definitions, hidden, optional (`?`), required (`!`), quoted, dynamic (`(expr)`, `"\(k)"`), pattern (`[string]: T`), chained shorthand (`a: b: c`), and aliased (`X=a: v`) fields; `let` bindings; embeddings; ellipsis (`...`); struct & list comprehensions (`for`, `if`, `let`)
  - Open lists (`[T, ...U]`), selectors, indexing, slicing, calls, expression aliases (`X=expr`), all 7 CUE binary precedence levels (including contextual `div`/`mod`/`quo`/`rem`), unified `SyntaxError` diagnostics (`Lex`/`Parse`) with exact `Span` and `message()`, and a bounded recursion depth guard
- **Canonical `cue fmt`-style formatter** (`syntax/format.mbt`):
  - `format`, `format_file`, and `format_expr` with tab indentation, minimal precedence-aware parenthesization, collision-safe unary and alias formatting, and idempotent output (`format(format(src)) == format(src)`)
- **Root facade API** (`mooncue.mbt`):
  - `@mooncue.tokenize(source)` — tokenize CUE source into `Array[@syntax.Token]`
  - `@mooncue.parse(source)` — parse a CUE file into `@syntax.File`
  - `@mooncue.parse_expr(source)` — parse a standalone CUE expression into `@syntax.Expr`
  - `@mooncue.format(source)` — parse and format CUE source into canonical `cue fmt`-style text
- **Tests & multi-target CI**:
  - Positive and negative test suites across lexer, parser, formatter, and root facade (`syntax/lexer_test.mbt`, `syntax/parser_test.mbt`, `syntax/format_test.mbt`, `mooncue_test.mbt`), covering strict JSON superset documents, error spans, formatting idempotency, and realistic Kubernetes/CI CUE round-trips
  - GitHub Actions CI (`.github/workflows/ci.yml`) checking formatting and running `--deny-warn` checks and tests on `wasm-gc`, `js`, and `native`

## Usage

```moonbit
let src =
  #|package config
  #|
  #|#Server: {
  #|  host: string | *"127.0.0.1"
  #|  port: int & >=1 & <=65535
  #|  tls?: bool
  #|}
  #|
  #|server: #Server & {port: 8080}

match @mooncue.parse(src) {
  Ok(file) => {
    // Inspect parsed package clause, imports, and declarations
    ignore(file.decls.length())
  }
  Err(err) => println(err.message())
}

match @mooncue.format(src) {
  Ok(formatted) => println(formatted)
  Err(err) => println(err.message())
}
```

## Not Yet Implemented

The following roadmap items are planned for Phases 2–4 and are **not** yet implemented:

- Lattice evaluator (`eval`): value unification (`&`), disjunction (`|`) and default propagation, numeric/regex bounds simplification, comprehension evaluation, cycle detection, and bounded `EvalLimits`
- Closedness semantics (`#Definition`, `close(...)`, `...`, pattern constraints)
- Global builtins and standard library packages (`strings`, `list`, `math`, `struct`, `regexp`, `encoding/*`, `net`, `time`)
- Codecs (`JSON` / `YAML` export, `vet` validation, JSON Schema conversion) and official `cue` CLI differential oracle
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
