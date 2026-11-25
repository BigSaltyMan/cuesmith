///|
fn dummy_span() -> @syntax.Span {
  let pos : @syntax.Position = { offset: 0, line: 1, column: 1, }
  { start: pos, end: pos, }
}

///|
fn span_at(line : Int, column : Int) -> @syntax.Span {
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
  kind? : @syntax.IdentKind = Regular,
  alias_name? : String? = None,
  constraint? : @syntax.FieldConstraint = Normal,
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
  let lex_cases : Array[(@syntax.LexErrorKind, Int, Int, String)] = [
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

  let parse_cases : Array[(@syntax.ParseErrorKind, Int, Int, String)] = [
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
