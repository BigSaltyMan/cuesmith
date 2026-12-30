# CueSmith v0.4.0 · Release verification

Published on 2026-12-30. The [annotated tag](https://github.com/BigSaltyMan/cuesmith/releases/tag/v0.4.0) points to [527e1c8](https://github.com/BigSaltyMan/cuesmith/commit/527e1c83d0a70e934390cf8ce42c8e88cbcce585). The [contest walkthrough](contest-acceptance.md) includes a runnable check for both fixes. The [JSON record](../testdata/release/0.4.0.json) contains the full commit and tag IDs, test counts, asset hashes and registry checksum.

## Compatibility

- **Field order.** A comprehension over a struct observes field registration order even after the value passes through a list or another struct. Object equality and JSON key ordering remain independent of iteration order.
- **MoonBit callers.** Direct `StructValue` literals now require `iteration_order`. Use `StructIteration::from_indices([])` to follow the existing field sequence. The signature of `StructValue::normalized` is unchanged.
- **Numeric equality.** CUE list comparisons distinguish `1` from `1.0`. Native JSON Schema validation treats them as mathematically equal, so `uniqueItems: true` rejects `[1, 1.0]`. Static import and export reject uniqueness conversions when equivalence cannot be established. Keep the original schema for native validation in those cases.

## Evidence for this tag

| Check | Result |
|---|---|
| Clean local checkout | All 33 checks passed with no skips using `moonc v1.0.0-rc3+59b6157b9`. |
| Tests | 971 wasm, 971 wasm-gc, 999 JS and 974 native, totaling 3,915 executions. Targets share tests. |
| [CI #27](https://github.com/BigSaltyMan/cuesmith/actions/runs/52656438876) | Core checks, four CLI platforms, differential oracle, Web IDE, release audit and Pages deployment passed. |
| [Release workflow](https://github.com/BigSaltyMan/cuesmith/actions/runs/52657570888) | Published four CLI archives, the Web IDE archive, [SHA256SUMS](https://github.com/BigSaltyMan/cuesmith/releases/download/v0.4.0/SHA256SUMS) and [build-info.json](https://github.com/BigSaltyMan/cuesmith/releases/download/v0.4.0/build-info.json). |
| Download verification | All five downloaded archives matched both published SHA-256 lists and the byte counts in the build metadata. See [installation instructions](cli-install.md). |
| License audit | The remote tag resolved to the tested commit. `LICENSE`, `NOTICE` and all 13 files in `LICENSES/` matched byte for byte. |
| [Mooncakes](https://mooncakes.io/docs/BigSaltyMan/cuesmith) | An isolated consumer with an empty registry cache verified 148 files and ran on wasm-gc, JS and native. |

The candidate ZIP, the public ZIP (1,526,215 bytes) and the registry index agree on SHA-256 `d41644999e5ab7b26fd41027e0d0450605fe3a4198a2c52335586f2ad02463d8`.

## Reproduce the checks

Use a clean clone with Git, Python 3, Node.js 22 or later, a native C toolchain, the pinned MoonBit toolchain and CUE v0.12.1 on PATH. The table and remote checks need network access. Windows users can clone with `git clone -c core.autocrlf=false https://github.com/BigSaltyMan/cuesmith.git` to keep generated interface files in their committed line endings.

```sh
git checkout --detach v0.4.0
git rev-parse HEAD
moon version --all
python3 -B scripts/acceptance.py --full --cue-bin "$(command -v cue)"
python3 -B scripts/release_audit.py --verify-remote --json
python3 -B scripts/verify_registry_consumer.py --registry 0.4.0 --json
```

The tag contains the preceding release's download examples. For this release, use the [updated installation guide on master](https://github.com/BigSaltyMan/cuesmith/blob/master/docs/cli-install.md) or select `v0.4.0` explicitly. The historical 30,000-case campaign and v0.3.4 performance measurements were not repeated for v0.4.0.
