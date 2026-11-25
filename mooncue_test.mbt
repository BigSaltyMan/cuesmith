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
