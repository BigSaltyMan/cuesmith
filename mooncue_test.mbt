///|
test "root facade tokenizes CUE definition snippet" {
  let src =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|}
  match @mooncue.tokenize(src) {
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
  match @mooncue.tokenize("port: \"8080") {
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
  match @mooncue.parse(src) {
    Ok(file) => {
      assert_eq(file.package_clause.map(fn(p) { p.name }), Some("app"))
      assert_eq(file.decls.length(), 1)
    }
    Err(err) => fail("unexpected parse error: \{err.message()}")
  }
  match @mooncue.format(src) {
    Ok(formatted) => {
      let expected = "package app\n\n#Server: {\n\thost: string | *\"127.0.0.1\"\n\tport: int & >=1 & <=65535\n\ttls?: bool\n}\n"
      assert_eq(formatted, expected)
      assert_eq(@mooncue.format(formatted), Ok(expected))
    }
    Err(err) => fail("unexpected format error: \{err.message()}")
  }
}

///|
test "root facade parse_expr parses standalone expressions and reports diagnostics" {
  match @mooncue.parse_expr("int & >=1 & <=65535") {
    Ok(expr) => assert_eq(@syntax.format_expr(expr), "int & >=1 & <=65535")
    Err(err) => fail("unexpected parse_expr error: \{err.message()}")
  }
  match @mooncue.parse_expr("1 + 2 extra") {
    Ok(_) => fail("expected trailing token error")
    Err(err) => {
      assert_eq(err.span().start.line, 1)
      assert_eq(err.span().start.column, 7)
      assert_true(err.message().has_prefix("1:7: "))
    }
  }
  match @mooncue.parse("a: 1 b: 2") {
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
test "root facade vet_json validates PLAN.md Server example" {
  let schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|  tls?: bool
    #|}
    #|server: #Server
  let data =
    #|{"server": {"port": 8080}}
  match @mooncue.vet_json(schema, data) {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"server\":{\"host\":\"127.0.0.1\",\"port\":8080}}"),
      )
    Err(errs) => fail("unexpected vet_json errors: \{format_cue_errors(errs)}")
  }
  let bad_data =
    #|{"server": {"port": 70000}}
  match @mooncue.vet_json(schema, bad_data) {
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
    @mooncue.export_json([base_cue, prod_overlay_cue]),
    Ok("{\"service\":{\"env\":\"prod\",\"name\":\"api\",\"replicas\":4}}"),
  )
  assert_eq(
    @mooncue.export_json([base_cue, prod_overlay_cue], indent=2),
    Ok(
      "{\n  \"service\": {\n    \"env\": \"prod\",\n    \"name\": \"api\",\n    \"replicas\": 4\n  }\n}",
    ),
  )
}

///|
test "root facade eval, eval_all, vet with def_name, and format_value" {
  match @mooncue.eval("a: int & >=1 & <=10\nb: a & 5") {
    Ok(val) => {
      let formatted = @mooncue.format_value(val)
      assert_true(formatted.contains("a: int & >=1 & <=10"))
      assert_true(formatted.contains("b: 5"))
    }
    Err(errs) => fail("unexpected eval error: \{format_cue_errors(errs)}")
  }
  match @mooncue.eval("a: 1 & 2") {
    Ok(_) => fail("expected conflict error from eval")
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].format_path(), "a")
      assert_eq(errs[0].kind, ValueConflict)
    }
  }
  match @mooncue.eval_all(["a: int & >0", "a: 42"]) {
    Ok(val) => assert_eq(@mooncue.format_value(val), "{\n  a: 42\n}")
    Err(errs) => fail("unexpected eval_all error: \{format_cue_errors(errs)}")
  }
  let schema =
    #|#Server: {
    #|  host: string | *"127.0.0.1"
    #|  port: int & >=1 & <=65535
    #|}
  match @mooncue.vet(schema, "port: 8443", def_name="#Server") {
    Ok(val) =>
      assert_eq(
        @codec.export_json_value(val),
        Ok("{\"host\":\"127.0.0.1\",\"port\":8443}"),
      )
    Err(errs) => fail("unexpected vet error: \{format_cue_errors(errs)}")
  }
}
