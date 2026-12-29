# CueSmith v0.3.5 · Release verification

Released on 2026-12-29. The [annotated tag](https://github.com/BigSaltyMan/cuesmith/releases/tag/v0.3.5) resolves to [96ed66f](https://github.com/BigSaltyMan/cuesmith/commit/96ed66fe116287a446f5dc0778b6cc9e920aadf5). See the [contest walkthrough](contest-acceptance.md) and [verification data](../testdata/release/0.3.5.json).

## What passed

- A clean checkout with moonc 1.0.0-rc3+59b6157b9 passed 33 of 33 local acceptance steps with no skips. The four target runs passed 927 wasm, 927 wasm-gc, 955 JS and 930 native tests. These 3,739 executions include tests shared across targets.
- [CI #24](https://github.com/BigSaltyMan/cuesmith/actions/runs/52430224502) ended in **Failure** on attempt 2. The hosted macOS runner never acquired the job. Windows, both Linux architectures, check-and-test, differential oracle, Web IDE and release audit passed. Pages deployment was skipped.
- The separate [Release workflow](https://github.com/BigSaltyMan/cuesmith/actions/runs/52435396378) succeeded on all four platforms including macOS ARM64. The seven assets comprise four CLI archives, the Web IDE, build-info.json and [SHA256SUMS](https://github.com/BigSaltyMan/cuesmith/releases/download/v0.3.5/SHA256SUMS). The JSON record transcribes the published digests. Use the [CLI verification instructions](cli-install.md) after download.
- The remote tag audit verified LICENSE, NOTICE and the 13 files in LICENSES. The [Mooncakes](https://mooncakes.io/docs/BigSaltyMan/cuesmith) ZIP matched the registry index and local candidate at SHA-256 `4ae2974228be68f1bf6364099be7bb152b497685544cbab449cab0af387d39ae`. An isolated consumer verified 143 files and ran on wasm-gc, JS and native.

## Reproduce the tagged checks

Use a clean clone with Git, Python 3, Node.js 22, a native C toolchain, the pinned MoonBit toolchain and CUE v0.12.1 available on PATH. Run the following from the clone root.

```sh
git checkout --detach v0.3.5
git rev-parse HEAD
moon version --all
python3 -B scripts/acceptance.py --full --cue-bin "$(command -v cue)"
python3 -B scripts/release_audit.py --verify-remote --json
python3 -B scripts/verify_registry_consumer.py --registry 0.3.5 --json
```

The 30,000-case differential result in the changelog belongs to an earlier frozen binary. The final tag did not repeat that campaign. The performance tables retain their v0.3.4 measurements.
