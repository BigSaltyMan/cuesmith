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

///|
test "logical and/or operators alongside unification and disjunction" {
  let kinds = token_kinds("a && b || c & d | e _|_||a _||a")
  assert_eq(kinds, [
    @syntax.Ident("a"),
    @syntax.Land,
    @syntax.Ident("b"),
    @syntax.Lor,
    @syntax.Ident("c"),
    @syntax.And,
    @syntax.Ident("d"),
    @syntax.Or,
    @syntax.Ident("e"),
    @syntax.Bottom,
    @syntax.Lor,
    @syntax.Ident("a"),
    @syntax.Ident("_"),
    @syntax.Lor,
    @syntax.Ident("a"),
    @syntax.Eof,
  ])
}

///|
test "attributes with balanced delimiters, strings, raw strings, and urls" {
  let src =
    #|@json(name,omitempty)
    #|@if(prod)
    #|@empty()
    #|@_priv(x=1)
    #|@go(MyType,type=map[string]struct{a (int)})
    #|@tag("hello (world)", "escaped \" ) quote", 'raw ) bytes', #"raw " ) string"#)
    #|@url(https://example.com/a/b)
  let kinds = token_kinds(src)
  assert_eq(kinds, [
    @syntax.Attribute("json", "name,omitempty"),
    @syntax.Attribute("if", "prod"),
    @syntax.Attribute("empty", ""),
    @syntax.Attribute("_priv", "x=1"),
    @syntax.Attribute("go", "MyType,type=map[string]struct{a (int)}"),
    @syntax.Attribute(
      "tag", "\"hello (world)\", \"escaped \\\" ) quote\", 'raw ) bytes', #\"raw \" ) string\"#",
    ),
    @syntax.Attribute("url", "https://example.com/a/b"),
    @syntax.Eof,
  ])
}

///|
test "attribute multiline body and exact span" {
  let src = "x: 1 @doc(\"\"\"\n  a)b\n  \"\"\")"
  match @syntax.tokenize(src) {
    Ok(tokens) => {
      assert_eq(
        tokens[3].kind,
        @syntax.Attribute("doc", "\"\"\"\n  a)b\n  \"\"\""),
      )
      assert_eq(tokens[3].lexeme, "@doc(\"\"\"\n  a)b\n  \"\"\")")
      assert_eq(tokens[3].span.start, { offset: 5, line: 1, column: 6, })
      assert_eq(tokens[3].span.end, { offset: 26, line: 3, column: 7, })
    }
    Err(_) => fail("unexpected lex error")
  }
}

///|
test "attribute diagnostics preserve bare @ error and report unterminated" {
  for bare in ["@", "@ ", "@foo", "@foo (bar)", "@123(a)"] {
    match @syntax.tokenize(bare) {
      Ok(_) => fail("expected UnexpectedChar('@') for `\{bare}`")
      Err(err) => {
        assert_eq(err.kind, @syntax.UnexpectedChar('@'))
        assert_eq(err.span.start, { offset: 0, line: 1, column: 1, })
        assert_eq(err.span.end, { offset: 1, line: 1, column: 2, })
      }
    }
  }
  for
    bad in [
      "@foo(bar", "@foo([a)", "@foo(a])", "@foo({[}])", "@foo(\"unterminated)", "@foo('unterminated)",
      "@foo(#\"unterminated)",
    ] {
    match @syntax.tokenize(bad) {
      Ok(_) => fail("expected UnterminatedAttribute for `\{bad}`")
      Err(err) => assert_eq(err.kind, @syntax.UnterminatedAttribute)
    }
  }
}

///|
test "multiline strings strip closing indentation and handle blank lines and escapes" {
  let src1 =
    #|"""
    #|  hello
    #|    indented
    #|
    #|  world
    #|  """
  assert_eq(token_kinds(src1), [
    @syntax.StringLit("hello\n  indented\n\nworld"),
    @syntax.Eof,
  ])

  let tab_src = "\"\"\"\n\tline1\n\t\tline2\n\t\"\"\""
  assert_eq(token_kinds(tab_src), [
    @syntax.StringLit("line1\n\tline2"),
    @syntax.Eof,
  ])

  let empty1 = "\"\"\"\n\"\"\""
  assert_eq(token_kinds(empty1), [@syntax.StringLit(""), @syntax.Eof])

  let empty2 = "\"\"\"\n  \"\"\""
  assert_eq(token_kinds(empty2), [@syntax.StringLit(""), @syntax.Eof])

  let trailing_blank = "\"\"\"\n  a\n\n  \"\"\""
  assert_eq(token_kinds(trailing_blank), [@syntax.StringLit("a\n"), @syntax.Eof])

  let crlf = "\"\"\"\r\n  a\r\n  b\r\n  \"\"\""
  assert_eq(token_kinds(crlf), [@syntax.StringLit("a\nb"), @syntax.Eof])

  let escaped_nl_at_end = "\"\"\"\n  a\\n\n  \"\"\""
  assert_eq(token_kinds(escaped_nl_at_end), [
    @syntax.StringLit("a\n"),
    @syntax.Eof,
  ])

  let line_cont = "\"\"\"\n  hello \\\n  world\n  \"\"\""
  assert_eq(token_kinds(line_cont), [
    @syntax.StringLit("hello world"),
    @syntax.Eof,
  ])

  let embedded_quotes = "\"\"\"\n  \"one\" \"\"two\"\" \\\"\\\"\\\"\n  \"\"\""
  assert_eq(token_kinds(embedded_quotes), [
    @syntax.StringLit("\"one\" \"\"two\"\" \"\"\""),
    @syntax.Eof,
  ])
}

///|
test "multiline string errors: missing newline, bad indent, mid-line close, unterminated" {
  for
    bad in [
      "\"\"\"hello\"\"\"", "\"\"\"  \n  a\n  \"\"\"", "\"\"\"\n  a\n b\n  \"\"\"",
      "\"\"\"\n  a\n\t\"\"\"", "\"\"\"\n  a\n \n  \"\"\"", "\"\"\"\n  hello \"\"\"",
      "\"\"\"\n  hello \\\n  \"\"\"",
    ] {
    match @syntax.tokenize(bad) {
      Ok(_) => fail("expected InvalidMultilineString for `\{bad}`")
      Err(err) => assert_true(err.kind is @syntax.InvalidMultilineString(_))
    }
  }
  for unterm in ["\"\"\"", "\"\"\"\n  hello"] {
    match @syntax.tokenize(unterm) {
      Ok(_) => fail("expected UnterminatedString for `\{unterm}`")
      Err(err) => assert_eq(err.kind, @syntax.UnterminatedString)
    }
  }
}

///|
test "raw strings and multiline raw strings with hash delimiters" {
  let kinds = token_kinds(
    "#\"hello\\nworld\"# #\"say \"hi\"!\"# #\"a\\\"# #\"\"# #\"a\\#nb\\#tc\"# ##\"a \"# b \\#n c \\##n d\"##",
  )
  assert_eq(kinds, [
    @syntax.StringLit("hello\\nworld"),
    @syntax.StringLit("say \"hi\"!"),
    @syntax.StringLit("a\\"),
    @syntax.StringLit(""),
    @syntax.StringLit("a\nb\tc"),
    @syntax.StringLit("a \"# b \\#n c \n d"),
    @syntax.Eof,
  ])

  let ml_raw1 = "#\"\"\"\n  \"\"\"\n  \\n \\#n\n  \"\"\"#"
  assert_eq(token_kinds(ml_raw1), [
    @syntax.StringLit("\"\"\"\n\\n \n"),
    @syntax.Eof,
  ])

  let ml_raw2 = "##\"\"\"\n  \"\"\"#\n  \\#(x) \\##t\n  \"\"\"##"
  assert_eq(token_kinds(ml_raw2), [
    @syntax.StringLit("\"\"\"#\n\\#(x) \t"),
    @syntax.Eof,
  ])

  // Bare `#`, `##`, `##foo` remain UnexpectedChar('#')
  for bad in ["#", "##", "##foo", "#123"] {
    match @syntax.tokenize(bad) {
      Ok(_) => fail("expected UnexpectedChar('#') for `\{bad}`")
      Err(err) => assert_eq(err.kind, @syntax.UnexpectedChar('#'))
    }
  }
}

///|
test "byte literals: single-line, multiline, raw, utf-8, hex, and octal escapes" {
  let kinds = token_kinds(
    "'' 'hello' 'a\\'b\\\\c\\/d\\a\\b\\f\\n\\r\\t\\v' '\\x00\\x7f\\x80\\xff' '\\000\\012\\101\\377'",
  )
  assert_eq(kinds, [
    @syntax.BytesLit(b""),
    @syntax.BytesLit(b"hello"),
    @syntax.BytesLit(b"a'b\\c/d\x07\x08\x0c\n\r\t\x0b"),
    @syntax.BytesLit(b"\x00\x7f\x80\xff"),
    @syntax.BytesLit(b"\x00\x0a\x41\xff"),
    @syntax.Eof,
  ])

  // UTF-8 encoding of literal chars and unicode escapes vs raw \x byte
  let utf8_kinds = token_kinds("'é' '\\u00E9' '\\xE9' '\\U0001F600' '中'")
  assert_eq(utf8_kinds, [
    @syntax.BytesLit(b"\xc3\xa9"),
    @syntax.BytesLit(b"\xc3\xa9"),
    @syntax.BytesLit(b"\xe9"),
    @syntax.BytesLit(b"\xf0\x9f\x98\x80"),
    @syntax.BytesLit(b"\xe4\xb8\xad"),
    @syntax.Eof,
  ])

  // Multiline and raw bytes literals
  let ml_bytes = "'''\n  hello \\x21\n  world\n  '''"
  assert_eq(token_kinds(ml_bytes), [
    @syntax.BytesLit(b"hello !\nworld"),
    @syntax.Eof,
  ])

  let raw_bytes = "#'\\x41 \\#x42 \\#103'#"
  assert_eq(token_kinds(raw_bytes), [
    @syntax.BytesLit(b"\\x41 B C"),
    @syntax.Eof,
  ])

  let ml_raw_bytes = "##'''\n  '''#\n  \\x41 \\##x42\n  '''##"
  assert_eq(token_kinds(ml_raw_bytes), [
    @syntax.BytesLit(b"'''#\n\\x41 B"),
    @syntax.Eof,
  ])
}

///|
test "complete unicode escape decoding and escape error diagnostics" {
  let kinds = token_kinds(
    "\"\\a\\b\\f\\n\\r\\t\\v\\u0000\\u0041\\u4e2d\\U0001F600\\U0010FFFF\"",
  )
  assert_eq(kinds, [
    @syntax.StringLit("\u{07}\u{08}\u{0c}\n\r\t\u{0b}\u{00}A中😀\u{10FFFF}"),
    @syntax.Eof,
  ])

  // Invalid unicode escapes: surrogates, out of range (incl. 32-bit overflow), incomplete, bad hex
  for
    bad in [
      "\"\\uD800\"", "\"\\uDFFF\"", "\"\\U0000D800\"", "\"\\U0000DFFF\"", "\"\\U00110000\"",
      "\"\\UFFFFFFFF\"", "\"\\U80000000\"", "\"\\u12\"", "\"\\u123G\"", "\"\\U0001\"",
      "\"\\U0001F60G\"",
    ] {
    match @syntax.tokenize(bad) {
      Ok(_) => fail("expected InvalidEscapeSequence for `\{bad}`")
      Err(err) => assert_true(err.kind is @syntax.InvalidEscapeSequence(_))
    }
  }

  // Byte-only escapes are rejected in strings
  for bad_str in ["\"\\x41\"", "\"\\000\"", "\"\\'\"", "'\\\"'"] {
    match @syntax.tokenize(bad_str) {
      Ok(_) => fail("expected InvalidEscape for `\{bad_str}`")
      Err(err) => assert_true(err.kind is @syntax.InvalidEscape(_))
    }
  }

  // Invalid byte escapes: incomplete/bad \x, incomplete/bad/overflow octal
  for
    bad_bytes in [
      "'\\x1'", "'\\xGG'", "'\\12'", "'\\128'", "'\\400'", "'\\777'",
    ] {
    match @syntax.tokenize(bad_bytes) {
      Ok(_) => fail("expected InvalidEscapeSequence for `\{bad_bytes}`")
      Err(err) => assert_true(err.kind is @syntax.InvalidEscapeSequence(_))
    }
  }

  // Unterminated byte literals
  for bad_unterm in ["'abc", "'abc\n", "'''\n  abc"] {
    match @syntax.tokenize(bad_unterm) {
      Ok(_) => fail("expected UnterminatedBytes for `\{bad_unterm}`")
      Err(err) => assert_eq(err.kind, @syntax.UnterminatedBytes)
    }
  }
}

///|
test "string and bytes interpolation including arbitrary nesting and raw forms" {
  // Simple & multi-part string interpolation
  assert_eq(token_kinds("\"hello \\(name)!\""), [
    @syntax.StringInterpStart("hello "),
    @syntax.Ident("name"),
    @syntax.StringInterpEnd("!"),
    @syntax.Eof,
  ])

  assert_eq(token_kinds("\"a \\(x) b \\(y) c\""), [
    @syntax.StringInterpStart("a "),
    @syntax.Ident("x"),
    @syntax.StringInterpMid(" b "),
    @syntax.Ident("y"),
    @syntax.StringInterpEnd(" c"),
    @syntax.Eof,
  ])

  // Nested parentheses inside interpolation
  assert_eq(token_kinds("\"val=\\(f(x, (y + 1)))\""), [
    @syntax.StringInterpStart("val="),
    @syntax.Ident("f"),
    @syntax.LParen,
    @syntax.Ident("x"),
    @syntax.Comma,
    @syntax.LParen,
    @syntax.Ident("y"),
    @syntax.Plus,
    @syntax.IntLit("1"),
    @syntax.RParen,
    @syntax.RParen,
    @syntax.StringInterpEnd(""),
    @syntax.Eof,
  ])

  // Arbitrary nested string interpolation
  assert_eq(token_kinds("\"a \\(\"b \\(c)\") d\""), [
    @syntax.StringInterpStart("a "),
    @syntax.StringInterpStart("b "),
    @syntax.Ident("c"),
    @syntax.StringInterpEnd(""),
    @syntax.StringInterpEnd(" d"),
    @syntax.Eof,
  ])

  // Non-interpolated string containing ')' inside interpolation
  assert_eq(token_kinds("\"a \\(\"hello ) world\") b\""), [
    @syntax.StringInterpStart("a "),
    @syntax.StringLit("hello ) world"),
    @syntax.StringInterpEnd(" b"),
    @syntax.Eof,
  ])

  // Raw string interpolation requires matching `#` count
  assert_eq(token_kinds("#\"a \\(lit) \\#(x) b\"#"), [
    @syntax.StringInterpStart("a \\(lit) "),
    @syntax.Ident("x"),
    @syntax.StringInterpEnd(" b"),
    @syntax.Eof,
  ])

  assert_eq(token_kinds("##\"a \\#(lit) \\##(x) b\"##"), [
    @syntax.StringInterpStart("a \\#(lit) "),
    @syntax.Ident("x"),
    @syntax.StringInterpEnd(" b"),
    @syntax.Eof,
  ])

  // Bytes interpolation & mixed nesting
  assert_eq(token_kinds("'a \\(x) b \\(y) c'"), [
    @syntax.BytesInterpStart(b"a "),
    @syntax.Ident("x"),
    @syntax.BytesInterpMid(b" b "),
    @syntax.Ident("y"),
    @syntax.BytesInterpEnd(b" c"),
    @syntax.Eof,
  ])

  assert_eq(token_kinds("#'\\x41 \\#(x) \\#x42'#"), [
    @syntax.BytesInterpStart(b"\\x41 "),
    @syntax.Ident("x"),
    @syntax.BytesInterpEnd(b" B"),
    @syntax.Eof,
  ])

  assert_eq(token_kinds("'\\(\"a \\(x)\")'"), [
    @syntax.BytesInterpStart(b""),
    @syntax.StringInterpStart("a "),
    @syntax.Ident("x"),
    @syntax.StringInterpEnd(""),
    @syntax.BytesInterpEnd(b""),
    @syntax.Eof,
  ])
}

///|
test "multiline string and bytes interpolation with indentation stripping" {
  let ml_interp =
    #|"""
    #|  hello \(name)
    #|  count: \(n + 1)
    #|  """
  assert_eq(token_kinds(ml_interp), [
    @syntax.StringInterpStart("hello "),
    @syntax.Ident("name"),
    @syntax.StringInterpMid("\ncount: "),
    @syntax.Ident("n"),
    @syntax.Plus,
    @syntax.IntLit("1"),
    @syntax.StringInterpEnd(""),
    @syntax.Eof,
  ])

  // Nested multiline interpolation inside multiline interpolation
  let nested_ml =
    #|"""
    #|  outer \(
    #|    """
    #|      inner \(x)
    #|      """
    #|  ) end
    #|  """
  assert_eq(token_kinds(nested_ml), [
    @syntax.StringInterpStart("outer "),
    @syntax.StringInterpStart("inner "),
    @syntax.Ident("x"),
    @syntax.StringInterpEnd(""),
    @syntax.StringInterpEnd(" end"),
    @syntax.Eof,
  ])

  // Multiline raw string interpolation
  let raw_ml = "#\"\"\"\n  \\(lit) \\#(x)\n  \\n\n  \"\"\"#"
  assert_eq(token_kinds(raw_ml), [
    @syntax.StringInterpStart("\\(lit) "),
    @syntax.Ident("x"),
    @syntax.StringInterpEnd("\n\\n"),
    @syntax.Eof,
  ])

  // Multiline bytes interpolation
  let bytes_ml = "'''\n  a \\(x)\n  \\x42\n  '''"
  assert_eq(token_kinds(bytes_ml), [
    @syntax.BytesInterpStart(b"a "),
    @syntax.Ident("x"),
    @syntax.BytesInterpEnd(b"\nB"),
    @syntax.Eof,
  ])

  // Unterminated interpolations
  match @syntax.tokenize("\"hello \\(x") {
    Ok(_) => fail("expected UnterminatedString")
    Err(err) => assert_eq(err.kind, @syntax.UnterminatedString)
  }
  match @syntax.tokenize("\"hello \\((x)") {
    Ok(_) => fail("expected UnterminatedString")
    Err(err) => assert_eq(err.kind, @syntax.UnterminatedString)
  }
  match @syntax.tokenize("'hello \\(x") {
    Ok(_) => fail("expected UnterminatedBytes")
    Err(err) => assert_eq(err.kind, @syntax.UnterminatedBytes)
  }
}

///|
test "SI and IEC number multipliers and malformed multiplier rejection" {
  let kinds = token_kinds(
    "1K 1Ki 2M 256Mi 3G 4Gi 5T 6Ti 7P 8Pi 1.5M 1.5Mi .5K .5Ki 1_000Ki 1_000.25Gi 0K 1e5 2.5e-3 .5e2",
  )
  assert_eq(kinds, [
    @syntax.IntLit("1K"),
    @syntax.IntLit("1Ki"),
    @syntax.IntLit("2M"),
    @syntax.IntLit("256Mi"),
    @syntax.IntLit("3G"),
    @syntax.IntLit("4Gi"),
    @syntax.IntLit("5T"),
    @syntax.IntLit("6Ti"),
    @syntax.IntLit("7P"),
    @syntax.IntLit("8Pi"),
    @syntax.IntLit("1.5M"),
    @syntax.IntLit("1.5Mi"),
    @syntax.IntLit(".5K"),
    @syntax.IntLit(".5Ki"),
    @syntax.IntLit("1_000Ki"),
    @syntax.IntLit("1_000.25Gi"),
    @syntax.IntLit("0K"),
    @syntax.FloatLit("1e5"),
    @syntax.FloatLit("2.5e-3"),
    @syntax.FloatLit(".5e2"),
    @syntax.Eof,
  ])

  // Multipliers immediately followed by operators or delimiters
  assert_eq(token_kinds("[1K+2Mi, .5G]"), [
    @syntax.LBracket,
    @syntax.IntLit("1K"),
    @syntax.Plus,
    @syntax.IntLit("2Mi"),
    @syntax.Comma,
    @syntax.IntLit(".5G"),
    @syntax.RBracket,
    @syntax.Eof,
  ])

  // Invalid multiplier and numeric suffix combinations
  for
    bad in [
      "1k", "1m", "1g", "1t", "1p", "1ki", "1i", "1KB", "1KiB", "1MiB", "1Kii", "1KK",
      "1KM", "1e5K", "2.5e-3Mi", ".5e2G", "1Ke5", "1KiE2", "0x10K", "0o7K", "0b10Mi",
      "0o78", "0b102", "0x1G", "1_K", "1_000_Ki", ".5_K", "123foo",
    ] {
    match @syntax.tokenize(bad) {
      Ok(_) => fail("expected InvalidNumber for `\{bad}`")
      Err(err) => assert_true(err.kind is @syntax.InvalidNumber(_))
    }
  }
}

///|
test "line spans remain accurate without injecting synthetic commas" {
  let src =
    #|a: "hello \(
    #|  x
    #|) world"
    #|b: """
    #|  multi
    #|  """
    #|c: 1Ki
  match @syntax.tokenize(src) {
    Ok(tokens) => {
      // No synthetic commas anywhere
      for tok in tokens {
        assert_true(tok.kind != @syntax.Comma)
      }
      // `StringInterpStart` on line 1, `x` on line 2, `StringInterpEnd` on line 3
      assert_eq(tokens[2].kind, @syntax.StringInterpStart("hello "))
      assert_eq(tokens[2].span.start.line, 1)
      assert_eq(tokens[2].span.end.line, 1)
      assert_eq(tokens[3].kind, @syntax.Ident("x"))
      assert_eq(tokens[3].span.start.line, 2)
      assert_eq(tokens[4].kind, @syntax.StringInterpEnd(" world"))
      assert_eq(tokens[4].span.start.line, 3)
      assert_eq(tokens[4].span.end.line, 3)
      // `b` starts on line 4 (> previous end.line 3)
      assert_eq(tokens[5].kind, @syntax.Ident("b"))
      assert_eq(tokens[5].span.start.line, 4)
      // Multiline string spans lines 4..6
      assert_eq(tokens[7].kind, @syntax.StringLit("multi"))
      assert_eq(tokens[7].span.start.line, 4)
      assert_eq(tokens[7].span.end.line, 6)
      // `c` starts on line 7 (> previous end.line 6)
      assert_eq(tokens[8].kind, @syntax.Ident("c"))
      assert_eq(tokens[8].span.start.line, 7)
      assert_eq(tokens[10].kind, @syntax.IntLit("1Ki"))
    }
    Err(_) => fail("unexpected lex error")
  }
}

///|
test "adversarial edge cases: raw escapes, multiline comments/attrs in interp, UTF-8 spans" {
  // Raw string literal backslash before interpolation and escaped backslash before paren
  assert_eq(token_kinds("#\"a\\\\#(x)\"#"), [
    @syntax.StringInterpStart("a\\"),
    @syntax.Ident("x"),
    @syntax.StringInterpEnd(""),
    @syntax.Eof,
  ])
  assert_eq(token_kinds("#\"a\\#\\(x)\"#"), [
    @syntax.StringLit("a\\(x)"),
    @syntax.Eof,
  ])
  assert_eq(token_kinds("\"a\\\\(x)\""), [
    @syntax.StringLit("a\\(x)"),
    @syntax.Eof,
  ])

  // Raw string escape error vs literal backslash
  assert_eq(token_kinds("#\"a\\q\"#"), [@syntax.StringLit("a\\q"), @syntax.Eof])
  match @syntax.tokenize("#\"a\\#q\"#") {
    Ok(_) => fail("expected InvalidEscape('q')")
    Err(err) => assert_eq(err.kind, @syntax.InvalidEscape('q'))
  }
  match @syntax.tokenize("#\"a\\##n\"#") {
    Ok(_) => fail("expected InvalidEscape('#')")
    Err(err) => assert_eq(err.kind, @syntax.InvalidEscape('#'))
  }

  // Raw string inside attribute with trailing backslash and escaped quote
  assert_eq(token_kinds("@raw(#\"a \\\"#) @raw2(#\"a \\#\" ) b\"#)"), [
    @syntax.Attribute("raw", "#\"a \\\"#"),
    @syntax.Attribute("raw2", "#\"a \\#\" ) b\"#"),
    @syntax.Eof,
  ])

  // Multiline string with comment containing `)` and `"""` plus URL attribute inside interpolation
  let tricky_ml =
    #|"""
    #|  val: \(
    #|    {
    #|      // comment with ) and """
    #|      a: 1 @url(https://example.com/a)
    #|    }
    #|  ) suffix
    #|  """
  assert_eq(token_kinds(tricky_ml), [
    @syntax.StringInterpStart("val: "),
    @syntax.LBrace,
    @syntax.Ident("a"),
    @syntax.Colon,
    @syntax.IntLit("1"),
    @syntax.Attribute("url", "https://example.com/a"),
    @syntax.RBrace,
    @syntax.StringInterpEnd(" suffix"),
    @syntax.Eof,
  ])

  // Indentation error after interpolation in multiline string
  let bad_ml_after_interp = "\"\"\"\n  hello \\(x)\n bad\n  \"\"\""
  match @syntax.tokenize(bad_ml_after_interp) {
    Ok(_) => fail("expected InvalidMultilineString")
    Err(err) => {
      assert_true(err.kind is @syntax.InvalidMultilineString(_))
      assert_eq(err.span.start.line, 3)
    }
  }

  // Exact UTF-8 byte offsets across multi-byte string, bytes, and attribute tokens
  match @syntax.tokenize("\"中\" + '😀' + @tag(\"é\")") {
    Ok(tokens) => {
      // `"中"` = 1 + 3 + 1 = 5 bytes
      assert_eq(tokens[0].kind, @syntax.StringLit("中"))
      assert_eq(tokens[0].span.start, { offset: 0, line: 1, column: 1, })
      assert_eq(tokens[0].span.end, { offset: 5, line: 1, column: 4, })
      // `'😀'` starts at offset 8, length 1 + 4 + 1 = 6 bytes -> end 14
      assert_eq(tokens[2].kind, @syntax.BytesLit(b"\xf0\x9f\x98\x80"))
      assert_eq(tokens[2].span.start, { offset: 8, line: 1, column: 7, })
      assert_eq(tokens[2].span.end, { offset: 14, line: 1, column: 10, })
      // `@tag("é")` starts at offset 17, length 5 + 1 + 2 + 1 + 1 = 10 bytes -> end 27
      assert_eq(tokens[4].kind, @syntax.Attribute("tag", "\"é\""))
      assert_eq(tokens[4].span.start, { offset: 17, line: 1, column: 13, })
      assert_eq(tokens[4].span.end, { offset: 27, line: 1, column: 22, })
    }
    Err(_) => fail("unexpected lex error")
  }
}

///|
test "multiline interpolation prescan handles attribute strings with escapes and triple quotes" {
  let attr_interp_escape =
    #|"""
    #|  val: \(
    #|    {
    #|      x: 1 @tag("a \( b")
    #|    }
    #|  )
    #|  """
  assert_eq(token_kinds(attr_interp_escape), [
    @syntax.StringInterpStart("val: "),
    @syntax.LBrace,
    @syntax.Ident("x"),
    @syntax.Colon,
    @syntax.IntLit("1"),
    @syntax.Attribute("tag", "\"a \\( b\""),
    @syntax.RBrace,
    @syntax.StringInterpEnd(""),
    @syntax.Eof,
  ])

  let attr_triple_no_nl =
    #|"""
    #|  val: \(
    #|    {
    #|      x: 1 @doc("""a)b""")
    #|    }
    #|  )
    #|  """
  assert_eq(token_kinds(attr_triple_no_nl), [
    @syntax.StringInterpStart("val: "),
    @syntax.LBrace,
    @syntax.Ident("x"),
    @syntax.Colon,
    @syntax.IntLit("1"),
    @syntax.Attribute("doc", "\"\"\"a)b\"\"\""),
    @syntax.RBrace,
    @syntax.StringInterpEnd(""),
    @syntax.Eof,
  ])

  let attr_raw_interp_escape =
    #|"""
    #|  val: \(
    #|    {
    #|      x: 1 @tag(#"a \#( b"#) @doc(#"""a)b"""#) @raw('c \( d')
    #|    }
    #|  )
    #|  """
  assert_eq(token_kinds(attr_raw_interp_escape), [
    @syntax.StringInterpStart("val: "),
    @syntax.LBrace,
    @syntax.Ident("x"),
    @syntax.Colon,
    @syntax.IntLit("1"),
    @syntax.Attribute("tag", "#\"a \\#( b\"#"),
    @syntax.Attribute("doc", "#\"\"\"a)b\"\"\"#"),
    @syntax.Attribute("raw", "'c \\( d'"),
    @syntax.RBrace,
    @syntax.StringInterpEnd(""),
    @syntax.Eof,
  ])
}

///|
test "trailing-dot floats and leading-zero decimal integer rejection" {
  let valid_nums = token_kinds(
    "0 0. 1. 1_000. 1.e5 1.E-2 0.e+0 0.5 0e5 0K 0Ki 0.5M 0x00 0o07 0b01",
  )
  assert_eq(valid_nums, [
    @syntax.IntLit("0"),
    @syntax.FloatLit("0."),
    @syntax.FloatLit("1."),
    @syntax.FloatLit("1_000."),
    @syntax.FloatLit("1.e5"),
    @syntax.FloatLit("1.E-2"),
    @syntax.FloatLit("0.e+0"),
    @syntax.FloatLit("0.5"),
    @syntax.FloatLit("0e5"),
    @syntax.IntLit("0K"),
    @syntax.IntLit("0Ki"),
    @syntax.IntLit("0.5M"),
    @syntax.IntLit("0x00"),
    @syntax.IntLit("0o07"),
    @syntax.IntLit("0b01"),
    @syntax.Eof,
  ])

  // Trailing-dot floats next to operators/delimiters, while `...` / `..` stays separate
  assert_eq(token_kinds("[0., 1.+2.] 1... 0... 1..2"), [
    @syntax.LBracket,
    @syntax.FloatLit("0."),
    @syntax.Comma,
    @syntax.FloatLit("1."),
    @syntax.Plus,
    @syntax.FloatLit("2."),
    @syntax.RBracket,
    @syntax.IntLit("1"),
    @syntax.Ellipsis,
    @syntax.IntLit("0"),
    @syntax.Ellipsis,
    @syntax.IntLit("1"),
    @syntax.Dot,
    @syntax.FloatLit(".2"),
    @syntax.Eof,
  ])

  // Reject trailing-dot with multiplier/ident and reject leading-zero decimal integers
  for
    bad in [
      "1.K", "1.Ki", "0.M", "1.foo", "1._5", "1.e", "1.e+", "1.e5K", "00", "01",
      "0123", "0_1", "0_0", "01_2",
    ] {
    match @syntax.tokenize(bad) {
      Ok(_) => fail("expected InvalidNumber for `\{bad}`")
      Err(err) => assert_true(err.kind is @syntax.InvalidNumber(_))
    }
  }
}
