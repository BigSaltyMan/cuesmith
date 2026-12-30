# CueSmith OSC 2026 Acceptance & Verification Guide

This document provides a reproducible, judge-friendly verification path for **CueSmith (`BigSaltyMan/cuesmith`)** covering an **11-Point Acceptance Self-Check**, **6 Excellence Signals**, and **Public Distribution & Release Verification** aligned with OSC 2026.

---

## December 2026 submission · v0.4.0

Use [the release record](release-0.4.0.md) and [machine-readable evidence](../testdata/release/0.4.0.json) for the nine organizer requirements. Sections 2 and 3 give additional project checks.

| Requirement | Evidence to verify |
|---|---|
| MoonBit primary language, moonc >= rc3 | `moon version --all` reports the actual isolated compiler; current pin is `1.0.0-rc3+59b6157b9`. |
| Public repository and clear commits | [Source and history at 527e1c8](https://github.com/BigSaltyMan/cuesmith/commits/v0.4.0/) |
| Core features and structure | Inspect source and run the four target tests and approved fixed oracle regressions. |
| README and installation | [Quickstart](../README.md) and [verified downloads](cli-install.md) |
| CI | [CI #27](https://github.com/BigSaltyMan/cuesmith/actions/runs/52656438876) passed all four CLI platforms, core tests, differential oracle, Web IDE, release audit and Pages deployment. [Release](https://github.com/BigSaltyMan/cuesmith/actions/runs/52657570888) published seven assets from the same commit. |
| Runnable examples | [Basic validation](../examples/basic-vet/) and eight more examples passed the example suite. |
| Core test coverage | 33/33 local gates, 3,915 test executions across four targets and both fixed oracle modes passed. The earlier 30K corpus was not rerun for this tag. |
| Mooncakes publication | [Public 0.4.0 package](https://mooncakes.io/docs/BigSaltyMan/cuesmith) verified (148 files) on wasm-gc, JS and native with an empty registry cache. |
| OSI-approved license and third-party attribution | [Apache-2.0](../LICENSE), [NOTICE](../NOTICE) and [third-party terms](../LICENSES/) passed the remote tag audit. |

The organizer uses the repository snapshot at 2026-12-31 23:59. The evidence here covers the December 30 release at `527e1c8`. For the final snapshot, compare its commit with `v0.4.0` and verify any later changes separately.

## 1. Judge Quickstart

### Three-minute judge walkthrough (with an already-built CLI or browser bundle)

Start in the repository root. The timing is a walkthrough target, not a build-time promise. Use the CLI installed for the version you are judging (replace `cuesmith` by the absolute executable path if testing a local candidate).

**0:00–0:40 | Validate and locate errors.**

```sh
cuesmith vet examples/basic-vet/schema.cue examples/basic-vet/valid.json
cuesmith vet --json examples/basic-vet/schema.cue examples/basic-vet/invalid.json
```

The first command exits 0 silently. The second exits 1 and identifies invalid fields such as `service.port` and `service.replicas` in structured diagnostics. Confirm the failures are constraint violations, not a CLI crash.

**0:40–1:20 | Override a default without stale derived values.**

Save this original capacity example as `capacity.cue` in a temporary working directory (outside the repository):

```cue
#Capacity: {
  replicas: *2 | (int & >=1)
  perReplica: 4
  total: replicas * perReplica
}
base: #Capacity
scaled: #Capacity & {replicas: 3}
```

Run `cuesmith export --out json capacity.cue`. Expect exit 0, `base.total: 8` and `scaled.total: 12`. This demonstrates constraint unification, default override and per-instance derived-field recalculation.

**1:20–2:00 | Detect a breaking schema change.**

From the repository root:

```sh
cuesmith diff-schema --format sarif --fail-on-breaking examples/schema-compat-gate/schema-v1.cue examples/schema-compat-gate/schema-v2.cue
```

Expect exit 1 (breaking change intentionally found), including an added required owner field and a tightened replicas constraint. The SARIF driver version must match the CLI version being judged.

**2:00–3:00 | Operate the Web IDE.**

For the exact release, serve the extracted Web IDE archive from GitHub Releases over local HTTP. The hosted Pages instance may lag behind. In the IDE:

1. In **Multi-File IDE**, select **Diagnostics & Navigation** to inspect an invalid configuration and its location.
2. In **Live vet**, paste the provided schema and valid/invalid JSON from the first step, then choose **Run vet**.
3. In **Schema Diff**, choose **CUE Schema Evolution**, then **Compare schemas** to inspect breaking and compatible changes.

The demonstration verifies the intended workflow, not every language feature. For source/packaging/CI/regression acceptance, follow the full gates below.

### Verify the two v0.4.0 fixes

Save this as `order.cue` and run `cuesmith export --out json order.cue` with v0.4.0.

```cue
import "list"
source: {z: 1, a: 2}
keys: [for k, _ in source {k}]
distinct: list.UniqueItems([1, 1.0])
```

Expect `keys` to be `["z", "a"]` even if the JSON object displays `a` first. Expect `distinct` to be `true` because CUE distinguishes the two numeric kinds. A native JSON Schema with `uniqueItems: true` rejects the same array. See [compatibility and migration](release-0.4.0.md#compatibility).

### Option A — Zero-Install Live Web IDE (Browser, Offline-Capable Worker)

Open **[https://bigsaltyman.github.io/cuesmith/](https://bigsaltyman.github.io/cuesmith/)** (EN / 中文 switcher, zero backend, zero CDN) to interactively test:

- Multi-file `cue.mod` LSP 3.17 IDE (live diagnostics, semantic highlighting, hover, cross-file definition/references, `Ctrl+Shift+O` workspace symbols, `F2` atomic cross-file rename, `trim` equivalence proof, and interactive SVG/Mermaid/DOT/JSON package dependency graph).
- Cross-format OpenAPI 3.0/3.1 / JSON Schema / CUE `diff-schema` (Human Report, Markdown PR summary, and SARIF 2.1.0).
- Live `vet` & JSON/YAML/CUE export, 5-state Lattice Convergence Inspector, and JSON Schema ↔ CUE + 4 adversarial guardrail presets.

### Option B — Local 1-Command Verification (`scripts/acceptance.py`)

`scripts/acceptance.py` is a thin verification orchestrator (never commits, tags, pushes, publishes, or installs toolchains; note that its `moon info --frozen` check verifies `.mbti` stability and fails if any interface drifts) that invokes CueSmith's existing gates and reports versions, targets, timings, and pass/fail/skip outcomes:

```sh
# Fast judge smoke (runtime depends on machine/current tests): fmt/info/.mbti check, wasm-gc unit tests,
# native CLI build, native CLI E2E, native LSP 3.17 E2E, all 9 examples (3 MoonBit library
# examples on wasm-gc; static Web IDE asset checks), wasm-gc README Quickstart, and 357-vector
# differential oracle (oracle mode if official `cue` is found on PATH, otherwise offline self mode)
python3 scripts/acceptance.py --quick

# Full release-grade acceptance: all 4 MoonBit unit-test targets (wasm, wasm-gc, js, native),
# 3-target README Quickstart, all 9 examples (3-target library examples), full Web IDE Node build & test,
# 357-vector oracle (auto-detects `cue` on PATH, or pass `--cue-bin <path>`), and strict clean-source release_audit.py
python3 scripts/acceptance.py --full --json
```

On Windows PowerShell, substitute `python` for `python3`.

---

## 2. 11-Point Acceptance Self-Check

| # | Acceptance Self-Check Item | CueSmith Implementation & Evidence | Local Verification Command |
| ---: | :--- | :--- | :--- |
| 1 | **Valid MoonBit Project** | Standard `moon.mod` (`BigSaltyMan/cuesmith`), 10 pure 3-target library packages with locked `.mbti` interfaces + 2 host entrypoints (`cmd/cuesmith`, `cmd/studio`), zero external dependencies beyond `moonbitlang/core`. | `moon check --frozen --deny-warn --target wasm-gc` |
| 2 | **Passes `moon check` & `moon test`** | Strict `--frozen --deny-warn` passes with zero warnings and zero failures across all 4 targets (v0.4.0 totals of 971 wasm, 971 wasm-gc, 999 JS and 974 native). | `python3 scripts/acceptance.py --run-moon-test wasm-gc` (and `wasm`, `js`, `native`) |
| 3 | **CI Check / Build / Test** | [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) runs 4-target zero-test-guarded tests, 3-target verbatim README Quickstart compilation, 4-arch CLI matrix (`linux-x86_64`, `linux-arm64`, `windows-x86_64`, `macos-arm64`) with native strict tests + CLI/LSP E2E + all 9 examples, official `cue v0.12.1` oracle, Web IDE Node tests, strict `release_audit.py` + `verify_registry_consumer.py --candidate`, and CI-gated Pages deployment; [`.github/workflows/release.yml`](../.github/workflows/release.yml) builds, SHA-256-verifies, and isolated-smoke-tests all 4 CLI archives and the Web IDE archive. | Inspect `.github/workflows/ci.yml` & `.github/workflows/release.yml` |
| 4 | **Published to `mooncakes.io`** | Published **`BigSaltyMan/cuesmith`** live on [mooncakes.io](https://mooncakes.io/docs/BigSaltyMan/cuesmith) (`moon add BigSaltyMan/cuesmith`, verified across `wasm-gc`, `js`, and `native`); clean `git archive HEAD` -> `moon package` -> isolated 3-target consumer build/run audited via `scripts/release_audit.py` and `scripts/verify_registry_consumer.py` (`--candidate` offline and `--registry <VER>` zero-cache live check). | `python3 scripts/verify_registry_consumer.py --candidate --json` |
| 5 | **Production-Grade Scope & Boundaries** | Full CUE value lattice (exact `BigInt` + 34-digit `Decimal`, AND-of-ORs closedness, comprehensions, subsumption, RE2 NFA + UCD 16.0.0), 22/22 stdlib packages (`337/337` symbols), JSON Schema Draft-07/2020-12 direct validation & translation, OpenAPI 3.0/3.1 import, `cue.mod` + `@embed`, equivalence-self-proved `trim`, cross-format `diff-schema` (Markdown/SARIF 2.1.0), `graph`, and 11-capability LSP 3.17. Explicit boundaries documented in [`docs/language-support.md`](./language-support.md) and [`SECURITY.md`](../SECURITY.md). | Read [`docs/language-support.md`](./language-support.md) & [`SECURITY.md`](../SECURITY.md) |
| 6 | **Substantially Covers Core Proposal Promises** | Every major subsystem (lexer/parser/formatter, value lattice, 22-package stdlib, JSON/YAML/JSON Schema/OpenAPI codecs, sandboxed `cue.mod`, `trim`, `compat` SARIF/Markdown, 11-capability LSP 3.17, standalone native CLI, and offline Web IDE) is implemented with real working code and automated tests. | `python3 scripts/test_examples.py` + `python3 scripts/test_lsp_e2e.py` |
| 7 | **Clear Conflict-Free Open-Source License** | `Apache-2.0` (`LICENSE`), section-scoped [`NOTICE`](../NOTICE), and all 13 verbatim third-party license texts under [`LICENSES/`](../LICENSES/) (UCD 16.0.0 `Unicode-3.0`, WHATWG `BSD-3-Clause`, JSON Schema `BSD-3-Clause`, JSON Schema Test Suite `MIT`, Go/Google UUID/fdlibm/Cephes, `moonbitlang/core`, `simdutf`, `libbacktrace`, `mimalloc`), programmatically audited by `scripts/legal_manifest.py` and `scripts/release_audit.py`. | `python3 scripts/release_audit.py --self-test` |
| 8 | **Clean Repo Structure (No Artifacts/Caches)** | `.moonignore` and `release_audit.py` enforce zero `_build/`, `target/`, `__pycache__/`, binary blobs, symlinks, secrets, or generated bundle artifacts in `git archive HEAD` and Mooncakes `.zip`. | `python3 scripts/release_audit.py --json` |
| 9 | **Commit history and interfaces** | Inspect the tagged history and generated API changes. | `git diff v0.3.5 v0.4.0 -- "*.mbti"` |
| 10 | **Runnable via `moon run` / Repo Scripts** | All 9 example directories (3 standalone MoonBit library executables: `basic-vet`, `lib-modsys-graph`, `lib-schema-diff`, plus `k8s-template`, `json-schema-import`, `multi-pkg-mod`, `schema-compat-gate`, `editor-lsp`, `web-ide`) and both bilingual README Quickstarts compile and run end-to-end. | `python3 scripts/test_docs_examples.py --all-targets` & `python3 scripts/test_examples.py` |
| 11 | **Correctness and performance evidence** | Both fixed oracle modes passed. The [language coverage tables](language-support.md) and [benchmarks](benchmarks.md) identify their original test versions. No new performance claim is made for v0.4.0. | `python3 scripts/differential_oracle.py --mode self` |

---

## 3. 6 Excellence Signals

| # | Excellence Signal | Verified Evidence |
| ---: | :--- | :--- |
| 1 | **Effective Hand-Written MoonBit LOC (`>= 4,000`)** | `v0.3.4` (`a796776`): **111,205** non-comment, non-blank hand-written production MoonBit lines across 52 `.mbt` files (**119,161** raw lines), **excluding** the 4 generated/embedded data files (`eval/regex_unicode.mbt`, `builtins/html_entities.mbt`, `codec/json_schema_idna_tables.mbt`, `codec/json_schema_metaschema.mbt`: 15,020 code lines), **excluding** 48 MoonBit test files (57,785 code lines), and **excluding** 3 standalone library example `.mbt` files. Breakdown by package: `codec` (25,274), `eval` (23,246), `builtins` (19,620), `lsp` (18,641), `cli` (5,918), `syntax` (5,287), `modsys` (4,861), `cmd/studio` (3,185), `compat` (2,950), `trim` (1,497), `cmd/cuesmith` (432), root facade (294). |
| 2 | **`--deny-warn`, `moon fmt --check`, `.mbti` Discipline** | Four targets must pass `--frozen --deny-warn`; verify format and zero additional interface generation drift against the release tag ( `moon info --frozen` and `git diff --exit-code HEAD -- '*.mbti'`). |
| 3 | **Documentation, Examples, Tests & Engineering Maturity** | Bilingual READMEs with CI-compiled verbatim Quickstarts (`scripts/test_docs_examples.py`), [`docs/architecture.md`](./architecture.md), [`docs/cli.md`](./cli.md), [`docs/cli-install.md`](./cli-install.md), [`docs/language-support.md`](./language-support.md), [`docs/builtins.md`](./builtins.md), [`docs/benchmarks.md`](./benchmarks.md), [`SECURITY.md`](../SECURITY.md), 9 verified `examples/` (including 3 standalone MoonBit library projects), 4 adversarial red-team suites (`modsys`, `lsp`, `trim`, `compat`), and fault-injected release/packaging/docs/registry-consumer audit harnesses. |
| 4 | **Runtime / Performance / Usability / Ecosystem Highlights** | Native CLI completes overlapping multi-package workloads substantially faster than official `cue v0.12.1` on small modules with full semantic equivalence verification ([`docs/benchmarks.md`](./benchmarks.md)); single pure-MoonBit LSP 3.17 core drives both native VS Code/Neovim and the zero-backend browser Web IDE; 4-platform prebuilt CLI archives with isolated extraction smoke tests. |
| 5 | **Sound Architecture & Clear Layering** | Strict acyclic 10-package library DAG isolating all host OS C11 I/O (`cmd/cuesmith`) and browser JS ESM bindings (`cmd/studio`) outside the published Mooncakes package; callback-decoupled `eval` / `builtins` and sandboxed `ModuleFs` / `CliIo` interfaces. |
| 6 | **Code Quality & Risk Governance** | Zero non-test `abort(...)` calls; fail-closed symlink/FIFO/reparse-point CLI reads; linear-time Thompson NFA regex (zero ReDoS); linear-expected LSP JSON-RPC object map + 262,144 node budget + fail-closed `didOpen`/`didChange`/`didSave` session limits; decoupled 1 MiB per-file / 16 MiB workspace budget; honest disclosure of logical vs. OS memory behavior in [`SECURITY.md`](../SECURITY.md) and [`docs/benchmarks.md`](./benchmarks.md). |

---

## 4. Public Distribution & Release Verification (OSC 2026)

CueSmith's public distribution channels are **GitHub** (source repository, CI, Releases, and GitHub Pages Web IDE) and **mooncakes.io** (MoonBit package registry). A separate Gitlink mirror is optional and not configured for this repository.

| Distribution Channel | Status | Reproducible Verification Command |
| --- | --- | --- |
| **GitHub** | [v0.4.0 at 527e1c8](release-0.4.0.md), seven release assets | In a clean tag checkout run `python3 scripts/release_audit.py --verify-remote --json`. |
| **Mooncakes** | [BigSaltyMan/cuesmith@0.4.0](https://mooncakes.io/docs/BigSaltyMan/cuesmith) | `python3 scripts/verify_registry_consumer.py --registry 0.4.0 --json` |
| **Web IDE** | [Download the tagged bundle](https://github.com/BigSaltyMan/cuesmith/releases/tag/v0.4.0) | Run `python3 scripts/test_studio.py` in the source checkout. |

---

## 5. Transparent Scope & Deferred Items

The following features remain outside v0.4.0. See the [public interface change](release-0.4.0.md#compatibility) before upgrading from 0.3.x.

- Persistent cross-request LSP workspace/binding caches (avoids stale-buffer and disk-drift bugs on cross-file rename).
- CLI `--max-*` / `--show-limits` runtime override flags and `EvalLimits::validate()`.
- Public `CompiledSchema` handle or breaking error-type hierarchy refactoring.
- CUE `cmd` scripting tool layer (`*_tool.cue` side-effecting tasks), CUE registry network downloads, and Go-interoperable `encoding/protobuf`.
