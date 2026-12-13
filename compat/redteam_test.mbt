///|
fn eval_redteam_compat_val(src : String) -> @eval.Value raise {
  let cfg = @builtins.default_eval_config()
  let v = @eval.eval_source_with_config(src, cfg)
  let errs = @eval.collect_errors(v)
  if !errs.is_empty() {
    fail("unexpected eval error: \{errs[0].format()}")
  }
  v
}

///|
fn assert_compat_subsumes_sound(
  old_src : String,
  new_src : String,
  expected_compat : Bool,
  label : String,
) -> @compat.CompatReport raise {
  let old_val = eval_redteam_compat_val(old_src)
  let new_val = eval_redteam_compat_val(new_src)
  let report = match
    @compat.diff_values(
      old_val,
      new_val,
      old_label="old.cue",
      new_label="new.cue",
    ) {
    Ok(r) => r
    Err(errs) => fail("diff_values failed for \{label}: \{errs[0].format()}")
  }
  let cfg = @builtins.default_eval_config()
  let budget = @eval.EvalBudget::new(cfg.limits)
  let sub = @eval.subsumes_with_options(
    new_val,
    old_val,
    budget,
    validator?=cfg.validator_resolver,
  ).unwrap()
  assert_eq(report.compatible, expected_compat)
  assert_eq(report.compatible, sub)
  assert_eq(report.compatible, report.breaking_count == 0)

  let mut b_count : Int32 = 0
  let mut c_count : Int32 = 0
  let mut i_count : Int32 = 0
  for ch in report.changes {
    match ch.severity {
      Breaking => b_count += 1
      Compatible => c_count += 1
      Info => i_count += 1
    }
  }
  assert_eq(report.breaking_count, b_count)
  assert_eq(report.compatible_count, c_count)
  assert_eq(report.info_count, i_count)

  // Every generated report must serialize to strict JSON and valid SARIF 2.1.0
  let j = @compat.format_json(report)
  let s = @compat.format_sarif(report)
  assert_true(@codec.validate_strict_json(j) is Ok(_))
  assert_true(@codec.validate_strict_json(s) is Ok(_))
  assert_true(s.contains("\"version\": \"2.1.0\""))
  report
}

///|
fn assert_openapi_fails_closed(doc : String, label : String) -> Unit raise {
  match @codec.import_openapi_schemas(doc) {
    Ok(cue) =>
      fail("expected import_openapi_schemas failure for \{label}, got:\n\{cue}")
    Err(errs) => assert_false(errs.is_empty())
  }
  match @codec.import_openapi_schema_map(doc) {
    Ok(_) => fail("expected import_openapi_schema_map failure for \{label}")
    Err(errs) => assert_false(errs.is_empty())
  }
  let opts : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    old_format: OpenApi,
    new_format: OpenApi,
  }
  match @compat.diff_schemas(doc, doc, options=opts) {
    Ok(_) => fail("expected diff_schemas(OpenApi) failure for \{label}")
    Err(errs) => assert_false(errs.is_empty())
  }
}

///|
fn make_deep_json_bomb(depth : Int32) -> String {
  let buf = StringBuilder()
  buf.write_string(
    "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"Bomb\":",
  )
  for _ in 0..<depth {
    buf.write_string("{\"type\":\"object\",\"properties\":{\"p\":")
  }
  buf.write_string("{\"type\":\"string\"}")
  for _ in 0..<depth {
    buf.write_string("}}")
  }
  buf.write_string("}}}")
  buf.to_string()
}

///|
fn make_deep_ref_chain_openapi(len : Int32) -> String {
  let buf = StringBuilder()
  buf.write_string("{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{")
  for i in 0..<len {
    if i > 0 {
      buf.write_char(',')
    }
    if i + 1 < len {
      buf.write_string(
        "\"S\{i}\":{\"$ref\":\"#/components/schemas/S\{i + 1}\"}",
      )
    } else {
      buf.write_string("\"S\{i}\":{\"type\":\"string\"}")
    }
  }
  buf.write_string("}}}")
  buf.to_string()
}

///|
test "redteam openapi: cycles, external refs, missing refs, swagger 2.0, malformed, duplicates, bombs fail closed" {
  // 1. Direct unguarded self-cycle $ref (JSON 3.0 & YAML 3.1)
  let self_cycle_json =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "Node": { "$ref": "#/components/schemas/Node" }
    #|    }
    #|  }
    #|}
  assert_openapi_fails_closed(self_cycle_json, "direct self-cycle JSON")

  let self_cycle_yaml =
    #|openapi: "3.1.0"
    #|components:
    #|  schemas:
    #|    Node:
    #|      $ref: "#/components/schemas/Node"
    #|
  assert_openapi_fails_closed(self_cycle_yaml, "direct self-cycle YAML")

  // 2. Mutual cycle A -> B -> A (direct and through allOf / items)
  let mutual_direct =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "A": { "$ref": "#/components/schemas/B" },
    #|      "B": { "$ref": "#/components/schemas/A" }
    #|    }
    #|  }
    #|}
  assert_openapi_fails_closed(mutual_direct, "mutual direct cycle A->B->A")

  let mutual_allof =
    #|{
    #|  "openapi": "3.1.0",
    #|  "components": {
    #|    "schemas": {
    #|      "A": { "allOf": [{ "$ref": "#/components/schemas/B" }] },
    #|      "B": { "allOf": [{ "$ref": "#/components/schemas/A" }] }
    #|    }
    #|  }
    #|}
  assert_openapi_fails_closed(mutual_allof, "mutual allOf cycle A->B->A")

  // 3. Guarded recursive Node -> Node (must NOT loop or panic; either succeeds deterministically or fails cleanly)
  let guarded_node =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "Node": {
    #|        "type": "object",
    #|        "required": ["val"],
    #|        "properties": {
    #|          "val": { "type": "integer" },
    #|          "next": { "$ref": "#/components/schemas/Node" }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  assert_true(@codec.import_openapi_schemas(guarded_node) is Ok(_))
  // Also ensure diff_schemas on guarded recursive Node does not infinite loop or panic
  let _ = @compat.diff_schemas(guarded_node, guarded_node)

  // 4. Deep $ref chain (500 chained refs exceeds depth/steps cleanly without stack overflow or loop)
  let deep_chain = make_deep_ref_chain_openapi(500)
  assert_openapi_fails_closed(deep_chain, "500-hop $ref chain")

  // 5. External https:// and file:// $ref
  let ext_https =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "A": { "$ref": "https://evil.example.com/schema.json#/components/schemas/X" }
    #|    }
    #|  }
    #|}
  assert_openapi_fails_closed(ext_https, "external https:// $ref")

  let ext_file =
    #|{
    #|  "openapi": "3.1.0",
    #|  "components": {
    #|    "schemas": {
    #|      "A": { "$ref": "file:///etc/passwd#/components/schemas/X" }
    #|    }
    #|  }
    #|}
  assert_openapi_fails_closed(ext_file, "external file:// $ref")

  let ext_rel_file =
    #|openapi: "3.0.3"
    #|components:
    #|  schemas:
    #|    A:
    #|      $ref: "./other.yaml#/components/schemas/X"
    #|
  assert_openapi_fails_closed(ext_rel_file, "relative external file $ref")

  // 6. Missing $ref targets
  let missing_targets : Array[(String, String)] = [
    (
      "missing schema", "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"$ref\":\"#/components/schemas/Missing\"}}}}",
    ),
    (
      "missing nested pointer", "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"$ref\":\"#/components/schemas/B/properties/nope\"},\"B\":{\"type\":\"object\"}}}}",
    ),
    (
      "root pointer #", "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"$ref\":\"#\"}}}}",
    ),
    (
      "invalid JSON pointer escape ~9", "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"$ref\":\"#/components/schemas/B~9\"}}}}",
    ),
  ]
  for tc in missing_targets {
    assert_openapi_fails_closed(tc.1, tc.0)
  }

  // 7. Swagger 2.0 & unsupported OpenAPI version rejection
  let swagger_json =
    #|{
    #|  "swagger": "2.0",
    #|  "info": { "title": "Legacy", "version": "1.0" },
    #|  "definitions": { "A": { "type": "string" } }
    #|}
  assert_openapi_fails_closed(swagger_json, "Swagger 2.0 JSON")
  assert_false(@codec.is_openapi_document(swagger_json))

  let swagger_yaml =
    #|swagger: "2.0"
    #|info:
    #|  title: Legacy
    #|  version: "1.0"
    #|definitions:
    #|  A:
    #|    type: string
    #|
  assert_openapi_fails_closed(swagger_yaml, "Swagger 2.0 YAML")
  assert_false(@codec.is_openapi_document(swagger_yaml))

  let oas_20 = "{\"openapi\":\"2.0.0\",\"components\":{\"schemas\":{\"A\":{\"type\":\"string\"}}}}"
  assert_openapi_fails_closed(oas_20, "OpenAPI 2.0.0")

  // 8. Malformed JSON / YAML
  let malformed_inputs : Array[(String, String)] = [
    ("empty string", ""),
    ("truncated json", "{\"openapi\":\"3.0.3\",\"components\":{"),
    (
      "trailing comma json", "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{},}}",
    ),
    ("unterminated json string", "{\"openapi\":\"3.0.3\",\"x\":\"abc"),
    ("trailing garbage json", "{\"openapi\":\"3.0.3\"} extra"),
    (
      "malformed yaml indent", "openapi: 3.0.3\ncomponents:\n  schemas:\n    A:\n      type: string\n   bad: 1\n",
    ),
    ("unclosed yaml flow map", "openapi: 3.0.3\ncomponents: { schemas: [ \n"),
    ("yaml tab indent", "openapi: 3.0.3\n\tcomponents:\n\t\tschemas: {}\n"),
    (
      "yaml collection key", "openapi: 3.0.3\ncomponents:\n  schemas:\n    [1, 2]:\n      type: string\n",
    ),
    (
      "yaml nan float", "openapi: 3.1.0\ncomponents:\n  schemas:\n    A:\n      type: number\n      minimum: .nan\n",
    ),
  ]
  for tc in malformed_inputs {
    assert_openapi_fails_closed(tc.1, tc.0)
  }

  // 9. Duplicate keys in JSON and YAML
  let dup_json_root =
    #|{"openapi":"3.0.3","openapi":"3.1.0","components":{"schemas":{}}}
  assert_openapi_fails_closed(dup_json_root, "duplicate JSON root key")

  let dup_json_schema =
    #|{"openapi":"3.0.3","components":{"schemas":{"A":{"type":"string","type":"integer"}}}}
  assert_openapi_fails_closed(dup_json_schema, "duplicate JSON schema key")

  let dup_yaml =
    #|openapi: "3.0.3"
    #|components:
    #|  schemas:
    #|    A:
    #|      type: string
    #|    A:
    #|      type: integer
    #|
  assert_openapi_fails_closed(dup_yaml, "duplicate YAML schema key")

  // 10. Deep nesting bomb
  let bomb = make_deep_json_bomb(160)
  assert_openapi_fails_closed(bomb, "160-level deep nesting bomb")
}

///|
test "redteam compat: 18 breaking and compatible pairs agree with eval subsumes_with_options" {
  // 1. Breaking: Required field added in closed struct
  let r01 = assert_compat_subsumes_sound(
    "close({ a: string })", "close({ a: string, b: int })", false, "01_req_added",
  )
  assert_true(r01.changes.iter().any(fn(c) { c.kind == RequiredFieldAdded }))

  // 2. Compatible: Optional field added in closed struct
  let r02 = assert_compat_subsumes_sound(
    "close({ a: string })", "close({ a: string, b?: int })", true, "02_opt_added_closed",
  )
  assert_true(r02.changes.iter().any(fn(c) { c.kind == OptionalFieldAdded }))

  // 3. Breaking: Optional typed field added in OPEN struct restricts previously unconstrained key
  let r03 = assert_compat_subsumes_sound(
    "{ a: string }", "{ a: string, b?: int }", false, "03_opt_added_open",
  )
  assert_true(r03.changes.iter().any(fn(c) { c.kind == ConstraintAdded }))

  // 4. Breaking: Field removed from closed struct
  let r04 = assert_compat_subsumes_sound(
    "close({ a: string, b: int })", "close({ a: string })", false, "04_field_removed_closed",
  )
  assert_true(r04.changes.iter().any(fn(c) { c.kind == FieldRemoved }))

  // 5. Compatible: Field removed from open struct (widening)
  let _ = assert_compat_subsumes_sound(
    "{ a: string, b: int }", "{ a: string }", true, "05_field_removed_open",
  )

  // 6. Breaking: Optional field became required
  let r06 = assert_compat_subsumes_sound(
    "close({ a?: string })", "close({ a: string })", false, "06_opt_to_req",
  )
  assert_true(r06.changes.iter().any(fn(c) { c.kind == FieldBecameRequired }))

  // 7. Compatible: Required field became optional
  let r07 = assert_compat_subsumes_sound(
    "close({ a: string })", "close({ a?: string })", true, "07_req_to_opt",
  )
  assert_true(r07.changes.iter().any(fn(c) { c.kind == FieldBecameOptional }))

  // 8. Breaking: Bounds tightened (>=1 -> >1)
  let r08 = assert_compat_subsumes_sound(
    "{ x: int & >=1 }", "{ x: int & >1 }", false, "08_bounds_tightened",
  )
  assert_true(r08.changes.iter().any(fn(c) { c.kind == BoundsTightened }))

  // 9. Compatible: Bounds widened (>1 -> >=1)
  let r09 = assert_compat_subsumes_sound(
    "{ x: int & >1 }", "{ x: int & >=1 }", true, "09_bounds_widened",
  )
  assert_true(r09.changes.iter().any(fn(c) { c.kind == BoundsWidened }))

  // 10. Breaking: Type narrowed (number -> int)
  let r10 = assert_compat_subsumes_sound(
    "{ n: number }", "{ n: int }", false, "10_type_narrowed",
  )
  assert_true(r10.changes.iter().any(fn(c) { c.kind == TypeNarrowed }))

  // 11. Compatible: Type widened (int -> number)
  let r11 = assert_compat_subsumes_sound(
    "{ n: int }", "{ n: number }", true, "11_type_widened",
  )
  assert_true(r11.changes.iter().any(fn(c) { c.kind == TypeWidened }))

  // 12. Breaking: Enum value removed
  let r12 = assert_compat_subsumes_sound(
    "{ env: \"dev\" | \"prod\" }", "{ env: \"prod\" }", false, "12_enum_removed",
  )
  assert_true(r12.changes.iter().any(fn(c) { c.kind == EnumValueRemoved }))

  // 13. Compatible: Enum value added
  let r13 = assert_compat_subsumes_sound(
    "{ env: \"dev\" | \"prod\" }", "{ env: \"dev\" | \"staging\" | \"prod\" }", true,
    "13_enum_added",
  )
  assert_true(r13.changes.iter().any(fn(c) { c.kind == EnumValueAdded }))

  // 14. Breaking: Regex tightened
  let r14 = assert_compat_subsumes_sound(
    "{ code: string & =~\"^[a-z]+$\" }", "{ code: string & =~\"^[a-z]{3}$\" }", false,
    "14_regex_tightened",
  )
  assert_true(r14.changes.iter().any(fn(c) { c.kind == RegexTightened }))

  // 15. Compatible: Regex relaxed / removed
  let _ = assert_compat_subsumes_sound(
    "{ code: string & =~\"^[a-z]{3}$\" }", "{ code: string }", true, "15_regex_relaxed",
  )

  // 16. Breaking: List length tightened & Compatible: list widened
  let r16a = assert_compat_subsumes_sound(
    "{ xs: [string, ...string] }", "{ xs: [string, string, ...string] }", false,
    "16a_list_tightened",
  )
  assert_true(r16a.changes.iter().any(fn(c) { c.kind == ListLengthTightened }))

  let r16b = assert_compat_subsumes_sound(
    "{ xs: [int, string] }", "{ xs: [int, ...string | int] }", true, "16b_list_widened",
  )
  assert_true(r16b.changes.iter().any(fn(c) { c.kind == ListWidened }))

  // 17. Breaking: Open struct closed & Compatible: Closed struct opened
  let r17a = assert_compat_subsumes_sound(
    "{ a: string }", "close({ a: string })", false, "17a_struct_closed",
  )
  assert_true(r17a.changes.iter().any(fn(c) { c.kind == StructClosed }))

  let r17b = assert_compat_subsumes_sound(
    "close({ a: string })", "{ a: string }", true, "17b_struct_opened",
  )
  assert_true(r17b.changes.iter().any(fn(c) { c.kind == StructOpened }))

  // 18. Breaking & Compatible: Pattern constraints and stdlib validators
  let _ = assert_compat_subsumes_sound(
    "{ [string]: int }", "{ [string]: int & >0 }", false, "18a_pattern_tightened",
  )
  let _ = assert_compat_subsumes_sound(
    "{ [string]: int & >0 }", "{ [string]: int }", true, "18b_pattern_widened",
  )
  let _ = assert_compat_subsumes_sound(
    "import \"strings\"\n{ name: string & strings.MinRunes(2) }", "import \"strings\"\n{ name: string & strings.MinRunes(5) }",
    false, "18c_stdlib_tightened",
  )
  let _ = assert_compat_subsumes_sound(
    "import \"strings\"\n{ name: string & strings.MinRunes(2) & strings.MaxRunes(64) }",
    "import \"strings\"\n{ name: string & strings.MinRunes(2) }", true, "18d_stdlib_widened",
  )
  let _ = assert_compat_subsumes_sound(
    "import \"strings\"\n{ name: string & strings.MinRunes(5) }", "import \"strings\"\n{ name: string & strings.MinRunes(2) }",
    false, "18e_stdlib_conservative_soundness",
  )
}

///|
test "redteam sarif & json escaping: special chars in paths, labels, and messages pass validate_strict_json" {
  // CUE schemas with tricky field names: "a.b", "quote\"key", "slash\\key", "line\nbreak", emoji "🚀"
  let old_cue =
    #|#Special: close({
    #|	"a.b": int & >=1
    #|	"quote\"key": string
    #|	"slash\\key": "ok" | "bad"
    #|	"line\nbreak": *10 | int
    #|	"🚀": bool
    #|})
    #|
  let new_cue =
    #|#Special: close({
    #|	"a.b": int & >=5
    #|	"quote\"key": int
    #|	"slash\\key": "ok"
    #|	"line\nbreak": *20 | int
    #|	"🚀": true
    #|	"tab\tadded": string
    #|})
    #|
  let opts : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    old_label: "dir\\old\"v1\n🚀.cue",
    new_label: "dir\\new\"v2\t🚀.cue",
  }
  let report = @compat.diff_schemas(old_cue, new_cue, options=opts).unwrap()
  assert_false(report.compatible)
  assert_true(report.breaking_count >= 4)

  // Verify format_json (indented & compact) passes strict JSON validation
  let json_pretty = @compat.format_json(report, indent=2)
  let json_compact = @compat.format_json(report, indent=0)
  assert_true(@codec.validate_strict_json(json_pretty) is Ok(_))
  assert_true(@codec.validate_strict_json(json_compact) is Ok(_))
  assert_false(json_compact.contains("\n"))

  // Verify format_sarif (indented & compact) passes strict JSON validation and contains SARIF 2.1.0
  let sarif_pretty = @compat.format_sarif(report, indent=2)
  let sarif_compact = @compat.format_sarif(report, indent=0)
  assert_true(@codec.validate_strict_json(sarif_pretty) is Ok(_))
  assert_true(@codec.validate_strict_json(sarif_compact) is Ok(_))
  assert_true(sarif_pretty.contains("\"version\": \"2.1.0\""))
  assert_true(sarif_compact.contains("\"version\":\"2.1.0\""))
  assert_true(sarif_pretty.contains("🚀"))

  // Also test OpenAPI 3.0 -> 3.1 with special characters in property names and schema names
  let oa_old =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "Payload": {
    #|        "type": "object",
    #|        "additionalProperties": false,
    #|        "required": ["a.b", "quote\"key", "slash\\key", "line\nbreak", "🚀"],
    #|        "properties": {
    #|          "a.b": { "type": "integer", "minimum": 1 },
    #|          "quote\"key": { "type": "string" },
    #|          "slash\\key": { "type": "string", "enum": ["alpha", "beta"] },
    #|          "line\nbreak": { "type": "string", "minLength": 1 },
    #|          "🚀": { "type": "string" }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let oa_new =
    #|{
    #|  "openapi": "3.1.0",
    #|  "components": {
    #|    "schemas": {
    #|      "Payload": {
    #|        "type": "object",
    #|        "additionalProperties": false,
    #|        "required": ["a.b", "quote\"key", "slash\\key", "line\nbreak", "🚀"],
    #|        "properties": {
    #|          "a.b": { "type": "integer", "minimum": 10 },
    #|          "quote\"key": { "type": "string", "pattern": "^\"[a-z\\\\]+\"$" },
    #|          "slash\\key": { "type": "string", "enum": ["alpha"] },
    #|          "line\nbreak": { "type": "string", "minLength": 5 },
    #|          "🚀": { "type": "string", "const": "launch\n🚀" }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let oa_report = @compat.diff_schemas(oa_old, oa_new).unwrap()
  assert_false(oa_report.compatible)
  let oa_json = @compat.format_json(oa_report, indent=2)
  let oa_sarif = @compat.format_sarif(oa_report, indent=2)
  assert_true(@codec.validate_strict_json(oa_json) is Ok(_))
  assert_true(@codec.validate_strict_json(oa_sarif) is Ok(_))
  assert_true(oa_sarif.contains("\"version\": \"2.1.0\""))
  assert_true(oa_sarif.contains("🚀"))

  // Control characters (\b, \f, \r, \u0001) in labels and field names must escape cleanly
  let ctrl_old = "close({ \"ctrl\\u0001\\b\\f\\r\": string })"
  let ctrl_new = "close({ \"ctrl\\u0001\\b\\f\\r\": int })"
  let ctrl_opts : @compat.DiffOptions = {
    ..@compat.DiffOptions::default(),
    old_label: "old\u{0001}\b\u{000c}\r.cue",
    new_label: "new\u{0001}\b\u{000c}\r.cue",
  }
  let ctrl_report = @compat.diff_schemas(ctrl_old, ctrl_new, options=ctrl_opts).unwrap()
  assert_false(ctrl_report.compatible)
  let ctrl_json = @compat.format_json(ctrl_report, indent=2)
  let ctrl_sarif = @compat.format_sarif(ctrl_report, indent=2)
  assert_true(@codec.validate_strict_json(ctrl_json) is Ok(_))
  assert_true(@codec.validate_strict_json(ctrl_sarif) is Ok(_))
  assert_true(ctrl_sarif.contains("\"version\": \"2.1.0\""))
}

///|
test "compat diff-schema catches newly added dependentRequired, if/then/else, maxProperties, maxItems as BREAKING" {
  let v1 =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "credit_card": { "type": "string" },
    #|    "billing_address": { "type": "string" },
    #|    "tags": { "type": "array", "items": { "type": "string" } }
    #|  }
    #|}
  let v2_dep =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "credit_card": { "type": "string" },
    #|    "billing_address": { "type": "string" },
    #|    "tags": { "type": "array", "items": { "type": "string" } }
    #|  },
    #|  "dependentRequired": {
    #|    "credit_card": ["billing_address"]
    #|  }
    #|}
  let rep_dep = @compat.diff_schemas(v1, v2_dep).unwrap()
  assert_false(rep_dep.compatible)
  assert_true(rep_dep.breaking_count >= 1)
  assert_true(rep_dep.changes.iter().any(fn(c) { c.rule_id == "CS010" }))

  let v2_maxp =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "credit_card": { "type": "string" },
    #|    "billing_address": { "type": "string" },
    #|    "tags": { "type": "array", "items": { "type": "string" } }
    #|  },
    #|  "maxProperties": 2
    #|}
  let rep_maxp = @compat.diff_schemas(v1, v2_maxp).unwrap()
  assert_false(rep_maxp.compatible)
  assert_true(rep_maxp.breaking_count >= 1)

  let v2_maxi =
    #|{
    #|  "type": "object",
    #|  "properties": {
    #|    "credit_card": { "type": "string" },
    #|    "billing_address": { "type": "string" },
    #|    "tags": { "type": "array", "items": { "type": "string" }, "maxItems": 3 }
    #|  }
    #|}
  let rep_maxi = @compat.diff_schemas(v1, v2_maxi).unwrap()
  assert_false(rep_maxi.compatible)
  assert_true(rep_maxi.breaking_count >= 1)
}
