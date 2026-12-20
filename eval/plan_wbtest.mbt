///|
test "plan static lexical bindings exclude quoted/embed/generated fields" {
  let src =
    #|"quoted": 1
    #|{ embed_f: 2 }
    #|if true { gen: 3 }
    #|bad_q: quoted
    #|bad_e: embed_f
    #|bad_g: gen
  let file = @syntax.parse_file(src).unwrap()
  let out = eval_files_with_config([file], EvalConfig::default())
  assert_true(out.is_bottom())
  let errs = collect_errors(out)
  let mut found_q = false
  let mut found_e = false
  let mut found_g = false
  for err in errs {
    assert_eq(err.kind, UndefinedRef)
    if err.path == ["bad_q"] {
      found_q = true
    }
    if err.path == ["bad_e"] {
      found_e = true
    }
    if err.path == ["bad_g"] {
      found_g = true
    }
  }
  assert_true(found_q && found_e && found_g)
}

///|
test "plan field keys normalize regular fields and scope hidden identity" {
  let k1 = FieldKey::new(Hidden, "_x", 1)
  let k2 = FieldKey::new(Hidden, "_x", 2)
  assert_true(k1.kind == Hidden && k1.name == "_x" && k1.owner_pkg == 1)
  assert_true(k2.kind == Hidden && k2.name == "_x" && k2.owner_pkg == 2)
  let r1 = FieldKey::new(Regular, "x", 1)
  let r2 = FieldKey::new(Regular, "x", 2)
  assert_true(r1.owner_pkg == 0 && r2.owner_pkg == 0)
  let d1 = FieldKey::new(HiddenDef, "#D", 1)
  let d2 = FieldKey::new(HiddenDef, "#D", 2)
  assert_true(d1.owner_pkg == 1 && d2.owner_pkg == 2)
}

///|
fn plan_test_field(v : Value, name : String) -> Value? {
  match v {
    Struct(s) =>
      match find_field_index(s.fields, Regular, name) {
        Some(i) => Some(s.fields[i].value)
        None => None
      }
    _ => None
  }
}

///|
test "plan B7 schema session uses plans for validate/select_def/unify_expr" {
  let sf = @syntax.parse_file("#D: {\n  x: int\n  y: x + 1\n}\n").unwrap()
  let validated = match
    SchemaSession::from_file(sf, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(errs) => fail("validate failed: \{errs.length()}")
  }
  let def_sess = match validated.select_def("#D", Def) {
    Ok(s) => s
    Err(errs) => fail("select_def failed: \{errs.length()}")
  }
  let data = @syntax.parse_expr("{ x: 2 }").unwrap()
  let concrete = def_sess.unify_expr(data).resolve_for_concrete()
  assert_eq(plan_test_field(concrete, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(concrete, "y"), Some(Int(3N)))

  let root_sf = @syntax.parse_file("x: int\ny: x + 1\n").unwrap()
  let root_sess = match
    SchemaSession::from_file(root_sf, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(errs) => fail("root validate failed: \{errs.length()}")
  }
  let root_concrete = root_sess.unify_expr(data).resolve_for_concrete()
  assert_eq(plan_test_field(root_concrete, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(root_concrete, "y"), Some(Int(3N)))

  let dep_file = @syntax.parse_file("#D: {\n  x: int\n  y: x + 1\n}\n").unwrap()
  let root_pkg_file = @syntax.parse_file(
    (
      #|package app
      #|import "example.com/dep"
      #|u: dep.#D & { x: 2 }
    ),
  ).unwrap()
  let cfg = EvalConfig::new(package_deps=[
    { import_path: "example.com/dep", pkg_name: "dep", files: [dep_file], },
  ])
  let pkg_val = eval_files_with_config([root_pkg_file], cfg)
  match plan_test_field(pkg_val, "u") {
    Some(uv) => {
      assert_eq(plan_test_field(uv, "x"), Some(Int(2N)))
      assert_eq(plan_test_field(uv, "y"), Some(Int(3N)))
    }
    None => fail("missing u")
  }
}

///|
test "plan imported definition preserves source package id" {
  let dep_file = @syntax.parse_file("#D: {\n  _x: 1\n  x: int\n}\n").unwrap()
  let root_file = @syntax.parse_file(
    (
      #|package app
      #|import "example.com/dep"
      #|u: dep.#D & { x: 2 }
    ),
  ).unwrap()
  let cfg = EvalConfig::new(package_deps=[
    { import_path: "example.com/dep", pkg_name: "dep", files: [dep_file], },
  ])
  let ev = Evaluator::new_with_config(cfg)
  match ev.preload_package_deps(cfg.package_deps, cfg.tags) {
    Ok(_) => ()
    Err(_) => fail("preload failed")
  }
  let root_scope = ev.new_scope(None)
  match ev.register_file_imports(root_scope, root_file) {
    Ok(_) => ()
    Err(_) => fail("imports failed")
  }
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(
    root_scope,
    root_scope,
    root_file.decls,
    scoped,
    true,
    cursor,
  )
  let u_fg = find_field_group(root_scope, Regular, "u").unwrap()
  let pid = match ev.plan_term_for_expr(root_scope, u_fg.entries[0].expr) {
    Ok(Some(pid)) => pid
    _ => fail("expected plan for cross-package expression")
  }
  let participants : Array[Int32] = []
  let closed_sets : Array[Array[String]] = []
  match ev.collect_plan_parts(pid, participants, closed_sets) {
    Ok(_) => ()
    Err(_) => fail("collect_plan_parts failed")
  }
  let mut imported_pkg_seen = false
  let mut local_pkg_seen = false
  for p in participants {
    match ev.plan_nodes[p] {
      PStruct(node) =>
        if node.owner_pkg_id == 1 {
          imported_pkg_seen = true
        } else if node.owner_pkg_id == 0 {
          local_pkg_seen = true
        }
      _ => ()
    }
  }
  assert_true(imported_pkg_seen)
  assert_true(local_pkg_seen)
}

///|
test "schema session select_def follows derived plan scope" {
  let sf = @syntax.parse_file("#A: {\n  #B: {x: 1}\n}\n#B: {x: 2}\n").unwrap()
  let root = match
    SchemaSession::from_file(sf, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(_) => fail("validate failed")
  }
  let sel_a = match root.select_def("#A", Def) {
    Ok(s) => s
    Err(_) => fail("select A failed")
  }
  let inner_b = match sel_a.select_def("#B", Def) {
    Ok(s) => s
    Err(_) => fail("select inner B failed")
  }
  assert_eq(plan_test_field(inner_b.value(), "x"), Some(Int(1N)))
  let outer_b = match root.select_def("#B", Def) {
    Ok(s) => s
    Err(_) => fail("select outer B failed")
  }
  assert_eq(plan_test_field(outer_b.value(), "x"), Some(Int(2N)))

  let nested_only = @syntax.parse_file("#A: {\n  #B: {x: 3}\n}\n").unwrap()
  let root2 = match
    SchemaSession::from_file(nested_only, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(_) => fail("validate2 failed")
  }
  let a2 = match root2.select_def("#A", Def) {
    Ok(s) => s
    Err(_) => fail("select A2 failed")
  }
  let b2 = match a2.select_def("#B", Def) {
    Ok(s) => s
    Err(_) => fail("select B2 failed")
  }
  assert_eq(plan_test_field(b2.value(), "x"), Some(Int(3N)))
}

///|
test "schema session select_def combines duplicate definitions across conjunction" {
  let root_sf = @syntax.parse_file("#D: {x: 1}\n").unwrap()
  let root = match
    SchemaSession::from_file(root_sf, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(_) => fail("validate root failed")
  }
  let data = @syntax.parse_expr("{#D: {y: 2}}").unwrap()
  let merged = root.unify_expr(data)
  let d = match merged.select_def("#D", Def) {
    Ok(s) => s
    Err(_) => fail("select merged D failed")
  }
  assert_eq(plan_test_field(d.value(), "x"), Some(Int(1N)))
  assert_eq(plan_test_field(d.value(), "y"), Some(Int(2N)))

  let merged_file = root.unify_file(@syntax.parse_file("#D: {z: 3}\n").unwrap())
  let dz = match merged_file.select_def("#D", Def) {
    Ok(s) => s
    Err(_) => fail("select merged file D failed")
  }
  assert_eq(plan_test_field(dz.value(), "x"), Some(Int(1N)))
  assert_eq(plan_test_field(dz.value(), "z"), Some(Int(3N)))

  // Original session remains unchanged and still selects only its own #D.
  let original_d = match root.select_def("#D", Def) {
    Ok(s) => s
    Err(_) => fail("select original D failed")
  }
  assert_eq(plan_test_field(original_d.value(), "x"), Some(Int(1N)))
  assert_eq(plan_test_field(original_d.value(), "y"), None)
}

///|
test "plan construction and static checks honor eval budget and depth" {
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 2, }
  let ev = Evaluator::new_with_config(EvalConfig::new(limits=low_steps))
  let scope = ev.new_scope(None)
  let expr = @syntax.parse_expr("{ a: 1 } & { b: 2 } & { c: 3 }").unwrap()
  match ev.plan_term_for_expr(scope, expr) {
    Err(v) => {
      assert_true(v.is_bottom())
      assert_eq(v.errors()[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit while planning")
  }

  let zero_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 0, }
  let ev_static = Evaluator::new_with_config(EvalConfig::new(limits=zero_steps))
  let file = @syntax.parse_file("x: { a: 1, b: 2 }\n").unwrap()
  let scope_static = ev_static.new_scope(None)
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(
    scope_static,
    scope_static,
    file.decls,
    scoped,
    true,
    cursor,
  )
  let static_errs = static_check_scope_for_decls(
    scope_static,
    file.decls,
    ev_static.budget,
  )
  assert_true(static_errs.length() > 0)
  assert_eq(static_errs[0].kind, ResourceLimit)

  let low_depth : EvalLimits = { ..EvalLimits::default(), max_depth: 2, }
  let ev_depth = Evaluator::new_with_config(EvalConfig::new(limits=low_depth))
  let file_depth = @syntax.parse_file("x: 1 + (2 + 3)\n").unwrap()
  let scope_depth = ev_depth.new_scope(None)
  let scoped_d : Array[ScopedDecl] = []
  let cursor_d : Ref[Int32] = { val: 0, }
  register_decls_scoped(
    scope_depth,
    scope_depth,
    file_depth.decls,
    scoped_d,
    true,
    cursor_d,
  )
  let depth_errs = static_check_scope_for_decls(
    scope_depth,
    file_depth.decls,
    ev_depth.budget,
  )
  assert_true(depth_errs.length() > 0)
  assert_eq(depth_errs[0].kind, ResourceLimit)
}

///|
test "plan cache reuses shared definition plans and handles long And chains" {
  let sb = StringBuilder()
  sb.write_string("#Base: { a: 1 }\nx: #Base")
  for _ in 0..<80 {
    sb.write_string(" & #Base")
  }
  sb.write_string("\n")
  let file = @syntax.parse_file(sb.to_string()).unwrap()
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(scope, scope, file.decls, scoped, true, cursor)
  let x_fg = find_field_group(scope, Regular, "x").unwrap()
  let pid = match ev.plan_term_for_expr(scope, x_fg.entries[0].expr) {
    Ok(Some(pid)) => pid
    _ => fail("expected shared plan")
  }
  assert_true(ev.plan_nodes.length() <= 4)
  let materialized = ev.materialize_plan(pid)
  assert_eq(plan_test_field(materialized, "a"), Some(Int(1N)))

  let sb2 = StringBuilder()
  for i in 0..<100 {
    if i > 0 {
      sb2.write_string(" & ")
    }
    sb2.write_string("{f\{i}: \{i}}")
  }
  let long_expr = match @syntax.parse_expr(sb2.to_string()) {
    Ok(e) => e
    Err(err) => fail("parse long chain: \{err.message()}")
  }
  let scope2 = ev.new_scope(None)
  let long_pid = match ev.plan_term_for_expr(scope2, long_expr) {
    Ok(Some(pid)) => pid
    _ => fail("expected long chain plan")
  }
  let long_val = ev.materialize_plan(long_pid)
  match long_val {
    Struct(s) => assert_eq(s.fields.length(), 100)
    _ => fail("expected struct for long chain")
  }
}

///|
test "plan_regular_names bounds layered shared DAG and respects closure" {
  let leaf_node : StructPlanNode = {
    decls: [],
    parent_scope: None,
    owner_pkg_id: 0,
    regular_fields: ["a", "b"],
    static_errors: [],
  }
  let ev = Evaluator::new_with_config(EvalConfig::default())
  ev.plan_nodes.push(PStruct(leaf_node))
  ev.plan_nodes.push(PClosed(0, ["c"]))
  let mut prev = 0
  for _ in 0..<40 {
    ev.plan_nodes.push(PConjunction([prev, prev]))
    prev = ev.plan_nodes.length() - 1
  }
  let names = match ev.plan_regular_names(prev) {
    Ok(ns) => ns
    Err(_) => fail("plan_regular_names failed under default budget")
  }
  assert_eq(names, ["a", "b"])
  let closed_names = match ev.plan_regular_names(1) {
    Ok(ns) => ns
    Err(_) => fail("closed plan_regular_names failed")
  }
  assert_eq(closed_names, ["c"])

  let low_limits : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 5, }
  let low = Evaluator::new_with_config(EvalConfig::new(limits=low_limits))
  let low_leaf : StructPlanNode = {
    decls: [],
    parent_scope: None,
    owner_pkg_id: 0,
    regular_fields: ["a", "b"],
    static_errors: [],
  }
  low.plan_nodes.push(PStruct(low_leaf))
  let mut low_prev = 0
  for _ in 0..<40 {
    low.plan_nodes.push(PConjunction([low_prev, low_prev]))
    low_prev = low.plan_nodes.length() - 1
  }
  match low.plan_regular_names(low_prev) {
    Err(v) => {
      assert_true(v.is_bottom())
      assert_eq(v.errors()[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit for layered DAG")
  }
}

///|
test "plan closure intersection uses map membership semantics" {
  let ok = eval_source(
    (
      #|#A: { a: 1 }
      #|#B: { a: 1 }
      #|x: #A & #B
    ),
  )
  assert_false(ok.is_bottom())
  let xv = plan_test_field(ok, "x").unwrap()
  assert_eq(plan_test_field(xv, "a"), Some(Int(1N)))

  let disjoint = eval_source(
    (
      #|#A: { a: 1 }
      #|#B: { b: 2 }
      #|x: #A & #B
    ),
  )
  assert_true(disjoint.is_bottom())
  assert_eq(disjoint.errors()[0].kind, FieldNotAllowed)
  assert_eq(disjoint.errors()[0].path, ["x", "a"])

  let extra = eval_source(
    (
      #|#A: { a: 1 }
      #|#B: { a: 1 }
      #|x: #A & #B & { b: 2 }
    ),
  )
  assert_true(extra.is_bottom())
  assert_eq(extra.errors()[0].kind, FieldNotAllowed)
  assert_eq(extra.errors()[0].path, ["x", "b"])
}
