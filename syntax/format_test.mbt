///|
fn dummy_span() -> @syntax.Span {
  let pos : @syntax.Position = { offset: 0, line: 1, column: 1, }
  { start: pos, end: pos, }
}

///|
fn span_at(line : Int32, column : Int32) -> @syntax.Span {
  let start : @syntax.Position = { offset: 0, line, column, }
  let end : @syntax.Position = { offset: 1, line, column: column + 1, }
  { start, end, }
}

///|
fn id(name : String) -> @syntax.Expr {
  @syntax.Expr::Ident(name, Regular, dummy_span())
}

///|
fn int_lit(raw : String) -> @syntax.Expr {
  @syntax.Expr::Int(raw, dummy_span())
}

///|
fn fl_ident(
  name : String,
  kind~ : @syntax.IdentKind = Regular,
  alias_name~ : String? = None,
  constraint~ : @syntax.FieldConstraint = Normal,
) -> @syntax.FieldLabel {
  let s = dummy_span()
  {
    alias_name,
    label: @syntax.Label::Ident(name, kind, s),
    constraint,
    span: s,
  }
}

///|
test "formats primitive literals, identifiers, top, and bottom" {
  let s = dummy_span()
  assert_eq(@syntax.format_expr(@syntax.Expr::Null(s)), "null")
  assert_eq(@syntax.format_expr(@syntax.Expr::Bool(true, s)), "true")
  assert_eq(@syntax.format_expr(@syntax.Expr::Bool(false, s)), "false")
  assert_eq(@syntax.format_expr(@syntax.Expr::Int("256Mi", s)), "256Mi")
  assert_eq(@syntax.format_expr(@syntax.Expr::Float("2.5e-3", s)), "2.5e-3")
  assert_eq(@syntax.format_expr(@syntax.Expr::Bottom(s)), "_|_")
  assert_eq(@syntax.format_expr(@syntax.Expr::Ident("_", Regular, s)), "_")
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Ident("#Server", Def, s)),
    "#Server",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Ident("Server", Def, s)),
    "#Server",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Ident("_secret", Hidden, s)),
    "_secret",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Ident("secret", Hidden, s)),
    "_secret",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Ident("_#Private", HiddenDef, s)),
    "_#Private",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Ident("Private", HiddenDef, s)),
    "_#Private",
  )
}

///|
test "escapes strings including control chars and literal interpolation markers" {
  let s = dummy_span()
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::String("a\nb\rc\td\"e\\f\u{07}\u{08}\u{0c}\u{0b}'ok'", s),
    ),
    "\"a\\nb\\rc\\td\\\"e\\\\f\\a\\b\\f\\v'ok'\"",
  )
  // Control characters not covered by short escapes use \uXXXX
  assert_eq(
    @syntax.format_expr(@syntax.Expr::String("\u{00}\u{1b}\u{7f}中文", s)),
    "\"\\u0000\\u001b\\u007f中文\"",
  )
  // Literal `\(x)` in a plain string MUST escape `\` so re-parsing never interpolates
  assert_eq(
    @syntax.format_expr(@syntax.Expr::String("literal \\(not_interp)", s)),
    "\"literal \\\\(not_interp)\"",
  )
}

///|
test "escapes bytes literals including non-printable, non-ASCII, and literal interpolation" {
  let s = dummy_span()
  let raw = Bytes::from_array([
    b'h', b'i', b'\n', b'\t', b'\'', b'"', b'\\', b'(', b'x', b')', 0x00, 0x1b, 0x7f,
    0x80, 0xff,
  ])
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Bytes(raw, s)),
    "'hi\\n\\t\\'\"\\\\(x)\\x00\\x1b\\x7f\\x80\\xff'",
  )
  let controls = Bytes::from_array([0x07, 0x08, 0x0b, 0x0c, 0x0d])
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Bytes(controls, s)),
    "'\\a\\b\\v\\f\\r'",
  )
}

///|
test "formats string and bytes interpolation with safe literal chunks and nesting" {
  let s = dummy_span()
  let nested = @syntax.Expr::StringInterp(
    [
      @syntax.StringInterpPart::Text("inner "),
      @syntax.StringInterpPart::Expr(id("c")),
    ],
    s,
  )
  let outer = @syntax.Expr::StringInterp(
    [
      @syntax.StringInterpPart::Text("raw \\( "),
      @syntax.StringInterpPart::Expr(nested),
      @syntax.StringInterpPart::Text(" + "),
      @syntax.StringInterpPart::Expr(
        @syntax.Expr::Binary(@syntax.BinaryOp::Add, id("a"), id("b"), s),
      ),
    ],
    s,
  )
  assert_eq(
    @syntax.format_expr(outer),
    "\"raw \\\\( \\(\"inner \\(c)\") + \\(a + b)\"",
  )
  let binterp = @syntax.Expr::BytesInterp(
    [
      @syntax.BytesInterpPart::BytesChunk(
        Bytes::from_array([b'\\', b'(', 0xff, b':']),
      ),
      @syntax.BytesInterpPart::Expr(id("v")),
      @syntax.BytesInterpPart::BytesChunk(Bytes::from_array([b'!'])),
    ],
    s,
  )
  assert_eq(@syntax.format_expr(binterp), "'\\\\(\\xff:\\(v)!'")
}

///|
test "formats all unary operators and avoids token merging" {
  let s = dummy_span()
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Unary(@syntax.UnaryOp::Plus, id("x"), s)),
    "+x",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Unary(@syntax.UnaryOp::Minus, id("x"), s)),
    "-x",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Unary(@syntax.UnaryOp::Not, id("x"), s)),
    "!x",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(@syntax.UnaryOp::Default, int_lit("1"), s),
    ),
    "*1",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(@syntax.UnaryOp::Lt, int_lit("10"), s),
    ),
    "<10",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(@syntax.UnaryOp::Le, int_lit("10"), s),
    ),
    "<=10",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(@syntax.UnaryOp::Gt, int_lit("0"), s),
    ),
    ">0",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(@syntax.UnaryOp::Ge, int_lit("1"), s),
    ),
    ">=1",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(@syntax.UnaryOp::Neq, @syntax.Expr::Null(s), s),
    ),
    "!=null",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(
        @syntax.UnaryOp::Match,
        @syntax.Expr::String("^a$", s),
        s,
      ),
    ),
    "=~\"^a$\"",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(
        @syntax.UnaryOp::NotMatch,
        @syntax.Expr::String("bad", s),
        s,
      ),
    ),
    "!~\"bad\"",
  )
  // Idiomatic nested unary without parens
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(
        @syntax.UnaryOp::Default,
        @syntax.Expr::Unary(@syntax.UnaryOp::Minus, int_lit("1"), s),
        s,
      ),
    ),
    "*-1",
  )
  // Unary over binary requires parens
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(
        @syntax.UnaryOp::Minus,
        @syntax.Expr::Binary(@syntax.BinaryOp::Add, id("a"), id("b"), s),
        s,
      ),
    ),
    "-(a + b)",
  )
  // Prevent `!` + `=~` merging into `!=~`, and `-` + `-` readability
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(
        @syntax.UnaryOp::Not,
        @syntax.Expr::Unary(
          @syntax.UnaryOp::Match,
          @syntax.Expr::String("x", s),
          s,
        ),
        s,
      ),
    ),
    "!(=~\"x\")",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Unary(
        @syntax.UnaryOp::Minus,
        @syntax.Expr::Unary(@syntax.UnaryOp::Minus, id("x"), s),
        s,
      ),
    ),
    "-(-x)",
  )
}

///|
test "formats all binary operators with precedence-aware minimal parenthesization" {
  let s = dummy_span()
  let a = id("a")
  let b = id("b")
  let c = id("c")
  // Left-associative `(a + b) + c` omits redundant parens (both with and without Paren node)
  let left_add = @syntax.Expr::Binary(
    @syntax.BinaryOp::Add,
    @syntax.Expr::Binary(@syntax.BinaryOp::Add, a, b, s),
    c,
    s,
  )
  assert_eq(@syntax.format_expr(left_add), "a + b + c")
  let left_add_paren = @syntax.Expr::Binary(
    @syntax.BinaryOp::Add,
    @syntax.Expr::Paren(@syntax.Expr::Binary(@syntax.BinaryOp::Add, a, b, s), s),
    c,
    s,
  )
  assert_eq(@syntax.format_expr(left_add_paren), "a + b + c")
  // Right-nested `a - (b - c)` MUST keep parens
  let right_sub = @syntax.Expr::Binary(
    @syntax.BinaryOp::Sub,
    a,
    @syntax.Expr::Binary(@syntax.BinaryOp::Sub, b, c, s),
    s,
  )
  assert_eq(@syntax.format_expr(right_sub), "a - (b - c)")
  // Left-nested `(a - b) - c` omits parens
  let left_sub = @syntax.Expr::Binary(
    @syntax.BinaryOp::Sub,
    @syntax.Expr::Binary(@syntax.BinaryOp::Sub, a, b, s),
    c,
    s,
  )
  assert_eq(@syntax.format_expr(left_sub), "a - b - c")
  // Multiplicative vs additive
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Mul,
        @syntax.Expr::Binary(@syntax.BinaryOp::Add, a, b, s),
        c,
        s,
      ),
    ),
    "(a + b) * c",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Add,
        a,
        @syntax.Expr::Binary(@syntax.BinaryOp::Mul, b, c, s),
        s,
      ),
    ),
    "a + b * c",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::QuoSlash,
        a,
        @syntax.Expr::Binary(@syntax.BinaryOp::Mul, b, c, s),
        s,
      ),
    ),
    "a / (b * c)",
  )
  // Word multiplicative operators: div, mod, quo, rem
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Div,
        @syntax.Expr::Binary(@syntax.BinaryOp::Mod, a, b, s),
        @syntax.Expr::Binary(@syntax.BinaryOp::Quo, b, c, s),
        s,
      ),
    ),
    "a mod b div (b quo c)",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Binary(@syntax.BinaryOp::Rem, a, b, s)),
    "a rem b",
  )
  // CUE lattice precedence: `|` < `&` < `||` < `&&` < comparisons
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Or,
        a,
        @syntax.Expr::Binary(@syntax.BinaryOp::And, b, c, s),
        s,
      ),
    ),
    "a | b & c",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::And,
        @syntax.Expr::Binary(@syntax.BinaryOp::Or, a, b, s),
        c,
        s,
      ),
    ),
    "(a | b) & c",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Land,
        @syntax.Expr::Binary(@syntax.BinaryOp::Lor, a, b, s),
        c,
        s,
      ),
    ),
    "(a || b) && c",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::And,
        a,
        @syntax.Expr::Binary(@syntax.BinaryOp::Lor, b, c, s),
        s,
      ),
    ),
    "a & b || c",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Land,
        @syntax.Expr::Binary(@syntax.BinaryOp::And, a, b, s),
        c,
        s,
      ),
    ),
    "(a & b) && c",
  )
  // Comparisons
  let cmp_ops : Array[(@syntax.BinaryOp, String)] = [
    (@syntax.BinaryOp::Eq, "a == b"),
    (@syntax.BinaryOp::Neq, "a != b"),
    (@syntax.BinaryOp::Lt, "a < b"),
    (@syntax.BinaryOp::Le, "a <= b"),
    (@syntax.BinaryOp::Gt, "a > b"),
    (@syntax.BinaryOp::Ge, "a >= b"),
    (@syntax.BinaryOp::Match, "a =~ b"),
    (@syntax.BinaryOp::NotMatch, "a !~ b"),
  ]
  for pair in cmp_ops {
    let (op, expected) = pair
    assert_eq(@syntax.format_expr(@syntax.Expr::Binary(op, a, b, s)), expected)
  }
  // Default disjunction + unification bounds
  let port_expr = @syntax.Expr::Binary(
    @syntax.BinaryOp::And,
    @syntax.Expr::Binary(
      @syntax.BinaryOp::And,
      id("int"),
      @syntax.Expr::Unary(@syntax.UnaryOp::Ge, int_lit("1"), s),
      s,
    ),
    @syntax.Expr::Unary(@syntax.UnaryOp::Le, int_lit("65535"), s),
    s,
  )
  assert_eq(@syntax.format_expr(port_expr), "int & >=1 & <=65535")
}

///|
test "formats postfix expressions, slices, calls, and aliases" {
  let s = dummy_span()
  let a = id("a")
  let b = id("b")
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Selector(
        @syntax.Expr::Selector(a, @syntax.SelectorLabel::Ident("#Def", Def), s),
        @syntax.SelectorLabel::StringLit("k-v"),
        s,
      ),
    ),
    "a.#Def.\"k-v\"",
  )
  // Lower-precedence target in selector / index / call needs parens
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Selector(
        @syntax.Expr::Binary(@syntax.BinaryOp::And, a, b, s),
        @syntax.SelectorLabel::Ident("x", Regular),
        s,
      ),
    ),
    "(a & b).x",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Index(
        @syntax.Expr::Unary(@syntax.UnaryOp::Minus, a, s),
        int_lit("0"),
        s,
      ),
    ),
    "(-a)[0]",
  )
  assert_eq(@syntax.format_expr(@syntax.Expr::Slice(a, None, None, s)), "a[:]")
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Slice(a, Some(int_lit("1")), None, s)),
    "a[1:]",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Slice(a, None, Some(int_lit("4")), s)),
    "a[:4]",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Slice(a, Some(int_lit("1")), Some(int_lit("4")), s),
    ),
    "a[1:4]",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Call(
        @syntax.Expr::Selector(
          id("strings"),
          @syntax.SelectorLabel::Ident("Join", Regular),
          s,
        ),
        [id("parts"), @syntax.Expr::String(",", s)],
        s,
      ),
    ),
    "strings.Join(parts, \",\")",
  )
  // Aliases
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Alias(
        "X",
        @syntax.Expr::Binary(@syntax.BinaryOp::Add, a, b, s),
        s,
      ),
    ),
    "X=a + b",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Add,
        @syntax.Expr::Alias("X", a, s),
        b,
        s,
      ),
    ),
    "(X=a) + b",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Call(id("f"), [@syntax.Expr::Alias("X", a, s)], s),
    ),
    "f((X=a))",
  )
}

///|
test "formats lists with ellipses and list comprehensions" {
  let s = dummy_span()
  assert_eq(@syntax.format_expr(@syntax.Expr::List([], None, false, s)), "[]")
  assert_eq(@syntax.format_expr(@syntax.Expr::List([], None, true, s)), "[...]")
  assert_eq(
    @syntax.format_expr(@syntax.Expr::List([], Some(id("string")), true, s)),
    "[...string]",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::List(
        [
          @syntax.ListElem::Expr(int_lit("1")),
          @syntax.ListElem::Expr(int_lit("2")),
        ],
        Some(id("int")),
        true,
        s,
      ),
    ),
    "[1, 2, ...int]",
  )
  // Inline list comprehension
  let inline_comp = @syntax.Expr::List(
    [
      @syntax.ListElem::Comprehension(
        [
          @syntax.Clause::For(None, "x", id("xs"), s),
          @syntax.Clause::If(
            @syntax.Expr::Binary(@syntax.BinaryOp::Gt, id("x"), int_lit("0"), s),
            s,
          ),
        ],
        @syntax.Expr::Binary(@syntax.BinaryOp::Mul, id("x"), int_lit("2"), s),
        s,
      ),
    ],
    None,
    false,
    s,
  )
  assert_eq(@syntax.format_expr(inline_comp), "[for x in xs if x > 0 {x * 2}]")
  // Multiline list with struct body comprehension and ellipsis
  let struct_comp = @syntax.Expr::List(
    [
      @syntax.ListElem::Comprehension(
        [
          @syntax.Clause::For(Some("k"), "v", id("items"), s),
          @syntax.Clause::Let("name", id("k"), s),
        ],
        @syntax.Expr::Struct(
          [
            @syntax.Decl::Field([fl_ident("key")], id("name"), [], s),
            @syntax.Decl::Field([fl_ident("val")], id("v"), [], s),
          ],
          s,
        ),
        s,
      ),
    ],
    Some(id("#Entry")),
    true,
    s,
  )
  assert_eq(
    @syntax.format_expr(struct_comp),
    "[\n\tfor k, v in items let name = k {\n\t\tkey: name\n\t\tval: v\n\t},\n\t...#Entry,\n]",
  )
  // Multiline list of structs
  let list_of_structs = @syntax.Expr::List(
    [
      @syntax.ListElem::Expr(
        @syntax.Expr::Struct(
          [@syntax.Decl::Field([fl_ident("a")], int_lit("1"), [], s)],
          s,
        ),
      ),
      @syntax.ListElem::Expr(
        @syntax.Expr::Struct(
          [@syntax.Decl::Field([fl_ident("b")], int_lit("2"), [], s)],
          s,
        ),
      ),
    ],
    None,
    false,
    s,
  )
  assert_eq(
    @syntax.format_expr(list_of_structs),
    "[\n\t{\n\t\ta: 1\n\t},\n\t{\n\t\tb: 2\n\t},\n]",
  )
}

///|
test "formats nested struct unification, unaliased pattern, and empty comprehension" {
  let s = dummy_span()
  let unified = @syntax.Decl::Field(
    [fl_ident("root")],
    @syntax.Expr::Struct(
      [
        @syntax.Decl::Field(
          [fl_ident("srv")],
          @syntax.Expr::Binary(
            @syntax.BinaryOp::And,
            @syntax.Expr::Ident("#Server", Def, s),
            @syntax.Expr::Struct(
              [@syntax.Decl::Field([fl_ident("port")], int_lit("8080"), [], s)],
              s,
            ),
            s,
          ),
          [],
          s,
        ),
        @syntax.Decl::Field(
          [
            {
              alias_name: None,
              label: @syntax.Label::Pattern(None, id("string"), s),
              constraint: Normal,
              span: s,
            },
          ],
          id("int"),
          [],
          s,
        ),
        @syntax.Decl::Comprehension(
          [@syntax.Clause::If(@syntax.Expr::Bool(true, s), s)],
          [],
          s,
        ),
      ],
      s,
    ),
    [],
    s,
  )
  let file : @syntax.File = {
    pre_package_attrs: [],
    package_clause: None,
    imports: [],
    decls: [unified],
    span: s,
  }
  let expected = "root: {\n" +
    "\tsrv: #Server & {\n" +
    "\t\tport: 8080\n" +
    "\t}\n" +
    "\t[string]: int\n" +
    "\tif true {}\n" +
    "}\n"
  assert_eq(@syntax.format_file(file), expected)
}

///|
test "formats full file with package, imports, chained labels, attributes, and comprehensions" {
  let s = dummy_span()
  let empty_file : @syntax.File = {
    pre_package_attrs: [],
    package_clause: None,
    imports: [],
    decls: [],
    span: s,
  }
  assert_eq(@syntax.format_file(empty_file), "")

  let file : @syntax.File = {
    pre_package_attrs: [],
    package_clause: Some({ name: "app", span: s, }),
    imports: [
      {
        grouped: false,
        specs: [{ alias_name: None, path: "strings", span: s, }],
        span: s,
      },
      {
        grouped: true,
        specs: [
          { alias_name: None, path: "encoding/json", span: s, },
          { alias_name: Some("m"), path: "math", span: s, },
        ],
        span: s,
      },
    ],
    decls: [
      @syntax.Decl::Attribute({ name: "if", body: "prod", span: s, }),
      @syntax.Decl::Let("defaultPort", int_lit("8080"), s),
      @syntax.Decl::Field(
        [fl_ident("#Server", kind=Def)],
        @syntax.Expr::Struct(
          [
            @syntax.Decl::Field(
              [fl_ident("host", constraint=Required)],
              @syntax.Expr::Binary(
                @syntax.BinaryOp::Or,
                id("string"),
                @syntax.Expr::Unary(
                  @syntax.UnaryOp::Default,
                  @syntax.Expr::String("127.0.0.1", s),
                  s,
                ),
                s,
              ),
              [{ name: "json", body: "host", span: s, }],
              s,
            ),
            @syntax.Decl::Field(
              [fl_ident("tls", constraint=Optional)],
              id("bool"),
              [],
              s,
            ),
            @syntax.Decl::Ellipsis(s),
          ],
          s,
        ),
        [],
        s,
      ),
      @syntax.Decl::Field(
        [
          fl_ident("a", alias_name=Some("A")),
          fl_ident("b", constraint=Optional),
          {
            alias_name: None,
            label: @syntax.Label::StringLit("c-d", s),
            constraint: Required,
            span: s,
          },
        ],
        int_lit("1"),
        [
          { name: "go", body: "CD", span: s, },
          { name: "protobuf", body: "1,varint", span: s, },
        ],
        s,
      ),
      @syntax.Decl::Field(
        [
          {
            alias_name: None,
            label: @syntax.Label::DynamicExpr(id("dynKey"), s),
            constraint: Normal,
            span: s,
          },
        ],
        int_lit("2"),
        [],
        s,
      ),
      @syntax.Decl::Field(
        [
          {
            alias_name: None,
            label: @syntax.Label::Pattern(Some("K"), id("string"), s),
            constraint: Normal,
            span: s,
          },
        ],
        @syntax.Expr::Struct(
          [@syntax.Decl::Field([fl_ident("id")], id("K"), [], s)],
          s,
        ),
        [],
        s,
      ),
      @syntax.Decl::Comprehension(
        [
          @syntax.Clause::For(Some("k"), "v", id("src"), s),
          @syntax.Clause::If(
            @syntax.Expr::Binary(
              @syntax.BinaryOp::Neq,
              id("v"),
              @syntax.Expr::Null(s),
              s,
            ),
            s,
          ),
        ],
        [
          @syntax.Decl::Field(
            [
              {
                alias_name: None,
                label: @syntax.Label::DynamicInterp(
                  [
                    @syntax.StringInterpPart::Text("env_"),
                    @syntax.StringInterpPart::Expr(id("k")),
                  ],
                  s,
                ),
                constraint: Normal,
                span: s,
              },
            ],
            id("v"),
            [],
            s,
          ),
        ],
        s,
      ),
      @syntax.Decl::Embed(
        id("#Base"),
        [{ name: "embed", body: "base", span: s, }],
        s,
      ),
    ],
    span: s,
  }
  let expected = "package app\n" +
    "\n" +
    "import \"strings\"\n" +
    "import (\n" +
    "\t\"encoding/json\"\n" +
    "\tm \"math\"\n" +
    ")\n" +
    "\n" +
    "@if(prod)\n" +
    "let defaultPort = 8080\n" +
    "#Server: {\n" +
    "\thost!: string | *\"127.0.0.1\" @json(host)\n" +
    "\ttls?: bool\n" +
    "\t...\n" +
    "}\n" +
    "A=a: b?: \"c-d\"!: 1 @go(CD) @protobuf(1,varint)\n" +
    "(dynKey): 2\n" +
    "[K=string]: {\n" +
    "\tid: K\n" +
    "}\n" +
    "for k, v in src if v != null {\n" +
    "\t\"env_\\(k)\": v\n" +
    "}\n" +
    "#Base @embed(base)\n"
  assert_eq(@syntax.format_file(file), expected)
}

///|
test "formats empty struct, empty grouped import, and package-only file" {
  let s = dummy_span()
  assert_eq(@syntax.format_expr(@syntax.Expr::Struct([], s)), "{}")
  let pkg_only : @syntax.File = {
    pre_package_attrs: [],
    package_clause: Some({ name: "demo", span: s, }),
    imports: [],
    decls: [],
    span: s,
  }
  assert_eq(@syntax.format_file(pkg_only), "package demo\n")
  let empty_import : @syntax.File = {
    pre_package_attrs: [],
    package_clause: None,
    imports: [{ grouped: true, specs: [], span: s, }],
    decls: [],
    span: s,
  }
  assert_eq(@syntax.format_file(empty_import), "import ()\n")
}

///|
test "SyntaxError::message formats lex and parse diagnostics with line:column" {
  let lex_cases : Array[(@syntax.LexErrorKind, Int32, Int32, String)] = [
    (
      @syntax.LexErrorKind::UnexpectedChar('@'),
      1,
      5,
      "1:5: unexpected character '@'",
    ),
    (
      @syntax.LexErrorKind::UnterminatedString,
      2,
      8,
      "2:8: unterminated string literal",
    ),
    (
      @syntax.LexErrorKind::InvalidEscape('q'),
      3,
      4,
      "3:4: invalid escape sequence '\\q'",
    ),
    (
      @syntax.LexErrorKind::InvalidNumber("0x"),
      4,
      1,
      "4:1: invalid number literal '0x'",
    ),
  ]
  for tc in lex_cases {
    let (kind, line, col, expected) = tc
    let err = @syntax.SyntaxError::Lex({ kind, span: span_at(line, col), })
    assert_eq(err.message(), expected)
    assert_eq(err.span().start.line, line)
    assert_eq(err.span().start.column, col)
  }

  let parse_cases : Array[(@syntax.ParseErrorKind, Int32, Int32, String)] = [
    (
      @syntax.ParseErrorKind::UnexpectedToken("':'", "'}'"),
      2,
      10,
      "2:10: expected ':', found '}'",
    ),
    (
      @syntax.ParseErrorKind::UnexpectedEof("expression"),
      5,
      1,
      "5:1: unexpected end of input, expected expression",
    ),
    (
      @syntax.ParseErrorKind::MaxDepthExceeded(256),
      9,
      12,
      "9:12: maximum nesting depth (256) exceeded",
    ),
    (
      @syntax.ParseErrorKind::InvalidLabel("expected field label"),
      3,
      2,
      "3:2: invalid label: expected field label",
    ),
    (
      @syntax.ParseErrorKind::InvalidSlice,
      4,
      7,
      "4:7: invalid slice expression",
    ),
    (
      @syntax.ParseErrorKind::InvalidImport("missing path"),
      1,
      8,
      "1:8: invalid import: missing path",
    ),
    (
      @syntax.ParseErrorKind::InvalidPackage("expected identifier"),
      1,
      9,
      "1:9: invalid package clause: expected identifier",
    ),
    (
      @syntax.ParseErrorKind::InvalidExpr("unexpected operator"),
      6,
      15,
      "6:15: invalid expression: unexpected operator",
    ),
  ]
  for tc in parse_cases {
    let (kind, line, col, expected) = tc
    let err = @syntax.SyntaxError::Parse({ kind, span: span_at(line, col), })
    assert_eq(err.message(), expected)
    assert_eq(err.span().start.line, line)
    assert_eq(err.span().start.column, col)
  }
}

///|
test "AST node span accessors return exact spans" {
  let s1 = span_at(1, 2)
  let s2 = span_at(3, 4)
  let s3 = span_at(5, 6)
  let s4 = span_at(7, 8)
  assert_eq(@syntax.Expr::Null(s1).span(), s1)
  assert_eq(@syntax.Label::StringLit("x", s2).span(), s2)
  assert_eq(@syntax.Clause::If(@syntax.Expr::Bool(true, s1), s3).span(), s3)
  assert_eq(
    @syntax.Decl::Attribute({ name: "if", body: "a", span: s4, }).span(),
    s4,
  )
  assert_eq(@syntax.Decl::Ellipsis(s2).span(), s2)
}

///|
test "inserts space between alias equals and leading regex match operator" {
  let s = dummy_span()
  let match_a = @syntax.Expr::Unary(
    @syntax.UnaryOp::Match,
    @syntax.Expr::String("^a", s),
    s,
  )
  let not_match_b = @syntax.Expr::Unary(
    @syntax.UnaryOp::NotMatch,
    @syntax.Expr::String("b", s),
    s,
  )
  let match_and_not = @syntax.Expr::Binary(
    @syntax.BinaryOp::And,
    match_a,
    not_match_b,
    s,
  )
  // Direct and Paren-wrapped alias expressions
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Alias("X", match_a, s)),
    "X= =~\"^a\"",
  )
  assert_eq(
    @syntax.format_expr(
      @syntax.Expr::Alias("X", @syntax.Expr::Paren(match_a, s), s),
    ),
    "X= =~\"^a\"",
  )
  assert_eq(
    @syntax.format_expr(@syntax.Expr::Alias("X", match_and_not, s)),
    "X= =~\"^a\" & !~\"b\"",
  )
  // Pattern labels with alias before leading `=~`
  let pat_file : @syntax.File = {
    pre_package_attrs: [],
    package_clause: None,
    imports: [],
    decls: [
      @syntax.Decl::Field(
        [
          {
            alias_name: None,
            label: @syntax.Label::Pattern(Some("K"), match_a, s),
            constraint: Normal,
            span: s,
          },
        ],
        id("string"),
        [],
        s,
      ),
      @syntax.Decl::Field(
        [
          {
            alias_name: None,
            label: @syntax.Label::Pattern(Some("K"), match_and_not, s),
            constraint: Normal,
            span: s,
          },
        ],
        id("string"),
        [],
        s,
      ),
      // Parenthesized lower-precedence left child starts with `(`, so no extra space needed
      @syntax.Decl::Field(
        [
          {
            alias_name: None,
            label: @syntax.Label::Pattern(
              Some("K"),
              @syntax.Expr::Binary(
                @syntax.BinaryOp::And,
                @syntax.Expr::Binary(
                  @syntax.BinaryOp::Or,
                  match_a,
                  id("string"),
                  s,
                ),
                not_match_b,
                s,
              ),
              s,
            ),
            constraint: Normal,
            span: s,
          },
        ],
        id("int"),
        [],
        s,
      ),
    ],
    span: s,
  }
  let expected = "[K= =~\"^a\"]: string\n" +
    "[K= =~\"^a\" & !~\"b\"]: string\n" +
    "[K=(=~\"^a\" | string) & !~\"b\"]: int\n"
  assert_eq(@syntax.format_file(pat_file), expected)
  // Verify formatted output actually tokenizes cleanly with `=` then `=~` (not `==` + `~`)
  match @syntax.tokenize("[K= =~\"^a\" & !~\"b\"]: string") {
    Ok(tokens) => {
      assert_eq(tokens[2].kind, @syntax.Assign)
      assert_eq(tokens[3].kind, @syntax.Match)
    }
    Err(_) => fail("expected formatted pattern alias to tokenize cleanly")
  }
}

///|
test "formats pre-package file attributes before package, imports, and decls" {
  let s = dummy_span()
  let with_pkg : @syntax.File = {
    pre_package_attrs: [
      { name: "if", body: "prod", span: s, },
      { name: "experiment", body: "aliasv2", span: s, },
    ],
    package_clause: Some({ name: "app", span: s, }),
    imports: [
      {
        grouped: false,
        specs: [{ alias_name: None, path: "strings", span: s, }],
        span: s,
      },
    ],
    decls: [
      @syntax.Decl::Field(
        [fl_ident("name")],
        @syntax.Expr::String("api", s),
        [],
        s,
      ),
    ],
    span: s,
  }
  assert_eq(
    @syntax.format_file(with_pkg),
    "@if(prod)\n@experiment(aliasv2)\n\npackage app\n\nimport \"strings\"\n\nname: \"api\"\n",
  )

  let without_pkg_imports : @syntax.File = {
    pre_package_attrs: [{ name: "if", body: "prod", span: s, }],
    package_clause: None,
    imports: [
      {
        grouped: false,
        specs: [{ alias_name: None, path: "strings", span: s, }],
        span: s,
      },
    ],
    decls: [@syntax.Decl::Field([fl_ident("x")], int_lit("1"), [], s)],
    span: s,
  }
  assert_eq(
    @syntax.format_file(without_pkg_imports),
    "@if(prod)\n\nimport \"strings\"\n\nx: 1\n",
  )

  let without_pkg_decls : @syntax.File = {
    pre_package_attrs: [{ name: "if", body: "prod", span: s, }],
    package_clause: None,
    imports: [],
    decls: [@syntax.Decl::Field([fl_ident("x")], int_lit("1"), [], s)],
    span: s,
  }
  assert_eq(@syntax.format_file(without_pkg_decls), "@if(prod)\n\nx: 1\n")

  let attrs_only : @syntax.File = {
    pre_package_attrs: [{ name: "if", body: "prod", span: s, }],
    package_clause: None,
    imports: [],
    decls: [],
    span: s,
  }
  assert_eq(@syntax.format_file(attrs_only), "@if(prod)\n")
}

///|
fn extract_comment_texts(source : String) -> Array[String] raise {
  match @syntax.tokenize_with_comments(source) {
    Ok((_, comments)) => comments.map(fn(c) { c.text })
    Err(err) =>
      fail("unexpected lex error: \{@syntax.SyntaxError::Lex(err).message()}")
  }
}

///|
fn assert_format_comments(input : String, expected : String) -> Unit raise {
  let formatted = match @syntax.format(input) {
    Ok(out) => out
    Err(err) => fail("format failed: \{err.message()}")
  }
  assert_eq(formatted, expected)
  // Strict idempotence: format(format(x)) == format(x)
  let second = match @syntax.format(formatted) {
    Ok(out) => out
    Err(err) => fail("re-format failed: \{err.message()}")
  }
  assert_eq(second, expected)
  // Invariant: every comment emitted exactly once in original order
  assert_eq(extract_comment_texts(formatted), extract_comment_texts(input))
}

///|
test "tokenize_with_comments records exact spans, strips CRLF, and ignores string slashes" {
  let src = "// first\r\n" +
    "a: \"http://example.com\" // inline 中文\r\n" +
    "b: #\"raw // not comment\"#\n" +
    "c: \"\"\"\n" +
    "\t// inside multiline\n" +
    "\t\"\"\"\n" +
    "d: 'bytes // here'\n" +
    "e: \"url: http://\\(a)\" @tag(a://b)\n" +
    "// eof no newline"
  let (tokens, comments) = match @syntax.tokenize_with_comments(src) {
    Ok(res) => res
    Err(err) => fail("lex error: \{@syntax.SyntaxError::Lex(err).message()}")
  }
  // tokenize() must stay identical to tokenize_with_comments().0
  match @syntax.tokenize(src) {
    Ok(plain_tokens) => assert_eq(tokens, plain_tokens)
    Err(err) =>
      fail("plain tokenize error: \{@syntax.SyntaxError::Lex(err).message()}")
  }
  assert_eq(comments.length(), 3)
  assert_eq(comments[0].text, "// first")
  assert_eq(comments[0].span.start, { offset: 0, line: 1, column: 1, })
  assert_eq(comments[0].span.end, { offset: 8, line: 1, column: 9, })
  assert_eq(comments[1].text, "// inline 中文")
  assert_eq(comments[1].span.start.line, 2)
  assert_eq(comments[1].span.end.line, 2)
  assert_eq(comments[1].span.end.offset - comments[1].span.start.offset, 16)
  assert_eq(comments[2].text, "// eof no newline")
  assert_eq(comments[2].span.start.line, 9)
}

///|
test "formats file header, pre-package attrs, package, and imports with comments" {
  let input =
    #|// Copyright 2026 CueSmith
    #|// All rights reserved.
    #|
    #|
    #|package app // main package
    #|
    #|// Standard library
    #|import "strings" // str helper
    #|// Grouped imports
    #|import (
    #|  // JSON codec
    #|  "encoding/json" // json
    #|
    #|  // Math alias
    #|  m "math"
    #|  // trailing import note
    #|) // end imports
    #|
    #|// App name
    #|name: "api"
  let expected = "// Copyright 2026 CueSmith\n" +
    "// All rights reserved.\n" +
    "\n" +
    "package app // main package\n" +
    "\n" +
    "// Standard library\n" +
    "import \"strings\" // str helper\n" +
    "// Grouped imports\n" +
    "import (\n" +
    "\t// JSON codec\n" +
    "\t\"encoding/json\" // json\n" +
    "\n" +
    "\t// Math alias\n" +
    "\tm \"math\"\n" +
    "\t// trailing import note\n" +
    ") // end imports\n" +
    "\n" +
    "// App name\n" +
    "name: \"api\"\n"
  assert_format_comments(input, expected)

  // Doc comment directly attached to package (no blank line) + pre-package attr
  let attached = "// Header\n\n@if(prod) // build tag\n// Package doc\npackage app\n"
  let expected_attached = "// Header\n\n@if(prod) // build tag\n\n// Package doc\npackage app\n"
  assert_format_comments(attached, expected_attached)

  // Empty grouped import with comment
  assert_format_comments(
    "import (\n// no imports yet\n)\n", "import (\n\t// no imports yet\n)\n",
  )
}

///|
test "formats leading, between, inline, and same-line sibling comments on fields" {
  let input =
    #|// Leading field comment
    #|host: "127.0.0.1" // loopback
    #|a: 1, // note after comma
    #|
    #|
    #|// Detached group comment
    #|
    #|port: 8080 // HTTP port
    #|x: 1, y: 2 // comment belongs to y
  let expected = "// Leading field comment\n" +
    "host: \"127.0.0.1\" // loopback\n" +
    "a: 1 // note after comma\n" +
    "\n" +
    "// Detached group comment\n" +
    "\n" +
    "port: 8080 // HTTP port\n" +
    "x: 1\n" +
    "y: 2 // comment belongs to y\n"
  assert_format_comments(input, expected)
}

///|
test "formats comments inside nested structs, empty structs, and after closing braces" {
  let input =
    #|server: { // server block
    #|  // Listening port
    #|  port: 8080 // HTTP port
    #|
    #|  empty: {
    #|    // todo
    #|  } // empty struct
    #|  nested: { a: 1 } // single-line nested
    #|
    #|  // trailing inside server
    #|} @go(Server) // end server
  let expected = "server: { // server block\n" +
    "\t// Listening port\n" +
    "\tport: 8080 // HTTP port\n" +
    "\tempty: {\n" +
    "\t\t// todo\n" +
    "\t} // empty struct\n" +
    "\tnested: {\n" +
    "\t\ta: 1\n" +
    "\t} // single-line nested\n" +
    "\n" +
    "\t// trailing inside server\n" +
    "} @go(Server) // end server\n"
  assert_format_comments(input, expected)
}

///|
test "formats comments inside lists, empty lists, ellipses, and comprehensions" {
  let input =
    #|emptyList: [
    #|  // nothing here yet
    #|] // end empty
    #|nums: [
    #|  // first item
    #|  1, // one
    #|  2,
    #|  // open tail
    #|  ...int, // more ints
    #|  // after ellipsis
    #|]
    #|bareOpen: [
    #|  1,
    #|  // trailing open
    #|  ...
    #|]
    #|compList: [
    #|  for x in nums {
    #|    // double it
    #|    x * 2 // doubled
    #|  },
    #|]
    #|// struct comprehension
    #|for k, v in items if v != null {
    #|  // dynamic key
    #|  (k): v // value
    #|}
    #|if true {
    #|  // empty comprehension body
    #|}
  let expected = "emptyList: [\n" +
    "\t// nothing here yet\n" +
    "] // end empty\n" +
    "nums: [\n" +
    "\t// first item\n" +
    "\t1, // one\n" +
    "\t2,\n" +
    "\t// open tail\n" +
    "\t...int, // more ints\n" +
    "\t// after ellipsis\n" +
    "]\n" +
    "bareOpen: [\n" +
    "\t1,\n" +
    "\t...,\n" +
    "\t// trailing open\n" +
    "]\n" +
    "compList: [\n" +
    "\tfor x in nums {\n" +
    "\t\t// double it\n" +
    "\t\tx * 2 // doubled\n" +
    "\t},\n" +
    "]\n" +
    "// struct comprehension\n" +
    "for k, v in items if v != null {\n" +
    "\t// dynamic key\n" +
    "\t(k): v // value\n" +
    "}\n" +
    "if true {\n" +
    "\t// empty comprehension body\n" +
    "}\n"
  assert_format_comments(input, expected)
}

///|
test "formats comments in binary chains, calls, EOF, comment-only files, and string slashes" {
  // Binary chain & call arguments with comments
  let exprs =
    #|srv: #Base & // base schema
    #|  {
    #|    port: 8080
    #|  }
    #|sum: a +
    #|  // add b
    #|  b
    #|joined: strings.Join(
    #|  // parts
    #|  parts, // list
    #|  ",",
    #|)
    #|
    #|// EOF comment
  let expected_exprs = "srv: #Base & // base schema\n" +
    "{\n" +
    "\tport: 8080\n" +
    "}\n" +
    "sum: a +\n" +
    "// add b\n" +
    "b\n" +
    "joined: strings.Join(\n" +
    "\t// parts\n" +
    "\tparts, // list\n" +
    "\t\",\",\n" +
    ")\n" +
    "\n" +
    "// EOF comment\n"
  assert_format_comments(exprs, expected_exprs)

  // Comment-only files (single, multi-block, CRLF)
  assert_format_comments("// License header\n", "// License header\n")
  assert_format_comments(
    "  // Line 1\r\n// Line 2\r\n\r\n\r\n// Block 2", "// Line 1\n// Line 2\n\n// Block 2\n",
  )

  // Slashes inside strings/raw/multiline strings are NOT comments
  let slashes =
    #|// real comment
    #|url: "https://example.com//path" // trailing
    #|raw: #"http://a//b"#
    #|multi: """
    #|  // literal slash line
    #|  """
    #|interp: "https://\(host)//v1"
  let expected_slashes = "// real comment\n" +
    "url: \"https://example.com//path\" // trailing\n" +
    "raw: \"http://a//b\"\n" +
    "multi: \"// literal slash line\"\n" +
    "interp: \"https://\\(host)//v1\"\n"
  assert_format_comments(slashes, expected_slashes)

  // Empty comment array produces identical output to format_file
  let parsed = match @syntax.parse_file("package p\na: 1\n") {
    Ok(f) => f
    Err(err) => fail(err.message())
  }
  assert_eq(
    @syntax.format_file_with_comments(parsed, []),
    @syntax.format_file(parsed),
  )
}

///|
test "formats comments inside parentheses without drifting ownership and stays idempotent" {
  // Inline comment after `(` must remain owned by `a`, never drifting to `b`
  assert_format_comments(
    "a: ( // 属于 a\n1), b: 2", "a: ( // 属于 a\n\t1\n)\nb: 2\n",
  )

  // Leading, inline, and trailing comments inside parentheses
  let full =
    #|a: (
    #|  // lead
    #|  1 // inline
    #|  // trail
    #|), b: 2
  let expected_full = "a: (\n" +
    "\t// lead\n" +
    "\t1 // inline\n" +
    "\t// trail\n" +
    ")\n" +
    "b: 2\n"
  assert_format_comments(full, expected_full)

  // Nested parentheses with comments preserve ownership and are idempotent
  let nested =
    #|a: ( // outer
    #|  ( // inner
    #|    1 + 2 // sum
    #|  ) // after inner
    #|), b: 2
  let expected_nested = "a: ( // outer\n" +
    "\t( // inner\n" +
    "\t\t1 + 2 // sum\n" +
    "\t) // after inner\n" +
    ")\n" +
    "b: 2\n"
  assert_format_comments(nested, expected_nested)

  // Parenthesized expression with comments in higher-precedence context does not double-wrap
  assert_format_comments(
    "x: ( // group\n  a | b\n) & c", "x: ( // group\n\ta | b\n) & c\n",
  )

  // Comment-free parens still unwrap cleanly, and outside comment stays outside
  assert_format_comments("a: ((1)) // outside\nb: 2", "a: 1 // outside\nb: 2\n")
}

///|
fn utf8_byte_len(s : String) -> Int32 {
  let mut total = 0
  for ch in s {
    let code = ch.to_int()
    if code <= 0x7F {
      total += 1
    } else if code <= 0x7FF {
      total += 2
    } else if code <= 0xFFFF {
      total += 3
    } else {
      total += 4
    }
  }
  total
}

///|
test "format_file_with_comments_bounded aborts immediately on nested comment indentation blowup and enforces exact UTF-8 byte limits" {
  // 20 nested structs containing 30 unindented short `//\n` comments:
  // raw source is tiny (~170 bytes), while indented output expands to ~850 bytes.
  let sb = StringBuilder()
  for _ in 0..<20 {
    sb.write_string("a:{\n")
  }
  for _ in 0..<30 {
    sb.write_string("//\n")
  }
  for _ in 0..<20 {
    sb.write_string("}\n")
  }
  let src = sb.to_string()
  let (_, comments) = match @syntax.tokenize_with_comments(src) {
    Ok(res) => res
    Err(err) => fail("lex error: \{@syntax.SyntaxError::Lex(err).message()}")
  }
  let file = match @syntax.parse_file(src) {
    Ok(f) => f
    Err(err) => fail("parse error: \{err.message()}")
  }
  let full = @syntax.format_file_with_comments(file, comments)
  let full_bytes = utf8_byte_len(full)
  assert_true(full_bytes > 600)

  // Small max_output_bytes aborts immediately before constructing the full output
  match @syntax.format_file_with_comments_bounded(file, comments, 128) {
    Ok(_) =>
      fail("expected bounded formatter to reject output exceeding 128 bytes")
    Err(msg) => {
      assert_true(msg.contains("output size"))
      assert_true(msg.contains("128 bytes"))
    }
  }

  // Exact byte boundary succeeds at full_bytes and fails at full_bytes - 1
  assert_eq(
    @syntax.format_file_with_comments_bounded(file, comments, full_bytes),
    Ok(full),
  )
  match
    @syntax.format_file_with_comments_bounded(file, comments, full_bytes - 1) {
    Ok(_) => fail("expected bounded formatter to fail at full_bytes - 1")
    Err(msg) => assert_true(msg.contains("exceeds limit"))
  }

  // Multi-byte UTF-8 comment: `// 中文\na: 1\n` is 15 UTF-8 bytes (11 chars)
  let utf8_src = "// 中文\na: 1\n"
  let (_, utf8_comments) = match @syntax.tokenize_with_comments(utf8_src) {
    Ok(res) => res
    Err(err) => fail("lex error: \{@syntax.SyntaxError::Lex(err).message()}")
  }
  let utf8_file = match @syntax.parse_file(utf8_src) {
    Ok(f) => f
    Err(err) => fail("parse error: \{err.message()}")
  }
  assert_eq(utf8_byte_len(utf8_src), 15)
  assert_eq(
    @syntax.format_file_with_comments_bounded(utf8_file, utf8_comments, 15),
    Ok(utf8_src),
  )
  assert_true(
    @syntax.format_file_with_comments_bounded(utf8_file, utf8_comments, 14)
    is Err(_),
  )

  // Edge cases: zero and negative limits
  let empty_file : @syntax.File = {
    pre_package_attrs: [],
    package_clause: None,
    imports: [],
    decls: [],
    span: dummy_span(),
  }
  assert_eq(
    @syntax.format_file_with_comments_bounded(empty_file, [], 0),
    Ok(""),
  )
  assert_true(
    @syntax.format_file_with_comments_bounded(utf8_file, utf8_comments, 0)
    is Err(_),
  )
  assert_true(
    @syntax.format_file_with_comments_bounded(empty_file, [], -1) is Err(_),
  )
}
