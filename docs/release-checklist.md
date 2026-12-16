# CueSmith Release Checklist

Concise pre-flight, tagging, remote verification, and publishing checklist for `BigSaltyMan/cuesmith` releases (always deriving `VERSION` programmatically from `moon.mod`).

## 1. Clean Working Tree & Interface Baseline

- [ ] Confirm you are on `master` at the intended release commit with no untracked or uncommitted changes:

```sh
git status --short
git log -1 --oneline
```

- [ ] Verify formatting and `.mbti` public interface snapshots match `HEAD` (using `git diff --exit-code HEAD -- '*.mbti'` so staged drift is also caught):

```sh
moon fmt --check
moon info --frozen
git diff --exit-code HEAD -- '*.mbti'
```

## 2. Clean-Source, Packager & Offline Candidate Consumer Audit

- [ ] Run the offline self-tests, dual-artifact clean-source release audit, and offline candidate Mooncakes ZIP consumer verification across `wasm-gc`, `js`, and `native`:

```sh
python3 scripts/release_audit.py --self-test
python3 scripts/release_audit.py
python3 scripts/verify_registry_consumer.py --self-test
python3 scripts/verify_registry_consumer.py --candidate --json
python3 scripts/package_release.py --self-test
```

On Windows PowerShell, substitute `python` for `python3`.

- [ ] Optional local CLI packager dry-run into a fresh temporary directory (cleaned up automatically so no `dist/` directory remains in the working tree):

```bash
(
  set -euo pipefail
  DIST_CHECK="$(mktemp -d)"
  trap 'rm -rf -- "${DIST_CHECK}"' EXIT

  python3 scripts/package_release.py --out-dir "${DIST_CHECK}"
  python3 scripts/package_release.py --verify-dir "${DIST_CHECK}" --smoke-cli
)
```

## 3. Verify `master` CI, Tag `v${VERSION}` & Trigger GitHub Release Workflow

- [ ] Ensure `CI` (`.github/workflows/ci.yml`) is green on `master` (all 4 MoonBit test targets, 3-target README Quickstart, 4-platform native CLI/LSP E2E + all 9 examples, official `cue` differential oracle, `web-ide`, strict `release-audit` + `verify_registry_consumer.py --candidate`, and Pages deployment).
- [ ] Derive `VERSION` from `moon.mod`, create an annotated `v${VERSION}` tag, and push the tag to trigger `.github/workflows/release.yml`:

```sh
VERSION="$(python3 -c 'import pathlib, sys; sys.path.insert(0, "scripts"); from package_release import read_moon_mod_version; print(read_moon_mod_version(pathlib.Path(".")))')"
git check-ref-format "refs/tags/v${VERSION}"
git tag -a "v${VERSION}" -m "Release CueSmith v${VERSION}"
git push origin "v${VERSION}"
```

- [ ] Wait for `.github/workflows/release.yml` to finish green (`package-cli` for `windows-x86_64`, `linux-x86_64`, `linux-arm64`, `macos-arm64`; `package-web-ide`; `release-audit`; and `publish-release` publishing all 7 assets including `SHA256SUMS` and `build-info.json`).

## 4. Remote Tag & Legal Parity Gate (Before `moon publish`)

- [ ] Check out the exact published release tag and verify remote tag commit parity plus all 15 legal files (`LICENSE`, `NOTICE`, 13 `LICENSES/*.txt`) byte-for-byte **before** publishing to `mooncakes.io`:

```sh
VERSION="$(python3 -c 'import pathlib, sys; sys.path.insert(0, "scripts"); from package_release import read_moon_mod_version; print(read_moon_mod_version(pathlib.Path(".")))')"
git checkout "v${VERSION}"
python3 scripts/release_audit.py --verify-remote --json
```

## 5. Publish to `mooncakes.io` & Verify Zero-Cache Registry Consumption

- [ ] From the clean `v${VERSION}` tag checkout, run a dry-run publish first and inspect the packaged file list:

```sh
moon publish --dry-run
```

- [ ] Publish `BigSaltyMan/cuesmith@${VERSION}` to `mooncakes.io`:

```sh
moon publish
```

- [ ] Verify isolated zero-cache downstream consumption from live `mooncakes.io` (isolated `MOON_HOME` with empty `registry/`, zero `credentials*.json`, no `moon.work`, verifying registry index checksum == downloaded ZIP SHA-256, byte-for-byte unpacked dir vs ZIP, and 3-target `--deny-warn` multi-package build/run):

```sh
VERSION="$(python3 -c 'import pathlib, sys; sys.path.insert(0, "scripts"); from package_release import read_moon_mod_version; print(read_moon_mod_version(pathlib.Path(".")))')"
python3 scripts/verify_registry_consumer.py --registry "${VERSION}" --json
```

## 6. Post-Release Evidence Archive

- [ ] Return to `master`, archive the published release verification record (`docs/release-${VERSION}.md` and `testdata/release/${VERSION}.json`), and update `PUBLISHED_RELEASE_VERSION` in `scripts/test_docs_examples.py` together with the published download version pins in `docs/cli-install.md` and `examples/schema-compat-gate/README.md`.
