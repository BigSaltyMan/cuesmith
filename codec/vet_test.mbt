///|
fn format_errs(errs : Array[@eval.CueError]) -> String {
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
test "vet validates CUE schema and data with defaults and optional fields" {
  let schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|  tls?: bool
    #|}
    #|server: #Server
  let data =
    #|server: {
    #|  port: 8080
    #|}
  match @codec.vet(schema, data) {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"server\":{\"host\":\"127.0.0.1\",\"port\":8080}}"),
      )
    Err(errs) => fail("unexpected vet errors: \{format_errs(errs)}")
  }
}

///|
test "vet supports def_name targeting definitions and reports missing def_name" {
  let schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|}
    #|server: #Server
  let data =
    #|port: 443
  match @codec.vet(schema, data, def_name="#Server") {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"host\":\"127.0.0.1\",\"port\":443}"),
      )
    Err(errs) => fail("unexpected vet errors: \{format_errs(errs)}")
  }
  match @codec.vet(schema, data, def_name="#Missing") {
    Ok(_) => fail("expected UndefinedRef error")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, UndefinedRef)
    }
  }
}

///|
test "vet def_name does not fall back to regular quoted fields for # / _# / _ names" {
  let quoted_schema =
    #|"\"#Server\""?: int
    #|"#Server": { port: int }
    #|"_#HiddenDef": { port: int }
    #|"_hidden": { port: int }
    #|regular: { port: int }
  for name in ["#Server", "_#HiddenDef", "_hidden"] {
    match @codec.vet(quoted_schema, "port: 80", def_name=name) {
      Ok(_) => fail("expected UndefinedRef for quoted regular field \{name}")
      Err(errs) => {
        assert_eq(errs.length(), 1)
        assert_eq(errs[0].kind, UndefinedRef)
      }
    }
  }
  match @codec.vet(quoted_schema, "port: 80", def_name="regular") {
    Ok(val) => assert_eq(@codec.export_json_value(val), Ok("{\"port\":80}"))
    Err(errs) =>
      fail("unexpected error for regular field: \{format_errs(errs)}")
  }
}

///|
test "vet collects multiple errors with exact dot-paths" {
  let schema =
    #|#Config: {
    #|  port: int & >=1 & <=65535
    #|  name: =~"^[a-z]+$"
    #|  opt?: string
    #|}
    #|cfg: #Config
  let data =
    #|cfg: {
    #|  port: 70000
    #|  name: "BAD123"
    #|  extra: true
    #|}
  match @codec.vet(schema, data) {
    Ok(_) => fail("expected multiple validation errors")
    Err(errs) => {
      let mut has_bounds = false
      let mut has_regex = false
      let mut has_not_allowed = false
      for err in errs {
        let path = err.format_path()
        if path == "cfg.port" && err.kind == BoundsConflict {
          has_bounds = true
        }
        if path == "cfg.name" && err.kind == RegexConflict {
          has_regex = true
        }
        if path == "cfg.extra" && err.kind == FieldNotAllowed {
          has_not_allowed = true
        }
      }
      assert_true(has_bounds)
      assert_true(has_regex)
      assert_true(has_not_allowed)
    }
  }
  // Missing required (!) and incomplete fields are collected together while optional (?) is omitted
  let req_schema =
    #|#Auth: {
    #|  token!: string
    #|  user: string
    #|  note?: string
    #|}
    #|auth: #Auth
  match @codec.vet(req_schema, "auth: {}") {
    Ok(_) => fail("expected missing required and incomplete errors")
    Err(errs) => {
      let mut has_missing_req = false
      let mut has_incomplete = false
      for err in errs {
        let path = err.format_path()
        if path == "auth.token" && err.kind == MissingRequired {
          has_missing_req = true
        }
        if path == "auth.user" && err.kind == Incomplete {
          has_incomplete = true
        }
      }
      assert_true(has_missing_req)
      assert_true(has_incomplete)
    }
  }
}

///|
test "vet reports top-level schema Bottom errors even when def_name is given" {
  let bad_schema =
    #|#Server: {
    #|  port: int
    #|}
    #|broken: 1 & 2
  match @codec.vet(bad_schema, "port: 80", def_name="#Server") {
    Ok(_) => fail("expected schema error")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].format_path(), "broken")
      assert_eq(errs[0].kind, ValueConflict)
    }
  }
}

///|
test "vet enforces combined max_source_bytes limit" {
  let limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 16,
  }
  match @codec.vet("a: int & >=0", "a: 123456789", limits~) {
    Ok(_) => fail("expected ResourceLimit error")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
  }
}

///|
test "vet_json validates strict JSON against CUE schema with defaults and closedness" {
  let schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|  tls?: bool
    #|}
    #|server: #Server
  let ok_json =
    #|{"server": {"port": 8080}}
  match @codec.vet_json(schema, ok_json) {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"server\":{\"host\":\"127.0.0.1\",\"port\":8080}}"),
      )
    Err(errs) => fail("unexpected vet_json errors: \{format_errs(errs)}")
  }
  let extra_json =
    #|{"server": {"port": 8080, "extra": 1}}
  match @codec.vet_json(schema, extra_json) {
    Ok(_) => fail("expected FieldNotAllowed error")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, FieldNotAllowed)
      assert_eq(errs[0].format_path(), "server.extra")
    }
  }
}

///|
test "vet_json rejects non-JSON CUE extensions" {
  let schema = "a: int"
  let invalid_inputs = [
    "// comment\n{\"a\": 1}", "{a: 1}", "{\"a\": 1,}", "{\"a\": 0x10}", "{\"a\": 1K}",
    "{\"a\": +1}", "{\"a\": 'bytes'}", "{\"a\": NaN}",
  ]
  for input in invalid_inputs {
    match @codec.vet_json(schema, input) {
      Ok(_) => fail("expected strict JSON rejection for: \{input}")
      Err(errs) => {
        assert_true(!errs.is_empty())
        assert_eq(errs[0].kind, SyntaxError)
      }
    }
  }
}

///|
test "vet_json supports cross-references, def_name, and root arrays/scalars" {
  // Cross-reference: schema references field supplied by JSON object
  let xref_schema =
    #|x: y + 1
    #|y: int
  let xref_json =
    #|{"y": 5}
  match @codec.vet_json(xref_schema, xref_json) {
    Ok(val) => assert_eq(@codec.export_json_value(val), Ok("{\"x\":6,\"y\":5}"))
    Err(errs) => fail("unexpected cross-ref error: \{format_errs(errs)}")
  }
  // Targeting a definition directly with a root JSON object
  let def_schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|}
  let def_json =
    #|{"port": 9000}
  match @codec.vet_json(def_schema, def_json, def_name="#Server") {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"host\":\"127.0.0.1\",\"port\":9000}"),
      )
    Err(errs) =>
      fail("unexpected def_name vet_json error: \{format_errs(errs)}")
  }
  // Root JSON array validation
  let arr_schema = "[...int & >0]"
  match @codec.vet_json(arr_schema, "[1, 2, 3]") {
    Ok(val) => assert_eq(@codec.export_json_value(val), Ok("[1,2,3]"))
    Err(errs) => fail("unexpected array vet_json error: \{format_errs(errs)}")
  }
  match @codec.vet_json(arr_schema, "[1, -2, 3]") {
    Ok(_) => fail("expected bounds conflict on array element")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, BoundsConflict)
      assert_eq(errs[0].format_path(), "1")
    }
  }
  // Root JSON scalar validation
  match @codec.vet_json("int & >=10 & <=20", "15") {
    Ok(val) => assert_eq(@codec.export_json_value(val), Ok("15"))
    Err(errs) => fail("unexpected scalar vet_json error: \{format_errs(errs)}")
  }
}

///|
test "export_json unifies multi-layer sources deterministically and reports errors" {
  let base =
    #|#Env: "dev" | "prod"
    #|app: {
    #|  name: "mooncue"
    #|  env: #Env | *"dev"
    #|  replicas: int | *1
    #|}
  let prod =
    #|app: {
    #|  env: "prod"
    #|  replicas: 3
    #|}
  assert_eq(
    @codec.export_json([base, prod]),
    Ok("{\"app\":{\"env\":\"prod\",\"name\":\"mooncue\",\"replicas\":3}}"),
  )
  assert_eq(
    @codec.export_json([base, prod], indent=2),
    Ok(
      "{\n  \"app\": {\n    \"env\": \"prod\",\n    \"name\": \"mooncue\",\n    \"replicas\": 3\n  }\n}",
    ),
  )
  // Empty source list exports empty object
  assert_eq(@codec.export_json([]), Ok("{}"))
  // Incomplete sources collect all incomplete field errors
  match @codec.export_json(["a: int", "b: string"]) {
    Ok(_) => fail("expected incomplete errors")
    Err(errs) => {
      assert_eq(errs.length(), 2)
      assert_eq(errs[0].format_path(), "a")
      assert_eq(errs[0].kind, Incomplete)
      assert_eq(errs[1].format_path(), "b")
      assert_eq(errs[1].kind, Incomplete)
    }
  }
  // Conflicting sources collect all conflict errors
  match @codec.export_json(["a: 1 & 2", "b: \"x\" & 3"]) {
    Ok(_) => fail("expected conflict errors")
    Err(errs) => {
      assert_eq(errs.length(), 2)
      assert_eq(errs[0].format_path(), "a")
      assert_eq(errs[0].kind, ValueConflict)
      assert_eq(errs[1].format_path(), "b")
      assert_eq(errs[1].kind, TypeConflict)
    }
  }
}
