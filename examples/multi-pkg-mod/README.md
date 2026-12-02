# Multi-Package CUE Module Example (`multi-pkg-mod`)

This example demonstrates a multi-package CUE module using `cue.mod/module.cue`, directory-level package aggregation, multi-file unification within a package, and cross-package local imports (both unaliased and explicitly aliased) alongside stdlib imports.

## Files

- [`cue.mod/module.cue`](./cue.mod/module.cue) — Declares module `example.com/platform@v0` with `language.version: "v0.9.0"`.
- [`schema/service.cue`](./schema/service.cue) — `package schema`: defines `#Port`, `#Service`, hidden `_defaultTimeout`, optional `tls?` struct, label constraints, and aliased pattern `#LabelSet` (`labels?: [K=string]: string`).
- [`defaults/prod.cue`](./defaults/prod.cue) — `package defaults`: imports `"example.com/platform/schema"` and defines `#ProdService` unifying `schema.#Service` with production replica defaults (`replicas: *3 | int & >=2`).
- [`app/api.cue`](./app/api.cue) & [`app/worker.cue`](./app/worker.cue) — `package app`: unify across multiple files in the same package (sharing package-local hidden `_env`), import `"example.com/platform/defaults"`, `svc "example.com/platform/schema"`, and `"strings"`, and export concrete `services.api` and `services.worker`.

## Running with the `cuesmith` CLI

Build the native CLI from the repository root (if not already built):

```sh
python3 scripts/build_cli.py
```

Run commands from `examples/multi-pkg-mod/` (assuming `cuesmith` is on `PATH` or invoked via `../../_build/native/release/build/cmd/cuesmith/cuesmith`):

```sh
cd examples/multi-pkg-mod

# Export the concrete service configuration as JSON
cuesmith export ./app

# Validate all constraints across the module
cuesmith vet ./app

# Print evaluated definitions of the schema package
cuesmith def ./schema

# Export #Service as JSON Schema Draft 2020-12
cuesmith export-schema -d "#Service" ./schema

# Check or preview redundant concrete fields in ./app (deps remain read-only)
cuesmith trim --check ./app
cuesmith trim --diff ./app

# Visualize the module package dependency graph (./app -> ./defaults -> ./schema)
cuesmith graph --format mermaid ./app
cuesmith graph --format dot ./app
cuesmith graph --format json ./app
cuesmith graph --format mermaid --include-stdlib ./app
```
