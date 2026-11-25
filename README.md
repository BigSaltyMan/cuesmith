# MoonCUE (`BigSaltyMan/mooncue`)

Pure MoonBit implementation of **CUE (Configure, Unify, Execute)**, a configuration and data constraint language engine.

See [`PLAN.md`](./PLAN.md) for the full project architecture and four-week roadmap.

## Current Scope (Phase 1 — Initial Lexer Slice)

This repository is at its initial Phase 1 milestone and currently includes:

- **MoonBit module skeleton**: `moon.mod`, root facade package (`moon.pkg`, `mooncue.mbt`), and `syntax` package (`syntax/moon.pkg`).
- **Source positions and spans**: 0-based UTF-8 byte offsets with 1-based line and column tracking (`Position`, `Span`).
- **Focused CUE lexer slice** (`syntax/token.mbt`, `syntax/lexer.mbt`):
  - Whitespace and `//` line comment skipping with accurate line/column tracking
  - Identifiers, definitions (`#Def`), hidden fields (`_hidden`), hidden definitions (`_#Def`), top (`_`), bottom (`_|_`), and core keywords (`null`, `true`, `false`, `package`, `import`, `let`, `for`, `in`, `if`)
  - Integer literals (decimal, `0x` hex, `0o` octal, `0b` binary, with `_` separators) and decimal floating-point literals
  - Double-quoted string literals with standard escape sequences
  - Core punctuation and operators (`{ } [ ] ( ) : , . ... & | * ? ! = == != < <= > >= =~ !~ + - /`)
  - Structured lexical diagnostics (`LexError`, `LexErrorKind`)
- **Focused unit tests** (`syntax/lexer_test.mbt`, `mooncue_test.mbt`) and minimal GitHub Actions CI (`.github/workflows/ci.yml`).

### Not Yet Implemented

The following roadmap items are planned for subsequent Phase 1–4 milestones and are **not** yet implemented:

- Full lexer features (multiline/raw strings, byte literals, string interpolation `\(...)`, SI/IEC number suffixes, automatic comma insertion)
- Recursive-descent parser, AST, and code formatter (`fmt`)
- Lattice evaluator (`eval`), closedness, comprehensions, builtins, codecs (`JSON` / `YAML` / JSON Schema), native CLI, and browser playground

## Development Commands

Run locally with the installed MoonBit toolchain:

```sh
moon fmt
moon check
moon test
```

Check formatting without modifying files:

```sh
moon fmt --check
```

## Toolchain

- Verified locally with `moon 0.1.20260915` / `moonc v0.10.13` (`rr_moon_mod,rr_moon_pkg`).
- Final hackathon release targets `moonc >= 0.10.19` and multi-target (`wasm-gc`, `js`, `native`) builds as outlined in [`PLAN.md`](./PLAN.md).

## License

Licensed under the [Apache License, Version 2.0](./LICENSE).
