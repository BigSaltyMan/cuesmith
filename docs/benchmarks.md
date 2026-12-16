# CueSmith Benchmarks & Performance Methodology

This document records reproducible, quiet-machine **20-run** benchmarks for both the native CLI (`scripts/bench.py`, compared against official `cue v0.12.1` with verified output semantic equivalence) and the multi-file workspace LSP 3.17 language server (`scripts/bench_lsp.py`, compared against published **`v0.3.3`** [`db1378fa`], plus over-budget `>16 MiB` fail-closed verification).

All numbers below were measured on the same machine and toolchain from clean `core.autocrlf=false` detached worktrees (`tracked_worktree_dirty: false`) and exported directly to a sanitized benchmark summary JSON at [`testdata/benchmarks/v0.3.4.json`](../testdata/benchmarks/v0.3.4.json) before transcription. They describe the measured environment and do not constitute a universal performance guarantee across hardware or workloads.

---

## 1. Measurement Environment & Binary Provenance

| Field | Value |
| --- | --- |
| **OS / Architecture** | `Windows-11-10.0.26300-SP0` (`AMD64`) |
| **Python** | `3.14.6` |
| **MoonBit Toolchain** | `moonc v1.0.0-rc1+3c0520448` (`moon 0.1.20261126`) |
| **Measured Source Commit** | `a79677658752e706f73b384d9ca15f44965dbc15` (`tracked_worktree_dirty: false`; `v0.3.4` frozen engine commit, zero `.mbt`/`.c` edits between this commit and release docs) |
| **Warmup / Measured Runs** | `warmup = 3`, `runs = 20` per workload / scale |
| **Primary Binary (`cuesmith 0.3.4`, `a796776`)** | SHA-256: `f20c4ee735b71bfe98422b57591ca49aecc131dc807033f58a5e917d0a1a4b8d` |
| **Primary LSP Baseline (`cuesmith 0.3.3`, `db1378fa`)** | SHA-256: `3ceacce6d2b0ca41871ee5e6aaa2e1a9fa4355f4b26a72d09f99dad798df5094` |
| **Official CLI Reference (`cue version v0.12.1`)** | SHA-256: `acd40d874732f51b6df63c4ff75fae7a2d9b2b508aafe005831fbce1f5b1a936` |
| **Sanitized Benchmark Summary JSON** | [`testdata/benchmarks/v0.3.4.json`](../testdata/benchmarks/v0.3.4.json) (per-workload/scale Min/P50/P95/Mean/Max statistics & provenance) |

---

## 2. Native CLI End-to-End Wall-Clock Latency (`scripts/bench.py`)

**Methodology**: End-to-end native CLI wall-clock latency (includes OS process startup; build time excluded) across 6 immutable workloads under `examples/`. All 20 measured runs are symmetrically verified for cross-run output stability outside the timing window. For every comparable workload (`eval`, `vet`, `fmt`), `scripts/bench.py --compare-cue --cue-bin ...` verifies output semantic equivalence between `cuesmith` and official `cue v0.12.1`:

- `eval`: parses JSON outputs with Python `decimal.Decimal` (no IEEE-754 float precision loss) and verifies cross-run stability plus exact structural and numeric equality (`json_decimal_exact`).
- `vet`: verifies identical pass/fail exit semantics on the exact same input (`exit_pass_fail_match`).
- `fmt`: verifies UTF-8 validity, idempotence of both formatters, bidirectional cross-parsing (`cuesmith fmt` accepts `cue` output AND `cue fmt` accepts `cuesmith` output), and a complete 3×2 semantic equivalence matrix evaluating original unmodified, `cuesmith`-formatted, and `cue`-formatted module copies under both `cuesmith eval --out json` and `cue eval --out json` (`valid_idempotent_cross_parsed_and_3x2_semantically_equal`; does not require byte-identical whitespace).
- `diff-schema`, `trim --check`, and `graph`: explicitly marked `skipped` with reason because official `cue` does not provide equivalent subcommand modes.

| Workload | Description | Min (ms) | Median (ms) | P95 (ms) | Mean (ms) | Official `cue v0.12.1` Median (ms) | Ratio (`cuesmith/cue`) | Semantic Equivalence |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `eval` | Evaluate multi-pkg module `./app` to concrete JSON | 29.73 | **32.68** | 33.64 | 32.85 | 50.87 | **0.64x** | verified (`json_decimal_exact`) |
| `vet` | Validate multi-pkg module `./app` constraints | 31.40 | **32.33** | 35.45 | 32.84 | 51.13 | **0.63x** | verified (`exit_pass_fail_match`) |
| `diff-schema` | OpenAPI v1 vs v2 breaking schema diff (`--format json`) | 31.72 | **32.42** | 33.94 | 32.60 | skipped | — | skipped (no equivalent cross-format `diff-schema` CI gate in official `cue`) |
| `trim` | Equivalence-proven `trim --check` on multi-pkg `./app` | 33.91 | **36.00** | 37.34 | 35.91 | skipped | — | skipped (official `cue trim` has no read-only `--check` mode with equivalence self-proof) |
| `graph` | Resolve package dependency graph JSON (`--include-stdlib`) | 30.21 | **32.25** | 33.40 | 32.00 | skipped | — | skipped (no equivalent `graph --format json --include-stdlib` subcommand in official `cue`) |
| `fmt` | Format CUE source via immutable stdin stream | 26.65 | **27.75** | 43.76 | 29.62 | 46.10 | **0.60x** | verified (`valid_idempotent_cross_parsed_and_3x2_semantically_equal`) |

Across all three comparable short-lived CLI invocations, `cuesmith 0.3.4` completed in **27.75–32.68 ms** median wall-clock time versus **46.10–51.13 ms** for official `cue v0.12.1` (`0.60x–0.64x`, i.e., **1.56x–1.66x faster**, likely reflecting lower native startup overhead on small multi-package modules).

---

## 3. Multi-File Workspace LSP 3.17 Benchmark (`scripts/bench_lsp.py`)

**Methodology**: Launches a dedicated native `cuesmith lsp` stdio subprocess per `(workload, scale)` on deterministic synthetic multi-package `cue.mod` workspaces, comparing `cuesmith 0.3.4` (`a796776`) directly against published `cuesmith 0.3.3` (`db1378fa`) on the same machine:

- **`standard`**: realistic multi-package service workspace (`schema/` + 10/40/100 service packages; 50/200/500 business `.cue` files).
- **`risk-dense`**: same topology plus per-file static string-selector risks scaling `idx.risks` linearly with workspace size while keeping `#Service` isolated and verifying fail-closed rejection (`-32803`) on risky fields.
- **`large-source`**: realistic multi-field service/config CUE workspace totaling `0.28 MiB` (50 files), `1.15 MiB` (200 files), and `2.89 MiB` (500 files, `3,026,406` UTF-8 bytes) — exercising the decoupled per-file (`1 MiB`) vs. cumulative workspace (`16 MiB`) source budget.

Each cell waits for a zero-diagnostic `publishDiagnostics` barrier (`cold_open_ms`), validates exact affected URIs (`50`/`200`/`500`) and edit counts/ranges (`51`/`201`/`501`) on `textDocument/rename`, measures single-file `textDocument/semanticTokens/full` (`520` B / `69` tokens) explicitly as a single-file metric, and reads OS-tracked peak process memory (`PeakWorkingSetSize` on Windows, `VmHWM` on Linux, sampled `ps -o rss=` on macOS).

| Workload | `.cue` Files (Pkgs) | Logical Source | Cold Open (ms) | `workspace/symbol` P50/P95 (ms) | `prepareRename` P50/P95 (ms) | `rename` P50/P95 (ms) | `v0.3.3` `rename` P50/P95 (ms) | `rename` Speedup | `semanticTokens` [1 file] P50/P95 (ms) | Peak Working Set (`v0.3.3`) |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `standard` | 50 (11) | 10,663 B (0.01 MiB) | 29.47 | 19.58 / 21.10 | 28.52 / 30.48 | **44.61** / 49.88 | 51.17 / 56.38 | **1.15x** | 1.47 / 1.99 | 17.19 MiB (19.16) |
| `standard` | 200 (41) | 41,862 B (0.04 MiB) | 30.87 | 72.73 / 80.18 | 114.13 / 122.21 | **191.08** / 203.14 | 205.19 / 226.10 | **1.07x** | 1.46 / 1.77 | 33.32 MiB (40.62) |
| `standard` | 500 (101) | 104,262 B (0.10 MiB) | 29.41 | 183.82 / 196.12 | 286.37 / 308.65 | **484.50** / 509.42 | 522.64 / 564.06 | **1.08x** | 1.44 / 1.86 | 64.73 MiB (84.36) |
| `risk-dense` | 50 (11) | 23,991 B (0.02 MiB) | 31.94 | 23.85 / 26.00 | 39.33 / 43.52 | **64.18** / 70.69 | 75.05 / 81.48 | **1.17x** | 1.48 / 2.05 | 22.60 MiB (24.58) |
| `risk-dense` | 200 (41) | 95,990 B (0.09 MiB) | 29.47 | 91.13 / 98.54 | 158.11 / 166.51 | **283.69** / 300.77 | 312.94 / 337.32 | **1.10x** | 1.57 / 2.00 | 54.60 MiB (62.98) |
| `risk-dense` | 500 (101) | 239,990 B (0.23 MiB) | 29.36 | 231.88 / 240.82 | 399.52 / 447.41 | **742.72** / 774.57 | 783.79 / 831.27 | **1.06x** | 1.55 / 1.95 | 118.08 MiB (141.50) |
| `large-source` | 50 (11) | 297,607 B (0.28 MiB) | 29.98 | 179.61 / 226.24 | 282.83 / 293.97 | **593.01** / 665.21 | 812.41 / 861.23 | **1.37x** | 1.68 / 2.17 | 144.20 MiB (147.29) |
| `large-source` | 200 (41) | 1,207,206 B (1.15 MiB) | 30.36 | 606.06 / 633.20 | 1,333.10 / 1,380.28 | **2,788.63** / 2,932.15 | 3,668.11 / 4,126.72 | **1.32x** | 1.52 / 1.88 | 552.24 MiB (564.18) |
| `large-source` | 500 (101) | 3,026,406 B (2.89 MiB) | 33.58 | 1,559.33 / 1,604.64 | 3,499.04 / 3,865.57 | **7,363.14** / 8,324.82 | 9,013.95 / 9,528.69 | **1.22x** | 1.48 / 2.04 | 1,377.34 MiB (1,404.55) |

### Over-Budget (`>16 MiB`) Fail-Closed Verification

`bench_lsp.py --verify-over-budget` also constructed a 19-file workspace (one small `main.cue` plus 18 padded files containing `980,000` bytes of padding each) totaling **`17,640,724` bytes (`16.82 MiB`)** where every individual file is `< 1 MiB`, confirming that `prepareRename` returns `null` and `rename` fails closed with JSON-RPC error **`-32803`** (`"cannot rename safely with incomplete workspace: workspace scan truncated at resource limit"`).

---

## 4. Honest Interpretation Notes

1. **Consistent `v0.3.4` vs. `v0.3.3` rename speedups & memory reductions**:
   - Alongside `v0.3.4`'s root-cached budgeted manifest loading (with `Some(None)` negative caching), iterative contiguous `And`-chain deduplication, `embed_scopes_cache` / `embed_fields_cache` memoization, and cycle-checked `canonical_bid` path compression (measured end-to-end without per-optimization ablation), **`textDocument/rename`** improved across every measured cell: **`1.07x–1.15x`** on `standard`, **`1.06x–1.17x`** on `risk-dense`, and **`1.22x–1.37x`** on `large-source` (combined `prepareRename + rename` at 500-file `large-source` improved from `13,335.49 ms` in `v0.3.3` to **`10,808.67 ms`** in `v0.3.4`, **`1.23x`** faster).
   - Peak Working Set also fell across all 9 cells, most visibly on `standard` 500 files (`84.36 MiB` -> **`64.73 MiB`**, `-23.3%`) and `risk-dense` 500 files (`141.50 MiB` -> **`118.08 MiB`**, `-16.6%`).
2. **Honest trade-off on `large-source` `workspace/symbol` (`0.75x–0.99x`)**:
   - On `standard` and `risk-dense`, `workspace/symbol` improved by **`1.02x–1.11x`**. On `large-source`, `workspace/symbol` was slower than `v0.3.3` (`1,559.33 ms` vs. `1,392.31 ms` at 500 files, `0.89x`), consistent with the additional two-layer token + AST workspace scan budget accounting introduced in `v0.3.4` (no per-feature ablation was performed).
3. **Historical `v0.3.2` baseline note**:
   - Earlier `v0.3.2` (`2dd2c2e`) rejected `large-source` at 200 files (`1.15 MiB`) and 500 files (`2.89 MiB`) with `-32803` because its cumulative workspace scan was inadvertently capped at `min(max_source_bytes, 16 MiB) = 1 MiB`. `v0.3.3` decoupled single-file (`1 MiB`) and cumulative workspace (`16 MiB`) budgets, and `v0.3.4` builds directly on that working `v0.3.3` baseline (`db1378fa`).
4. **Logical source size vs. OS process working set**:
   - On `large-source` 500 files (`2.89 MiB` UTF-8 source), Peak Working Set reached **`1,377.34 MiB`** because each stateless rename request parses the workspace, constructs token/binding indices, and re-parses the virtual post-edit workspace without a cross-request persistent cache (intentionally deferred to avoid stale-buffer / disk-drift bugs). See [`SECURITY.md`](../SECURITY.md) for OS-level process isolation recommendations.
5. **Capped `workspace/symbol` response size**:
   - `workspace/symbol` caps results at `MAX_WORKSPACE_SYMBOLS = 200` (`200` returned on every scale above).

---

## 5. Reproducing These Benchmarks Locally

```sh
# 1. Build fresh native release binary
python3 scripts/build_cli.py --json

# 2. Run 20-run CLI latency benchmark (optionally comparing against official cue)
python3 scripts/bench.py --self-test
python3 scripts/bench.py --runs 20 --warmup 3 --compare-cue --cue-bin /path/to/cue --markdown

# 3. Run 20-run multi-file LSP workspace benchmark across all 3 workloads + >16 MiB verification (with optional v0.3.3 baseline comparison)
python3 scripts/bench_lsp.py --self-test
python3 scripts/bench_lsp.py --workload all --scales 50,200,500 --warmup 3 --runs 20 --verify-over-budget --compare-bin /path/to/cuesmith-v0.3.3 --markdown
```

On Windows PowerShell, substitute `python` for `python3`.
