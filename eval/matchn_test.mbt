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

///|
test "matchN propagates evaluation errors (UndefinedRef/CycleError/InvalidOp) instead of counting 0 matches" {
  let bad_ref_file = @syntax.parse_file(
    (
      #|#P: { [K=string]: ({ ok: int })[K] }
      #|res: matchN(0, [#P]) & { bad: 1 }
    ),
  ).unwrap()
  let root_sess = @eval.SchemaSession::from_file(
    bad_ref_file,
    @eval.EvalConfig::default(),
  )
  let resolved_bad_ref = root_sess.resolve_default().value()
  let errs = @eval.collect_errors(resolved_bad_ref)
  assert_false(errs.is_empty())
  assert_eq(errs[0].kind, UndefinedRef)

  // Via SchemaSession::select_def as well
  let sf = @syntax.parse_file(
    (
      #|#P: { [K=string]: ({ ok: int })[K] }
      #|#Check: matchN(0, [#P])
    ),
  ).unwrap()
  let de = @syntax.parse_expr("{ bad: 1 }").unwrap()
  let session = @eval.SchemaSession::from_file(sf, @eval.EvalConfig::default())
    .select_def("#Check", Def)
    .unwrap()
  let resolved = session.unify_expr(de).resolve_default().value()
  let session_errs = @eval.collect_errors(resolved)
  assert_false(session_errs.is_empty())
  assert_eq(session_errs[0].kind, UndefinedRef)

  // Fatal matcher errors MUST propagate out of default, non-default, and nested disjunction branches
  let disj_cases = [
    "#P: { [K=string]: ({ ok: int })[K] }\nres: *(matchN(0, [#P]) & { bad: 1 }) | { ok: 2 }",
    "#P: { [K=string]: ({ ok: int })[K] }\nres: (matchN(0, [#P]) & { bad: 1 }) | { ok: 2 }",
    "#P: { [K=string]: ({ ok: int })[K] }\nres: *{ sub: matchN(0, [#P]) & { bad: 1 } } | { ok: 2 }",
  ]
  for i, src in disj_cases {
    let f = @syntax.parse_file(src).unwrap()
    let rs = @eval.SchemaSession::from_file(f, @eval.EvalConfig::default())
      .resolve_default()
      .value()
    let derrs = @eval.collect_errors(rs)
    assert_false(derrs.is_empty())
    assert_eq(derrs[0].kind, UndefinedRef)
    if i == 2 {
      assert_true(derrs[0].path.contains("sub"))
    }
  }

  // Ordinary constraint conflicts & direct non-matcher bottoms STILL prune default branches cleanly
  let prune_ok1 = @syntax.parse_file(
    "res: *(matchN(1, [{ b: int }]) & { a: 1 }) | { ok: 2 }",
  ).unwrap()
  let pr1 = @eval.SchemaSession::from_file(
      prune_ok1,
      @eval.EvalConfig::default(),
    )
    .resolve_default()
    .value()
  assert_eq(@eval.collect_errors(pr1), [])
  let rv1 = lookup_regular_field(pr1, "res").unwrap()
  assert_eq(lookup_regular_field(rv1, "ok"), Some(Int(BigInt::from_int(2))))

  let prune_ok2 = @syntax.parse_file(
    "res: *({ a: ({ ok: 1 }).missing }) | { ok: 2 }",
  ).unwrap()
  let pr2 = @eval.SchemaSession::from_file(
      prune_ok2,
      @eval.EvalConfig::default(),
    )
    .resolve_default()
    .value()
  assert_eq(@eval.collect_errors(pr2), [])
  let rv2 = lookup_regular_field(pr2, "res").unwrap()
  assert_eq(lookup_regular_field(rv2, "ok"), Some(Int(BigInt::from_int(2))))
}

///|
test "SchemaSession enforces cumulative AST node budget and recursive matchN expansion" {
  let sf = @syntax.parse_file(
    (
      #|#Node: close({
      #|  val?: int
      #|  next?: #Node
      #|})
      #|#AnyNode: matchN(>=1, [#Node, string])
    ),
  ).unwrap()
  let schema_nodes = @eval.count_file_ast_nodes(sf, 1000).unwrap()
  let tiny_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_ast_nodes: schema_nodes + 3,
  }
  let tiny_cfg : @eval.EvalConfig = {
    ..@eval.EvalConfig::default(),
    limits: tiny_limits,
  }
  let session = @eval.SchemaSession::from_file(sf, tiny_cfg)
    .select_def("#AnyNode", Def)
    .unwrap()
  let big_data = @syntax.parse_expr("{ next: { next: { bad: true } } }").unwrap()
  let lim_res = session.unify_expr(big_data).value()
  assert_true(lim_res.is_bottom())
  assert_eq(lim_res.errors()[0].kind, ResourceLimit)

  // Explicit budget overrides config.limits uniformly during from_file construction
  let wide_cfg : @eval.EvalConfig = {
    ..@eval.EvalConfig::default(),
    limits: { ..@eval.EvalLimits::default(), max_ast_nodes: 1000, },
  }
  let tight_budget = @eval.EvalBudget::new({
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 5,
  })
  let tight_sess = @eval.SchemaSession::from_file(
    sf,
    wide_cfg,
    budget=tight_budget,
  )
  assert_true(tight_sess.value().is_bottom())
  assert_eq(tight_sess.value().errors()[0].kind, ResourceLimit)

  // Default limits: recursive matchN rejects invalid recursive struct inside matchN
  let full_sess = @eval.SchemaSession::from_file(
      sf,
      @eval.EvalConfig::default(),
    )
    .select_def("#AnyNode", Def)
    .unwrap()
  let bad_rec = @syntax.parse_expr("{ next: { bad: false } }").unwrap()
  let resolved_bad = full_sess.unify_expr(bad_rec).resolve_default().value()
  assert_false(@eval.collect_errors(resolved_bad).is_empty())
  let good_rec = @syntax.parse_expr("{ val: 1, next: { val: 2 } }").unwrap()
  let resolved_good = full_sess.unify_expr(good_rec).resolve_default().value()
  assert_eq(@eval.collect_errors(resolved_good), [])
}

///|
test "resolve_for_op, preload_package_deps, and custom resolver non-bypass" {
  // 1. resolve_for_op preserves recursive deferred templates in len(...) and selector
  let op_bad_len = @eval.eval_source(
    (
      #|#Node: close({ bar?: int, foo?: #Node })
      #|n: len({ foo: { bar: false } } & matchN(1, [#Node]))
    ),
  )
  assert_false(@eval.collect_errors(op_bad_len).is_empty())
  let op_bad_sel = @eval.eval_source(
    (
      #|#Node: close({ bar?: int, foo?: #Node })
      #|f: ({ foo: { bar: false } } & matchN(1, [#Node])).foo
    ),
  )
  assert_false(@eval.collect_errors(op_bad_sel).is_empty())
  let op_good = @eval.eval_source(
    (
      #|#Node: close({ bar?: int, foo?: #Node })
      #|n: len({ foo: { bar: 1 } } & matchN(1, [#Node]))
      #|b: ({ foo: { bar: 7 } } & matchN(1, [#Node])).foo.bar
    ),
  )
  assert_eq(@eval.collect_errors(op_good), [])
  assert_eq(lookup_regular_field(op_good, "n"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(op_good, "b"), Some(Int(BigInt::from_int(7))))

  // 2. preload_package_deps catches recursive determined constraints inside dependency packages
  let list_matchn_pkg = fn(
    pkg : String,
    name : String,
    args : Array[@eval.Value],
    budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    if pkg == "list" && name == "MatchN" && args.length() == 2 {
      Some(
        @eval.make_constrained(
          @eval.Value::List({ elems: [], tail: Some(Top), }),
          [@eval.ValidatorConstraint::Builtin("list", "MatchN", args)],
          budget,
        ),
      )
    } else {
      None
    }
  }
  let dep_bad_file = @syntax.parse_file(
    (
      #|package dep
      #|import "list"
      #|#Node: close({ bar?: int, foo?: #Node })
      #|bad: [{ foo: { bar: false } }] & list.MatchN(>=1, #Node)
    ),
  ).unwrap()
  let root_file = @syntax.parse_file("package main\nok: true").unwrap()
  let dep_cfg = @eval.EvalConfig::new(
    pkg_resolver=list_matchn_pkg,
    validator_resolver=fn(pkg, name, args, cand, budget) {
      if pkg == "list" && name == "MatchN" {
        @eval.eval_list_matchn_validator(cand, args, budget)
      } else {
        Unknown
      }
    },
    package_deps=[
      {
        import_path: "example.com/dep",
        pkg_name: "dep",
        files: [dep_bad_file],
      },
    ],
  )
  let dep_res = @eval.eval_files_with_config([root_file], dep_cfg)
  assert_true(dep_res.is_bottom())
  let dep_errs = @eval.collect_errors(dep_res)
  assert_false(dep_errs.is_empty())
  assert_eq(dep_errs[0].kind, ValueConflict)

  let dep_ok_file = @syntax.parse_file(
    (
      #|package dep
      #|import "list"
      #|#Node: close({ bar?: int, foo?: #Node })
      #|ok: [{ foo: { bar: 1 } }] & list.MatchN(>=1, #Node)
    ),
  ).unwrap()
  let dep_ok_cfg = @eval.EvalConfig::new(
    pkg_resolver=list_matchn_pkg,
    validator_resolver=fn(pkg, name, args, cand, budget) {
      if pkg == "list" && name == "MatchN" {
        @eval.eval_list_matchn_validator(cand, args, budget)
      } else {
        Unknown
      }
    },
    package_deps=[
      { import_path: "example.com/dep", pkg_name: "dep", files: [dep_ok_file], },
    ],
  )
  let dep_ok = @eval.eval_files_with_config([root_file], dep_ok_cfg)
  assert_false(dep_ok.is_bottom())
  assert_eq(@eval.collect_errors(dep_ok), [])

  let dep_matchn_file = @syntax.parse_file(
    (
      #|package dep
      #|#Node: close({ bar?: int, foo?: #Node })
      #|bad: { foo: { bar: false } } & matchN(1, [#Node])
    ),
  ).unwrap()
  let root_import_file = @syntax.parse_file(
    (
      #|package main
      #|import "example.com/dep"
      #|x: dep.bad
    ),
  ).unwrap()
  let dep_matchn_cfg = @eval.EvalConfig::new(package_deps=[
    {
      import_path: "example.com/dep",
      pkg_name: "dep",
      files: [dep_matchn_file],
    },
  ])
  let dep_matchn_res = @eval.SchemaSession::from_files(
      [root_import_file],
      dep_matchn_cfg,
    )
    .resolve_default()
    .value()
  let dep_matchn_errs = @eval.collect_errors(dep_matchn_res)
  assert_false(dep_matchn_errs.is_empty())
  assert_eq(dep_matchn_errs[0].kind, ValueConflict)

  // 3. Caller-supplied pkg_resolver returning None & validator_resolver returning Unknown/Fail are NOT bypassed for list.MatchN
  let none_pkg_cfg = @eval.EvalConfig::new(pkg_resolver=fn(_p, _n, _a, _b) {
    None
  })
  let pred3_src =
    #|import "list"
    #|#Node: close({ bar?: int, foo?: #Node })
    #|ok: list.MatchN([{ foo: { bar: 1 } }], 1, #Node)
  let pred3_v = @eval.eval_source_with_config(pred3_src, none_pkg_cfg)
  assert_eq(@eval.collect_errors(pred3_v)[0].kind, InvalidOp)

  let v2_src = @syntax.parse_file(
    (
      #|import "list"
      #|#Node: close({ bar?: int, foo?: #Node })
      #|xs: list.MatchN(1, #Node) & [{ foo: { bar: 1 } }]
    ),
  ).unwrap()
  let unk_cfg = @eval.EvalConfig::new(pkg_resolver=list_matchn_pkg, validator_resolver=fn(
    _p,
    _n,
    _a,
    _c,
    _b,
  ) {
    Unknown
  })
  let unk_res = @eval.SchemaSession::from_file(v2_src, unk_cfg)
    .resolve_default()
    .value()
  assert_eq(@eval.collect_errors(unk_res)[0].kind, InvalidOp)

  let custom_fail_cfg = @eval.EvalConfig::new(pkg_resolver=list_matchn_pkg, validator_resolver=fn(
    _p,
    _n,
    _a,
    _c,
    _b,
  ) {
    Fail([@eval.CueError::new(ValueConflict, "custom fail")])
  })
  let cf_res = @eval.SchemaSession::from_file(v2_src, custom_fail_cfg)
    .resolve_default()
    .value()
  let cf_errs = @eval.collect_errors(cf_res)
  assert_false(cf_errs.is_empty())
  assert_eq(cf_errs[0].message, "custom fail")
}

///|
test "SchemaSession value and resolve_for_concrete return detached immutable snapshots" {
  let sf_a = @syntax.parse_file(
    (
      #|#Node: close({ foo?: #Node, bar?: int })
      #|#Node
      #|items: [#Node, 1]
    ),
  ).unwrap()
  let sf_b = @syntax.parse_file(
    (
      #|#Other: close({ foo?: #Other, flag?: bool })
      #|#Other
    ),
  ).unwrap()
  let session_a = @eval.SchemaSession::from_file(
    sf_a,
    @eval.EvalConfig::default(),
  )
  let session_b = @eval.SchemaSession::from_file(
    sf_b,
    @eval.EvalConfig::default(),
  )
  let snap_b = session_b.value()

  // Mutate StructValue.fields, deferred_ids, closed_rules, patterns, and ListValue.elems on snap_a
  let snap_a = session_a.value()
  match snap_a {
    Struct(sa) => {
      sa.deferred_ids.clear()
      sa.closed_rules.clear()
      sa.patterns.clear()
      for i, f in sa.fields {
        if f.name == "items" {
          match f.value {
            List(l) => l.elems.clear()
            _ => ()
          }
        }
        sa.fields[i] = { ..f, value: snap_b, }
      }
      sa.fields.clear()
    }
    _ => fail("expected Struct snapshot")
  }
  let conc_a = session_a.resolve_for_concrete()
  match conc_a {
    Struct(sa) => sa.fields.clear()
    _ => ()
  }

  // session_a must be completely unaffected
  let re_snap = session_a.value()
  match re_snap {
    Struct(sa) => {
      assert_false(sa.fields.is_empty())
      assert_false(sa.deferred_ids.is_empty())
    }
    _ => fail("expected unmodified Struct")
  }
  let bad_data = @syntax.parse_expr("{ foo: { bar: false } }").unwrap()
  let bad_val = session_a.unify_expr(bad_data).resolve_default().value()
  let bad_errs = @eval.collect_errors(bad_val)
  assert_false(bad_errs.is_empty())
  assert_eq(bad_errs[0].kind, TypeConflict)

  let ok_data = @syntax.parse_expr("{ foo: { bar: 42 } }").unwrap()
  let ok_val = session_a.unify_expr(ok_data).resolve_default().value()
  assert_eq(@eval.collect_errors(ok_val), [])
}

///|
test "SchemaSession snapshot enforces DAG clone budget and saturates max_depth" {
  // 1. DAG shared subtree snapshot bounds exponential expansion under small max_eval_steps
  let dag_file = @syntax.parse_file(
    (
      #|x0: 0
      #|x1: [x0, x0]
      #|x2: [x1, x1]
      #|x3: [x2, x2]
      #|x4: [x3, x3]
      #|x5: [x4, x4]
      #|x6: [x5, x5]
      #|x7: [x6, x6]
      #|x8: [x7, x7]
      #|x9: [x8, x8]
      #|x10: [x9, x9]
      #|x11: [x10, x10]
      #|x12: [x11, x11]
    ),
  ).unwrap()
  let dag_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 400,
  }
  let dag_sess = @eval.SchemaSession::from_file(dag_file, {
    ..@eval.EvalConfig::default(),
    limits: dag_limits,
  })
  // Normal evaluation finished within 400 steps, while detached DAG snapshot hits ResourceLimit cleanly
  let dag_snap = dag_sess.value()
  assert_true(dag_snap.is_bottom())
  let dag_errs = @eval.collect_errors(dag_snap)
  assert_false(dag_errs.is_empty())
  assert_eq(dag_errs[0].kind, ResourceLimit)

  // 2. max_depth = Int32 max (2147483647) does not overflow during snapshot cloning
  let shallow_file = @syntax.parse_file("a: 1").unwrap()
  let max_depth_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 2147483647,
  }
  let max_sess = @eval.SchemaSession::from_file(shallow_file, {
    ..@eval.EvalConfig::default(),
    limits: max_depth_limits,
  })
  let max_snap = max_sess.value()
  assert_eq(@eval.collect_errors(max_snap), [])
  assert_eq(lookup_regular_field(max_snap, "a"), Some(Int(BigInt::from_int(1))))
  let max_conc = max_sess.resolve_for_concrete()
  assert_eq(@eval.collect_errors(max_conc), [])
  assert_eq(lookup_regular_field(max_conc, "a"), Some(Int(BigInt::from_int(1))))
}
