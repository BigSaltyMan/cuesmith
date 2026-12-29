///|
fn ta_budget(
  limits~ : @eval.EvalLimits = @eval.EvalLimits::default(),
) -> @eval.EvalBudget {
  @eval.EvalBudget::new(limits)
}

///|
fn ta_config(
  limits~ : @eval.EvalLimits = @eval.EvalLimits::default(),
) -> @eval.EvalConfig {
  @eval.EvalConfig::new(
    limits~,
    pkg_resolver=fn(pkg, name, args, budget) {
      match pkg {
        "strings" => @builtins.eval_strings_call(name, args, budget)
        "list" => @builtins.eval_list_call(name, args, budget)
        "math" => @builtins.eval_math_call(name, args, budget)
        "struct" => @builtins.eval_struct_call(name, args, budget)
        _ => None
      }
    },
    pkg_value_resolver=fn(pkg, name, budget) {
      match pkg {
        "list" => @builtins.eval_list_value(name, budget)
        "math" => @builtins.eval_math_value(name, budget)
        _ => None
      }
    },
    validator_resolver=fn(pkg, name, args, candidate, budget) {
      match pkg {
        "strings" =>
          @builtins.validate_strings_builtin(name, args, candidate, budget)
        "list" => @builtins.validate_list_builtin(name, args, candidate, budget)
        "math" => @builtins.validate_math_builtin(name, args, candidate, budget)
        "struct" =>
          @builtins.validate_struct_builtin(name, args, candidate, budget)
        _ => Unknown
      }
    },
  )
}

///|
fn ta_eval(
  src : String,
  limits~ : @eval.EvalLimits = @eval.EvalLimits::default(),
) -> @eval.Value {
  let cfg = ta_config(limits~)
  match @syntax.parse_file(src) {
    Ok(file) => {
      let raw = @eval.eval_file_with_config(file, cfg)
      match cfg.validator_resolver {
        Some(vf) =>
          @eval.validate_determined_constraints(
            raw,
            ta_budget(limits~),
            validator=vf,
          )
        None => raw
      }
    }
    Err(err) => @eval.bottom_err(SyntaxError, "parse error: \{err.message()}")
  }
}

///|
fn ta_has_err_kind(val : @eval.Value, kind : @eval.CueErrorKind) -> Bool {
  for e in @eval.collect_errors(val) {
    if e.kind == kind {
      return true
    }
  }
  false
}

///|
fn ta_int(n : Int32) -> @eval.Value {
  @eval.Value::Int(BigInt::from_int(n))
}

///|
test "strings predicates and case conversion" {
  let b = ta_budget()
  assert_eq(
    @builtins.eval_strings_call(
      "HasPrefix",
      [String("foobar"), String("foo")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "HasPrefix",
      [String("foobar"), String("bar")],
      b,
    ),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "HasSuffix",
      [String("foobar"), String("bar")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "HasSuffix",
      [String("foobar"), String("foo")],
      b,
    ),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Contains",
      [String("foobar"), String("oba")],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_strings_call("Contains", [String("foobar"), String("")], b),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Contains",
      [String("foobar"), String("xyz")],
      b,
    ),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_strings_call("ToLower", [String("HeLLo ÉÜΩЖ")], b),
    Some(String("hello éüωж")),
  )
  assert_eq(
    @builtins.eval_strings_call("ToUpper", [String("HeLLo éüωж")], b),
    Some(String("HELLO ÉÜΩЖ")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "TrimSpace",
      [String(" \t\n\r\u{0B}\u{0C}\u{A0}\u{2003}\u{3000}hi there\u{2028} ")],
      b,
    ),
    Some(String("hi there")),
  )
  assert_eq(
    @builtins.eval_strings_call("TrimSpace", [String("  \u{A0}\t ")], b),
    Some(String("")),
  )
  assert_eq(@builtins.eval_strings_call("UnknownFn", [], b), None)
}

///|
test "strings Split Join Replace Go semantics" {
  let b = ta_budget()
  assert_eq(
    @builtins.eval_strings_call("Split", [String("a,b,c"), String(",")], b),
    Some(List({ elems: [String("a"), String("b"), String("c")], tail: None, })),
  )
  assert_eq(
    @builtins.eval_strings_call("Split", [String("abc"), String("")], b),
    Some(List({ elems: [String("a"), String("b"), String("c")], tail: None, })),
  )
  assert_eq(
    @builtins.eval_strings_call("Split", [String("é😀"), String("")], b),
    Some(List({ elems: [String("é"), String("😀")], tail: None, })),
  )
  assert_eq(
    @builtins.eval_strings_call("Split", [String(""), String("")], b),
    Some(List({ elems: [], tail: None, })),
  )
  assert_eq(
    @builtins.eval_strings_call("Split", [String(""), String(",")], b),
    Some(List({ elems: [String("")], tail: None, })),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Join",
      [
        List({ elems: [String("a"), String("b"), String("c")], tail: None, }),
        String("-"),
      ],
      b,
    ),
    Some(String("a-b-c")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Join",
      [List({ elems: [], tail: None, }), String(",")],
      b,
    ),
    Some(String("")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Replace",
      [String("oink oink oink"), String("k"), String("ky"), ta_int(2)],
      b,
    ),
    Some(String("oinky oinky oink")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Replace",
      [String("oink oink oink"), String("oink"), String("moo"), ta_int(-1)],
      b,
    ),
    Some(String("moo moo moo")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Replace",
      [String("ab"), String(""), String("-"), ta_int(-1)],
      b,
    ),
    Some(String("-a-b-")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Replace",
      [String("ab"), String(""), String("-"), ta_int(2)],
      b,
    ),
    Some(String("-a-b")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Replace",
      [String("é😀"), String(""), String("|"), ta_int(-1)],
      b,
    ),
    Some(String("|é|😀|")),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Replace",
      [String("ab"), String(""), String("-"), ta_int(0)],
      b,
    ),
    Some(String("ab")),
  )
}

///|
test "strings ByteSlice MinRunes MaxRunes and errors" {
  let b = ta_budget()
  // "é" in UTF-8 is 0xC3 0xA9; ByteSlice("é", 0, 1) returns single byte 0xC3
  assert_eq(
    @builtins.eval_strings_call(
      "ByteSlice",
      [String("é"), ta_int(0), ta_int(1)],
      b,
    ),
    Some(Bytes(Bytes::from_array([b'\xC3']))),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "ByteSlice",
      [String("é"), ta_int(0), ta_int(2)],
      b,
    ),
    Some(Bytes(Bytes::from_array([b'\xC3', b'\xA9']))),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "ByteSlice",
      [
        Bytes(Bytes::from_array([b'\x01', b'\x02', b'\x03'])),
        ta_int(1),
        ta_int(3),
      ],
      b,
    ),
    Some(Bytes(Bytes::from_array([b'\x02', b'\x03']))),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "ByteSlice",
        [String("abc"), ta_int(2), ta_int(1)],
        b,
      ).unwrap(),
      InvalidArg,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "ByteSlice",
        [String("abc"), ta_int(-1), ta_int(2)],
        b,
      ).unwrap(),
      InvalidArg,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "ByteSlice",
        [String("abc"), ta_int(0), ta_int(4)],
        b,
      ).unwrap(),
      InvalidArg,
    ),
  )
  // MinRunes / MaxRunes count Unicode scalar runes, NOT UTF-16 code units!
  // "😀" is 1 rune (2 UTF-16 code units, 4 UTF-8 bytes)
  assert_eq(
    @builtins.validate_strings_builtin(
      "MinRunes",
      [ta_int(1)],
      String("😀"),
      b,
    ),
    Pass,
  )
  assert_eq(
    @builtins.validate_strings_builtin(
      "MaxRunes",
      [ta_int(1)],
      String("😀"),
      b,
    ),
    Pass,
  )
  match
    @builtins.validate_strings_builtin(
      "MinRunes",
      [ta_int(2)],
      String("😀"),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for MinRunes(2) on single emoji rune")
  }
  match
    @builtins.validate_strings_builtin(
      "MaxRunes",
      [ta_int(1)],
      String("éa"),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for MaxRunes(1) on 2 runes")
  }
  assert_eq(
    @builtins.validate_strings_builtin(
      "MinRunes",
      [ta_int(2)],
      StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
      b,
    ),
    Pending,
  )
  match
    @builtins.validate_strings_builtin("MinRunes", [ta_int(2)], ta_int(42), b) {
    Fail(errs) => assert_eq(errs[0].kind, TypeConflict)
    _ => fail("expected TypeConflict")
  }
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call("MinRunes", [ta_int(-1)], b).unwrap(),
      InvalidArg,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call("HasPrefix", [String("a")], b).unwrap(),
      InvalidArg,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "HasPrefix",
        [
          StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty()),
          String("a"),
        ],
        b,
      ).unwrap(),
      Incomplete,
    ),
  )
  // Budget enforcement on Replace & Join
  let tight = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 8,
  })
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Replace",
        [String("aaaa"), String("a"), String("1234"), ta_int(-1)],
        tight,
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Join",
        [
          List({ elems: [String("hello"), String("world")], tail: None, }),
          String("-"),
        ],
        tight,
      ).unwrap(),
      ResourceLimit,
    ),
  )
}

///|
test "list Contains Concat FlattenN Slice Repeat" {
  let b = ta_budget()
  // Member equality preserves the CUE number kind, including nested fields.
  assert_eq(
    @builtins.eval_list_call(
      "Contains",
      [
        List({ elems: [ta_int(1), String("a")], tail: None, }),
        @eval.Value::float(1.0),
      ],
      b,
    ),
    Some(Bool(false)),
  )
  let s1 = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [{ name: "x", kind: Regular, constraint: Normal, value: ta_int(2), }],
      [],
      [],
      true,
    ),
  )
  let s2 = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "x",
          kind: Regular,
          constraint: Normal,
          value: @eval.Value::float(2.0),
        },
      ],
      [],
      [],
      false,
    ),
  )
  assert_eq(
    @builtins.eval_list_call(
      "Contains",
      [List({ elems: [s1], tail: None, }), s2],
      b,
    ),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_list_call(
      "Contains",
      [List({ elems: [ta_int(1)], tail: Some(Top), }), ta_int(1)],
      b,
    ),
    Some(Bool(true)),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call(
        "Contains",
        [List({ elems: [ta_int(1)], tail: None, }), Top],
        b,
      ).unwrap(),
      Incomplete,
    ),
  )
  // Concat
  let l1 : @eval.Value = List({ elems: [ta_int(1), ta_int(2)], tail: None, })
  let l2 : @eval.Value = List({ elems: [ta_int(3)], tail: None, })
  assert_eq(
    @builtins.eval_list_call(
      "Concat",
      [List({ elems: [l1, l2], tail: None, })],
      b,
    ),
    Some(List({ elems: [ta_int(1), ta_int(2), ta_int(3)], tail: None, })),
  )
  // FlattenN depth <0, 0, 1, 2, open list
  let nested : @eval.Value = List({
    elems: [
      ta_int(1),
      List({
        elems: [ta_int(2), List({ elems: [ta_int(3)], tail: None, })],
        tail: None,
      }),
    ],
    tail: None,
  })
  assert_eq(
    @builtins.eval_list_call("FlattenN", [nested, ta_int(0)], b),
    Some(nested),
  )
  assert_eq(
    @builtins.eval_list_call("FlattenN", [nested, ta_int(1)], b),
    Some(
      List({
        elems: [ta_int(1), ta_int(2), List({ elems: [ta_int(3)], tail: None, })],
        tail: None,
      }),
    ),
  )
  assert_eq(
    @builtins.eval_list_call("FlattenN", [nested, ta_int(-1)], b),
    Some(List({ elems: [ta_int(1), ta_int(2), ta_int(3)], tail: None, })),
  )
  let open_nested : @eval.Value = List({
    elems: [List({ elems: [ta_int(1)], tail: Some(Top), })],
    tail: None,
  })
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call("FlattenN", [open_nested, ta_int(1)], b).unwrap(),
      Incomplete,
    ),
  )
  // Slice & Repeat
  let seq : @eval.Value = List({
    elems: [ta_int(10), ta_int(20), ta_int(30), ta_int(40)],
    tail: None,
  })
  assert_eq(
    @builtins.eval_list_call("Slice", [seq, ta_int(1), ta_int(3)], b),
    Some(List({ elems: [ta_int(20), ta_int(30)], tail: None, })),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call("Slice", [seq, ta_int(3), ta_int(2)], b).unwrap(),
      InvalidArg,
    ),
  )
  assert_eq(
    @builtins.eval_list_call("Repeat", [l1, ta_int(2)], b),
    Some(
      List({ elems: [ta_int(1), ta_int(2), ta_int(1), ta_int(2)], tail: None, }),
    ),
  )
  assert_eq(
    @builtins.eval_list_call("Repeat", [l1, ta_int(0)], b),
    Some(List({ elems: [], tail: None, })),
  )
  // Overflow-safe budget rejection on huge Repeat count
  let huge = @eval.parse_int_literal("999999999999999999999999999999").unwrap()
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call("Repeat", [l1, @eval.Value::Int(huge)], b).unwrap(),
      ResourceLimit,
    ),
  )
}

///|
test "list Sort SortStrings stability and comparator checks" {
  let b = ta_budget()
  let asc = @builtins.eval_list_value("Ascending", b).unwrap()
  let desc = @builtins.eval_list_value("Descending", b).unwrap()
  // Stability: equal keys Int(1) and Float(1.0) preserve input order!
  let xs1 : @eval.Value = List({
    elems: [ta_int(2), ta_int(1), @eval.Value::float(1.0), ta_int(0)],
    tail: None,
  })
  assert_eq(
    @builtins.eval_list_call("Sort", [xs1, asc], b),
    Some(
      List({
        elems: [ta_int(0), ta_int(1), @eval.Value::float(1.0), ta_int(2)],
        tail: None,
      }),
    ),
  )
  let xs2 : @eval.Value = List({
    elems: [@eval.Value::float(1.0), ta_int(1), ta_int(3)],
    tail: None,
  })
  assert_eq(
    @builtins.eval_list_call("Sort", [xs2, desc], b),
    Some(
      List({
        elems: [ta_int(3), @eval.Value::float(1.0), ta_int(1)],
        tail: None,
      }),
    ),
  )
  // Sort bytes & SortStrings
  let bs : @eval.Value = List({
    elems: [
      Bytes(Bytes::from_array([b'\x02'])),
      Bytes(Bytes::from_array([b'\x01'])),
    ],
    tail: None,
  })
  assert_eq(
    @builtins.eval_list_call("Sort", [bs, asc], b),
    Some(
      List({
        elems: [
          Bytes(Bytes::from_array([b'\x01'])),
          Bytes(Bytes::from_array([b'\x02'])),
        ],
        tail: None,
      }),
    ),
  )
  assert_eq(
    @builtins.eval_list_call(
      "SortStrings",
      [List({ elems: [String("c"), String("a"), String("b")], tail: None, })],
      b,
    ),
    Some(List({ elems: [String("a"), String("b"), String("c")], tail: None, })),
  )
  // Custom comparator rejection (plain string or user struct)
  let custom = @eval.Value::Struct(
    @eval.StructValue::normalized([], [], [], true),
  )
  let bad_cmp = @builtins.eval_list_call("Sort", [xs1, custom], b).unwrap()
  assert_true(ta_has_err_kind(bad_cmp, InvalidArg))
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call("Sort", [xs1, String("asc")], b).unwrap(),
      InvalidArg,
    ),
  )
  // Heterogeneous rejection
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call(
        "Sort",
        [List({ elems: [ta_int(1), String("a")], tail: None, }), asc],
        b,
      ).unwrap(),
      InvalidArg,
    ),
  )
}

///|
test "list UniqueItems MinItems MaxItems validators" {
  let b = ta_budget()
  // Direct and validator calls distinguish an int from a decimal of the same magnitude.
  assert_eq(
    @builtins.eval_list_call(
      "UniqueItems",
      [List({ elems: [ta_int(1), ta_int(2), String("1")], tail: None, })],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_list_call(
      "UniqueItems",
      [List({ elems: [ta_int(1), @eval.Value::float(1.0)], tail: None, })],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_list_call(
      "UniqueItems",
      [List({ elems: [ta_int(1)], tail: Some(Top), })],
      b,
    ),
    Some(Bool(true)),
  )
  // Validator mode: 0-arg call and bare value both return Constrained
  assert_eq(
    @builtins.eval_list_value("UniqueItems", b),
    @builtins.eval_list_call("UniqueItems", [], b),
  )
  assert_eq(
    @builtins.validate_list_builtin(
      "UniqueItems",
      [],
      List({ elems: [ta_int(1), ta_int(2)], tail: None, }),
      b,
    ),
    Pass,
  )
  assert_eq(
    @builtins.validate_list_builtin(
      "UniqueItems",
      [],
      List({ elems: [ta_int(1), @eval.Value::float(1.0)], tail: None, }),
      b,
    ),
    Pass,
  )
  match
    @builtins.validate_list_builtin(
      "UniqueItems",
      [],
      List({
        elems: [@eval.Value::float(1.0), @eval.Value::float(1.0)],
        tail: None,
      }),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for equal decimal values")
  }
  assert_eq(
    @builtins.validate_list_builtin(
      "UniqueItems",
      [],
      List({ elems: [ta_int(1), ta_int(2)], tail: Some(Top), }),
      b,
    ),
    Pending,
  )
  // MinItems / MaxItems open vs closed
  assert_eq(
    @builtins.validate_list_builtin(
      "MinItems",
      [ta_int(2)],
      List({ elems: [ta_int(1)], tail: Some(Top), }),
      b,
    ),
    Pending,
  )
  match
    @builtins.validate_list_builtin(
      "MinItems",
      [ta_int(2)],
      List({ elems: [ta_int(1)], tail: None, }),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for closed short list")
  }
  // MaxItems fails immediately even on open list when prefix already exceeds limit
  match
    @builtins.validate_list_builtin(
      "MaxItems",
      [ta_int(1)],
      List({ elems: [ta_int(1), ta_int(2)], tail: Some(Top), }),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ =>
      fail("expected immediate ValueConflict for open list exceeding MaxItems")
  }
  assert_eq(
    @builtins.validate_list_builtin(
      "MaxItems",
      [ta_int(2)],
      List({ elems: [ta_int(1)], tail: Some(Top), }),
      b,
    ),
    Pending,
  )
  assert_eq(
    @builtins.validate_list_builtin(
      "MaxItems",
      [ta_int(2)],
      List({ elems: [ta_int(1)], tail: None, }),
      b,
    ),
    Pass,
  )
  // list.MatchN (2-arg validator + 3-arg function, including unsat bottom schema)
  assert_eq(
    @builtins.eval_list_call(
      "MatchN",
      [
        List({ elems: [ta_int(5), ta_int(15), ta_int(25)], tail: None, }),
        @eval.Value::NumKind(
          @eval.NumBounds::of_kind(Int)
          .unify(
            @eval.NumBounds::from_bound(
              Ge,
              @eval.NumValue::int(BigInt::from_int(2)),
            ).unwrap(),
          )
          .unwrap(),
        ),
        @eval.Value::NumKind(
          @eval.NumBounds::from_bound(
            Gt,
            @eval.NumValue::int(BigInt::from_int(10)),
          ).unwrap(),
        ),
      ],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_list_call(
      "MatchN",
      [
        List({ elems: [ta_int(5), ta_int(15)], tail: None, }),
        ta_int(0),
        @eval.bottom_err(TypeConflict, "unsat"),
      ],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.validate_list_builtin(
      "MatchN",
      [
        ta_int(1),
        @eval.Value::StringKind(
          @eval.StringBounds::any(),
          @eval.RegexConstraints::empty(),
        ),
      ],
      List({ elems: [ta_int(1), String("ok")], tail: None, }),
      b,
    ),
    Pass,
  )
  match
    @builtins.validate_list_builtin(
      "MatchN",
      [
        ta_int(2),
        @eval.Value::StringKind(
          @eval.StringBounds::any(),
          @eval.RegexConstraints::empty(),
        ),
      ],
      List({ elems: [ta_int(1), String("ok")], tail: None, }),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict when matched count < 2")
  }
}

///|
test "math constants Abs Ceil Floor Round Pow Sqrt" {
  let b = ta_budget()
  assert_eq(
    @builtins.eval_math_value("Pi", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "3.14159265358979323846264338327950288419716939937510582097494459",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("E", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "2.71828182845904523536028747135266249775724709369995957496696763",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("Phi", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "1.61803398874989484820458683436563811772030917980576286213544861",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("Sqrt2", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "1.41421356237309504880168872420969807856967187537694807317667974",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("Ln2", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "0.693147180559945309417232121458176568075500134360255254120680009",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("Ln10", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "2.3025850929940456840179914546843642076011014886287729760333278",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("Log2E", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "1.442695040888963407359924681001892137426645954152985934135449408",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(
    @builtins.eval_math_value("Log10E", b),
    Some(
      @eval.Value::decimal(
        @eval.parse_decimal_literal(
          "0.43429448190325182765112891891660508229439700580366656611445378",
        ).unwrap(),
      ),
    ),
  )
  assert_eq(@builtins.eval_math_value("NoSuchConst", b), None)
  // Abs
  assert_eq(@builtins.eval_math_call("Abs", [ta_int(-42)], b), Some(ta_int(42)))
  assert_eq(
    @builtins.eval_math_call("Abs", [@eval.Value::float(-3.5)], b),
    Some(@eval.Value::float(3.5)),
  )
  // Ceil / Floor / Round return Int(BigInt), with half-away-from-zero Round
  assert_eq(
    @builtins.eval_math_call("Ceil", [@eval.Value::float(1.2)], b),
    Some(ta_int(2)),
  )
  assert_eq(
    @builtins.eval_math_call("Ceil", [@eval.Value::float(-1.2)], b),
    Some(ta_int(-1)),
  )
  assert_eq(
    @builtins.eval_math_call("Floor", [@eval.Value::float(1.8)], b),
    Some(ta_int(1)),
  )
  assert_eq(
    @builtins.eval_math_call("Floor", [@eval.Value::float(-1.2)], b),
    Some(ta_int(-2)),
  )
  assert_eq(
    @builtins.eval_math_call("Round", [@eval.Value::float(1.5)], b),
    Some(ta_int(2)),
  )
  assert_eq(
    @builtins.eval_math_call("Round", [@eval.Value::float(-1.5)], b),
    Some(ta_int(-2)),
  )
  assert_eq(
    @builtins.eval_math_call("Round", [@eval.Value::float(2.5)], b),
    Some(ta_int(3)),
  )
  assert_eq(
    @builtins.eval_math_call("Round", [@eval.Value::float(-2.5)], b),
    Some(ta_int(-3)),
  )
  assert_eq(
    @builtins.eval_math_call("Round", [@eval.Value::float(1.4)], b),
    Some(ta_int(1)),
  )
  assert_eq(
    @builtins.eval_math_call("Round", [@eval.Value::float(-1.4)], b),
    Some(ta_int(-1)),
  )
  assert_eq(@builtins.eval_math_call("Ceil", [ta_int(7)], b), Some(ta_int(7)))
  // Large finite float -> exact BigInt
  let big_f = 1.0e25
  match @builtins.eval_math_call("Round", [@eval.Value::float(big_f)], b) {
    Some(Int(n)) => assert_true(n > BigInt::from_int(1_000_000_000))
    _ => fail("expected Int(BigInt) for Round(1e25)")
  }
  // Pow & Sqrt
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(2), ta_int(10)], b),
    Some(@eval.Value::float(1024.0)),
  )
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(2), ta_int(-3)], b),
    Some(@eval.Value::float(0.125)),
  )
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(-2), ta_int(3)], b),
    Some(@eval.Value::float(-8.0)),
  )
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(9), @eval.Value::float(0.5)], b),
    Some(@eval.Value::float(3.0)),
  )
  // Exact decimal Pow for decimal/integer bases and bounded non-negative integer exponents
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [@eval.Value::decimal(@eval.Decimal::parse("1.1").unwrap()), ta_int(2)],
      b,
    ),
    Some(@eval.Value::decimal(@eval.Decimal::parse("1.21").unwrap())),
  )
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(10), ta_int(20)], b),
    Some(
      @eval.Value::decimal(
        @eval.Decimal::parse("100000000000000000000").unwrap(),
      ),
    ),
  )
  match
    @builtins.eval_math_call(
      "Pow",
      [ta_int(27), @eval.Value::float(1.0 / 3.0)],
      b,
    ) {
    Some(Float(v)) =>
      assert_true((v.to_double().unwrap() - 3.0).abs() < 1.0e-12)
    _ => fail("expected finite float for 27^(1/3)")
  }
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Pow", [ta_int(10), ta_int(400)], b).unwrap(),
      InvalidOp,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Pow", [ta_int(-2), @eval.Value::float(0.5)], b).unwrap(),
      InvalidOp,
    ),
  )
  assert_eq(
    @builtins.eval_math_call("Sqrt", [ta_int(16)], b),
    Some(@eval.Value::float(4.0)),
  )
  assert_eq(
    @builtins.eval_math_call("Sqrt", [ta_int(0)], b),
    Some(@eval.Value::float(0.0)),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Sqrt", [ta_int(-1)], b).unwrap(),
      InvalidOp,
    ),
  )
}

///|
test "math MultipleOf validator exact decimal and limits" {
  let b = ta_budget()
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("MultipleOf", [ta_int(0)], b).unwrap(),
      InvalidArg,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("MultipleOf", [@eval.Value::float(0.0)], b).unwrap(),
      InvalidArg,
    ),
  )
  assert_eq(
    @builtins.validate_math_builtin("MultipleOf", [ta_int(5)], ta_int(15), b),
    Pass,
  )
  match
    @builtins.validate_math_builtin("MultipleOf", [ta_int(5)], ta_int(14), b) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict")
  }
  // Exact decimal scaling: 0.3 is a multiple of 0.1, 1.5 of 0.5, 2 of 0.5
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::float(0.1)],
      @eval.Value::float(0.3),
      b,
    ),
    Pass,
  )
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::float(0.5)],
      @eval.Value::float(1.5),
      b,
    ),
    Pass,
  )
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::float(0.5)],
      ta_int(2),
      b,
    ),
    Pass,
  )
  match
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::float(0.3)],
      @eval.Value::float(0.7),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for 0.7 not multiple of 0.3")
  }
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [ta_int(2)],
      NumKind(@eval.NumBounds::of_kind(Int)),
      b,
    ),
    Pending,
  )
  // GCD + 2/5 cancellation without constructing 10^delta succeeds even under tight max_output_bytes
  let tight = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 10,
  })
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::float(1.0e-50)],
      @eval.Value::float(1.0e50),
      tight,
    ),
    Pass,
  )
  // Step-budget protection on multi-step GCD loop
  let tiny_steps = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  })
  match
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::decimal(@eval.Decimal::parse("0.514229").unwrap())],
      @eval.Value::decimal(@eval.Decimal::parse("0.83204").unwrap()),
      tiny_steps,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected ResourceLimit for exhausted eval steps in MultipleOf")
  }
}

///|
test "struct MinFields MaxFields open vs closed" {
  let b = ta_budget()
  let open_1 = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [
        { name: "a", kind: Regular, constraint: Normal, value: ta_int(1), },
        { name: "opt", kind: Regular, constraint: Optional, value: ta_int(2), },
        { name: "_hid", kind: Hidden, constraint: Normal, value: ta_int(3), },
        { name: "#Def", kind: Def, constraint: Normal, value: ta_int(4), },
      ],
      [],
      [],
      true,
    ),
  )
  // Only Regular + Normal fields count -> count is 1
  assert_eq(
    @builtins.validate_struct_builtin("MinFields", [ta_int(1)], open_1, b),
    Pass,
  )
  assert_eq(
    @builtins.validate_struct_builtin("MinFields", [ta_int(2)], open_1, b),
    Pending,
  )
  assert_eq(
    @builtins.validate_struct_builtin("MaxFields", [ta_int(1)], open_1, b),
    Pass,
  )
  match @builtins.validate_struct_builtin("MaxFields", [ta_int(0)], open_1, b) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for MaxFields(0) on 1-field open struct")
  }
  // Closed struct with max 1 allowed field fails MinFields(2) immediately
  let closed_1 = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [{ name: "a", kind: Regular, constraint: Normal, value: ta_int(1), }],
      [],
      [{ fields: ["a"], patterns: [], allow_all: false, }],
      false,
    ),
  )
  match
    @builtins.validate_struct_builtin("MinFields", [ta_int(2)], closed_1, b) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ =>
      fail("expected ValueConflict for closed 1-field struct vs MinFields(2)")
  }
  // Closed struct with optional second field stays Pending for MinFields(2)
  let closed_opt = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [
        { name: "a", kind: Regular, constraint: Normal, value: ta_int(1), },
        { name: "b", kind: Regular, constraint: Optional, value: ta_int(2), },
      ],
      [],
      [{ fields: ["a", "b"], patterns: [], allow_all: false, }],
      false,
    ),
  )
  assert_eq(
    @builtins.validate_struct_builtin("MinFields", [ta_int(2)], closed_opt, b),
    Pending,
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_struct_call("MinFields", [ta_int(-1)], b).unwrap(),
      InvalidArg,
    ),
  )
}

///|
test "end-to-end CUE eval and vet with Wave 2A builtins" {
  let ok_src =
    #|import (
    #|  "strings"
    #|  "list"
    #|  "math"
    #|  "struct"
    #|)
    #|s: strings.MinRunes(2) & strings.MaxRunes(4) & "é😀!"
    #|bs: strings.ByteSlice("é", 0, 1)
    #|sorted: list.Sort([3, 1, 2], list.Ascending)
    #|uniq: list.UniqueItems & [1, 2, 3]
    #|m: math.MultipleOf(0.1) & 0.3
    #|r: math.Round(-1.5)
    #|cfg: struct.MinFields(1) & struct.MaxFields(2) & {a: 1, b: 2}
    #|
  let val = ta_eval(ok_src)
  assert_eq(@eval.collect_errors(val), [])
  match @codec.vet_with_config(ok_src, "", ta_config()) {
    Ok(_) => ()
    Err(errs) => fail("expected vet Ok, got \{errs.length()} error(s)")
  }
  // Open struct with MinFields(2) and 1 field: eval stays Ok, vet reports error!
  let open_src =
    #|import "struct"
    #|s: struct.MinFields(2) & {a: 1}
    #|
  assert_eq(@eval.collect_errors(ta_eval(open_src)), [])
  match @codec.vet_with_config(open_src, "", ta_config()) {
    Ok(_) => fail("expected vet to reject open struct failing MinFields(2)")
    Err(_) => ()
  }
  // Keep the mixed-kind case and the immediate failure control.
  let mixed_src =
    #|import "list"
    #|x: list.UniqueItems & [1, 1.0]
    #|
  assert_eq(@eval.collect_errors(ta_eval(mixed_src)), [])
  let bad_src =
    #|import "list"
    #|x: list.UniqueItems & [1.0, 1.00]
    #|
  assert_true(ta_has_err_kind(ta_eval(bad_src), ValueConflict))
}

///|
test "resource limit propagation and default/constrained arg resolution" {
  let b = ta_budget()
  let rl = @eval.bottom_err(ResourceLimit, "boom")
  // ResourceLimit in later arg propagates even if earlier arg is invalid
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call("HasPrefix", [ta_int(1), rl], b).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call("Contains", [ta_int(1), rl], b).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Pow", [String("bad"), rl], b).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_struct_call("MinFields", [rl], b).unwrap(),
      ResourceLimit,
    ),
  )
  // Default disjunction & Constrained arg unwrapping
  let def_str : @eval.Value = Disjunction(
    @eval.DisjunctionValue::new([
      { value: String("hello"), is_default: true, },
      { value: String("world"), is_default: false, },
    ]),
  )
  assert_eq(
    @builtins.eval_strings_call("ToUpper", [def_str], b),
    Some(String("HELLO")),
  )
  let constrained_str = @eval.make_constrained(
    String("abc"),
    [Builtin("strings", "MinRunes", [ta_int(1)])],
    b,
  )
  assert_eq(
    @builtins.eval_strings_call("HasPrefix", [constrained_str, String("ab")], b),
    Some(Bool(true)),
  )
  let bad_constrained_str = @eval.make_constrained(
    String("ab"),
    [Builtin("strings", "MinRunes", [ta_int(5)])],
    b,
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "HasPrefix",
        [bad_constrained_str, String("a")],
        b,
      ).unwrap(),
      ValueConflict,
    ),
  )
  // FlattenN depth budget enforcement
  let mut deep : @eval.Value = List({ elems: [ta_int(1)], tail: None, })
  for _ in 0..<12 {
    deep = List({ elems: [deep], tail: None, })
  }
  let shallow_budget = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_depth: 5,
  })
  assert_true(
    ta_has_err_kind(
      @builtins.eval_list_call("FlattenN", [deep, ta_int(-1)], shallow_budget).unwrap(),
      ResourceLimit,
    ),
  )
}

///|
test "batch3 strings KMP budgeted search TrimSpace budget and full Unicode case" {
  // #1: KMP linear worst-case and step budget enforcement across Contains, Split, Replace
  let hay_buf = StringBuilder()
  for _ in 0..<10000 {
    hay_buf.write_char('a')
  }
  let hay = hay_buf.to_string()
  let pat_buf = StringBuilder()
  for _ in 0..<5000 {
    pat_buf.write_char('a')
  }
  pat_buf.write_char('b')
  let pat = pat_buf.to_string()
  let low_step_limits = { ..@eval.EvalLimits::default(), max_eval_steps: 500, }
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Contains",
        [String(hay), String(pat)],
        ta_budget(limits=low_step_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Split",
        [String(hay), String(pat)],
        ta_budget(limits=low_step_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Replace",
        [String(hay), String(pat), String("c"), ta_int(-1)],
        ta_budget(limits=low_step_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  // Linear O(N+M) KMP completes well within 40,000 steps (naive O(N*M) would take ~25,000,000!)
  let linear_limits = { ..@eval.EvalLimits::default(), max_eval_steps: 40000, }
  assert_eq(
    @builtins.eval_strings_call(
      "Contains",
      [String(hay), String(pat)],
      ta_budget(limits=linear_limits),
    ),
    Some(Bool(false)),
  )
  // #2: TrimSpace checks UTF-8 byte length of trimmed output BEFORE building string
  let one_byte_limits = { ..@eval.EvalLimits::default(), max_output_bytes: 1, }
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "TrimSpace",
        [String(" é ")],
        ta_budget(limits=one_byte_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "TrimSpace",
      [String(" a ")],
      ta_budget(limits=one_byte_limits),
    ),
    Some(String("a")),
  )
  // #3: Complete Unicode simple ToLower / ToUpper across BMP + SMP
  let b = ta_budget()
  assert_eq(
    @builtins.eval_strings_call("ToLower", [String("Ա")], b),
    Some(String("ա")),
  )
  assert_eq(
    @builtins.eval_strings_call("ToUpper", [String("ա")], b),
    Some(String("Ա")),
  )
  // Supplementary Multilingual Plane: Deseret U+10400 <-> U+10428, Adlam U+1E900 <-> U+1E922
  assert_eq(
    @builtins.eval_strings_call("ToLower", [String("\u{10400}\u{1E900}")], b),
    Some(String("\u{10428}\u{1E922}")),
  )
  assert_eq(
    @builtins.eval_strings_call("ToUpper", [String("\u{10428}\u{1E922}")], b),
    Some(String("\u{10400}\u{1E900}")),
  )
  // Turkish dotted I simple mapping U+0130 -> 'i'
  assert_eq(
    @builtins.eval_strings_call("ToLower", [String("\u{0130}")], b),
    Some(String("i")),
  )
}

///|
test "batch3 list unforgeable order UniqueItems prefix nested constraints and FlattenN overflow" {
  // #4: Unforgeable list.Ascending / list.Descending comparator
  let forge_old =
    #|import "list"
    #|bad: list.Sort([2, 1], {_cuesmith_list_order: "asc"})
    #|
  assert_true(ta_has_err_kind(ta_eval(forge_old), InvalidArg))
  let forge_quoted =
    #|import "list"
    #|bad: list.Sort([2, 1], {"_list.Ascending": null})
    #|
  assert_true(ta_has_err_kind(ta_eval(forge_quoted), InvalidArg))
  let aliased_ok =
    #|import "list"
    #|let c = list.Ascending
    #|let d = list.Descending
    #|asc: list.Sort([2, 1, 3], c)
    #|desc: list.Sort([2, 1, 3], d)
    #|
  let aliased_val = ta_eval(aliased_ok)
  assert_eq(@eval.collect_errors(aliased_val), [])
  match aliased_val {
    Struct(s) => {
      let mut saw_asc = false
      let mut saw_desc = false
      for f in s.fields {
        if f.name == "asc" {
          assert_eq(
            f.value,
            List({ elems: [ta_int(1), ta_int(2), ta_int(3)], tail: None, }),
          )
          saw_asc = true
        } else if f.name == "desc" {
          assert_eq(
            f.value,
            List({ elems: [ta_int(3), ta_int(2), ta_int(1)], tail: None, }),
          )
          saw_desc = true
        }
      }
      assert_true(saw_asc && saw_desc)
    }
    _ => fail("expected struct result")
  }
  // #5a: UniqueItems fails immediately on open list with duplicate concrete prefix elements
  let b = ta_budget()
  match
    @builtins.validate_list_builtin(
      "UniqueItems",
      [],
      List({ elems: [ta_int(1), ta_int(1)], tail: Some(Top), }),
      b,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ =>
      fail(
        "expected immediate ValueConflict for [1, 1, ...] & list.UniqueItems",
      )
  }
  assert_eq(
    @builtins.validate_list_builtin(
      "UniqueItems",
      [],
      List({ elems: [ta_int(1), ta_int(2)], tail: Some(Top), }),
      b,
    ),
    Pending,
  )
  let open_dup_src =
    #|import "list"
    #|x: [1, 1, ...] & list.UniqueItems
    #|
  assert_true(ta_has_err_kind(ta_eval(open_dup_src), ValueConflict))
  // #5b: Nested validated Constrained values in UniqueItems & Contains
  let nested_ok_src =
    #|import "list"
    #|import "strings"
    #|u: list.UniqueItems([{a: "v" & strings.MinRunes(1)}, {a: "v"}])
    #|c1: list.Contains([{a: "v" & strings.MinRunes(1)}], {a: "v"})
    #|c2: list.Contains([], {a: "v" & strings.MinRunes(1)})
    #|
  let nested_val = ta_eval(nested_ok_src)
  assert_eq(@eval.collect_errors(nested_val), [])
  match nested_val {
    Struct(s) =>
      for f in s.fields {
        if f.name == "u" {
          assert_eq(f.value, Bool(false))
        } else if f.name == "c1" {
          assert_eq(f.value, Bool(true))
        } else if f.name == "c2" {
          assert_eq(f.value, Bool(false))
        }
      }
    _ => fail("expected struct result")
  }
  let nested_fail_src =
    #|import "list"
    #|import "strings"
    #|u: list.UniqueItems([{a: "" & strings.MinRunes(1)}, {a: "v"}])
    #|
  assert_true(ta_has_err_kind(ta_eval(nested_fail_src), ValueConflict))
  let nested_contains_fail_src =
    #|import "list"
    #|import "strings"
    #|c: list.Contains([], {a: "" & strings.MinRunes(1)})
    #|
  assert_true(ta_has_err_kind(ta_eval(nested_contains_fail_src), ValueConflict))
  // Non-blocking: FlattenN depth cap with max_depth == 2147483647 must not overflow Int32
  let max_depth_budget = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_depth: 2147483647,
  })
  let nested_list : @eval.Value = List({
    elems: [
      List({ elems: [ta_int(1), ta_int(2)], tail: None, }),
      List({ elems: [ta_int(3)], tail: None, }),
    ],
    tail: None,
  })
  assert_eq(
    @builtins.eval_list_call(
      "FlattenN",
      [
        nested_list,
        @eval.Value::Int(
          @eval.parse_int_literal("99999999999999999999").unwrap(),
        ),
      ],
      max_depth_budget,
    ),
    Some(List({ elems: [ta_int(1), ta_int(2), ta_int(3)], tail: None, })),
  )
}

///|
test "batch3 math Pow exact BigInt parity Ceil Floor Round output bytes and huge BigInt fast reject" {
  let b = ta_budget()
  // #6: Exact BigInt parity in math.Pow for exponents > 2^53
  let odd_big = @eval.parse_int_literal("9007199254740993").unwrap()
  let even_big = @eval.parse_int_literal("9007199254740992").unwrap()
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(-1), Int(odd_big)], b),
    Some(@eval.Value::float(-1.0)),
  )
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(-1), Int(even_big)], b),
    Some(@eval.Value::float(1.0)),
  )
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(-1), Int(-odd_big)], b),
    Some(@eval.Value::float(-1.0)),
  )
  assert_eq(
    @builtins.eval_math_call("Pow", [ta_int(-1), Int(-even_big)], b),
    Some(@eval.Value::float(1.0)),
  )
  let pow_src =
    #|import "math"
    #|p: math.Pow(-1, 9007199254740993)
    #|
  let pow_val = ta_eval(pow_src)
  assert_eq(@eval.collect_errors(pow_val), [])
  match pow_val {
    Struct(s) => assert_eq(s.fields[0].value, @eval.Value::float(-1.0))
    _ => fail("expected struct result")
  }
  // Exact integer-valued Decimal exponents avoid premature Double overflow
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [ta_int(-1), Float(@eval.Decimal::parse("1e400").unwrap())],
      b,
    ),
    Some(@eval.Value::float(1.0)),
  )
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [ta_int(-1), Float(@eval.Decimal::parse("1e5000").unwrap())],
      b,
    ),
    Some(@eval.Value::float(1.0)),
  )
  // Near-1 base values that round to 1.0 in Double must not miscompute (1.00000000000000001^1e400 != 1.0)
  assert_true(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("1.00000000000000001").unwrap()),
        Float(@eval.Decimal::parse("1e400").unwrap()),
      ],
      b,
    )
    .unwrap()
    .is_bottom(),
  )
  assert_true(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("-1.00000000000000001").unwrap()),
        Float(@eval.Decimal::parse("1e400").unwrap()),
      ],
      b,
    )
    .unwrap()
    .is_bottom(),
  )
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("0.99999999999999999").unwrap()),
        Float(@eval.Decimal::parse("1e400").unwrap()),
      ],
      b,
    ),
    Some(@eval.Value::float(0.0)),
  )
  // Tiny positive/negative exponents on near-1 bases underflow (base-1)*exp toward 0, yielding 1.0
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("1.00000000000000001").unwrap()),
        Float(@eval.Decimal::parse("-1e-99999").unwrap()),
      ],
      b,
    ),
    Some(@eval.Value::float(1.0)),
  )
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("1.00000000000000001").unwrap()),
        Float(@eval.Decimal::parse("1e-99999").unwrap()),
      ],
      b,
    ),
    Some(@eval.Value::float(1.0)),
  )
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("0.99999999999999999").unwrap()),
        Float(@eval.Decimal::parse("-1e-99999").unwrap()),
      ],
      b,
    ),
    Some(@eval.Value::float(1.0)),
  )
  // Twin sub-double non-zero base cases: tiny exponent yields 1.0; moderate fractional exponent fails closed
  assert_eq(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("1e-400").unwrap()),
        Float(@eval.Decimal::parse("1e-99999").unwrap()),
      ],
      b,
    ),
    Some(@eval.Value::float(1.0)),
  )
  assert_true(
    @builtins.eval_math_call(
      "Pow",
      [
        Float(@eval.Decimal::parse("1e-400").unwrap()),
        Float(@eval.Decimal::parse("0.001").unwrap()),
      ],
      b,
    )
    .unwrap()
    .is_bottom(),
  )
  // #7: Exact output-bytes check for Ceil / Floor / Round on both Int and Float branches
  let one_byte_limits = { ..@eval.EvalLimits::default(), max_output_bytes: 1, }
  assert_eq(
    @builtins.eval_math_call(
      "Ceil",
      [@eval.Value::float(0.1)],
      ta_budget(limits=one_byte_limits),
    ),
    Some(ta_int(1)),
  )
  assert_eq(
    @builtins.eval_math_call(
      "Ceil",
      [@eval.Value::float(9.0)],
      ta_budget(limits=one_byte_limits),
    ),
    Some(ta_int(9)),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call(
        "Ceil",
        [@eval.Value::float(10.0)],
        ta_budget(limits=one_byte_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call(
        "Floor",
        [@eval.Value::float(-1.0)],
        ta_budget(limits=one_byte_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call(
        "Round",
        [ta_int(123)],
        ta_budget(limits=one_byte_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_eq(
    @builtins.eval_math_call(
      "Round",
      [ta_int(0)],
      ta_budget(limits=one_byte_limits),
    ),
    Some(ta_int(0)),
  )
  // Non-blocking: huge BigInt with bit_length > 1024 rejected in O(1) without decimal string allocation
  let huge = BigInt::from_int(1) << 20000
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Sqrt", [Int(huge)], b).unwrap(),
      InvalidOp,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_math_call("Pow", [Int(huge), ta_int(2)], b).unwrap(),
      InvalidOp,
    ),
  )
}

///|
test "round3 regressions: KMP early impossible-match, incremental LPS budget, and UniqueItems open nested Pending" {
  // 1a. Impossible-match fast path: 1 remaining step returns immediately without building LPS
  let one_step_limits = { ..@eval.EvalLimits::default(), max_eval_steps: 1, }
  assert_eq(
    @builtins.eval_strings_call(
      "Contains",
      [String(""), String("ab")],
      ta_budget(limits=one_step_limits),
    ),
    Some(Bool(false)),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Split",
      [String(""), String("ab")],
      ta_budget(limits=one_step_limits),
    ),
    Some(List({ elems: [String("")], tail: None, })),
  )
  assert_eq(
    @builtins.eval_strings_call(
      "Replace",
      [String(""), String("ab"), String("c"), ta_int(-1)],
      ta_budget(limits=one_step_limits),
    ),
    Some(String("")),
  )
  // 1b. Huge pattern with tiny step budget hits ResourceLimit incrementally before full LPS allocation
  let big_buf = StringBuilder()
  for _ in 0..<5000 {
    big_buf.write_char('a')
  }
  let big_str = big_buf.to_string()
  let tiny_step_limits = { ..@eval.EvalLimits::default(), max_eval_steps: 5, }
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Contains",
        [String(big_str), String(big_str)],
        ta_budget(limits=tiny_step_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Split",
        [String(big_str), String(big_str)],
        ta_budget(limits=tiny_step_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  assert_true(
    ta_has_err_kind(
      @builtins.eval_strings_call(
        "Replace",
        [String(big_str), String(big_str), String("b"), ta_int(-1)],
        ta_budget(limits=tiny_step_limits),
      ).unwrap(),
      ResourceLimit,
    ),
  )
  // 2. UniqueItems preserves Pending on open nested schema while failing violated nested constraints
  let b = ta_budget()
  let open_nested_elem = @eval.make_constrained(
    List({ elems: [ta_int(1)], tail: Some(Top), }),
    [Builtin("list", "MaxItems", [ta_int(2)])],
    b,
  )
  let open_outer_list : @eval.Value = List({
    elems: [open_nested_elem],
    tail: Some(Top),
  })
  assert_eq(
    @builtins.validate_list_builtin("UniqueItems", [], open_outer_list, b),
    Pending,
  )
  let open_constrained_outer = @eval.make_constrained(
    open_outer_list,
    [Builtin("list", "UniqueItems", [])],
    b,
  )
  let validated_open = @eval.validate_determined_constraints(
    open_constrained_outer,
    b,
    validator=@builtins.validate_builtin,
  )
  assert_eq(@eval.collect_errors(validated_open), [])
  let open_nested_src =
    #|import "list"
    #|x: [[1, ...] & list.MaxItems(2), ...] & list.UniqueItems
    #|
  assert_eq(@eval.collect_errors(ta_eval(open_nested_src)), [])
  // Violated concrete nested constraint fails ValueConflict
  let bad_nested_src =
    #|import "list"
    #|x: [[1, 2, 3] & list.MaxItems(2), ...] & list.UniqueItems
    #|
  assert_true(ta_has_err_kind(ta_eval(bad_nested_src), ValueConflict))
  let bad_open_nested_src =
    #|import "list"
    #|x: [[1, 2, 3, ...] & list.MaxItems(2), ...] & list.UniqueItems
    #|
  assert_true(ta_has_err_kind(ta_eval(bad_open_nested_src), ValueConflict))
  // A singleton has no duplicate pair, even for an open item. A duplicate prefix is false.
  assert_eq(
    @builtins.eval_list_call(
      "UniqueItems",
      [List({ elems: [open_nested_elem], tail: None, })],
      b,
    ),
    Some(Bool(true)),
  )
  assert_eq(
    @builtins.eval_list_call(
      "UniqueItems",
      [List({ elems: [ta_int(1), ta_int(1), open_nested_elem], tail: None, })],
      b,
    ),
    Some(Bool(false)),
  )
}

///|
test "math: high-precision Decimal MultipleOf and rounding" {
  let b = ta_budget()
  let mult_ok_src =
    #|import "math"
    #|
    #|ok1: math.MultipleOf(0.01) & 10000000000000000.01
    #|ok2: math.MultipleOf(0.000000000000000001) & 0.000000000000000003
    #|fl: math.Floor(-1.00000000000000001)
    #|ce: math.Ceil(1.00000000000000001)
    #|rd: math.Round(-2.5)
    #|
  let v_ok = ta_eval(mult_ok_src)
  assert_eq(@eval.collect_errors(v_ok), [])
  let get_f = fn(name : String) -> @eval.Value? {
    match v_ok {
      Struct(s) =>
        for f in s.fields {
          if f.name == name {
            return Some(f.value)
          }
        }
      _ => ()
    }
    None
  }
  assert_eq(get_f("fl"), Some(@eval.Value::Int(BigInt::from_int(-2))))
  assert_eq(get_f("ce"), Some(@eval.Value::Int(BigInt::from_int(2))))
  assert_eq(get_f("rd"), Some(@eval.Value::Int(BigInt::from_int(-3))))
  let mult_bad_src =
    #|import "math"
    #|
    #|bad: math.MultipleOf(0.01) & 10000000000000000.005
    #|
  assert_true(ta_has_err_kind(ta_eval(mult_bad_src), ValueConflict))
  // Direct builtin validation on Decimal with > 17 digits
  let m01 = @eval.Value::decimal(@eval.Decimal::parse("0.01").unwrap())
  let ok_v = @eval.Value::decimal(
    @eval.Decimal::parse("10000000000000000.01").unwrap(),
  )
  let bad_v = @eval.Value::decimal(
    @eval.Decimal::parse("10000000000000000.005").unwrap(),
  )
  assert_eq(@builtins.validate_math_builtin("MultipleOf", [m01], ok_v, b), Pass)
  assert_true(
    @builtins.validate_math_builtin("MultipleOf", [m01], bad_v, b) is Fail(_),
  )
  // Zero-allocation extreme exponents, Int/Float cross-normalization, negative & zero operands
  let dec_pos = @eval.Value::decimal(@eval.Decimal::parse("1e10000").unwrap())
  let dec_neg = @eval.Value::decimal(@eval.Decimal::parse("1e-10000").unwrap())
  assert_eq(
    @builtins.validate_math_builtin("MultipleOf", [dec_neg], dec_pos, b),
    Pass,
  )
  match @builtins.validate_math_builtin("MultipleOf", [dec_pos], dec_neg, b) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for 1e-10000 / 1e10000")
  }
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [dec_neg],
      @eval.Value::float(0.0),
      b,
    ),
    Pass,
  )
  let f10_0 = @eval.Value::decimal(@eval.Decimal::parse("10.0").unwrap())
  let f0_08 = @eval.Value::decimal(@eval.Decimal::parse("0.08").unwrap())
  let f0_04 = @eval.Value::decimal(@eval.Decimal::parse("0.04").unwrap())
  assert_eq(
    @builtins.validate_math_builtin("MultipleOf", [f10_0], ta_int(10), b),
    Pass,
  )
  assert_eq(
    @builtins.validate_math_builtin("MultipleOf", [f0_08], ta_int(10), b),
    Pass,
  )
  match @builtins.validate_math_builtin("MultipleOf", [f0_08], ta_int(1), b) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected ValueConflict for 1 / 0.08")
  }
  assert_eq(
    @builtins.validate_math_builtin("MultipleOf", [f0_04], ta_int(1), b),
    Pass,
  )
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::decimal(@eval.Decimal::parse("0.1").unwrap())],
      @eval.Value::decimal(@eval.Decimal::parse("-0.3").unwrap()),
      b,
    ),
    Pass,
  )
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::decimal(@eval.Decimal::parse("-0.1").unwrap())],
      @eval.Value::decimal(@eval.Decimal::parse("0.3").unwrap()),
      b,
    ),
    Pass,
  )
  // Pre-string bit_length step budget rejects huge trailing-zero BigInt before to_string()
  let huge_tz = @eval.Value::Int(
    BigInt::from_int(10) * (BigInt::from_int(1) << 50000),
  )
  let tight_steps = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 50,
  })
  match
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::float(0.5)],
      huge_tz,
      tight_steps,
    ) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ =>
      fail("expected ResourceLimit for huge trailing-zero BigInt in MultipleOf")
  }
  // Tight max_output_bytes MUST NOT falsely reject internal BigInt normalization (e.g. 900 with max_output_bytes=3)
  let tiny_out = ta_budget(limits={
    ..@eval.EvalLimits::default(),
    max_output_bytes: 3,
  })
  assert_eq(
    @builtins.validate_math_builtin(
      "MultipleOf",
      [@eval.Value::float(9.0)],
      ta_int(900),
      tiny_out,
    ),
    Pass,
  )
}

///|
test "BA02 terminal uniqueness projection keeps schema refinable after a successful export" {
  let session = @eval.SchemaSession::from_sources(
    ["import \"list\"\nx: list.UniqueItems() & [*1|2,1]\n"],
    ta_config(),
  )
  let projected = session.resolve_for_concrete()
  assert_true(@eval.collect_errors(projected).is_empty())
  let same = session
    .unify_file(@syntax.parse_file("x: [1,1]").unwrap())
    .resolve_for_concrete()
  let distinct = session
    .unify_file(@syntax.parse_file("x: [2,1]").unwrap())
    .resolve_for_concrete()
  assert_true(ta_has_err_kind(same, ValueConflict))
  assert_true(@eval.collect_errors(distinct).is_empty())
}

///|
test "BA02 terminal prefix projection does not erase uniqueness from open-list refinements" {
  let session = @eval.SchemaSession::from_sources(
    ["import \"list\"\nx: list.UniqueItems() & [1,...number]\n"],
    ta_config(),
  )
  assert_true(@eval.collect_errors(session.resolve_for_concrete()).is_empty())
  let mixed = @syntax.parse_file("x: [1,1.0]").unwrap()
  let equal = @syntax.parse_file("x: [1,1]").unwrap()
  assert_true(
    @eval.collect_errors(session.unify_file(mixed).resolve_for_concrete()).is_empty(),
  )
  assert_true(
    ta_has_err_kind(
      session.unify_file(equal).resolve_for_concrete(),
      ValueConflict,
    ),
  )
}

///|
test "BA02 retains previously decidable marked defaults and shared patterned records" {
  let src =
    #|import "list"
    #|_P: {[string]: int}
    #|shared: list.UniqueItems([_P,_P]) & false
    #|differentPattern: list.UniqueItems([_P,{[string]:number}]) & true
    #|marked: list.UniqueItems([*1|2,2|*1]) & false
    #|otherBranch: list.UniqueItems([*1|2,*1|3]) & true
    #|otherKind: list.UniqueItems([*1|2,*1|2.0]) & true
  let value = @eval.SchemaSession::from_sources([src], ta_config()).resolve_for_concrete()
  assert_true(@eval.collect_errors(value).is_empty())
}
