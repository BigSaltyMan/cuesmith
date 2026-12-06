///|
test "matchN builtin: exact count, range bounds, and zero matches" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let ok_src =
    #|one_of: matchN(1, [{a: int}, {b: string}]) & {a: 1}
    #|at_least_one: matchN(>=1, [{a: int}, {b: string}]) & {a: 1, b: "hi"}
    #|none_of: matchN(0, [{secret: string}, {token: string}]) & {name: "ok"}
    #|embedded: {
    #|  matchN(1, [{x: int}, {y: int}])
    #|  x: 7
    #|}
    #|arith: (5 & matchN(1, [int, string])) + 3
  let v = @eval.eval_source(ok_src)
  assert_false(v.is_bottom())
  let resolved = @eval.resolve_default(v, budget)
  assert_false(resolved.is_bottom())
  assert_eq(
    lookup_regular_field(resolved, "arith"),
    Some(Int(BigInt::from_int(8))),
  )
  // Failing matchN(1, ...) when 2 patterns match
  let fail_two = @eval.resolve_default(
    @eval.eval_source(
      "x: matchN(1, [{a: int}, {b: string}]) & {a: 1, b: \"hi\"}",
    ),
    budget,
  )
  assert_false(@eval.collect_errors(fail_two).is_empty())
  assert_eq(@eval.collect_errors(fail_two)[0].kind, ValueConflict)
  // Failing matchN(0, ...) when 1 pattern matches
  let fail_zero = @eval.resolve_default(
    @eval.eval_source("x: matchN(0, [{secret: string}]) & {secret: \"leak\"}"),
    budget,
  )
  assert_false(@eval.collect_errors(fail_zero).is_empty())
  assert_eq(@eval.collect_errors(fail_zero)[0].kind, ValueConflict)
  // Failing matchN(>=1, ...) when 0 patterns match (missing field must NOT be materialized)
  let fail_missing = @eval.resolve_default(
    @eval.eval_source("x: matchN(>=1, [{b: int}]) & {a: 1}"),
    budget,
  )
  assert_false(@eval.collect_errors(fail_missing).is_empty())
  assert_eq(@eval.collect_errors(fail_missing)[0].kind, ValueConflict)
}

///|
test "matchN builtin: associativity and default branch pruning" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  // Associativity: (matchN(1, [{b: int}]) & {a: 1}) & {b: "x"} == matchN(1, [{b: int}]) & ({a: 1} & {b: "x"})
  let assoc = @eval.eval_source(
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
  assert_true(@eval.resolve_default(lhs, budget).is_bottom())
  assert_true(@eval.resolve_default(rhs, budget).is_bottom())
  let ok_lhs = lookup_regular_field(assoc, "ok_lhs").unwrap()
  let ok_rhs = lookup_regular_field(assoc, "ok_rhs").unwrap()
  assert_eq(ok_lhs, ok_rhs)
  assert_false(@eval.resolve_default(ok_lhs, budget).is_bottom())

  // Default branch pruned by failing matchN selects surviving non-default branch
  let pruned = @eval.eval_source(
    (
      #|x: (*{a: 1} | {a: 1, b: 2}) & matchN(1, [{b: int}])
    ),
  )
  let pruned_res = @eval.resolve_default(pruned, budget)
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
  let bad_arity = @eval.eval_source("x: matchN(1)")
  assert_true(bad_arity.is_bottom())
  assert_eq(bad_arity.errors()[0].kind, InvalidArg)

  // Non-int count -> InvalidArg
  let bad_count = @eval.eval_source("x: matchN(\"one\", [int])")
  assert_true(bad_count.is_bottom())
  assert_eq(bad_count.errors()[0].kind, InvalidArg)

  // Non-list patterns -> InvalidArg
  let bad_pats = @eval.eval_source("x: matchN(1, {a: 1})")
  assert_true(bad_pats.is_bottom())
  assert_eq(bad_pats.errors()[0].kind, InvalidArg)

  // Open list patterns -> InvalidArg
  let open_pats = @eval.eval_source("x: matchN(1, [int, ...string])")
  assert_true(open_pats.is_bottom())
  assert_eq(open_pats.errors()[0].kind, InvalidArg)

  // Non-concrete patterns -> Incomplete
  let inc_pats = @eval.eval_source("ps: _\nx: matchN(1, ps)")
  assert_true(inc_pats.is_bottom())
  assert_eq(inc_pats.errors()[0].kind, Incomplete)

  // Selector, index, slice, unary work cleanly on Constrained values
  let ops = @eval.eval_source(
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

///|
fn mock_builtin_validator(
  pkg : String,
  name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  _budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match (pkg, name) {
    ("strings", "MinRunes") =>
      match (args, candidate) {
        ([Int(min_n)], String(s)) => {
          let runes = BigInt::from_int(s.to_array().length())
          if runes >= min_n {
            Pass
          } else {
            Fail([
              @eval.CueError::new(
                BoundsConflict,
                "string has fewer than \{min_n.to_string()} runes",
              ),
            ])
          }
        }
        ([Int(_)], StringKind(_, _)) | ([Int(_)], Top) => Pending
        _ =>
          Fail([
            @eval.CueError::new(TypeConflict, "strings.MinRunes expects string"),
          ])
      }
    ("strings", "MaxRunes") =>
      match (args, candidate) {
        ([Int(max_n)], String(s)) => {
          let runes = BigInt::from_int(s.to_array().length())
          if runes <= max_n {
            Pass
          } else {
            Fail([
              @eval.CueError::new(
                BoundsConflict,
                "string exceeds \{max_n.to_string()} runes",
              ),
            ])
          }
        }
        ([Int(_)], StringKind(_, _)) | ([Int(_)], Top) => Pending
        _ =>
          Fail([
            @eval.CueError::new(TypeConflict, "strings.MaxRunes expects string"),
          ])
      }
    ("list", "MinItems") =>
      match (args, candidate) {
        ([Int(min_n)], List(l)) => {
          let len = BigInt::from_int(l.elems.length())
          if len >= min_n {
            Pass
          } else if l.tail is Some(_) {
            Pending
          } else {
            Fail([
              @eval.CueError::new(
                BoundsConflict,
                "list has fewer than \{min_n.to_string()} items",
              ),
            ])
          }
        }
        ([Int(_)], Top) => Pending
        _ =>
          Fail([@eval.CueError::new(TypeConflict, "list.MinItems expects list")])
      }
    ("struct", "MinFields") =>
      match (args, candidate) {
        ([Int(min_n)], Struct(s)) => {
          let mut count = 0
          for f in s.fields {
            if f.kind == Regular && f.constraint == Normal {
              count += 1
            }
          }
          if BigInt::from_int(count) >= min_n {
            Pass
          } else if s.closed_rules.is_empty() {
            Pending
          } else {
            Fail([
              @eval.CueError::new(
                BoundsConflict,
                "struct has fewer than \{min_n.to_string()} fields",
              ),
            ])
          }
        }
        ([Int(_)], Top) => Pending
        _ =>
          Fail([
            @eval.CueError::new(TypeConflict, "struct.MinFields expects struct"),
          ])
      }
    ("test", "BoomLimit") =>
      Fail([
        @eval.CueError::new(ResourceLimit, "simulated validator resource limit"),
      ])
    _ => Unknown
  }
}

///|
test "ValidatorConstraint::Builtin: associativity, commutativity, idempotence, and matchN nesting" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let c1 = @eval.ValidatorConstraint::Builtin("strings", "MinRunes", [
    Int(BigInt::from_int(3)),
  ])
  let c2 = @eval.ValidatorConstraint::Builtin("strings", "MaxRunes", [
    Int(BigInt::from_int(5)),
  ])
  let v1 = @eval.make_constrained(Top, [c1], budget)
  let v2 = @eval.make_constrained(Top, [c2], budget)
  let s_ok : @eval.Value = String("abcd")
  let s_bad : @eval.Value = String("ab")

  // Commutativity: v1 & v2 == v2 & v1
  assert_eq(@eval.unify(v1, v2, budget), @eval.unify(v2, v1, budget))
  // Associativity: (v1 & v2) & s == v1 & (v2 & s)
  assert_eq(
    @eval.unify(@eval.unify(v1, v2, budget), s_ok, budget),
    @eval.unify(v1, @eval.unify(v2, s_ok, budget), budget),
  )
  // Idempotence: v1 & v1 == v1
  assert_eq(@eval.unify(v1, v1, budget), v1)

  // Validation via validate_constraints_value
  assert_true(
    @eval.validate_constraints_value(
      s_ok,
      [c1, c2],
      budget,
      validator=mock_builtin_validator,
    )
    is Ok(_),
  )
  match
    @eval.validate_constraints_value(
      s_bad,
      [c1, c2],
      budget,
      validator=mock_builtin_validator,
    ) {
    Err(errs) => assert_eq(errs[0].kind, BoundsConflict)
    Ok(_) => fail("expected BoundsConflict for short string")
  }
  // Missing validator resolver -> InvalidOp
  match @eval.validate_constraints_value(s_ok, [c1], budget) {
    Err(errs) => assert_eq(errs[0].kind, InvalidOp)
    Ok(_) => fail("expected InvalidOp without validator")
  }
  // Unknown validator -> InvalidOp
  let c_unk = @eval.ValidatorConstraint::Builtin("strings", "NoSuch", [])
  match
    @eval.validate_constraints_value(
      s_ok,
      [c_unk],
      budget,
      validator=mock_builtin_validator,
    ) {
    Err(errs) => assert_eq(errs[0].kind, InvalidOp)
    Ok(_) => fail("expected InvalidOp for unknown validator")
  }
  // matchN wrapping Builtin validator pattern
  let mn = @eval.ValidatorConstraint::MatchN(Int(BigInt::from_int(1)), [v1])
  assert_true(
    @eval.validate_matchn_value(
      s_ok,
      [mn],
      budget,
      validator=mock_builtin_validator,
    )
    is Ok(_),
  )
  assert_true(
    @eval.validate_matchn_value(
      s_bad,
      [mn],
      budget,
      validator=mock_builtin_validator,
    )
    is Err(_),
  )
  // ResourceLimit propagation in Builtin validator args & return
  let rl_arg = @eval.ValidatorConstraint::Builtin("strings", "MinRunes", [
    @eval.bottom_err(ResourceLimit, "arg limit"),
  ])
  let attached_rl = @eval.make_constrained(Top, [rl_arg], budget)
  assert_true(attached_rl.is_bottom())
  assert_eq(attached_rl.errors()[0].kind, ResourceLimit)
  let boom = @eval.ValidatorConstraint::Builtin("test", "BoomLimit", [])
  match
    @eval.validate_constraints_value(
      s_ok,
      [boom],
      budget,
      validator=mock_builtin_validator,
    ) {
    Err(errs) => {
      assert_eq(errs.length(), 1)
      assert_eq(errs[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit")
  }
}

///|
test "validate_determined_constraints: catches determined conflicts while preserving open schemas and defaults" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let min3 = @eval.make_constrained(
    Top,
    [
      @eval.ValidatorConstraint::Builtin("strings", "MinRunes", [
        Int(BigInt::from_int(3)),
      ]),
    ],
    budget,
  )
  let min2_items = @eval.make_constrained(
    Top,
    [
      @eval.ValidatorConstraint::Builtin("list", "MinItems", [
        Int(BigInt::from_int(2)),
      ]),
    ],
    budget,
  )
  let min2_fields = @eval.make_constrained(
    Top,
    [
      @eval.ValidatorConstraint::Builtin("struct", "MinFields", [
        Int(BigInt::from_int(2)),
      ]),
    ],
    budget,
  )
  // Incomplete / open schemas & unresolved defaults stay intact
  let open_struct : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "a",
          kind: Regular,
          constraint: Normal,
          value: Int(BigInt::from_int(1)),
        },
      ],
      [],
      [],
      false,
    ),
  )
  let disj = @eval.make_disjunction(
    [
      { value: String("x"), is_default: true, },
      { value: String("abcd"), is_default: false, },
    ],
    budget,
  )
  let schema : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [
        { name: "items", kind: Regular, constraint: Normal, value: min2_items, },
        {
          name: "s",
          kind: Regular,
          constraint: Normal,
          value: @eval.unify(min2_fields, open_struct, budget),
        },
        {
          name: "choice",
          kind: Regular,
          constraint: Normal,
          value: @eval.unify(min3, disj, budget),
        },
      ],
      [],
      [],
      false,
    ),
  )
  let checked_schema = @eval.validate_determined_constraints(
    schema,
    budget,
    validator=mock_builtin_validator,
  )
  assert_true(@eval.collect_errors(checked_schema).is_empty())
  // Default remains unresolved (still a Disjunction)
  assert_true(
    lookup_regular_field(checked_schema, "choice").unwrap() is Disjunction(_),
  )

  // Determined conflicts report full field & list element paths
  let bad_root : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "nested",
          kind: Regular,
          constraint: Normal,
          value: Struct(
            @eval.StructValue::normalized(
              [
                {
                  name: "name",
                  kind: Regular,
                  constraint: Normal,
                  value: @eval.unify(min3, String("ab"), budget),
                },
                {
                  name: "tags",
                  kind: Regular,
                  constraint: Normal,
                  value: List({
                    elems: [
                      @eval.unify(min3, String("ok!"), budget),
                      @eval.unify(min3, String("x"), budget),
                    ],
                    tail: None,
                  }),
                },
              ],
              [],
              [],
              false,
            ),
          ),
        },
      ],
      [],
      [],
      false,
    ),
  )
  let checked_bad = @eval.validate_determined_constraints(
    bad_root,
    budget,
    validator=mock_builtin_validator,
  )
  let errs = @eval.collect_errors(checked_bad)
  assert_eq(errs.length(), 2)
  assert_eq(errs[0].path, ["nested", "name"])
  assert_eq(errs[0].kind, BoundsConflict)
  assert_eq(errs[1].path, ["nested", "tags", "1"])
  assert_eq(errs[1].kind, BoundsConflict)
}

///|
test "validate_determined_constraints validates hidden normal fields and skips optional fields" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let min3 = @eval.make_constrained(
    Top,
    [
      @eval.ValidatorConstraint::Builtin("strings", "MinRunes", [
        Int(BigInt::from_int(3)),
      ]),
    ],
    budget,
  )
  let root : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "_x",
          kind: Hidden,
          constraint: Normal,
          value: @eval.unify(min3, String("ab"), budget),
        },
        {
          name: "y",
          kind: Regular,
          constraint: Optional,
          value: @eval.unify(min3, String("z"), budget),
        },
      ],
      [],
      [],
      false,
    ),
  )
  let checked = @eval.validate_determined_constraints(
    root,
    budget,
    validator=mock_builtin_validator,
  )
  let errs = @eval.collect_errors(checked)
  assert_eq(errs.length(), 1)
  assert_eq(errs[0].path, ["_x"])
  assert_eq(errs[0].kind, BoundsConflict)
}

///|
test "resolve_default deduplicates satisfied singleton constraints across disjunctions" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  // Construct 3 & (matchN(1, [3]) | >=2) -> resolve_default collapses to Int(3)
  let branch_a = @eval.make_constrained(
    @eval.Value::NumKind(@eval.NumBounds::of_kind(Int)),
    [
      @eval.ValidatorConstraint::MatchN(Int(BigInt::from_int(1)), [
        Int(BigInt::from_int(3)),
      ]),
    ],
    budget,
  )
  let branch_b = @eval.Value::NumKind(
    @eval.NumBounds::from_bound(Ge, @eval.NumValue::int(BigInt::from_int(2))).unwrap(),
  )
  let disj = @eval.make_disjunction(
    [
      { value: branch_a, is_default: false, },
      { value: branch_b, is_default: false, },
    ],
    budget,
  )
  let unified = @eval.unify(@eval.Value::Int(BigInt::from_int(3)), disj, budget)
  let resolved = @eval.resolve_default(unified, budget)
  assert_eq(resolved, @eval.Value::Int(BigInt::from_int(3)))
}
