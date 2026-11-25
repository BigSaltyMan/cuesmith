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
