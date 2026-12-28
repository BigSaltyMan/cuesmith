///|
fn zero_span() -> @syntax.Span {
  let pos : @syntax.Position = { offset: 0, line: 0, column: 0, }
  { start: pos, end: pos, }
}

///|
fn strip_attr(a : @syntax.Attribute) -> @syntax.Attribute {
  { name: a.name, body: a.body, span: zero_span(), }
}

///|
fn strip_string_parts(
  parts : Array[@syntax.StringInterpPart],
) -> Array[@syntax.StringInterpPart] {
  parts.map(fn(p) {
    match p {
      Text(t) => @syntax.StringInterpPart::Text(t)
      Expr(e) => @syntax.StringInterpPart::Expr(strip_expr(e))
    }
  })
}

///|
fn strip_bytes_parts(
  parts : Array[@syntax.BytesInterpPart],
) -> Array[@syntax.BytesInterpPart] {
  parts.map(fn(p) {
    match p {
      BytesChunk(b) => @syntax.BytesInterpPart::BytesChunk(b)
      Expr(e) => @syntax.BytesInterpPart::Expr(strip_expr(e))
    }
  })
}

///|
fn strip_label(label : @syntax.Label) -> @syntax.Label {
  let z = zero_span()
  match label {
    Ident(n, k, _) => @syntax.Label::Ident(n, k, z)
    StringLit(s, _) => @syntax.Label::StringLit(s, z)
    DynamicExpr(e, _) => @syntax.Label::DynamicExpr(strip_expr(e), z)
    DynamicInterp(parts, _) =>
      @syntax.Label::DynamicInterp(strip_string_parts(parts), z)
    Pattern(a, e, _) => @syntax.Label::Pattern(a, strip_expr(e), z)
  }
}

///|
fn strip_field_label(fl : @syntax.FieldLabel) -> @syntax.FieldLabel {
  {
    alias_name: fl.alias_name,
    label: strip_label(fl.label),
    constraint: fl.constraint,
    span: zero_span(),
  }
}

///|
fn strip_clause(c : @syntax.Clause) -> @syntax.Clause {
  let z = zero_span()
  match c {
    For(k, v, iter, _) => @syntax.Clause::For(k, v, strip_expr(iter), z)
    If(cond, _) => @syntax.Clause::If(strip_expr(cond), z)
    Let(n, val, _) => @syntax.Clause::Let(n, strip_expr(val), z)
  }
}

///|
fn strip_list_elem(elem : @syntax.ListElem) -> @syntax.ListElem {
  let z = zero_span()
  match elem {
    Expr(e) => @syntax.ListElem::Expr(strip_expr(e))
    Comprehension(cs, body, _) =>
      @syntax.ListElem::Comprehension(cs.map(strip_clause), strip_expr(body), z)
  }
}

///|
fn strip_decl(d : @syntax.Decl) -> @syntax.Decl {
  let z = zero_span()
  match d {
    Field(ls, val, attrs, _) =>
      @syntax.Decl::Field(
        ls.map(strip_field_label),
        strip_expr(val),
        attrs.map(strip_attr),
        z,
      )
    Let(n, val, _) => @syntax.Decl::Let(n, strip_expr(val), z)
    Embed(e, attrs, _) =>
      @syntax.Decl::Embed(strip_expr(e), attrs.map(strip_attr), z)
    Ellipsis(_) => @syntax.Decl::Ellipsis(z)
    Comprehension(cs, ds, _) =>
      @syntax.Decl::Comprehension(cs.map(strip_clause), ds.map(strip_decl), z)
    Attribute(a) => @syntax.Decl::Attribute(strip_attr(a))
  }
}

///|
fn strip_expr(expr : @syntax.Expr) -> @syntax.Expr {
  let z = zero_span()
  match expr {
    Null(_) => @syntax.Expr::Null(z)
    Bool(b, _) => @syntax.Expr::Bool(b, z)
    Int(r, _) => @syntax.Expr::Int(r, z)
    Float(r, _) => @syntax.Expr::Float(r, z)
    String(s, _) => @syntax.Expr::String(s, z)
    Bytes(b, _) => @syntax.Expr::Bytes(b, z)
    Bottom(_) => @syntax.Expr::Bottom(z)
    StringInterp(ps, _) => @syntax.Expr::StringInterp(strip_string_parts(ps), z)
    BytesInterp(ps, _) => @syntax.Expr::BytesInterp(strip_bytes_parts(ps), z)
    Ident(n, k, _) => @syntax.Expr::Ident(n, k, z)
    Unary(op, inner, _) => @syntax.Expr::Unary(op, strip_expr(inner), z)
    Binary(op, l, r, _) =>
      @syntax.Expr::Binary(op, strip_expr(l), strip_expr(r), z)
    Struct(ds, _) => @syntax.Expr::Struct(ds.map(strip_decl), z)
    List(es, et, he, _) =>
      @syntax.Expr::List(es.map(strip_list_elem), et.map(strip_expr), he, z)
    Selector(t, l, _) => @syntax.Expr::Selector(strip_expr(t), l, z)
    Index(t, i, _) => @syntax.Expr::Index(strip_expr(t), strip_expr(i), z)
    Slice(t, lo, hi, _) =>
      @syntax.Expr::Slice(
        strip_expr(t),
        lo.map(strip_expr),
        hi.map(strip_expr),
        z,
      )
    Call(c, args, _) =>
      @syntax.Expr::Call(strip_expr(c), args.map(strip_expr), z)
    Paren(inner, _) => strip_expr(inner)
    Alias(n, inner, _) => @syntax.Expr::Alias(n, strip_expr(inner), z)
  }
}

///|
fn strip_file(file : @syntax.File) -> @syntax.File {
  let z = zero_span()
  {
    pre_package_attrs: file.pre_package_attrs.map(strip_attr),
    package_clause: file.package_clause.map(fn(p) { { name: p.name, span: z, } }),
    imports: file.imports.map(fn(imp) {
      {
        grouped: imp.grouped,
        specs: imp.specs.map(fn(s) {
          { alias_name: s.alias_name, path: s.path, span: z, }
        }),
        span: z,
      }
    }),
    decls: file.decls.map(strip_decl),
    span: z,
  }
}

///|
fn must_parse_file(src : String) -> @syntax.File raise Error {
  match @syntax.parse_file(src) {
    Ok(file) => file
    Err(err) => fail("expected parse_file Ok, got error: \{err.message()}")
  }
}

///|
fn must_parse_expr(src : String) -> @syntax.Expr raise Error {
  match @syntax.parse_expr(src) {
    Ok(expr) => expr
    Err(err) => fail("expected parse_expr Ok, got error: \{err.message()}")
  }
}

///|
fn must_format(src : String) -> String raise Error {
  match @syntax.format(src) {
    Ok(out) => out
    Err(err) => fail("expected format Ok, got error: \{err.message()}")
  }
}

///|
fn assert_roundtrip(src : String) -> Unit raise Error {
  let ast1 = must_parse_file(src)
  let fmt1 = @syntax.format_file(ast1)
  let fmt2 = must_format(fmt1)
  assert_eq(fmt2, fmt1)
  let ast2 = must_parse_file(fmt1)
  assert_eq(@syntax.format_file(ast2), fmt1)
  assert_eq(strip_file(ast2), strip_file(ast1))
}

///|
fn expect_parse_error(
  res : Result[@syntax.File, @syntax.SyntaxError],
) -> @syntax.ParseError raise Error {
  match res {
    Ok(_) => fail("expected parse error, got Ok")
    Err(@syntax.SyntaxError::Parse(err)) => err
    Err(@syntax.SyntaxError::Lex(err)) =>
      fail(
        "expected parse error, got lex error: \{@syntax.SyntaxError::Lex(err).message()}",
      )
  }
}

///|
fn expect_expr_parse_error(
  res : Result[@syntax.Expr, @syntax.SyntaxError],
) -> @syntax.ParseError raise Error {
  match res {
    Ok(_) => fail("expected parse error, got Ok")
    Err(@syntax.SyntaxError::Parse(err)) => err
    Err(@syntax.SyntaxError::Lex(err)) =>
      fail(
        "expected parse error, got lex error: \{@syntax.SyntaxError::Lex(err).message()}",
      )
  }
}

// ============================================================================
// A. JSON Superset & Basic Files
// ============================================================================

///|
test "parse_file handles empty and comment-only files" {
  let f1 = must_parse_file("")
  assert_eq(f1.pre_package_attrs.length(), 0)
  assert_eq(f1.package_clause, None)
  assert_eq(f1.imports.length(), 0)
  assert_eq(f1.decls.length(), 0)
  assert_eq(@syntax.format_file(f1), "")

  let f2 = must_parse_file("// header comment\n  // indented\n")
  assert_eq(f2.decls.length(), 0)
  assert_eq(must_format("// only comment\n"), "// only comment\n")
}

///|
test "parse_file accepts strict JSON object document" {
  let json =
    #|{
    #|  "name": "cuesmith",
    #|  "version": 1,
    #|  "stable": true,
    #|  "deprecated": false,
    #|  "notes": null
    #|}
  let file = must_parse_file(json)
  assert_eq(file.decls.length(), 1)
  match file.decls[0] {
    @syntax.Decl::Embed(@syntax.Expr::Struct(decls, _), attrs, _) => {
      assert_eq(attrs.length(), 0)
      assert_eq(decls.length(), 5)
    }
    _ => fail("expected embedded JSON object struct")
  }
  assert_roundtrip(json)
}

///|
test "parse_file accepts nested JSON arrays, objects, floats, and escapes" {
  let json =
    #|{
    #|  "metrics": [0, -42, 3.14, 1.5e-2, "a\nb\t\"c\\d"],
    #|  "emptyObj": {},
    #|  "emptyArr": [],
    #|  "matrix": [[1, 2], [3, 4]],
    #|  "nested": {"a": {"b": [null, true, false]}}
    #|}
  assert_roundtrip(json)
}

///|
test "parse_file accepts top-level JSON scalar and array documents" {
  assert_roundtrip("42")
  assert_roundtrip("\"hello\"")
  assert_roundtrip("null")
  assert_roundtrip("true")
  assert_roundtrip("false")
  assert_roundtrip("[1, \"two\", true, null, {\"k\": 3}]")
}

///|
test "parse_file accepts JSON with comments and trailing commas" {
  let src =
    #|// config
    #|{
    #|  "host": "localhost", // inline comment
    #|  "ports": [80, 443,],
    #|}
  assert_roundtrip(src)
}

///|
test "parse_file accepts top-level fields with and without trailing commas" {
  let src = "a: 1, b: 2,"
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 2)
  assert_eq(must_format(src), "a: 1\nb: 2\n")
}

// ============================================================================
// B. Literals & Interpolations
// ============================================================================

///|
test "parse_expr parses null, bools, bottom, and top underscore" {
  assert_true(must_parse_expr("null") is @syntax.Expr::Null(_))
  assert_true(must_parse_expr("true") is @syntax.Expr::Bool(true, _))
  assert_true(must_parse_expr("false") is @syntax.Expr::Bool(false, _))
  assert_true(must_parse_expr("_|_") is @syntax.Expr::Bottom(_))
  assert_true(
    must_parse_expr("_")
    is @syntax.Expr::Ident("_", @syntax.IdentKind::Regular, _),
  )
}

///|
test "parse_expr parses decimal, base-prefixed, underscored, and SI/IEC integers" {
  for
    lit in [
      "0", "42", "1_000_000", "0xdead_beef", "0o755", "0b1010_0101", "1K", "1Ki",
      "256Mi", "4Gi", "1.5M", ".5Ki", "1_000.25Gi",
    ] {
    match must_parse_expr(lit) {
      @syntax.Expr::Int(raw, _) => assert_eq(raw, lit)
      _ => fail("expected Int literal for \{lit}")
    }
  }
}

///|
test "parse_expr parses standard, leading-dot, trailing-dot, and exponent floats" {
  for
    lit in [
      "0.0", "3.14159", ".5", "0.", "1.", "1.e5", "1e10", "2.5e-3", ".5e+2",
    ] {
    match must_parse_expr(lit) {
      @syntax.Expr::Float(raw, _) => assert_eq(raw, lit)
      _ => fail("expected Float literal for \{lit}")
    }
  }
}

///|
test "parse_expr parses raw, multiline, and escaped string literals" {
  match must_parse_expr("\"a\\nb\\u0041\"") {
    @syntax.Expr::String(text, _) => assert_eq(text, "a\nbA")
    _ => fail("expected String")
  }
  match must_parse_expr("#\"raw \\n literal\"#") {
    @syntax.Expr::String(text, _) => assert_eq(text, "raw \\n literal")
    _ => fail("expected raw String")
  }
  let ml =
    #|"""
    #|  line 1
    #|  line 2
    #|  """
  match must_parse_expr(ml) {
    @syntax.Expr::String(text, _) => assert_eq(text, "line 1\nline 2")
    _ => fail("expected multiline String")
  }
  let raw_ml = "#\"\"\"\n  \\(not_interp)\n  \"\"\"#"
  match must_parse_expr(raw_ml) {
    @syntax.Expr::String(text, _) => assert_eq(text, "\\(not_interp)")
    _ => fail("expected raw multiline String")
  }
}

///|
test "parse_expr parses single-line, raw, and multiline bytes literals" {
  match must_parse_expr("'\\x41\\102'") {
    @syntax.Expr::Bytes(b, _) => assert_eq(b, b"AB")
    _ => fail("expected Bytes")
  }
  match must_parse_expr("#'\\x41 \\#x42'#") {
    @syntax.Expr::Bytes(b, _) => assert_eq(b, b"\\x41 B")
    _ => fail("expected raw Bytes")
  }
  let ml_bytes = "'''\n  hi\n  \\x21\n  '''"
  match must_parse_expr(ml_bytes) {
    @syntax.Expr::Bytes(b, _) => assert_eq(b, b"hi\n!")
    _ => fail("expected multiline Bytes")
  }
}

///|
test "parse_expr parses single and multi-part string interpolation" {
  let e1 = must_parse_expr("\"hello \\(name)!\"")
  match e1 {
    @syntax.Expr::StringInterp(parts, _) => {
      assert_eq(parts.length(), 3)
      assert_true(parts[0] is @syntax.StringInterpPart::Text("hello "))
      assert_true(
        parts[1]
        is @syntax.StringInterpPart::Expr(@syntax.Expr::Ident("name", _, _)),
      )
      assert_true(parts[2] is @syntax.StringInterpPart::Text("!"))
    }
    _ => fail("expected StringInterp")
  }
  assert_eq(@syntax.format_expr(e1), "\"hello \\(name)!\"")

  let e2 = must_parse_expr("\"\\(a)\\(b + 1)\"")
  match e2 {
    @syntax.Expr::StringInterp(parts, _) => assert_eq(parts.length(), 2)
    _ => fail("expected StringInterp with empty chunks omitted")
  }
  assert_eq(@syntax.format_expr(e2), "\"\\(a)\\(b + 1)\"")
}

///|
test "parse_expr parses nested and multiline string interpolations" {
  let e = must_parse_expr("\"a \\(\"b \\(c + 1)\") d\"")
  assert_eq(@syntax.format_expr(e), "\"a \\(\"b \\(c + 1)\") d\"")

  let ml =
    #|"""
    #|  hello \(name)
    #|  next: \(n * 2)
    #|  """
  let e_ml = must_parse_expr(ml)
  assert_eq(@syntax.format_expr(e_ml), "\"hello \\(name)\\nnext: \\(n * 2)\"")
}

///|
test "parse_expr parses bytes interpolation and mixed nested interpolation" {
  let e1 = must_parse_expr("'prefix:\\(x):\\(y)'")
  match e1 {
    @syntax.Expr::BytesInterp(parts, _) => assert_eq(parts.length(), 4)
    _ => fail("expected BytesInterp")
  }
  assert_eq(@syntax.format_expr(e1), "'prefix:\\(x):\\(y)'")

  let e2 = must_parse_expr("'\\(\"a \\(x)\")'")
  assert_eq(@syntax.format_expr(e2), "'\\(\"a \\(x)\")'")
}

// ============================================================================
// C. File Structure: Attributes, Package, Imports
// ============================================================================

///|
test "parse_file handles package-only file and package with fields" {
  let f1 = must_parse_file("package demo")
  match f1.package_clause {
    Some(pkg) => {
      assert_eq(pkg.name, "demo")
      assert_eq(pkg.span.start.line, 1)
      assert_eq(pkg.span.start.column, 1)
      assert_eq(pkg.span.end.column, 13)
    }
    None => fail("expected package clause")
  }
  assert_eq(@syntax.format_file(f1), "package demo\n")

  let src = "package app\n\nname: \"svc\"\n"
  assert_roundtrip(src)
}

///|
test "parse_file places leading attributes before package into pre_package_attrs" {
  let src =
    #|@if(prod)
    #|@experiment(aliasv2)
    #|
    #|package app
    #|
    #|name: "api"
  let file = must_parse_file(src)
  assert_eq(file.pre_package_attrs.length(), 2)
  assert_eq(file.pre_package_attrs[0].name, "if")
  assert_eq(file.pre_package_attrs[0].body, "prod")
  assert_eq(file.pre_package_attrs[1].name, "experiment")
  assert_eq(file.pre_package_attrs[1].body, "aliasv2")
  assert_true(file.package_clause is Some(_))
  assert_eq(file.decls.length(), 1)
  assert_roundtrip(src)
}

///|
test "parse_file places leading attributes before imports into pre_package_attrs" {
  let src =
    #|@if(prod)
    #|
    #|import "strings"
    #|
    #|x: strings.ToUpper("ok")
  let file = must_parse_file(src)
  assert_eq(file.pre_package_attrs.length(), 1)
  assert_eq(file.package_clause, None)
  assert_eq(file.imports.length(), 1)
  assert_eq(file.decls.length(), 1)
  assert_roundtrip(src)
}

///|
test "parse_file places standalone attributes without package/import into decls" {
  let src =
    #|@if(prod)
    #|@tag(env)
    #|x: 1
  let file = must_parse_file(src)
  assert_eq(file.pre_package_attrs.length(), 0)
  assert_eq(file.package_clause, None)
  assert_eq(file.decls.length(), 3)
  assert_true(file.decls[0] is @syntax.Decl::Attribute(_))
  assert_true(file.decls[1] is @syntax.Decl::Attribute(_))
  assert_true(file.decls[2] is @syntax.Decl::Field(_, _, _, _))
  assert_roundtrip(src)

  // Attribute-only file also belongs in decls
  let f_only = must_parse_file("@if(debug)")
  assert_eq(f_only.pre_package_attrs.length(), 0)
  assert_eq(f_only.decls.length(), 1)
  assert_roundtrip("@if(debug)")
}

///|
test "parse_file parses single and aliased imports" {
  let src =
    #|package app
    #|
    #|import "strings"
    #|import str "strings"
    #|import enc "encoding/json"
  let file = must_parse_file(src)
  assert_eq(file.imports.length(), 3)
  assert_eq(file.imports[0].grouped, false)
  assert_eq(file.imports[0].specs[0].alias_name, None)
  assert_eq(file.imports[0].specs[0].path, "strings")
  assert_eq(file.imports[1].grouped, false)
  assert_eq(file.imports[1].specs[0].alias_name, Some("str"))
  assert_eq(file.imports[2].specs[0].path, "encoding/json")
  assert_roundtrip(src)
}

///|
test "parse_file parses grouped imports with newlines, commas, and aliases" {
  let src =
    #|import (
    #|  "strings"
    #|  m "math",
    #|  "encoding/json",
    #|  "example.com/pkg:v2"
    #|)
  let file = must_parse_file(src)
  assert_eq(file.imports.length(), 1)
  assert_eq(file.imports[0].grouped, true)
  assert_eq(file.imports[0].specs.length(), 4)
  assert_eq(file.imports[0].specs[1].alias_name, Some("m"))
  assert_eq(file.imports[0].specs[3].path, "example.com/pkg:v2")
  assert_roundtrip(src)
}

///|
test "parse_file parses empty grouped import" {
  let file = must_parse_file("import ()")
  assert_eq(file.imports.length(), 1)
  assert_eq(file.imports[0].grouped, true)
  assert_eq(file.imports[0].specs.length(), 0)
  assert_eq(@syntax.format_file(file), "import ()\n")
  assert_roundtrip("import ()")
}

///|
test "parse_file allows comma-separated package and import on same line" {
  let src = "package p, import \"strings\", x: 1"
  let file = must_parse_file(src)
  assert_true(file.package_clause is Some(_))
  assert_eq(file.imports.length(), 1)
  assert_eq(file.decls.length(), 1)
  assert_eq(
    @syntax.format_file(file),
    "package p\n\nimport \"strings\"\n\nx: 1\n",
  )
}

// ============================================================================
// D. Declarations, Labels, Constraints, Aliases, Attributes
// ============================================================================

///|
test "parse_file distinguishes regular, #Def, _hidden, and _#HiddenDef identifiers" {
  let src =
    #|regular: 1
    #|#Def: {
    #|  _hidden: 2
    #|  _#HiddenDef: 3
    #|}
  let file = must_parse_file(src)
  match file.decls[0] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_true(ls[0].label is @syntax.Label::Ident("regular", Regular, _))
    _ => fail("expected regular field")
  }
  match file.decls[1] {
    @syntax.Decl::Field(ls, @syntax.Expr::Struct(inner, _), _, _) => {
      assert_true(ls[0].label is @syntax.Label::Ident("#Def", Def, _))
      match inner[0] {
        @syntax.Decl::Field(ls2, _, _, _) =>
          assert_true(
            ls2[0].label is @syntax.Label::Ident("_hidden", Hidden, _),
          )
        _ => fail("expected hidden field")
      }
      match inner[1] {
        @syntax.Decl::Field(ls3, _, _, _) =>
          assert_true(
            ls3[0].label is @syntax.Label::Ident("_#HiddenDef", HiddenDef, _),
          )
        _ => fail("expected hidden def field")
      }
    }
    _ => fail("expected #Def field")
  }
  assert_roundtrip(src)
}

///|
test "parse_file parses optional (?) and required (!) field constraints" {
  let src =
    #|host!: string
    #|tls?: bool
    #|port: int
  let file = must_parse_file(src)
  match file.decls[0] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_eq(ls[0].constraint, @syntax.FieldConstraint::Required)
    _ => fail("expected required field")
  }
  match file.decls[1] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_eq(ls[0].constraint, @syntax.FieldConstraint::Optional)
    _ => fail("expected optional field")
  }
  match file.decls[2] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_eq(ls[0].constraint, @syntax.FieldConstraint::Normal)
    _ => fail("expected normal field")
  }
  assert_roundtrip(src)
}

///|
test "parse_file parses chained shorthand field labels" {
  let src = "A=a: b?: \"c-d\"!: (dyn): \"\\(k)\": [K=string]: 1 @go(CD) @protobuf(1)"
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 1)
  match file.decls[0] {
    @syntax.Decl::Field(labels, val, attrs, _) => {
      assert_eq(labels.length(), 6)
      assert_eq(labels[0].alias_name, Some("A"))
      assert_eq(labels[1].constraint, @syntax.FieldConstraint::Optional)
      assert_eq(labels[2].constraint, @syntax.FieldConstraint::Required)
      assert_true(labels[3].label is @syntax.Label::DynamicExpr(_, _))
      assert_true(labels[4].label is @syntax.Label::DynamicInterp(_, _))
      assert_true(labels[5].label is @syntax.Label::Pattern(Some("K"), _, _))
      assert_true(val is @syntax.Expr::Int("1", _))
      assert_eq(attrs.length(), 2)
    }
    _ => fail("expected chained Field")
  }
  assert_roundtrip(src)
}

///|
test "parse_file allows all CUE keywords as field names" {
  let src =
    #|package: 1
    #|import: 2
    #|let: 3
    #|for: 4
    #|in: 5
    #|if: 6
    #|null: 7
    #|true: 8
    #|false: 9
    #|if?: bool
    #|for!: string
    #|package?: string
  let file = must_parse_file(src)
  assert_eq(file.package_clause, None)
  assert_eq(file.imports.length(), 0)
  assert_eq(file.decls.length(), 12)
  assert_roundtrip(src)
}

///|
test "parse_file parses quoted string field labels and disambiguates string embeds" {
  let src =
    #|"foo-bar": 1
    #|"with space"?: string
    #|"req"!: int
    #|"just an embedded string"
    #|"concat " + "embed"
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 5)
  assert_true(file.decls[0] is @syntax.Decl::Field(_, _, _, _))
  assert_true(file.decls[1] is @syntax.Decl::Field(_, _, _, _))
  assert_true(file.decls[2] is @syntax.Decl::Field(_, _, _, _))
  assert_true(
    file.decls[3] is @syntax.Decl::Embed(@syntax.Expr::String(_, _), _, _),
  )
  assert_true(
    file.decls[4]
    is @syntax.Decl::Embed(
      @syntax.Expr::Binary(@syntax.BinaryOp::Add, _, _, _),
      _,
      _,
    ),
  )
  assert_roundtrip(src)
}

///|
test "parse_file disambiguates dynamic (expr) labels vs parenthesized embeds" {
  let src =
    #|(key): 1
    #|(a + b)?: 2
    #|(c)!: 3
    #|(a + b)
    #|(a + b) * 2
    #|(a & b).x
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 6)
  match file.decls[0] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_true(ls[0].label is @syntax.Label::DynamicExpr(_, _))
    _ => fail("expected DynamicExpr field")
  }
  assert_true(file.decls[1] is @syntax.Decl::Field(_, _, _, _))
  assert_true(file.decls[2] is @syntax.Decl::Field(_, _, _, _))
  assert_true(
    file.decls[3] is @syntax.Decl::Embed(@syntax.Expr::Paren(_, _), _, _),
  )
  assert_true(
    file.decls[4]
    is @syntax.Decl::Embed(
      @syntax.Expr::Binary(@syntax.BinaryOp::Mul, _, _, _),
      _,
      _,
    ),
  )
  assert_true(
    file.decls[5] is @syntax.Decl::Embed(@syntax.Expr::Selector(_, _, _), _, _),
  )
  assert_roundtrip(src)
}

///|
test "parse_file disambiguates dynamic interpolated labels vs interpolated embeds" {
  let src =
    #|"env_\(k)": v
    #|"opt_\(k)"?: int
    #|"embed \(x)"
    #|"embed \(x)" + "!"
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 4)
  match file.decls[0] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_true(ls[0].label is @syntax.Label::DynamicInterp(_, _))
    _ => fail("expected DynamicInterp field")
  }
  assert_true(file.decls[1] is @syntax.Decl::Field(_, _, _, _))
  assert_true(
    file.decls[2] is @syntax.Decl::Embed(@syntax.Expr::StringInterp(_, _), _, _),
  )
  assert_true(
    file.decls[3]
    is @syntax.Decl::Embed(
      @syntax.Expr::Binary(@syntax.BinaryOp::Add, _, _, _),
      _,
      _,
    ),
  )
  assert_roundtrip(src)
}

///|
test "parse_file disambiguates pattern labels [expr]/[K=expr] vs list embeds" {
  let src =
    #|[string]: int
    #|[K=string]: {
    #|  id: K
    #|}
    #|[1, 2, 3]
    #|[string]
    #|[1, 2][0]
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 5)
  match file.decls[0] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_true(ls[0].label is @syntax.Label::Pattern(None, _, _))
    _ => fail("expected unaliased pattern")
  }
  match file.decls[1] {
    @syntax.Decl::Field(ls, _, _, _) =>
      assert_true(ls[0].label is @syntax.Label::Pattern(Some("K"), _, _))
    _ => fail("expected aliased pattern")
  }
  assert_true(
    file.decls[2] is @syntax.Decl::Embed(@syntax.Expr::List(_, _, _, _), _, _),
  )
  assert_true(
    file.decls[3] is @syntax.Decl::Embed(@syntax.Expr::List(_, _, _, _), _, _),
  )
  assert_true(
    file.decls[4] is @syntax.Decl::Embed(@syntax.Expr::Index(_, _, _), _, _),
  )
  assert_roundtrip(src)
}

///|
test "parse_file handles pattern label with regex match alias spacing" {
  let src =
    #|[K= =~"^a"]: string
    #|[K= =~"^a" & !~"b"]: string
    #|[K=(=~"^a" | string) & !~"b"]: int
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 3)
  assert_eq(
    @syntax.format_file(file),
    "[K= =~\"^a\"]: string\n[K= =~\"^a\" & !~\"b\"]: string\n[K=(=~\"^a\" | string) & !~\"b\"]: int\n",
  )
  assert_roundtrip(src)
}

///|
test "parse_file disambiguates alias field labels from alias embed expressions" {
  let src =
    #|X=foo: 1
    #|Y="bar"?: 2
    #|Z=(dyn)!: 3
    #|W="\(k)": 4
    #|P=[string]: 5
    #|E={a: 1}
    #|F=a + b
    #|G= =~"^ok"
    #|H=(1 + 2) * 3
    #|L=[1, 2]
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 10)
  for i in 0..<5 {
    match file.decls[i] {
      @syntax.Decl::Field(ls, _, _, _) =>
        assert_true(ls[0].alias_name is Some(_))
      _ => fail("expected aliased Field at index \{i}")
    }
  }
  for i in 5..<10 {
    match file.decls[i] {
      @syntax.Decl::Embed(@syntax.Expr::Alias(_, _, _), _, _) => ()
      _ => fail("expected Alias Embed at index \{i}")
    }
  }
  assert_roundtrip(src)
}

///|
test "parse_expr parses alias expressions in value, paren, and call contexts" {
  assert_eq(@syntax.format_expr(must_parse_expr("X=a + b")), "X=a + b")
  assert_eq(@syntax.format_expr(must_parse_expr("(X=a) + b")), "(X=a) + b")
  assert_eq(@syntax.format_expr(must_parse_expr("f((X=a))")), "f((X=a))")
  assert_eq(@syntax.format_expr(must_parse_expr("X= =~\"^a\"")), "X= =~\"^a\"")
}

///|
test "parse_file attaches same-line trailing attributes and splits next-line attributes" {
  let src =
    #|port: int @json(port) @tag(net)
    #|@if(prod)
    #|#Base @embed(base)
    #|@tag(standalone)
    #|obj: {
    #|  a: 1
    #|} @inline()
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 5)
  match file.decls[0] {
    @syntax.Decl::Field(_, _, attrs, _) => assert_eq(attrs.length(), 2)
    _ => fail("expected Field with 2 trailing attrs")
  }
  assert_true(file.decls[1] is @syntax.Decl::Attribute(_))
  match file.decls[2] {
    @syntax.Decl::Embed(_, attrs, _) => assert_eq(attrs.length(), 1)
    _ => fail("expected Embed with 1 trailing attr")
  }
  assert_true(file.decls[3] is @syntax.Decl::Attribute(_))
  match file.decls[4] {
    @syntax.Decl::Field(_, _, attrs, _) => assert_eq(attrs.length(), 1)
    _ => fail("expected multiline struct Field with 1 trailing attr")
  }
  assert_roundtrip(src)
}

///|
test "parse_file parses let bindings and disambiguates let field" {
  let src =
    #|let base = 8000
    #|let: 1
    #|s: {
    #|  let port = base + 80
    #|  let?: string
    #|  value: port
    #|}
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 3)
  assert_true(file.decls[0] is @syntax.Decl::Let("base", _, _))
  assert_true(file.decls[1] is @syntax.Decl::Field(_, _, _, _))
  assert_roundtrip(src)
}

///|
test "parse_file parses struct ellipsis in any position" {
  let src =
    #|a: {
    #|  ...
    #|  x: 1
    #|}
    #|b: {
    #|  x: 1
    #|  ...
    #|  y: 2
    #|}
    #|c: {
    #|  x: 1
    #|  ...
    #|}
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 3)
  assert_roundtrip(src)
}

// ============================================================================
// E. Expressions, Precedence, Unary, Postfix, Contextual Word Ops
// ============================================================================

///|
test "parse_expr enforces exact 7-level CUE binary operator precedence" {
  // | (1) < & (2) < || (3) < && (4) < == (5) < + (6) < * (7)
  let e = must_parse_expr("a | b & c || d && e == f + g * h")
  match e {
    @syntax.Expr::Binary(
      @syntax.BinaryOp::Or,
      @syntax.Expr::Ident("a", _, _),
      @syntax.Expr::Binary(
        @syntax.BinaryOp::And,
        @syntax.Expr::Ident("b", _, _),
        @syntax.Expr::Binary(
          @syntax.BinaryOp::Lor,
          @syntax.Expr::Ident("c", _, _),
          @syntax.Expr::Binary(
            @syntax.BinaryOp::Land,
            @syntax.Expr::Ident("d", _, _),
            @syntax.Expr::Binary(
              @syntax.BinaryOp::Eq,
              @syntax.Expr::Ident("e", _, _),
              @syntax.Expr::Binary(
                @syntax.BinaryOp::Add,
                @syntax.Expr::Ident("f", _, _),
                @syntax.Expr::Binary(
                  @syntax.BinaryOp::Mul,
                  @syntax.Expr::Ident("g", _, _),
                  @syntax.Expr::Ident("h", _, _),
                  _,
                ),
                _,
              ),
              _,
            ),
            _,
          ),
          _,
        ),
        _,
      ),
      _,
    ) => ()
    _ => fail("precedence tree mismatch: \{@syntax.format_expr(e)}")
  }
  assert_eq(@syntax.format_expr(e), "a | b & c || d && e == f + g * h")

  // Parentheses override precedence cleanly
  let p = must_parse_expr("(a | b) & (c || d) && (e + f) * g")
  assert_eq(@syntax.format_expr(p), "(a | b) & (c || d) && (e + f) * g")
}

///|
test "parse_expr enforces left associativity for binary operators" {
  match must_parse_expr("a - b - c") {
    @syntax.Expr::Binary(
      @syntax.BinaryOp::Sub,
      @syntax.Expr::Binary(@syntax.BinaryOp::Sub, _, _, _),
      @syntax.Expr::Ident("c", _, _),
      _,
    ) => ()
    _ => fail("expected left-associative subtraction")
  }
  assert_eq(@syntax.format_expr(must_parse_expr("a - (b - c)")), "a - (b - c)")
  assert_eq(@syntax.format_expr(must_parse_expr("(a - b) - c")), "a - b - c")
  assert_eq(@syntax.format_expr(must_parse_expr("a / (b * c)")), "a / (b * c)")
}

///|
test "parse_expr parses all comparison and regex match binary operators" {
  for op in ["==", "!=", "<", "<=", ">", ">=", "=~", "!~"] {
    let src = "a \{op} b"
    assert_eq(@syntax.format_expr(must_parse_expr(src)), src)
  }
}

///|
test "parse_expr parses contextual word operators div, mod, quo, rem" {
  let e = must_parse_expr("a mod b div (b quo c) rem d")
  match e {
    @syntax.Expr::Binary(
      @syntax.BinaryOp::Rem,
      @syntax.Expr::Binary(
        @syntax.BinaryOp::Div,
        @syntax.Expr::Binary(@syntax.BinaryOp::Mod, _, _, _),
        @syntax.Expr::Paren(
          @syntax.Expr::Binary(@syntax.BinaryOp::Quo, _, _, _),
          _,
        ),
        _,
      ),
      @syntax.Expr::Ident("d", _, _),
      _,
    ) => ()
    _ => fail("unexpected tree for word operators")
  }
  assert_eq(@syntax.format_expr(e), "a mod b div (b quo c) rem d")
  // Same precedence as `*` and `/`, tighter than `+`
  assert_eq(
    @syntax.format_expr(must_parse_expr("1 + a div b * 2")),
    "1 + a div b * 2",
  )
}

///|
test "parser preserves div/mod/quo/rem calls and field labels" {
  match must_parse_expr("div(a, b)") {
    @syntax.Expr::Call(@syntax.Expr::Ident("div", _, _), args, _) =>
      assert_eq(args.length(), 2)
    _ => fail("expected div(a, b) to parse as Call")
  }
  let src =
    #|{
    #|  div: 1
    #|  mod: 2
    #|  quo: 3
    #|  rem: 4
    #|  calc: mod(10, 3) + rem(7, 2)
    #|}
  assert_roundtrip(src)

  // Newline breaks expression so next-line `div(a, b)` is a separate embed
  let split = "x\ndiv(a, b)\nmod: 1"
  let file = must_parse_file(split)
  assert_eq(file.decls.length(), 3)
  assert_true(
    file.decls[0] is @syntax.Decl::Embed(@syntax.Expr::Ident("x", _, _), _, _),
  )
  assert_true(
    file.decls[1] is @syntax.Decl::Embed(@syntax.Expr::Call(_, _, _), _, _),
  )
  assert_true(file.decls[2] is @syntax.Decl::Field(_, _, _, _))
}

///|
test "parse_expr parses all 11 unary prefix operators" {
  let cases : Array[(String, @syntax.UnaryOp)] = [
    ("+x", @syntax.UnaryOp::Plus),
    ("-x", @syntax.UnaryOp::Minus),
    ("!x", @syntax.UnaryOp::Not),
    ("*1", @syntax.UnaryOp::Default),
    ("<10", @syntax.UnaryOp::Lt),
    ("<=10", @syntax.UnaryOp::Le),
    (">0", @syntax.UnaryOp::Gt),
    (">=1", @syntax.UnaryOp::Ge),
    ("!=null", @syntax.UnaryOp::Neq),
    ("=~\"^a$\"", @syntax.UnaryOp::Match),
    ("!~\"bad\"", @syntax.UnaryOp::NotMatch),
  ]
  for tc in cases {
    let (src, expected_op) = tc
    match must_parse_expr(src) {
      @syntax.Expr::Unary(op, _, _) => assert_eq(op, expected_op)
      _ => fail("expected Unary for \{src}")
    }
    assert_eq(@syntax.format_expr(must_parse_expr(src)), src)
  }
}

///|
test "parse_expr parses idiomatic CUE defaults, bounds, and nested unary ops" {
  for
    src in [
      "*\"127.0.0.1\" | string", "int & >=1 & <=65535", "=~\"^[a-z]+$\" & !~\"^tmp\"",
      "*-1", "!(=~\"x\")", "-(-x)", "-(a + b)",
    ] {
    assert_eq(@syntax.format_expr(must_parse_expr(src)), src)
  }
}

///|
test "parse_expr parses all selector kinds including keywords and quoted strings" {
  let e = must_parse_expr("a.b.#Def._hidden._#Priv.\"k-v\".if.in.for.let.null")
  assert_eq(
    @syntax.format_expr(e),
    "a.b.#Def._hidden._#Priv.\"k-v\".if.in.for.let.null",
  )
}

///|
test "parse_expr parses indexing and all 4 slice forms" {
  assert_true(must_parse_expr("a[0]") is @syntax.Expr::Index(_, _, _))
  assert_true(must_parse_expr("a[:]") is @syntax.Expr::Slice(_, None, None, _))
  assert_true(
    must_parse_expr("a[1:]") is @syntax.Expr::Slice(_, Some(_), None, _),
  )
  assert_true(
    must_parse_expr("a[:4]") is @syntax.Expr::Slice(_, None, Some(_), _),
  )
  assert_true(
    must_parse_expr("a[1:4]") is @syntax.Expr::Slice(_, Some(_), Some(_), _),
  )
  for src in ["a[0]", "a[:]", "a[1:]", "a[:4]", "a[1:4]"] {
    assert_eq(@syntax.format_expr(must_parse_expr(src)), src)
  }
}

///|
test "parse_expr parses calls with 0, 1, multiple, multiline, and trailing-comma args" {
  assert_eq(@syntax.format_expr(must_parse_expr("f()")), "f()")
  assert_eq(@syntax.format_expr(must_parse_expr("f(1,)")), "f(1)")
  let ml_call =
    #|strings.Join(
    #|  parts
    #|  ","
    #|)
  assert_eq(
    @syntax.format_expr(must_parse_expr(ml_call)),
    "strings.Join(parts, \",\")",
  )
  assert_eq(
    @syntax.format_expr(must_parse_expr("a.b(1)(2)[0].c")),
    "a.b(1)(2)[0].c",
  )
}

///|
test "parse_expr handles postfix precedence vs unary and binary" {
  match must_parse_expr("-a.b[0]") {
    @syntax.Expr::Unary(@syntax.UnaryOp::Minus, @syntax.Expr::Index(_, _, _), _) =>
      ()
    _ => fail("expected unary minus around postfix expression")
  }
  assert_eq(@syntax.format_expr(must_parse_expr("(-a)[0]")), "(-a)[0]")
  assert_eq(@syntax.format_expr(must_parse_expr("(a & b).x")), "(a & b).x")
}

///|
test "parse_expr parses closed and open lists with ellipsis and optional type" {
  assert_eq(@syntax.format_expr(must_parse_expr("[]")), "[]")
  assert_eq(@syntax.format_expr(must_parse_expr("[...]")), "[...]")
  assert_eq(@syntax.format_expr(must_parse_expr("[...,]")), "[...]")
  assert_eq(@syntax.format_expr(must_parse_expr("[...string]")), "[...string]")
  assert_eq(
    @syntax.format_expr(must_parse_expr("[1, 2, ...int,]")),
    "[1, 2, ...int]",
  )
  let ml =
    #|[
    #|  1
    #|  2
    #|  ...int | string
    #|]
  assert_eq(@syntax.format_expr(must_parse_expr(ml)), "[1, 2, ...int | string]")
}

// ============================================================================
// F. Automatic Comma Insertion & Multiline Rules
// ============================================================================

///|
test "automatic comma insertion separates declarations across newlines" {
  let src =
    #|a: 1
    #|b: "hi"
    #|c: [1, 2]
    #|d: {x: 3}
    #|e: f(1)
    #|g: "hi \(a)"
    #|...
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 7)
  assert_roundtrip(src)
}

///|
test "multiline binary continuation works when operator ends the line" {
  let e1 = must_parse_expr("a +\n b +\n c")
  assert_eq(@syntax.format_expr(e1), "a + b + c")

  let src =
    #|x: a &
    #|  b |
    #|  *c
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 1)
  assert_eq(@syntax.format_file(file), "x: a & b | *c\n")
}

///|
test "newline after auto-comma token splits a\\n+b into two separate decls" {
  let src =
    #|a
    #|+b
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 2)
  assert_true(
    file.decls[0] is @syntax.Decl::Embed(@syntax.Expr::Ident("a", _, _), _, _),
  )
  assert_true(
    file.decls[1]
    is @syntax.Decl::Embed(
      @syntax.Expr::Unary(@syntax.UnaryOp::Plus, _, _),
      _,
      _,
    ),
  )
}

///|
test "newline after embed prevents merging with next-line pattern or dynamic label" {
  let src =
    #|#Base
    #|[string]: int
    #|(dynKey): string
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 3)
  assert_true(
    file.decls[0]
    is @syntax.Decl::Embed(@syntax.Expr::Ident("#Base", Def, _), _, _),
  )
  assert_true(file.decls[1] is @syntax.Decl::Field(_, _, _, _))
  assert_true(file.decls[2] is @syntax.Decl::Field(_, _, _, _))
  assert_roundtrip(src)
}

///|
test "keyword selector at end of line inserts implicit comma before next decl" {
  let src =
    #|x: obj.if
    #|y: obj.in
    #|z: obj.for
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 3)
  assert_roundtrip(src)
}

///|
test "newline after colon allows multiline field value and multiline chained labels" {
  let src =
    #|a:
    #|  b:
    #|    1 + 2
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 1)
  assert_eq(@syntax.format_file(file), "a: b: 1 + 2\n")
}

// ============================================================================
// G. Comprehensions
// ============================================================================

///|
test "parse_file parses struct comprehensions with single and key-value for clauses" {
  let src =
    #|for v in items {
    #|  (v): true
    #|}
    #|for k, v in mapping {
    #|  "key_\(k)": v
    #|}
    #|for _, v in list {
    #|  (v.name): v.val
    #|}
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 3)
  match file.decls[0] {
    @syntax.Decl::Comprehension(cs, _, _) =>
      assert_true(cs[0] is @syntax.Clause::For(None, "v", _, _))
    _ => fail("expected single-var for comprehension")
  }
  match file.decls[1] {
    @syntax.Decl::Comprehension(cs, _, _) =>
      assert_true(cs[0] is @syntax.Clause::For(Some("k"), "v", _, _))
    _ => fail("expected key-val for comprehension")
  }
  assert_roundtrip(src)
}

///|
test "parse_file parses if comprehensions including unary negation if !cond" {
  let src =
    #|if !disabled {
    #|  enabled: true
    #|}
    #|if !(a == b) && ready {
    #|  status: "go"
    #|}
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 2)
  match file.decls[0] {
    @syntax.Decl::Comprehension(cs, _, _) =>
      assert_true(
        cs[0]
        is @syntax.Clause::If(
          @syntax.Expr::Unary(@syntax.UnaryOp::Not, _, _),
          _,
        ),
      )
    _ => fail("expected if !disabled comprehension")
  }
  assert_roundtrip(src)
}

///|
test "parse_file parses chained for/if/let comprehension clauses with and without commas" {
  let src =
    #|for k, v in items, if v != null, let norm = strings.ToLower(k) {
    #|  (norm): v
    #|}
    #|for x in xs
    #|if x > 0
    #|let doubled = x * 2 {
    #|  "n_\(x)": doubled
    #|}
  let file = must_parse_file(src)
  assert_eq(file.decls.length(), 2)
  match file.decls[0] {
    @syntax.Decl::Comprehension(cs, _, _) => {
      assert_eq(cs.length(), 3)
      assert_true(cs[0] is @syntax.Clause::For(Some("k"), "v", _, _))
      assert_true(cs[1] is @syntax.Clause::If(_, _))
      assert_true(cs[2] is @syntax.Clause::Let("norm", _, _))
    }
    _ => fail("expected 3-clause comprehension")
  }
  assert_roundtrip(src)
}

///|
test "parse_file disambiguates for: and if: fields from comprehensions" {
  let src =
    #|{
    #|  for: "loop"
    #|  if: true
    #|  if?: bool
    #|  for!: string
    #|  if !false {
    #|    ok: true
    #|  }
    #|}
  let file = must_parse_file(src)
  match file.decls[0] {
    @syntax.Decl::Embed(@syntax.Expr::Struct(ds, _), _, _) => {
      assert_eq(ds.length(), 5)
      assert_true(ds[0] is @syntax.Decl::Field(_, _, _, _))
      assert_true(ds[1] is @syntax.Decl::Field(_, _, _, _))
      assert_true(ds[2] is @syntax.Decl::Field(_, _, _, _))
      assert_true(ds[3] is @syntax.Decl::Field(_, _, _, _))
      assert_true(ds[4] is @syntax.Decl::Comprehension(_, _, _))
    }
    _ => fail("expected struct embed")
  }
  assert_roundtrip(src)
}

///|
test "parse_expr parses list comprehensions with expression and struct bodies" {
  let e1 = must_parse_expr("[for x in xs if x > 0 {x * 2}]")
  assert_eq(@syntax.format_expr(e1), "[for x in xs if x > 0 {x * 2}]")

  let e2 = must_parse_expr(
    "[for k, v in items let name = k { key: name, val: v }]",
  )
  assert_eq(
    @syntax.format_expr(e2),
    "[\n\tfor k, v in items let name = k {\n\t\tkey: name\n\t\tval: v\n\t},\n]",
  )
}

///|
test "parse_expr parses list comprehension mixed with elements and trailing ellipsis" {
  let src = "[0, for x in xs if x > 0 {x}, ...int]"
  let e = must_parse_expr(src)
  assert_eq(@syntax.format_expr(e), src)
}

// ============================================================================
// H. Real-World Configs, Idempotency & Round-Trip Stability
// ============================================================================

///|
test "realistic Kubernetes Deployment CUE config parses, formats idempotently, and round-trips" {
  let k8s =
    #|@if(k8s)
    #|
    #|package kube
    #|
    #|import (
    #|  "strings"
    #|  "list"
    #|)
    #|
    #|#Container: {
    #|  name!:  string & =~"^[a-z0-9-]+$"
    #|  image!: string
    #|  ports?: [...{
    #|    containerPort!: int & >=1 & <=65535
    #|    protocol:       *"TCP" | "UDP"
    #|  }]
    #|  env?: [...{
    #|    name!:  string
    #|    value?: string
    #|  }]
    #|  resources?: {
    #|    limits?: {
    #|      cpu?:    string | *"\(500)m"
    #|      memory?: int | *"256Mi"
    #|    }
    #|    requests?: {
    #|      memory?: 128Mi | >=64Mi
    #|    }
    #|  }
    #|}
    #|
    #|#Deployment: {
    #|  apiVersion: *"apps/v1" | string
    #|  kind:       "Deployment"
    #|  metadata: {
    #|    name!:     string
    #|    namespace: *"default" | string
    #|    labels: {
    #|      "app.kubernetes.io/name": name
    #|      [K= =~"^[a-z0-9.-/]+$"]: string
    #|    }
    #|  }
    #|  spec: {
    #|    replicas: *2 | int & >=1 & <=100
    #|    selector: matchLabels: "app.kubernetes.io/name": metadata.name
    #|    template: {
    #|      metadata: labels: metadata.labels
    #|      spec: containers: [#Container, ...#Container]
    #|    }
    #|  }
    #|}
    #|
    #|let appName = "cuesmith-api"
    #|let extraEnv = {
    #|  LOG_LEVEL: "info"
    #|  METRICS:   "true"
    #|}
    #|
    #|deployment: #Deployment & {
    #|  metadata: name: appName
    #|  spec: template: spec: containers: [{
    #|    name:  appName
    #|    image: "ghcr.io/bigsaltyman/\(appName):v0.1.0"
    #|    ports: [{containerPort: 8080}]
    #|    env: [for k, v in extraEnv if v != "" {
    #|      name:  strings.ToUpper(k)
    #|      value: v
    #|    }]
    #|  }]
    #|} @export(k8s)
  let ast1 = must_parse_file(k8s)
  assert_eq(ast1.pre_package_attrs.length(), 1)
  assert_eq(ast1.package_clause.map(fn(p) { p.name }), Some("kube"))
  assert_eq(ast1.imports.length(), 1)
  assert_eq(ast1.decls.length(), 5)
  assert_roundtrip(k8s)
}

///|
test "realistic CI pipeline CUE config parses, formats idempotently, and round-trips" {
  let ci =
    #|package ci
    #|
    #|import "strings"
    #|
    #|#Target: "native" | "js" | "wasm-gc"
    #|
    #|#Step: {
    #|  name!: string
    #|  run!:  string
    #|  env?: [string]: string
    #|  "continue-on-error"?: *false | bool
    #|}
    #|
    #|#Job: {
    #|  "runs-on": *"ubuntu-latest" | "macos-latest" | "windows-latest"
    #|  timeoutMinutes: *15 | int & >=1 & <=60
    #|  steps: [#Step, ...#Step]
    #|  ...
    #|}
    #|
    #|let targets = ["native", "js", "wasm-gc"]
    #|let enableRelease = false
    #|
    #|workflow: {
    #|  name: "CueSmith CI"
    #|  on: ["push", "pull_request"]
    #|  jobs: {
    #|    for t in targets let jobId = "test_\(strings.Replace(t, "-", "_", -1))" {
    #|      (jobId): #Job & {
    #|        steps: [
    #|          {name: "Check", run: "moon check --target \(t) --deny-warn"},
    #|          {name: "Test", run: "moon test --target \(t)"},
    #|        ]
    #|      }
    #|    }
    #|    if !enableRelease {
    #|      audit: #Job & {
    #|        steps: [{name: "Fmt", run: "moon fmt --check"}]
    #|      }
    #|    }
    #|  }
    #|}
  let ast1 = must_parse_file(ci)
  assert_eq(ast1.package_clause.map(fn(p) { p.name }), Some("ci"))
  assert_eq(ast1.imports.length(), 1)
  assert_roundtrip(ci)
}

///|
test "format round-trip preserves structure on complex nested CUE constructs" {
  let src =
    #|package demo
    #|
    #|import "strings"
    #|import (
    #|  "encoding/json"
    #|  m "math"
    #|)
    #|
    #|@if(prod)
    #|let defaultPort = 8080
    #|#Server: {
    #|  host!: string | *"127.0.0.1" @json(host)
    #|  tls?: bool
    #|  ...
    #|}
    #|A=a: b?: "c-d"!: 1 @go(CD) @protobuf(1,varint)
    #|(dynKey): 2
    #|[K=string]: {
    #|  id: K
    #|}
    #|for k, v in src if v != null {
    #|  "env_\(k)": v
    #|}
    #|#Base @embed(base)
  assert_roundtrip(src)
}

///|
test "SyntaxError::message formats all 8 LexErrorKind variants cleanly" {
  let s : @syntax.Span = {
    start: { offset: 0, line: 2, column: 3, },
    end: { offset: 1, line: 2, column: 4, },
  }
  let cases : Array[(@syntax.LexErrorKind, String)] = [
    (@syntax.LexErrorKind::UnexpectedChar('~'), "2:3: unexpected character '~'"),
    (
      @syntax.LexErrorKind::UnterminatedString,
      "2:3: unterminated string literal",
    ),
    (@syntax.LexErrorKind::UnterminatedBytes, "2:3: unterminated bytes literal"),
    (@syntax.LexErrorKind::UnterminatedAttribute, "2:3: unterminated attribute"),
    (
      @syntax.LexErrorKind::InvalidEscape('q'),
      "2:3: invalid escape sequence '\\q'",
    ),
    (
      @syntax.LexErrorKind::InvalidEscapeSequence("incomplete \\u escape"),
      "2:3: invalid escape sequence: incomplete \\u escape",
    ),
    (
      @syntax.LexErrorKind::InvalidMultilineString("bad indent"),
      "2:3: invalid multiline string: bad indent",
    ),
    (
      @syntax.LexErrorKind::InvalidNumber("0x"),
      "2:3: invalid number literal '0x'",
    ),
  ]
  for tc in cases {
    let (kind, expected) = tc
    let err = @syntax.SyntaxError::Lex({ kind, span: s, })
    assert_eq(err.message(), expected)
  }
}

// ============================================================================
// I. Negative Tests with Exact ParseErrorKind & Span Line/Column
// ============================================================================

///|
test "negative: rejects two declarations on same line without comma" {
  let err = expect_parse_error(@syntax.parse_file("a: 1 b: 2"))
  assert_true(err.kind is @syntax.ParseErrorKind::UnexpectedToken(_, _))
  assert_eq(err.span.start.line, 1)
  assert_eq(err.span.start.column, 6)

  let err2 = expect_parse_error(@syntax.parse_file("{ a: 1 b: 2 }"))
  assert_true(err2.kind is @syntax.ParseErrorKind::UnexpectedToken(_, _))
  assert_eq(err2.span.start.line, 1)
  assert_eq(err2.span.start.column, 8)
}

///|
test "negative: rejects unclosed delimiters with UnexpectedEof and exact span" {
  let e1 = expect_parse_error(@syntax.parse_file("a: { x: 1"))
  assert_eq(e1.kind, @syntax.ParseErrorKind::UnexpectedEof("'}'"))
  assert_eq(e1.span.start.line, 1)
  assert_eq(e1.span.start.column, 10)

  let e2 = expect_expr_parse_error(@syntax.parse_expr("[1, 2"))
  assert_eq(e2.kind, @syntax.ParseErrorKind::UnexpectedEof("']'"))
  assert_eq(e2.span.start.line, 1)
  assert_eq(e2.span.start.column, 6)

  let e3 = expect_expr_parse_error(@syntax.parse_expr("(1 + 2"))
  assert_eq(e3.kind, @syntax.ParseErrorKind::UnexpectedEof("')'"))
  assert_eq(e3.span.start.line, 1)
  assert_eq(e3.span.start.column, 7)

  let e4 = expect_parse_error(@syntax.parse_file("import (\n  \"a\""))
  assert_eq(e4.kind, @syntax.ParseErrorKind::UnexpectedEof("')'"))
  assert_eq(e4.span.start.line, 2)
  assert_eq(e4.span.start.column, 6)
}

///|
test "negative: rejects missing value after colon and missing colon after constraint" {
  let e1 = expect_parse_error(@syntax.parse_file("a:"))
  assert_eq(e1.kind, @syntax.ParseErrorKind::UnexpectedEof("expression"))
  assert_eq(e1.span.start.line, 1)
  assert_eq(e1.span.start.column, 3)

  let e2 = expect_parse_error(@syntax.parse_file("{\n  a: \n}"))
  assert_true(
    e2.kind is @syntax.ParseErrorKind::UnexpectedToken("expression", _),
  )
  assert_eq(e2.span.start.line, 3)
  assert_eq(e2.span.start.column, 1)

  let e3 = expect_parse_error(@syntax.parse_file("a? 1"))
  assert_true(err_is_unexpected_token(e3))
  assert_eq(e3.span.start.line, 1)
  assert_eq(e3.span.start.column, 2)

  let e4 = expect_parse_error(@syntax.parse_file("a! 1"))
  assert_true(err_is_unexpected_token(e4))
  assert_eq(e4.span.start.line, 1)
  assert_eq(e4.span.start.column, 2)
}

///|
fn err_is_unexpected_token(err : @syntax.ParseError) -> Bool {
  err.kind is @syntax.ParseErrorKind::UnexpectedToken(_, _)
}

///|
test "negative: rejects duplicate and misplaced package clauses" {
  let e1 = expect_parse_error(@syntax.parse_file("package a\npackage b"))
  assert_true(e1.kind is @syntax.ParseErrorKind::InvalidPackage(_))
  assert_eq(e1.span.start.line, 2)
  assert_eq(e1.span.start.column, 1)

  let e2 = expect_parse_error(
    @syntax.parse_file("package a\nimport \"strings\"\npackage b"),
  )
  assert_true(e2.kind is @syntax.ParseErrorKind::InvalidPackage(_))
  assert_eq(e2.span.start.line, 3)
  assert_eq(e2.span.start.column, 1)

  let e3 = expect_parse_error(@syntax.parse_file("x: 1\npackage a"))
  assert_true(e3.kind is @syntax.ParseErrorKind::InvalidPackage(_))
  assert_eq(e3.span.start.line, 2)
  assert_eq(e3.span.start.column, 1)
}

///|
test "negative: rejects invalid package names" {
  for bad in ["package 123", "package _", "package #Def", "package"] {
    let err = expect_parse_error(@syntax.parse_file(bad))
    assert_true(err.kind is @syntax.ParseErrorKind::InvalidPackage(_))
  }
}

///|
test "negative: rejects invalid and misplaced import declarations" {
  let e1 = expect_parse_error(@syntax.parse_file("import 123"))
  assert_true(e1.kind is @syntax.ParseErrorKind::InvalidImport(_))
  assert_eq(e1.span.start.line, 1)
  assert_eq(e1.span.start.column, 8)

  let e2 = expect_parse_error(@syntax.parse_file("import _ \"strings\""))
  assert_true(e2.kind is @syntax.ParseErrorKind::InvalidImport(_))

  let e3 = expect_parse_error(@syntax.parse_file("import alias\n\"strings\""))
  assert_true(e3.kind is @syntax.ParseErrorKind::InvalidImport(_))
  assert_eq(e3.span.start.line, 2)

  let e4 = expect_parse_error(@syntax.parse_file("x: 1\nimport \"strings\""))
  assert_true(e4.kind is @syntax.ParseErrorKind::InvalidImport(_))
  assert_eq(e4.span.start.line, 2)
  assert_eq(e4.span.start.column, 1)
}

///|
test "negative: rejects invalid field labels and invalid pattern labels" {
  let e1 = expect_parse_error(@syntax.parse_file("123: \"bad\""))
  assert_true(e1.kind is @syntax.ParseErrorKind::InvalidLabel(_))
  assert_eq(e1.span.start.line, 1)
  assert_eq(e1.span.start.column, 1)

  let e2 = expect_parse_error(@syntax.parse_file("a + b: 1"))
  assert_true(e2.kind is @syntax.ParseErrorKind::InvalidLabel(_))

  let e3 = expect_parse_error(@syntax.parse_file("[]: 1"))
  assert_true(e3.kind is @syntax.ParseErrorKind::InvalidLabel(_))

  let e4 = expect_parse_error(@syntax.parse_file("[string, int]: 1"))
  assert_true(e4.kind is @syntax.ParseErrorKind::InvalidLabel(_))

  let e5 = expect_parse_error(@syntax.parse_file("[...]: 1"))
  assert_true(e5.kind is @syntax.ParseErrorKind::InvalidLabel(_))

  let e6 = expect_parse_error(@syntax.parse_file("[for x in xs {x}]: 1"))
  assert_true(e6.kind is @syntax.ParseErrorKind::InvalidLabel(_))

  let e7 = expect_parse_error(@syntax.parse_file("[string]?: 1"))
  assert_true(e7.kind is @syntax.ParseErrorKind::InvalidLabel(_))
  assert_eq(e7.span.start.column, 9)

  let e8 = expect_parse_error(@syntax.parse_file("[string]!: 1"))
  assert_true(e8.kind is @syntax.ParseErrorKind::InvalidLabel(_))
  assert_eq(e8.span.start.column, 9)
}

///|
test "negative: rejects list elements after ellipsis" {
  let e1 = expect_expr_parse_error(@syntax.parse_expr("[..., 1]"))
  assert_true(e1.kind is @syntax.ParseErrorKind::InvalidExpr(_))
  assert_eq(e1.span.start.line, 1)
  assert_eq(e1.span.start.column, 7)

  let e2 = expect_expr_parse_error(@syntax.parse_expr("[...int, 2]"))
  assert_true(e2.kind is @syntax.ParseErrorKind::InvalidExpr(_))
  assert_eq(e2.span.start.column, 10)

  let e3 = expect_expr_parse_error(@syntax.parse_expr("[\n  1,\n  ...\n  2\n]"))
  assert_true(e3.kind is @syntax.ParseErrorKind::InvalidExpr(_))
  assert_eq(e3.span.start.line, 4)
  assert_eq(e3.span.start.column, 3)

  let e4 = expect_expr_parse_error(@syntax.parse_expr("[..., ...]"))
  assert_true(e4.kind is @syntax.ParseErrorKind::InvalidExpr(_))
}

///|
test "negative: rejects invalid slices and empty index" {
  for bad in ["a[1:2:3]", "a[::]", "a[:1:2]", "a[1::]"] {
    let err = expect_expr_parse_error(@syntax.parse_expr(bad))
    assert_eq(err.kind, @syntax.ParseErrorKind::InvalidSlice)
  }
  let e_empty = expect_expr_parse_error(@syntax.parse_expr("a[]"))
  assert_true(e_empty.kind is @syntax.ParseErrorKind::InvalidExpr(_))
  assert_eq(e_empty.span.start.column, 2)
}

///|
test "negative: rejects empty parenthesized expression" {
  let err = expect_expr_parse_error(@syntax.parse_expr("()"))
  assert_true(err.kind is @syntax.ParseErrorKind::InvalidExpr(_))
  assert_eq(err.span.start.line, 1)
  assert_eq(err.span.start.column, 1)
}

///|
test "negative: parse_expr rejects trailing tokens and newline-split expressions" {
  let e1 = expect_expr_parse_error(@syntax.parse_expr("1 + 2 3"))
  assert_eq(
    e1.kind,
    @syntax.ParseErrorKind::UnexpectedToken("end of input", "'3'"),
  )
  assert_eq(e1.span.start.line, 1)
  assert_eq(e1.span.start.column, 7)

  let e2 = expect_expr_parse_error(@syntax.parse_expr("a\n+ b"))
  assert_eq(
    e2.kind,
    @syntax.ParseErrorKind::UnexpectedToken("end of input", "'+'"),
  )
  assert_eq(e2.span.start.line, 2)
  assert_eq(e2.span.start.column, 1)
}

///|
test "negative: rejects double commas and leading commas" {
  for bad in ["{ a: 1,, b: 2 }", "{ , a: 1 }", "[1,, 2]", "[, 1]", "f(1,, 2)"] {
    let err = expect_parse_error(@syntax.parse_file(bad))
    assert_true(err.kind is @syntax.ParseErrorKind::UnexpectedToken(_, _))
  }
}

///|
test "negative: rejects malformed let and comprehension clauses" {
  let e1 = expect_parse_error(@syntax.parse_file("let _ = 1"))
  assert_true(e1.kind is @syntax.ParseErrorKind::UnexpectedToken(_, _))

  let e2 = expect_parse_error(@syntax.parse_file("let x: 1"))
  assert_true(e2.kind is @syntax.ParseErrorKind::UnexpectedToken("'='", _))

  let e3 = expect_parse_error(@syntax.parse_file("for x xs { a: 1 }"))
  assert_true(e3.kind is @syntax.ParseErrorKind::UnexpectedToken("'in'", _))

  let e4 = expect_parse_error(@syntax.parse_file("for x in xs a: 1"))
  assert_true(e4.kind is @syntax.ParseErrorKind::UnexpectedToken("'{'", _))

  let e5 = expect_parse_error(@syntax.parse_file("let x\n= 1"))
  assert_true(e5.kind is @syntax.ParseErrorKind::UnexpectedToken("'='", _))
}

///|
test "negative: lexer errors surface as SyntaxError::Lex in parse_file, parse_expr, and format" {
  match @syntax.parse_file("a: \"unterminated") {
    Err(@syntax.SyntaxError::Lex(err)) => {
      assert_eq(err.kind, @syntax.LexErrorKind::UnterminatedString)
      assert_eq(err.span.start.line, 1)
      assert_eq(err.span.start.column, 4)
    }
    _ => fail("expected SyntaxError::Lex from parse_file")
  }
  match @syntax.parse_expr("'unterminated") {
    Err(@syntax.SyntaxError::Lex(err)) =>
      assert_eq(err.kind, @syntax.LexErrorKind::UnterminatedBytes)
    _ => fail("expected SyntaxError::Lex from parse_expr")
  }
  match @syntax.format("@bad(unclosed") {
    Err(@syntax.SyntaxError::Lex(err)) =>
      assert_eq(err.kind, @syntax.LexErrorKind::UnterminatedAttribute)
    _ => fail("expected SyntaxError::Lex from format")
  }
}

///|
test "negative: recursion depth guard rejects deeply nested structs" {
  // Moderate nesting below the limit succeeds cleanly across all targets
  let sb_ok = StringBuilder()
  for _ in 0..<80 {
    sb_ok.write_string("{a:")
  }
  sb_ok.write_string("1")
  for _ in 0..<80 {
    sb_ok.write_char('}')
  }
  let _ = must_parse_file(sb_ok.to_string())

  let sb_struct = StringBuilder()
  for _ in 0..<150 {
    sb_struct.write_string("{a:")
  }
  sb_struct.write_string("1")
  for _ in 0..<150 {
    sb_struct.write_char('}')
  }
  let e_struct = expect_parse_error(@syntax.parse_file(sb_struct.to_string()))
  assert_eq(e_struct.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // Aliased struct nesting exercises full decl -> field -> label_or_expr -> primary path
  let sb_alias = StringBuilder()
  for _ in 0..<150 {
    sb_alias.write_string("{a: X=")
  }
  sb_alias.write_string("1")
  for _ in 0..<150 {
    sb_alias.write_char('}')
  }
  let e_alias = expect_parse_error(@syntax.parse_file(sb_alias.to_string()))
  assert_eq(e_alias.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // Bare embedded structs
  let sb_embed = StringBuilder()
  for _ in 0..<150 {
    sb_embed.write_char('{')
  }
  sb_embed.write_string("a: 1")
  for _ in 0..<150 {
    sb_embed.write_char('}')
  }
  let e_embed = expect_parse_error(@syntax.parse_file(sb_embed.to_string()))
  assert_eq(e_embed.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: recursion depth guard rejects deeply nested comprehensions" {
  let sb_comp = StringBuilder()
  for _ in 0..<150 {
    sb_comp.write_string("if x {")
  }
  sb_comp.write_string("a: 1")
  for _ in 0..<150 {
    sb_comp.write_char('}')
  }
  let e_comp = expect_parse_error(@syntax.parse_file(sb_comp.to_string()))
  assert_eq(e_comp.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: recursion depth guard rejects deeply nested lists" {
  let sb_list = StringBuilder()
  for _ in 0..<150 {
    sb_list.write_char('[')
  }
  sb_list.write_char('1')
  for _ in 0..<150 {
    sb_list.write_char(']')
  }
  let e_list = expect_expr_parse_error(@syntax.parse_expr(sb_list.to_string()))
  assert_eq(e_list.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: recursion depth guard rejects deeply nested parentheses" {
  let sb_paren = StringBuilder()
  for _ in 0..<150 {
    sb_paren.write_char('(')
  }
  sb_paren.write_char('1')
  for _ in 0..<150 {
    sb_paren.write_char(')')
  }
  let e_paren = expect_expr_parse_error(
    @syntax.parse_expr(sb_paren.to_string()),
  )
  assert_eq(e_paren.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: recursion depth guard rejects deeply nested calls" {
  let sb_call = StringBuilder()
  for _ in 0..<150 {
    sb_call.write_string("f(")
  }
  sb_call.write_char('1')
  for _ in 0..<150 {
    sb_call.write_char(')')
  }
  let e_call = expect_expr_parse_error(@syntax.parse_expr(sb_call.to_string()))
  assert_eq(e_call.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: recursion depth guard rejects deeply nested unary operators" {
  let sb_unary = StringBuilder()
  for _ in 0..<150 {
    sb_unary.write_char('-')
  }
  sb_unary.write_char('1')
  let e_unary = expect_expr_parse_error(
    @syntax.parse_expr(sb_unary.to_string()),
  )
  assert_eq(e_unary.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: recursion depth guard rejects deeply nested string interpolations" {
  let sb_interp = StringBuilder()
  for _ in 0..<150 {
    sb_interp.write_string("\"\\(")
  }
  sb_interp.write_char('1')
  for _ in 0..<150 {
    sb_interp.write_string(")\"")
  }
  let e_interp = expect_expr_parse_error(
    @syntax.parse_expr(sb_interp.to_string()),
  )
  assert_eq(e_interp.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: recursion depth guard rejects 300-deep nesting across all recursive constructs" {
  // 300 nested `!` unary operators
  let sb_bang = StringBuilder()
  for _ in 0..<300 {
    sb_bang.write_char('!')
  }
  sb_bang.write_string("true")
  let e_bang = expect_expr_parse_error(@syntax.parse_expr(sb_bang.to_string()))
  assert_eq(e_bang.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // 300 nested `(` parentheses
  let sb_paren = StringBuilder()
  for _ in 0..<300 {
    sb_paren.write_char('(')
  }
  sb_paren.write_char('1')
  for _ in 0..<300 {
    sb_paren.write_char(')')
  }
  let e_paren = expect_expr_parse_error(
    @syntax.parse_expr(sb_paren.to_string()),
  )
  assert_eq(e_paren.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // 300 nested `{` structs
  let sb_struct = StringBuilder()
  for _ in 0..<300 {
    sb_struct.write_string("{a:")
  }
  sb_struct.write_char('1')
  for _ in 0..<300 {
    sb_struct.write_char('}')
  }
  let e_struct = expect_parse_error(@syntax.parse_file(sb_struct.to_string()))
  assert_eq(e_struct.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // 300 nested `[` lists
  let sb_list = StringBuilder()
  for _ in 0..<300 {
    sb_list.write_char('[')
  }
  sb_list.write_char('1')
  for _ in 0..<300 {
    sb_list.write_char(']')
  }
  let e_list = expect_expr_parse_error(@syntax.parse_expr(sb_list.to_string()))
  assert_eq(e_list.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // 300 nested string interpolations
  let sb_sinterp = StringBuilder()
  for _ in 0..<300 {
    sb_sinterp.write_string("\"\\(")
  }
  sb_sinterp.write_char('1')
  for _ in 0..<300 {
    sb_sinterp.write_string(")\"")
  }
  let e_sinterp = expect_expr_parse_error(
    @syntax.parse_expr(sb_sinterp.to_string()),
  )
  assert_eq(e_sinterp.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // 300 nested bytes interpolations
  let sb_binterp = StringBuilder()
  for _ in 0..<300 {
    sb_binterp.write_string("'\\(")
  }
  sb_binterp.write_char('1')
  for _ in 0..<300 {
    sb_binterp.write_string(")'")
  }
  let e_binterp = expect_expr_parse_error(
    @syntax.parse_expr(sb_binterp.to_string()),
  )
  assert_eq(e_binterp.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // 300 nested index & slice expressions
  let sb_idx = StringBuilder()
  for _ in 0..<300 {
    sb_idx.write_string("a[")
  }
  sb_idx.write_char('0')
  for _ in 0..<300 {
    sb_idx.write_char(']')
  }
  let e_idx = expect_expr_parse_error(@syntax.parse_expr(sb_idx.to_string()))
  assert_eq(e_idx.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  let sb_slice = StringBuilder()
  for _ in 0..<300 {
    sb_slice.write_string("a[0:")
  }
  sb_slice.write_char('1')
  for _ in 0..<300 {
    sb_slice.write_char(']')
  }
  let e_slice = expect_expr_parse_error(
    @syntax.parse_expr(sb_slice.to_string()),
  )
  assert_eq(e_slice.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // 300 nested list comprehensions & struct comprehensions
  let sb_lcomp = StringBuilder()
  for _ in 0..<300 {
    sb_lcomp.write_string("[for x in ")
  }
  sb_lcomp.write_string("[1]")
  for _ in 0..<300 {
    sb_lcomp.write_string(" { x }]")
  }
  let e_lcomp = expect_expr_parse_error(
    @syntax.parse_expr(sb_lcomp.to_string()),
  )
  assert_eq(e_lcomp.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  let sb_scomp = StringBuilder()
  for _ in 0..<300 {
    sb_scomp.write_string("for x in xs { ")
  }
  sb_scomp.write_string("a: 1")
  for _ in 0..<300 {
    sb_scomp.write_string(" }")
  }
  let e_scomp = expect_parse_error(@syntax.parse_file(sb_scomp.to_string()))
  assert_eq(e_scomp.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // Mixed binary-precedence amplification: 7 precedence levels * nesting
  let sb_bin = StringBuilder()
  for _ in 0..<300 {
    sb_bin.write_string("1 | 2 & 3 || 4 && 5 == 6 + 7 * (")
  }
  sb_bin.write_char('8')
  for _ in 0..<300 {
    sb_bin.write_char(')')
  }
  let e_bin = expect_expr_parse_error(@syntax.parse_expr(sb_bin.to_string()))
  assert_eq(e_bin.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // Deep dynamic field labels (paren, interp, pattern)
  let sb_dyn_p = StringBuilder()
  for _ in 0..<300 {
    sb_dyn_p.write_char('(')
  }
  sb_dyn_p.write_char('k')
  for _ in 0..<300 {
    sb_dyn_p.write_char(')')
  }
  sb_dyn_p.write_string(": 1")
  let e_dyn_p = expect_parse_error(@syntax.parse_file(sb_dyn_p.to_string()))
  assert_eq(e_dyn_p.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "depth guard leaves depth balanced across flat chains within limit" {
  // 64 chained binary additions parse and format cleanly, and parser depth
  // returns to 0 afterward so subsequent deep sibling blocks still succeed.
  let sb_add = StringBuilder()
  sb_add.write_string("a: 1")
  for _ in 0..<64 {
    sb_add.write_string(" + 1")
  }
  sb_add.write_string("\nb: ")
  for _ in 0..<80 {
    sb_add.write_string("{x:")
  }
  sb_add.write_char('1')
  for _ in 0..<80 {
    sb_add.write_char('}')
  }
  let file_add = must_parse_file(sb_add.to_string())
  assert_eq(file_add.decls.length(), 2)
  let _ = must_format(sb_add.to_string())

  // 200 sequential sibling blocks verify depth decrements cleanly after each block
  let sb_sib = StringBuilder()
  for i in 0..<200 {
    sb_sib.write_string("f\{i}: { x: (1 + 2), y: [3, 4], z: \"\\(5)\" }\n")
  }
  let file_sib = must_parse_file(sb_sib.to_string())
  assert_eq(file_sib.decls.length(), 200)

  // 20 chained `.b[0](1)` groups (60 postfix AST nodes <= 128) parse & format cleanly
  let sb_post = StringBuilder()
  sb_post.write_char('a')
  for _ in 0..<20 {
    sb_post.write_string(".b[0](1)")
  }
  let expr_post = must_parse_expr(sb_post.to_string())
  let _ = @syntax.format_expr(expr_post)

  // Exact boundary: 128 chained `+` and 128 chained selectors succeed cleanly,
  // while 129 fail with MaxDepthExceeded(128).
  let sb_add_128 = StringBuilder()
  sb_add_128.write_char('1')
  for _ in 0..<128 {
    sb_add_128.write_string("+1")
  }
  let _ = must_parse_expr(sb_add_128.to_string())
  let _ = must_format("a: \{sb_add_128.to_string()}")
  sb_add_128.write_string("+1")
  let e_add_129 = expect_expr_parse_error(
    @syntax.parse_expr(sb_add_128.to_string()),
  )
  assert_eq(e_add_129.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  let sb_sel_128 = StringBuilder()
  sb_sel_128.write_char('x')
  for _ in 0..<128 {
    sb_sel_128.write_string(".f")
  }
  let _ = must_parse_expr(sb_sel_128.to_string())
  let _ = must_format("a: \{sb_sel_128.to_string()}")
  sb_sel_128.write_string(".f")
  let e_sel_129 = expect_expr_parse_error(
    @syntax.parse_expr(sb_sel_128.to_string()),
  )
  assert_eq(e_sel_129.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: depth guard caps long left-leaning binary and postfix chains" {
  // 300 chained `+` operators (`a: 1+1+...+1`) fail cleanly in both parse_file and format
  let sb_add = StringBuilder()
  sb_add.write_string("a: 1")
  for _ in 0..<300 {
    sb_add.write_string("+1")
  }
  let add_src = sb_add.to_string()
  let e_add = expect_parse_error(@syntax.parse_file(add_src))
  assert_eq(e_add.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
  match @syntax.format(add_src) {
    Err(@syntax.SyntaxError::Parse(err)) =>
      assert_eq(err.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
    _ =>
      fail(
        "expected SyntaxError::Parse(MaxDepthExceeded) from format on 300 '+' chain",
      )
  }

  // 300 chained selectors (`a: x.f.f...`) fail cleanly in both parse_file and format
  let sb_sel = StringBuilder()
  sb_sel.write_string("a: x")
  for _ in 0..<300 {
    sb_sel.write_string(".f")
  }
  let sel_src = sb_sel.to_string()
  let e_sel = expect_parse_error(@syntax.parse_file(sel_src))
  assert_eq(e_sel.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
  match @syntax.format(sel_src) {
    Err(@syntax.SyntaxError::Parse(err)) =>
      assert_eq(err.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
    _ =>
      fail(
        "expected SyntaxError::Parse(MaxDepthExceeded) from format on 300 selector chain",
      )
  }

  // 300 chained index, slice, and call postfix operations also fail cleanly
  let sb_idx = StringBuilder()
  sb_idx.write_char('a')
  for _ in 0..<300 {
    sb_idx.write_string("[0]")
  }
  let e_idx = expect_expr_parse_error(@syntax.parse_expr(sb_idx.to_string()))
  assert_eq(e_idx.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  let sb_slice = StringBuilder()
  sb_slice.write_char('a')
  for _ in 0..<300 {
    sb_slice.write_string("[:]")
  }
  let e_slice = expect_expr_parse_error(
    @syntax.parse_expr(sb_slice.to_string()),
  )
  assert_eq(e_slice.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  let sb_call = StringBuilder()
  sb_call.write_char('f')
  for _ in 0..<300 {
    sb_call.write_string("()")
  }
  let e_call = expect_expr_parse_error(@syntax.parse_expr(sb_call.to_string()))
  assert_eq(e_call.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))

  // Quadratic paren + binary amplification (`((((1)+1...)+1...)...)`) is bounded by AST height
  let sb_quad = StringBuilder()
  for _ in 0..<32 {
    sb_quad.write_char('(')
  }
  sb_quad.write_char('1')
  for _ in 0..<32 {
    sb_quad.write_string(")+1+1+1+1+1")
  }
  let quad_src = "a: \{sb_quad.to_string()}"
  let e_quad = expect_parse_error(@syntax.parse_file(quad_src))
  assert_eq(e_quad.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
  match @syntax.format(quad_src) {
    Err(@syntax.SyntaxError::Parse(err)) =>
      assert_eq(err.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
    _ =>
      fail(
        "expected SyntaxError::Parse(MaxDepthExceeded) from format on paren+binary amplification",
      )
  }

  // Mixed precedence amplification (`1 + (2 * ... * 2) + 1 + ...`) is bounded by AST height
  let sb_mix = StringBuilder()
  sb_mix.write_string("1 + 2")
  for _ in 0..<80 {
    sb_mix.write_string(" * 2")
  }
  for _ in 0..<80 {
    sb_mix.write_string(" + 1")
  }
  let e_mix = expect_expr_parse_error(@syntax.parse_expr(sb_mix.to_string()))
  assert_eq(e_mix.kind, @syntax.ParseErrorKind::MaxDepthExceeded(128))
}

///|
test "negative: parse_expr rejects empty input with UnexpectedEof" {
  let err = expect_expr_parse_error(@syntax.parse_expr("   // nothing\n"))
  assert_eq(err.kind, @syntax.ParseErrorKind::UnexpectedEof("expression"))
  assert_eq(err.span.start.line, 2)
  assert_eq(err.span.start.column, 1)
}

///|
test "absolute predeclared spelling is regular expression; reserved bare labels are not bindings" {
  for n in ["__string", "__int", "__close", "__madeUp"] {
    assert_true(
      must_parse_expr(n)
      is @syntax.Expr::Ident(_, @syntax.IdentKind::Regular, _),
    )
  }
  assert_true(
    must_parse_expr("_local")
    is @syntax.Expr::Ident(_, @syntax.IdentKind::Hidden, _),
  )
  assert_true(
    must_parse_expr("_")
    is @syntax.Expr::Ident(_, @syntax.IdentKind::Regular, _),
  )
  for source in ["_: 5", "__int: 5", "__unknown: 5", "x: __close: 1"] {
    assert_true(@syntax.parse_file(source) is Err(_))
  }
  for
    source in ["\"_\": 5", "\"__int\": 5", "_#__foo: 1", "for _ in [1] {a: 1}"] {
    assert_true(@syntax.parse_file(source) is Ok(_))
  }
}
