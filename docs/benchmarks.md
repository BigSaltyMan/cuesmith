# CueSmith Benchmarks & Performance Methodology

This document records reproducible, quiet-machine **20-run** benchmarks for both the native CLI (`scripts/bench.py`, compared against official `cue v0.12.1` with verified output semantic equivalence) and the multi-file workspace LSP 3.17 language server (`scripts/bench_lsp.py`, compared against frozen published `v0.3.2` [`2dd2c2e`], plus over-budget `>16 MiB` fail-closed verification).

All numbers below were measured on the same machine and toolchain and exported directly to JSON before transcription. They describe the measured environment and do not constitute a universal performance guarantee across hardware or workloads.

---

## 1. Measurement Environment & Binary Provenance

| Field | Value |
| --- | --- |
| **OS / Architecture** | `Windows-11-10.0.26300-SP0` (`AMD64`) |
| **Python** | `3.14.6` |
| **MoonBit Toolchain** | `moonc v1.0.0-rc1+3c0520448` (`moon 0.1.20261126`) |
| **Source Commit** | `71f4adf4036ebe53d1cb42a020bbb5ab92302b02` (`tracked_worktree_dirty: true` — only `scripts/bench.py` and `scripts/bench_lsp.py` modified during measurement; all `.mbt` / `.c` engine sources unchanged since `28c5b530`) |
| **Warmup / Measured Runs** | `warmup = 3`, `runs = 20` per workload / scale |
| **Primary Binary (`cuesmith 0.3.3`)** | SHA-256: `2b5e02b7e42ecc2864f9e43b59634da9987f64378252bef1cb310f59f3d5b31e` |
| **Baseline Binary (`cuesmith 0.3.2`, `2dd2c2e`)** | SHA-256: `7f6bf368da8004d7adcba95db5fbee637e3c2b873464fd18b5818f2a92bfd901` |
| **Official Reference (`cue version v0.12.1`)** | SHA-256: `acd40d874732f51b6df63c4ff75fae7a2d9b2b508aafe005831fbce1f5b1a936` |

---

## 2. Native CLI End-to-End Wall-Clock Latency (`scripts/bench.py`)

**Methodology**: End-to-end native CLI wall-clock latency (includes OS process startup; build time excluded) across 6 immutable workloads under `examples/`. All 20 measured runs are symmetrically verified for cross-run output stability outside the timing window. For every comparable workload (`eval`, `vet`, `fmt`), `scripts/bench.py --compare-cue --cue-bin ...` verifies output semantic equivalence between `cuesmith` and official `cue v0.12.1`:

- `eval`: parses JSON outputs with Python `decimal.Decimal` (no IEEE-754 float precision loss) and verifies cross-run stability plus exact structural and numeric equality (`json_decimal_exact`).
- `vet`: verifies identical pass/fail exit semantics on the exact same input (`exit_pass_fail_match`).
- `fmt`: verifies UTF-8 validity, idempotence of both formatters, bidirectional cross-parsing (`cuesmith fmt` accepts `cue` output AND `cue fmt` accepts `cuesmith` output), and a complete 3×2 semantic equivalence matrix evaluating original unmodified, `cuesmith`-formatted, and `cue`-formatted module copies under both `cuesmith eval --out json` and `cue eval --out json` (`valid_idempotent_cross_parsed_and_3x2_semantically_equal`; does not require byte-identical whitespace).
- `diff-schema`, `trim --check`, and `graph`: explicitly marked `skipped` with reason because official `cue` does not provide equivalent subcommand modes.

| Workload | Description | Min (ms) | Median (ms) | P95 (ms) | Mean (ms) | Official `cue v0.12.1` Median (ms) | Ratio (`cuesmith/cue`) | Semantic Equivalence |
| :--- | :--- | ---: | ---: | ---: | ---: | ---: | ---: | :--- |
| `eval` | Evaluate multi-pkg module `./app` to concrete JSON | 30.41 | **32.27** | 37.44 | 33.04 | 59.87 | **0.54x** | verified (`json_decimal_exact`) |
| `vet` | Validate multi-pkg module `./app` constraints | 31.55 | **33.59** | 35.63 | 33.53 | 57.86 | **0.58x** | verified (`exit_pass_fail_match`) |
| `diff-schema` | OpenAPI v1 vs v2 breaking schema diff (`--format json`) | 32.19 | **33.43** | 36.14 | 33.92 | skipped | — | skipped (no equivalent cross-format `diff-schema` CI gate in official `cue`) |
| `trim` | Equivalence-proven `trim --check` on multi-pkg `./app` | 33.95 | **35.84** | 45.14 | 36.77 | skipped | — | skipped (official `cue trim` has no read-only `--check` mode with equivalence self-proof) |
| `graph` | Resolve package dependency graph JSON (`--include-stdlib`) | 30.85 | **32.96** | 37.73 | 33.55 | skipped | — | skipped (no equivalent `graph --format json --include-stdlib` subcommand in official `cue`) |
| `fmt` | Format CUE source via immutable stdin stream | 27.66 | **30.82** | 42.62 | 33.49 | 51.23 | **0.60x** | verified (`valid_idempotent_cross_parsed_and_3x2_semantically_equal`) |

Across all three comparable short-lived CLI invocations, `cuesmith 0.3.3` completed in **30.82–33.59 ms** median wall-clock time versus **51.23–59.87 ms** for official `cue v0.12.1` (`0.54x–0.60x`, largely reflecting lower native startup overhead on small multi-package modules).

---

## 3. Multi-File Workspace LSP 3.17 Benchmark (`scripts/bench_lsp.py`)

**Methodology**: Launches a dedicated native `cuesmith lsp` stdio subprocess per `(workload, scale)` on deterministic synthetic multi-package `cue.mod` workspaces:

- **`standard`**: realistic multi-package service workspace (`schema/` + 10/40/100 service packages; 50/200/500 business `.cue` files).
- **`risk-dense`**: same topology plus per-file static string-selector risks scaling `idx.risks` linearly with workspace size while keeping `#Service` isolated and verifying fail-closed rejection (`-32803`) on risky fields.
- **`large-source`**: realistic multi-field service/config CUE workspace totaling `0.28 MiB` (50 files), `1.15 MiB` (200 files), and `2.89 MiB` (500 files, `3,026,406` UTF-8 bytes) — exercising the decoupled per-file (`1 MiB`) vs. cumulative workspace (`16 MiB`) source budget.

Each cell waits for a zero-diagnostic `publishDiagnostics` barrier (`cold_open_ms`), validates exact affected URIs (`50`/`200`/`500`) and edit counts/ranges (`51`/`201`/`501`) on `textDocument/rename`, measures single-file `textDocument/semanticTokens/full` (`520` B / `69` tokens) explicitly as a single-file metric, and reads OS-tracked peak process memory (`PeakWorkingSetSize` on Windows, `VmHWM` on Linux, sampled `ps -o rss=` on macOS).

| Workload | `.cue` Files (Pkgs) | Logical Source | Cold Open (ms) | `workspace/symbol` P50/P95 (ms) | `prepareRename` P50/P95 (ms) | `rename` P50/P95 (ms) | `v0.3.2` `rename` P50/P95 (ms) | `rename` Speedup | `semanticTokens` [1 file] P50/P95 (ms) | Peak Working Set |
| :--- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `standard` | 50 (11) | 10,663 B (0.01 MiB) | 27.83 | 21.00 / 21.87 | 30.73 / 32.76 | **49.34** / 52.22 | 48.79 / 51.44 | **0.99x** | 1.56 / 1.95 | 19.02 MiB |
| `standard` | 200 (41) | 41,862 B (0.04 MiB) | 27.85 | 74.41 / 77.32 | 134.86 / 148.18 | **228.13** / 243.15 | 226.85 / 245.90 | **0.99x** | 1.93 / 2.20 | 40.47 MiB |
| `standard` | 500 (101) | 104,262 B (0.10 MiB) | 28.23 | 186.02 / 205.43 | 346.36 / 362.36 | **574.56** / 600.40 | 586.64 / 619.88 | **1.02x** | 1.55 / 2.27 | 84.21 MiB |
| `risk-dense` | 50 (11) | 23,991 B (0.02 MiB) | 30.25 | 24.73 / 25.47 | 39.40 / 40.34 | **67.95** / 72.50 | 70.38 / 84.47 | **1.04x** | 1.44 / 1.75 | 24.59 MiB |
| `risk-dense` | 200 (41) | 95,990 B (0.09 MiB) | 27.86 | 90.96 / 93.90 | 190.21 / 199.75 | **333.51** / 345.26 | 353.13 / 373.82 | **1.06x** | 1.51 / 1.97 | 63.22 MiB |
| `risk-dense` | 500 (101) | 239,990 B (0.23 MiB) | 36.33 | 257.87 / 271.40 | 483.58 / 528.70 | **855.94** / 922.17 | 952.05 / 987.48 | **1.11x** | 1.45 / 1.89 | 141.29 MiB |
| `large-source` | 50 (11) | 297,607 B (0.28 MiB) | 28.56 | 130.45 / 135.00 | 389.96 / 405.49 | **815.09** / 838.38 | 844.05 / 873.76 | **1.04x** | 1.51 / 1.74 | 148.27 MiB |
| `large-source` | 200 (41) | 1,207,206 B (1.15 MiB) | 28.91 | 568.96 / 591.97 | 1,675.79 / 1,717.19 | **3,495.68** / 3,587.03 | rejected (`-32803`) | n/a (baseline rejected) | 1.46 / 1.75 | 563.88 MiB |
| `large-source` | 500 (101) | 3,026,406 B (2.89 MiB) | 28.88 | 1,452.39 / 1,484.34 | 4,507.11 / 4,655.83 | **9,367.81** / 9,760.42 | rejected (`-32803`) | n/a (baseline rejected) | 1.81 / 2.54 | 1,402.83 MiB |

### Over-Budget (`>16 MiB`) Fail-Closed Verification

`bench_lsp.py --verify-over-budget` also constructed a 19-file workspace (one small `main.cue` plus 18 padded files containing `980,000` bytes of padding each) totaling **`17,640,724` bytes (`16.82 MiB`)** where every individual file is `< 1 MiB`, confirming that `prepareRename` returns `null` and `rename` fails closed with JSON-RPC error **`-32803`** (`"cannot rename safely with incomplete workspace: workspace scan truncated at resource limit"`).

---

## 4. Honest Interpretation Notes

1. **Real gains vs. measurement noise**:
   - On `standard` workloads (`0.01–0.10 MiB`), `v0.3.3` vs. `v0.3.2` rename medians (`0.99x`, `0.99x`, `1.02x`) are within normal ±2% run-to-run variance because risk tables are nearly empty and cross-file rename preserves full post-edit AST/index equivalence verification.
   - On `risk-dense` workloads, the 4-bucket risk pre-index (`attach_binding_risks`) plus in-request lexer reuse produced consistent median speedups scaling with workspace size: **`1.04x`** (50 files), **`1.06x`** (200 files), and **`1.11x`** (500 files; combined `prepareRename + rename` median improved from `1,467.84 ms` to **`1,353.21 ms`**, `1.08x`).
   - On `large-source` at 50 files (`0.28 MiB`, supported by both versions), in-request lexer reuse improved `workspace/symbol` by **`1.12x`** (`146.63 ms` -> `130.45 ms`) and `rename` by **`1.04x`** (`844.05 ms` -> `815.09 ms`).
2. **Unsupported baseline workloads are not speedups**:
   - On `large-source` at 200 files (`1.15 MiB`) and 500 files (`2.89 MiB`), published `v0.3.2` rejected rename with `-32803` because its cumulative workspace scan was inadvertently capped at `min(max_source_bytes, 16 MiB) = 1 MiB`. `v0.3.3` decouples single-file (`1 MiB`) and cumulative workspace (`16 MiB`) budgets so both succeed with exact `201` / `501` verified edits; these rows are reported as `n/a (baseline rejected)` rather than speedups.
3. **Logical source size vs. OS process working set**:
   - On `large-source` 500 files (`2.89 MiB` UTF-8 source), Peak Working Set reached **`1,402.83 MiB`** because each stateless rename request parses the workspace, constructs token/binding indices, and re-parses the virtual post-edit workspace without a cross-request persistent cache (intentionally deferred to avoid stale-buffer / disk-drift bugs). See [`SECURITY.md`](../SECURITY.md) for OS-level process isolation recommendations.
4. **Capped `workspace/symbol` response size**:
   - `workspace/symbol` caps results at `MAX_WORKSPACE_SYMBOLS = 200` (`200` returned on every scale above).

---

## 5. Reproducing These Benchmarks Locally

```sh
# 1. Build fresh native release binary
python3 scripts/build_cli.py --json

# 2. Run 20-run CLI latency benchmark (optionally comparing against official cue)
python3 scripts/bench.py --self-test
python3 scripts/bench.py --runs 20 --warmup 3 --compare-cue --cue-bin /path/to/cue --markdown

# 3. Run 20-run multi-file LSP workspace benchmark across all 3 workloads + >16 MiB verification (with optional v0.3.2 baseline comparison)
python3 scripts/bench_lsp.py --self-test
python3 scripts/bench_lsp.py --workload all --scales 50,200,500 --warmup 3 --runs 20 --verify-over-budget --compare-bin /path/to/cuesmith-v0.3.2 --markdown
```

On Windows PowerShell, substitute `python` for `python3`.
