# Basic Configuration Validation Example (`basic-vet`)

This example demonstrates two ways to use **CueSmith (`BigSaltyMan/cuesmith`)**:

1. **CLI validation** — validating external JSON configuration files (`valid.json`, `invalid.json`) against a closed CUE schema (`schema.cue`) using `cuesmith vet`.
2. **Standalone MoonBit library consumer** — compiling and running a minimal MoonBit executable (`moon.work`, `moon.mod`, `moon.pkg`, `main.mbt`) that calls `@cuesmith.vet_json` and `@cuesmith.export_json` across `wasm-gc`, `js`, and `native`.

## Files

- [`schema.cue`](./schema.cue) — Closed `#ServiceConfig` definition using numeric bounds (`>=1 & <=65535`), defaults (`*8080`, `*"127.0.0.1"`, `*"30s"`), enum disjunctions, regex constraints, optional nested structs (`tls?`), and stdlib validators (`net.IPv4`, `strings.MinRunes`/`MaxRunes`, `time.Duration`).
- [`valid.json`](./valid.json) — Strict RFC 8259 JSON payload satisfying `#ServiceConfig`.
- [`invalid.json`](./invalid.json) — Strict RFC 8259 JSON payload triggering multi-error diagnostics (invalid `name` regex, out-of-range `port` and `replicas`, invalid `env` enum, and disallowed `unknownFlag` field on a closed struct).
- [`moon.work`](./moon.work) / [`moon.mod`](./moon.mod) / [`moon.pkg`](./moon.pkg) / [`main.mbt`](./main.mbt) — Standalone MoonBit consumer project linking the local `BigSaltyMan/cuesmith` module via `moon.work`.

---

## Part 1: Running with the `cuesmith` CLI

From the repository root, build the native binary (if not already built):

```sh
python3 scripts/build_cli.py
```

Validate the valid configuration (exits `0` silently):

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith vet \
  examples/basic-vet/schema.cue \
  examples/basic-vet/valid.json
```

Validate the invalid configuration with human-readable or structured `--json` output (exits `1`):

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith vet \
  examples/basic-vet/schema.cue \
  examples/basic-vet/invalid.json

./_build/native/release/build/cmd/cuesmith/cuesmith vet --json \
  examples/basic-vet/schema.cue \
  examples/basic-vet/invalid.json
```

---

## Part 2: Running the Standalone MoonBit Consumer

From `examples/basic-vet/`:

```sh
cd examples/basic-vet

# Strict formatting and typechecks across all 3 MoonBit targets
moon fmt --check
moon check --deny-warn --target wasm-gc .
moon check --deny-warn --target js .
moon check --deny-warn --target native .

# Run the executable (demonstrates @cuesmith.vet_json on valid/invalid data and @cuesmith.export_json)
moon run --target wasm-gc .
```

The program validates both a valid and an invalid JSON configuration via `@cuesmith.vet_json`, prints structured multi-error paths for the invalid payload, and unifies a base schema with a production overlay using `@cuesmith.export_json(..., indent=2)`.
