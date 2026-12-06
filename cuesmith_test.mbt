///|
test "root facade tokenizes CUE definition snippet" {
  let src =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|}
  match @cuesmith.tokenize(src) {
    Ok(tokens) => {
      assert_eq(tokens[0].lexeme, "#Server")
      assert_eq(tokens[0].span.start.line, 1)
      assert_eq(tokens[0].span.start.column, 1)
      assert_eq(tokens[1].lexeme, ":")
      assert_eq(tokens[2].lexeme, "{")
      assert_eq(tokens[tokens.length() - 2].lexeme, "}")
      assert_eq(tokens[tokens.length() - 1].lexeme, "")
    }
    Err(_) => fail("unexpected lex error")
  }
}

///|
test "root facade surfaces lexer errors with span" {
  match @cuesmith.tokenize("port: \"8080") {
    Ok(_) => fail("expected unterminated string error")
    Err(err) => {
      assert_eq(err.span.start.line, 1)
      assert_eq(err.span.start.column, 7)
    }
  }
}

///|
test "root facade parses files and formats idempotently" {
  let src =
    #|package app
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|  tls?: bool
    #|}
  match @cuesmith.parse(src) {
    Ok(file) => {
      assert_eq(file.package_clause.map(fn(p) { p.name }), Some("app"))
      assert_eq(file.decls.length(), 1)
    }
    Err(err) => fail("unexpected parse error: \{err.message()}")
  }
  match @cuesmith.format(src) {
    Ok(formatted) => {
      let expected = "package app\n\n#Server: {\n\thost: string | *\"127.0.0.1\"\n\tport: int & >=1 & <=65535\n\ttls?: bool\n}\n"
      assert_eq(formatted, expected)
      assert_eq(@cuesmith.format(formatted), Ok(expected))
    }
    Err(err) => fail("unexpected format error: \{err.message()}")
  }
}

///|
test "root facade parse_expr parses standalone expressions and reports diagnostics" {
  match @cuesmith.parse_expr("int & >=1 & <=65535") {
    Ok(expr) => assert_eq(@syntax.format_expr(expr), "int & >=1 & <=65535")
    Err(err) => fail("unexpected parse_expr error: \{err.message()}")
  }
  match @cuesmith.parse_expr("1 + 2 extra") {
    Ok(_) => fail("expected trailing token error")
    Err(err) => {
      assert_eq(err.span().start.line, 1)
      assert_eq(err.span().start.column, 7)
      assert_true(err.message().has_prefix("1:7: "))
    }
  }
  match @cuesmith.parse("a: 1 b: 2") {
    Ok(_) => fail("expected syntax error")
    Err(err) => {
      assert_eq(err.span().start.line, 1)
      assert_eq(err.span().start.column, 6)
    }
  }
}

///|
fn format_cue_errors(errs : Array[@eval.CueError]) -> String {
  let buf = StringBuilder()
  for i, err in errs {
    if i > 0 {
      buf.write_string("; ")
    }
    buf.write_string(err.format())
  }
  buf.to_string()
}

///|
test "root facade vet_json validates Server example" {
  let schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|  tls?: bool
    #|}
    #|server: #Server
  let data =
    #|{"server": {"port": 8080}}
  match @cuesmith.vet_json(schema, data) {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"server\":{\"host\":\"127.0.0.1\",\"port\":8080}}"),
      )
    Err(errs) => fail("unexpected vet_json errors: \{format_cue_errors(errs)}")
  }
  let bad_data =
    #|{"server": {"port": 70000}}
  match @cuesmith.vet_json(schema, bad_data) {
    Ok(_) => fail("expected BoundsConflict error")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, BoundsConflict)
      assert_eq(errs[0].format_path(), "server.port")
    }
  }
}

///|
test "root facade export_json unifies base and prod overlay" {
  let base_cue =
    #|#Service: {
    #|  name: string
    #|  replicas: int & >=1 | *1
    #|  env: "dev" | "staging" | "prod" | *"dev"
    #|}
    #|service: #Service & {name: "api"}
  let prod_overlay_cue =
    #|service: {
    #|  replicas: 4
    #|  env: "prod"
    #|}
  assert_eq(
    @cuesmith.export_json([base_cue, prod_overlay_cue]),
    Ok("{\"service\":{\"env\":\"prod\",\"name\":\"api\",\"replicas\":4}}"),
  )
  assert_eq(
    @cuesmith.export_json([base_cue, prod_overlay_cue], indent=2),
    Ok(
      "{\n  \"service\": {\n    \"env\": \"prod\",\n    \"name\": \"api\",\n    \"replicas\": 4\n  }\n}",
    ),
  )
}

///|
test "root facade eval, eval_all, vet with def_name, and format_value" {
  match @cuesmith.eval("a: int & >=1 & <=10\nb: a & 5") {
    Ok(val) => {
      let formatted = @cuesmith.format_value(val)
      assert_true(formatted.contains("a: int & >=1 & <=10"))
      assert_true(formatted.contains("b: 5"))
    }
    Err(errs) => fail("unexpected eval error: \{format_cue_errors(errs)}")
  }
  match @cuesmith.eval("a: 1 & 2") {
    Ok(_) => fail("expected conflict error from eval")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].format_path(), "a")
      assert_eq(errs[0].kind, ValueConflict)
    }
  }
  match @cuesmith.eval_all(["a: int & >0", "a: 42"]) {
    Ok(val) => assert_eq(@cuesmith.format_value(val), "{\n  a: 42\n}")
    Err(errs) => fail("unexpected eval_all error: \{format_cue_errors(errs)}")
  }
  let schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|}
  match @cuesmith.vet(schema, "port: 8443", def_name="#Server") {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"host\":\"127.0.0.1\",\"port\":8443}"),
      )
    Err(errs) => fail("unexpected vet error: \{format_cue_errors(errs)}")
  }
}

///|
test "root facade eval enforces determined stdlib constraints while keeping open schemas" {
  let bad =
    #|import "strings"
    #|a: strings.MinRunes(3) & "ab"
  match @cuesmith.eval(bad) {
    Ok(_) => fail("expected determined constraint failure on field a")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].format_path(), "a")
    }
  }

  let open_schema =
    #|import (
    #|  "list"
    #|  "struct"
    #|)
    #|x: list.MinItems(2)
    #|s: struct.MinFields(2) & {a: 1}
  match @cuesmith.eval(open_schema) {
    Ok(val) => {
      let formatted = @cuesmith.format_value(val)
      assert_true(formatted.contains("x:"))
      assert_true(formatted.contains("s:"))
    }
    Err(errs) =>
      fail("unexpected error on open schema: \{format_cue_errors(errs)}")
  }

  let part1 =
    #|import "strings"
    #|name: strings.MinRunes(3)
  let part2 =
    #|name: "ab"
  match @cuesmith.eval_all([part1, part2]) {
    Ok(_) => fail("expected eval_all failure on determined constraint")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].format_path(), "name")
    }
  }
}

///|
test "root facade vet, vet_json, vet_yaml, export_json, export_yaml with stdlib imports" {
  let schema =
    #|import (
    #|  "net"
    #|  "strings"
    #|  "time"
    #|)
    #|#Endpoint: {
    #|  host: net.IPv4 | *"127.0.0.1"
    #|  name: strings.MinRunes(3)
    #|  timeout: time.Duration | *"30s"
    #|}
    #|endpoint: #Endpoint

  match @cuesmith.vet(schema, "endpoint: {name: \"api\", host: \"10.0.0.1\"}") {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok(
          "{\"endpoint\":{\"host\":\"10.0.0.1\",\"name\":\"api\",\"timeout\":\"30s\"}}",
        ),
      )
    Err(errs) => fail("unexpected vet error: \{format_cue_errors(errs)}")
  }

  match
    @cuesmith.vet_json(
      schema,
      "{\"name\":\"gateway\",\"host\":\"192.168.1.5\"}",
      def_name="#Endpoint",
    ) {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok(
          "{\"host\":\"192.168.1.5\",\"name\":\"gateway\",\"timeout\":\"30s\"}",
        ),
      )
    Err(errs) => fail("unexpected vet_json error: \{format_cue_errors(errs)}")
  }

  match
    @cuesmith.vet_yaml(
      schema, "endpoint:\n  host: 10.1.2.3\n  name: worker\n  timeout: 5m\n",
    ) {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok(
          "{\"endpoint\":{\"host\":\"10.1.2.3\",\"name\":\"worker\",\"timeout\":\"5m\"}}",
        ),
      )
    Err(errs) => fail("unexpected vet_yaml error: \{format_cue_errors(errs)}")
  }

  match
    @cuesmith.vet_yaml(schema, "endpoint:\n  host: not-an-ip\n  name: worker\n") {
    Ok(_) => fail("expected vet_yaml failure for invalid IPv4")
    Err(errs) => {
      assert_true(errs.length() >= 1)
      assert_eq(errs[0].format_path(), "endpoint.host")
    }
  }

  let export_src =
    #|import (
    #|  "strings"
    #|  "list"
    #|  "math"
    #|)
    #|app: strings.ToUpper("demo")
    #|ports: list.Sort([443, 80], list.Ascending)
    #|limit: math.Ceil(math.Pi)
  assert_eq(
    @cuesmith.export_json([export_src]),
    Ok("{\"app\":\"DEMO\",\"limit\":4,\"ports\":[80,443]}"),
  )
  match @cuesmith.export_yaml([export_src]) {
    Ok(yaml_out) => {
      assert_true(yaml_out.contains("app: DEMO"))
      assert_true(yaml_out.contains("limit: 4"))
      assert_true(yaml_out.contains("ports:\n  - 80\n  - 443"))
    }
    Err(errs) =>
      fail("unexpected export_yaml error: \{format_cue_errors(errs)}")
  }
}

///|
test "root facade import_json_schema + vet_json + export_json_schema round-trip with real stdlib" {
  let schema_json =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "title": "Service Config",
    #|  "type": "object",
    #|  "properties": {
    #|    "name": { "type": "string", "minLength": 2, "maxLength": 20, "pattern": "^[a-z][a-z0-9-]*$" },
    #|    "port": { "type": "integer", "minimum": 1, "maximum": 65535 },
    #|    "step": { "type": "number", "multipleOf": 0.1 },
    #|    "tags": { "type": "array", "items": { "type": "string" }, "minItems": 1, "uniqueItems": true },
    #|    "mode": { "enum": ["dev", "prod"] }
    #|  },
    #|  "required": ["name", "port"],
    #|  "additionalProperties": false
    #|}
  let cue = match
    @cuesmith.import_json_schema(schema_json, def_name="#Service") {
    Ok(s) => s
    Err(errs) =>
      fail("unexpected import_json_schema error: \{format_cue_errors(errs)}")
  }
  // Valid instance (including JSON float 8080.0 for JSON Schema integer and 0.3 for multipleOf 0.1!)
  match
    @cuesmith.vet_json(
      cue,
      "{\"name\":\"api-1\",\"port\":8080.0,\"step\":0.3,\"tags\":[\"web\",\"v1\"],\"mode\":\"prod\"}",
      def_name="#Service",
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail("expected valid JSON instance to pass: \{format_cue_errors(errs)}")
  }
  // Invalid instances: fractional integer, bad multipleOf, duplicate tags, extra key, missing required
  assert_true(
    @cuesmith.vet_json(
      cue,
      "{\"name\":\"api-1\",\"port\":80.5}",
      def_name="#Service",
    )
    is Err(_),
  )
  assert_true(
    @cuesmith.vet_json(
      cue,
      "{\"name\":\"api-1\",\"port\":80,\"step\":0.25}",
      def_name="#Service",
    )
    is Err(_),
  )
  assert_true(
    @cuesmith.vet_json(
      cue,
      "{\"name\":\"api-1\",\"port\":80,\"tags\":[\"a\",\"a\"]}",
      def_name="#Service",
    )
    is Err(_),
  )
  assert_true(
    @cuesmith.vet_json(
      cue,
      "{\"name\":\"api-1\",\"port\":80,\"extra\":1}",
      def_name="#Service",
    )
    is Err(_),
  )
  assert_true(
    @cuesmith.vet_json(cue, "{\"name\":\"api-1\"}", def_name="#Service")
    is Err(_),
  )
  // Export imported CUE back to JSON Schema Draft 2020-12 and re-import!
  let exported = match
    @cuesmith.export_json_schema(cue, def_name="#Service", indent=2) {
    Ok(j) => j
    Err(errs) =>
      fail("unexpected export_json_schema error: \{format_cue_errors(errs)}")
  }
  assert_true(
    exported.contains(
      "\"$schema\": \"https://json-schema.org/draft/2020-12/schema\"",
    ),
  )
  assert_true(exported.contains("\"type\": \"integer\""))
  assert_true(exported.contains("\"multipleOf\": 0.1"))
  assert_true(exported.contains("\"uniqueItems\": true"))
  assert_true(exported.contains("\"additionalProperties\": false"))
  let reimported = match
    @cuesmith.import_json_schema(exported, def_name="#Service2") {
    Ok(s) => s
    Err(errs) => fail("unexpected re-import error: \{format_cue_errors(errs)}")
  }
  assert_true(
    @cuesmith.vet_json(
      reimported,
      "{\"name\":\"api-1\",\"port\":443,\"step\":0.3,\"tags\":[\"ok\"],\"mode\":\"dev\"}",
      def_name="#Service2",
    )
    is Ok(_),
  )
  assert_true(
    @cuesmith.vet_json(
      reimported,
      "{\"name\":\"api-1\",\"port\":443.5}",
      def_name="#Service2",
    )
    is Err(_),
  )
}

///|
test "root facade export_json_schema recursive #Def and fail-closed diagnostics" {
  let rec_cue =
    #|#Node: {
    #|  val:   int
    #|  next?: #Node
    #|}
  let rec_json = match @cuesmith.export_json_schema(rec_cue, def_name="#Node") {
    Ok(j) => j
    Err(errs) =>
      fail("unexpected recursive export error: \{format_cue_errors(errs)}")
  }
  assert_true(rec_json.contains("\"$defs\":{\"Node\":"))
  assert_true(rec_json.contains("\"$ref\":\"#/$defs/Node\""))
  // Round-trip recursive schema back to CUE and validate finite linked list
  let rec_reimported = match @cuesmith.import_json_schema(rec_json) {
    Ok(s) => s
    Err(errs) =>
      fail("unexpected recursive re-import error: \{format_cue_errors(errs)}")
  }
  let wrapped = "\{rec_reimported}\nnode: #Schema\n"
  assert_true(
    @cuesmith.vet_json(wrapped, "{\"node\":{\"val\":1,\"next\":{\"val\":2}}}")
    is Ok(_),
  )
  assert_true(
    @cuesmith.vet_json(wrapped, "{\"node\":{\"val\":1,\"next\":{\"val\":2.5}}}")
    is Err(_),
  )
  // Real stdlib unmapped validator (net.IPv4 / time.Duration) fails closed with exact path
  let unmapped =
    #|import (
    #|  "net"
    #|  "time"
    #|)
    #|#NetCfg: {
    #|  ip:      net.IPv4
    #|  timeout: time.Duration
    #|}
  match @cuesmith.export_json_schema(unmapped, def_name="#NetCfg") {
    Ok(j) => fail("expected fail-closed InvalidArg, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["ip"])
    }
  }
  // CUE `float` fails closed on root facade export_json_schema
  match @cuesmith.export_json_schema("#F: { v: float }", def_name="#F") {
    Ok(j) => fail("expected InvalidArg for float, got \{j}")
    Err(errs) => {
      assert_eq(errs[0].kind, InvalidArg)
      assert_eq(errs[0].path, ["v"])
    }
  }
  // Root facade bare stdlib validator exports required JSON type
  let bare_str_json = @cuesmith.export_json_schema(
    "import \"strings\"\n#S: strings.MinRunes(2)",
    def_name="#S",
  ).unwrap()
  assert_true(bare_str_json.contains("\"type\":\"string\""))
  assert_true(bare_str_json.contains("\"minLength\":2"))
  // Root facade regex `.` & `\s` parity round-trip
  let dot_cue = @cuesmith.import_json_schema(
    "{\"type\":\"string\",\"pattern\":\"^.$\"}",
  ).unwrap()
  assert_true(@cuesmith.vet_json(dot_cue, "\"a\"", def_name="#Schema") is Ok(_))
  assert_true(
    @cuesmith.vet_json(dot_cue, "\"\\r\"", def_name="#Schema") is Err(_),
  )
  assert_true(
    @cuesmith.vet_json(dot_cue, "\"\\u2028\"", def_name="#Schema") is Err(_),
  )
}

///|
test "root facade eval_memory_module and eval_module_package evaluate cross-package modules" {
  let files : Array[(String, String)] = [
    ("cue.mod/module.cue", "module: \"example.com/rootdemo@v1\"\n"),
    (
      "schema/schema.cue",
      (
        #|package schema
        #|import "strings"
        #|#Service: {
        #|  name: strings.MinRunes(2)
        #|  port: int & >=1 & <=65535
        #|  _internal: "secret"
        #|}
      ),
    ),
    (
      "app/main.cue",
      (
        #|package app
        #|import (
        #|  "example.com/rootdemo/schema"
        #|  "strings"
        #|)
        #|svc: schema.#Service & {
        #|  name: strings.ToLower("GATEWAY")
        #|  port: 8080
        #|}
      ),
    ),
  ]
  match @cuesmith.eval_memory_module(files, target_dir="app") {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val, validator=@builtins.validate_builtin),
        Ok("{\"svc\":{\"name\":\"gateway\",\"port\":8080}}"),
      )
    Err(errs) =>
      fail("unexpected eval_memory_module error: \{errs[0].format()}")
  }

  let expr = @cuesmith.parse_expr("svc.port").unwrap()
  assert_eq(
    @cuesmith.eval_memory_module(files, target_dir="app", expr~),
    Ok(Int(8080N)),
  )

  let fs = @modsys.MemoryFs::from_files(files).to_module_fs()
  assert_eq(@cuesmith.eval_module_package(fs, "app", expr~), Ok(Int(8080N)))
}

///|
test "root facade subsumes checks lattice ordering, final_mode defaults, and stdlib validators" {
  let v_schema = @cuesmith.eval("#S: { port: *8080 | int }\nx: #S").unwrap()
  let v_concrete = @cuesmith.eval(
    "#S: { port: *8080 | int }\nx: #S & { port: 8080 }",
  ).unwrap()
  assert_eq(@cuesmith.subsumes(v_schema, v_concrete), Ok(true))
  assert_eq(@cuesmith.subsumes(v_concrete, v_schema), Ok(false))
  assert_eq(@cuesmith.subsumes(v_concrete, v_schema, final_mode=true), Ok(true))

  let v_str_schema = @cuesmith.eval(
    "import \"strings\"\ns: strings.MinRunes(3)",
  ).unwrap()
  let v_str_ok = @cuesmith.eval("s: \"hello\"").unwrap()
  let v_str_bad = @cuesmith.eval("s: \"hi\"").unwrap()
  assert_eq(@cuesmith.subsumes(v_str_schema, v_str_ok), Ok(true))
  assert_eq(@cuesmith.subsumes(v_str_schema, v_str_bad), Ok(false))
}

///|
test "root facade trim and trim_against_schema verify semantic equivalence" {
  let src =
    #|#Service: {
    #|  name: string
    #|  port: *8080 | int
    #|}
    #|api: #Service & {
    #|  name: "gateway"
    #|  port: 8080
    #|}
    #|
  let res = @cuesmith.trim(src, path="main.cue").unwrap()
  assert_true(res.changed)
  assert_true(res.proof_verified)
  assert_eq(res.path, "main.cue")
  assert_eq(res.removed_paths, ["api.port"])
  assert_true(res.trimmed.contains("name: \"gateway\""))
  assert_false(res.trimmed.contains("port: 8080"))
  assert_eq(@cuesmith.export_json([src]), @cuesmith.export_json([res.trimmed]))

  let schema =
    #|#Endpoint: {
    #|  host: string
    #|  port: *443 | int
    #|}
    #|api: #Endpoint
    #|
  let data =
    #|api: {
    #|  host: "api.example.com"
    #|  port: 443
    #|}
    #|
  let res2 = @cuesmith.trim_against_schema(schema, data, data_path="prod.cue").unwrap()
  assert_true(res2.changed)
  assert_true(res2.proof_verified)
  assert_eq(res2.path, "prod.cue")
  assert_eq(res2.removed_paths, ["api.port"])
  assert_true(res2.trimmed.contains("host: \"api.example.com\""))
  assert_false(res2.trimmed.contains("port: 443"))
  assert_eq(
    @cuesmith.export_json([schema, data]),
    @cuesmith.export_json([schema, res2.trimmed]),
  )
}

///|
test "root facade import_openapi_schemas, diff_schema, and diff_schema_values" {
  let oa_v1 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Service
    #|  version: "1.0.0"
    #|components:
    #|  schemas:
    #|    Item:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id]
    #|      properties:
    #|        id:
    #|          type: integer
    #|          minimum: 1
    #|        tag:
    #|          type: string
    #|          enum: [alpha, beta]
    #|
  let oa_v2 =
    #|openapi: "3.0.3"
    #|info:
    #|  title: Service
    #|  version: "2.0.0"
    #|components:
    #|  schemas:
    #|    Item:
    #|      type: object
    #|      additionalProperties: false
    #|      required: [id, name]
    #|      properties:
    #|        id:
    #|          type: integer
    #|          minimum: 5
    #|        name:
    #|          type: string
    #|        tag:
    #|          type: string
    #|          enum: [alpha, beta, gamma]
    #|
  let imported = @cuesmith.import_openapi_schemas(oa_v1, schema_name="Item").unwrap()
  assert_true(imported.contains("#Item:"))
  assert_true(imported.contains("id!:"))
  match @cuesmith.import_openapi_schemas(oa_v1, schema_name="Missing") {
    Err(errs) => assert_eq(errs[0].kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg for missing OpenAPI schema")
  }

  let report = @cuesmith.diff_schema(oa_v1, oa_v2).unwrap()
  assert_false(report.compatible)
  assert_eq(report.breaking_count, 2)
  assert_eq(report.compatible_count, 1)
  let sarif = @compat.format_sarif(report)
  assert_true(@codec.validate_strict_json(sarif) is Ok(_))

  let v_old = @cuesmith.eval("{ port: int & >=1 }").unwrap()
  let v_new = @cuesmith.eval("{ port: int & >=0, tls?: bool }").unwrap()
  let v_report = @cuesmith.diff_schema_values(
    v_old,
    v_new,
    old_label="v1.cue",
    new_label="v2.cue",
  ).unwrap()
  assert_false(v_report.compatible)
  assert_eq(v_report.old_source, "v1.cue")
  assert_eq(v_report.new_source, "v2.cue")
}

///|
test "root facade single-import compat formatting and dependency graph helpers" {
  let report = @cuesmith.diff_schema(
    "#S: close({ port: int & >=1 })",
    "#S: close({ port: int & >=1024, tls?: bool })",
    options={
      ..@compat.DiffOptions::default(),
      old_label: "v1.cue",
      new_label: "v2.cue",
    },
  ).unwrap()
  let text_rep = @cuesmith.format_compat_text(report)
  let json_rep = @cuesmith.format_compat_json(report)
  let md_rep = @cuesmith.format_compat_markdown(report)
  let sarif_rep = @cuesmith.format_compat_sarif(report)
  assert_true(text_rep.contains("BREAKING"))
  assert_true(json_rep.contains("\n  \"compatible\": false"))
  assert_true(md_rep.contains("## CueSmith Schema Compatibility Report"))
  assert_true(sarif_rep.contains("\"version\": \"2.1.0\""))

  let mem_files = [
    ("/mod/cue.mod/module.cue", "module: \"example.com/single@v1\"\n"),
    (
      "/mod/app/main.cue",
      (
        #|package app
        #|import (
        #|  "example.com/single/schema"
        #|  "strings"
        #|)
        #|out: strings.ToLower(schema.#Msg)
      ),
    ),
    ("/mod/schema/schema.cue", "package schema\n#Msg: string\n"),
  ]
  let g_no_std = @cuesmith.dep_graph_memory(mem_files, target_dir="/mod/app").unwrap()
  assert_eq(g_no_std.nodes.length(), 2)
  assert_eq(g_no_std.edges.length(), 1)
  let g_std = @cuesmith.dep_graph_memory(
    mem_files,
    target_dir="/mod/app",
    include_stdlib=true,
  ).unwrap()
  assert_eq(g_std.nodes.length(), 3)
  assert_eq(g_std.edges.length(), 2)

  let mmd = @cuesmith.format_dep_graph_mermaid(g_std)
  let dot = @cuesmith.format_dep_graph_dot(g_std)
  let gjson = @cuesmith.format_dep_graph_json(g_std)
  assert_true(mmd.has_prefix("graph TD\n"))
  assert_true(mmd.contains("-.->"))
  assert_true(dot.has_prefix("digraph cuesmith_deps {\n"))
  assert_true(dot.contains("[style=dashed]"))
  assert_true(gjson.contains("\n  \"module\": \"example.com/single@v1\""))

  assert_true(
    @cuesmith.dep_graph_memory(mem_files, target_dir="/mod/missing") is Err(_),
  )
}

///|
test "root facade propertyNames, contains/minContains/maxContains, list.MatchN, and constrained pattern keys" {
  let sch =
    #|{
    #|  "type": "object",
    #|  "propertyNames": {"minLength": 2, "pattern": "^[a-z_]+$"},
    #|  "properties": {
    #|    "tags": {
    #|      "type": "array",
    #|      "contains": {"type": "string", "pattern": "^prod-"},
    #|      "minContains": 1,
    #|      "maxContains": 2
    #|    }
    #|  }
    #|}
  let cue = @cuesmith.import_json_schema(sch, def_name="#Cfg").unwrap()
  assert_true(
    @cuesmith.vet_json(
      cue,
      "{\"tags\": [\"dev\", \"prod-us\"]}",
      def_name="#Cfg",
    )
    is Ok(_),
  )
  assert_true(@cuesmith.vet_json(cue, "{\"x\": 1}", def_name="#Cfg") is Err(_))
  assert_true(
    @cuesmith.vet_json(
      cue,
      "{\"tags\": [\"prod-1\", \"prod-2\", \"prod-3\"]}",
      def_name="#Cfg",
    )
    is Err(_),
  )
  // Direct CUE pattern constraint with builtin string validator
  let pat_ok = @cuesmith.eval(
    "import \"strings\"\ns: close({ [string & strings.MinRunes(3)]: int }) & { abc: 1 }\n",
  )
  assert_true(pat_ok is Ok(_))
  let pat_bad = @cuesmith.eval(
    "import \"strings\"\ns: close({ [string & strings.MinRunes(3)]: int }) & { ab: 1 }\n",
  )
  assert_true(pat_bad is Err(_))
}

///|
test "root facade @tag injection and direct vet_json_schema" {
  let cue =
    #|env: *"dev" | string @tag(env,short=prod|staging)
    #|port: int & >0 @tag(port,type=int)
    #|tls: *false | bool @tag(tls,type=bool)
  let out = @cuesmith.export_json(
    [cue],
    tags=Map::from_array([("prod", None), ("port", Some("8443")), ("tls", None)]),
  ).unwrap()
  assert_true(out.contains("\"env\":\"prod\""))
  assert_true(out.contains("\"port\":8443"))
  assert_true(out.contains("\"tls\":true"))

  let js_sch =
    #|{"type":"object","required":["port"],"properties":{"port":{"type":"integer","minimum":1}}}
  assert_true(@cuesmith.vet_json_schema(js_sch, "{\"port\": 8080}") is Ok(_))
  assert_true(@cuesmith.vet_json_schema(js_sch, "{\"port\": 0}") is Err(_))

  // Convenience @cuesmith.vet_json_schema executes compiled stdlib validators such as list.MatchN
  let contains_sch =
    #|{"type":"array","contains":{"const":1}}
  assert_true(@cuesmith.vet_json_schema(contains_sch, "[1]") is Ok(_))
  assert_true(@cuesmith.vet_json_schema(contains_sch, "[2]") is Err(_))
}

///|
test "root facade disjunction satisfied-constraint deduplication parity" {
  // Positive parity cases with official cue v0.12.1
  let ok_src =
    #|import (
    #|  "math"
    #|  "struct"
    #|)
    #|p1: 3 & ((number & math.MultipleOf(1)) | >=2)
    #|p2: (*3 | 4) & ((number & math.MultipleOf(1)) | >=2)
    #|p3: (3 & ((number & math.MultipleOf(1)) | >=2)) + 1
    #|p4: {bar: 2, foo: "baz"} & ({bar!: number & math.MultipleOf(1), ...} | {foo!: string, ...})
    #|p5: null & (matchN(>=1, [null, int]) | null)
    #|p6: (3 & math.MultipleOf(1)) | (3 & math.MultipleOf(3))
    #|p7: {a: 1} & (struct.MaxFields(1) | {a: int})
    #|
  let out_ok = @cuesmith.export_json([ok_src]).unwrap()
  assert_true(out_ok.contains("\"p1\":3"))
  assert_true(out_ok.contains("\"p2\":3"))
  assert_true(out_ok.contains("\"p3\":4"))
  assert_true(out_ok.contains("\"p4\":{\"bar\":2,\"foo\":\"baz\"}"))
  assert_true(out_ok.contains("\"p5\":null"))
  assert_true(out_ok.contains("\"p6\":3"))
  assert_true(out_ok.contains("\"p7\":{\"a\":1}"))

  // Negative parity cases: MUST remain Incomplete
  let incomplete_cases = [
    "x: {a: 1} & (close({a: int}) | {a: int, b?: string})", "x: {a: 1} & ({a: 1, b?: int} | {a: 1, c?: string})",
    "import \"math\"\nx: {bar: 2} & ({bar!: number & math.MultipleOf(1), ...} | {foo!: string, ...})",
    "x: 3 | int",
  ]
  for bad_src in incomplete_cases {
    match @cuesmith.export_json([bad_src]) {
      Err(errs) => assert_eq(errs[0].kind, Incomplete)
      Ok(s) => fail("expected Incomplete for `\{bad_src}`, got \{s}")
    }
  }
}

///|
test "vet_json_schema recursive root $ref and recursive list.MatchN / anyOf" {
  // Exact Draft 2020-12 ref.json G0 schema
  let root_ref_schema =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "properties": { "foo": { "$ref": "#" } },
    #|  "additionalProperties": false
    #|}
  assert_true(
    @cuesmith.vet_json_schema(root_ref_schema, "{\"foo\":false}") is Ok(_),
  )
  assert_true(
    @cuesmith.vet_json_schema(root_ref_schema, "{\"foo\":{\"foo\":false}}")
    is Ok(_),
  )
  assert_true(
    @cuesmith.vet_json_schema(root_ref_schema, "{\"bar\":false}") is Err(_),
  )
  assert_true(
    @cuesmith.vet_json_schema(root_ref_schema, "{\"foo\":{\"bar\":false}}")
    is Err(_),
  )

  // Recursive $ref inside contains (list.MatchN >=1) and maxContains: 0 (list.MatchN ==0)
  let contains_rec =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "Node": {
    #|      "type": "object",
    #|      "properties": { "foo": { "$ref": "#/$defs/Node" }, "bar": { "type": "integer" } },
    #|      "additionalProperties": false
    #|    }
    #|  },
    #|  "type": "array",
    #|  "contains": { "$ref": "#/$defs/Node" }
    #|}
  assert_true(
    @cuesmith.vet_json_schema(contains_rec, "[{\"foo\":{\"bar\":1}}]") is Ok(_),
  )
  assert_true(
    @cuesmith.vet_json_schema(contains_rec, "[{\"foo\":{\"bar\":false}}]")
    is Err(_),
  )
  let max_zero_rec =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "$defs": {
    #|    "Node": {
    #|      "type": "object",
    #|      "properties": { "foo": { "$ref": "#/$defs/Node" }, "bar": { "type": "integer" } },
    #|      "additionalProperties": false
    #|    }
    #|  },
    #|  "type": "array",
    #|  "contains": { "$ref": "#/$defs/Node" },
    #|  "minContains": 0,
    #|  "maxContains": 0
    #|}
  assert_true(
    @cuesmith.vet_json_schema(max_zero_rec, "[{\"foo\":{\"bar\":false}}]")
    is Ok(_),
  )
  assert_true(
    @cuesmith.vet_json_schema(max_zero_rec, "[{\"foo\":{\"bar\":1}}]") is Err(_),
  )

  // Recursive $ref inside anyOf (matchN)
  let anyof_rec =
    #|{
    #|  "$schema": "https://json-schema.org/draft/2020-12/schema",
    #|  "anyOf": [
    #|    {
    #|      "type": "object",
    #|      "properties": { "foo": { "$ref": "#" } },
    #|      "additionalProperties": false
    #|    },
    #|    { "type": "string" }
    #|  ]
    #|}
  assert_true(@cuesmith.vet_json_schema(anyof_rec, "\"ok\"") is Ok(_))
  assert_true(
    @cuesmith.vet_json_schema(anyof_rec, "{\"foo\":{\"foo\":\"s\"}}") is Ok(_),
  )
  assert_true(
    @cuesmith.vet_json_schema(anyof_rec, "{\"foo\":{\"bar\":false}}") is Err(_),
  )

  // 3-arg list.MatchN predicate with recursive #Node
  let pred3_src =
    #|import "list"
    #|#Node: close({ foo?: #Node, bar?: int })
    #|ok: list.MatchN([{foo: {bar: 1}}, {foo: {bar: false}}], 1, #Node)
  assert_eq(@cuesmith.export_json([pred3_src]), Ok("{\"ok\":true}"))

  // len(...) / selector and preload_package_deps with recursive list.MatchN(>=1, #Node)
  let dep_bad_file = @syntax.parse_file(
    (
      #|package dep
      #|import "list"
      #|#Node: close({ foo?: #Node, bar?: int })
      #|bad: [{ foo: { bar: false } }] & list.MatchN(>=1, #Node)
    ),
  ).unwrap()
  let root_file = @syntax.parse_file("package main\nok: true").unwrap()
  let dep_cfg = @builtins.default_eval_config().with_package_deps([
    { import_path: "example.com/dep", pkg_name: "dep", files: [dep_bad_file], },
  ])
  let dep_val = @eval.eval_files_with_config([root_file], dep_cfg)
  assert_true(dep_val.is_bottom())
  assert_eq(@eval.collect_errors(dep_val)[0].kind, ValueConflict)

  let op_list_bad =
    #|import "list"
    #|#Node: close({ foo?: #Node, bar?: int })
    #|n: len([{ foo: { bar: false } }] & list.MatchN(>=1, #Node))
  assert_true(@cuesmith.export_json([op_list_bad]) is Err(_))
}

///|
test "EvalConfig literal backward compatibility and default_eval_config override authority" {
  // 1. Legacy v0.1.2 EvalConfig struct literal compiles without extra fields
  let legacy_cfg : @eval.EvalConfig = {
    limits: @eval.EvalLimits::default(),
    pkg_resolver: Some(@builtins.resolve_call),
    pkg_value_resolver: Some(@builtins.resolve_value),
    validator_resolver: Some(@builtins.validate_builtin),
    package_deps: [],
    tags: Map([]),
  }
  let rec_pred =
    #|import "list"
    #|#Node: close({ foo?: #Node, bar?: int })
    #|ok: list.MatchN([{foo: {bar: 1}}, {foo: {bar: false}}], 1, #Node)
    #|v: [{foo: {bar: 1}}] & list.MatchN(>=1, #Node)
  let leg_res = @eval.eval_source_with_config(rec_pred, legacy_cfg)
  assert_eq(@eval.collect_errors(leg_res), [])

  // 2. Partial override of { ..@builtins.default_eval_config(), pkg_resolver / validator_resolver }
  let deny_pkg_cfg : @eval.EvalConfig = {
    ..@builtins.default_eval_config(),
    pkg_resolver: Some(fn(_p, _n, _a, _b) { None }),
  }
  let deny_res = @eval.eval_source_with_config(rec_pred, deny_pkg_cfg)
  let deny_errs = @eval.collect_errors(deny_res)
  assert_false(deny_errs.is_empty())
  assert_eq(deny_errs[0].kind, InvalidOp)

  let unk_val_cfg : @eval.EvalConfig = {
    ..@builtins.default_eval_config(),
    validator_resolver: Some(fn(_p, _n, _a, _c, _b) { Unknown }),
  }
  let v2_file = @syntax.parse_file(
    (
      #|import "list"
      #|#Node: close({ foo?: #Node, bar?: int })
      #|xs: [{foo: {bar: 1}}] & list.MatchN(>=1, #Node)
    ),
  ).unwrap()
  let unk2 = @eval.SchemaSession::from_file(v2_file, unk_val_cfg)
    .resolve_default()
    .value()
  assert_eq(@eval.collect_errors(unk2)[0].kind, InvalidOp)

  let nested_pred =
    #|import "list"
    #|#Node: close({ xs: list.MatchN(>=1, int), sub?: #Node })
    #|ok: list.MatchN([{ sub: { xs: [1] } }], 1, #Node)
  let unk3 = @eval.eval_source_with_config(nested_pred, unk_val_cfg)
  assert_eq(@eval.collect_errors(unk3)[0].kind, InvalidOp)

  let none_val_cfg : @eval.EvalConfig = {
    ..@builtins.default_eval_config(),
    validator_resolver: None,
  }
  let none3 = @eval.eval_source_with_config(nested_pred, none_val_cfg)
  assert_eq(@eval.collect_errors(none3)[0].kind, InvalidOp)

  let fail_val_cfg : @eval.EvalConfig = {
    ..@builtins.default_eval_config(),
    validator_resolver: Some(fn(_p, _n, _a, _c, _b) {
      Fail([@eval.CueError::new(ValueConflict, "custom fail")])
    }),
  }
  let cf2 = @eval.SchemaSession::from_file(v2_file, fail_val_cfg)
    .resolve_default()
    .value()
  assert_eq(@eval.collect_errors(cf2)[0].message, "custom fail")
  let cf3 = @eval.eval_source_with_config(nested_pred, fail_val_cfg)
  assert_eq(@eval.collect_errors(cf3), [])
  assert_eq(@codec.export_json_value(cf3), Ok("{\"ok\":false}"))

  let fatal_val_cfg : @eval.EvalConfig = {
    ..@builtins.default_eval_config(),
    validator_resolver: Some(fn(_p, _n, _a, _c, _b) {
      Fail([@eval.CueError::new(InvalidArg, "custom fatal")])
    }),
  }
  let cf3_fatal = @eval.eval_source_with_config(nested_pred, fatal_val_cfg)
  assert_eq(@eval.collect_errors(cf3_fatal)[0].message, "custom fatal")
}

///|
test "list.MatchN and matchN fatal error propagation vs absent optional laziness" {
  let fatal_cases : Array[(String, @eval.CueErrorKind)] = [
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *(list.MatchN([{bad: 1}], 0, #P)) | true
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: list.MatchN([{bad: 1}], 0, #P) | true
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *({x: list.MatchN([{bad: 1}], 0, #P)}) | {ok: 2}
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|let p = list.MatchN([{bad: 1}], 0, #P)
        #|r1: *p | true
        #|r2: *p | false
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: or([list.MatchN([{bad: 1}], 0, #P), true])
      ),
      UndefinedRef,
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#S: { opt?: {bad: 1} & matchN(1, [#P]), ok: 1 }
        #|x: #S & { opt: {} }
      ),
      UndefinedRef,
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#S: { opt?: {bad: 1} & matchN(1, [#P]), ok: 1 }
        #|res: *(#S & { opt: {} }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *len({bad: 1} & matchN(0, [#P])) | 2
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *len([{bad: 1}] & list.MatchN(0, #P)) | 2
      ),
      UndefinedRef,
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *(({bad: 1} & matchN(0, [#P])).bad) | 2
      ),
      UndefinedRef,
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *(({bad: 1} & matchN(0, [#P]))["bad"]) | 2
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "strings"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *(strings.Contains(({bad: 1} & matchN(0, [#P])).bad, "x")) | true
      ),
      UndefinedRef,
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#S: [...({bad: 1} & matchN(1, [#P]))]
        #|x: #S & [{}]
      ),
      UndefinedRef,
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#S: [...({bad: 1} & matchN(1, [#P]))]
        #|res: *(#S & [{}]) | [1]
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *([...list.MatchN([{bad: 1}], 0, #P)] & [true]) | [false]
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *([...list.MatchN([{bad: 1}], 0, #P)] & [...bool] & [true]) | [false]
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|l: [...list.MatchN([{bad: 1}], 0, #P)]
        #|res: *(l[0]) | false
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#D: *([...list.MatchN([{bad: 1}], 0, #P)]) | [true]
        #|res: #D & [true]
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#S: { opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }
        #|res: *(#S & { opt: true }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#S: { [string]: list.MatchN([{bad: 1}], 0, #P) }
        #|res: *(#S & { a: true }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#A: { opt?: { inner?: list.MatchN([{bad: 1}], 0, #P) }, ok: 1 }
        #|#B: { opt?: { inner: true }, ok: 1 }
        #|res: *(#A & #B & { opt: {} }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#D: *({ opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }) | { ok: 2 }
        #|res: { #D, opt: true }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#Plain: [...({bad: 1} & #P)]
        #|#Marked: [...list.MatchN([{bad: 1}], 0, #P)]
        #|#D: #Plain | #Marked
        #|res: *(#D & [true]) | [false]
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#Plain: [...({bad: 1} & #P)]
        #|#Marked: [...list.MatchN([{bad: 1}], 0, #P)]
        #|#D: #Marked | #Plain
        #|res: *(#D & [true]) | [false]
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#PlainS: { opt?: {bad: 1} & #P, ok: 1 }
        #|#MarkedS: { opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }
        #|#DS: #PlainS | #MarkedS
        #|res: *(#DS & { opt: true }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#PlainS: { opt?: {bad: 1} & #P, ok: 1 }
        #|#MarkedS: { opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }
        #|#DS: #MarkedS | #PlainS
        #|res: *(#DS & { opt: true }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#A: { [string]: {bad: 1} & #P }
        #|#B: { [string]: list.MatchN([{bad: 1}], 0, #P) }
        #|res: *(#A & #B & { x: true }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#A: { [string]: {bad: 1} & #P }
        #|#B: { [string]: list.MatchN([{bad: 1}], 0, #P) }
        #|res: *(#B & #A & { x: true }) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#PlainS: { opt?: {bad: 1} & #P, ok: 1 }
        #|#MarkedS: { opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }
        #|#C: matchN(1, [#PlainS]) & matchN(1, [#MarkedS])
        #|res: *({ opt: true, ok: 1 } & #C) | { ok: 2 }
      ),
      UndefinedRef,
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#PlainS: { opt?: {bad: 1} & #P, ok: 1 }
        #|#MarkedS: { opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }
        #|#C: matchN(1, [#MarkedS]) & matchN(1, [#PlainS])
        #|res: *({ opt: true, ok: 1 } & #C) | { ok: 2 }
      ),
      UndefinedRef,
    ),
  ]
  for entry in fatal_cases {
    let (src, expected_kind) = entry
    match @cuesmith.export_json([src]) {
      Err(errs) => assert_eq(errs[0].kind, expected_kind)
      Ok(out) => fail("expected error for:\n\{src}\ngot: \{out}")
    }
  }

  let ok_cases : Array[(String, String)] = [
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|opt?: {bad: 1} & matchN(1, [#P])
        #|ok: 1
      ),
      "{\"ok\":1}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|opt?: [{bad: 1}] & list.MatchN(0, #P)
        #|ok: 1
      ),
      "{\"ok\":1}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|opt?: list.MatchN([{bad: 1}], 0, #P)
        #|ok: 1
      ),
      "{\"ok\":1}",
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *({opt?: {bad: 1} & matchN(1, [#P]), ok: 1}) | {ok: 2}
      ),
      "{\"res\":{\"ok\":1}}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *({opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1}) | {ok: 2}
      ),
      "{\"res\":{\"ok\":1}}",
    ),
    ("res: *({a: ({ok: 1}).missing}) | {ok: 2}", "{\"res\":{\"ok\":2}}"),
    (
      (
        #|import "list"
        #|res: *(list.MatchN(123, 0, int)) | true
      ),
      "{\"res\":true}",
    ),
    (
      (
        #|import "strings"
        #|res: *(strings.Contains(({ok: 1}).missing, "x")) | true
      ),
      "{\"res\":true}",
    ),
    (
      (
        #|import "list"
        #|res: *(list.MatchN(({ok: 1}).missing, 0, int)) | true
      ),
      "{\"res\":true}",
    ),
    ("res: *(1 & matchN(({ok: 1}).missing, [int])) | 2", "{\"res\":2}"),
    ("res: *len({ok: 1} & matchN(1, [{ok: string}])) | 2", "{\"res\":2}"),
    ("res: *(({ok: 1} & matchN(1, [{ok: int}])).missing) | 2", "{\"res\":2}"),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|x: [...({bad: 1} & matchN(0, [#P]))]
      ),
      "{\"x\":[]}",
    ),
    (
      (
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *([...({bad: 1} & matchN(0, [#P]))]) | [1]
      ),
      "{\"res\":[]}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|res: *([...list.MatchN([{bad: 1}], 0, #P)]) | [1]
      ),
      "{\"res\":[]}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#A: { opt?: { inner?: list.MatchN([{bad: 1}], 0, #P) }, ok: 1 }
        #|#B: { opt?: { inner: true }, ok: 1 }
        #|res: *(#A & #B) | { ok: 2 }
      ),
      "{\"res\":{\"ok\":1}}",
    ),
    ("res: *([...({ok: 1}).missing] & [true]) | [false]", "{\"res\":[false]}"),
    (
      (
        #|l: [...({ok: 1}).missing]
        #|res: *(l[0]) | false
      ),
      "{\"l\":[],\"res\":false}",
    ),
    (
      "res: *({ opt?: ({ok: 1}).missing, ok: 1 } & { opt: true }) | { ok: 2 }", "{\"res\":{\"ok\":2}}",
    ),
    (
      "res: *({ [string]: ({ok: 1}).missing } & { a: true }) | { ok: 2 }", "{\"res\":{\"ok\":2}}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#Plain: [...({bad: 1} & #P)]
        #|#Marked: [...list.MatchN([{bad: 1}], 0, #P)]
        #|#D1: #Plain | #Marked
        #|#D2: #Marked | #Plain
        #|x: #D1
        #|y: #D2
        #|r1: *(#D1) | [false]
        #|r2: *(#D2) | [false]
        #|plain_only: *(#Plain & [true]) | [false]
      ),
      "{\"plain_only\":[false],\"r1\":[],\"r2\":[],\"x\":[],\"y\":[]}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#PlainS: { opt?: {bad: 1} & #P, ok: 1 }
        #|#MarkedS: { opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }
        #|#DS: #PlainS | #MarkedS
        #|x: #DS
        #|plain_only: *(#PlainS & { opt: true }) | { ok: 2 }
      ),
      "{\"plain_only\":{\"ok\":2},\"x\":{\"ok\":1}}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#A: { [string]: {bad: 1} & #P }
        #|#B: { [string]: list.MatchN([{bad: 1}], 0, #P) }
        #|#C: #A & #B
        #|x: #C
        #|plain_only: *(#A & { x: true }) | { ok: 2 }
      ),
      "{\"plain_only\":{\"ok\":2},\"x\":{}}",
    ),
    (
      (
        #|import "list"
        #|#P: {[K=string]: ({ok: int})[K]}
        #|#PlainS: { opt?: {bad: 1} & #P, ok: 1 }
        #|#MarkedS: { opt?: list.MatchN([{bad: 1}], 0, #P), ok: 1 }
        #|#C: matchN(1, [#PlainS]) & matchN(1, [#MarkedS])
        #|res: *({ ok: 1 } & #C) | { ok: 2 }
        #|plain_only: *({ opt: true, ok: 1 } & #PlainS) | { ok: 2 }
        #|inline_plain: *({ x: true } & matchN(1, [{bad: 1} & #P])) | { ok: 2 }
      ),
      "{\"inline_plain\":{\"ok\":2},\"plain_only\":{\"ok\":2},\"res\":{\"ok\":1}}",
    ),
  ]
  for entry in ok_cases {
    let (src, expected_json) = entry
    assert_eq(@cuesmith.export_json([src]), Ok(expected_json))
  }
}
