///|
fn mk_field(
  name : String,
  value : @eval.Value,
  kind~ : @syntax.IdentKind = Regular,
  constraint~ : @syntax.FieldConstraint = Normal,
) -> @eval.StructField {
  { name, kind, constraint, value, }
}

///|
fn mk_struct(fields : Array[@eval.StructField]) -> @eval.Value {
  @eval.Value::Struct(@eval.StructValue::normalized(fields, [], [], false))
}

///|
fn int_val(n : Int32) -> @eval.Value {
  @eval.Value::Int(BigInt::from_int(n))
}

///|
fn ascii_bytes(s : String) -> Bytes {
  let arr : Array[Byte] = []
  for ch in s {
    arr.push(ch.to_int().to_byte())
  }
  Bytes::from_array(arr)
}

///|
test "check_concrete: scalars, structs, lists, open list" {
  assert_eq(@codec.check_concrete(@eval.Value::Null), Ok(@eval.Value::Null))
  assert_eq(
    @codec.check_concrete(@eval.Value::Bool(true)),
    Ok(@eval.Value::Bool(true)),
  )
  assert_eq(@codec.check_concrete(int_val(42)), Ok(int_val(42)))
  assert_eq(
    @codec.check_concrete(@eval.Value::float(-0.0)),
    Ok(@eval.Value::float(0.0)),
  )
  assert_eq(
    @codec.check_concrete(@eval.Value::String("ok")),
    Ok(@eval.Value::String("ok")),
  )
  let open_list = @eval.Value::List({
    elems: [int_val(1), int_val(2)],
    tail: Some(@eval.Value::NumKind(@eval.NumBounds::of_kind(Int))),
  })
  assert_eq(
    @codec.check_concrete(open_list),
    Ok(@eval.Value::List({ elems: [int_val(1), int_val(2)], tail: None, })),
  )
  let bad_open_list = @eval.Value::List({
    elems: [@eval.Value::NumKind(@eval.NumBounds::of_kind(Int))],
    tail: Some(@eval.Value::Top),
  })
  match @codec.check_concrete(bad_open_list) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, Incomplete)
      assert_eq(errs[0].path, ["0"])
    }
    Ok(_) => fail("expected incomplete error on element 0")
  }
}

///|
test "check_concrete: defaults, ambiguous default, unresolved disjunction" {
  let with_default = @eval.Value::Disjunction(
    @eval.DisjunctionValue::new([
      { value: int_val(8080), is_default: true, },
      {
        value: @eval.Value::NumKind(@eval.NumBounds::of_kind(Int)),
        is_default: false,
      },
    ]),
  )
  assert_eq(@codec.check_concrete(with_default), Ok(int_val(8080)))
  let ambiguous = @eval.Value::Disjunction(
    @eval.DisjunctionValue::new([
      { value: int_val(1), is_default: true, },
      { value: int_val(2), is_default: true, },
    ]),
  )
  match @codec.check_concrete(ambiguous) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, AmbiguousDefault)
    }
    Ok(_) => fail("expected AmbiguousDefault")
  }
  let unresolved = @eval.Value::Disjunction(
    @eval.DisjunctionValue::new([
      { value: int_val(1), is_default: false, },
      { value: int_val(2), is_default: false, },
    ]),
  )
  match @codec.check_concrete(unresolved) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, Incomplete)
    }
    Ok(_) => fail("expected Incomplete on unresolved disjunction")
  }
}

///|
test "check_concrete: optional, hidden, def omission and required error" {
  let s = mk_struct([
    mk_field("keep", @eval.Value::String("yes")),
    mk_field(
      "opt",
      @eval.Value::StringKind(
        @eval.StringBounds::any(),
        @eval.RegexConstraints::empty(),
      ),
      constraint=Optional,
    ),
    mk_field("_hidden", @eval.Value::Top, kind=Hidden),
    mk_field("#Def", @eval.Value::BoolKind, kind=Def),
    mk_field("_#HDef", @eval.Value::Top, kind=HiddenDef),
  ])
  assert_eq(
    @codec.check_concrete(s),
    Ok(mk_struct([mk_field("keep", @eval.Value::String("yes"))])),
  )
  let missing_req = mk_struct([
    mk_field("host", @eval.Value::String("localhost")),
    mk_field(
      "port",
      @eval.Value::NumKind(@eval.NumBounds::of_kind(Int)),
      constraint=Required,
    ),
  ])
  match @codec.check_concrete(missing_req) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, MissingRequired)
      assert_eq(errs[0].path, ["port"])
    }
    Ok(_) => fail("expected MissingRequired")
  }
}

///|
test "check_concrete: multi-error collection with exact dot-paths" {
  let nested = mk_struct([
    mk_field("a", @eval.Value::BoolKind),
    mk_field(
      "b",
      mk_struct([
        mk_field("req", @eval.Value::Top, constraint=Required),
        mk_field(
          "items",
          @eval.Value::List({
            elems: [
              int_val(1),
              @eval.Value::NumKind(@eval.NumBounds::of_kind(Int)),
              @eval.bottom_err(ValueConflict, "boom"),
            ],
            tail: None,
          }),
        ),
      ]),
    ),
    mk_field("c", @eval.Value::Top),
  ])
  match @codec.check_concrete(nested) {
    Err(errs) => {
      assert_eq(errs.length(), 5)
      let paths = errs.map(fn(e) { e.format_path() })
      assert_eq(paths, ["a", "b.items.1", "b.items.2", "b.req", "c"])
      assert_eq(errs[0].kind, Incomplete)
      assert_eq(errs[1].kind, Incomplete)
      assert_eq(errs[2].kind, ValueConflict)
      assert_eq(errs[3].kind, MissingRequired)
      assert_eq(errs[4].kind, Incomplete)
    }
    Ok(_) => fail("expected 5 collected errors")
  }
}

///|
test "export_json_value: compact, indented, deterministic keys, big ints" {
  let big = try! @string.parse_bigint(
    "1234567890123456789012345678901234567890",
  )
  let val = mk_struct([
    mk_field("z", @eval.Value::Bool(false)),
    mk_field("a", @eval.Value::Int(big)),
    mk_field(
      "m",
      @eval.Value::List({
        elems: [@eval.Value::Null, @eval.Value::float(1.5)],
        tail: Some(@eval.Value::Top),
      }),
    ),
    mk_field("empty_obj", mk_struct([])),
    mk_field("empty_arr", @eval.Value::List({ elems: [], tail: None, })),
    mk_field("_ignored", @eval.Value::Top, kind=Hidden),
  ])
  assert_eq(
    @codec.export_json_value(val),
    Ok(
      "{\"a\":1234567890123456789012345678901234567890,\"empty_arr\":[],\"empty_obj\":{},\"m\":[null,1.5],\"z\":false}",
    ),
  )
  let small = mk_struct([
    mk_field("b", int_val(2)),
    mk_field("a", @eval.Value::List({ elems: [int_val(1)], tail: None, })),
  ])
  assert_eq(
    @codec.export_json_value(small, indent=2),
    Ok("{\n  \"a\": [\n    1\n  ],\n  \"b\": 2\n}"),
  )
}

///|
test "export_json_value: RFC 8259 string escaping" {
  let s = "\"\\\u{07}\u{08}\u{0b}\u{0c}\n\r\t\u{00}\u{1f}你好😀"
  assert_eq(
    @codec.export_json_value(@eval.Value::String(s)),
    Ok("\"\\\"\\\\\\u0007\\b\\u000b\\f\\n\\r\\t\\u0000\\u001f你好😀\""),
  )
}

///|
test "export_json_value: RFC 4648 base64 test vectors" {
  let vectors : Array[(String, String)] = [
    ("", "\"\""),
    ("f", "\"Zg==\""),
    ("fo", "\"Zm8=\""),
    ("foo", "\"Zm9v\""),
    ("foob", "\"Zm9vYg==\""),
    ("fooba", "\"Zm9vYmE=\""),
    ("foobar", "\"Zm9vYmFy\""),
  ]
  for pair in vectors {
    let (raw, expected) = pair
    assert_eq(
      @codec.export_json_value(@eval.Value::Bytes(ascii_bytes(raw))),
      Ok(expected),
    )
  }
}

///|
test "export_json_value: OutputBytesExceeded guardrail" {
  let limits = { ..@eval.EvalLimits::default(), max_output_bytes: 10, }
  match @codec.export_json_value(@eval.Value::String("0123456789"), limits~) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) => fail("expected OutputBytesExceeded, got \{out}")
  }
}

///|
test "validate_strict_json: accepts valid RFC 8259 JSON" {
  let doc =
    #|{
    #|  "name": "moon\tcue\/v1\u0020\uD83D\uDE00",
    #|  "count": 0,
    #|  "neg": -42,
    #|  "pi": 3.14159,
    #|  "sci": -1.5e+10,
    #|  "exp": 2E-3,
    #|  "ok": true,
    #|  "no": false,
    #|  "nil": null,
    #|  "nested": [1, {"k": []}, {}]
    #|}
  match @codec.validate_strict_json(doc) {
    Ok(@syntax.Expr::Struct(decls, _)) => {
      assert_eq(decls.length(), 10)
      match decls[0] {
        @syntax.Decl::Field(_, @syntax.Expr::String(s, _), _, _) =>
          assert_eq(s, "moon\tcue/v1 😀")
        _ => fail("expected decoded string field")
      }
      match decls[2] {
        @syntax.Decl::Field(
          _,
          @syntax.Expr::Unary(Minus, @syntax.Expr::Int("42", _), _),
          _,
          _,
        ) => ()
        _ => fail("expected Unary(Minus, Int(\"42\"))")
      }
    }
    Ok(_) => fail("expected Struct expr")
    Err(errs) => fail("unexpected error: \{errs[0].format()}")
  }
}

///|
test "validate_strict_json: rejects CUE-only syntax and invalid JSON with spans" {
  let invalid_inputs : Array[String] = [
    "// comment\n{}", "{a: 1}", "[1,]", "{\"a\": 1,}", "0x10", "1K", ".5", "1.",
    "'bytes'", "+1", "01", "-01", "NaN", "Infinity", "\"raw\nnewline\"", "\"\\a\"",
    "\"\\v\"", "\"\\uD800\"", "\"\\uDC00\"", "{} {}", "",
  ]
  for src in invalid_inputs {
    match @codec.validate_strict_json(src) {
      Err(errs) => {
        assert_eq(errs.length(), 1)
        assert_eq(errs[0].kind, SyntaxError)
        assert_true(errs[0].span is Some(_))
      }
      Ok(_) => fail("expected strict JSON rejection for: \{src}")
    }
  }
  // Verify exact 1-based line/column span on line 2
  match @codec.validate_strict_json("{\n  a: 1\n}") {
    Err(errs) =>
      match errs[0].span {
        Some(sp) => {
          assert_eq(sp.start.line, 2)
          assert_eq(sp.start.column, 3)
        }
        None => fail("expected span")
      }
    Ok(_) => fail("expected unquoted key error")
  }
}

///|
test "validate_strict_json: enforces source byte and depth limits" {
  let small_src = { ..@eval.EvalLimits::default(), max_source_bytes: 3, }
  match @codec.validate_strict_json("true", limits=small_src) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected SourceBytesExceeded")
  }
  let shallow = { ..@eval.EvalLimits::default(), max_depth: 2, }
  match @codec.validate_strict_json("[[[]]]", limits=shallow) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected MaxDepthExceeded")
  }
}

///|
test "format_value: scalars, bounds, regexes, defaults, disjunctions, Bottom" {
  assert_eq(@codec.format_value(@eval.Value::Top), "_")
  assert_eq(
    @codec.format_value(@eval.bottom_err(ValueConflict, "conflict")),
    "_|_",
  )
  assert_eq(@codec.format_value(@eval.Value::Null), "null")
  assert_eq(@codec.format_value(@eval.Value::BoolKind), "bool")
  assert_eq(@codec.format_value(@eval.Value::Bool(true)), "true")
  assert_eq(@codec.format_value(int_val(7)), "7")
  assert_eq(@codec.format_value(@eval.Value::float(1.0)), "1.0")
  assert_eq(@codec.format_value(@eval.Value::String("hi")), "\"hi\"")
  assert_eq(@codec.format_value(@eval.Value::Bytes(ascii_bytes("ab"))), "'ab'")
  let num_bound = @eval.NumBounds::from_bound(Ge, @eval.NumValue::int(0N)).unwrap()
  assert_eq(@codec.format_value(@eval.Value::NumKind(num_bound)), ">=0")
  let re = @eval.RegexConstraints::from_match("^[a-z]+$").unwrap()
  assert_eq(
    @codec.format_value(@eval.Value::StringKind(@eval.StringBounds::any(), re)),
    "=~\"^[a-z]+$\"",
  )
  let disj = @eval.Value::Disjunction(
    @eval.DisjunctionValue::new([
      { value: @eval.Value::String("dev"), is_default: true, },
      { value: @eval.Value::String("prod"), is_default: false, },
    ]),
  )
  assert_eq(@codec.format_value(disj), "*\"dev\" | \"prod\"")
}

///|
test "format_value: open/closed structs, field kinds, patterns, open/closed lists" {
  let open_list = @eval.Value::List({
    elems: [int_val(1), int_val(2)],
    tail: Some(@eval.Value::NumKind(@eval.NumBounds::of_kind(Int))),
  })
  assert_eq(@codec.format_value(open_list), "[1, 2, ...int]")
  let top_tail = @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), })
  assert_eq(@codec.format_value(top_tail), "[...]")
  let closed_struct = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [
        mk_field("a", int_val(1)),
        mk_field("b-c", @eval.Value::BoolKind, constraint=Optional),
        mk_field("req", @eval.Value::Top, constraint=Required),
        mk_field("#Def", int_val(2), kind=Def),
        mk_field("_hid", int_val(3), kind=Hidden),
      ],
      [
        {
          key_constraint: @eval.Value::StringKind(
            @eval.StringBounds::any(),
            @eval.RegexConstraints::empty(),
          ),
          value_constraint: @eval.Value::NumKind(@eval.NumBounds::of_kind(Int)),
          alias_name: None,
        },
      ],
      [{ fields: ["a", "b-c", "req"], patterns: [], allow_all: false, }],
      false,
    ),
  )
  let expected =
    #|close({
    #|  a: 1
    #|  "b-c"?: bool
    #|  req!: _
    #|  #Def: 2
    #|  _hid: 3
    #|  [string]: int
    #|})
  assert_eq(@codec.format_value(closed_struct), expected)
}

///|
test "format_value: aliased regex pattern and default conjunction precedence" {
  let re = @eval.RegexConstraints::from_match("^a").unwrap()
  let aliased = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [],
      [
        {
          key_constraint: @eval.Value::StringKind(@eval.StringBounds::any(), re),
          value_constraint: @eval.Value::NumKind(@eval.NumBounds::of_kind(Int)),
          alias_name: Some("K"),
        },
      ],
      [],
      false,
    ),
  )
  assert_eq(@codec.format_value(aliased), "{\n  [K= =~\"^a\"]: int\n}")
  let int_ge0 = @eval.NumBounds::of_kind(Int)
    .unify(@eval.NumBounds::from_bound(Ge, @eval.NumValue::int(0N)).unwrap())
    .unwrap()
  let def_conj = @eval.Value::Disjunction(
    @eval.DisjunctionValue::new([
      { value: @eval.Value::NumKind(int_ge0), is_default: true, },
      {
        value: @eval.Value::StringKind(
          @eval.StringBounds::any(),
          @eval.RegexConstraints::empty(),
        ),
        is_default: false,
      },
    ]),
  )
  assert_eq(@codec.format_value(def_conj), "*(int & >=0) | string")
}

///|
test "export_json_value: UTF-8 scalar key order for astral Unicode keys" {
  let s = mk_struct([
    mk_field("😀", int_val(2)),
    mk_field("\u{FFFD}", int_val(1)),
  ])
  assert_eq(@codec.export_json_value(s), Ok("{\"\u{FFFD}\":1,\"😀\":2}"))
}

///|
test "export_json_value: huge indent does not overflow byte_len (#7)" {
  let limits = { ..@eval.EvalLimits::default(), max_output_bytes: 64, }
  let nested_struct = mk_struct([
    mk_field("a", mk_struct([mk_field("b", int_val(1))])),
  ])
  match @codec.export_json_value(nested_struct, limits~, indent=2147483647) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) => fail("expected ResourceLimit on huge struct indent, got \{out}")
  }
  let nested_list = @eval.Value::List({
    elems: [@eval.Value::List({ elems: [int_val(1)], tail: None, })],
    tail: None,
  })
  match @codec.export_json_value(nested_list, limits~, indent=2147483647) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) => fail("expected ResourceLimit on huge list indent, got \{out}")
  }
}

///|
test "export_json_value: pre-checks max_output_bytes for large Bytes and BigInt (#8)" {
  let limits = { ..@eval.EvalLimits::default(), max_output_bytes: 64, }
  let big_bytes = Bytes::make(10000, b'a')
  match @codec.export_json_value(@eval.Value::Bytes(big_bytes), limits~) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) => fail("expected ResourceLimit on large Bytes, got \{out}")
  }
  let huge_pos = 1N << 100000
  match @codec.export_json_value(@eval.Value::Int(huge_pos), limits~) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) =>
      fail("expected ResourceLimit on huge positive BigInt, got \{out}")
  }
  let huge_neg = -huge_pos
  match @codec.export_json_value(@eval.Value::Int(huge_neg), limits~) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) =>
      fail("expected ResourceLimit on huge negative BigInt, got \{out}")
  }
  // Exact boundary checks for small Bytes and negative BigInt
  let lim6 = { ..@eval.EvalLimits::default(), max_output_bytes: 6, }
  let lim5 = { ..@eval.EvalLimits::default(), max_output_bytes: 5, }
  let three_bytes = ascii_bytes("foo") // "Zm9v" -> 6 bytes including quotes
  assert_eq(
    @codec.export_json_value(@eval.Value::Bytes(three_bytes), limits=lim6),
    Ok("\"Zm9v\""),
  )
  match @codec.export_json_value(@eval.Value::Bytes(three_bytes), limits=lim5) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(out) => fail("expected ResourceLimit at 5 bytes, got \{out}")
  }
  let lim3 = { ..@eval.EvalLimits::default(), max_output_bytes: 3, }
  let lim2 = { ..@eval.EvalLimits::default(), max_output_bytes: 2, }
  assert_eq(
    @codec.export_json_value(@eval.Value::Int(-16N), limits=lim3),
    Ok("-16"),
  )
  match @codec.export_json_value(@eval.Value::Int(-16N), limits=lim2) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(out) => fail("expected ResourceLimit at 2 bytes, got \{out}")
  }
}

///|
test "check_concrete: preserves ResourceLimit inside omitted fields and open list tail (#9)" {
  let rl = @eval.bottom_err(ResourceLimit, "eval step limit exceeded")
  let opt_rl = mk_struct([
    mk_field("ok", int_val(1)),
    mk_field("opt", rl, constraint=Optional),
  ])
  match @codec.check_concrete(opt_rl) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit from optional field")
  }
  let def_rl = mk_struct([
    mk_field("ok", int_val(1)),
    mk_field("#D", mk_struct([mk_field("inner", rl)]), kind=Def),
  ])
  match @codec.check_concrete(def_rl) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit from def field")
  }
  let hidden_rl = mk_struct([
    mk_field("ok", int_val(1)),
    mk_field("_h", rl, kind=Hidden),
  ])
  match @codec.check_concrete(hidden_rl) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit from hidden field")
  }
  let tail_rl = @eval.Value::List({ elems: [int_val(1)], tail: Some(rl), })
  match @codec.check_concrete(tail_rl) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit from open list tail")
  }
}

///|
test "format_value: preserves AND intersection of multiple closed_rules (#10)" {
  let schema_src = "close({[=~\"^x\"]: _}) & close({[=~\"z$\"]: _})"
  let val = @eval.eval_source(schema_src)
  let formatted = @codec.format_value(val)
  // Re-parsing formatted value must accept xz and reject xa and az
  match @codec.vet(formatted, "xz: 1") {
    Ok(v) => assert_eq(@codec.export_json_value(v), Ok("{\"xz\":1}"))
    Err(errs) => fail("expected xz to be accepted, got \{errs[0].format()}")
  }
  for bad_data in ["xa: 1", "az: 1"] {
    match @codec.vet(formatted, bad_data) {
      Ok(_) => fail("expected \{bad_data} to be rejected by \{formatted}")
      Err(errs) => {
        assert_eq(errs.length(), 1)
        assert_eq(errs[0].kind, FieldNotAllowed)
      }
    }
  }
  // Also preserve value constraints alongside multiple closed rules
  let constrained_src = "close({[=~\"^x\"]: int}) & close({[=~\"z$\"]: >0})"
  let cval = @eval.eval_source(constrained_src)
  let cfmt = @codec.format_value(cval)
  match @codec.vet(cfmt, "xz: 5") {
    Ok(v) => assert_eq(@codec.export_json_value(v), Ok("{\"xz\":5}"))
    Err(errs) => fail("expected xz: 5 to succeed, got \{errs[0].format()}")
  }
  match @codec.vet(cfmt, "xz: -1") {
    Ok(_) => fail("expected xz: -1 to fail bounds")
    Err(errs) => assert_eq(errs[0].kind, BoundsConflict)
  }
  match @codec.vet(cfmt, "xa: 5") {
    Ok(_) => fail("expected xa: 5 to fail closedness")
    Err(errs) => assert_eq(errs[0].kind, FieldNotAllowed)
  }
}

///|
test "check_concrete: O(n) dedup_errors preserves order on large error sets (#11)" {
  let raw_errs : Array[@eval.CueError] = []
  for i in 0..<1000 {
    let e = @eval.CueError::new(Incomplete, "err-\{i}")
    raw_errs.push(e)
    raw_errs.push(e)
  }
  let val = @eval.Value::Bottom(raw_errs)
  match @codec.check_concrete(val) {
    Err(errs) => {
      assert_eq(errs.length(), 1000)
      assert_eq(errs[0].message, "err-0")
      assert_eq(errs[999].message, "err-999")
    }
    Ok(_) => fail("expected deduplicated errors")
  }
  let list_elems : Array[@eval.Value] = []
  for _ in 0..<1000 {
    list_elems.push(@eval.Value::Top)
  }
  match
    @codec.check_concrete(@eval.Value::List({ elems: list_elems, tail: None, })) {
    Err(errs) => {
      assert_eq(errs.length(), 1000)
      assert_eq(errs[0].path, ["0"])
      assert_eq(errs[999].path, ["999"])
    }
    Ok(_) => fail("expected 1000 list incomplete errors")
  }
}

///|
test "check_concrete: dedup_errors preserves order on large shared messages without copying (#9a)" {
  let buf = StringBuilder()
  for _ in 0..<4096 {
    buf.write_string("0123456789abcdef")
  }
  let shared_msg = buf.to_string() // 64 KiB shared message
  let raw_errs : Array[@eval.CueError] = []
  for i in 0..<200 {
    let e : @eval.CueError = {
      path: ["item_\{i}"],
      kind: ValueConflict,
      message: shared_msg,
      span: None,
    }
    raw_errs.push(e)
    raw_errs.push(e)
  }
  // Distinct long messages sharing identical prefix/mid/suffix (differing at index 40)
  // to verify structural Eq collision handling inside hash buckets.
  let pad_a = String::make(40, 'a')
  let pad_b = String::make(200, 'b')
  let m1 = "\{pad_a}X\{pad_b}"
  let m2 = "\{pad_a}Y\{pad_b}"
  raw_errs.push(@eval.CueError::new(ValueConflict, m1))
  raw_errs.push(@eval.CueError::new(ValueConflict, m2))
  raw_errs.push(@eval.CueError::new(ValueConflict, m1))
  match @codec.check_concrete(@eval.Value::Bottom(raw_errs)) {
    Err(errs) => {
      assert_eq(errs.length(), 202)
      assert_eq(errs[0].path, ["item_0"])
      assert_eq(errs[199].path, ["item_199"])
      assert_eq(errs[200].message, m1)
      assert_eq(errs[201].message, m2)
    }
    Ok(_) => fail("expected 202 deduplicated errors")
  }
}

///|
test "export_json_value: BigInt exact critical-boundary pre-check (#9b)" {
  let lim2 = { ..@eval.EvalLimits::default(), max_output_bytes: 2, }
  assert_eq(
    @codec.export_json_value(@eval.Value::Int(99N), limits=lim2),
    Ok("99"),
  )
  assert_eq(
    @codec.export_json_value(@eval.Value::Int(-9N), limits=lim2),
    Ok("-9"),
  )
  match @codec.export_json_value(@eval.Value::Int(100N), limits=lim2) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) => fail("expected ResourceLimit for 100 under limit 2, got \{out}")
  }
  match @codec.export_json_value(@eval.Value::Int(-10N), limits=lim2) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(out) => fail("expected ResourceLimit for -10 under limit 2, got \{out}")
  }
  // Larger exact power-of-10 boundary (20 digits)
  let lim20 = { ..@eval.EvalLimits::default(), max_output_bytes: 20, }
  let max20 = try! @string.parse_bigint("99999999999999999999")
  let over20 = try! @string.parse_bigint("100000000000000000000")
  assert_eq(
    @codec.export_json_value(@eval.Value::Int(max20), limits=lim20),
    Ok("99999999999999999999"),
  )
  match @codec.export_json_value(@eval.Value::Int(over20), limits=lim20) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(out) =>
      fail("expected ResourceLimit for 10^20 under limit 20, got \{out}")
  }
}

///|
test "check_concrete: omitted #Unused does not starve tight max_eval_steps, propagates RL & unwraps single-branch disjunction (#9c, #11)" {
  // Large clean #Unused list must NOT exhaust a tight max_eval_steps budget
  let unused_elems : Array[@eval.Value] = []
  for i in 1..<=50 {
    unused_elems.push(int_val(i))
  }
  let val = mk_struct([
    mk_field("out", int_val(1)),
    mk_field(
      "#Unused",
      @eval.Value::List({ elems: unused_elems, tail: None, }),
      kind=Def,
    ),
  ])
  let tight = { ..@eval.EvalLimits::default(), max_eval_steps: 5, }
  assert_eq(@codec.export_json_value(val, limits=tight), Ok("{\"out\":1}"))
  // ResourceLimit inside an omitted field is still propagated even under tight budget
  let rl = @eval.bottom_err(ResourceLimit, "eval step limit exceeded")
  let with_omitted_rl = mk_struct([
    mk_field("out", int_val(1)),
    mk_field(
      "#Unused",
      @eval.Value::List({ elems: [int_val(1), rl], tail: None, }),
      kind=Def,
    ),
  ])
  match @codec.check_concrete(with_omitted_rl, limits=tight) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit from omitted #Unused field")
  }
  // ResourceLimit inside a disjunction branch is propagated immediately
  let disj_rl = @eval.Value::Disjunction(
    @eval.DisjunctionValue::new([
      { value: int_val(1), is_default: false, },
      { value: rl, is_default: false, },
    ]),
  )
  match @codec.check_concrete(disj_rl) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit from disjunction branch")
  }
  // Single-branch default_eliminated disjunction unwraps cleanly
  let single_disj = @eval.Value::Disjunction(
    @eval.DisjunctionValue::new(
      [{ value: int_val(42), is_default: false, }],
      default_eliminated=true,
    ),
  )
  assert_eq(@codec.check_concrete(single_disj), Ok(int_val(42)))
  assert_eq(@codec.export_json_value(single_disj), Ok("42"))
}

///|
test "Constrained / matchN: check_concrete, export_json_value, and format_value" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let int_kind = @eval.Value::NumKind(@eval.NumBounds::of_kind(Int))
  let str_kind = @eval.Value::StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::empty(),
  )
  let c_top = @eval.make_constrained(
    Top,
    [MatchN(int_val(1), [int_kind, str_kind])],
    budget,
  )
  assert_eq(@codec.format_value(c_top), "matchN(1, [int, string])")
  match @codec.check_concrete(c_top) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, Incomplete)
    }
    Ok(_) => fail("expected Incomplete for Top Constrained validator")
  }
  let c_pass = @eval.unify(c_top, int_val(42), budget)
  assert_eq(@codec.format_value(c_pass), "42 & matchN(1, [int, string])")
  assert_eq(@codec.check_concrete(c_pass), Ok(int_val(42)))
  assert_eq(@codec.export_json_value(c_pass), Ok("42"))
  let c_fail = @eval.unify(c_top, @eval.Value::Bool(true), budget)
  match @codec.check_concrete(c_fail) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) =>
      fail("expected ValueConflict when bool fails matchN(1, [int, string])")
  }
  // Disjunction inner inside Constrained gets parenthesized in format_value
  let raw_disj_constrained = @eval.Value::Constrained(
    @eval.Value::Disjunction(
      @eval.DisjunctionValue::new([
        { value: int_val(1), is_default: false, },
        { value: int_val(2), is_default: false, },
      ]),
    ),
    [MatchN(int_val(1), [int_kind])],
  )
  assert_eq(
    @codec.format_value(raw_disj_constrained),
    "(1 | 2) & matchN(1, [int])",
  )
}

///|
test "commit 3 hardening: omitted field Exhausted -> ResourceLimit and full FNV-1a dedup_errors" {
  // Deep (>128) omitted #Unused triggers scan Exhausted -> ResourceLimit
  let mut deep : @eval.Value = int_val(1)
  for _ in 0..<140 {
    deep = @eval.Value::List({ elems: [deep], tail: None, })
  }
  let with_deep_omitted = mk_struct([
    mk_field("ok", int_val(1)),
    mk_field("#TooDeep", deep, kind=Def),
  ])
  match @codec.check_concrete(with_deep_omitted) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit when omitted #TooDeep exhausts scan")
  }
  // Full FNV-1a dedup_errors distinguishes equal-length strings differing only in the middle
  let prefix = String::make(80, 'p')
  let suffix = String::make(80, 's')
  let raw_errs : Array[@eval.CueError] = []
  for i in 0..<300 {
    let mid = "\{i / 100}\{(i / 10) % 10}\{i % 10}"
    let msg = "\{prefix}\{mid}\{suffix}"
    let e = @eval.CueError::new(ValueConflict, msg)
    raw_errs.push(e)
    raw_errs.push(e)
  }
  match @codec.check_concrete(@eval.Value::Bottom(raw_errs)) {
    Err(errs) => {
      assert_eq(errs.length(), 300)
      assert_eq(errs[0].message, "\{prefix}000\{suffix}")
      assert_eq(errs[299].message, "\{prefix}299\{suffix}")
    }
    Ok(_) => fail("expected 300 deduplicated errors")
  }
}

///|
test "format_value formats ValidatorConstraint::Builtin variants" {
  let c_zero = @eval.Value::Constrained(Top, [
    Builtin("encoding/json", "Valid", []),
  ])
  assert_eq(@codec.format_value(c_zero), "json.Valid")
  let c_unique = @eval.Value::Constrained(Top, [
    Builtin("list", "UniqueItems", []),
  ])
  assert_eq(@codec.format_value(c_unique), "list.UniqueItems()")
  let c_one = @eval.Value::Constrained(Top, [
    Builtin("strings", "MinRunes", [int_val(3)]),
  ])
  assert_eq(@codec.format_value(c_one), "strings.MinRunes(3)")
  let c_multi = @eval.Value::Constrained(@eval.Value::String("abc"), [
    Builtin("encoding/json", "Validate", [@eval.Value::String("s"), int_val(2)]),
  ])
  assert_eq(@codec.format_value(c_multi), "\"abc\" & json.Validate(\"s\", 2)")
}

///|
test "indent_json_with_budget formats nested JSON and enforces limits" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_eq(@codec.indent_json_with_budget("{}", ">", "  ", budget), Ok("{}"))
  assert_eq(@codec.indent_json_with_budget("[]", ">", "  ", budget), Ok("[]"))
  assert_eq(
    @codec.indent_json_with_budget("  42  ", ">", "  ", budget),
    Ok("42  "),
  )
  // Verbatim escape spelling, number tokens, and trailing whitespace preserved
  assert_eq(
    @codec.indent_json_with_budget("\"\\u0061\"\n", "", "  ", budget),
    Ok("\"\\u0061\"\n"),
  )
  assert_eq(
    @codec.indent_json_with_budget(
      "{\"n\":1e+02,\"s\":\"\\u0061\"}\n", "", "  ", budget,
    ),
    Ok("{\n  \"n\": 1e+02,\n  \"s\": \"\\u0061\"\n}\n"),
  )
  let tiny_trailing = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 8,
  })
  match
    @codec.indent_json_with_budget("\"\\u0061\"\n", "", "  ", tiny_trailing) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit when trailing newline exceeds budget")
  }
  let raw = "{\"b\":1.00,\"a\":[true,-0,{\"k\":\"v\\n\"},{},[]]}"
  let expected = "{\n>  \"b\": 1.00,\n>  \"a\": [\n>    true,\n>    -0,\n>    {\n>      \"k\": \"v\\n\"\n>    },\n>    {},\n>    []\n>  ]\n>}"
  assert_eq(
    @codec.indent_json_with_budget(raw, ">", "  ", budget),
    Ok(expected),
  )
  // Invalid JSON rejected
  match @codec.indent_json_with_budget("[1,]", "", "  ", budget) {
    Err(errs) => assert_eq(errs[0].kind, SyntaxError)
    Ok(_) => fail("expected SyntaxError on trailing comma")
  }
  // Output byte budget enforced
  let tight = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 12,
  })
  match @codec.indent_json_with_budget("{\"a\":[1,2,3]}", ">>", "    ", tight) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on indented output exceeding limit")
  }
  // Depth budget enforced
  let shallow = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_depth: 2,
  })
  match @codec.indent_json_with_budget("[[[1]]]", "", "  ", shallow) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on depth limit")
  }
  // Long string and number tokens charge eval steps inside indent copy loops
  let long_str = "\"" + String::make(500, 'a') + "\""
  let low_steps_str = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 50,
  })
  match @codec.indent_json_with_budget(long_str, "", "  ", low_steps_str) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) =>
      fail(
        "expected ResourceLimit on long JSON string under low max_eval_steps",
      )
  }
  let long_num = String::make(500, '9')
  let low_steps_num = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 50,
  })
  match @codec.indent_json_with_budget(long_num, "", "  ", low_steps_num) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) =>
      fail(
        "expected ResourceLimit on long JSON number under low max_eval_steps",
      )
  }
  // String with many escapes charges 1 step per copied character (including escaped char)
  let esc_buf = StringBuilder()
  esc_buf.write_char('"')
  for _ in 0..<200 {
    esc_buf.write_string("\\n")
  }
  esc_buf.write_char('"')
  let escaped_str = esc_buf.to_string()
  let low_steps_esc = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_eval_steps: 50,
  })
  match @codec.indent_json_with_budget(escaped_str, "", "  ", low_steps_esc) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(_) =>
      fail(
        "expected ResourceLimit on escaped JSON string under low max_eval_steps",
      )
  }
}

///|
test "check_concrete_with_budget and export_json_value_with_budget thread validator" {
  let validator = fn(
    pkg : String,
    name : String,
    _args : Array[@eval.Value],
    cand : @eval.Value,
    _budget : @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult {
    if pkg == "testpkg" && name == "Positive" {
      match cand {
        Int(n) if n > 0N => Pass
        _ => Fail([@eval.CueError::new(ValueConflict, "must be positive")])
      }
    } else {
      Unknown
    }
  }
  let v_ok = @eval.Value::Constrained(int_val(5), [
    Builtin("testpkg", "Positive", []),
  ])
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  assert_eq(
    @codec.check_concrete_with_budget(v_ok, budget, validator~),
    Ok(int_val(5)),
  )
  assert_eq(
    @codec.export_json_value_with_budget(v_ok, budget, validator~),
    Ok("5"),
  )
  let v_bad = @eval.Value::Constrained(int_val(-1), [
    Builtin("testpkg", "Positive", []),
  ])
  match @codec.export_json_value_with_budget(v_bad, budget, validator~) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) => fail("expected ValueConflict from builtin validator")
  }
}

///|
test "format_value_with_budget: self-contained imports round-trip and alias collision" {
  let pkg_resolver = fn(
    pkg : String,
    fn_name : String,
    args : Array[@eval.Value],
    _budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    if pkg == "strings" && fn_name == "MinRunes" && args.length() == 1 {
      Some(
        @eval.Value::Constrained(
          @eval.Value::StringKind(
            @eval.StringBounds::any(),
            @eval.RegexConstraints::empty(),
          ),
          [@eval.ValidatorConstraint::Builtin("strings", "MinRunes", args)],
        ),
      )
    } else if pkg == "list" && fn_name == "UniqueItems" && args.is_empty() {
      Some(
        @eval.Value::Constrained(
          @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
          [@eval.ValidatorConstraint::Builtin("list", "UniqueItems", [])],
        ),
      )
    } else {
      None
    }
  }
  let validator = fn(
    pkg : String,
    fn_name : String,
    args : Array[@eval.Value],
    cand : @eval.Value,
    _budget : @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult {
    if pkg == "strings" && fn_name == "MinRunes" && args.length() == 1 {
      match (args[0], cand) {
        (Int(min), String(s)) => {
          let mut count = 0
          for _ in s {
            count += 1
          }
          if BigInt::from_int(count) >= min {
            Pass
          } else {
            Fail([@eval.CueError::new(ValueConflict, "too short")])
          }
        }
        _ => Pending
      }
    } else if pkg == "list" && fn_name == "UniqueItems" && args.is_empty() {
      match cand {
        List(l) if l.tail is None => Pass
        _ => Pending
      }
    } else {
      Unknown
    }
  }
  let cfg = @eval.EvalConfig::new(pkg_resolver~, validator_resolver=validator)
  // Case 1: plain self-contained import round-trip
  let src1 =
    #|import "strings"
    #|#User: {
    #|  name: strings.MinRunes(3)
    #|}
  let val1 = @eval.eval_source_with_config(src1, cfg)
  let budget1 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let formatted1 = match
    @codec.format_value_with_budget(val1, budget1, include_imports=true) {
    Ok(s) => s
    Err(errs) => fail("unexpected format error: \{errs[0].format()}")
  }
  assert_true(formatted1.has_prefix("import \"strings\"\n\n"))
  let reparsed1 = @eval.eval_source_with_config(formatted1, cfg)
  assert_eq(reparsed1, val1)
  // Case 2: field named `strings` forces deterministic alias `strings_1`
  let src2 =
    #|import s "strings"
    #|import "list"
    #|strings: "hi"
    #|name: s.MinRunes(3)
    #|tags: list.UniqueItems()
  let val2 = @eval.eval_source_with_config(src2, cfg)
  let budget2 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let formatted2 = match
    @codec.format_value_with_budget(val2, budget2, include_imports=true) {
    Ok(s) => s
    Err(errs) => fail("unexpected format error: \{errs[0].format()}")
  }
  assert_true(
    formatted2.contains("import (\n  \"list\"\n  strings_1 \"strings\"\n)\n\n"),
  )
  assert_true(formatted2.contains("strings_1.MinRunes(3)"))
  assert_true(formatted2.contains("list.UniqueItems()"))
  let reparsed2 = @eval.eval_source_with_config(formatted2, cfg)
  assert_eq(reparsed2, val2)
  // Verify checking a concrete candidate against reparsed2 enforces strings.MinRunes(3)
  let unified_bad = @eval.eval_sources_with_config(
    [formatted2, "name: \"ab\"\ntags: [1, 2]"],
    cfg,
  )
  match @codec.check_concrete(unified_bad, validator~) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) => fail("expected ValueConflict after round-trip")
  }
  let unified_ok = @eval.eval_sources_with_config(
    [formatted2, "name: \"abc\"\ntags: [1, 2]"],
    cfg,
  )
  assert_true(@codec.check_concrete(unified_ok, validator~) is Ok(_))
}

///|
test "format_value_with_budget: max_output_bytes and depth ResourceLimit" {
  let big_str = @eval.Value::String("abcdefghijklmnopqrstuvwxyz")
  let small_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 10,
  })
  match @codec.format_value_with_budget(big_str, small_budget) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) => fail("expected ResourceLimit, got \{s}")
  }
  // BigInt digit guard
  let mut big_n = 1N
  for _ in 0..<200 {
    big_n = big_n * 10N
  }
  let int_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 20,
  })
  match @codec.format_value_with_budget(@eval.Value::Int(big_n), int_budget) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) => fail("expected ResourceLimit for huge BigInt, got \{s}")
  }
  // Depth guard
  let nested = @eval.Value::List({
    elems: [
      @eval.Value::List({
        elems: [@eval.Value::List({ elems: [int_val(1)], tail: None, })],
        tail: None,
      }),
    ],
    tail: None,
  })
  let depth_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_depth: 2,
  })
  match @codec.format_value_with_budget(nested, depth_budget) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) => fail("expected ResourceLimit for deep list, got \{s}")
  }
}

///|
test "format_value_with_budget: list.Ascending and list.Descending auto-import and collision alias" {
  let make_cmp = fn(tag : String) -> @eval.Value {
    @eval.Value::Struct(
      @eval.StructValue::normalized(
        [
          {
            name: tag,
            kind: @syntax.IdentKind::Hidden,
            constraint: @syntax.FieldConstraint::Normal,
            value: @eval.Value::Null,
          },
        ],
        [],
        [],
        false,
      ),
    )
  }
  let pkg_value_resolver = fn(
    pkg : String,
    member_name : String,
    _budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    if pkg == "list" && member_name == "Ascending" {
      Some(make_cmp("_list.Ascending"))
    } else if pkg == "list" && member_name == "Descending" {
      Some(make_cmp("_list.Descending"))
    } else {
      None
    }
  }
  let cfg = @eval.EvalConfig::new(pkg_value_resolver~)

  // Plain case: import "list" and format list.Ascending / list.Descending
  let src1 =
    #|import "list"
    #|order: list.Ascending
    #|rev: list.Descending
  let val1 = @eval.eval_source_with_config(src1, cfg)
  assert_false(val1.is_bottom())
  // Unbudgeted format_value also formats comparator sentinels cleanly
  let plain = @codec.format_value(val1)
  assert_true(plain.contains("order: list.Ascending"))
  assert_true(plain.contains("rev: list.Descending"))
  assert_false(plain.contains("_list.Ascending"))

  let budget1 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let formatted1 = match
    @codec.format_value_with_budget(val1, budget1, include_imports=true) {
    Ok(s) => s
    Err(errs) => fail("unexpected format error: \{errs[0].format()}")
  }
  assert_true(formatted1.has_prefix("import \"list\"\n\n"))
  assert_true(formatted1.contains("order: list.Ascending"))
  assert_true(formatted1.contains("rev: list.Descending"))
  assert_false(formatted1.contains("_list.Ascending"))
  assert_eq(@eval.eval_source_with_config(formatted1, cfg), val1)

  // Collision case: field named `list` forces alias `list_1`
  let src2 =
    #|import list_pkg "list"
    #|list: "shadow"
    #|order: list_pkg.Ascending
    #|rev: list_pkg.Descending
  let val2 = @eval.eval_source_with_config(src2, cfg)
  assert_false(val2.is_bottom())
  let budget2 = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let formatted2 = match
    @codec.format_value_with_budget(val2, budget2, include_imports=true) {
    Ok(s) => s
    Err(errs) => fail("unexpected format error: \{errs[0].format()}")
  }
  assert_true(formatted2.has_prefix("import list_1 \"list\"\n\n"))
  assert_true(formatted2.contains("list: \"shadow\""))
  assert_true(formatted2.contains("order: list_1.Ascending"))
  assert_true(formatted2.contains("rev: list_1.Descending"))
  assert_eq(@eval.eval_source_with_config(formatted2, cfg), val2)
}

///|
test "format_value_with_budget: pre-allocation guards for NumKind BigInt bounds and escaped String/Bytes" {
  // 1000-digit BigInt inside NumKind lower, upper, and excluded bounds
  let mut big_1000 = 1N
  for _ in 0..<1000 {
    big_1000 = big_1000 * 10N
  }
  let nb_lower : @eval.NumBounds = {
    kind: @eval.NumKind::Int,
    lower: Some((@eval.NumValue::Int(big_1000), true)),
    upper: None,
    excluded: [],
  }
  let nb_upper : @eval.NumBounds = {
    kind: @eval.NumKind::Int,
    lower: None,
    upper: Some((@eval.NumValue::Int(big_1000), true)),
    excluded: [],
  }
  let nb_excl : @eval.NumBounds = {
    kind: @eval.NumKind::Int,
    lower: None,
    upper: None,
    excluded: [@eval.NumValue::Int(big_1000)],
  }
  for nb in [nb_lower, nb_upper, nb_excl] {
    let b = @eval.EvalBudget::new({
      ..@eval.EvalLimits::default(),
      max_output_bytes: 32,
    })
    match @codec.format_value_with_budget(@eval.Value::NumKind(nb), b) {
      Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
      Ok(s) =>
        fail("expected ResourceLimit for 1000-digit NumKind bound, got \{s}")
    }
  }
  // Normal NumBounds formatting matches unbudgeted format_value identically
  let normal_nb : @eval.NumBounds = {
    kind: @eval.NumKind::Number,
    lower: Some((@eval.NumValue::Int(1N), false)),
    upper: Some((@eval.NumValue::float(9.5).unwrap(), true)),
    excluded: [@eval.NumValue::Int(5N)],
  }
  let normal_val = @eval.Value::NumKind(normal_nb)
  assert_eq(
    @codec.format_value_with_budget(
      normal_val,
      @eval.EvalBudget::new(@eval.EvalLimits::default()),
    ),
    Ok(@codec.format_value(normal_val)),
  )

  // Heavily-escaped Bytes: 10 raw bytes expand to 42 output bytes (`'\x01\x02...'`)
  let ctrl_bytes = Bytes::makei(10, fn(i) { (i + 1).to_byte() })
  let bytes_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 20,
  })
  match
    @codec.format_value_with_budget(
      @eval.Value::Bytes(ctrl_bytes),
      bytes_budget,
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) => fail("expected ResourceLimit for escaped Bytes, got \{s}")
  }
  // Bytes formatting matches unbudgeted format_value identically
  let sample_bytes = Bytes::from_array([
    b'\x00', b'\x01', b'\x07', b'\x08', b'\x09', b'\x0a', b'\x0b', b'\x0c', b'\x0d',
    b'\x27', b'\x5c', b'A', b'~', b'\x7f', b'\xff',
  ])
  let sample_bytes_val = @eval.Value::Bytes(sample_bytes)
  assert_eq(
    @codec.format_value_with_budget(
      sample_bytes_val,
      @eval.EvalBudget::new(@eval.EvalLimits::default()),
    ),
    Ok(@codec.format_value(sample_bytes_val)),
  )

  // Heavily-escaped String: 8 control chars (8 raw bytes) expand to 50 output bytes
  let ctrl_str = "\u{01}\u{02}\u{03}\u{04}\u{05}\u{06}\u{0e}\u{0f}"
  let str_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 20,
  })
  match
    @codec.format_value_with_budget(@eval.Value::String(ctrl_str), str_budget) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) => fail("expected ResourceLimit for escaped String, got \{s}")
  }
  // String formatting matches unbudgeted format_value identically across escapes + UTF-8
  let sample_str = "\"\\\n\r\t\u{07}\u{08}\u{0c}\u{0b}\u{01}\u{7f}\u{85}中文🚀"
  let sample_str_val = @eval.Value::String(sample_str)
  assert_eq(
    @codec.format_value_with_budget(
      sample_str_val,
      @eval.EvalBudget::new(@eval.EvalLimits::default()),
    ),
    Ok(@codec.format_value(sample_str_val)),
  )
}

///|
test "format_value_with_budget & export_json_value: exact BigInt digit pre-check beyond 1024 digits" {
  // 10^1025 has 1026 decimal digits; `>=10^1025` is 1028 bytes (`>=` = 2 bytes + 1026 digits).
  let mut p1025 = 1N
  for _ in 0..<1025 {
    p1025 = p1025 * 10N
  }
  let nb_ge_p1025 : @eval.NumBounds = {
    kind: @eval.NumKind::Number,
    lower: Some((@eval.NumValue::Int(p1025), true)),
    upper: None,
    excluded: [],
  }
  let val_ge_p1025 = @eval.Value::NumKind(nb_ge_p1025)
  let b1027 = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1027,
  })
  match @codec.format_value_with_budget(val_ge_p1025, b1027) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) =>
      fail(
        "expected ResourceLimit for >=10^1025 with max_output_bytes=1027, got len=\{s.length()}",
      )
  }
  let b1028 = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1028,
  })
  match @codec.format_value_with_budget(val_ge_p1025, b1028) {
    Ok(s) => {
      assert_eq(s.length(), 1028)
      assert_true(s.has_prefix(">=1000"))
    }
    Err(errs) =>
      fail(
        "expected >=10^1025 to fit in 1028 bytes, got error: \{errs[0].format()}",
      )
  }

  // 10^1025 - 1 has 1025 decimal digits; `>=` + 1025 digits = 1027 bytes.
  let p1025_m1 = p1025 - 1N
  let nb_ge_m1 : @eval.NumBounds = {
    kind: @eval.NumKind::Number,
    lower: Some((@eval.NumValue::Int(p1025_m1), true)),
    upper: None,
    excluded: [],
  }
  let val_ge_m1 = @eval.Value::NumKind(nb_ge_m1)
  match
    @codec.format_value_with_budget(
      val_ge_m1,
      @eval.EvalBudget::new({
        ..@eval.EvalLimits::default(),
        max_output_bytes: 1026,
      }),
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) =>
      fail(
        "expected ResourceLimit for >=(10^1025-1) with max_output_bytes=1026, got len=\{s.length()}",
      )
  }
  match
    @codec.format_value_with_budget(
      val_ge_m1,
      @eval.EvalBudget::new({
        ..@eval.EvalLimits::default(),
        max_output_bytes: 1027,
      }),
    ) {
    Ok(s) => {
      assert_eq(s.length(), 1027)
      assert_true(s.has_prefix(">=9999"))
    }
    Err(errs) =>
      fail(
        "expected >=(10^1025-1) to fit in 1027 bytes, got error: \{errs[0].format()}",
      )
  }

  // Negative `-10^1025`: `>=-` (3 bytes) + 1026 digits = 1029 bytes.
  let nb_ge_neg : @eval.NumBounds = {
    kind: @eval.NumKind::Number,
    lower: Some((@eval.NumValue::Int(-p1025), true)),
    upper: None,
    excluded: [],
  }
  let val_ge_neg = @eval.Value::NumKind(nb_ge_neg)
  match
    @codec.format_value_with_budget(
      val_ge_neg,
      @eval.EvalBudget::new({
        ..@eval.EvalLimits::default(),
        max_output_bytes: 1028,
      }),
    ) {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) =>
      fail(
        "expected ResourceLimit for >=-10^1025 with max_output_bytes=1028, got len=\{s.length()}",
      )
  }
  match
    @codec.format_value_with_budget(
      val_ge_neg,
      @eval.EvalBudget::new({
        ..@eval.EvalLimits::default(),
        max_output_bytes: 1029,
      }),
    ) {
    Ok(s) => {
      assert_eq(s.length(), 1029)
      assert_true(s.has_prefix(">=-1000"))
    }
    Err(errs) =>
      fail(
        "expected >=-10^1025 to fit in 1029 bytes, got error: \{errs[0].format()}",
      )
  }

  // JsonWriter exact pre-check for 10^1025 (1026 bytes)
  let j_fail = @codec.export_json_value(@eval.Value::Int(p1025), limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1025,
  })
  match j_fail {
    Err(errs) => assert_eq(errs[0].kind, ResourceLimit)
    Ok(s) =>
      fail(
        "expected ResourceLimit for JSON 10^1025 with max_output_bytes=1025, got len=\{s.length()}",
      )
  }
  let j_ok = @codec.export_json_value(@eval.Value::Int(p1025), limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1026,
  })
  match j_ok {
    Ok(s) => assert_eq(s.length(), 1026)
    Err(errs) =>
      fail(
        "expected JSON 10^1025 to fit in 1026 bytes, got error: \{errs[0].format()}",
      )
  }
}

///|
test "check_concrete: collapses disjunction when open-struct constraints validate identically" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let open_a = mk_struct([mk_field("a", int_val(1))])
  let constrained_open = @eval.make_constrained(
    open_a,
    [@eval.ValidatorConstraint::MatchN(int_val(1), [open_a])],
    budget,
  )
  let disj = @eval.make_disjunction(
    [
      { value: constrained_open, is_default: false, },
      { value: open_a, is_default: false, },
    ],
    budget,
  )
  assert_eq(@codec.check_concrete(disj), Ok(open_a))
  // Optional or Required or closed struct differences must still remain Incomplete
  let open_with_opt = mk_struct([
    mk_field("a", int_val(1)),
    mk_field("b", int_val(2), constraint=Optional),
  ])
  let diff_disj = @eval.make_disjunction(
    [
      { value: open_a, is_default: false, },
      { value: open_with_opt, is_default: false, },
    ],
    budget,
  )
  match @codec.check_concrete(diff_disj) {
    Err(errs) => assert_eq(errs[0].kind, Incomplete)
    Ok(v) =>
      fail(
        "expected Incomplete when optional field differs, got \{@codec.format_value(v)}",
      )
  }
}
