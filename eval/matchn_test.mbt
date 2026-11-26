///|
test "matchN builtin: exact count, range bounds, and zero matches" {
  let budget = EvalBudget::new(EvalLimits::default())
  let ok_src =
    #|one_of: matchN(1, [{a: int}, {b: string}]) & {a: 1}
    #|at_least_one: matchN(>=1, [{a: int}, {b: string}]) & {a: 1, b: "hi"}
    #|none_of: matchN(0, [{secret: string}, {token: string}]) & {name: "ok"}
    #|embedded: {
    #|  matchN(1, [{x: int}, {y: int}])
    #|  x: 7
    #|}
    #|arith: (5 & matchN(1, [int, string])) + 3
  let v = eval_source(ok_src)
  assert_false(v.is_bottom())
  let resolved = resolve_default(v, budget)
  assert_false(resolved.is_bottom())
  assert_eq(
    lookup_regular_field(resolved, "arith"),
    Some(Int(BigInt::from_int(8))),
  )
  // Failing matchN(1, ...) when 2 patterns match
  let fail_two = resolve_default(
    eval_source("x: matchN(1, [{a: int}, {b: string}]) & {a: 1, b: \"hi\"}"),
    budget,
  )
  assert_false(collect_errors(fail_two).is_empty())
  assert_eq(collect_errors(fail_two)[0].kind, ValueConflict)
  // Failing matchN(0, ...) when 1 pattern matches
  let fail_zero = resolve_default(
    eval_source("x: matchN(0, [{secret: string}]) & {secret: \"leak\"}"),
    budget,
  )
  assert_false(collect_errors(fail_zero).is_empty())
  assert_eq(collect_errors(fail_zero)[0].kind, ValueConflict)
  // Failing matchN(>=1, ...) when 0 patterns match (missing field must NOT be materialized)
  let fail_missing = resolve_default(
    eval_source("x: matchN(>=1, [{b: int}]) & {a: 1}"),
    budget,
  )
  assert_false(collect_errors(fail_missing).is_empty())
  assert_eq(collect_errors(fail_missing)[0].kind, ValueConflict)
}

///|
test "matchN builtin: associativity and default branch pruning" {
  let budget = EvalBudget::new(EvalLimits::default())
  // Associativity: (matchN(1, [{b: int}]) & {a: 1}) & {b: "x"} == matchN(1, [{b: int}]) & ({a: 1} & {b: "x"})
  let assoc = eval_source(
    (
      #|lhs: (matchN(1, [{b: int}]) & {a: 1}) & {b: "x"}
      #|rhs: matchN(1, [{b: int}]) & ({a: 1} & {b: "x"})
      #|ok_lhs: (matchN(1, [{b: int}]) & {a: 1}) & {b: 42}
      #|ok_rhs: matchN(1, [{b: int}]) & ({a: 1} & {b: 42})
    ),
  )
  assert_false(assoc.is_bottom())
  let lhs = lookup_regular_field(assoc, "lhs").unwrap()
  let rhs = lookup_regular_field(assoc, "rhs").unwrap()
  assert_eq(lhs, rhs)
  assert_true(resolve_default(lhs, budget).is_bottom())
  assert_true(resolve_default(rhs, budget).is_bottom())
  let ok_lhs = lookup_regular_field(assoc, "ok_lhs").unwrap()
  let ok_rhs = lookup_regular_field(assoc, "ok_rhs").unwrap()
  assert_eq(ok_lhs, ok_rhs)
  assert_false(resolve_default(ok_lhs, budget).is_bottom())

  // Default branch pruned by failing matchN selects surviving non-default branch
  let pruned = eval_source(
    (
      #|x: (*{a: 1} | {a: 1, b: 2}) & matchN(1, [{b: int}])
    ),
  )
  let pruned_res = resolve_default(pruned, budget)
  assert_false(pruned_res.is_bottom())
  let xv = lookup_regular_field(pruned_res, "x").unwrap()
  match xv {
    Constrained(Struct(s), _) => {
      assert_eq(
        lookup_regular_field(Struct(s), "a"),
        Some(Int(BigInt::from_int(1))),
      )
      assert_eq(
        lookup_regular_field(Struct(s), "b"),
        Some(Int(BigInt::from_int(2))),
      )
    }
    _ => fail("expected constrained struct selecting surviving branch")
  }
}

///|
test "matchN builtin: argument validation and operator unwrapping" {
  // Wrong arity -> InvalidArg
  let bad_arity = eval_source("x: matchN(1)")
  assert_true(bad_arity.is_bottom())
  assert_eq(bad_arity.errors()[0].kind, InvalidArg)

  // Non-int count -> InvalidArg
  let bad_count = eval_source("x: matchN(\"one\", [int])")
  assert_true(bad_count.is_bottom())
  assert_eq(bad_count.errors()[0].kind, InvalidArg)

  // Non-list patterns -> InvalidArg
  let bad_pats = eval_source("x: matchN(1, {a: 1})")
  assert_true(bad_pats.is_bottom())
  assert_eq(bad_pats.errors()[0].kind, InvalidArg)

  // Open list patterns -> InvalidArg
  let open_pats = eval_source("x: matchN(1, [int, ...string])")
  assert_true(open_pats.is_bottom())
  assert_eq(open_pats.errors()[0].kind, InvalidArg)

  // Non-concrete patterns -> Incomplete
  let inc_pats = eval_source("ps: _\nx: matchN(1, ps)")
  assert_true(inc_pats.is_bottom())
  assert_eq(inc_pats.errors()[0].kind, Incomplete)

  // Selector, index, slice, unary work cleanly on Constrained values
  let ops = eval_source(
    (
      #|s: { a: 10, b: "hi" } & matchN(1, [{a: int}])
      #|sel: s.a
      #|idx: s["b"]
      #|ls: [1, 2, 3] & matchN(1, [[...int]])
      #|sl: ls[1:3]
      #|neg: -(5 & matchN(1, [int]))
    ),
  )
  assert_false(ops.is_bottom())
  assert_eq(lookup_regular_field(ops, "sel"), Some(Int(BigInt::from_int(10))))
  assert_eq(lookup_regular_field(ops, "idx"), Some(String("hi")))
  assert_eq(lookup_regular_field(ops, "neg"), Some(Int(BigInt::from_int(-5))))
  match lookup_regular_field(ops, "sl") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(l.elems[0], Int(BigInt::from_int(2)))
      assert_eq(l.elems[1], Int(BigInt::from_int(3)))
    }
    _ => fail("expected sliced list")
  }
}
