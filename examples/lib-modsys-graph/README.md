# MoonBit Library Example: In-Memory `cue.mod` Evaluation, Dependency Graph & Equivalence-Proved `trim` (`lib-modsys-graph`)

This standalone MoonBit executable demonstrates embedding CueSmith's sandboxed module system (`BigSaltyMan/cuesmith/modsys`) and equivalence-self-proved trimmer (`BigSaltyMan/cuesmith/trim`) with zero ambient OS filesystem access across `wasm-gc`, `js`, and `native`.

## What It Demonstrates

1. **Sandboxed `cue.mod` evaluation (`@cuesmith.eval_memory_module`)**: evaluates a multi-package module (`cue.mod/module.cue`, `common/types.cue`, `app/service.cue`) entirely in memory.
2. **Deterministic dependency graphs (`@cuesmith.dep_graph_memory`)**: renders both Mermaid (`format_dep_graph_mermaid`) and RFC 8259 JSON (`format_dep_graph_json`) graphs with `--include-stdlib` (`include_stdlib=true`).
3. **Post-trim equivalence self-proof (`@cuesmith.trim`)**: prunes redundant concrete default fields (`host: "127.0.0.1"`) while preserving non-default overrides (`port: 9090`) and verifying `proof_verified == true`.

## Running Across All 3 Targets

From the repository root:

```sh
cd examples/lib-modsys-graph

moon fmt --check
moon check --deny-warn --target wasm-gc .
moon check --deny-warn --target js .
moon check --deny-warn --target native .

moon run --target wasm-gc .
moon run --target js .
moon run --target native .
```
