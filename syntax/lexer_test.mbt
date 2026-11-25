///|
fn token_kinds(source : String) -> Array[@syntax.TokenKind] raise {
  match @syntax.tokenize(source) {
    Ok(tokens) => tokens.map(fn(tok) { tok.kind })
    Err(_) => fail("unexpected lex error")
  }
}

///|
test "empty and comment-only input yields Eof" {
  let empty = token_kinds("")
  assert_eq(empty, [@syntax.Eof])

  let commented = token_kinds("  // header comment\n\t// second line\r\n")
  assert_eq(commented, [@syntax.Eof])
}

///|
test "identifiers, definitions, hidden names, top, bottom, and keywords" {
  let kinds = token_kinds(
    "package app import let for in if null true false _ _|_ foo _secret #Server _#Private $meta",
  )
  assert_eq(kinds, [
    @syntax.Package,
    @syntax.Ident("app"),
    @syntax.Import,
    @syntax.Let,
    @syntax.For,
    @syntax.In,
    @syntax.If,
    @syntax.Null,
    @syntax.True,
    @syntax.False,
    @syntax.Ident("_"),
    @syntax.Bottom,
    @syntax.Ident("foo"),
    @syntax.HiddenIdent("_secret"),
    @syntax.DefIdent("#Server"),
    @syntax.HiddenDefIdent("_#Private"),
    @syntax.Ident("$meta"),
    @syntax.Eof,
  ])
}

///|
test "integer and floating-point literals" {
  let kinds = token_kinds(
    "0 42 1_000_000 0xFF_01 0o755 0b1010_0101 3.14 1e5 2.5e-3 .5",
  )
  assert_eq(kinds, [
    @syntax.IntLit("0"),
    @syntax.IntLit("42"),
    @syntax.IntLit("1_000_000"),
    @syntax.IntLit("0xFF_01"),
    @syntax.IntLit("0o755"),
    @syntax.IntLit("0b1010_0101"),
    @syntax.FloatLit("3.14"),
    @syntax.FloatLit("1e5"),
    @syntax.FloatLit("2.5e-3"),
    @syntax.FloatLit(".5"),
    @syntax.Eof,
  ])
}

///|
test "double-quoted strings decode escapes" {
  let kinds = token_kinds("\"hello\" \"a\\nb\\tc\\\"d\\\\e\\/f\"")
  assert_eq(kinds, [
    @syntax.StringLit("hello"),
    @syntax.StringLit("a\nb\tc\"d\\e/f"),
    @syntax.Eof,
  ])
}

///|
test "punctuation and operators including ellipsis and regex constraints" {
  let kinds = token_kinds(
    "{ } [ ] ( ) : , . ... & | * ? ! = == != < <= > >= =~ !~ + - /",
  )
  assert_eq(kinds, [
    @syntax.LBrace,
    @syntax.RBrace,
    @syntax.LBracket,
    @syntax.RBracket,
    @syntax.LParen,
    @syntax.RParen,
    @syntax.Colon,
    @syntax.Comma,
    @syntax.Dot,
    @syntax.Ellipsis,
    @syntax.And,
    @syntax.Or,
    @syntax.Star,
    @syntax.Question,
    @syntax.Bang,
    @syntax.Assign,
    @syntax.Eq,
    @syntax.Neq,
    @syntax.Lt,
    @syntax.Le,
    @syntax.Gt,
    @syntax.Ge,
    @syntax.Match,
    @syntax.NotMatch,
    @syntax.Plus,
    @syntax.Minus,
    @syntax.Slash,
    @syntax.Eof,
  ])
}

///|
test "span tracks exact UTF-8 byte offsets, lines, and columns" {
  let src = "// comment\n#Cfg: {\n  port?: int & >=1\n}"
  match @syntax.tokenize(src) {
    Ok(tokens) => {
      // `#Cfg` starts at line 2, col 1, offset 11 (after "// comment\n")
      assert_eq(tokens[0].kind, @syntax.DefIdent("#Cfg"))
      assert_eq(tokens[0].span.start, { offset: 11, line: 2, column: 1, })
      assert_eq(tokens[0].span.end, { offset: 15, line: 2, column: 5, })
      // `port` starts at line 3, col 3
      assert_eq(tokens[3].kind, @syntax.Ident("port"))
      assert_eq(tokens[3].span.start.line, 3)
      assert_eq(tokens[3].span.start.column, 3)
      // `?` directly follows `port`
      assert_eq(tokens[4].kind, @syntax.Question)
      assert_eq(tokens[4].span.start.column, 7)
      // `>=` starts after `& `
      assert_eq(tokens[8].kind, @syntax.Ge)
      assert_eq(tokens[8].span.start.line, 3)
      assert_eq(tokens[8].span.start.column, 16)
    }
    Err(_) => fail("unexpected lex error")
  }
}

///|
test "top followed by disjunction is not misread as bottom" {
  let kinds = token_kinds("_|int _ | int _|_|int")
  assert_eq(kinds, [
    @syntax.Ident("_"),
    @syntax.Or,
    @syntax.Ident("int"),
    @syntax.Ident("_"),
    @syntax.Or,
    @syntax.Ident("int"),
    @syntax.Bottom,
    @syntax.Or,
    @syntax.Ident("int"),
    @syntax.Eof,
  ])
}

///|
test "reports unterminated string error with start span" {
  match @syntax.tokenize("a: \"hello\nb: 1") {
    Ok(_) => fail("expected UnterminatedString")
    Err(err) => {
      assert_eq(err.kind, @syntax.UnterminatedString)
      assert_eq(err.span.start, { offset: 3, line: 1, column: 4, })
      assert_eq(err.span.end, { offset: 9, line: 1, column: 10, })
    }
  }
}

///|
test "reports invalid escape error with escape span" {
  match @syntax.tokenize("\"bad\\q\"") {
    Ok(_) => fail("expected InvalidEscape")
    Err(err) => {
      assert_eq(err.kind, @syntax.InvalidEscape('q'))
      assert_eq(err.span.start, { offset: 4, line: 1, column: 5, })
      assert_eq(err.span.end, { offset: 6, line: 1, column: 7, })
    }
  }
}

///|
test "reports malformed number literals" {
  for bad in ["0x", "0o8", "0b", "123_", "1e", "1.2e+"] {
    match @syntax.tokenize(bad) {
      Ok(_) =>
        // Note: `0o8` scans `0o` (zero octal digits) -> InvalidNumber("0o")
        fail("expected InvalidNumber for `\{bad}`")
      Err(err) => assert_true(err.kind is @syntax.InvalidNumber(_))
    }
  }
}

///|
test "reports unexpected characters including bare hash" {
  match @syntax.tokenize("# 1") {
    Ok(_) => fail("expected UnexpectedChar('#')")
    Err(err) => {
      assert_eq(err.kind, @syntax.UnexpectedChar('#'))
      assert_eq(err.span.start, { offset: 0, line: 1, column: 1, })
    }
  }
  match @syntax.tokenize("@") {
    Ok(_) => fail("expected UnexpectedChar('@')")
    Err(err) => {
      assert_eq(err.kind, @syntax.UnexpectedChar('@'))
      assert_eq(err.span.start, { offset: 0, line: 1, column: 1, })
    }
  }
}
