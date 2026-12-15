# CueSmith OSC 2026 Acceptance & Verification Guide

This document provides a reproducible, judge-friendly verification path for **CueSmith (`BigSaltyMan/cuesmith`)** covering an **11-Point Acceptance Self-Check**, **6 Excellence Signals**, and **Submission Material & Repository Sync Checks** aligned with OSC 2026.

---

## 1. Judge Quickstart (2-Minute Local Check or Zero-Install Web IDE)

### Option A — Zero-Install Live Web IDE (Browser, Offline-Capable Worker)

Open **[https://bigsaltyman.github.io/cuesmith/](https://bigsaltyman.github.io/cuesmith/)** (EN / 中文 switcher, zero backend, zero CDN) to interactively test:

- Multi-file `cue.mod` LSP 3.17 IDE (live diagnostics, semantic highlighting, hover, cross-file definition/references, `Ctrl+Shift+O` workspace symbols, `F2` atomic cross-file rename, `trim` equivalence proof, and interactive SVG/Mermaid/DOT/JSON package dependency graph).
- Cross-format OpenAPI 3.0/3.1 / JSON Schema / CUE `diff-schema` (Human Report, Markdown PR summary, and SARIF 2.1.0).
- Live `vet` & JSON/YAML/CUE export, 5-state Lattice Convergence Inspector, and JSON Schema ↔ CUE + 4 adversarial guardrail presets.

### Option B — Local 1-Command Verification (`scripts/acceptance.py`)

`scripts/acceptance.py` is a thin verification orchestrator (never commits, tags, pushes, publishes, or installs toolchains; note that its `moon info --frozen` check verifies `.mbti` stability and fails if any interface drifts) that invokes CueSmith's existing gates and reports versions, targets, timings, and pass/fail/skip outcomes:

```sh
# Fast judge smoke (~1–2 min): fmt/info/.mbti check, wasm-gc unit tests,
# native CLI build, native CLI E2E, native LSP 3.17 E2E, all 7 examples (basic-vet on wasm-gc;
# static Web IDE asset checks), wasm-gc README Quickstart, and 357-vector differential oracle
# (oracle mode if official `cue` is found, otherwise offline self mode)
python3 scripts/acceptance.py --quick

# Full release-grade acceptance: all 4 MoonBit unit-test targets (wasm, wasm-gc, js, native),
# 3-target README Quickstart, all 7 examples (3-target basic-vet), full Web IDE Node build & test,
# 357-vector oracle (against official cue if --cue-bin is provided), and strict clean-source release_audit.py
python3 scripts/acceptance.py --full --cue-bin /path/to/cue --json
```

On Windows PowerShell, substitute `python` for `python3`.

---

## 2. 11-Point Acceptance Self-Check

| # | Acceptance Self-Check Item | CueSmith Implementation & Evidence | Local Verification Command |
| ---: | :--- | :--- | :--- |
| 1 | **Valid MoonBit Project** | Standard `moon.mod` (`BigSaltyMan/cuesmith`), 10 pure 3-target library packages with locked `.mbti` interfaces + 2 host entrypoints (`cmd/cuesmith`, `cmd/studio`), zero external dependencies beyond `moonbitlang/core`. | `moon check --frozen --deny-warn --target wasm-gc` |
| 2 | **Passes `moon check` & `moon test`** | Strict `--frozen --deny-warn` passes with zero warnings and zero failures across all 4 targets: `wasm` **689/689**, `wasm-gc` **689/689**, `js` **716/716**, `native` **692/692**. | `python3 scripts/acceptance.py --run-moon-test wasm-gc` (and `wasm`, `js`, `native`) |
| 3 | **CI Check / Build / Test** | [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs 4-target zero-test-guarded tests, 3-target verbatim README Quickstart compilation, 4-arch CLI matrix (`linux-x86_64`, `linux-arm64`, `windows-x86_64`, `macos-arm64`) with native strict tests + CLI/LSP E2E + all 7 examples, official `cue v0.12.1` oracle, Web IDE Node tests, strict `release_audit.py`, and CI-gated Pages deployment; [`.github/workflows/release.yml`](../.github/workflows/release.yml) builds, SHA-256-verifies, and isolated-smoke-tests all 4 CLI archives and the Web IDE archive. | Inspect `.github/workflows/ci.yml` & `.github/workflows/release.yml` |
| 4 | **Published to `mooncakes.io`** | Published **`BigSaltyMan/cuesmith@0.3.3`** live on [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith) (`moon add BigSaltyMan/cuesmith`, verified across `wasm-gc`, `js`, and `native`); clean `git archive HEAD` -> `moon package` -> isolated 3-target consumer build/run audited on every release via `scripts/release_audit.py`. | `python3 scripts/release_audit.py --json` |
| 5 | **Production-Grade Scope & Boundaries** | Full CUE value lattice (exact `BigInt` + 34-digit `Decimal`, AND-of-ORs closedness, comprehensions, subsumption, RE2 NFA + UCD 16.0.0), 22/22 stdlib packages (`337/337` symbols), JSON Schema Draft-07/2020-12 direct validation & translation, OpenAPI 3.0/3.1 import, `cue.mod` + `@embed`, equivalence-self-proved `trim`, cross-format `diff-schema` (Markdown/SARIF 2.1.0), `graph`, and 11-capability LSP 3.17. Explicit boundaries documented in [`docs/language-support.md`](./language-support.md) and [`SECURITY.md`](../SECURITY.md). | Read [`docs/language-support.md`](./language-support.md) & [`SECURITY.md`](../SECURITY.md) |
| 6 | **Substantially Covers Core Proposal Promises** | Every major subsystem (lexer/parser/formatter, value lattice, 22-package stdlib, JSON/YAML/JSON Schema/OpenAPI codecs, sandboxed `cue.mod`, `trim`, `compat` SARIF/Markdown, 11-capability LSP 3.17, standalone native CLI, and offline Web IDE) is implemented with real working code and automated tests. | `python3 scripts/test_examples.py` + `python3 scripts/test_lsp_e2e.py` |
| 7 | **Clear Conflict-Free Open-Source License** | `Apache-2.0` (`LICENSE`), section-scoped [`NOTICE`](../NOTICE), and all 13 verbatim third-party license texts under [`LICENSES/`](../LICENSES/) (UCD 16.0.0 `Unicode-3.0`, WHATWG `BSD-3-Clause`, JSON Schema `BSD-3-Clause`, JSON Schema Test Suite `MIT`, Go/Google UUID/fdlibm/Cephes, `moonbitlang/core`, `simdutf`, `libbacktrace`, `mimalloc`), programmatically audited by `scripts/legal_manifest.py` and `scripts/release_audit.py`. | `python3 scripts/release_audit.py --self-test` |
| 8 | **Clean Repo Structure (No Artifacts/Caches)** | `.moonignore` and `release_audit.py` enforce zero `_build/`, `target/`, `__pycache__/`, binary blobs, symlinks, secrets, or generated bundle artifacts in `git archive HEAD` and Mooncakes `.zip`. | `python3 scripts/release_audit.py --json` |
| 9 | **Reasonable Commit History & Consistency** | Clean incremental commit history with consistent authorship and zero `.mbti` public API breakage relative to published `v0.3.2` (`2dd2c2e`). | `git log --oneline -20` & `git diff --exit-code 2dd2c2e -- '*.mbti'` |
| 10 | **Runnable via `moon run` / Repo Scripts** | All 7 example directories (`basic-vet`, `k8s-template`, `json-schema-import`, `multi-pkg-mod`, `schema-compat-gate`, `editor-lsp`, `web-ide`) and both bilingual README Quickstarts compile and run end-to-end. | `python3 scripts/test_docs_examples.py --all-targets` & `python3 scripts/test_examples.py` |
| 11 | **No Severe Correctness or Performance Issues** | `334/334` `common` vectors match official `cue v0.12.1` (`23/23` `cuesmith_ext`, `0` `known_diff`), 100% pass on JSON Schema Draft 2020-12 Root (`1,302/0/0`) and Draft-07 Root (`929/0/0`) plus `optional/format` with `--format-assertion` (`890/0/0` Draft 2020-12, `809/0/0` Draft-07), no-follow CLI I/O, bounded LSP JSON-RPC & 16 MiB workspaces, and 20-run verified benchmarks ([`docs/benchmarks.md`](./benchmarks.md)). | `python3 scripts/differential_oracle.py --mode self` (or `--mode oracle`) |

---

## 3. 6 Excellence Signals

| # | Excellence Signal | Verified Evidence |
| ---: | :--- | :--- |
| 1 | **Effective Hand-Written MoonBit LOC (`>= 4,000`)** | **108,781** non-comment, non-blank hand-written production MoonBit lines across 52 `.mbt` files (**116,595** raw lines), **excluding** the 4 generated/embedded data files (`eval/regex_unicode.mbt`, `builtins/html_entities.mbt`, `codec/json_schema_idna_tables.mbt`, `codec/json_schema_metaschema.mbt`: 15,020 code lines) and **excluding** 47 MoonBit test files (54,826 code lines). Breakdown by package: `codec` (25,274), `eval` (23,246), `builtins` (19,620), `lsp` (16,667), `cli` (5,761), `syntax` (5,287), `modsys` (4,618), `cmd/studio` (3,135), `compat` (2,950), `trim` (1,497), `cmd/cuesmith` (432), root facade (294). |
| 2 | **`--deny-warn`, `moon fmt --check`, `.mbti` Discipline** | All 4 targets pass `--frozen --deny-warn`; `moon fmt --check` passes; all 10 library `.mbti` files are locked and audited for zero drift (`git diff --exit-code 2dd2c2e -- '*.mbti'`). |
| 3 | **Documentation, Examples, Tests & Engineering Maturity** | Bilingual READMEs with CI-compiled verbatim Quickstarts (`scripts/test_docs_examples.py`), [`docs/architecture.md`](./architecture.md), [`docs/cli.md`](./cli.md), [`docs/cli-install.md`](./cli-install.md), [`docs/language-support.md`](./language-support.md), [`docs/builtins.md`](./builtins.md), [`docs/benchmarks.md`](./benchmarks.md), [`SECURITY.md`](../SECURITY.md), 7 verified `examples/`, 4 adversarial red-team suites (`modsys`, `lsp`, `trim`, `compat`), and fault-injected release/packaging/docs audit harnesses. |
| 4 | **Runtime / Performance / Usability / Ecosystem Highlights** | Native CLI completes overlapping multi-package workloads substantially faster than official `cue v0.12.1` on small modules with full semantic equivalence verification ([`docs/benchmarks.md`](./benchmarks.md)); single pure-MoonBit LSP 3.17 core drives both native VS Code/Neovim and the zero-backend browser Web IDE; 4-platform prebuilt CLI archives with isolated extraction smoke tests. |
| 5 | **Sound Architecture & Clear Layering** | Strict acyclic 10-package library DAG isolating all host OS C11 I/O (`cmd/cuesmith`) and browser JS ESM bindings (`cmd/studio`) outside the published Mooncakes package; callback-decoupled `eval` / `builtins` and sandboxed `ModuleFs` / `CliIo` interfaces. |
| 6 | **Code Quality & Risk Governance** | Zero non-test `abort(...)` calls; fail-closed symlink/FIFO/reparse-point CLI reads; linear-time Thompson NFA regex (zero ReDoS); linear-expected LSP JSON-RPC object map + 262,144 node budget + fail-closed `didOpen`/`didChange`/`didSave` session limits; decoupled 1 MiB per-file / 16 MiB workspace budget; honest disclosure of logical vs. OS memory behavior in [`SECURITY.md`](../SECURITY.md) and [`docs/benchmarks.md`](./benchmarks.md). |

---

## 4. Submission Materials & Repository Sync Check (OSC 2026)

In addition to code and package quality, OSC 2026 final submission materials require verifying public repository accessibility and mirror synchronization across GitHub and Gitlink:

| Submission Check | Current Status | Verification Action at Remote Release |
| --- | --- | --- |
| **GitHub Public Repository** | Published (`origin` -> `https://github.com/BigSaltyMan/cuesmith`, default branch `master`, release tag **`v0.3.3`** at `db1378fa` with CI 9/9 green, Pages deployed, 7-asset Release 7/7 green, and `release_audit.py --verify-remote` 5/5 passed) | Run `python3 scripts/release_audit.py --verify-remote --json` against tag `v0.3.3` to re-verify remote commit and all 15 legal files. |
| **Gitlink Mirror / Submission Repository** | **Pending mirror sync verification** (no local `gitlink` git remote configured in this checkout) | Confirm public Gitlink repository URL, public access permissions, default branch name, and exact target commit SHA / `v0.3.3` tag synchronization matching GitHub before final contest submission. |
| **mooncakes.io Public Package** | Published **`BigSaltyMan/cuesmith@0.3.3`** live (`moon add BigSaltyMan/cuesmith`, isolated 3-target `wasm-gc`/`js`/`native` verified) | Re-verify downstream consumption anytime via `moon new` + `moon add BigSaltyMan/cuesmith@0.3.3`. |

---

## 5. Transparent Scope & Deferred Items

To preserve strict `.mbti` API stability and correctness for `v0.3.3`, the following capabilities remain explicitly out of scope for `0.3.x` and deferred to future releases:

- Persistent cross-request LSP workspace/binding caches (avoids stale-buffer and disk-drift bugs on cross-file rename).
- CLI `--max-*` / `--show-limits` runtime override flags and `EvalLimits::validate()`.
- Public `CompiledSchema` handle or breaking error-type hierarchy refactoring.
- CUE `cmd` scripting tool layer (`*_tool.cue` side-effecting tasks), CUE registry network downloads, and Go-interoperable `encoding/protobuf`.
