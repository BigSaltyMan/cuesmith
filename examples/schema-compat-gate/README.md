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

Copy this workflow snippet into `.github/workflows/schema-compat.yml` to publish compatibility summary tables to `$GITHUB_STEP_SUMMARY` and upload SARIF 2.1.0 findings to GitHub Code Scanning on pull requests:

```yaml
name: Schema Compatibility Gate

on:
  pull_request:

permissions:
  contents: read
  security-events: write

jobs:
  schema-compat:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Write schema compatibility summary
        run: |
          cuesmith diff-schema \
            --format markdown \
            examples/schema-compat-gate/openapi-v1.yaml \
            examples/schema-compat-gate/openapi-v2.yaml >> "$GITHUB_STEP_SUMMARY"

      - name: Run SARIF compatibility gate
        run: |
          cuesmith diff-schema \
            --format sarif \
            --fail-on-breaking \
            -o schema-compat.sarif \
            examples/schema-compat-gate/openapi-v1.yaml \
            examples/schema-compat-gate/openapi-v2.yaml

      - name: Upload SARIF report
        if: always()
        uses: github/codeql-action/upload-sarif@v3
        with:
          sarif_file: schema-compat.sarif
          category: cuesmith-schema-compat
```
