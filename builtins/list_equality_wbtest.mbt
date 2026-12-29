///|
fn ba02_pair(a : @eval.Value, b : @eval.Value) -> @eval.Value {
  @eval.Value::List({ elems: [a, b], tail: None, })
}

///|
fn ba02_dec(s : String) -> @eval.Value {
  @eval.Value::decimal(@eval.Decimal::parse(s).unwrap())
}

///|
fn ba02_field(n : String, v : @eval.Value) -> @eval.StructField {
  { name: n, value: v, kind: Regular, constraint: Normal, }
}

///|
test "BA02 typed equality: exact integers, equivalent decimals and signed zero stay distinct by kind" {
  let b = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let large = @eval.Value::Int(
    @eval.parse_int_literal("9007199254740993").unwrap(),
  )
  let d = ba02_dec("9007199254740993.0")
  let eq = ba02_dec("90071992547409930e-1")
  let adjacent = ba02_dec("9007199254740992.0")
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(large, d)], b),
    Some(Bool(true)),
  )
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(d, eq)], b),
    Some(Bool(false)),
  )
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(d, adjacent)], b),
    Some(Bool(true)),
  )
  assert_eq(
    eval_list_call(
      "UniqueItems",
      [ba02_pair(ba02_dec("-0.0"), ba02_dec("0e40"))],
      b,
    ),
    Some(Bool(false)),
  )
  assert_eq(
    validate_list_builtin("UniqueItems", [], ba02_pair(large, d), b),
    Pass,
  )
  match validate_list_builtin("UniqueItems", [], ba02_pair(d, eq), b) {
    Fail(errs) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("expected duplicate decimal")
  }
}

///|
test "BA02 compound equality: same evaluator budget alternates typed calls and ignores field declaration order" {
  let b = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let n = @eval.Value::Int(BigInt::from_int(1))
  let d = ba02_dec("1.00")
  let rec = fn(first : Bool, v : @eval.Value) {
    let z = ba02_field(
      "z",
      @eval.Value::List({ elems: [ba02_pair(v, Null)], tail: None, }),
    )
    let a = ba02_field("a", @eval.Value::Bool(true))
    @eval.Value::Struct(
      @eval.StructValue::normalized(
        if first {
          [z, a]
        } else {
          [a, z]
        },
        [],
        [],
        false,
      ),
    )
  }
  let ri = rec(true, n)
  let ri2 = rec(false, n)
  let rd = rec(false, d)
  let one = @eval.Value::List({ elems: [ri], tail: None, })
  assert_eq(eval_list_call("Contains", [one, ri2], b), Some(Bool(true)))
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(ri, rd)], b),
    Some(Bool(true)),
  )
  assert_eq(eval_list_call("Contains", [one, rd], b), Some(Bool(false)))
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(ri, ri2)], b),
    Some(Bool(false)),
  )
  assert_eq(
    validate_list_builtin("UniqueItems", [], ba02_pair(ri, rd), b),
    Pass,
  )
}

///|
test "BA02 policies see different arcs, preserve required fields as constraints and treat members as ordered in a list" {
  let b = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let n = @eval.Value::Int(BigInt::from_int(1))
  let h : @eval.StructField = {
    name: "_h",
    value: n,
    kind: Hidden,
    constraint: Normal,
  }
  let p = @eval.Value::Struct(@eval.StructValue::normalized([h], [], [], false))
  let q = @eval.Value::Struct(@eval.StructValue::normalized([], [], [], false))
  let one = @eval.Value::List({ elems: [p], tail: None, })
  assert_eq(eval_list_call("Contains", [one, q], b), Some(Bool(false)))
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(p, q)], b),
    Some(Bool(false)),
  )
  let forward = ba02_pair(Bool(true), n)
  let backward = ba02_pair(n, Bool(true))
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(forward, backward)], b),
    Some(Bool(true)),
  )
  let rt : @eval.StructField = {
    name: "r",
    kind: Regular,
    constraint: Required,
    value: n,
  }
  let r = @eval.Value::Struct(
    @eval.StructValue::normalized([rt], [], [], false),
  )
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(q, r)], b),
    Some(Bool(false)),
  )
}

///|
test "BA02 resource and bottom never become a mismatch, even after an earlier hit; recursion unwinds" {
  let limits = @eval.EvalLimits::default()
  let b = @eval.EvalBudget::new({ ..limits, max_depth: 3, })
  let mut v = @eval.Value::Null
  for _ in 0..<7 {
    v = @eval.Value::List({ elems: [v], tail: None, })
  }
  match eval_list_call("UniqueItems", [ba02_pair(v, v)], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("depth limit must be observed")
  }
  assert_eq(b.current_depth(), 0)
  assert_eq(
    eval_list_call("UniqueItems", [ba02_pair(Null, Bool(false))], b),
    Some(Bool(true)),
  )
  let bad = @eval.bottom_err(ValueConflict, "conflicting member")
  match eval_list_call("Contains", [ba02_pair(Null, bad), Null], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("a successful match must not swallow a later error")
  }
  let tight = @eval.EvalBudget::new({ ..limits, max_eval_steps: 2, })
  match
    eval_list_call("UniqueItems", [ba02_pair(Bool(true), Bool(false))], tight) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("expected budget exhaustion")
  }
  assert_eq(tight.current_depth(), 0)
}

///|
test "BA02 projection never masks an embedded resource limit in a non-member" {
  let b = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let fault = @eval.bottom_err(ResourceLimit, "pre-existing evaluation limit")
  let f : @eval.StructField = {
    name: "future",
    kind: Regular,
    constraint: Optional,
    value: fault,
  }
  let hidden_failure = @eval.Value::Struct(
    @eval.StructValue::normalized([f], [], [], false),
  )
  let l = ba02_pair(Null, hidden_failure)
  match @eval.resolve_default(hidden_failure, b) {
    Bottom(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("baseline preparation path must see the resource error")
  }
  match eval_list_call("Contains", [l, Null], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("member found before hidden resource marker must not swallow it")
  }
  match validate_list_builtin("UniqueItems", [], l, b) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("validator must not swallow resource marker")
  }
}

///|
test "BA02 limits-only scanning leaves ordinary optional conflicts latent but not regular hidden errors" {
  let b = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let ordinary = @eval.bottom_err(ValueConflict, "ordinary conflict")
  let lim = @eval.bottom_err(ResourceLimit, "pre-existing evaluation limit")
  let f : @eval.StructField = {
    name: "f",
    kind: Regular,
    constraint: Optional,
    value: ordinary,
  }
  let latent = @eval.Value::Struct(
    @eval.StructValue::normalized([f], [], [], false),
  )
  let live = @eval.Value::Struct(
    @eval.StructValue::normalized(
      [{ ..f, kind: Hidden, constraint: Normal, }],
      [],
      [],
      false,
    ),
  )
  assert_eq(
    eval_list_call("Contains", [ba02_pair(Null, latent), Null], b),
    Some(Bool(true)),
  )
  assert_eq(
    validate_list_builtin("UniqueItems", [], ba02_pair(Null, latent), b),
    Pass,
  )
  match eval_list_call("Contains", [ba02_pair(Null, live), Null], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ValueConflict)
    _ => fail("hidden normal value contained a real error")
  }
  let open = @eval.Value::List({ elems: [Null], tail: Some(lim), })
  match eval_list_call("Contains", [open, Null], b) {
    Some(Bottom(errs)) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("matching prefix must not discard a fatal outer tail")
  }
  match validate_list_builtin("UniqueItems", [], open, b) {
    Fail(errs) => assert_eq(errs[0].kind, ResourceLimit)
    _ => fail("pending tail must not discard a resource limit")
  }
  assert_eq(b.current_depth(), 0)
}
