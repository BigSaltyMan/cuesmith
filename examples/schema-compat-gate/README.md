# Schema Compatibility Gate & SARIF Audit Example (`schema-compat-gate`)

This example demonstrates CueSmith's lattice-backed schema compatibility analyzer (`cuesmith diff-schema`) across both **OpenAPI 3.0.3** specifications and native **CUE** definitions, including **SARIF 2.1.0** output for CI code-scanning gates.

## Files

- [`openapi-v1.yaml`](./openapi-v1.yaml) & [`openapi-v2.yaml`](./openapi-v2.yaml) — OpenAPI 3.0.3 Order Service contract (`Money`, `LineItem`, `Order`, and `AuditMeta` in v2) showcasing:
  - **Compatible changes**: widened `Money.currency` enum (`"USD" | "EUR"` -> `"USD" | "EUR" | "GBP"`), new optional `Order.notes` property, and new `AuditMeta` schema.
  - **Breaking changes**: added required `Order.currency` property, tightened `LineItem.quantity` (`minimum: 1 -> 2`), removed `"PENDING"` from `Order.status` enum, removed `Order.legacyId`, and tightened `Order.cancelReason` (`nullable: true -> false`).
- [`schema-v1.cue`](./schema-v1.cue) & [`schema-v2.cue`](./schema-v2.cue) — CUE `#Deployment` schema evolution showcasing:
  - **Compatible changes**: widened `region` enum (`"ap-southeast-1"` added), added optional `dryRun?: bool`, and changed `timeout` default (`*30 | int` -> `*60 | int`).
  - **Breaking changes**: tightened `replicas` (`>=1` -> `>=2`) and added required `owner: string`.

## Running the Compatibility Gate

Build the native `cuesmith` CLI from the repository root:

```sh
python3 scripts/build_cli.py
```

1. **Human-readable OpenAPI compatibility report**:

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith diff-schema \
  examples/schema-compat-gate/openapi-v1.yaml \
  examples/schema-compat-gate/openapi-v2.yaml
```

2. **Structured JSON output**:

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith diff-schema \
  --format json \
  examples/schema-compat-gate/openapi-v1.yaml \
  examples/schema-compat-gate/openapi-v2.yaml
```

3. **Markdown PR summary tables**:

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith diff-schema \
  --format markdown \
  examples/schema-compat-gate/openapi-v1.yaml \
  examples/schema-compat-gate/openapi-v2.yaml
```

4. **SARIF 2.1.0 CI gate** (exits `1` when any breaking change is detected):

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith diff-schema \
  --format sarif \
  --fail-on-breaking \
  examples/schema-compat-gate/openapi-v1.yaml \
  examples/schema-compat-gate/openapi-v2.yaml
```

5. **Pure CUE vs CUE compatibility check**:

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith diff-schema \
  examples/schema-compat-gate/schema-v1.cue \
  examples/schema-compat-gate/schema-v2.cue

./_build/native/release/build/cmd/cuesmith/cuesmith diff-schema \
  --format markdown \
  examples/schema-compat-gate/schema-v1.cue \
  examples/schema-compat-gate/schema-v2.cue

./_build/native/release/build/cmd/cuesmith/cuesmith diff-schema \
  --format sarif \
  --fail-on-breaking \
  examples/schema-compat-gate/schema-v1.cue \
  examples/schema-compat-gate/schema-v2.cue
```

## GitHub Actions PR Gate Workflow

Copy this workflow snippet into `.github/workflows/schema-compat.yml` to download and SHA-256-verify a pinned `cuesmith` release binary onto `$GITHUB_PATH`, publish compatibility summary tables to `$GITHUB_STEP_SUMMARY`, and upload SARIF 2.1.0 findings to GitHub Code Scanning on pull requests:

> **Notes**:
> - `CUESMITH_VERSION` is pinned to the latest publicly published GitHub Release (`0.3.3`). Update it when adopting a newer published release.
> - Verifying the tarball against the same-origin `SHA256SUMS` file guards against corrupted or truncated downloads; it does not by itself provide independent third-party supply-chain attestation.
> - `github/codeql-action/upload-sarif@v4` requires GitHub Code Scanning to be enabled for the repository along with `security-events: write` permission (public repositories or repositories with GitHub Advanced Security / Code Security enabled).

```yaml
name: Schema Compatibility Gate

on:
  pull_request:

permissions:
  contents: read
  security-events: write

env:
  CUESMITH_VERSION: "0.3.3"

jobs:
  schema-compat:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v6

      - name: Install CueSmith (SHA-256 verified)
        shell: bash
        run: |
          set -euo pipefail
          ARCHIVE="cuesmith-v${CUESMITH_VERSION}-linux-x86_64.tar.gz"
          BASE_URL="https://github.com/BigSaltyMan/cuesmith/releases/download/v${CUESMITH_VERSION}"
          INSTALL_DIR="${RUNNER_TEMP}/cuesmith-v${CUESMITH_VERSION}"
          rm -rf "${INSTALL_DIR}"
          mkdir -p "${INSTALL_DIR}"
          curl -fsSL "${BASE_URL}/${ARCHIVE}" -o "${INSTALL_DIR}/${ARCHIVE}"
          curl -fsSL "${BASE_URL}/SHA256SUMS" -o "${INSTALL_DIR}/SHA256SUMS"
          expected="$(
            awk -v file="${ARCHIVE}" '
              $2 == file && NF == 2 { n++; hash = $1 }
              END {
                if (n != 1) exit 1
                print hash
              }
            ' "${INSTALL_DIR}/SHA256SUMS"
          )"
          [[ "${expected}" =~ ^[0-9a-fA-F]{64}$ ]]
          (cd "${INSTALL_DIR}" && printf '%s  %s\n' "${expected}" "${ARCHIVE}" | sha256sum -c -)
          tar -xzf "${INSTALL_DIR}/${ARCHIVE}" -C "${INSTALL_DIR}"
          BIN_DIR="${INSTALL_DIR}/cuesmith-v${CUESMITH_VERSION}-linux-x86_64"
          test -x "${BIN_DIR}/cuesmith"
          echo "${BIN_DIR}" >> "$GITHUB_PATH"

      - name: Verify CueSmith binary version
        shell: bash
        run: |
          set -euo pipefail
          actual="$(cuesmith version)"
          test "${actual}" = "cuesmith ${CUESMITH_VERSION}"

      - name: Write schema compatibility summary
        shell: bash
        run: |
          set -euo pipefail
          cuesmith diff-schema \
            --format markdown \
            examples/schema-compat-gate/openapi-v1.yaml \
            examples/schema-compat-gate/openapi-v2.yaml >> "$GITHUB_STEP_SUMMARY"

      - name: Run SARIF compatibility gate
        id: sarif_gate
        shell: bash
        run: |
          set -euo pipefail
          rm -f schema-compat.sarif
          rc=0
          cuesmith diff-schema \
            --format sarif \
            --fail-on-breaking \
            -o schema-compat.sarif \
            examples/schema-compat-gate/openapi-v1.yaml \
            examples/schema-compat-gate/openapi-v2.yaml || rc=$?
          if [[ ( "${rc}" -eq 0 || "${rc}" -eq 1 ) && -s schema-compat.sarif ]]; then
            if python3 -c 'import json, sys; d=json.load(open("schema-compat.sarif", encoding="utf-8")); sys.exit(0 if isinstance(d, dict) and d.get("version") == "2.1.0" and isinstance(d.get("runs"), list) else 1)'; then
              echo "generated=true" >> "$GITHUB_OUTPUT"
            fi
          fi
          exit "${rc}"

      - name: Upload SARIF report
        if: ${{ !cancelled() && steps.sarif_gate.outputs.generated == 'true' }}
        uses: github/codeql-action/upload-sarif@v4
        with:
          sarif_file: schema-compat.sarif
          category: cuesmith-schema-compat
```
