///|
fn w12_parse_file(src : String) -> @syntax.File raise {
  match @syntax.parse_file(src) {
    Ok(f) => f
    Err(e) => fail("parse_file failed: \{e.message()}")
  }
}

///|
fn w12_parse_expr(src : String) -> @syntax.Expr raise {
  match @syntax.parse_expr(src) {
    Ok(e) => e
    Err(e) => fail("parse_expr failed: \{e.message()}")
  }
}

///|
fn w12_int(n : Int32) -> @eval.Value {
  Int(BigInt::from_int(n))
}

///|
fn w12_field(val : @eval.Value, name : String) -> @eval.Value? {
  match val {
    Struct(s) => {
      for f in s.fields {
        if f.kind == Regular && f.name == name {
          return Some(f.value)
        }
      }
      None
    }
    _ => None
  }
}

///|
fn w12_has_err_kind(val : @eval.Value, kind : @eval.CueErrorKind) -> Bool {
  for err in @eval.collect_errors(val) {
    if err.kind == kind {
      return true
    }
  }
  false
}

///|
fn w12_list_order_struct(hidden_name : String) -> @eval.Value {
  Struct(
    @eval.StructValue::normalized(
      [
        {
          name: hidden_name,
          kind: @syntax.IdentKind::Hidden,
          constraint: @syntax.FieldConstraint::Normal,
          value: Null,
        },
      ],
      [],
      [],
      false,
    ),
  )
}

///|
fn w12_list_comparer_struct() -> @eval.Value {
  Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "T",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: Top,
        },
        {
          name: "x",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: Top,
        },
        {
          name: "y",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: Top,
        },
        {
          name: "less",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: BoolKind,
        },
      ],
      [],
      [],
      false,
    ),
  )
}

///|
fn w12_mock_list_pkg_resolver(
  pkg : String,
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  let _ = budget
  if pkg != "list" {
    return None
  }
  if (fn_name == "Sort" || fn_name == "SortStable" || fn_name == "IsSorted") &&
    args.length() == 2 {
    let dir : Int32 = match args[1] {
      Struct(s) if s.fields.length() == 1 &&
        s.fields[0].kind == Hidden &&
        s.fields[0].value == Null =>
        if s.fields[0].name == "_list.Ascending" {
          1
        } else if s.fields[0].name == "_list.Descending" {
          -1
        } else {
          return Some(
            @eval.bottom_err(InvalidArg, "invalid order struct in mock"),
          )
        }
      _ =>
        return Some(
          @eval.bottom_err(InvalidArg, "unexpected comparator in mock"),
        )
    }
    let elems = match args[0] {
      List(l) if l.tail is None => l.elems.copy()
      _ => return Some(@eval.bottom_err(InvalidArg, "expected closed list"))
    }
    if fn_name == "IsSorted" {
      for i in 0..<(elems.length() - 1) {
        match (elems[i], elems[i + 1]) {
          (Int(a), Int(b)) =>
            if (dir > 0 && a > b) || (dir < 0 && a < b) {
              return Some(Bool(false))
            }
          _ => return Some(@eval.bottom_err(InvalidArg, "expected ints"))
        }
      }
      return Some(Bool(true))
    }
    for i in 0..<elems.length() {
      for j in (i + 1)..<elems.length() {
        match (elems[i], elems[j]) {
          (Int(a), Int(b)) =>
            if (dir > 0 && a > b) || (dir < 0 && a < b) {
              let tmp = elems[i]
              elems[i] = elems[j]
              elems[j] = tmp
            }
          _ => return Some(@eval.bottom_err(InvalidArg, "expected ints"))
        }
      }
    }
    return Some(List({ elems, tail: None, }))
  }
  None
}

///|
fn w12_mock_list_value_resolver(
  pkg : String,
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  let _ = budget
  if pkg != "list" {
    return None
  }
  match member_name {
    "Ascending" => Some(w12_list_order_struct("_list.Ascending"))
    "Descending" => Some(w12_list_order_struct("_list.Descending"))
    "Comparer" => Some(w12_list_comparer_struct())
    _ => None
  }
}

///|
fn w12_eval_config(
  tags~ : Map[String, String?] = Map([]),
  package_deps~ : Array[@eval.PackageUnit] = [],
  limits~ : @eval.EvalLimits = @eval.EvalLimits::default(),
) -> @eval.EvalConfig {
  @eval.EvalConfig::new(
    limits~,
    pkg_resolver=w12_mock_list_pkg_resolver,
    pkg_value_resolver=w12_mock_list_value_resolver,
    package_deps~,
    tags~,
  )
}

///|
test "should_include_file_for_tags: ignore, position rules, boolean grammar, and errors" {
  // @ignore() before package / import / first decl excludes file
  let ign_pkg = w12_parse_file(
    (
      #|@ignore()
      #|package p
      #|a: 1
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(ign_pkg, Map([])), Ok(false))

  let ign_arg = w12_parse_file(
    (
      #|@ignore(reason)
      #|import "strings"
      #|a: 1
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(ign_arg, Map([])), Ok(false))

  let ign_leading = w12_parse_file(
    (
      #|@ignore()
      #|a: 1
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(ign_leading, Map([])), Ok(false))

  // @ignore() overrides invalid @if(...) in the same file (matching cue.exe)
  let ign_with_bad_if = w12_parse_file(
    (
      #|@ignore()
      #|@if(env=prod)
      #|a: 1
    ),
  )
  assert_eq(
    @eval.should_include_file_for_tags(ign_with_bad_if, Map([])),
    Ok(false),
  )

  // @ignore() AFTER package, import, or first non-attribute decl is NOT a build attribute
  let after_pkg = w12_parse_file(
    (
      #|package p
      #|@ignore()
      #|a: 1
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(after_pkg, Map([])), Ok(true))

  let after_imp = w12_parse_file(
    (
      #|import "strings"
      #|@ignore()
      #|a: 1
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(after_imp, Map([])), Ok(true))

  let after_decl = w12_parse_file(
    (
      #|a: 1
      #|@ignore()
      #|b: 2
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(after_decl, Map([])), Ok(true))

  // @if(prod) requires boolean -t prod (Some(None)), NOT -t prod=1 (Some(Some("1")))
  let if_prod = w12_parse_file(
    (
      #|@if(prod)
      #|package p
      #|a: 1
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(if_prod, Map([])), Ok(false))
  assert_eq(
    @eval.should_include_file_for_tags(if_prod, Map([("prod", Some("1"))])),
    Ok(false),
  )
  assert_eq(
    @eval.should_include_file_for_tags(if_prod, Map([("prod", None)])),
    Ok(true),
  )

  // Boolean precedence and grouping: a || b && !c
  let if_bool = w12_parse_file(
    (
      #|@if(a || b && !c)
      #|x: 1
    ),
  )
  assert_eq(@eval.should_include_file_for_tags(if_bool, Map([])), Ok(false))
  assert_eq(
    @eval.should_include_file_for_tags(if_bool, Map([("a", None), ("c", None)])),
    Ok(true),
  )
  assert_eq(
    @eval.should_include_file_for_tags(if_bool, Map([("b", None)])),
    Ok(true),
  )
  assert_eq(
    @eval.should_include_file_for_tags(if_bool, Map([("b", None), ("c", None)])),
    Ok(false),
  )

  let if_parens = w12_parse_file(
    (
      #|@if(!(a_1 || _b2) && c3)
      #|x: 1
    ),
  )
  assert_eq(
    @eval.should_include_file_for_tags(if_parens, Map([("c3", None)])),
    Ok(true),
  )
  assert_eq(
    @eval.should_include_file_for_tags(
      if_parens,
      Map([("a_1", None), ("c3", None)]),
    ),
    Ok(false),
  )

  // Multiple @if attributes -> InvalidArg
  let multi_if = w12_parse_file(
    (
      #|@if(a)
      #|@if(b)
      #|package p
      #|x: 1
    ),
  )
  match @eval.should_include_file_for_tags(multi_if, Map([("a", None)])) {
    Err(e) => assert_eq(e.kind, InvalidArg)
    Ok(_) => fail("expected multiple @if error")
  }

  // Invalid @if(...) bodies -> fail closed with InvalidArg
  let bad_bodies = [
    "", "   ", "env=prod", "a & b", "a | b", "1abc", "a b", "!", "a &&", "a || =",
  ]
  for body in bad_bodies {
    let f = w12_parse_file("@if(\{body})\nx: 1")
    match @eval.should_include_file_for_tags(f, Map([("a", None)])) {
      Err(e) => assert_eq(e.kind, InvalidArg)
      Ok(_) => fail("expected InvalidArg for @if(\{body})")
    }
  }
  let dummy_span : @syntax.Span = {
    start: { offset: 0, line: 1, column: 1, },
    end: { offset: 0, line: 1, column: 1, },
  }
  let unclosed_paren_file : @syntax.File = {
    pre_package_attrs: [{ name: "if", body: "(a", span: dummy_span, }],
    package_clause: Some({ name: "p", span: dummy_span, }),
    imports: [],
    decls: [],
    span: dummy_span,
  }
  match
    @eval.should_include_file_for_tags(unclosed_paren_file, Map([("a", None)])) {
    Err(e) => assert_eq(e.kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg for @if((a)")
  }
  let extra_rparen_file : @syntax.File = {
    pre_package_attrs: [{ name: "if", body: "a)", span: dummy_span, }],
    package_clause: Some({ name: "p", span: dummy_span, }),
    imports: [],
    decls: [],
    span: dummy_span,
  }
  match
    @eval.should_include_file_for_tags(extra_rparen_file, Map([("a", None)])) {
    Err(e) => assert_eq(e.kind, InvalidArg)
    Ok(_) => fail("expected InvalidArg for @if(a))")
  }
}

///|
test "build attributes across eval_file, eval_files, from_files_expr, preload_package_deps, and unify_file" {
  let prod_f = w12_parse_file(
    (
      #|@if(prod)
      #|package cfg
      #|env: "prod" @tag(env_val)
      #|replicas: 3
    ),
  )
  let dev_f = w12_parse_file(
    (
      #|@if(!prod)
      #|package cfg
      #|env: "dev"
      #|replicas: 1
    ),
  )
  let ignored_f = w12_parse_file(
    (
      #|@ignore()
      #|package cfg
      #|broken: 1 & 2
    ),
  )
  let non_build_ignore_f = w12_parse_file(
    (
      #|package cfg
      #|@ignore()
      #|base: "ok"
    ),
  )

  // Single-file excluded -> InvalidArg
  let single_excl = @eval.eval_file_with_config(prod_f, w12_eval_config())
  assert_true(w12_has_err_kind(single_excl, InvalidArg))

  // Single-file included when tag matches, plus @tag rewriting
  let single_incl = @eval.eval_file_with_config(
    prod_f,
    w12_eval_config(tags=Map([("prod", None), ("env_val", Some("prod"))])),
  )
  assert_eq(@eval.collect_errors(single_incl), [])
  assert_eq(w12_field(single_incl, "replicas"), Some(w12_int(3)))

  // Multi-file filtering with empty tags excludes prod_f & ignored_f, keeps dev_f & non_build_ignore_f
  let multi_dev = @eval.eval_files_with_config(
    [prod_f, dev_f, ignored_f, non_build_ignore_f],
    w12_eval_config(),
  )
  assert_eq(@eval.collect_errors(multi_dev), [])
  assert_eq(w12_field(multi_dev, "env"), Some(String("dev")))
  assert_eq(w12_field(multi_dev, "replicas"), Some(w12_int(1)))
  assert_eq(w12_field(multi_dev, "base"), Some(String("ok")))

  // from_files_expr respects build attributes
  let expr_res = @eval.SchemaSession::from_files_expr(
    [prod_f, dev_f, ignored_f],
    w12_parse_expr("replicas"),
    w12_eval_config(tags=Map([("prod", None), ("env_val", Some("prod"))])),
  ).value()
  assert_eq(expr_res, w12_int(3))

  // All files excluded in from_files -> InvalidArg
  let all_excl = @eval.SchemaSession::from_files(
    [prod_f, ignored_f],
    w12_eval_config(),
  ).value()
  assert_true(w12_has_err_kind(all_excl, InvalidArg))

  // preload_package_deps filters dep PackageUnit.files using config.tags
  let dep_prod = w12_parse_file(
    (
      #|@if(v2)
      #|package dep
      #|val: 20
    ),
  )
  let dep_v1 = w12_parse_file(
    (
      #|@if(!v2)
      #|package dep
      #|val: 10
    ),
  )
  let dep_unit : @eval.PackageUnit = {
    import_path: "example.com/dep",
    pkg_name: "dep",
    files: [dep_prod, dep_v1, ignored_f],
  }
  let root_using_dep = w12_parse_file(
    (
      #|import "example.com/dep"
      #|out: dep.val
    ),
  )
  let dep_res_v1 = @eval.eval_file_with_config(
    root_using_dep,
    w12_eval_config(package_deps=[dep_unit]),
  )
  assert_eq(@eval.collect_errors(dep_res_v1), [])
  assert_eq(w12_field(dep_res_v1, "out"), Some(w12_int(10)))

  let dep_res_v2 = @eval.eval_file_with_config(
    root_using_dep,
    w12_eval_config(tags=Map([("v2", None)]), package_deps=[dep_unit]),
  )
  assert_eq(@eval.collect_errors(dep_res_v2), [])
  assert_eq(w12_field(dep_res_v2, "out"), Some(w12_int(20)))

  // unify_file filters excluded data file with tags
  let base_sess = @eval.SchemaSession::from_file(
    w12_parse_file("x: int"),
    w12_eval_config(),
  )
  let data_file = w12_parse_file(
    (
      #|@if(enable)
      #|x: 42
    ),
  )
  let unified_excl = base_sess.unify_file(data_file).value()
  assert_true(w12_has_err_kind(unified_excl, InvalidArg))

  let unified_incl = base_sess
    .unify_file(data_file, tags=Map([("enable", None)]))
    .value()
  assert_eq(@eval.collect_errors(unified_incl), [])
  assert_eq(w12_field(unified_incl, "x"), Some(w12_int(42)))
}

///|
test "list.Sort, list.SortStable, and list.IsSorted: fast-path and custom comparator structs" {
  let src =
    #|import "list"
    #|import ml "list"
    #|let scale = 10
    #|let cmp_let = { x: _, y: _, less: x.k < y.k }
    #|let asc_alias = list.Ascending
    #|fast_asc: list.Sort([3, 1, 2], list.Ascending)
    #|fast_desc: ml.Sort([3, 1, 2], ml.Descending)
    #|fast_alias: list.Sort([2, 1, 3], asc_alias)
    #|fast_sorted: list.IsSorted([1, 2, 3], list.Ascending)
    #|inline_sort: list.Sort(
    #|  [{k: 3, tag: "c"}, {k: 1, tag: "a"}, {k: 2, tag: "b"}],
    #|  {x: _, y: _, less: x.k < y.k},
    #|)
    #|comparer_and: list.Sort(
    #|  [{k: 2}, {k: 1}],
    #|  list.Comparer & {T: {k: int}, x: T, y: T, less: x.k < y.k},
    #|)
    #|let_sort: list.Sort([{k: 2}, {k: 1}], cmp_let)
    #|outer_ref: list.Sort([{k: 2}, {k: 1}], {x: _, y: _, less: x.k * scale < y.k * scale})
    #|stable_tie: list.SortStable(
    #|  [{k: 2, id: 1}, {k: 1, id: 2}, {k: 2, id: 3}, {k: 1, id: 4}],
    #|  {x: _, y: _, less: x.k < y.k},
    #|)
    #|comp_tiebreak: list.Sort(
    #|  [{k: 1, n: "b"}, {k: 1, n: "a"}, {k: 0, n: "z"}],
    #|  {
    #|    x: _
    #|    y: _
    #|    if x.k != y.k { less: x.k < y.k }
    #|    if x.k == y.k { less: x.n < y.n }
    #|  },
    #|)
    #|empty_ok: list.Sort([], {x: _, y: _, less: x < y})
    #|one_ok: list.Sort([7], {x: _, y: _, less: x < y})
    #|is_sorted_t: list.IsSorted([{k: 1}, {k: 2}, {k: 2}], {x: _, y: _, less: x.k < y.k})
    #|is_sorted_f: list.IsSorted([{k: 1}, {k: 3}, {k: 2}], {x: _, y: _, less: x.k < y.k})
    #|is_sorted_irref: list.IsSorted([2, 2], {x: _, y: _, less: x <= y})
    #|is_sorted_one: list.IsSorted([9], {x: _, y: _, less: x < y})
  let val = @eval.eval_file_with_config(w12_parse_file(src), w12_eval_config())
  assert_eq(@eval.collect_errors(val), [])
  assert_eq(
    w12_field(val, "fast_asc"),
    Some(List({ elems: [w12_int(1), w12_int(2), w12_int(3)], tail: None, })),
  )
  assert_eq(
    w12_field(val, "fast_desc"),
    Some(List({ elems: [w12_int(3), w12_int(2), w12_int(1)], tail: None, })),
  )
  assert_eq(
    w12_field(val, "fast_alias"),
    Some(List({ elems: [w12_int(1), w12_int(2), w12_int(3)], tail: None, })),
  )
  assert_eq(w12_field(val, "fast_sorted"), Some(Bool(true)))

  match w12_field(val, "inline_sort") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 3)
      assert_eq(w12_field(l.elems[0], "k"), Some(w12_int(1)))
      assert_eq(w12_field(l.elems[1], "k"), Some(w12_int(2)))
      assert_eq(w12_field(l.elems[2], "k"), Some(w12_int(3)))
    }
    _ => fail("expected inline_sort list")
  }
  match w12_field(val, "comparer_and") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(w12_field(l.elems[0], "k"), Some(w12_int(1)))
      assert_eq(w12_field(l.elems[1], "k"), Some(w12_int(2)))
    }
    _ => fail("expected comparer_and list")
  }
  match w12_field(val, "let_sort") {
    Some(List(l)) => {
      assert_eq(w12_field(l.elems[0], "k"), Some(w12_int(1)))
      assert_eq(w12_field(l.elems[1], "k"), Some(w12_int(2)))
    }
    _ => fail("expected let_sort list")
  }

  // #Def and Selector comparator template resolution
  let clean_def_src =
    #|import "list"
    #|#ConstAsc: { x: { age: int }, y: { age: int }, less: true }
    #|let helpers = {
    #|  let factor = -1
    #|  cmp: { x: { k: int }, y: { k: int }, less: x.k * factor < y.k * factor }
    #|}
    #|def_sort: list.Sort([{age: 30, name: "a"}, {age: 20, name: "b"}], #ConstAsc)
    #|sel_sort: list.Sort([{k: 1}, {k: 3}, {k: 2}], helpers.cmp)
  let clean_ds = @eval.eval_file_with_config(
    w12_parse_file(clean_def_src),
    w12_eval_config(),
  )
  assert_eq(@eval.collect_errors(clean_ds), [])
  match w12_field(clean_ds, "def_sort") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(w12_field(l.elems[0], "age"), Some(w12_int(20)))
      assert_eq(w12_field(l.elems[0], "name"), Some(String("b")))
      assert_eq(w12_field(l.elems[1], "age"), Some(w12_int(30)))
    }
    _ => fail("expected def_sort list")
  }
  match w12_field(clean_ds, "sel_sort") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 3)
      assert_eq(w12_field(l.elems[0], "k"), Some(w12_int(3)))
      assert_eq(w12_field(l.elems[1], "k"), Some(w12_int(2)))
      assert_eq(w12_field(l.elems[2], "k"), Some(w12_int(1)))
    }
    _ => fail("expected sel_sort list")
  }
  let def_bad = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|#ConstAsc: { x: { age: int }, y: { age: int }, less: true }
        #|def_bad: list.Sort([{age: "bad"}, {age: 20}], #ConstAsc)
      ),
    ),
    w12_eval_config(),
  )
  assert_true(w12_has_err_kind(def_bad, TypeConflict))
  match w12_field(val, "outer_ref") {
    Some(List(l)) => {
      assert_eq(w12_field(l.elems[0], "k"), Some(w12_int(1)))
      assert_eq(w12_field(l.elems[1], "k"), Some(w12_int(2)))
    }
    _ => fail("expected outer_ref list")
  }
  match w12_field(val, "stable_tie") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 4)
      assert_eq(w12_field(l.elems[0], "id"), Some(w12_int(2)))
      assert_eq(w12_field(l.elems[1], "id"), Some(w12_int(4)))
      assert_eq(w12_field(l.elems[2], "id"), Some(w12_int(1)))
      assert_eq(w12_field(l.elems[3], "id"), Some(w12_int(3)))
    }
    _ => fail("expected stable_tie list")
  }
  match w12_field(val, "comp_tiebreak") {
    Some(List(l)) => {
      assert_eq(w12_field(l.elems[0], "n"), Some(String("z")))
      assert_eq(w12_field(l.elems[1], "n"), Some(String("a")))
      assert_eq(w12_field(l.elems[2], "n"), Some(String("b")))
    }
    _ => fail("expected comp_tiebreak list")
  }
  assert_eq(w12_field(val, "empty_ok"), Some(List({ elems: [], tail: None, })))
  assert_eq(
    w12_field(val, "one_ok"),
    Some(List({ elems: [w12_int(7)], tail: None, })),
  )
  assert_eq(w12_field(val, "is_sorted_t"), Some(Bool(true)))
  assert_eq(w12_field(val, "is_sorted_f"), Some(Bool(false)))
  assert_eq(w12_field(val, "is_sorted_irref"), Some(Bool(false)))
  assert_eq(w12_field(val, "is_sorted_one"), Some(Bool(true)))
}

///|
test "custom list comparator fail-closed error cases and budget limit" {
  let cfg = w12_eval_config()

  // Type constraint violation on x / y
  let type_mismatch = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort(["b", "a"], {x: int, y: int, less: x < y})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(type_mismatch, TypeConflict))

  let issorted_mismatch = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.IsSorted([1, "a"], {x: int, y: int, less: x < y})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(issorted_mismatch, TypeConflict))

  // Missing less (both non-empty and empty list) -> InvalidArg
  let missing_less = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort([2, 1], {x: _, y: _})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(missing_less, InvalidArg))

  let empty_missing_less = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort([], {x: _, y: _})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(empty_missing_less, InvalidArg))

  // Forged hidden-like order struct rejected fail-closed with InvalidArg
  let forged = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort([2, 1], {"_list.Ascending": null})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(forged, InvalidArg))

  // Non-bool less -> TypeConflict
  let non_bool_less = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort([2, 1], {x: _, y: _, less: 123})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(non_bool_less, TypeConflict))

  // Non-struct comparator -> InvalidArg
  let non_struct_cmp = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort([2, 1], 42)
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(non_struct_cmp, InvalidArg))

  // Open list -> Incomplete
  let open_list = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort([1, ...], {x: _, y: _, less: x < y})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(open_list, Incomplete))

  // Non-list -> InvalidArg
  let non_list = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort(42, {x: _, y: _, less: x < y})
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(non_list, InvalidArg))

  // Budget exhaustion -> ResourceLimit
  let tight_cfg = w12_eval_config(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 40,
  })
  let budget_res = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|res: list.Sort([5, 4, 3, 2, 1, 0], {x: _, y: _, less: x < y})
      ),
    ),
    tight_cfg,
  )
  assert_true(w12_has_err_kind(budget_res, ResourceLimit))
}

///|
test "top-level #Def comparator with incomplete less succeeds while real #Def conflicts and concrete uses fail" {
  let cfg = w12_eval_config()

  let ok_val = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|#Desc: list.Comparer & {T: int, x: T, y: T, less: x > y}
        #|desc_nums: list.Sort([3, 1, 4, 1, 5], #Desc)
        #|is_desc: list.IsSorted(desc_nums, #Desc)
      ),
    ),
    cfg,
  )
  assert_eq(@eval.collect_errors(ok_val), [])
  assert_eq(
    w12_field(ok_val, "desc_nums"),
    Some(
      List({
        elems: [w12_int(5), w12_int(4), w12_int(3), w12_int(1), w12_int(1)],
        tail: None,
      }),
    ),
  )
  assert_eq(w12_field(ok_val, "is_desc"), Some(Bool(true)))

  let bad_def = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|#BadDef: { x: 1 & 2 }
        #|ok: 1
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(bad_def, ValueConflict))

  let bad_use = @eval.eval_file_with_config(
    w12_parse_file(
      (
        #|import "list"
        #|#Desc: list.Comparer & {T: int, x: T, y: T, less: x > y}
        #|bad_use: #Desc
      ),
    ),
    cfg,
  )
  assert_true(w12_has_err_kind(bad_use, Incomplete))
}
