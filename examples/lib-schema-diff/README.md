# MoonBit Library Example: Cross-Format Schema Compatibility & SARIF 2.1.0 (`lib-schema-diff`)

This standalone MoonBit executable demonstrates embedding CueSmith's semantic schema-compatibility engine (`BigSaltyMan/cuesmith/compat`) to detect breaking OpenAPI 3.0 / CUE schema changes and render human text, GitHub-Flavored Markdown PR summaries, JSON, and SARIF 2.1.0 reports across `wasm-gc`, `js`, and `native`.

## What It Demonstrates

1. **OpenAPI 3.0 breaking-change detection (`@cuesmith.diff_schema`)**: detects a newly required field (`currency`) and removed enum branch (`shipped`), plus a compatible optional field (`traceId`), rendering text, Markdown, and SARIF 2.1.0 (`CS001`–`CS022`).
2. **Compatible CUE schema evolution**: verifies adding an optional field (`region?`) on a closed struct reports `compatible: true` (`breaking_count: 0`) in JSON output.

## Running Across All 3 Targets

From the repository root:

```sh
cd examples/lib-schema-diff

moon fmt --check
moon check --deny-warn --target wasm-gc .
moon check --deny-warn --target js .
moon check --deny-warn --target native .

moon run --target wasm-gc .
moon run --target js .
moon run --target native .
```
