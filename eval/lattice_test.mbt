///|
fn fresh_budget() -> @eval.EvalBudget {
  @eval.EvalBudget::new(@eval.EvalLimits::default())
}

///|
fn mk_int(n : Int32) -> @eval.Value {
  Int(BigInt::from_int(n))
}

///|
fn mk_int_kind() -> @eval.Value {
  NumKind(@eval.NumBounds::of_kind(Int))
}

///|
fn mk_float_kind() -> @eval.Value {
  NumKind(@eval.NumBounds::of_kind(Float))
}

///|
fn mk_num_kind() -> @eval.Value {
  NumKind(@eval.NumBounds::of_kind(Number))
}

///|
fn mk_str_kind() -> @eval.Value {
  StringKind(@eval.StringBounds::any(), @eval.RegexConstraints::empty())
}

///|
fn mk_bytes_kind() -> @eval.Value {
  BytesKind(@eval.BytesBounds::any())
}

///|
fn mk_field(name : String, value : @eval.Value) -> @eval.StructField {
  { name, kind: Regular, constraint: Normal, value, }
}

///|
fn mk_struct(fields : Array[@eval.StructField]) -> @eval.Value {
  Struct(@eval.StructValue::normalized(fields, [], [], false))
}

///|
fn mk_disj(items : Array[@eval.Disjunct]) -> @eval.Value {
  @eval.make_disjunction(items, fresh_budget())
}

///|
test "lattice laws: identity, absorption, idempotence, commutativity, associativity" {
  let num_gt0 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Gt, @eval.NumValue::int(BigInt::from_int(0))).unwrap(),
  )
  let num_lt10 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Lt, @eval.NumValue::int(BigInt::from_int(10))).unwrap(),
  )
  let str_re : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_match("^app-").unwrap(),
  )
  let b1 : Bytes = b"abc"
  let b2 : Bytes = b"abd"
  let samples : Array[@eval.Value] = [
    Top,
    @eval.bottom_err(ValueConflict, "err1"),
    Null,
    BoolKind,
    Bool(true),
    Bool(false),
    mk_num_kind(),
    mk_int_kind(),
    mk_float_kind(),
    num_gt0,
    num_lt10,
    mk_int(5),
    @eval.Value::float(2.5),
    mk_str_kind(),
    str_re,
    String("app-web"),
    String("other"),
    mk_bytes_kind(),
    Bytes(b1),
    Bytes(b2),
    mk_struct([mk_field("a", mk_int_kind())]),
    mk_struct([mk_field("a", mk_int(5)), mk_field("b", String("ok"))]),
    List({ elems: [mk_int(1)], tail: Some(mk_int_kind()), }),
    List({ elems: [mk_int(1), mk_int(2)], tail: None, }),
    mk_disj([
      { value: mk_int(5), is_default: true, },
      { value: mk_int_kind(), is_default: false, },
    ]),
  ]
  for x in samples {
    // Top identity
    assert_eq(@eval.unify(Top, x, fresh_budget()), x)
    assert_eq(@eval.unify(x, Top, fresh_budget()), x)
    // Idempotence
    assert_eq(@eval.unify(x, x, fresh_budget()), x)
    // Bottom absorption
    let bot = @eval.bottom_err(ValueConflict, "boom")
    assert_true(@eval.unify(bot, x, fresh_budget()).is_bottom())
    assert_true(@eval.unify(x, bot, fresh_budget()).is_bottom())
  }
  // Commutativity for all pairs
  for x in samples {
    for y in samples {
      let xy = @eval.unify(x, y, fresh_budget())
      let yx = @eval.unify(y, x, fresh_budget())
      assert_eq(xy, yx)
    }
  }
  // Associativity on representative triples
  let triples : Array[(@eval.Value, @eval.Value, @eval.Value)] = [
    (mk_num_kind(), num_gt0, num_lt10),
    (mk_int_kind(), num_gt0, mk_int(5)),
    (mk_str_kind(), str_re, String("app-web")),
    (
      mk_struct([mk_field("a", mk_int_kind())]),
      mk_struct([mk_field("a", num_gt0), mk_field("b", mk_str_kind())]),
      mk_struct([mk_field("a", mk_int(5)), mk_field("b", String("hi"))]),
    ),
    (
      List({ elems: [mk_int_kind()], tail: Some(mk_int_kind()), }),
      List({ elems: [num_gt0, num_lt10], tail: Some(num_gt0), }),
      List({ elems: [mk_int(5), mk_int(7)], tail: None, }),
    ),
    (
      mk_disj([
        { value: String("a"), is_default: true, },
        { value: mk_str_kind(), is_default: false, },
      ]),
      mk_disj([
        { value: String("b"), is_default: false, },
        { value: mk_str_kind(), is_default: false, },
      ]),
      mk_str_kind(),
    ),
  ]
  for triple in triples {
    let (a, b, c) = triple
    let lhs = @eval.unify(@eval.unify(a, b, fresh_budget()), c, fresh_budget())
    let rhs = @eval.unify(a, @eval.unify(b, c, fresh_budget()), fresh_budget())
    assert_eq(lhs, rhs)
  }
}

///|
test "scalars, float normalization, bounds, regexes, and error merging" {
  // Float edge cases: -0.0 normalized to 0.0, NaN/Inf rejected
  assert_eq(@eval.Value::float(-0.0), @eval.Value::float(0.0))
  assert_eq(
    @eval.unify(
      @eval.Value::float(-0.0),
      @eval.Value::float(0.0),
      fresh_budget(),
    ),
    @eval.Value::float(0.0),
  )
  assert_true(@eval.Value::float(0.0 / 0.0).is_bottom())
  assert_true(@eval.Value::float(1.0 / 0.0).is_bottom())
  // Int vs Float is TypeConflict
  let int_float = @eval.unify(
    mk_int(1),
    @eval.Value::float(1.0),
    fresh_budget(),
  )
  assert_eq(int_float.errors()[0].kind, TypeConflict)
  // Bottom & Bottom merges errors canonically
  let b1 = @eval.bottom_err(ValueConflict, "e1")
  let b2 = @eval.bottom_err(TypeConflict, "e2")
  assert_eq(
    @eval.unify(b1, b2, fresh_budget()),
    @eval.unify(b2, b1, fresh_budget()),
  )
  assert_eq(@eval.unify(b1, b2, fresh_budget()).errors().length(), 2)
  // Regex constraints
  let re_pos : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_match("^app-[0-9]+$").unwrap(),
  )
  let re_neg : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_not_match("^app-0$").unwrap(),
  )
  let re_both = @eval.unify(re_pos, re_neg, fresh_budget())
  assert_eq(
    @eval.unify(re_both, String("app-42"), fresh_budget()),
    String("app-42"),
  )
  let re_bad = @eval.unify(re_both, String("app-0"), fresh_budget())
  assert_eq(re_bad.errors()[0].kind, RegexConflict)
  // Conflicting same regex =~x & !~x
  let re_same_neg : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_not_match("^app-[0-9]+$").unwrap(),
  )
  assert_eq(
    @eval.unify(re_pos, re_same_neg, fresh_budget()).errors()[0].kind,
    RegexConflict,
  )
  // Bytes bounds
  let b_ge : @eval.Value = BytesKind(@eval.BytesBounds::from_bound(Ge, b"aa"))
  let b_lt : @eval.Value = BytesKind(@eval.BytesBounds::from_bound(Lt, b"az"))
  let b_range = @eval.unify(b_ge, b_lt, fresh_budget())
  assert_eq(@eval.unify(b_range, Bytes(b"am"), fresh_budget()), Bytes(b"am"))
  assert_eq(
    @eval.unify(b_range, Bytes(b"az"), fresh_budget()).errors()[0].kind,
    BoundsConflict,
  )
}

///|
test "disjunctions, default propagation, resolution, and branch budget" {
  let d_default_a = mk_disj([
    { value: String("a"), is_default: true, },
    { value: mk_str_kind(), is_default: false, },
  ])
  // (*"a" | string) & string keeps "a" default
  let kept = @eval.unify(d_default_a, mk_str_kind(), fresh_budget())
  assert_eq(kept, d_default_a)
  assert_eq(@eval.resolve_default(kept, fresh_budget()), String("a"))
  // (*"a" | string) & "b" preserves default_eliminated until resolve_default
  let b_elim = @eval.unify(d_default_a, String("b"), fresh_budget())
  assert_eq(
    b_elim,
    Disjunction({
      items: [{ value: String("b"), is_default: false, }],
      default_eliminated: true,
    }),
  )
  assert_eq(@eval.resolve_default(b_elim, fresh_budget()), String("b"))
  // (*1 | int) & (*2 | int) drops conflicting defaults
  let d1 = mk_disj([
    { value: mk_int(1), is_default: true, },
    { value: mk_int_kind(), is_default: false, },
  ])
  let d2 = mk_disj([
    { value: mk_int(2), is_default: true, },
    { value: mk_int_kind(), is_default: false, },
  ])
  let conflict_def = @eval.unify(d1, d2, fresh_budget())
  match conflict_def {
    Disjunction(d) => {
      for item in d.items {
        assert_false(item.is_default)
      }
      assert_eq(d.items.length(), 3)
      assert_true(d.default_eliminated)
    }
    _ => fail("expected disjunction without defaults")
  }
  // (*1 | int) & >5 -> preserves default_eliminated; resolves to int & >5
  let gt5 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Gt, @eval.NumValue::int(BigInt::from_int(5))).unwrap(),
  )
  let expected_gt5 = @eval.unify(mk_int_kind(), gt5, fresh_budget())
  let gt5_elim = @eval.unify(d1, gt5, fresh_budget())
  assert_eq(
    gt5_elim,
    Disjunction({
      items: [{ value: expected_gt5, is_default: false, }],
      default_eliminated: true,
    }),
  )
  assert_eq(@eval.resolve_default(gt5_elim, fresh_budget()), expected_gt5)
  // Ambiguous default (*1 | *2)
  let ambig = mk_disj([
    { value: mk_int(1), is_default: true, },
    { value: mk_int(2), is_default: true, },
  ])
  let resolved_ambig = @eval.resolve_default(ambig, fresh_budget())
  assert_eq(resolved_ambig.errors()[0].kind, AmbiguousDefault)
  // Unmarked disjunction stays unresolved
  let unmarked = mk_disj([
    { value: mk_int(1), is_default: false, },
    { value: mk_int(2), is_default: false, },
  ])
  assert_eq(@eval.resolve_default(unmarked, fresh_budget()), unmarked)
  // Nested flattening preserves default: (*"a" | "b") | "c" == *"a" | ("b" | "c")
  let lhs_flat = mk_disj([
    {
      value: mk_disj([
        { value: String("a"), is_default: true, },
        { value: String("b"), is_default: false, },
      ]),
      is_default: false,
    },
    { value: String("c"), is_default: false, },
  ])
  let rhs_flat = mk_disj([
    { value: String("a"), is_default: true, },
    {
      value: mk_disj([
        { value: String("b"), is_default: false, },
        { value: String("c"), is_default: false, },
      ]),
      is_default: false,
    },
  ])
  assert_eq(lhs_flat, rhs_flat)
  assert_eq(@eval.resolve_default(lhs_flat, fresh_budget()), String("a"))
  // Struct disjunction elimination: ({a: 1} | {a: 2}) & {a: 2} -> {a: 2}
  let sd = mk_disj([
    { value: mk_struct([mk_field("a", mk_int(1))]), is_default: false, },
    { value: mk_struct([mk_field("a", mk_int(2))]), is_default: false, },
  ])
  assert_eq(
    @eval.unify(sd, mk_struct([mk_field("a", mk_int(2))]), fresh_budget()),
    mk_struct([mk_field("a", mk_int(2))]),
  )
  // Combinatorial explosion hits DisjunctionBranchesExceeded
  let tight_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_disjunction_branches: 4,
  }
  let big_a = @eval.make_disjunction(
    [
      { value: mk_int(1), is_default: false, },
      { value: mk_int(2), is_default: false, },
      { value: mk_int(3), is_default: false, },
    ],
    @eval.EvalBudget::new(tight_limits),
  )
  let big_b = @eval.make_disjunction(
    [
      { value: mk_int(1), is_default: false, },
      { value: mk_int(2), is_default: false, },
      { value: mk_int(3), is_default: false, },
    ],
    @eval.EvalBudget::new(tight_limits),
  )
  let exploded = @eval.unify(big_a, big_b, @eval.EvalBudget::new(tight_limits))
  assert_eq(exploded.errors()[0].kind, ResourceLimit)
}

///|
test "struct closedness, pattern constraints, hidden/def exemption, and paths" {
  // Basic close_value rejects extra regular field with exact path
  let schema = @eval.close_value(
    mk_struct([
      mk_field("host", mk_str_kind()),
      mk_field("nested", mk_struct([mk_field("port", mk_int_kind())])),
    ]),
    fresh_budget(),
  )
  let ok_data = mk_struct([
    mk_field("host", String("localhost")),
    mk_field("nested", mk_struct([mk_field("port", mk_int(8080))])),
  ])
  assert_false(@eval.unify(schema, ok_data, fresh_budget()).is_bottom())
  // Extra top-level field
  let bad_top = mk_struct([
    mk_field("host", String("localhost")),
    mk_field("extra", mk_int(1)),
  ])
  let res_top = @eval.unify(schema, bad_top, fresh_budget())
  assert_true(res_top.is_bottom())
  assert_eq(res_top.errors()[0].kind, FieldNotAllowed)
  assert_eq(res_top.errors()[0].format_path(), "extra")
  // Extra nested field (recursive closure)
  let bad_nested = mk_struct([
    mk_field("host", String("localhost")),
    mk_field(
      "nested",
      mk_struct([mk_field("port", mk_int(80)), mk_field("tls", Bool(true))]),
    ),
  ])
  let res_nested = @eval.unify(schema, bad_nested, fresh_budget())
  assert_true(res_nested.is_bottom())
  assert_eq(res_nested.errors()[0].kind, FieldNotAllowed)
  assert_eq(res_nested.errors()[0].format_path(), "nested.tls")
  // Hidden fields (_x), defs (#Def), hidden defs (_#H), and optional fields are exempt
  let exempt_data = mk_struct([
    mk_field("host", String("localhost")),
    { name: "_secret", kind: Hidden, constraint: Normal, value: mk_int(42), },
    { name: "#Helper", kind: Def, constraint: Normal, value: mk_str_kind(), },
    {
      name: "_#Internal",
      kind: HiddenDef,
      constraint: Normal,
      value: BoolKind,
    },
    { name: "opt", kind: Regular, constraint: Optional, value: mk_int_kind(), },
  ])
  assert_false(@eval.unify(schema, exempt_data, fresh_budget()).is_bottom())
  // Ellipsis (`...`) opens the struct so close_value does not reject extra fields
  let open_with_ellipsis = @eval.close_value(
    Struct(
      @eval.StructValue::normalized(
        [mk_field("a", mk_int_kind())],
        [],
        [],
        true,
      ),
    ),
    fresh_budget(),
  )
  assert_false(
    @eval.unify(
      open_with_ellipsis,
      mk_struct([mk_field("a", mk_int(1)), mk_field("b", String("ok"))]),
      fresh_budget(),
    ).is_bottom(),
  )
  // Pattern constraint [string]: int and [=~"^app-"]: int on closed struct
  let pat_all = @eval.close_value(
    Struct(
      @eval.StructValue::normalized(
        [],
        [
          {
            key_constraint: mk_str_kind(),
            value_constraint: mk_int_kind(),
            alias_name: None,
          },
        ],
        [],
        false,
      ),
    ),
    fresh_budget(),
  )
  assert_false(
    @eval.unify(
      pat_all,
      mk_struct([mk_field("anything", mk_int(7))]),
      fresh_budget(),
    ).is_bottom(),
  )
  let pat_bad_val = @eval.unify(
    pat_all,
    mk_struct([mk_field("anything", String("nope"))]),
    fresh_budget(),
  )
  assert_eq(pat_bad_val.errors()[0].kind, TypeConflict)
  assert_eq(pat_bad_val.errors()[0].format_path(), "anything")
  let app_pat = @eval.close_value(
    Struct(
      @eval.StructValue::normalized(
        [],
        [
          {
            key_constraint: StringKind(
              @eval.StringBounds::any(),
              @eval.RegexConstraints::from_match("^app-").unwrap(),
            ),
            value_constraint: mk_int_kind(),
            alias_name: None,
          },
        ],
        [],
        false,
      ),
    ),
    fresh_budget(),
  )
  assert_false(
    @eval.unify(
      app_pat,
      mk_struct([mk_field("app-api", mk_int(1))]),
      fresh_budget(),
    ).is_bottom(),
  )
  let app_bad_key = @eval.unify(
    app_pat,
    mk_struct([mk_field("db-main", mk_int(1))]),
    fresh_budget(),
  )
  assert_eq(app_bad_key.errors()[0].kind, FieldNotAllowed)
  assert_eq(app_bad_key.errors()[0].format_path(), "db-main")
  // AllowedSet AND-merging: close({a, b}) & close({b, c}) only permits b
  let c1 = @eval.close_value(
    mk_struct([mk_field("a", mk_int_kind()), mk_field("b", mk_int_kind())]),
    fresh_budget(),
  )
  let c2 = @eval.close_value(
    mk_struct([mk_field("b", mk_int_kind()), mk_field("c", mk_int_kind())]),
    fresh_budget(),
  )
  let both = @eval.unify(c1, c2, fresh_budget())
  assert_true(both.is_bottom())
  // With optional fields in schemas: close({a?: int, b?: int}) & close({b?: int, c?: int})
  let s1 = @eval.close_value(
    mk_struct([
      { name: "a", kind: Regular, constraint: Optional, value: mk_int_kind(), },
      { name: "b", kind: Regular, constraint: Optional, value: mk_int_kind(), },
    ]),
    fresh_budget(),
  )
  let s2 = @eval.close_value(
    mk_struct([
      { name: "b", kind: Regular, constraint: Optional, value: mk_int_kind(), },
      { name: "c", kind: Regular, constraint: Optional, value: mk_int_kind(), },
    ]),
    fresh_budget(),
  )
  let inter = @eval.unify(s1, s2, fresh_budget())
  assert_false(
    @eval.unify(inter, mk_struct([mk_field("b", mk_int(1))]), fresh_budget()).is_bottom(),
  )
  let reject_a = @eval.unify(
    inter,
    mk_struct([mk_field("a", mk_int(1))]),
    fresh_budget(),
  )
  assert_eq(reject_a.errors()[0].kind, FieldNotAllowed)
  assert_eq(reject_a.errors()[0].format_path(), "a")
  // collect_errors traverses nested manually constructed structs/lists
  let manual = mk_struct([
    mk_field(
      "arr",
      List({
        elems: [mk_int(1), @eval.bottom_err(ValueConflict, "bad")],
        tail: None,
      }),
    ),
  ])
  let collected = @eval.collect_errors(manual)
  assert_eq(collected.length(), 1)
  assert_eq(collected[0].format_path(), "arr.1")
}

///|
test "list unification: closed, open, tail propagation, and error paths" {
  // Closed & closed same length
  let l1 : @eval.Value = List({
    elems: [mk_int_kind(), String("x")],
    tail: None,
  })
  let l2 : @eval.Value = List({
    elems: [mk_int(10), mk_str_kind()],
    tail: None,
  })
  assert_eq(
    @eval.unify(l1, l2, fresh_budget()),
    List({ elems: [mk_int(10), String("x")], tail: None, }),
  )
  // Closed & closed mismatched length
  let l3 : @eval.Value = List({ elems: [mk_int(1)], tail: None, })
  assert_eq(@eval.unify(l1, l3, fresh_budget()).errors()[0].kind, ValueConflict)
  // Open & closed: tail applies to extra elements and result becomes closed
  let open_int : @eval.Value = List({
    elems: [mk_int(1)],
    tail: Some(mk_int_kind()),
  })
  let closed_3 : @eval.Value = List({
    elems: [mk_int_kind(), mk_int(2), mk_int(3)],
    tail: None,
  })
  assert_eq(
    @eval.unify(open_int, closed_3, fresh_budget()),
    List({ elems: [mk_int(1), mk_int(2), mk_int(3)], tail: None, }),
  )
  // Open & closed fails with indexed path when extra element conflicts with tail
  let bad_extra : @eval.Value = List({
    elems: [mk_int(1), String("bad")],
    tail: None,
  })
  let bad_res = @eval.unify(open_int, bad_extra, fresh_budget())
  assert_eq(bad_res.errors()[0].kind, TypeConflict)
  assert_eq(bad_res.errors()[0].format_path(), "1")
  // Open & open propagates unified tail
  let gt0 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Gt, @eval.NumValue::int(BigInt::from_int(0))).unwrap(),
  )
  let open_gt0 : @eval.Value = List({ elems: [], tail: Some(gt0), })
  let open_merged = @eval.unify(open_int, open_gt0, fresh_budget())
  let expected_tail = @eval.unify(mk_int_kind(), gt0, fresh_budget())
  assert_eq(
    open_merged,
    List({ elems: [mk_int(1)], tail: Some(expected_tail), }),
  )
}

///|
test "regressions: optional bottom collect_errors, def resolve_default, injective keys" {
  // 1. collect_errors skips Optional fields whose value is Bottom
  let opt_a = mk_struct([
    { name: "opt", kind: Regular, constraint: Optional, value: mk_int_kind(), },
  ])
  let opt_b = mk_struct([
    { name: "opt", kind: Regular, constraint: Optional, value: mk_str_kind(), },
  ])
  let opt_merged = @eval.unify(opt_a, opt_b, fresh_budget())
  assert_false(opt_merged.is_bottom())
  assert_eq(@eval.collect_errors(opt_merged), [])
  // 2. resolve_default leaves Def/HiddenDef untouched and propagates MaxDepthExceeded
  let ambig_def = mk_disj([
    { value: mk_int(1), is_default: true, },
    { value: mk_int(2), is_default: true, },
  ])
  let unique_def = mk_disj([
    { value: mk_int(7), is_default: true, },
    { value: mk_int_kind(), is_default: false, },
  ])
  let s_with_defs = mk_struct([
    mk_field("val", unique_def),
    { name: "#Schema", kind: Def, constraint: Normal, value: ambig_def, },
    {
      name: "_#Internal",
      kind: HiddenDef,
      constraint: Normal,
      value: ambig_def,
    },
  ])
  let resolved_defs = @eval.resolve_default(s_with_defs, fresh_budget())
  assert_eq(
    resolved_defs,
    mk_struct([
      mk_field("val", mk_int(7)),
      { name: "#Schema", kind: Def, constraint: Normal, value: ambig_def, },
      {
        name: "_#Internal",
        kind: HiddenDef,
        constraint: Normal,
        value: ambig_def,
      },
    ]),
  )
  assert_eq(@eval.collect_errors(resolved_defs), [])
  // MaxDepthExceeded propagation in Struct and List
  let shallow_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 1,
  }
  let nested_struct = mk_struct([mk_field("x", unique_def)])
  let depth_s = @eval.resolve_default(
    nested_struct,
    @eval.EvalBudget::new(shallow_limits),
  )
  assert_eq(depth_s.errors()[0].kind, ResourceLimit)
  let nested_list : @eval.Value = List({ elems: [unique_def], tail: None, })
  let depth_l = @eval.resolve_default(
    nested_list,
    @eval.EvalBudget::new(shallow_limits),
  )
  assert_eq(depth_l.errors()[0].kind, ResourceLimit)
  let nested_tail : @eval.Value = List({ elems: [], tail: Some(unique_def), })
  let depth_t = @eval.resolve_default(
    nested_tail,
    @eval.EvalBudget::new(shallow_limits),
  )
  assert_eq(depth_t.errors()[0].kind, ResourceLimit)
  // 3a. merge_errors commutativity with same format() but distinct kind, path boundary, or span.end
  let e_type = @eval.CueError::new(TypeConflict, "same msg")
  let e_val = @eval.CueError::new(ValueConflict, "same msg")
  assert_eq(
    @eval.merge_errors([e_type], [e_val]),
    @eval.merge_errors([e_val], [e_type]),
  )
  let e_dotted : @eval.CueError = {
    path: ["a.b"],
    kind: ValueConflict,
    message: "boom",
    span: None,
  }
  let e_split : @eval.CueError = {
    path: ["a", "b"],
    kind: ValueConflict,
    message: "boom",
    span: None,
  }
  assert_eq(
    @eval.merge_errors([e_dotted], [e_split]),
    @eval.merge_errors([e_split], [e_dotted]),
  )
  let p1 : @syntax.Position = { offset: 0, line: 1, column: 1, }
  let p2 : @syntax.Position = { offset: 2, line: 1, column: 3, }
  let p3 : @syntax.Position = { offset: 5, line: 1, column: 6, }
  let e_sp1 = @eval.CueError::new(ValueConflict, "boom", span={
    start: p1,
    end: p2,
  })
  let e_sp2 = @eval.CueError::new(ValueConflict, "boom", span={
    start: p1,
    end: p3,
  })
  assert_eq(
    @eval.merge_errors([e_sp1], [e_sp2]),
    @eval.merge_errors([e_sp2], [e_sp1]),
  )
  // 3b. AllowedSet and Struct commutativity with comma/colon/equals in field names
  let r_single : @eval.AllowedSet = {
    fields: ["a,b"],
    patterns: [],
    allow_all: false,
  }
  let r_pair : @eval.AllowedSet = {
    fields: ["a", "b"],
    patterns: [],
    allow_all: false,
  }
  let st_ab = @eval.StructValue::normalized([], [], [r_single, r_pair], false)
  let st_ba = @eval.StructValue::normalized([], [], [r_pair, r_single], false)
  assert_eq(st_ab, st_ba)
  let f_weird_1 = mk_struct([mk_field("a,b:n=1", mk_int(1))])
  let f_weird_2 = mk_struct([
    mk_field("a", mk_int(1)),
    mk_field("b:n=1", mk_int(1)),
  ])
  assert_eq(
    mk_disj([
      { value: f_weird_1, is_default: false, },
      { value: f_weird_2, is_default: false, },
    ]),
    mk_disj([
      { value: f_weird_2, is_default: false, },
      { value: f_weird_1, is_default: false, },
    ]),
  )
}

///|
test "wave B #1: disjunction default elimination preserves associativity" {
  let a = mk_disj([
    { value: mk_int(1), is_default: true, },
    { value: mk_int(2), is_default: false, },
  ])
  let b = mk_disj([
    { value: mk_int(1), is_default: false, },
    { value: mk_int(2), is_default: true, },
  ])
  let ab = @eval.unify(a, b, fresh_budget())
  let lhs = @eval.unify(ab, b, fresh_budget())
  let rhs = @eval.unify(a, @eval.unify(b, b, fresh_budget()), fresh_budget())
  assert_eq(lhs, rhs)
  assert_eq(
    @eval.resolve_default(lhs, fresh_budget()),
    @eval.resolve_default(rhs, fresh_budget()),
  )
  match lhs {
    Disjunction(d) => {
      assert_true(d.default_eliminated)
      assert_eq(d.items.length(), 2)
      for item in d.items {
        assert_false(item.is_default)
      }
    }
    _ => fail("expected Disjunction with default_eliminated=true")
  }
  // (*1 | 2) & (1 | 2) still keeps *1 when right side has no defaults
  let plain = mk_disj([
    { value: mk_int(1), is_default: false, },
    { value: mk_int(2), is_default: false, },
  ])
  let kept = @eval.unify(a, plain, fresh_budget())
  assert_eq(@eval.resolve_default(kept, fresh_budget()), mk_int(1))
  match kept {
    Disjunction(d) => assert_false(d.default_eliminated)
    _ => fail("expected Disjunction")
  }
  // Flattening a default-eliminated disjunction preserves default_eliminated
  let flat_elim = mk_disj([
    { value: ab, is_default: false, },
    { value: mk_int(3), is_default: false, },
  ])
  match flat_elim {
    Disjunction(d) => {
      assert_true(d.default_eliminated)
      assert_eq(d.items.length(), 3)
    }
    _ => fail("expected Disjunction with default_eliminated=true")
  }
}

///|
test "wave B #2: check_struct_closedness step budget and O(n log n) error dedup" {
  let fields : Array[@eval.StructField] = []
  for i in 0..<500 {
    fields.push(mk_field("f_\{i}", mk_int(i)))
  }
  let closed = @eval.StructValue::normalized(
    fields,
    [],
    [{ fields: ["only_allowed"], patterns: [], allow_all: false, }],
    false,
  )
  let tight : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 50,
  }
  let res = @eval.check_struct_closedness(closed, @eval.EvalBudget::new(tight))
  assert_true(res.is_bottom())
  assert_eq(res.errors().length(), 1)
  assert_eq(res.errors()[0].kind, ResourceLimit)
  assert_true(res.errors()[0].message.contains("evaluation steps"))
  // dedup_sorted_errors collapses duplicates and sorts canonically
  let e1 = @eval.CueError::new(ValueConflict, "b")
  let e2 = @eval.CueError::new(TypeConflict, "a")
  let deduped = @eval.dedup_sorted_errors([e1, e2, e1, e2, e1])
  assert_eq(deduped, [e2, e1])
}

///|
test "wave B #3: key_matches propagates actual ResourceLimit error, not errs[0]" {
  let mixed_bottom : @eval.Value = Bottom([
    @eval.CueError::new(ValueConflict, "non-limit first"),
    @eval.CueError::new(ResourceLimit, "actual resource limit"),
  ])
  let pat_struct : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [],
      [
        {
          key_constraint: mixed_bottom,
          value_constraint: mk_int_kind(),
          alias_name: None,
        },
      ],
      [],
      false,
    ),
  )
  let target = mk_struct([mk_field("a", mk_int(1))])
  let res = @eval.unify(pat_struct, target, fresh_budget())
  assert_true(res.is_bottom())
  assert_eq(res.errors().length(), 1)
  assert_eq(res.errors()[0].kind, ResourceLimit)
  assert_eq(res.errors()[0].message, "actual resource limit")
  // Also via check_struct_closedness rule patterns
  let closed_pat = @eval.StructValue::normalized(
    [mk_field("a", mk_int(1))],
    [],
    [{ fields: [], patterns: [mixed_bottom], allow_all: false, }],
    false,
  )
  let res2 = @eval.check_struct_closedness(closed_pat, fresh_budget())
  assert_true(res2.is_bottom())
  assert_eq(res2.errors().length(), 1)
  assert_eq(res2.errors()[0].kind, ResourceLimit)
  assert_eq(res2.errors()[0].message, "actual resource limit")
}

///|
test "wave B #4: make_disjunction respects max_depth in canonical key computation" {
  fn wrap_list(inner : @eval.Value, depth : Int32) -> @eval.Value {
    let mut cur = inner
    for _ in 0..<depth {
      cur = List({ elems: [cur], tail: None, })
    }
    cur
  }
  let deep1 = wrap_list(mk_int(1), 6)
  let deep2 = wrap_list(mk_int(2), 6)
  let shallow : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 2,
  }
  let res = @eval.make_disjunction(
    [{ value: deep1, is_default: false, }, { value: deep2, is_default: false, }],
    @eval.EvalBudget::new(shallow),
  )
  assert_true(res.is_bottom())
  assert_eq(res.errors().length(), 1)
  assert_eq(res.errors()[0].kind, ResourceLimit)
  assert_true(res.errors()[0].message.contains("depth"))
}

///|
test "wave B #5: count_file_ast_nodes short-circuits before pushing huge decls" {
  let zero_pos : @syntax.Position = { offset: 0, line: 1, column: 1, }
  let span : @syntax.Span = { start: zero_pos, end: zero_pos, }
  let decls : Array[@syntax.Decl] = []
  for _ in 0..<10000 {
    decls.push(@syntax.Decl::Ellipsis(span))
  }
  let large_file : @syntax.File = {
    pre_package_attrs: [],
    package_clause: None,
    imports: [],
    decls,
    span,
  }
  assert_eq(
    @eval.count_file_ast_nodes(large_file, 1),
    Err(@eval.LimitError::AstNodesExceeded(2, 1)),
  )
  // Also test huge List expr in run_ast_worklist
  let elems : Array[@syntax.ListElem] = []
  for _ in 0..<10000 {
    elems.push(@syntax.ListElem::Expr(@syntax.Expr::Null(span)))
  }
  let large_list : @syntax.Expr = @syntax.Expr::List(elems, None, false, span)
  assert_eq(
    @eval.count_expr_ast_nodes(large_list, 2),
    Err(@eval.LimitError::AstNodesExceeded(3, 2)),
  )
}

///|
test "wave B #6: empty Bottom([]) never slips through List, Struct, or Disjunction" {
  let empty_bot : @eval.Value = Bottom([])
  // List unification
  let list_a : @eval.Value = List({ elems: [empty_bot, mk_int(1)], tail: None, })
  let list_b : @eval.Value = List({ elems: [mk_int(1), mk_int(1)], tail: None, })
  let list_res = @eval.unify(list_a, list_b, fresh_budget())
  assert_true(list_res.is_bottom())
  assert_true(!list_res.errors().is_empty())
  assert_eq(list_res.errors()[0].format_path(), "0")
  // Struct unification
  let struct_a = mk_struct([mk_field("a", empty_bot)])
  let struct_b = mk_struct([mk_field("a", mk_int(1))])
  let struct_res = @eval.unify(struct_a, struct_b, fresh_budget())
  assert_true(struct_res.is_bottom())
  assert_true(!struct_res.errors().is_empty())
  assert_eq(struct_res.errors()[0].format_path(), "a")
  // Direct unify and make_disjunction
  let direct = @eval.unify(empty_bot, mk_int(1), fresh_budget())
  assert_true(direct.is_bottom())
  assert_true(!direct.errors().is_empty())
  let both_empty = @eval.unify(empty_bot, empty_bot, fresh_budget())
  assert_true(both_empty.is_bottom())
  assert_true(!both_empty.errors().is_empty())
  let disj_empty = @eval.make_disjunction(
    [{ value: empty_bot, is_default: false, }],
    fresh_budget(),
  )
  assert_true(disj_empty.is_bottom())
  assert_true(!disj_empty.errors().is_empty())
}

///|
test "round 3 #2: single-branch disjunction preserves default_eliminated associativity" {
  let a = mk_disj([
    { value: mk_int(0), is_default: true, },
    { value: BoolKind, is_default: false, },
  ])
  let b = mk_disj([
    { value: BoolKind, is_default: false, },
    { value: Null, is_default: false, },
  ])
  let c = mk_disj([
    { value: Bool(true), is_default: true, },
    { value: Bool(false), is_default: false, },
  ])
  let ab = @eval.unify(a, b, fresh_budget())
  assert_eq(
    ab,
    Disjunction({
      items: [{ value: BoolKind, is_default: false, }],
      default_eliminated: true,
    }),
  )
  assert_eq(@eval.resolve_default(ab, fresh_budget()), BoolKind)
  let lhs = @eval.unify(ab, c, fresh_budget())
  let rhs = @eval.unify(a, @eval.unify(b, c, fresh_budget()), fresh_budget())
  assert_eq(lhs, rhs)
  assert_eq(
    @eval.resolve_default(lhs, fresh_budget()),
    @eval.resolve_default(rhs, fresh_budget()),
  )
  match lhs {
    Disjunction(d) => {
      assert_true(d.default_eliminated)
      assert_eq(d.items.length(), 2)
      for item in d.items {
        assert_false(item.is_default)
      }
    }
    _ => fail("expected disjunction with eliminated default")
  }
}

///|
test "round 3 #3: resolve_default skips sort key for sole default candidate and propagates ResourceLimit" {
  // Deep #Def inside the sole default candidate should not hit max_depth = 2
  // because resolve_default does not descend into Def fields and skips
  // value_sort_key_checked when there is only 1 default candidate.
  let deep_def_val : @eval.Value = List({
    elems: [
      List({ elems: [List({ elems: [mk_int(1)], tail: None, })], tail: None, }),
    ],
    tail: None,
  })
  let struct_with_def : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "#Def",
          kind: @syntax.IdentKind::Def,
          constraint: @syntax.FieldConstraint::Normal,
          value: deep_def_val,
        },
      ],
      [],
      [],
      false,
    ),
  )
  let disj : @eval.Value = Disjunction({
    items: [
      { value: struct_with_def, is_default: true, },
      { value: mk_int(0), is_default: false, },
    ],
    default_eliminated: false,
  })
  let shallow : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 2,
  }
  let resolved = @eval.resolve_default(disj, @eval.EvalBudget::new(shallow))
  assert_eq(resolved, struct_with_def)
  // ResourceLimit on any branch propagates immediately from resolve_default
  let limit_disj : @eval.Value = Disjunction({
    items: [
      { value: mk_int(1), is_default: true, },
      {
        value: @eval.bottom_err(ResourceLimit, "eval steps exceeded"),
        is_default: false,
      },
    ],
    default_eliminated: false,
  })
  let lim_res = @eval.resolve_default(limit_disj, fresh_budget())
  assert_true(lim_res.is_bottom())
  assert_eq(lim_res.errors().length(), 1)
  assert_eq(lim_res.errors()[0].kind, ResourceLimit)
}

///|
test "round 3 #7: binary search AllowedSet.fields and step budget in write_allowed_set_key_checked" {
  let allowed_fields : Array[String] = []
  for i in 0..<100 {
    let tag = if i < 10 { "f0\{i}" } else { "f\{i}" }
    allowed_fields.push(tag)
  }
  let rule : @eval.AllowedSet = {
    fields: allowed_fields,
    patterns: [],
    allow_all: false,
  }
  let ok_struct = @eval.StructValue::normalized(
    [
      mk_field("f00", mk_int(0)),
      mk_field("f50", mk_int(50)),
      mk_field("f99", mk_int(99)),
    ],
    [],
    [rule],
    false,
  )
  assert_false(
    @eval.check_struct_closedness(ok_struct, fresh_budget()).is_bottom(),
  )
  for bad_name in ["a00", "f50a", "z99"] {
    let bad_struct = @eval.StructValue::normalized(
      [mk_field(bad_name, mk_int(1))],
      [],
      [rule],
      false,
    )
    let res = @eval.check_struct_closedness(bad_struct, fresh_budget())
    assert_true(res.is_bottom())
    assert_eq(res.errors()[0].kind, FieldNotAllowed)
  }
  // Wide AllowedSet in make_disjunction must hit max_eval_steps = 1
  let wide1 : @eval.Value = Struct(
    @eval.StructValue::normalized([], [], [rule], false),
  )
  let wide2 : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [mk_field("f00", mk_int(1))],
      [],
      [rule],
      false,
    ),
  )
  let tight : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 1,
  }
  let res = @eval.make_disjunction(
    [{ value: wide1, is_default: false, }, { value: wide2, is_default: false, }],
    @eval.EvalBudget::new(tight),
  )
  assert_true(res.is_bottom())
  assert_eq(res.errors().length(), 1)
  assert_eq(res.errors()[0].kind, ResourceLimit)
}

///|
test "matchN: lattice associativity, commutativity, idempotence, and Int count narrowing" {
  let b_int = mk_struct([mk_field("b", mk_int_kind())])
  let m = @eval.make_constrained(
    Top,
    [MatchN(mk_int(1), [b_int])],
    fresh_budget(),
  )
  let s_a = mk_struct([mk_field("a", mk_int(1))])
  let s_bx = mk_struct([mk_field("b", String("x"))])
  // Associativity: (matchN(1, [{b: int}]) & {a: 1}) & {b: "x"} == matchN(1, [{b: int}]) & ({a: 1} & {b: "x"})
  let lhs = @eval.unify(
    @eval.unify(m, s_a, fresh_budget()),
    s_bx,
    fresh_budget(),
  )
  let rhs = @eval.unify(
    m,
    @eval.unify(s_a, s_bx, fresh_budget()),
    fresh_budget(),
  )
  assert_eq(lhs, rhs)
  // Constraint stays attached (not stripped early during unify)
  match lhs {
    Constrained(Struct(sv), cs) => {
      assert_eq(sv.fields.length(), 2)
      assert_eq(cs.length(), 1)
    }
    _ => fail("expected Constrained(Struct, [MatchN])")
  }
  // Commutativity and idempotence
  let m2 = @eval.make_constrained(
    Top,
    [MatchN(mk_int(1), [mk_str_kind()])],
    fresh_budget(),
  )
  assert_eq(
    @eval.unify(m, s_a, fresh_budget()),
    @eval.unify(s_a, m, fresh_budget()),
  )
  assert_eq(
    @eval.unify(m, m2, fresh_budget()),
    @eval.unify(m2, m, fresh_budget()),
  )
  assert_eq(@eval.unify(m, m, fresh_budget()), m)
  assert_eq(@eval.unify(Top, m, fresh_budget()), m)
  assert_eq(@eval.unify(m, Top, fresh_budget()), m)
  assert_true(
    @eval.unify(@eval.bottom_err(ValueConflict, "boom"), m, fresh_budget()).is_bottom(),
  )
  // Number bound >=1 is narrowed to Int domain on construction
  let ge1_num : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Ge, @eval.NumValue::int(BigInt::from_int(1))).unwrap(),
  )
  let m_ge1 = @eval.make_constrained(
    Top,
    [MatchN(ge1_num, [mk_int_kind()])],
    fresh_budget(),
  )
  match m_ge1 {
    Constrained(Top, [MatchN(NumKind(nb), _)]) => assert_eq(nb.kind, Int)
    _ => fail("expected Int-narrowed count in Constrained")
  }
}

///|
test "matchN: concrete matching rules (missing, default, optional, required, bounds)" {
  let s_a1 = mk_struct([mk_field("a", mk_int(1))])
  let s_a1_b2 = mk_struct([mk_field("a", mk_int(1)), mk_field("b", mk_int(2))])
  let pat_b_int = mk_struct([mk_field("b", mk_int_kind())])
  let pat_b_def = mk_struct([
    mk_field(
      "b",
      mk_disj([
        { value: mk_int(2), is_default: true, },
        { value: mk_int_kind(), is_default: false, },
      ]),
    ),
  ])
  let pat_b_opt = mk_struct([
    { name: "b", kind: Regular, constraint: Optional, value: mk_int_kind(), },
  ])
  let pat_b_req = mk_struct([
    { name: "b", kind: Regular, constraint: Required, value: mk_int_kind(), },
  ])
  // {a: 1} vs matchN(1, [{b: int}]) -> 0 matches -> FAIL
  match
    @eval.validate_matchn_value(
      s_a1,
      [MatchN(mk_int(1), [pat_b_int])],
      fresh_budget(),
    ) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) => fail("expected missing field {b: int} not to match {a: 1}")
  }
  // {a: 1} vs matchN(1, [{b: *2 | int}]) -> 0 matches -> FAIL
  match
    @eval.validate_matchn_value(
      s_a1,
      [MatchN(mk_int(1), [pat_b_def])],
      fresh_budget(),
    ) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) => fail("expected default field {b: *2 | int} not to materialize")
  }
  // {a: 1} vs matchN(1, [{b!: int}]) -> 0 matches -> FAIL
  match
    @eval.validate_matchn_value(
      s_a1,
      [MatchN(mk_int(1), [pat_b_req])],
      fresh_budget(),
    ) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) => fail("expected required field {b!: int} not to match {a: 1}")
  }
  // {a: 1} vs matchN(1, [{b?: int}]) -> 1 match -> PASS
  assert_eq(
    @eval.validate_matchn_value(
      s_a1,
      [MatchN(mk_int(1), [pat_b_opt])],
      fresh_budget(),
    ),
    Ok(s_a1),
  )
  // {a: 1, b: 2} vs matchN(1, [{b: int}]) -> 1 match -> PASS
  assert_eq(
    @eval.validate_matchn_value(
      s_a1_b2,
      [MatchN(mk_int(1), [pat_b_int])],
      fresh_budget(),
    ),
    Ok(s_a1_b2),
  )
  // 5 vs matchN(1, [>0, <10]) -> 2 matches -> FAIL; vs matchN(>=1, [>0, <10]) -> PASS
  let gt0 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Gt, @eval.NumValue::int(BigInt::from_int(0))).unwrap(),
  )
  let lt10 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Lt, @eval.NumValue::int(BigInt::from_int(10))).unwrap(),
  )
  let ge1 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Ge, @eval.NumValue::int(BigInt::from_int(1))).unwrap(),
  )
  match
    @eval.validate_matchn_value(
      mk_int(5),
      [MatchN(mk_int(1), [gt0, lt10])],
      fresh_budget(),
    ) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) => fail("expected 2 matches to fail count 1")
  }
  assert_eq(
    @eval.validate_matchn_value(
      mk_int(5),
      [MatchN(ge1, [gt0, lt10])],
      fresh_budget(),
    ),
    Ok(mk_int(5)),
  )
  // is_deeply_concrete checks
  assert_eq(@eval.is_deeply_concrete(s_a1_b2, fresh_budget()), Ok(true))
  assert_eq(@eval.is_deeply_concrete(pat_b_opt, fresh_budget()), Ok(true))
  assert_eq(@eval.is_deeply_concrete(pat_b_req, fresh_budget()), Ok(false))
  assert_eq(@eval.is_deeply_concrete(Top, fresh_budget()), Ok(false))
  let c1 = @eval.make_constrained(
    mk_int(5),
    [MatchN(ge1, [gt0, lt10])],
    fresh_budget(),
  )
  assert_eq(@eval.is_deeply_concrete(c1, fresh_budget()), Ok(false))
}

///|
test "matchN: disjunction pruning before default selection and close_value penetration" {
  // *(1 & matchN(1, [string])) | *2 | int -> prunes failing *1 branch, picks 2
  let bad_default = @eval.make_constrained(
    mk_int(1),
    [MatchN(mk_int(1), [mk_str_kind()])],
    fresh_budget(),
  )
  let disj = mk_disj([
    { value: bad_default, is_default: true, },
    { value: mk_int(2), is_default: true, },
    { value: mk_int_kind(), is_default: false, },
  ])
  assert_eq(@eval.resolve_default(disj, fresh_budget()), mk_int(2))
  // make_constrained distributes into Disjunction preserving default_eliminated
  let elim_disj : @eval.Value = Disjunction({
    items: [{ value: mk_int(5), is_default: false, }],
    default_eliminated: true,
  })
  let dist = @eval.make_constrained(
    elim_disj,
    [MatchN(mk_int(1), [mk_int_kind()])],
    fresh_budget(),
  )
  match dist {
    Disjunction(d) => {
      assert_true(d.default_eliminated)
      assert_eq(d.items.length(), 1)
      match d.items[0].value {
        Constrained(Int(_), cs) => assert_eq(cs.length(), 1)
        _ => fail("expected Constrained inside branch")
      }
    }
    _ => fail("expected Disjunction preserving default_eliminated")
  }
  // close_value penetrates Constrained and closes inner struct
  let open_constrained = @eval.make_constrained(
    mk_struct([mk_field("a", mk_int_kind())]),
    [MatchN(mk_int(1), [mk_struct([mk_field("a", mk_int_kind())])])],
    fresh_budget(),
  )
  let closed_c = @eval.close_value(open_constrained, fresh_budget())
  let ok_u = @eval.unify(
    closed_c,
    mk_struct([mk_field("a", mk_int(1))]),
    fresh_budget(),
  )
  assert_false(ok_u.is_bottom())
  let bad_u = @eval.unify(
    closed_c,
    mk_struct([mk_field("a", mk_int(1)), mk_field("extra", mk_int(2))]),
    fresh_budget(),
  )
  assert_true(bad_u.is_bottom())
  assert_eq(bad_u.errors()[0].kind, FieldNotAllowed)
}

///|
test "commit 3 hardening: unsorted AllowedSet, iterative collect_errors, scan_resource_limit" {
  // Unsorted AllowedSet.fields = ["b", "a"] handled safely by check_struct_closedness
  let unsorted_rule : @eval.AllowedSet = {
    fields: ["b", "a"],
    patterns: [],
    allow_all: false,
  }
  let raw_ok : @eval.StructValue = {
    fields: [mk_field("a", mk_int(1)), mk_field("b", mk_int(2))],
    patterns: [],
    closed_rules: [unsorted_rule],
    allow_ellipsis: false,
    deferred_ids: [],
    iteration_order: @eval.StructIteration::from_indices([]),
  }
  assert_false(
    @eval.check_struct_closedness(raw_ok, fresh_budget()).is_bottom(),
  )
  let raw_bad : @eval.StructValue = {
    fields: [mk_field("c", mk_int(3))],
    patterns: [],
    closed_rules: [unsorted_rule],
    allow_ellipsis: false,
    deferred_ids: [],
    iteration_order: @eval.StructIteration::from_indices([]),
  }
  let bad_res = @eval.check_struct_closedness(raw_bad, fresh_budget())
  assert_true(bad_res.is_bottom())
  assert_eq(bad_res.errors()[0].kind, FieldNotAllowed)
  // collect_errors enters single-branch Disjunction and Constrained, preserving dot-paths
  let inner_err = @eval.bottom_err(ValueConflict, "bad leaf")
  let wrapped : @eval.Value = mk_struct([
    mk_field(
      "outer",
      Disjunction({
        items: [
          {
            value: Constrained(
              List({ elems: [mk_int(0), inner_err], tail: None, }),
              [MatchN(mk_int(1), [Top])],
            ),
            is_default: false,
          },
        ],
        default_eliminated: true,
      }),
    ),
  ])
  let collected = @eval.collect_errors(wrapped)
  assert_eq(collected.length(), 1)
  assert_eq(collected[0].path, ["outer", "1"])
  assert_eq(collected[0].message, "bad leaf")
  // scan_resource_limit direct states: Clean, Found, Exhausted
  let rl = @eval.CueError::new(ResourceLimit, "nested limit")
  let nested_rl : @eval.Value = List({
    elems: [mk_struct([mk_field("x", Bottom([rl]))])],
    tail: None,
  })
  assert_eq(@eval.scan_resource_limit(nested_rl, 100, 10), Found(rl))
  assert_eq(@eval.scan_resource_limit(mk_int(1), 10, 10), Clean)
  assert_eq(@eval.scan_resource_limit(nested_rl, 1, 10), Exhausted)
  assert_eq(@eval.scan_resource_limit(nested_rl, 100, 1), Exhausted)
  // Nested ResourceLimit inside a discarded non-default disjunction branch propagates!
  let disj_nested_rl : @eval.Value = Disjunction({
    items: [
      { value: mk_int(1), is_default: true, },
      { value: nested_rl, is_default: false, },
    ],
    default_eliminated: false,
  })
  let resolved_rl = @eval.resolve_default(disj_nested_rl, fresh_budget())
  assert_true(resolved_rl.is_bottom())
  assert_eq(resolved_rl.errors()[0].kind, ResourceLimit)
  // Excessively deep (>128) discarded branch hits Exhausted -> ResourceLimit
  let mut deep : @eval.Value = mk_int(1)
  for _ in 0..<140 {
    deep = List({ elems: [deep], tail: None, })
  }
  let disj_deep : @eval.Value = Disjunction({
    items: [
      { value: mk_int(1), is_default: true, },
      { value: deep, is_default: false, },
    ],
    default_eliminated: false,
  })
  let resolved_deep = @eval.resolve_default(disj_deep, fresh_budget())
  assert_true(resolved_deep.is_bottom())
  assert_eq(resolved_deep.errors()[0].kind, ResourceLimit)
}

///|
test "matchN review fixes: nested struct/list branch pruning, nested Constrained outer validation, Constrained count, shared scan budget" {
  // #1a: *({ a: 1 & matchN(1, [string]) }) | *({ a: 2 }) | { a: int } -> { a: 2 }
  let bad_field_struct = mk_struct([
    mk_field(
      "a",
      @eval.make_constrained(
        mk_int(1),
        [MatchN(mk_int(1), [mk_str_kind()])],
        fresh_budget(),
      ),
    ),
  ])
  let good_struct = mk_struct([mk_field("a", mk_int(2))])
  let open_struct = mk_struct([mk_field("a", mk_int_kind())])
  let disj_struct = mk_disj([
    { value: bad_field_struct, is_default: true, },
    { value: good_struct, is_default: true, },
    { value: open_struct, is_default: false, },
  ])
  assert_eq(@eval.resolve_default(disj_struct, fresh_budget()), good_struct)
  // #1b: *([1 & matchN(1, [string])]) | *([2]) -> [2]
  let bad_elem_list : @eval.Value = List({
    elems: [
      @eval.make_constrained(
        mk_int(1),
        [MatchN(mk_int(1), [mk_str_kind()])],
        fresh_budget(),
      ),
    ],
    tail: None,
  })
  let good_list : @eval.Value = List({ elems: [mk_int(2)], tail: None, })
  let disj_list = mk_disj([
    { value: bad_elem_list, is_default: true, },
    { value: good_list, is_default: true, },
  ])
  assert_eq(@eval.resolve_default(disj_list, fresh_budget()), good_list)
  // #1c: non-default struct branch with nested failing matchN is pruned
  let non_def_disj = mk_disj([
    { value: bad_field_struct, is_default: false, },
    { value: good_struct, is_default: false, },
  ])
  assert_eq(@eval.resolve_default(non_def_disj, fresh_budget()), good_struct)
  // #2: *({ a: 5 & matchN(1, [int]) } & matchN(1, [{ a: string }])) | *({ a: 2 }) | { a: int } -> { a: 2 }
  let inner_constrained_struct = mk_struct([
    mk_field(
      "a",
      @eval.make_constrained(
        mk_int(5),
        [MatchN(mk_int(1), [mk_int_kind()])],
        fresh_budget(),
      ),
    ),
  ])
  let outer_failing = @eval.make_constrained(
    inner_constrained_struct,
    [MatchN(mk_int(1), [mk_struct([mk_field("a", mk_str_kind())])])],
    fresh_budget(),
  )
  let disj_nested = mk_disj([
    { value: outer_failing, is_default: true, },
    { value: good_struct, is_default: true, },
    { value: open_struct, is_default: false, },
  ])
  assert_eq(@eval.resolve_default(disj_nested, fresh_budget()), good_struct)
  // #3: Constrained count constraint in matchN: matchN(matchN(1, [>0]), [int])
  let gt0 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Gt, @eval.NumValue::int(BigInt::from_int(0))).unwrap(),
  )
  let constrained_count = @eval.make_constrained(
    Top,
    [MatchN(mk_int(1), [gt0])],
    fresh_budget(),
  )
  // Candidate "abc" matches 0 of [int], count 0 fails matchN(1, [>0]) -> FAIL
  match
    @eval.validate_matchn_value(
      String("abc"),
      [MatchN(constrained_count, [mk_int_kind()])],
      fresh_budget(),
    ) {
    Err(errs) => assert_eq(errs[0].kind, ValueConflict)
    Ok(_) =>
      fail("expected constrained count matchN(1, [>0]) to reject matched=0")
  }
  // Candidate 42 matches 1 of [int], count 1 passes matchN(1, [>0]) -> PASS
  assert_eq(
    @eval.validate_matchn_value(
      mk_int(42),
      [MatchN(constrained_count, [mk_int_kind()])],
      fresh_budget(),
    ),
    Ok(mk_int(42)),
  )
  // #4: scan_constraints_resource_limit shares max_visits across all patterns
  let many_pats : Array[@eval.Value] = [
    mk_int(1),
    mk_int(2),
    mk_int(3),
    mk_int(4),
  ]
  assert_eq(
    @eval.scan_constraints_resource_limit([MatchN(mk_int(1), many_pats)], 3, 10),
    Exhausted,
  )
  assert_eq(
    @eval.scan_constraints_resource_limit(
      [MatchN(mk_int(1), many_pats)],
      10,
      10,
    ),
    Clean,
  )
}

///|
test "check_struct_closedness handles unsorted AllowedSet.fields at first, middle, and last rule positions" {
  let sorted_ab : @eval.AllowedSet = {
    fields: ["a", "b"],
    patterns: [],
    allow_all: false,
  }
  let sorted_bc : @eval.AllowedSet = {
    fields: ["b", "c"],
    patterns: [],
    allow_all: false,
  }
  let unsorted_ba : @eval.AllowedSet = {
    fields: ["b", "a"],
    patterns: [],
    allow_all: false,
  }
  let unsorted_cb : @eval.AllowedSet = {
    fields: ["c", "b"],
    patterns: [],
    allow_all: false,
  }
  let allow_all_rule : @eval.AllowedSet = {
    fields: ["z", "a"],
    patterns: [],
    allow_all: true,
  }
  let cases : Array[Array[@eval.AllowedSet]] = [
    // Unsorted at first position
    [unsorted_ba, sorted_bc, allow_all_rule],
    // Unsorted at middle position
    [sorted_ab, unsorted_cb, allow_all_rule],
    // Unsorted at last position
    [allow_all_rule, sorted_ab, unsorted_cb],
    // Multiple unsorted rules (first + last)
    [unsorted_ba, allow_all_rule, unsorted_cb],
  ]
  for rules in cases {
    let ok_s : @eval.StructValue = {
      fields: [mk_field("b", mk_int(1))],
      patterns: [],
      closed_rules: rules,
      allow_ellipsis: false,
      deferred_ids: [],
      iteration_order: @eval.StructIteration::from_indices([]),
    }
    assert_false(
      @eval.check_struct_closedness(ok_s, fresh_budget()).is_bottom(),
    )
    for disallowed in ["a", "c", "d"] {
      let bad_s : @eval.StructValue = {
        fields: [mk_field(disallowed, mk_int(1))],
        patterns: [],
        closed_rules: rules,
        allow_ellipsis: false,
        deferred_ids: [],
        iteration_order: @eval.StructIteration::from_indices([]),
      }
      let res = @eval.check_struct_closedness(bad_s, fresh_budget())
      assert_true(res.is_bottom())
      assert_eq(res.errors()[0].kind, FieldNotAllowed)
    }
  }
}
