///|
fn sub_budget(
  max_eval_steps~ : Int32 = 200_000,
  max_depth~ : Int32 = 128,
) -> @eval.EvalBudget {
  let base = @eval.EvalLimits::default()
  @eval.EvalBudget::new({ ..base, max_eval_steps, max_depth, })
}

///|
fn assert_subsumes(
  a : @eval.Value,
  b : @eval.Value,
  expected : Bool,
) -> Unit raise {
  let got = @eval.subsumes(a, b, sub_budget())
  assert_eq(got, Ok(expected))
}

///|
fn assert_subsumes_opts(
  a : @eval.Value,
  b : @eval.Value,
  options : @eval.SubsumesOptions,
  expected : Bool,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Unit raise {
  let got = @eval.subsumes_with_options(
    a,
    b,
    sub_budget(),
    options~,
    validator?,
  )
  assert_eq(got, Ok(expected))
}

///|
fn sub_int(n : Int32) -> @eval.Value {
  @eval.Value::Int(BigInt::from_int(n))
}

///|
fn sub_num_kind(kind : @eval.NumKind) -> @eval.Value {
  @eval.Value::NumKind(@eval.NumBounds::of_kind(kind))
}

///|
fn sub_num_bound(
  kind : @eval.NumKind,
  op : @eval.BoundOp,
  nv : @eval.NumValue,
) -> @eval.Value {
  let b = @eval.NumBounds::from_bound(op, nv).unwrap()
  let k : @eval.Value = @eval.Value::NumKind(@eval.NumBounds::of_kind(kind))
  @eval.unify(k, @eval.Value::NumKind(b), sub_budget())
}

///|
fn sub_str_kind() -> @eval.Value {
  @eval.Value::StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::empty(),
  )
}

///|
fn sub_str_bound(op : @eval.BoundOp, val : String) -> @eval.Value {
  @eval.Value::StringKind(
    @eval.StringBounds::from_bound(op, val),
    @eval.RegexConstraints::empty(),
  )
}

///|
fn sub_bytes_kind() -> @eval.Value {
  @eval.Value::BytesKind(@eval.BytesBounds::any())
}

///|
fn sub_field(
  name : String,
  value : @eval.Value,
  constraint~ : @syntax.FieldConstraint = Normal,
  kind~ : @syntax.IdentKind = Regular,
) -> @eval.StructField {
  { name, kind, constraint, value, }
}

///|
fn sub_struct(
  fields : Array[@eval.StructField],
  patterns~ : Array[@eval.PatternConstraint] = [],
  allow_ellipsis~ : Bool = false,
) -> @eval.Value {
  @eval.Value::Struct(
    @eval.StructValue::normalized(fields, patterns, [], allow_ellipsis),
  )
}

///|
fn sub_closed_struct(
  fields : Array[@eval.StructField],
  patterns~ : Array[@eval.PatternConstraint] = [],
  allow_ellipsis~ : Bool = false,
) -> @eval.Value {
  @eval.close_value(
    sub_struct(fields, patterns~, allow_ellipsis~),
    sub_budget(),
  )
}

///|
fn sub_disj(items : Array[@eval.Disjunct]) -> @eval.Value {
  @eval.make_disjunction(items, sub_budget())
}

///|
fn sub_eval(src : String) -> @eval.Value {
  @eval.eval_source(src)
}

///|
fn sub_validator(
  pkg : String,
  name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  let _ = budget
  if pkg == "test" && name == "MinLen" {
    if args.length() != 1 {
      return Fail([@eval.CueError::new(InvalidArg, "MinLen expects 1 arg")])
    }
    match (args[0], candidate) {
      (Int(min_len), String(s)) =>
        if BigInt::from_int(s.length()) >= min_len {
          Pass
        } else {
          Fail([@eval.CueError::new(ValueConflict, "string too short")])
        }
      _ => Pending
    }
  } else if pkg == "test" && name == "LimitHit" {
    Fail([@eval.CueError::new(ResourceLimit, "validator limit exceeded")])
  } else {
    Unknown
  }
}

///|
test "subsumes: lattice extremes and primitive scalars" {
  let bot = @eval.bottom_err(ValueConflict, "conflict")
  let int_k = sub_num_kind(Int)
  let str_k = sub_str_kind()
  let vals : Array[@eval.Value] = [
    Top,
    bot,
    Null,
    BoolKind,
    Bool(true),
    Bool(false),
    int_k,
    sub_int(7),
    str_k,
    String("hi"),
  ]
  for v in vals {
    assert_subsumes(Top, v, true)
    assert_subsumes(v, bot, true)
    if v != bot {
      assert_subsumes(bot, v, false)
    }
    if v != Top {
      assert_subsumes(v, Top, false)
    }
  }
  // Empty disjunction is Bottom
  let empty_disj : @eval.Value = Disjunction(@eval.DisjunctionValue::new([]))
  assert_subsumes(sub_int(1), empty_disj, true)
  assert_subsumes(empty_disj, sub_int(1), false)
  // Null & Bool
  assert_subsumes(Null, Null, true)
  assert_subsumes(Null, Bool(false), false)
  assert_subsumes(BoolKind, BoolKind, true)
  assert_subsumes(BoolKind, Bool(true), true)
  assert_subsumes(BoolKind, Bool(false), true)
  assert_subsumes(Bool(true), Bool(true), true)
  assert_subsumes(Bool(true), Bool(false), false)
  assert_subsumes(Bool(true), BoolKind, false)
  // Top inside Disjunction subsumes Top
  let top_or_int = sub_disj([
    { value: Top, is_default: false, },
    { value: int_k, is_default: false, },
  ])
  assert_subsumes(top_or_int, Top, true)
  let non_top_disj = sub_disj([
    { value: int_k, is_default: false, },
    { value: str_k, is_default: false, },
  ])
  assert_subsumes(non_top_disj, Top, false)
}

///|
test "subsumes: numeric kinds, exact integer bounds, float normalization, and exclusions" {
  let num_k = sub_num_kind(Number)
  let int_k = sub_num_kind(Int)
  let float_k = sub_num_kind(Float)
  assert_subsumes(num_k, int_k, true)
  assert_subsumes(num_k, float_k, true)
  assert_subsumes(int_k, float_k, false)
  assert_subsumes(float_k, int_k, false)
  assert_subsumes(int_k, sub_int(42), true)
  assert_subsumes(float_k, @eval.Value::float(3.5), true)
  assert_subsumes(int_k, @eval.Value::float(3.0), false)
  assert_subsumes(float_k, sub_int(3), false)
  assert_subsumes(sub_int(3), @eval.Value::float(3.0), false)
  assert_subsumes(@eval.Value::float(-0.0), @eval.Value::float(0.0), true)

  // int & >0 <=> int & >=1 (mutual subsumption via discrete BigInt projection)
  let int_gt0 = sub_num_bound(Int, Gt, @eval.NumValue::int(BigInt::from_int(0)))
  let int_ge1 = sub_num_bound(Int, Ge, @eval.NumValue::int(BigInt::from_int(1)))
  assert_subsumes(int_gt0, int_ge1, true)
  assert_subsumes(int_ge1, int_gt0, true)

  // Float bounds projected onto Int: > 0.5 => >= 1, >= 1.5 => >= 2, < 9.5 => <= 9
  let num_gt_half = sub_num_bound(
    Number,
    Gt,
    @eval.NumValue::float(0.5).unwrap(),
  )
  let num_ge_one_half = sub_num_bound(
    Number,
    Ge,
    @eval.NumValue::float(1.5).unwrap(),
  )
  let int_ge2 = sub_num_bound(Int, Ge, @eval.NumValue::int(BigInt::from_int(2)))
  let num_lt_9_5 = sub_num_bound(
    Number,
    Lt,
    @eval.NumValue::float(9.5).unwrap(),
  )
  let int_le9 = sub_num_bound(Int, Le, @eval.NumValue::int(BigInt::from_int(9)))
  assert_subsumes(num_gt_half, int_ge1, true)
  assert_subsumes(num_ge_one_half, int_ge2, true)
  assert_subsumes(num_lt_9_5, int_le9, true)
  assert_subsumes(num_ge_one_half, int_ge1, false)

  // Singleton bounds <=> concrete Int and Float
  let int_eq5 = @eval.unify(
    sub_num_bound(Int, Ge, @eval.NumValue::int(BigInt::from_int(5))),
    sub_num_bound(Int, Le, @eval.NumValue::int(BigInt::from_int(5))),
    sub_budget(),
  )
  let int_gt4_lt6 = @eval.unify(
    sub_num_bound(Int, Gt, @eval.NumValue::int(BigInt::from_int(4))),
    sub_num_bound(Int, Lt, @eval.NumValue::int(BigInt::from_int(6))),
    sub_budget(),
  )
  let int_4_to_6_excl = @eval.unify(
    @eval.unify(
      sub_num_bound(Int, Ge, @eval.NumValue::int(BigInt::from_int(4))),
      sub_num_bound(Int, Le, @eval.NumValue::int(BigInt::from_int(6))),
      sub_budget(),
    ),
    @eval.unify(
      sub_num_bound(Int, Neq, @eval.NumValue::int(BigInt::from_int(4))),
      sub_num_bound(Int, Neq, @eval.NumValue::int(BigInt::from_int(6))),
      sub_budget(),
    ),
    sub_budget(),
  )
  assert_subsumes(sub_int(5), int_eq5, true)
  assert_subsumes(int_eq5, sub_int(5), true)
  assert_subsumes(sub_int(5), int_gt4_lt6, true)
  assert_subsumes(int_gt4_lt6, sub_int(5), true)
  assert_subsumes(sub_int(5), int_4_to_6_excl, true)

  // number & >=5 & <=5 allows 5.0, so Int(5) does NOT subsume it
  let num_eq5 = @eval.unify(
    sub_num_bound(Number, Ge, @eval.NumValue::int(BigInt::from_int(5))),
    sub_num_bound(Number, Le, @eval.NumValue::int(BigInt::from_int(5))),
    sub_budget(),
  )
  assert_subsumes(num_eq5, sub_int(5), true)
  assert_subsumes(sub_int(5), num_eq5, false)

  // Float singleton
  let float_eq25 = @eval.unify(
    sub_num_bound(Float, Ge, @eval.NumValue::float(2.5).unwrap()),
    sub_num_bound(Float, Le, @eval.NumValue::float(2.5).unwrap()),
    sub_budget(),
  )
  assert_subsumes(@eval.Value::float(2.5), float_eq25, true)
  assert_subsumes(float_eq25, @eval.Value::float(2.5), true)
  assert_subsumes(@eval.Value::float(2.6), float_eq25, false)

  // >= vs > on continuous Number
  let num_ge0 = sub_num_bound(
    Number,
    Ge,
    @eval.NumValue::int(BigInt::from_int(0)),
  )
  let num_gt0 = sub_num_bound(
    Number,
    Gt,
    @eval.NumValue::int(BigInt::from_int(0)),
  )
  assert_subsumes(num_ge0, num_gt0, true)
  assert_subsumes(num_gt0, num_ge0, false)

  // Exclusions across Number / Float / Int
  let num_neq1 = sub_num_bound(
    Number,
    Neq,
    @eval.NumValue::int(BigInt::from_int(1)),
  )
  let num_neq1_5 = sub_num_bound(
    Number,
    Neq,
    @eval.NumValue::float(1.5).unwrap(),
  )
  let float_neq1 = sub_num_bound(
    Float,
    Neq,
    @eval.NumValue::float(1.0).unwrap(),
  )
  assert_subsumes(num_neq1_5, int_k, true)
  assert_subsumes(num_neq1, float_k, false)
  assert_subsumes(num_neq1, float_neq1, true)

  // Exact BigInt beyond 2^53 DOES have an exact Decimal Float representation in CUE
  let big_non_double = (BigInt::from_int(1) << 53) + BigInt::from_int(1)
  let num_neq_big = sub_num_bound(
    Number,
    Neq,
    @eval.NumValue::int(big_non_double),
  )
  assert_subsumes(num_neq_big, float_k, false)
  let float_neq_big = sub_num_bound(
    Float,
    Neq,
    @eval.NumValue::decimal(@eval.Decimal::from_bigint(big_non_double).unwrap()),
  )
  assert_subsumes(num_neq_big, float_neq_big, true)
}

///|
test "subsumes: strings, regex constraints, and bytes" {
  let str_any = sub_str_kind()
  let s_ge_a = sub_str_bound(Ge, "a")
  let s_gt_a = sub_str_bound(Gt, "a")
  let s_eq_abc : @eval.Value = StringKind(
    @eval.StringBounds::from_bound(Ge, "abc")
    .unify(@eval.StringBounds::from_bound(Le, "abc"))
    .unwrap(),
    @eval.RegexConstraints::empty(),
  )
  assert_subsumes(str_any, String("hello"), true)
  assert_subsumes(String("abc"), String("abc"), true)
  assert_subsumes(String("abc"), String("abd"), false)
  assert_subsumes(String("abc"), s_eq_abc, true)
  assert_subsumes(s_eq_abc, String("abc"), true)
  assert_subsumes(s_ge_a, s_gt_a, true)
  assert_subsumes(s_gt_a, s_ge_a, false)

  // Regex constraints
  let re_app : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_match("^app-").unwrap(),
  )
  let re_not_bad : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_not_match("^app-bad$").unwrap(),
  )
  let re_both = @eval.unify(re_app, re_not_bad, sub_budget())
  assert_subsumes(re_app, String("app-web"), true)
  assert_subsumes(re_app, String("db-web"), false)
  assert_subsumes(re_both, String("app-web"), true)
  assert_subsumes(re_both, String("app-bad"), false)
  assert_subsumes(re_app, re_both, true)
  assert_subsumes(re_not_bad, re_both, true)
  assert_subsumes(re_both, re_app, false)
  // Singleton String cannot subsume StringKind with regex unless regex is empty
  let s_eq_abc_re : @eval.Value = StringKind(
    @eval.StringBounds::from_bound(Ge, "abc")
    .unify(@eval.StringBounds::from_bound(Le, "abc"))
    .unwrap(),
    @eval.RegexConstraints::from_match("^a").unwrap(),
  )
  assert_subsumes(String("abc"), s_eq_abc_re, false)

  // Excluded string covered by regex
  let s_neq_bad = sub_str_bound(Neq, "bad")
  assert_subsumes(s_neq_bad, re_app, true)
  assert_subsumes(s_neq_bad, str_any, false)

  // Bytes
  let b_any = sub_bytes_kind()
  let b_ge_aa : @eval.Value = BytesKind(
    @eval.BytesBounds::from_bound(Ge, b"aa"),
  )
  let b_gt_aa : @eval.Value = BytesKind(
    @eval.BytesBounds::from_bound(Gt, b"aa"),
  )
  let b_eq_abc : @eval.Value = BytesKind(
    @eval.BytesBounds::from_bound(Ge, b"abc")
    .unify(@eval.BytesBounds::from_bound(Le, b"abc"))
    .unwrap(),
  )
  assert_subsumes(b_any, Bytes(b"abc"), true)
  assert_subsumes(Bytes(b"abc"), b_eq_abc, true)
  assert_subsumes(b_eq_abc, Bytes(b"abc"), true)
  assert_subsumes(b_ge_aa, b_gt_aa, true)
  assert_subsumes(b_gt_aa, b_ge_aa, false)
  assert_subsumes(b_ge_aa, Bytes(b"ab"), true)
  assert_subsumes(b_ge_aa, Bytes(b"a0"), false)
}

///|
test "subsumes: lists open and closed" {
  let int_k = sub_num_kind(Int)
  let closed_12 : @eval.Value = List({
    elems: [sub_int(1), sub_int(2)],
    tail: None,
  })
  let closed_i2 : @eval.Value = List({ elems: [int_k, sub_int(2)], tail: None, })
  let open_1_ints : @eval.Value = List({
    elems: [sub_int(1)],
    tail: Some(int_k),
  })
  let open_all_ints : @eval.Value = List({ elems: [], tail: Some(int_k), })
  let open_1_tops : @eval.Value = List({ elems: [sub_int(1)], tail: Some(Top), })

  assert_subsumes(closed_i2, closed_12, true)
  assert_subsumes(closed_12, closed_i2, false)
  assert_subsumes(open_1_ints, closed_12, true)
  assert_subsumes(open_all_ints, closed_12, true)
  assert_subsumes(open_all_ints, open_1_ints, true)
  assert_subsumes(open_1_ints, open_all_ints, false)
  assert_subsumes(open_1_tops, open_1_ints, true)
  assert_subsumes(open_1_ints, open_1_tops, false)
  // Closed list cannot subsume open list
  assert_subsumes(closed_i2, open_1_ints, false)
  // Shorter prefix on open list cannot be subsumed by longer open prefix
  assert_subsumes(
    open_1_ints,
    List({ elems: [], tail: Some(sub_int(1)), }),
    false,
  )
}

///|
test "subsumes: disjunctions, BoolKind covering, discrete Int partitioning, and final_mode" {
  let int_k = sub_num_kind(Int)
  let d12 = sub_disj([
    { value: sub_int(1), is_default: true, },
    { value: sub_int(2), is_default: false, },
  ])
  let d123 = sub_disj([
    { value: sub_int(1), is_default: false, },
    { value: sub_int(2), is_default: false, },
    { value: sub_int(3), is_default: false, },
  ])
  assert_subsumes(d12, sub_int(1), true)
  assert_subsumes(d12, sub_int(2), true)
  assert_subsumes(d12, sub_int(3), false)
  assert_subsumes(d123, d12, true)
  assert_subsumes(d12, d123, false)
  assert_subsumes(int_k, d123, true)

  // BoolKind covered by true | false
  let tf = sub_disj([
    { value: Bool(true), is_default: false, },
    { value: Bool(false), is_default: false, },
  ])
  assert_subsumes(tf, BoolKind, true)
  assert_subsumes(BoolKind, tf, true)
  let only_t = sub_disj([
    { value: Bool(true), is_default: false, },
    { value: sub_int(1), is_default: false, },
  ])
  assert_subsumes(only_t, BoolKind, false)

  // Discrete Int partitioning
  let lt0 = sub_num_bound(Number, Lt, @eval.NumValue::int(BigInt::from_int(0)))
  let gt0 = sub_num_bound(Number, Gt, @eval.NumValue::int(BigInt::from_int(0)))
  let ge0 = sub_num_bound(Number, Ge, @eval.NumValue::int(BigInt::from_int(0)))
  let neq0 = sub_num_bound(Int, Neq, @eval.NumValue::int(BigInt::from_int(0)))
  let lt0_or_ge0 = sub_disj([
    { value: lt0, is_default: false, },
    { value: ge0, is_default: false, },
  ])
  let lt0_or_gt0 = sub_disj([
    { value: lt0, is_default: false, },
    { value: gt0, is_default: false, },
  ])
  assert_subsumes(lt0_or_ge0, int_k, true)
  assert_subsumes(lt0_or_gt0, int_k, false)
  assert_subsumes(lt0_or_gt0, neq0, true)

  let ge1_le3 = @eval.unify(
    sub_num_bound(Int, Ge, @eval.NumValue::int(BigInt::from_int(1))),
    sub_num_bound(Int, Le, @eval.NumValue::int(BigInt::from_int(3))),
    sub_budget(),
  )
  assert_subsumes(d123, ge1_le3, true)
  assert_subsumes(d12, ge1_le3, false)

  // final_mode resolves defaults before subsumption
  let def_struct = sub_struct([sub_field("x", d12)])
  let x1 = sub_struct([sub_field("x", sub_int(1))])
  let x2 = sub_struct([sub_field("x", sub_int(2))])
  let final_opts : @eval.SubsumesOptions = {
    final_mode: true,
    ignore_closed: false,
  }
  assert_subsumes(def_struct, x2, true)
  assert_subsumes_opts(def_struct, x1, final_opts, true)
  assert_subsumes_opts(def_struct, x2, final_opts, false)

  // Ambiguous default becomes Bottom in final_mode
  let ambig_struct = sub_struct([
    sub_field(
      "x",
      sub_disj([
        { value: sub_int(1), is_default: true, },
        { value: sub_int(2), is_default: true, },
      ]),
    ),
  ])
  assert_subsumes_opts(x1, ambig_struct, final_opts, true)
  assert_subsumes_opts(ambig_struct, x1, final_opts, false)
}

///|
test "subsumes: Constrained validators (matchN and builtin)" {
  let int_k = sub_num_kind(Int)
  let str_k = sub_str_kind()
  let pos_bound = sub_num_bound(
    Int,
    Gt,
    @eval.NumValue::int(BigInt::from_int(0)),
  )
  let match1_pos : @eval.Value = @eval.make_constrained(
    int_k,
    [MatchN(sub_int(1), [pos_bound])],
    sub_budget(),
  )
  assert_subsumes(match1_pos, sub_int(5), true)
  assert_subsumes(match1_pos, sub_int(-1), false)
  // Non-concrete IntKind fails validator check
  assert_subsumes(match1_pos, int_k, false)
  // Constrained on Top does not subsume Top
  let match_on_top : @eval.Value = @eval.make_constrained(
    Top,
    [MatchN(sub_int(1), [int_k])],
    sub_budget(),
  )
  assert_subsumes(match_on_top, Top, false)
  // Constrained on Disjunction of valid concretes
  let d_pos = sub_disj([
    { value: sub_int(2), is_default: false, },
    { value: sub_int(4), is_default: false, },
  ])
  assert_subsumes(match1_pos, d_pos, true)

  // Constrained vs Constrained with matching/extra constraints
  let builtin_min3 : @eval.Value = @eval.make_constrained(
    str_k,
    [Builtin("test", "MinLen", [sub_int(3)])],
    sub_budget(),
  )
  let concrete_ok_constrained : @eval.Value = @eval.make_constrained(
    String("hello"),
    [MatchN(sub_int(1), [str_k])],
    sub_budget(),
  )
  let concrete_short_constrained : @eval.Value = @eval.make_constrained(
    String("hi"),
    [MatchN(sub_int(1), [str_k])],
    sub_budget(),
  )
  let opts = @eval.SubsumesOptions::default()
  assert_subsumes_opts(
    builtin_min3,
    concrete_ok_constrained,
    opts,
    true,
    validator=sub_validator,
  )
  assert_subsumes_opts(
    builtin_min3,
    concrete_short_constrained,
    opts,
    false,
    validator=sub_validator,
  )
  // Without validator, Builtin fails cleanly with Ok(false)
  assert_subsumes(builtin_min3, String("hello"), false)

  // ResourceLimit inside validator propagates as Err
  let limit_constrained : @eval.Value = @eval.make_constrained(
    String("hello"),
    [Builtin("test", "LimitHit", [])],
    sub_budget(),
  )
  let res = @eval.subsumes_with_options(
    limit_constrained,
    String("hello"),
    sub_budget(),
    validator=sub_validator,
  )
  match res {
    Err(e) => assert_eq(e.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit error from validator")
  }
}

///|
test "subsumes: structs optional fields, required fields, patterns, and closedness" {
  let int_k = sub_num_kind(Int)
  let str_k = sub_str_kind()

  // { x?: int } vs {}, close({}), { [string]: int }, { [string]: 1 }
  let opt_x_int = sub_struct([sub_field("x", int_k, constraint=Optional)])
  let opt_x_top = sub_struct([sub_field("x", Top, constraint=Optional)])
  let opt_x_1 = sub_struct([sub_field("x", sub_int(1), constraint=Optional)])
  let open_empty = sub_struct([])
  let closed_empty = sub_closed_struct([])
  let pat_str_int = sub_struct([], patterns=[
    { key_constraint: str_k, value_constraint: int_k, alias_name: None, },
  ])
  let pat_str_1 = sub_struct([], patterns=[
    { key_constraint: str_k, value_constraint: sub_int(1), alias_name: None, },
  ])

  assert_subsumes(opt_x_int, open_empty, false)
  assert_subsumes(opt_x_top, open_empty, true)
  assert_subsumes(opt_x_int, closed_empty, true)
  assert_subsumes(opt_x_int, pat_str_int, true)
  assert_subsumes(opt_x_int, pat_str_1, true)
  assert_subsumes(opt_x_1, pat_str_int, false)

  // Normal vs Required vs Optional
  let req_x_int = sub_struct([sub_field("x", int_k, constraint=Required)])
  let norm_x_1 = sub_struct([sub_field("x", sub_int(1), constraint=Normal)])
  let norm_x_int = sub_struct([sub_field("x", int_k, constraint=Normal)])
  assert_subsumes(req_x_int, norm_x_1, true)
  assert_subsumes(req_x_int, opt_x_1, false)
  assert_subsumes(norm_x_int, opt_x_1, false)

  // Patterns on open vs closed structs
  let open_a1 = sub_struct([sub_field("a", sub_int(1))])
  let closed_a1 = sub_closed_struct([sub_field("a", sub_int(1))])
  assert_subsumes(pat_str_int, open_a1, false)
  assert_subsumes(pat_str_int, closed_a1, true)

  // Finite key pattern ["a" | "b"]: int vs open { a: 1, b: 2 }
  let pat_ab_int = sub_struct([], patterns=[
    {
      key_constraint: sub_disj([
        { value: String("a"), is_default: false, },
        { value: String("b"), is_default: false, },
      ]),
      value_constraint: int_k,
      alias_name: None,
    },
  ])
  let open_a1_b2 = sub_struct([
    sub_field("a", sub_int(1)),
    sub_field("b", sub_int(2)),
  ])
  assert_subsumes(pat_ab_int, open_a1_b2, true)
  assert_subsumes(pat_ab_int, open_a1, false)

  // Closed struct partitioned by patterns [=~"^a"]: 1, [=~"^b"]: 2 covered by [string]: int
  let re_a : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_match("^a").unwrap(),
  )
  let re_b : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_match("^b").unwrap(),
  )
  let closed_part = sub_closed_struct([], patterns=[
    { key_constraint: re_a, value_constraint: sub_int(1), alias_name: None, },
    { key_constraint: re_b, value_constraint: sub_int(2), alias_name: None, },
  ])
  assert_subsumes(pat_str_int, closed_part, true)

  // ignore_closed behavior
  let ignore_opts : @eval.SubsumesOptions = {
    final_mode: false,
    ignore_closed: true,
  }
  let open_a1_b2_x = sub_struct([
    sub_field("a", sub_int(1)),
    sub_field("b", sub_int(2)),
  ])
  assert_subsumes(closed_a1, open_a1, false)
  assert_subsumes_opts(closed_a1, open_a1, ignore_opts, true)
  // Extra disallowed field still fails even when ignore_closed = true
  assert_subsumes_opts(closed_a1, open_a1_b2_x, ignore_opts, false)

  // Closed struct does not allow extra optional field in closed b
  let closed_a1_opt_b = sub_closed_struct([
    sub_field("a", sub_int(1)),
    sub_field("b", sub_int(2), constraint=Optional),
  ])
  assert_subsumes(closed_a1, closed_a1_opt_b, false)

  // Ellipsis opens closed struct
  let closed_ellipsis = sub_closed_struct(
    [sub_field("a", sub_int(1))],
    allow_ellipsis=true,
  )
  assert_subsumes(closed_ellipsis, open_a1, true)
  assert_subsumes(closed_a1, closed_ellipsis, false)

  // Multi-clause AND-of-ORs closedness
  let s_ab = sub_closed_struct([
    sub_field("a", int_k, constraint=Optional),
    sub_field("b", int_k, constraint=Optional),
  ])
  let s_bc = sub_closed_struct([
    sub_field("b", int_k, constraint=Optional),
    sub_field("c", int_k, constraint=Optional),
  ])
  let s_inter = @eval.unify(s_ab, s_bc, sub_budget())
  assert_subsumes(s_ab, s_inter, true)
  assert_subsumes(s_bc, s_inter, true)
  assert_subsumes(s_inter, s_inter, true)
  assert_subsumes(s_inter, s_ab, false)

  // Hidden & Def fields are ignored in subsumption
  let with_hidden = sub_struct([
    sub_field("a", sub_int(1)),
    sub_field("_h", str_k, kind=Hidden),
    sub_field("#D", str_k, kind=Def),
  ])
  assert_subsumes(open_a1, with_hidden, true)
  assert_subsumes(with_hidden, open_a1, true)

  // Evaluated CUE source struct closedness and definitions
  let def_schema = sub_eval("#User: { name: string, age?: int }\nu: #User")
  let name_only_schema = sub_eval("#NameOnly: { name: string }\nu: #NameOnly")
  let ok_closed_user = sub_eval("#Ok: { name: \"alice\" }\nu: #Ok")
  let ok_open_user = sub_eval("u: { name: \"alice\" }")
  let ok_open_with_age = sub_eval("u: { name: \"alice\", age: 30 }")
  let bad_user = sub_eval("u: { name: \"alice\", role: \"admin\" }")
  assert_subsumes(def_schema, ok_closed_user, true)
  assert_subsumes(def_schema, ok_open_user, false)
  // Open { name: "alice" } leaves optional `age` unconstrained (Top), so age?: int fails even with ignore_closed
  assert_subsumes_opts(def_schema, ok_open_user, ignore_opts, false)
  assert_subsumes_opts(def_schema, ok_open_with_age, ignore_opts, true)
  assert_subsumes(name_only_schema, ok_open_user, false)
  assert_subsumes_opts(name_only_schema, ok_open_user, ignore_opts, true)
  assert_subsumes_opts(def_schema, bad_user, ignore_opts, false)
}

///|
test "subsumes: algebraic lattice laws across 30 diverse values" {
  let int_k = sub_num_kind(Int)
  let float_k = sub_num_kind(Float)
  let num_k = sub_num_kind(Number)
  let str_k = sub_str_kind()
  let bytes_k = sub_bytes_kind()
  let num_gt0 = sub_num_bound(
    Number,
    Gt,
    @eval.NumValue::int(BigInt::from_int(0)),
  )
  let int_ge1 = sub_num_bound(Int, Ge, @eval.NumValue::int(BigInt::from_int(1)))
  let int_lt10 = sub_num_bound(
    Int,
    Lt,
    @eval.NumValue::int(BigInt::from_int(10)),
  )
  let re_app : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_match("^app-").unwrap(),
  )
  let re_not_0 : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_not_match("^app-0$").unwrap(),
  )
  let s_open_a = sub_struct([sub_field("a", int_k)])
  let s_open_a5_b = sub_struct([
    sub_field("a", sub_int(5)),
    sub_field("b", str_k),
  ])
  let s_closed_a = sub_closed_struct([sub_field("a", int_k)])
  let s_closed_a_opt_b = sub_closed_struct([
    sub_field("a", int_k),
    sub_field("b", str_k, constraint=Optional),
  ])
  let s_pat_str_int = sub_struct([], patterns=[
    { key_constraint: str_k, value_constraint: int_k, alias_name: None, },
  ])
  let l_open : @eval.Value = List({ elems: [int_k], tail: Some(int_k), })
  let l_closed : @eval.Value = List({
    elems: [sub_int(1), sub_int(2)],
    tail: None,
  })
  let d_int_str = sub_disj([
    { value: int_k, is_default: true, },
    { value: str_k, is_default: false, },
  ])
  let d_bool = sub_disj([
    { value: Bool(true), is_default: false, },
    { value: Bool(false), is_default: false, },
  ])
  let c_pos : @eval.Value = @eval.make_constrained(
    int_k,
    [MatchN(sub_int(1), [num_gt0])],
    sub_budget(),
  )

  let samples : Array[@eval.Value] = [
    Top,
    @eval.bottom_err(ValueConflict, "bot"),
    Null,
    BoolKind,
    Bool(true),
    Bool(false),
    num_k,
    int_k,
    float_k,
    num_gt0,
    int_ge1,
    int_lt10,
    sub_int(5),
    @eval.Value::float(2.5),
    str_k,
    re_app,
    re_not_0,
    String("app-web"),
    bytes_k,
    Bytes(b"abc"),
    s_open_a,
    s_open_a5_b,
    s_closed_a,
    s_closed_a_opt_b,
    s_pat_str_int,
    l_open,
    l_closed,
    d_int_str,
    d_bool,
    c_pos,
  ]

  // 1. Reflexivity: a >= a
  for a in samples {
    assert_subsumes(a, a, true)
  }

  // 2. Meet lower bound: a >= (a & b) and b >= (a & b), plus unify consistency
  for a in samples {
    for b in samples {
      let ab = @eval.unify(a, b, sub_budget())
      assert_subsumes(a, ab, true)
      assert_subsumes(b, ab, true)
      if @eval.subsumes(a, b, sub_budget()) == Ok(true) {
        assert_subsumes(ab, b, true)
        assert_subsumes(b, ab, true)
      }
    }
  }

  // 3. Transitivity: a >= b && b >= c => a >= c
  for a in samples {
    for b in samples {
      if @eval.subsumes(a, b, sub_budget()) == Ok(true) {
        for c in samples {
          if @eval.subsumes(b, c, sub_budget()) == Ok(true) {
            assert_subsumes(a, c, true)
          }
        }
      }
    }
  }
}

///|
test "subsumes: budget exhaustion returns ResourceLimit cleanly" {
  // Deeply nested list exceeding max_depth
  let mut deep_a : @eval.Value = sub_int(1)
  let mut deep_b : @eval.Value = sub_int(1)
  for _ in 0..<20 {
    deep_a = List({ elems: [deep_a], tail: None, })
    deep_b = List({ elems: [deep_b], tail: None, })
  }
  let depth_res = @eval.subsumes(deep_a, deep_b, sub_budget(max_depth=5))
  match depth_res {
    Err(e) => assert_eq(e.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on max_depth exhaustion")
  }

  // Step limit exhaustion
  let step_res = @eval.subsumes(deep_a, deep_b, sub_budget(max_eval_steps=3))
  match step_res {
    Err(e) => assert_eq(e.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit on max_eval_steps exhaustion")
  }

  // Pre-existing ResourceLimit Bottom propagates even against Top
  let rl_bot = @eval.bottom_err(ResourceLimit, "prior limit")
  match @eval.subsumes(Top, rl_bot, sub_budget()) {
    Err(e) => assert_eq(e.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit propagation")
  }

  // final_mode step limit exhaustion
  let disj = sub_disj([
    { value: sub_int(1), is_default: true, },
    { value: sub_int(2), is_default: false, },
  ])
  let final_opts : @eval.SubsumesOptions = {
    final_mode: true,
    ignore_closed: false,
  }
  match
    @eval.subsumes_with_options(
      disj,
      sub_int(1),
      sub_budget(max_eval_steps=1),
      options=final_opts,
    ) {
    Err(e) => assert_eq(e.kind, ResourceLimit)
    Ok(_) => fail("expected ResourceLimit in final_mode")
  }
}

///|
test "subsumes: Constrained validators do not falsely subsume open optional structs or open lists" {
  let int_k : @eval.Value = NumKind(@eval.NumBounds::of_kind(Int))
  let str_k : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::empty(),
  )
  let open_opt_struct = sub_struct([
    sub_field("credit_card", str_k, constraint=Optional),
    sub_field("billing_address", str_k, constraint=Optional),
  ])
  let constrained_open_struct = @eval.make_constrained(
    open_opt_struct,
    [
      MatchN(sub_int(1), [
        sub_struct([
          sub_field("credit_card", @eval.Value::Top, constraint=Required),
          sub_field("billing_address", @eval.Value::Top, constraint=Required),
        ]),
      ]),
    ],
    sub_budget(),
  )
  assert_subsumes(constrained_open_struct, open_opt_struct, false)

  let open_list : @eval.Value = List({ elems: [], tail: Some(int_k), })
  let constrained_open_list = @eval.make_constrained(
    open_list,
    [Builtin("list", "MaxItems", [sub_int(2)])],
    sub_budget(),
  )
  assert_subsumes(constrained_open_list, open_list, false)

  // True singleton concrete closed struct still passes constraint check
  let closed_singleton = sub_closed_struct([
    sub_field("credit_card", String("4111")),
    sub_field("billing_address", String("NYC")),
  ])
  let constrained_closed_ok = @eval.make_constrained(
    closed_singleton,
    [
      MatchN(sub_int(1), [
        sub_struct([
          sub_field("credit_card", @eval.Value::Top, constraint=Required),
          sub_field("billing_address", @eval.Value::Top, constraint=Required),
        ]),
      ]),
    ],
    sub_budget(),
  )
  assert_subsumes(constrained_closed_ok, closed_singleton, true)
}
