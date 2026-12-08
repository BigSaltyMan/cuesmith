///|
fn y_int(n : Int32) -> @eval.Value {
  @eval.Value::Int(BigInt::from_int(n))
}

///|
fn y_field(name : String, value : @eval.Value) -> @eval.StructField {
  { name, kind: Regular, constraint: Normal, value, }
}

///|
fn y_struct(fields : Array[@eval.StructField]) -> @eval.Value {
  @eval.Value::Struct(@eval.StructValue::normalized(fields, [], [], false))
}

///|
fn y_list(elems : Array[@eval.Value]) -> @eval.Value {
  @eval.Value::List({ elems, tail: None, })
}

///|
test "yaml: empty and comment-only documents" {
  assert_eq(@codec.parse_yaml_value(""), Ok(@eval.Value::Null))
  assert_eq(
    @codec.parse_yaml_value("   \n\t\n# comment\n  # two"),
    Ok(@eval.Value::Null),
  )
  assert_eq(@codec.parse_yaml_value("---\n...\n"), Ok(@eval.Value::Null))
  assert_eq(
    @codec.parse_yaml_value("--- # header comment\n"),
    Ok(@eval.Value::Null),
  )
}

///|
test "yaml: Core Schema scalars and YAML 1.1 booleans stay strings" {
  let doc =
    #|n1: null
    #|n2: Null
    #|n3: NULL
    #|n4: ~
    #|n5:
    #|b1: true
    #|b2: True
    #|b3: TRUE
    #|b4: false
    #|b5: False
    #|b6: FALSE
    #|s_yes: yes
    #|s_no: No
    #|s_on: ON
    #|s_off: off
    #|s_y: y
    #|s_n: N
    #|i_dec: 42
    #|i_neg: -17
    #|i_pos: +99
    #|i_oct: 0o755
    #|i_hex: 0x1aF
    #|i_lead0: 0777
    #|i_big: 123456789012345678901234567890
    #|f1: 3.14
    #|f2: -0.5
    #|f3: .25
    #|f4: 1.
    #|f5: 1e5
    #|f6: +2.5E-2
    #|f_neg0: -0.0
  let parsed = @codec.parse_yaml_value(doc).unwrap()
  let expected = y_struct([
    y_field("n1", @eval.Value::Null),
    y_field("n2", @eval.Value::Null),
    y_field("n3", @eval.Value::Null),
    y_field("n4", @eval.Value::Null),
    y_field("n5", @eval.Value::Null),
    y_field("b1", @eval.Value::Bool(true)),
    y_field("b2", @eval.Value::Bool(true)),
    y_field("b3", @eval.Value::Bool(true)),
    y_field("b4", @eval.Value::Bool(false)),
    y_field("b5", @eval.Value::Bool(false)),
    y_field("b6", @eval.Value::Bool(false)),
    y_field("s_yes", @eval.Value::String("yes")),
    y_field("s_no", @eval.Value::String("No")),
    y_field("s_on", @eval.Value::String("ON")),
    y_field("s_off", @eval.Value::String("off")),
    y_field("s_y", @eval.Value::String("y")),
    y_field("s_n", @eval.Value::String("N")),
    y_field("i_dec", y_int(42)),
    y_field("i_neg", y_int(-17)),
    y_field("i_pos", y_int(99)),
    y_field("i_oct", y_int(493)),
    y_field("i_hex", y_int(431)),
    y_field("i_lead0", y_int(777)),
    y_field(
      "i_big",
      @eval.Value::Int(
        try! @string.parse_bigint("123456789012345678901234567890"),
      ),
    ),
    y_field("f1", @eval.Value::float(3.14)),
    y_field("f2", @eval.Value::float(-0.5)),
    y_field("f3", @eval.Value::float(0.25)),
    y_field("f4", @eval.Value::float(1.0)),
    y_field("f5", @eval.Value::float(100000.0)),
    y_field("f6", @eval.Value::float(0.025)),
    y_field("f_neg0", @eval.Value::float(0.0)),
  ])
  assert_eq(parsed, expected)
  // Verify Expr lowering evaluates identically to parse_yaml_value
  let expr = @codec.parse_yaml_expr(doc).unwrap()
  assert_eq(@eval.eval_expr(expr), expected)
}

///|
test "yaml: non-finite floats and excessive exponents rejected" {
  let bad = [
    ".inf", "-.inf", "+.inf", ".Inf", ".INF", ".nan", ".NaN", ".NAN", "1e100001",
  ]
  for src in bad {
    match @codec.parse_yaml_value(src) {
      Err(errs) => assert_eq(errs[0].kind, InvalidOp)
      Ok(_) => fail("expected InvalidOp for '\{src}'")
    }
  }
  assert_eq(
    @codec.parse_yaml_value("1e400"),
    Ok(@eval.Value::decimal(@eval.Decimal::parse("1e400").unwrap())),
  )
}

///|
test "yaml: CRLF line endings, document markers, and multi-doc rejection" {
  assert_eq(
    @codec.parse_yaml_value("---\r\na: 1\r\nb: two\r\n...\r\n"),
    Ok(
      y_struct([
        y_field("a", y_int(1)),
        y_field("b", @eval.Value::String("two")),
      ]),
    ),
  )
  assert_eq(@codec.parse_yaml_value("--- 42\n..."), Ok(y_int(42)))
  assert_eq(
    @codec.parse_yaml_value("--- \"inline\""),
    Ok(@eval.Value::String("inline")),
  )
  for
    multi in [
      "a: 1\n---\nb: 2\n", "---\na: 1\n---\nb: 2\n", "---\na: 1\n...\n---\nb: 2\n",
    ] {
    match @codec.parse_yaml_value(multi) {
      Err(errs) => {
        assert_eq(errs[0].kind, SyntaxError)
        assert_true(errs[0].message.contains("multi-document"))
      }
      Ok(_) => fail("expected multi-doc rejection")
    }
  }
}

///|
test "yaml: double-quoted and single-quoted strings with escapes and folding" {
  let dq = "\"a\\0\\a\\b\\t\\n\\v\\f\\r\\e\\ \\\"\\/\\\\\\N\\_\\L\\P\\x41\\u0042\\U0001F600\""
  let expected_dq = "a\u{0000}\u{0007}\u{0008}\t\n\u{000b}\u{000c}\r\u{001b} \"/\\\u{0085}\u{00a0}\u{2028}\u{2029}AB\u{1f600}"
  assert_eq(@codec.parse_yaml_value(dq), Ok(@eval.Value::String(expected_dq)))
  // Surrogate pair in \u escape
  assert_eq(
    @codec.parse_yaml_value("\"\\uD83D\\uDE00\""),
    Ok(@eval.Value::String("\u{1f600}")),
  )
  // Escaped newline line continuation + multiline folding
  let fold_doc =
    #|cont: "hello \
    #|  world"
    #|fold: "line1
    #|  line2
    #|
    #|  para2"
    #|sq: 'it''s
    #|  fine
    #|
    #|  ok'
    #|markers: "before
    #|---
    #|...
    #|after"
  assert_eq(
    @codec.parse_yaml_value(fold_doc),
    Ok(
      y_struct([
        y_field("cont", @eval.Value::String("hello world")),
        y_field("fold", @eval.Value::String("line1 line2\npara2")),
        y_field("sq", @eval.Value::String("it's fine\nok")),
        y_field("markers", @eval.Value::String("before --- ... after")),
      ]),
    ),
  )
  // Invalid escapes rejected
  for bad in ["\"\\q\"", "\"\\x4G\"", "\"\\uD800\"", "\"\\U00110000\""] {
    match @codec.parse_yaml_value(bad) {
      Err(errs) => assert_eq(errs[0].kind, SyntaxError)
      Ok(_) => fail("expected SyntaxError for '\{bad}'")
    }
  }
}

///|
test "yaml: block scalars (literal, folded, chomping, explicit indent, markers as data)" {
  let doc =
    #|lit_clip: | # comment on header
    #|  line1
    #|  line2
    #|lit_strip: |-
    #|  line1
    #|  line2
    #|lit_keep: |+
    #|  line1
    #|
    #|
    #|fold_clip: >
    #|  hello
    #|  world
    #|
    #|  next
    #|    indented
    #|  after
    #|fold_strip: >-
    #|  a
    #|  b
    #|fold_keep: >+
    #|  x
    #|
    #|explicit1: |2
    #|    two spaces
    #|  zero
    #|explicit2: |-2
    #|    kept
    #|explicit3: |2-
    #|    also
    #|with_markers: |
    #|  ---
    #|  data
    #|  ...
  assert_eq(
    @codec.parse_yaml_value(doc),
    Ok(
      y_struct([
        y_field("lit_clip", @eval.Value::String("line1\nline2\n")),
        y_field("lit_strip", @eval.Value::String("line1\nline2")),
        y_field("lit_keep", @eval.Value::String("line1\n\n\n")),
        y_field(
          "fold_clip",
          @eval.Value::String("hello world\nnext\n  indented\nafter\n"),
        ),
        y_field("fold_strip", @eval.Value::String("a b")),
        y_field("fold_keep", @eval.Value::String("x\n\n")),
        y_field("explicit1", @eval.Value::String("  two spaces\nzero\n")),
        y_field("explicit2", @eval.Value::String("  kept")),
        y_field("explicit3", @eval.Value::String("  also")),
        y_field("with_markers", @eval.Value::String("---\ndata\n...")),
      ]),
    ),
  )
  // Root block scalar containing --- and ... as data
  let root_block = "|\n  ---\n  hello\n  ...\n"
  assert_eq(
    @codec.parse_yaml_value(root_block),
    Ok(@eval.Value::String("---\nhello\n...\n")),
  )
}

///|
test "yaml: block mappings, compact sequences, map-in-seq, nested seq, multiline plain" {
  let doc =
    #|compact_seq:
    #|- a
    #|- b
    #|map_in_seq:
    #|  - name: first
    #|    count: 1
    #|  - name: second
    #|    items:
    #|    - x
    #|    - y
    #|nested_seq:
    #|  - - 1
    #|    - 2
    #|  -
    #|  - 3
    #|multiline: hello
    #|  world
    #|
    #|  para2
    #|empty_comment: # nothing here
    #|after: ok
  let parsed = @codec.parse_yaml_value(doc).unwrap()
  let expected = y_struct([
    y_field(
      "compact_seq",
      y_list([@eval.Value::String("a"), @eval.Value::String("b")]),
    ),
    y_field(
      "map_in_seq",
      y_list([
        y_struct([
          y_field("name", @eval.Value::String("first")),
          y_field("count", y_int(1)),
        ]),
        y_struct([
          y_field("name", @eval.Value::String("second")),
          y_field(
            "items",
            y_list([@eval.Value::String("x"), @eval.Value::String("y")]),
          ),
        ]),
      ]),
    ),
    y_field(
      "nested_seq",
      y_list([y_list([y_int(1), y_int(2)]), @eval.Value::Null, y_int(3)]),
    ),
    y_field("multiline", @eval.Value::String("hello world\npara2")),
    y_field("empty_comment", @eval.Value::Null),
    y_field("after", @eval.Value::String("ok")),
  ])
  assert_eq(parsed, expected)
}

///|
test "yaml: flow collections (nested, multiline, trailing comma, JSON-compatible)" {
  let doc =
    #|empty_map: {}
    #|empty_seq: []
    #|json_like: {"a":1,"b":[2,3,]}
    #|multiline_flow: {
    #|  k1: [
    #|    1,
    #|    true,
    #|    {nested: null,},
    #|  ],
    #|  k2: ,
    #|}
  let parsed = @codec.parse_yaml_value(doc).unwrap()
  let expected = y_struct([
    y_field("empty_map", y_struct([])),
    y_field("empty_seq", y_list([])),
    y_field(
      "json_like",
      y_struct([
        y_field("a", y_int(1)),
        y_field("b", y_list([y_int(2), y_int(3)])),
      ]),
    ),
    y_field(
      "multiline_flow",
      y_struct([
        y_field(
          "k1",
          y_list([
            y_int(1),
            @eval.Value::Bool(true),
            y_struct([y_field("nested", @eval.Value::Null)]),
          ]),
        ),
        y_field("k2", @eval.Value::Null),
      ]),
    ),
  ])
  assert_eq(parsed, expected)
}

///|
test "yaml: quoted keys and StringLit Expr lowering for CUE-special names" {
  let doc =
    #|"a:b": 1
    #|'c:d': 2
    #|"#Def": 3
    #|"_x": 4
    #|"_#Hidden": 5
    #|"null": 6
    #|"true": 7
    #|"<<": 8
    #|"": 9
  let expr = @codec.parse_yaml_expr(doc).unwrap()
  // Verify EVERY field label in AST is Label::StringLit (never Ident)
  match expr {
    @syntax.Expr::Struct(decls, _) => {
      assert_eq(decls.length(), 9)
      for d in decls {
        match d {
          @syntax.Decl::Field(labels, _, _, _) => {
            assert_eq(labels.length(), 1)
            match labels[0].label {
              @syntax.Label::StringLit(_, _) => ()
              _ => fail("expected Label::StringLit")
            }
          }
          _ => fail("expected Decl::Field")
        }
      }
    }
    _ => fail("expected Expr::Struct")
  }
  // Verify evaluating the Expr keeps ALL 9 keys as Regular Normal fields!
  let evaled = @eval.eval_expr(expr)
  let direct = @codec.parse_yaml_value(doc).unwrap()
  assert_eq(evaled, direct)
  match evaled {
    @eval.Value::Struct(s) => {
      assert_eq(s.fields.length(), 9)
      for f in s.fields {
        assert_eq(f.kind, Regular)
        assert_eq(f.constraint, Normal)
      }
    }
    _ => fail("expected Struct")
  }
}

///|
test "yaml: Core Schema explicit tags valid and invalid rejection" {
  let doc =
    #|s1: !!str 123
    #|s2: !!str true
    #|s3: !!str
    #|n1: !!null ""
    #|n2: !!null ~
    #|b1: !!bool "true"
    #|b2: !!bool False
    #|i1: !!int "42"
    #|i2: !!int "0x10"
    #|i3: !!int "0o10"
    #|f1: !!float "3.5"
    #|f2: !!float 42
    #|q1: !!seq [1, 2]
    #|q2: !!seq
    #|  - 3
    #|m1: !!map {a: 1}
    #|m2: !!map
    #|  b: 2
    #|ml_str: !!str
    #|  999
  let parsed = @codec.parse_yaml_value(doc).unwrap()
  let expected = y_struct([
    y_field("s1", @eval.Value::String("123")),
    y_field("s2", @eval.Value::String("true")),
    y_field("s3", @eval.Value::String("")),
    y_field("n1", @eval.Value::Null),
    y_field("n2", @eval.Value::Null),
    y_field("b1", @eval.Value::Bool(true)),
    y_field("b2", @eval.Value::Bool(false)),
    y_field("i1", y_int(42)),
    y_field("i2", y_int(16)),
    y_field("i3", y_int(8)),
    y_field("f1", @eval.Value::float(3.5)),
    y_field("f2", @eval.Value::float(42.0)),
    y_field("q1", y_list([y_int(1), y_int(2)])),
    y_field("q2", y_list([y_int(3)])),
    y_field("m1", y_struct([y_field("a", y_int(1))])),
    y_field("m2", y_struct([y_field("b", y_int(2))])),
    y_field("ml_str", @eval.Value::String("999")),
  ])
  assert_eq(parsed, expected)
  // Verify Expr lowering also preserves !!float 42 as Float(42.0)
  let expr = @codec.parse_yaml_expr(doc).unwrap()
  assert_eq(@eval.eval_expr(expr), expected)
  // Invalid tag values and unknown tags
  for
    bad in [
      "!!int \"abc\"", "!!int 1.5", "!!bool \"yes\"", "!!null \"nope\"", "!!float \"xyz\"",
      "!!seq \"x\"", "!!seq {}", "!!map \"x\"", "!!map []", "!custom 1", "!!unknown 1",
    ] {
    match @codec.parse_yaml_value(bad) {
      Err(errs) => assert_eq(errs[0].kind, SyntaxError)
      Ok(_) => fail("expected SyntaxError for '\{bad}'")
    }
  }
  match @codec.parse_yaml_value("!!float \".inf\"") {
    Err(errs) => assert_eq(errs[0].kind, InvalidOp)
    Ok(_) => fail("expected InvalidOp for !!float .inf")
  }
}

///|
test "yaml: reject duplicate decoded keys, non-string/complex keys, and tabs" {
  // Duplicate decoded keys (block and flow)
  for
    dup in [
      "a: 1\n\"a\": 2\n", "\"a\\nb\": 1\n\"a\\x0ab\": 2\n", "{a: 1, 'a': 2}", "{\"k\": 1, \"\\u006b\": 2}",
    ] {
    match @codec.parse_yaml_value(dup) {
      Err(errs) => {
        assert_eq(errs[0].kind, SyntaxError)
        assert_true(errs[0].message.contains("duplicate YAML key"))
      }
      Ok(_) => fail("expected duplicate key error for '\{dup}'")
    }
  }
  // Complex / non-string keys
  for
    bad_key in [
      "? key\n: val\n", "[1]: 2\n", "{a: 1}: 2\n", "123: a\n", "true: a\n", "null: a\n",
      "{[1]: 2}", "{123: a}",
    ] {
    match @codec.parse_yaml_value(bad_key) {
      Err(errs) => assert_eq(errs[0].kind, SyntaxError)
      Ok(_) =>
        fail("expected SyntaxError for non-string/complex key '\{bad_key}'")
    }
  }
  // Tab indentation rejected
  for tab_src in ["\ta: 1\n", "a:\n\tb: 1\n", "a:\n  \tb: 1\n"] {
    match @codec.parse_yaml_value(tab_src) {
      Err(errs) => {
        assert_eq(errs[0].kind, SyntaxError)
        assert_true(errs[0].message.contains("tab indentation"))
      }
      Ok(_) => fail("expected tab indentation rejection")
    }
  }
}

///|
test "yaml: resource limits (source bytes, depth, ast nodes, output bytes)" {
  let base = @eval.EvalLimits::default()
  // max_source_bytes
  match
    @codec.parse_yaml_value("a: 1234567890", limits={
      ..base,
      max_source_bytes: 5,
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for max_source_bytes")
  }
  // max_depth (flow & block)
  match @codec.parse_yaml_value("[[[[1]]]]", limits={ ..base, max_depth: 3, }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for flow max_depth")
  }
  match
    @codec.parse_yaml_value("a:\n  b:\n    c:\n      d: 1\n", limits={
      ..base,
      max_depth: 3,
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for block max_depth")
  }
  // max_ast_nodes
  match
    @codec.parse_yaml_value("[1, 2, 3, 4, 5]", limits={
      ..base,
      max_ast_nodes: 3,
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for max_ast_nodes")
  }
  // max_output_bytes on serializer
  let val = y_struct([y_field("greeting", @eval.Value::String("hello world"))])
  let tiny_budget = @eval.EvalBudget::new({ ..base, max_output_bytes: 8, })
  match @codec.write_concrete_yaml_with_budget(val, tiny_budget) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for max_output_bytes")
  }
}

///|
test "yaml: deterministic serializer and parse round-trip" {
  let complex = y_struct([
    y_field("z", y_int(1)),
    y_field("a", @eval.Value::float(1.0)),
    y_field("neg_zero", @eval.Value::float(-0.0)),
    y_field("empty_obj", y_struct([])),
    y_field("empty_arr", y_list([])),
    y_field("null", @eval.Value::String("null")),
    y_field("true", @eval.Value::String("yes")),
    y_field("yes", @eval.Value::String("No")),
    y_field("on", @eval.Value::String("off")),
    y_field("123", @eval.Value::String("0x10")),
    y_field("#Def", @eval.Value::String("a: b")),
    y_field("<<", @eval.Value::String("x #y")),
    y_field("trailing_colon:", @eval.Value::String("val:")),
    y_field("padded", @eval.Value::String(" lead")),
    y_field("multiline", @eval.Value::String("line1\nline2")),
    y_field("plain_ok", @eval.Value::String("hello-world_1")),
    y_field(
      "nested",
      y_struct([
        y_field(
          "list",
          y_list([
            y_int(10),
            y_struct([
              y_field("k", @eval.Value::Bool(false)),
              y_field("v", @eval.Value::Null),
            ]),
            y_list([@eval.Value::String("deep")]),
          ]),
        ),
      ]),
    ),
  ])
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let yaml1 = @codec.write_concrete_yaml_with_budget(complex, budget).unwrap()
  let yaml2 = @codec.write_concrete_yaml_with_budget(
    complex,
    @eval.EvalBudget::new(@eval.EvalLimits::default()),
  ).unwrap()
  // Deterministic output
  assert_eq(yaml1, yaml2)
  // Float 1.0 preserves .0 and -0.0 normalizes to 0.0
  assert_true(yaml1.contains("a: 1.0"))
  assert_true(yaml1.contains("neg_zero: 0.0"))
  // Reserved/indicator/number keys & values are double-quoted
  assert_true(yaml1.contains("\"null\": \"null\""))
  assert_true(yaml1.contains("\"true\": \"yes\""))
  assert_true(yaml1.contains("\"yes\": \"No\""))
  assert_true(yaml1.contains("\"on\": \"off\""))
  assert_true(yaml1.contains("\"123\": \"0x10\""))
  assert_true(yaml1.contains("\"#Def\": \"a: b\""))
  assert_true(yaml1.contains("\"<<\": \"x #y\""))
  assert_true(yaml1.contains("plain_ok: hello-world_1"))
  // Exact round-trip back through parse_yaml_value (with -0.0 normalized to 0.0)
  let round_tripped = @codec.parse_yaml_value(yaml1).unwrap()
  assert_eq(round_tripped, complex)
}

///|
test "yaml: serializer bytes base64, non-regular omission, non-finite and non-concrete errors" {
  let raw_bytes = Bytes::from_array([b'h', b'e', b'l', b'l', b'o'])
  let val = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [
        y_field("data", @eval.Value::Bytes(raw_bytes)),
        { name: "#HiddenDef", kind: Def, constraint: Normal, value: y_int(1), },
        { name: "_secret", kind: Hidden, constraint: Normal, value: y_int(2), },
        { name: "opt", kind: Regular, constraint: Optional, value: y_int(3), },
      ],
      [],
      [],
      false,
    ),
  )
  let out = @codec.write_concrete_yaml_with_budget(
    val,
    @eval.EvalBudget::new(@eval.EvalLimits::default()),
  ).unwrap()
  assert_eq(out, "data: \"aGVsbG8=\"")
  // Decodes back as string per documented Base64 semantics
  assert_eq(
    @codec.parse_yaml_value(out),
    Ok(y_struct([y_field("data", @eval.Value::String("aGVsbG8="))])),
  )
  // Non-finite float rejected at Value::float construction and export
  let inf_val = @eval.Value::float(1.0 / 0.0)
  assert_true(inf_val.is_bottom())
  assert_eq(inf_val.errors()[0].kind, InvalidOp)
  match
    @codec.export_yaml_value_with_budget(
      inf_val,
      @eval.EvalBudget::new(@eval.EvalLimits::default()),
    ) {
    Err(errs) => assert_eq(errs[0].kind, InvalidOp)
    Ok(_) => fail("expected InvalidOp for Inf")
  }
  // Non-concrete value rejected
  match
    @codec.write_concrete_yaml_with_budget(
      @eval.Value::Top,
      @eval.EvalBudget::new(@eval.EvalLimits::default()),
    ) {
    Err(errs) => assert_eq(errs[0].kind, Incomplete)
    Ok(_) => fail("expected Incomplete for Top")
  }
  // BigInt output bytes guard
  let huge = BigInt::from_int(1) << 200
  let tiny = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 10,
  })
  match @codec.write_concrete_yaml_with_budget(@eval.Value::Int(huge), tiny) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for huge BigInt")
  }
}

///|
test "yaml: EOF block scalars, flow comments, verbatim/duplicate tags, BOM, AST budget, writer guards" {
  // 1. Block scalars at EOF without trailing newline emit no synthetic newline
  for style in ["|", "|+", "|-", ">", ">+", ">-"] {
    let doc = "k: \{style}\n  x"
    match @codec.parse_yaml_value(doc) {
      Ok(Struct(s)) => {
        assert_eq(s.fields.length(), 1)
        assert_eq(s.fields[0].name, "k")
        assert_eq(s.fields[0].value, @eval.Value::String("x"))
      }
      _ => fail("expected k=\"x\" for style \{style}")
    }
  }
  // With actual trailing newline at EOF, clip and keep preserve it while strip removes it
  match @codec.parse_yaml_value("k: |\n  x\n") {
    Ok(Struct(s)) => assert_eq(s.fields[0].value, @eval.Value::String("x\n"))
    _ => fail("expected k=\"x\\n\"")
  }
  match @codec.parse_yaml_value("k: |-\n  x\n") {
    Ok(Struct(s)) => assert_eq(s.fields[0].value, @eval.Value::String("x"))
    _ => fail("expected k=\"x\"")
  }
  match @codec.parse_yaml_value("k: |+\n  x\n\n") {
    Ok(Struct(s)) => assert_eq(s.fields[0].value, @eval.Value::String("x\n\n"))
    _ => fail("expected k=\"x\\n\\n\"")
  }

  // 2. Flow comment requires preceding horizontal whitespace or start-of-line
  match @codec.parse_yaml_value("[\"x\"#c\n]") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected SyntaxError for [\"x\"#c\\n]")
  }
  match @codec.parse_yaml_value("[\"x\" #c\n]") {
    Ok(List(l)) => assert_eq(l.elems, [@eval.Value::String("x")])
    _ => fail("expected [\"x\"] for [\"x\" #c\\n]")
  }

  // 3. Verbatim YAML 1.2 Core Schema tags & duplicate tag rejection
  assert_eq(
    @codec.parse_yaml_value("!<tag:yaml.org,2002:int> 1"),
    Ok(@eval.Value::Int(BigInt::from_int(1))),
  )
  assert_eq(
    @codec.parse_yaml_value("!<tag:yaml.org,2002:str> 42"),
    Ok(@eval.Value::String("42")),
  )
  match @codec.parse_yaml_value("!<tag:example.com,2026:custom> 1") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected SyntaxError on unknown verbatim tag")
  }
  match @codec.parse_yaml_value("{!!str !foo: 1}") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected SyntaxError on duplicate flow key tag")
  }
  match @codec.parse_yaml_value("!!str !foo: 1") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected SyntaxError on duplicate block key tag")
  }

  // 4. Leading UTF-8 BOM stripped at stream start, preserved inside quoted strings
  match @codec.parse_yaml_value("\u{FEFF}a: 1") {
    Ok(Struct(s)) => {
      assert_eq(s.fields.length(), 1)
      assert_eq(s.fields[0].name, "a")
      assert_eq(s.fields[0].value, @eval.Value::Int(BigInt::from_int(1)))
    }
    _ => fail("expected {a: 1} after stripping leading BOM")
  }
  assert_eq(
    @codec.parse_yaml_value("\"\u{FEFF}a\""),
    Ok(@eval.Value::String("\u{FEFF}a")),
  )

  // 5. Exact AST node accounting in parse_yaml_expr for unary minus ints & floats
  let one_node : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 1,
  }
  match @codec.parse_yaml_expr("-1", limits=one_node) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for -1 under max_ast_nodes=1")
  }
  match @codec.parse_yaml_expr("-1.5", limits=one_node) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for -1.5 under max_ast_nodes=1")
  }
  let two_nodes : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 2,
  }
  assert_true(@codec.parse_yaml_expr("-1", limits=two_nodes) is Ok(_))
  assert_true(@codec.parse_yaml_expr("-1.5", limits=two_nodes) is Ok(_))

  // 6. Writer quotes long numeric strings via O(n) lexical check and pre-checks max_output_bytes
  let long_digits = String::make(10000, '9')
  let tiny_out = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  })
  match
    @codec.write_concrete_yaml_with_budget(
      @eval.Value::String(long_digits),
      tiny_out,
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for long digit string under tiny cap")
  }
  let ok_budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_eq(
    @codec.write_concrete_yaml_with_budget(
      @eval.Value::String("0x1f"),
      ok_budget,
    ),
    Ok("\"0x1f\""),
  )
  assert_eq(
    @codec.write_concrete_yaml_with_budget(
      @eval.Value::String("0o77"),
      ok_budget,
    ),
    Ok("\"0o77\""),
  )
}

///|
test "YAML BOM string/key round-trip escaping and verbatim tag separator" {
  let ok_budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  // String("\u{FEFF}") exports as "\"\\uFEFF\"" and round-trips identically
  let bom_str = @eval.Value::String("\u{FEFF}")
  let exported_bom = @codec.write_concrete_yaml_with_budget(bom_str, ok_budget).unwrap()
  assert_eq(exported_bom, "\"\\uFEFF\"")
  assert_eq(@codec.parse_yaml_value(exported_bom + "\n"), Ok(bom_str))

  // Output byte accounting counts the 6 ASCII bytes of \uFEFF + 2 quote bytes = 8 bytes
  let cap7 = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 7,
  })
  match @codec.write_concrete_yaml_with_budget(bom_str, cap7) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for 8-byte \"\\uFEFF\" under cap 7")
  }
  let cap8 = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 8,
  })
  assert_eq(
    @codec.write_concrete_yaml_with_budget(bom_str, cap8),
    Ok("\"\\uFEFF\""),
  )

  // Struct with key "\u{FEFF}a" exports quoted & escaped and round-trips intact
  let bom_struct = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "\u{FEFF}a",
          kind: Regular,
          constraint: Normal,
          value: @eval.Value::Int(BigInt::from_int(1)),
        },
      ],
      [],
      [],
      false,
    ),
  )
  let exported_struct = @codec.write_concrete_yaml_with_budget(
    bom_struct, ok_budget,
  ).unwrap()
  assert_eq(exported_struct, "\"\\uFEFFa\": 1")
  assert_eq(@codec.parse_yaml_value(exported_struct), Ok(bom_struct))

  // Verbatim tag without separator must fail with SyntaxError
  match @codec.parse_yaml_value("!<tag:yaml.org,2002:int>1") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected SyntaxError for !<tag:yaml.org,2002:int>1")
  }
  // Valid verbatim tags with whitespace / flow delimiters / newline succeed
  assert_eq(
    @codec.parse_yaml_value("!<tag:yaml.org,2002:int> 1"),
    Ok(@eval.Value::Int(BigInt::from_int(1))),
  )
  assert_eq(
    @codec.parse_yaml_value("[!<tag:yaml.org,2002:null>, 1]"),
    Ok(
      @eval.Value::List({
        elems: [@eval.Value::Null, @eval.Value::Int(BigInt::from_int(1))],
        tail: None,
      }),
    ),
  )
  match @codec.parse_yaml_value("{a: !<tag:yaml.org,2002:null>}") {
    Ok(Struct(s)) => {
      assert_eq(s.fields.length(), 1)
      assert_eq(s.fields[0].name, "a")
      assert_eq(s.fields[0].value, @eval.Value::Null)
    }
    _ => fail("expected {a: null} for {a: !<tag:yaml.org,2002:null>}")
  }
  match @codec.parse_yaml_value("k: !<tag:yaml.org,2002:null>\n") {
    Ok(Struct(s)) => {
      assert_eq(s.fields.length(), 1)
      assert_eq(s.fields[0].name, "k")
      assert_eq(s.fields[0].value, @eval.Value::Null)
    }
    _ => fail("expected {k: null} for k: !<tag:yaml.org,2002:null>\\n")
  }
}

///|
test "YAML verbatim tag block vs flow delimiter context" {
  // In block context, flow indicators (',', ']', '}') are NOT valid separators after verbatim tag
  for
    bad in [
      "!<tag:yaml.org,2002:str>,x", "!<tag:yaml.org,2002:str>]x", "!<tag:yaml.org,2002:str>}x",
      "!<tag:yaml.org,2002:str>:,x",
    ] {
    match @codec.parse_yaml_value(bad) {
      Err(errs) => assert_eq(errs[0].kind, SyntaxError)
      Ok(_) => fail("expected SyntaxError in block context for '\{bad}'")
    }
  }
  // With space separator in block context, ",x" is parsed as a plain scalar string
  assert_eq(
    @codec.parse_yaml_value("!<tag:yaml.org,2002:str> ,x"),
    Ok(@eval.Value::String(",x")),
  )
  // Empty node as block mapping key with verbatim tag + ':' followed by space
  match @codec.parse_yaml_value("!<tag:yaml.org,2002:str>: 1") {
    Ok(Struct(s)) => {
      assert_eq(s.fields.length(), 1)
      assert_eq(s.fields[0].name, "")
      assert_eq(s.fields[0].value, @eval.Value::Int(BigInt::from_int(1)))
    }
    _ => fail("expected {\"\": 1} for !<tag:yaml.org,2002:str>: 1")
  }
  // Verbatim null tag before ': ' passes verbatim-tag separator check (rejected only as non-string key)
  match @codec.parse_yaml_value("!<tag:yaml.org,2002:null>: 1") {
    Err(errs) => {
      assert_eq(errs[0].kind, SyntaxError)
      assert_true(errs[0].message.contains("non-string YAML mapping keys"))
    }
    Ok(_) =>
      fail("expected non-string key error for !<tag:yaml.org,2002:null>: 1")
  }
  // Flow context still allows ',', ']', '}' immediately after verbatim tag
  assert_eq(
    @codec.parse_yaml_value("[!<tag:yaml.org,2002:null>, 1]"),
    Ok(
      @eval.Value::List({
        elems: [@eval.Value::Null, @eval.Value::Int(BigInt::from_int(1))],
        tail: None,
      }),
    ),
  )
  match @codec.parse_yaml_value("{a: !<tag:yaml.org,2002:null>}") {
    Ok(Struct(s)) => {
      assert_eq(s.fields.length(), 1)
      assert_eq(s.fields[0].name, "a")
      assert_eq(s.fields[0].value, @eval.Value::Null)
    }
    _ => fail("expected {a: null} in flow mapping")
  }
}

///|
test "yaml: anchors and aliases (scalar, seq, map, redef, tags, root, stream)" {
  let y1 =
    #|base: &b
    #|  x: 1
    #|  y: [2, 3]
    #|copy: *b
    #|arr: &a
    #|  - 10
    #|  - 20
    #|arr_copy: *a
    #|t1: !!str &s1 123
    #|t2: &s2 !!str 456
    #|tags: [*s1, *s2]
  let expected1 = y_struct([
    y_field("arr", y_list([y_int(10), y_int(20)])),
    y_field("arr_copy", y_list([y_int(10), y_int(20)])),
    y_field(
      "base",
      y_struct([
        y_field("x", y_int(1)),
        y_field("y", y_list([y_int(2), y_int(3)])),
      ]),
    ),
    y_field(
      "copy",
      y_struct([
        y_field("x", y_int(1)),
        y_field("y", y_list([y_int(2), y_int(3)])),
      ]),
    ),
    y_field("t1", @eval.Value::String("123")),
    y_field("t2", @eval.Value::String("456")),
    y_field(
      "tags",
      y_list([@eval.Value::String("123"), @eval.Value::String("456")]),
    ),
  ])
  assert_eq(@codec.parse_yaml_value(y1), Ok(expected1))

  // Flow anchor & redefinition + empty anchor -> null
  assert_eq(
    @codec.parse_yaml_value("[&a 1, *a, &a 2, *a, &n , *n]"),
    Ok(
      y_list([
        y_int(1),
        y_int(1),
        y_int(2),
        y_int(2),
        @eval.Value::Null,
        @eval.Value::Null,
      ]),
    ),
  )

  // Root anchor with block mapping on following line
  assert_eq(
    @codec.parse_yaml_value("--- &root\na: 1\nb: 2\n"),
    Ok(y_struct([y_field("a", y_int(1)), y_field("b", y_int(2))])),
  )
  assert_eq(
    @codec.parse_yaml_value("- &item\n  k: 1\n- *item\n"),
    Ok(
      y_list([
        y_struct([y_field("k", y_int(1))]),
        y_struct([y_field("k", y_int(1))]),
      ]),
    ),
  )
}

///|
test "yaml: merge keys << (single, list, chained, multiple, override, quoted)" {
  let y =
    #|b1: &b1
    #|  a: 1
    #|  b: 2
    #|b2: &b2
    #|  b: 20
    #|  c: 30
    #|single:
    #|  <<: *b1
    #|  b: 99
    #|list_merge:
    #|  <<: [*b1, *b2]
    #|  c: 300
    #|chained: &ch
    #|  <<: *b1
    #|  d: 4
    #|chained2:
    #|  <<: *ch
    #|  e: 5
    #|multi_merge:
    #|  <<: {a: 1, b: 2}
    #|  <<: {b: 200, c: 3}
    #|flow_merge: {<<: *b1, x: 7}
    #|quoted_literal:
    #|  "<<": 123
    #|tagged_literal:
    #|  !!str <<: 456
    #|empty_merge:
    #|  <<: {}
  let v = @codec.parse_yaml_value(y).unwrap()
  let j = @codec.export_json_value(v).unwrap()
  assert_true(j.contains("\"single\":{\"a\":1,\"b\":99}"))
  assert_true(j.contains("\"list_merge\":{\"a\":1,\"b\":2,\"c\":300}"))
  assert_true(j.contains("\"chained2\":{\"a\":1,\"b\":2,\"d\":4,\"e\":5}"))
  assert_true(j.contains("\"multi_merge\":{\"a\":1,\"b\":200,\"c\":3}"))
  assert_true(j.contains("\"flow_merge\":{\"a\":1,\"b\":2,\"x\":7}"))
  assert_true(
    j.contains("\"quoted_literal\":{\"\\u003c\\u003c\":123}") ||
    j.contains("\"quoted_literal\":{\"\\u003C\\u003C\":123}") ||
    j.contains("\"quoted_literal\":{\"<<\":123}"),
  )
  // Assert exact field lookups instead of JSON escaping assumptions on '<'
  let v_quoted = @codec.parse_yaml_value("\"<<\": 123\n").unwrap()
  assert_eq(v_quoted, y_struct([y_field("<<", y_int(123))]))
  let v_tagged = @codec.parse_yaml_value("!!str <<: 456\n").unwrap()
  assert_eq(v_tagged, y_struct([y_field("<<", y_int(456))]))
  let v_empty = @codec.parse_yaml_value("<<: {}\n").unwrap()
  assert_eq(v_empty, y_struct([]))
}

///|
test "yaml: anchor/alias/merge fail-closed edge cases and billion-laughs guard" {
  // Unknown anchor
  match @codec.parse_yaml_value("a: *missing\n") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected unknown anchor error")
  }
  // Self-referencing anchor
  for cyc in ["a: &x\n  b: *x\n", "a: &x [*x]\n"] {
    match @codec.parse_yaml_value(cyc) {
      Err(errs) => assert_eq(errs[0].kind, SyntaxError)
      Ok(_) => fail("expected self-referencing anchor error for '\{cyc}'")
    }
  }
  // Alias as mapping key or alias with tag/anchor property
  for
    bad in [
      "*k: 1\n", "{*k: 1}", "a: &x 1\nb: !!str *x\n", "a: &x 1\nb: &y *x\n", "&\n",
      "a: *\n",
    ] {
    match @codec.parse_yaml_value(bad) {
      Err(errs) => assert_eq(errs[0].kind, SyntaxError)
      Ok(_) => fail("expected SyntaxError for '\{bad}'")
    }
  }
  // Invalid merge key values
  for
    bad_merge in ["<<: 123\n", "<<: [123]\n", "<<: null\n", "{<<: [{} , true]}"] {
    match @codec.parse_yaml_value(bad_merge) {
      Err(errs) => assert_eq(errs[0].kind, SyntaxError)
      Ok(_) => fail("expected merge error for '\{bad_merge}'")
    }
  }
  // Billion-laughs alias bomb stopped cleanly by EvalLimits.max_ast_nodes
  let bomb =
    #|a: &a ["lol", "lol", "lol", "lol", "lol", "lol", "lol", "lol", "lol"]
    #|b: &b [*a, *a, *a, *a, *a, *a, *a, *a, *a]
    #|c: &c [*b, *b, *b, *b, *b, *b, *b, *b, *b]
    #|d: &d [*c, *c, *c, *c, *c, *c, *c, *c, *c]
    #|e: [*d, *d, *d, *d, *d, *d, *d, *d, *d]
  match
    @codec.parse_yaml_value(bomb, limits={
      ..@eval.EvalLimits::default(),
      max_ast_nodes: 200,
    }) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit for alias bomb")
  }
}

///|
test "yaml: native multi-document stream values and exprs" {
  let stream_src =
    #|a: &x 1
    #|---
    #|<<: {b: *x}
    #|c: |
    #|  ---
    #|  inside block
    #|...
    #|--- 42
  let vals = @codec.parse_yaml_stream_values(stream_src).unwrap()
  assert_eq(vals.length(), 3)
  assert_eq(vals[0], y_struct([y_field("a", y_int(1))]))
  assert_eq(
    vals[1],
    y_struct([
      y_field("b", y_int(1)),
      y_field("c", @eval.Value::String("---\ninside block\n")),
    ]),
  )
  assert_eq(vals[2], y_int(42))

  let exprs = @codec.parse_yaml_stream_exprs("---\n---\na: 1\n---\n").unwrap()
  assert_eq(exprs.length(), 3)

  match @codec.parse_yaml_stream_values("...\n") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected leading ... error")
  }
  match @codec.parse_yaml_stream_values("a: 1\n...\nb: 2\n") {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected bare doc after ... error")
  }
}
