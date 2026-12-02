# CueSmith `v0.1.0` Release Checklist

Concise pre-flight and publishing checklist for `BigSaltyMan/cuesmith` `v0.1.0`.

## 1. Clean Working Tree & Interface Baseline

- [ ] Confirm you are on `master` at the intended release commit with no untracked or uncommitted changes:

```sh
git status --short
git log -1 --oneline
```

- [ ] Verify formatting and `.mbti` public interface snapshots match `moon.mod` (`version = "0.1.0"`):

```sh
moon fmt --check
moon info --frozen
git diff --exit-code -- '*.mbti'
```

## 2. Clean-Source & 3-Target Mooncakes Release Audit

- [ ] Run the `release_audit.py` self-tests and full dual-artifact audit (Clean-Source `git archive HEAD` + isolated `moon package` `.zip` build/run across `wasm-gc`, `js`, and `native`):

```sh
python3 scripts/release_audit.py --self-test
python3 scripts/release_audit.py
```

On Windows PowerShell, substitute `python` for `python3`.

## 3. Release Packager Self-Test & Local Dry-Run

- [ ] Run the offline release packager self-tests (covers `.zip`, `.tar.gz`, `--merge-dir`, `--verify-dir`, and tampered/bad-checksum rejection):

```sh
python3 scripts/package_release.py --self-test
```

- [ ] Optional local dry-run into a temporary directory (clean up afterwards so no `dist/` directory remains in the working tree):

```sh
python3 scripts/package_release.py --out-dir /tmp/cuesmith-dist-check
python3 scripts/package_release.py --verify-dir /tmp/cuesmith-dist-check
rm -rf /tmp/cuesmith-dist-check
```

## 4. Publish to `mooncakes.io` & Verify Isolated Consumption

- [ ] Run a dry-run publish first and inspect included package members:

```sh
moon publish --dry-run
```

- [ ] Publish `BigSaltyMan/cuesmith@0.1.0` to `mooncakes.io`:

```sh
moon publish
```

- [ ] Verify isolated downstream consumption via `moon add BigSaltyMan/cuesmith` in a fresh temporary directory across all three targets (`wasm-gc`, `js`, `native`):

```sh
mkdir -p /tmp/cuesmith-smoke && cd /tmp/cuesmith-smoke
moon new --name smoke_check .
moon add BigSaltyMan/cuesmith
```

Update `main.mbt` / `moon.pkg` to import `BigSaltyMan/cuesmith`, then verify:

```sh
moon check --deny-warn --target wasm-gc
moon check --deny-warn --target js
moon check --deny-warn --target native
moon run --target wasm-gc .
```

Remove `/tmp/cuesmith-smoke` after verification.

## 5. Tag `v0.1.0` & Trigger GitHub Release Workflow

- [ ] Ensure `CI` (`.github/workflows/ci.yml`) is green on `master` (all targets, `test_cli_native.py`, `test_lsp_e2e.py`, differential oracle, `web-ide`, and `release-audit`).
- [ ] Create and push the annotated `v0.1.0` tag to trigger `.github/workflows/release.yml`:

```sh
git tag -a v0.1.0 -m "Release CueSmith v0.1.0"
git push origin v0.1.0
```

- [ ] Verify the `Release` workflow completes (`package-cli` for `windows-x86_64`, `linux-x86_64`, `linux-arm64`, `macos-arm64`; `package-web-ide`; `release-audit`; and `publish-release` attaching `cuesmith-v0.1.0-*`, `SHA256SUMS`, and `build-info.json` to the `v0.1.0` GitHub Release).
