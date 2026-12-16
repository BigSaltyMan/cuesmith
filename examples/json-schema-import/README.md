# JSON Schema Import & Validation Example (`json-schema-import`)

This example demonstrates importing a JSON Schema Draft 2020-12 specification into a CUE `#Schema` definition with `cuesmith import-schema`, then validating external JSON documents against the generated CUE schema with `cuesmith vet`.

## Files

- [`service.schema.json`](./service.schema.json) — Draft 2020-12 JSON Schema exercising:
  - `type`, `properties`, `required`, `additionalProperties: false`
  - String constraints: `minLength`, `maxLength`, `pattern`, `enum`
  - Numeric constraints: `type: "integer"`, `minimum`, `maximum`, `multipleOf`
  - Array constraints: `items`, `minItems`, `maxItems`, `uniqueItems`
  - Local definitions & references: `$defs` (`Endpoint`, `RetryPolicy`) and `$ref` (`#/$defs/Endpoint`, `#/$defs/RetryPolicy`)
- [`valid.json`](./valid.json) — Strict RFC 8259 JSON payload satisfying every schema constraint.
- [`invalid.json`](./invalid.json) — Strict RFC 8259 JSON payload violating multiple constraints (`name` pattern, `env` enum, `replicas` minimum, `endpoint.host` minLength, `endpoint.port` maximum, `endpoint.extra` additionalProperties, `retry.maxAttempts` maximum, `retry.backoffMs` multipleOf, `tags` uniqueItems, and `unexpectedRootField` additionalProperties).

## Workflow

Build the native `cuesmith` CLI from the repository root:

```sh
python3 scripts/build_cli.py
```

1. **Import the JSON Schema into CUE**:

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith import-schema \
  examples/json-schema-import/service.schema.json > /tmp/service.cue
```

2. **Validate the valid payload against `#Schema`** (exits `0`):

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith vet -d "#Schema" \
  /tmp/service.cue \
  examples/json-schema-import/valid.json
```

3. **Validate the invalid payload with structured JSON diagnostics** (exits `1`):

```sh
./_build/native/release/build/cmd/cuesmith/cuesmith vet --json -d "#Schema" \
  /tmp/service.cue \
  examples/json-schema-import/invalid.json
```

4. **Using the MoonBit Library API**:

```moonbit
match @cuesmith.import_json_schema(schema_json, def_name="#Service") {
  Ok(cue_schema) =>
    match @cuesmith.vet_json(cue_schema, data_json, def_name="#Service") {
      Ok(val) => println(@cuesmith.format_value(val))
      Err(errs) =>
        for err in errs {
          println(err.format())
        }
    }
  Err(errs) =>
    for err in errs {
      println(err.format())
    }
}
```

See [`docs/language-support.md`](../../docs/language-support.md) for the complete matrix of supported Draft-07 / Draft 2020-12 JSON Schema keywords and fail-closed boundaries.
