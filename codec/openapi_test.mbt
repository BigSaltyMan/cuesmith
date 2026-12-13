///|
fn oa_format_errs(errs : Array[@eval.CueError]) -> String {
  let sb = StringBuilder()
  for i, e in errs {
    if i > 0 {
      sb.write_string("; ")
    }
    sb.write_string(e.format())
  }
  sb.to_string()
}

///|
fn oa_eval_ok(cue_src : String) -> Unit raise {
  let v = @eval.eval_source_with_config(cue_src, js_test_eval_config())
  if v.is_bottom() {
    fail(
      "expected compiled OpenAPI CUE to evaluate cleanly, got errors: \{oa_format_errs(v.errors())}\nCUE:\n\{cue_src}",
    )
  }
}

///|
fn oa_vet_accepts(
  cue_src : String,
  json_instance : String,
  def_name~ : String = "#Schema",
) -> Unit raise {
  match
    @codec.vet_json_with_config(
      cue_src,
      json_instance,
      js_test_eval_config(),
      def_name~,
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail(
        "expected \{json_instance} to pass \{def_name}, got errors: \{oa_format_errs(errs)}\nCUE:\n\{cue_src}",
      )
  }
}

///|
fn oa_vet_rejects(
  cue_src : String,
  json_instance : String,
  def_name~ : String = "#Schema",
) -> Unit raise {
  match
    @codec.vet_json_with_config(
      cue_src,
      json_instance,
      js_test_eval_config(),
      def_name~,
    ) {
    Ok(v) =>
      fail(
        "expected \{json_instance} to FAIL \{def_name}, got Ok(\{@codec.format_value(v)})\nCUE:\n\{cue_src}",
      )
    Err(_) => ()
  }
}

///|
fn oa_vet_wrapped_accepts(
  cue_src : String,
  def_name : String,
  json_instance : String,
) -> Unit raise {
  let wrapped = "\{cue_src}\nroot: \{def_name}\n"
  match
    @codec.vet_json_with_config(
      wrapped,
      "{\"root\":\{json_instance}}",
      js_test_eval_config(),
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail(
        "expected \{json_instance} to pass \{def_name}, got errors: \{oa_format_errs(errs)}\nCUE:\n\{cue_src}",
      )
  }
}

///|
fn oa_vet_wrapped_rejects(
  cue_src : String,
  def_name : String,
  json_instance : String,
) -> Unit raise {
  let wrapped = "\{cue_src}\nroot: \{def_name}\n"
  match
    @codec.vet_json_with_config(
      wrapped,
      "{\"root\":\{json_instance}}",
      js_test_eval_config(),
    ) {
    Ok(v) =>
      fail(
        "expected \{json_instance} to FAIL \{def_name}, got Ok(\{@codec.format_value(v)})\nCUE:\n\{cue_src}",
      )
    Err(_) => ()
  }
}

///|
fn oa_import_all_ok(doc : String) -> String raise {
  match @codec.import_openapi_schemas(doc) {
    Ok(cue) => {
      oa_eval_ok(cue)
      cue
    }
    Err(errs) => fail("import_openapi_schemas failed: \{oa_format_errs(errs)}")
  }
}

///|
fn oa_import_one_ok(doc : String, name : String) -> String raise {
  match @codec.import_openapi_schemas(doc, schema_name=name) {
    Ok(cue) => {
      oa_eval_ok(cue)
      cue
    }
    Err(errs) =>
      fail("import_openapi_schemas(\{name}) failed: \{oa_format_errs(errs)}")
  }
}

///|
test "is_openapi_document recognizes 3.0.x and 3.1.x JSON/YAML and rejects others" {
  // Valid OpenAPI 3.0.x and 3.1.x JSON
  assert_true(
    @codec.is_openapi_document(
      "  \n\t{\"openapi\":\"3.0.3\",\"info\":{\"title\":\"API\",\"version\":\"1.0\"},\"paths\":{}}",
    ),
  )
  assert_true(@codec.is_openapi_document("{\"openapi\":\"3.0.0\"}"))
  assert_true(@codec.is_openapi_document("{\"openapi\":\"3.1.0\"}"))
  assert_true(@codec.is_openapi_document("{\"openapi\":\"3.1.1-rc1\"}"))

  // Valid OpenAPI 3.0.x and 3.1.x YAML (quoted and unquoted)
  assert_true(
    @codec.is_openapi_document(
      "openapi: 3.0.3\ninfo:\n  title: Petstore\n  version: \"1.0\"\npaths: {}\n",
    ),
  )
  assert_true(
    @codec.is_openapi_document(
      "openapi: \"3.1.0\"\ninfo:\n  title: Petstore\n  version: \"1.0\"\n",
    ),
  )

  // Rejected documents
  assert_false(
    @codec.is_openapi_document(
      "{\"swagger\":\"2.0\",\"info\":{\"title\":\"Old\",\"version\":\"1.0\"}}",
    ),
  )
  assert_false(@codec.is_openapi_document("swagger: \"2.0\"\npaths: {}\n"))
  assert_false(@codec.is_openapi_document("{\"openapi\":\"2.0\"}"))
  assert_false(@codec.is_openapi_document("{\"openapi\":\"3.2.0\"}"))
  assert_false(@codec.is_openapi_document("{\"openapi\":\"3.0.\"}"))
  assert_false(@codec.is_openapi_document("{\"openapi\":\"3.0\"}"))
  assert_false(@codec.is_openapi_document("{\"openapi\":3.0}"))
  assert_false(@codec.is_openapi_document("openapi: 3.0\n"))
  assert_false(
    @codec.is_openapi_document(
      "{\"$schema\":\"https://json-schema.org/draft/2020-12/schema\",\"type\":\"object\"}",
    ),
  )
  assert_false(@codec.is_openapi_document("#User: {\n\tname: string\n}\n"))
  assert_false(@codec.is_openapi_document("[1, 2, 3]"))
  assert_false(@codec.is_openapi_document(""))
  assert_false(@codec.is_openapi_document("{bad json"))
  // Resource limit respected
  let tight : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 10,
  }
  assert_false(
    @codec.is_openapi_document("{\"openapi\":\"3.0.3\"}", limits=tight),
  )
}

///|
test "import_openapi_schemas OpenAPI 3.0 JSON: nullable, boolean bounds, annotations, refs, allOf, oneOf, enum" {
  let doc =
    #|{
    #|  "openapi": "3.0.3",
    #|  "info": { "title": "Petstore", "version": "1.0.0" },
    #|  "servers": [{ "url": "https://api.example.com" }],
    #|  "paths": { "/pets": { "get": { "responses": { "200": { "description": "ok" } } } } },
    #|  "tags": [{ "name": "pets" }],
    #|  "security": [],
    #|  "components": {
    #|    "schemas": {
    #|      "Tag": {
    #|        "title": "Tag",
    #|        "description": "A classification tag",
    #|        "type": "object",
    #|        "required": ["id", "label"],
    #|        "properties": {
    #|          "id": {
    #|            "type": "integer",
    #|            "minimum": 0,
    #|            "exclusiveMinimum": true,
    #|            "maximum": 1000,
    #|            "exclusiveMaximum": false,
    #|            "example": 42
    #|          },
    #|          "label": {
    #|            "type": "string",
    #|            "minLength": 1,
    #|            "maxLength": 32,
    #|            "pattern": "^[a-z-]+$",
    #|            "nullable": false,
    #|            "x-internal": true
    #|          }
    #|        },
    #|        "additionalProperties": false,
    #|        "xml": { "name": "tag" },
    #|        "externalDocs": { "url": "https://example.com/docs" }
    #|      },
    #|      "Pet": {
    #|        "type": "object",
    #|        "required": ["name", "status"],
    #|        "discriminator": { "propertyName": "kind" },
    #|        "properties": {
    #|          "name": { "type": "string", "readOnly": false },
    #|          "status": {
    #|            "type": "string",
    #|            "enum": ["available", "pending", "sold", null],
    #|            "nullable": true
    #|          },
    #|          "tag": {
    #|            "anyOf": [
    #|              { "$ref": "#/components/schemas/Tag" },
    #|              { "type": "string", "nullable": true, "enum": [null] }
    #|            ],
    #|            "description": "Optional tag"
    #|          },
    #|          "score": {
    #|            "type": "number",
    #|            "minimum": 0,
    #|            "maximum": 10,
    #|            "exclusiveMaximum": true
    #|          },
    #|          "example": { "type": "string" },
    #|          "x-id": { "type": "string" }
    #|        },
    #|        "default": { "nullable": true, "x-keep": 1 }
    #|      },
    #|      "PetOrTag": {
    #|        "oneOf": [
    #|          { "$ref": "#/components/schemas/Pet" },
    #|          { "$ref": "#/components/schemas/Tag" }
    #|        ]
    #|      },
    #|      "ExtendedTag": {
    #|        "allOf": [
    #|          {
    #|            "type": "object",
    #|            "required": ["id", "label"],
    #|            "properties": {
    #|              "id": { "type": "integer", "minimum": 1 },
    #|              "label": { "type": "string" }
    #|            }
    #|          },
    #|          {
    #|            "type": "object",
    #|            "required": ["color"],
    #|            "properties": {
    #|              "color": { "type": "string" }
    #|            }
    #|          }
    #|        ]
    #|      }
    #|    }
    #|  }
    #|}
  let all_cue = oa_import_all_ok(doc)
  // Sorted order: ExtendedTag, Pet, PetOrTag, Tag
  let idx_ext = all_cue.find("#ExtendedTag:").unwrap()
  let idx_pet = all_cue.find("#Pet:").unwrap()
  let idx_pot = all_cue.find("#PetOrTag:").unwrap()
  let idx_tag = all_cue.find("#Tag:").unwrap()
  assert_true(idx_ext < idx_pet)
  assert_true(idx_pet < idx_pot)
  assert_true(idx_pot < idx_tag)
  // Property names "example" and "x-id" must be preserved inside Pet.properties
  assert_true(all_cue.contains("example?:"))
  assert_true(all_cue.contains("\"x-id\"?:"))
  // Doc comment preserved
  assert_true(all_cue.contains("// Optional tag"))

  // Validate Tag bounds: exclusiveMinimum: true + minimum: 0 -> >0; exclusiveMaximum: false + maximum: 1000 -> <=1000
  oa_vet_accepts(all_cue, "{\"id\":1,\"label\":\"fast\"}", def_name="#Tag")
  oa_vet_accepts(all_cue, "{\"id\":1000,\"label\":\"fast\"}", def_name="#Tag")
  oa_vet_rejects(all_cue, "{\"id\":0,\"label\":\"fast\"}", def_name="#Tag")
  oa_vet_rejects(all_cue, "{\"id\":1001,\"label\":\"fast\"}", def_name="#Tag")
  // nullable: false rejects null
  oa_vet_rejects(all_cue, "{\"id\":1,\"label\":null}", def_name="#Tag")

  // Validate Pet nullable enum, nullable $ref, exclusiveMaximum: true + maximum: 10, preserved example/x-id fields
  oa_vet_accepts(
    all_cue,
    "{\"name\":\"Fido\",\"status\":null,\"tag\":null,\"score\":9.5,\"example\":\"ex\",\"x-id\":\"x1\"}",
    def_name="#Pet",
  )
  oa_vet_accepts(
    all_cue,
    "{\"name\":\"Fido\",\"status\":\"available\",\"tag\":{\"id\":1,\"label\":\"dog\"}}",
    def_name="#Pet",
  )
  oa_vet_rejects(
    all_cue,
    "{\"name\":\"Fido\",\"status\":\"unknown\"}",
    def_name="#Pet",
  )
  oa_vet_rejects(
    all_cue,
    "{\"name\":\"Fido\",\"status\":\"sold\",\"score\":10}",
    def_name="#Pet",
  )
  oa_vet_rejects(
    all_cue,
    "{\"name\":\"Fido\",\"status\":\"sold\",\"tag\":{\"id\":0,\"label\":\"bad\"}}",
    def_name="#Pet",
  )

  // Validate ExtendedTag (allOf) and PetOrTag (oneOf)
  oa_vet_accepts(
    all_cue,
    "{\"id\":2,\"label\":\"vip\",\"color\":\"gold\"}",
    def_name="#ExtendedTag",
  )
  oa_vet_rejects(
    all_cue,
    "{\"id\":2,\"label\":\"vip\"}",
    def_name="#ExtendedTag",
  )
  oa_vet_accepts(all_cue, "{\"id\":2,\"label\":\"vip\"}", def_name="#PetOrTag")
  oa_vet_rejects(all_cue, "{}", def_name="#PetOrTag")
}

///|
test "import_openapi_schemas OpenAPI 3.0 YAML & single schema_name selection" {
  let yaml_doc =
    #|openapi: 3.0.1
    #|info:
    #|  title: Users API
    #|  version: "1.0"
    #|paths: {}
    #|components:
    #|  schemas:
    #|    Address:
    #|      type: object
    #|      required:
    #|        - city
    #|      properties:
    #|        city:
    #|          type: string
    #|          example: Seattle
    #|    User:
    #|      type: object
    #|      required:
    #|        - username
    #|      properties:
    #|        username:
    #|          type: string
    #|        home:
    #|          anyOf:
    #|            - $ref: "#/components/schemas/Address"
    #|            - type: string
    #|              nullable: true
    #|              enum:
    #|                - null
    #|        nickname:
    #|          type: string
    #|          nullable: true
    #|    Unused:
    #|      type: integer
    #|      minimum: 1
    #|      exclusiveMinimum: true
    #|
  // Single schema extraction includes transitive helper Address, excludes Unused
  let user_cue = oa_import_one_ok(yaml_doc, "User")
  assert_true(user_cue.contains("#User:"))
  assert_true(user_cue.contains("#Address:"))
  assert_false(user_cue.contains("#Unused"))
  oa_vet_accepts(
    user_cue,
    "{\"username\":\"alice\",\"home\":null,\"nickname\":null}",
    def_name="#User",
  )
  oa_vet_accepts(
    user_cue,
    "{\"username\":\"alice\",\"home\":{\"city\":\"NYC\"},\"nickname\":\"ali\"}",
    def_name="#User",
  )
  oa_vet_rejects(
    user_cue,
    "{\"username\":\"alice\",\"home\":{}}",
    def_name="#User",
  )

  // All schemas mode includes Unused as well
  let all_cue = oa_import_all_ok(yaml_doc)
  assert_true(all_cue.contains("#Unused:"))
  oa_vet_accepts(all_cue, "2", def_name="#Unused")
  oa_vet_rejects(all_cue, "1", def_name="#Unused")
}

///|
test "import_openapi_schemas OpenAPI 3.1 JSON & YAML: type array with null, numeric bounds, $defs, prefixItems" {
  let doc_31_json =
    #|{
    #|  "openapi": "3.1.0",
    #|  "info": { "title": "Modern API", "version": "2.0.0" },
    #|  "jsonSchemaDialect": "https://spec.openapis.org/oas/3.1/dialect/base",
    #|  "components": {
    #|    "schemas": {
    #|      "Record": {
    #|        "$schema": "https://spec.openapis.org/oas/3.1/dialect/base",
    #|        "$defs": {
    #|          "Pair": {
    #|            "type": "array",
    #|            "prefixItems": [
    #|              { "type": "string" },
    #|              { "type": "integer", "exclusiveMinimum": 0 }
    #|            ],
    #|            "items": false
    #|          }
    #|        },
    #|        "type": "object",
    #|        "required": ["nick", "pair"],
    #|        "properties": {
    #|          "nick": { "type": ["string", "null"] },
    #|          "pair": { "$ref": "#/components/schemas/Record/$defs/Pair" },
    #|          "ratio": { "type": "number", "exclusiveMinimum": 0.0, "exclusiveMaximum": 1.0 }
    #|        },
    #|        "x-oas31": { "flag": true },
    #|        "examples": [{ "nick": null, "pair": ["a", 1] }]
    #|      }
    #|    }
    #|  }
    #|}
  let cue_json = oa_import_all_ok(doc_31_json)
  oa_vet_accepts(
    cue_json,
    "{\"nick\":null,\"pair\":[\"ok\",1],\"ratio\":0.5}",
    def_name="#Record",
  )
  oa_vet_accepts(
    cue_json,
    "{\"nick\":\"ada\",\"pair\":[\"ok\",2]}",
    def_name="#Record",
  )
  oa_vet_rejects(
    cue_json,
    "{\"nick\":123,\"pair\":[\"ok\",1]}",
    def_name="#Record",
  )
  oa_vet_rejects(
    cue_json,
    "{\"nick\":\"ada\",\"pair\":[\"ok\",0]}",
    def_name="#Record",
  )
  oa_vet_rejects(
    cue_json,
    "{\"nick\":\"ada\",\"pair\":[\"ok\",1,true]}",
    def_name="#Record",
  )
  oa_vet_rejects(
    cue_json,
    "{\"nick\":\"ada\",\"pair\":[\"ok\",1],\"ratio\":1.0}",
    def_name="#Record",
  )

  let doc_31_yaml =
    #|openapi: 3.1.0
    #|info:
    #|  title: Modern YAML
    #|  version: 1.0.0
    #|components:
    #|  schemas:
    #|    Metric:
    #|      type: object
    #|      required:
    #|        - note
    #|        - value
    #|      properties:
    #|        note:
    #|          type:
    #|            - string
    #|            - "null"
    #|        value:
    #|          type: number
    #|          exclusiveMinimum: 0.5
    #|          exclusiveMaximum: 9.5
    #|
  let cue_yaml = oa_import_all_ok(doc_31_yaml)
  oa_vet_accepts(cue_yaml, "{\"note\":null,\"value\":1.5}", def_name="#Metric")
  oa_vet_rejects(
    cue_yaml,
    "{\"note\":\"ok\",\"value\":0.5}",
    def_name="#Metric",
  )
  oa_vet_rejects(
    cue_yaml,
    "{\"note\":\"ok\",\"value\":9.5}",
    def_name="#Metric",
  )
}

///|
test "import_openapi_schema_map compiles every schema to standalone #Schema without name collisions" {
  let doc =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "Zeta": {
    #|        "type": "object",
    #|        "required": ["s"],
    #|        "properties": {
    #|          "s": { "$ref": "#/components/schemas/Schema" }
    #|        }
    #|      },
    #|      "Schema": {
    #|        "type": "object",
    #|        "required": ["id"],
    #|        "properties": {
    #|          "id": { "type": "integer", "minimum": 1 }
    #|        }
    #|      },
    #|      "Alpha": {
    #|        "type": "string",
    #|        "nullable": true
    #|      }
    #|    }
    #|  }
    #|}
  let pairs = match @codec.import_openapi_schema_map(doc) {
    Ok(p) => p
    Err(errs) =>
      fail("import_openapi_schema_map failed: \{oa_format_errs(errs)}")
  }
  assert_eq(pairs.length(), 3)
  assert_eq(pairs[0].0, "Alpha")
  assert_eq(pairs[1].0, "Schema")
  assert_eq(pairs[2].0, "Zeta")
  // Evaluate EVERY returned (name, cue_src) with @eval.eval_source_with_config
  // (and @eval.eval_source directly for Alpha which needs no stdlib imports)
  for pair in pairs {
    oa_eval_ok(pair.1)
    assert_true(pair.1.contains("#Schema:"))
  }
  assert_false(@eval.eval_source(pairs[0].1).is_bottom())
  oa_vet_accepts(pairs[0].1, "null")
  oa_vet_accepts(pairs[0].1, "\"hello\"")
  oa_vet_accepts(pairs[1].1, "{\"id\":10}")
  oa_vet_rejects(pairs[1].1, "{\"id\":0}")
  oa_vet_accepts(pairs[2].1, "{\"s\":{\"id\":5}}")
  oa_vet_rejects(pairs[2].1, "{\"s\":{\"id\":0}}")
  // Verify helper #Schema_2 did not collide with root #Schema in Zeta
  assert_true(pairs[2].1.contains("#Schema_2:"))
}

///|
test "guarded recursive #/components/schemas/Node works in all modes" {
  let doc =
    #|openapi: 3.0.3
    #|components:
    #|  schemas:
    #|    Node:
    #|      type: object
    #|      required:
    #|        - value
    #|      properties:
    #|        value:
    #|          type: integer
    #|        next:
    #|          $ref: "#/components/schemas/Node"
    #|
  let all_cue = oa_import_all_ok(doc)
  let one_cue = oa_import_one_ok(doc, "Node")
  let map_pairs = match @codec.import_openapi_schema_map(doc) {
    Ok(p) => p
    Err(errs) => fail("schema_map failed: \{oa_format_errs(errs)}")
  }
  assert_eq(map_pairs.length(), 1)
  oa_eval_ok(map_pairs[0].1)

  let valid_list = "{\"value\":1,\"next\":{\"value\":2,\"next\":{\"value\":3}}}"
  let invalid_list = "{\"value\":1,\"next\":{\"value\":\"bad\"}}"
  oa_vet_wrapped_accepts(all_cue, "#Node", valid_list)
  oa_vet_wrapped_rejects(all_cue, "#Node", invalid_list)
  oa_vet_wrapped_accepts(one_cue, "#Node", valid_list)
  oa_vet_wrapped_rejects(one_cue, "#Node", invalid_list)
  oa_vet_wrapped_accepts(map_pairs[0].1, "#Schema", valid_list)
  oa_vet_wrapped_rejects(map_pairs[0].1, "#Schema", invalid_list)
}

///|
test "empty components.schemas handled cleanly" {
  let doc = "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{}}}"
  assert_eq(@codec.import_openapi_schemas(doc), Ok(""))
  assert_eq(@codec.import_openapi_schema_map(doc), Ok([]))
  match @codec.import_openapi_schemas(doc, schema_name="Missing") {
    Ok(_) => fail("expected InvalidArg for missing schema_name")
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
  }
}

///|
test "fail-closed adversarial OpenAPI cases" {
  let cases : Array[(String, @eval.CueErrorKind)] = [
    // Swagger 2.0
    (
      "{\"swagger\":\"2.0\",\"definitions\":{\"A\":{\"type\":\"string\"}}}",
      InvalidArg,
    ),
    // Missing openapi field
    ("{\"components\":{\"schemas\":{\"A\":{\"type\":\"string\"}}}}", InvalidArg),
    // Unsupported OpenAPI 3.2
    (
      "{\"openapi\":\"3.2.0\",\"components\":{\"schemas\":{\"A\":{\"type\":\"string\"}}}}",
      InvalidArg,
    ),
    // Missing components
    ("{\"openapi\":\"3.0.3\",\"paths\":{}}", InvalidArg),
    // Non-object components
    ("{\"openapi\":\"3.0.3\",\"components\":[]}", InvalidArg),
    // Missing components.schemas
    ("{\"openapi\":\"3.0.3\",\"components\":{}}", InvalidArg),
    // Non-object components.schemas
    ("{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":[]}}", InvalidArg),
    // Unguarded direct $ref cycle
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"Loop\":{\"$ref\":\"#/components/schemas/Loop\"}}}}",
      CycleError,
    ),
    // Unguarded mutual $ref cycle via allOf
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"allOf\":[{\"$ref\":\"#/components/schemas/B\"}]},\"B\":{\"$ref\":\"#/components/schemas/A\"}}}}",
      CycleError,
    ),
    // Dangling $ref
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"$ref\":\"#/components/schemas/Missing\"}}}}",
      InvalidArg,
    ),
    // Root pointer $ref ("#") is not a schema
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"$ref\":\"#\"}}}}",
      InvalidArg,
    ),
    // External URL $ref
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"$ref\":\"https://example.com/schemas.json#/A\"}}}}",
      InvalidArg,
    ),
    // Non-boolean nullable in 3.0
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"type\":\"string\",\"nullable\":\"yes\"}}}}",
      InvalidArg,
    ),
    // nullable in 3.1 (not valid JSON Schema 2020-12 keyword)
    (
      "{\"openapi\":\"3.1.0\",\"components\":{\"schemas\":{\"A\":{\"type\":\"string\",\"nullable\":true}}}}",
      InvalidArg,
    ),
    // exclusiveMinimum: true without minimum in 3.0
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"type\":\"number\",\"exclusiveMinimum\":true}}}}",
      InvalidArg,
    ),
    // exclusiveMaximum: true without maximum in 3.0
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"type\":\"number\",\"exclusiveMaximum\":true}}}}",
      InvalidArg,
    ),
    // Boolean exclusiveMinimum in 3.1
    (
      "{\"openapi\":\"3.1.0\",\"components\":{\"schemas\":{\"A\":{\"type\":\"number\",\"minimum\":0,\"exclusiveMinimum\":true}}}}",
      InvalidArg,
    ),
    // Duplicate JSON keys
    (
      "{\"openapi\":\"3.0.3\",\"components\":{\"schemas\":{\"A\":{\"type\":\"string\",\"type\":\"integer\"}}}}",
      SyntaxError,
    ),
    // Duplicate YAML keys
    (
      "openapi: 3.0.3\ncomponents:\n  schemas:\n    A:\n      type: string\n      type: integer\n",
      SyntaxError,
    ),
    // Collection YAML map key
    (
      "openapi: 3.0.3\ncomponents:\n  schemas:\n    [1, 2]:\n      type: string\n",
      SyntaxError,
    ),
    // Non-finite YAML float
    (
      "openapi: 3.1.0\ncomponents:\n  schemas:\n    A:\n      type: number\n      exclusiveMinimum: .nan\n",
      InvalidOp,
    ),
  ]
  for tc in cases {
    let (doc, expected_kind) = tc
    match @codec.import_openapi_schemas(doc) {
      Ok(cue) => fail("expected failure for:\n\{doc}\ngot:\n\{cue}")
      Err(errs) => assert_eq(errs[0].kind, expected_kind)
    }
    match @codec.import_openapi_schema_map(doc) {
      Ok(_) => fail("expected schema_map failure for:\n\{doc}")
      Err(errs) => assert_eq(errs[0].kind, expected_kind)
    }
  }
}

///|
test "resource limits enforced on OpenAPI import" {
  let doc =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "A": {
    #|        "type": "object",
    #|        "properties": {
    #|          "x": { "type": "object", "properties": { "y": { "type": "string" } } }
    #|        }
    #|      }
    #|    }
    #|  }
    #|}
  let lim_bytes : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 20,
  }
  match @codec.import_openapi_schemas(doc, limits=lim_bytes) {
    Ok(_) => fail("expected ResourceLimit for max_source_bytes")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  let lim_depth : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 3,
  }
  match @codec.import_openapi_schemas(doc, limits=lim_depth) {
    Ok(_) => fail("expected ResourceLimit for max_depth")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
  let lim_out : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 10,
  }
  match @codec.import_openapi_schemas(doc, limits=lim_out) {
    Ok(_) => fail("expected ResourceLimit for max_output_bytes")
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
  }
}

///|
test "OpenAPI 3.0 nullable with enum, anyOf, $ref, and metadata validation" {
  let doc =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "RefTarget": {
    #|        "type": "string"
    #|      },
    #|      "EnumWithoutNull": {
    #|        "type": "string",
    #|        "nullable": true,
    #|        "enum": ["ok"]
    #|      },
    #|      "EnumWithNull": {
    #|        "type": "string",
    #|        "nullable": true,
    #|        "enum": ["ok", null]
    #|      },
    #|      "EnumWithNullNotNullable": {
    #|        "type": "string",
    #|        "nullable": false,
    #|        "enum": ["ok", null]
    #|      },
    #|      "AnyOfNoTypeNullable": {
    #|        "anyOf": [
    #|          { "type": "string", "minLength": 2 },
    #|          { "type": "integer", "minimum": 1 }
    #|        ],
    #|        "nullable": true
    #|      },
    #|      "WithNullBranchNullable": {
    #|        "anyOf": [
    #|          { "type": "string" },
    #|          { "type": "string", "nullable": true, "enum": [null] }
    #|        ],
    #|        "nullable": true
    #|      },
    #|      "RefWithNullableSibling": {
    #|        "$ref": "#/components/schemas/RefTarget",
    #|        "nullable": true
    #|      }
    #|    }
    #|  }
    #|}
  let cue = oa_import_all_ok(doc)
  oa_vet_accepts(cue, "\"ok\"", def_name="#EnumWithoutNull")
  oa_vet_rejects(cue, "null", def_name="#EnumWithoutNull")

  oa_vet_accepts(cue, "\"ok\"", def_name="#EnumWithNull")
  oa_vet_accepts(cue, "null", def_name="#EnumWithNull")
  oa_vet_rejects(cue, "\"other\"", def_name="#EnumWithNull")

  oa_vet_accepts(cue, "\"ok\"", def_name="#EnumWithNullNotNullable")
  oa_vet_rejects(cue, "null", def_name="#EnumWithNullNotNullable")

  oa_vet_rejects(cue, "null", def_name="#AnyOfNoTypeNullable")
  oa_vet_accepts(cue, "\"ok\"", def_name="#AnyOfNoTypeNullable")
  oa_vet_accepts(cue, "5", def_name="#AnyOfNoTypeNullable")
  oa_vet_rejects(cue, "\"x\"", def_name="#AnyOfNoTypeNullable")
  oa_vet_rejects(cue, "0", def_name="#AnyOfNoTypeNullable")

  oa_vet_accepts(cue, "null", def_name="#WithNullBranchNullable")
  oa_vet_accepts(cue, "\"hi\"", def_name="#WithNullBranchNullable")
  oa_vet_rejects(cue, "42", def_name="#WithNullBranchNullable")

  oa_vet_accepts(cue, "\"hi\"", def_name="#RefWithNullableSibling")
  oa_vet_rejects(cue, "null", def_name="#RefWithNullableSibling")

  // Invalid metadata type alongside nullable: true must still fail closed
  let bad_meta_doc =
    #|{
    #|  "openapi": "3.0.3",
    #|  "components": {
    #|    "schemas": {
    #|      "Bad": {
    #|        "type": "string",
    #|        "nullable": true,
    #|        "title": 123
    #|      }
    #|    }
    #|  }
    #|}
  match @codec.import_openapi_schemas(bad_meta_doc) {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(s) =>
      fail(
        "expected InvalidArg for non-string title alongside nullable, got:\n\{s}",
      )
  }
}

///|
test "OpenAPI & JSON Schema YAML scalar mapping keys (P6)" {
  // 1. Numeric schema name (`123`) & `$ref: "#/components/schemas/123"` + collision with `Def_123`
  let oa_num =
    #|openapi: 3.0.3
    #|paths:
    #|  /items:
    #|    get:
    #|      responses:
    #|        200:
    #|          description: ok
    #|components:
    #|  schemas:
    #|    123:
    #|      type: object
    #|      properties:
    #|        code:
    #|          type: integer
    #|      required: [code]
    #|    Def_123:
    #|      type: string
    #|    Wrapper:
    #|      type: object
    #|      properties:
    #|        status:
    #|          $ref: "#/components/schemas/123"
    #|        tag:
    #|          $ref: "#/components/schemas/Def_123"
    #|      required: [status, tag]
  let cue_all = oa_import_all_ok(oa_num)
  oa_vet_accepts(
    cue_all,
    "{\"status\":{\"code\":200},\"tag\":\"ok\"}",
    def_name="#Wrapper",
  )
  oa_vet_rejects(
    cue_all,
    "{\"status\":{\"code\":\"bad\"},\"tag\":\"ok\"}",
    def_name="#Wrapper",
  )
  oa_vet_rejects(
    cue_all,
    "{\"status\":{\"code\":200},\"tag\":123}",
    def_name="#Wrapper",
  )

  // Selecting numeric schema_name="123" directly
  let cue_123 = match @codec.import_openapi_schemas(oa_num, schema_name="123") {
    Ok(s) => s
    Err(errs) => fail("expected schema_name=\"123\" ok, got \{errs[0].message}")
  }
  oa_vet_accepts(cue_123, "{\"code\":200}", def_name="#Def_123")
  oa_vet_rejects(cue_123, "{\"code\":\"no\"}", def_name="#Def_123")

  // Duplicate normalized key (`123` and `"123"`) fails closed
  let oa_dup =
    #|openapi: 3.0.3
    #|components:
    #|  schemas:
    #|    123:
    #|      type: string
    #|    "123":
    #|      type: integer
  match @codec.import_openapi_schemas(oa_dup) {
    Err(errs) => {
      assert_eq(errs[0].kind, SyntaxError)
      assert_true(errs[0].message.contains("duplicate YAML key"))
    }
    Ok(s) => fail("expected duplicate key error, got:\n\{s}")
  }

  // JSON Schema direct validation on YAML with scalar keys: keys are strings, values stay typed
  let js_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "type": "object",
    #|  "required": ["123", "true"],
    #|  "propertyNames": { "pattern": "^(123|true)$" },
    #|  "properties": {
    #|    "123": { "type": "integer", "minimum": 100 },
    #|    "true": { "type": "string" }
    #|  }
    #|}
  let cfg = @eval.EvalConfig::default()
  assert_true(
    @codec.vet_json_schema_with_config(
      js_schema,
      "123: 456\ntrue: ok\n",
      cfg,
      is_yaml_data=true,
    )
    is Ok(_),
  )
  assert_true(
    @codec.vet_json_schema_with_config(
      js_schema,
      "123: \"not-an-int\"\ntrue: ok\n",
      cfg,
      is_yaml_data=true,
    )
    is Err(_),
  )
}
