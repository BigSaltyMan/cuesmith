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
        Some(i) =>
          Some(
            resolve_default(
              s.fields[i].value,
              EvalBudget::new(EvalLimits::default()),
            ),
          )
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
  let u_expr = match u_fg.entries[0].payload {
    FieldExpr(expr) => expr
    FieldValue(_, _, _) => fail("unexpected FieldValue entry")
  }
  let pid = match ev.plan_term_for_expr(root_scope, u_expr) {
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
  let x_expr = match x_fg.entries[0].payload {
    FieldExpr(expr) => expr
    FieldValue(_, _, _) => fail("unexpected FieldValue entry")
  }
  let pid = match ev.plan_term_for_expr(scope, x_expr) {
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

///|
test "batch2b list plan conjunction materializes elements and isolates instances" {
  let out = eval_source(
    (
      #|#D: { x: *1 | int, y: x }
      #|xs: [#D, #D] & [{ x: 2 }, { x: 3 }]
      #|zs: [[#D]] & [[{ x: 4 }]]
    ),
  )
  assert_false(out.is_bottom())
  let xs = match plan_test_field(out, "xs") {
    Some(List(l)) => l.elems
    _ => fail("expected xs list")
  }
  assert_eq(xs.length(), 2)
  assert_eq(plan_test_field(xs[0], "x"), Some(Int(2N)))
  assert_eq(plan_test_field(xs[0], "y"), Some(Int(2N)))
  assert_eq(plan_test_field(xs[1], "x"), Some(Int(3N)))
  assert_eq(plan_test_field(xs[1], "y"), Some(Int(3N)))
  let zs = match plan_test_field(out, "zs") {
    Some(List(l)) => l.elems
    _ => fail("expected zs list")
  }
  let z0 = match zs[0] {
    List(l) => l.elems[0]
    _ => fail("expected nested list")
  }
  assert_eq(plan_test_field(z0, "y"), Some(Int(4N)))

  let assoc = eval_source(
    (
      #|#D: { x: *1 | int, y: x }
      #|xs: [{ x: 2 }] & ([#D] & [{ y: 2 }])
    ),
  )
  assert_false(assoc.is_bottom())
  let axs = match plan_test_field(assoc, "xs") {
    Some(List(l)) => l.elems
    _ => fail("expected assoc xs list")
  }
  assert_eq(plan_test_field(axs[0], "y"), Some(Int(2N)))

  let conflict = eval_source(
    (
      #|#D: { x: *1 | int, y: x }
      #|xs: [#D] & [{ x: 2, y: 3 }]
    ),
  )
  assert_true(conflict.is_bottom())
  assert_eq(conflict.errors()[0].kind, ValueConflict)
}

///|
test "batch2b static embeds preserve lexical scope and closure" {
  let base = eval_source(
    (
      #|#Base: { x: *1 | int, y: x }
      #|#D: { #Base }
      #|u: #D & { x: 2 }
    ),
  )
  assert_false(base.is_bottom())
  let u = plan_test_field(base, "u").unwrap()
  assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(u, "y"), Some(Int(2N)))

  let inline = eval_source(
    (
      #|#D: { x: *1 | int, { y: x, { z: y } } }
      #|u: #D & { x: 2 }
    ),
  )
  assert_false(inline.is_bottom())
  let iu = plan_test_field(inline, "u").unwrap()
  assert_eq(plan_test_field(iu, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(iu, "z"), Some(Int(2N)))

  let quoted = eval_source(
    (
      #|u: {
      #|  x: 3
      #|  a: {
      #|    "x": 1
      #|    y: x
      #|  }
      #|}
    ),
  )
  assert_false(quoted.is_bottom())
  let uq = plan_test_field(quoted, "u").unwrap()
  let aq = plan_test_field(uq, "a").unwrap()
  assert_eq(plan_test_field(aq, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(aq, "y"), Some(Int(3N)))

  let bad_extra = eval_source(
    (
      #|#Base: { x: 1 }
      #|u: { #Base } & { z: 2 }
    ),
  )
  assert_true(bad_extra.is_bottom())
  assert_eq(bad_extra.errors()[0].kind, FieldNotAllowed)
}

///|
test "batch2b direct reference SCC resolves only direct cycles" {
  let basic = eval_source("u: { x: y, y: x } & { x: 2 }\n")
  assert_false(basic.is_bottom())
  let ub = plan_test_field(basic, "u").unwrap()
  assert_eq(plan_test_field(ub, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ub, "y"), Some(Int(2N)))

  let swap = eval_source("u: { x: 2 } & { x: y, y: x }\n")
  assert_false(swap.is_bottom())
  let us = plan_test_field(swap, "u").unwrap()
  assert_eq(plan_test_field(us, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(us, "y"), Some(Int(2N)))

  let defaulted = eval_source("u: { x: y, y: x, x: *1 | int }\n")
  assert_false(defaulted.is_bottom())
  let ud = plan_test_field(defaulted, "u").unwrap()
  assert_eq(plan_test_field(ud, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(ud, "y"), Some(Int(1N)))

  let conflict = eval_source("u: { x: y, y: x } & { x: 2, y: 3 }\n")
  assert_true(conflict.is_bottom())
  assert_eq(conflict.errors()[0].kind, ValueConflict)

  let plus1 = eval_source("u: { x: y, y: x + 1 } & { x: 2 }\n")
  assert_true(plus1.is_bottom())
  assert_eq(plus1.errors()[0].kind, ValueConflict)

  let one_way = eval_source("u: { x: y, y: 2 }\n")
  assert_false(one_way.is_bottom())
  let uo = plan_test_field(one_way, "u").unwrap()
  assert_eq(plan_test_field(uo, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(uo, "y"), Some(Int(2N)))

  let rich = eval_source(
    (
      #|u: {
      #|  let k = x
      #|  x: y
      #|  y: x
      #|  obj: { n: x }
      #|  xs: [y, x + 1]
      #|  z: k
      #|} & { x: 2 }
    ),
  )
  assert_false(rich.is_bottom())
  let ur = plan_test_field(rich, "u").unwrap()
  assert_eq(plan_test_field(ur, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ur, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(ur, "z"), Some(Int(2N)))
  let obj = plan_test_field(ur, "obj").unwrap()
  assert_eq(plan_test_field(obj, "n"), Some(Int(2N)))
  let xs = match plan_test_field(ur, "xs") {
    Some(List(l)) => l.elems
    _ => fail("expected rich xs")
  }
  assert_eq(xs, [Int(2N), Int(3N)])
}

///|
test "batch2b scc multi-instance and schema session isolation" {
  let multi = eval_source(
    (
      #|#D: { x: y, y: x }
      #|a: #D & { x: 2 }
      #|b: #D & { x: 3 }
    ),
  )
  assert_false(multi.is_bottom())
  let ma = plan_test_field(multi, "a").unwrap()
  let mb = plan_test_field(multi, "b").unwrap()
  assert_eq(plan_test_field(ma, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ma, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(mb, "x"), Some(Int(3N)))
  assert_eq(plan_test_field(mb, "y"), Some(Int(3N)))

  let sf = @syntax.parse_file("#D: { x: y, y: x }\n").unwrap()
  let root = match
    SchemaSession::from_file(sf, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(_) => fail("scc root validate failed")
  }
  let def = match root.select_def("#D", Def) {
    Ok(s) => s
    Err(_) => fail("scc select_def failed")
  }
  let d2 = def
    .unify_expr(@syntax.parse_expr("{ x: 2 }").unwrap())
    .resolve_for_concrete()
  let u2 = plan_test_field(d2, "x")
  assert_eq(u2, Some(Int(2N)))
  let d3 = def
    .unify_expr(@syntax.parse_expr("{ x: 3 }").unwrap())
    .resolve_for_concrete()
  assert_eq(plan_test_field(d3, "x"), Some(Int(3N)))
  assert_eq(plan_test_field(d3, "y"), Some(Int(3N)))
}

///|
test "batch2b list and scc plans fail closed under tiny budget" {
  let tiny : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let list_v = eval_source(
    (
      #|#D: { x: *1 | int, y: x }
      #|xs: [#D] & [{ x: 2 }]
    ),
    limits=tiny,
  )
  assert_true(list_v.is_bottom())
  assert_eq(list_v.errors()[0].kind, ResourceLimit)
  let scc_v = eval_source("u: { x: y, y: x } & { x: 2 }\n", limits=tiny)
  assert_true(scc_v.is_bottom())
  assert_eq(scc_v.errors()[0].kind, ResourceLimit)
}

///|
test "batch2b morphisms keep scc and list instances isolated" {
  let cycle_swap = eval_source("u: { z: x, x: y, y: z } & { z: 2 }\n")
  assert_false(cycle_swap.is_bottom())
  let uc = plan_test_field(cycle_swap, "u").unwrap()
  assert_eq(plan_test_field(uc, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(uc, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(uc, "z"), Some(Int(2N)))

  let cycle_default = eval_source("u: { x: y, y: z, z: x, y: *1 | int }\n")
  assert_false(cycle_default.is_bottom())
  let ud = plan_test_field(cycle_default, "u").unwrap()
  assert_eq(plan_test_field(ud, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(ud, "y"), Some(Int(1N)))
  assert_eq(plan_test_field(ud, "z"), Some(Int(1N)))

  let list_scc = eval_source("xs: [{ x: y, y: x }] & [{ x: 2 }]\n")
  assert_false(list_scc.is_bottom())
  let xs = match plan_test_field(list_scc, "xs") {
    Some(List(l)) => l.elems
    _ => fail("expected list scc")
  }
  assert_eq(plan_test_field(xs[0], "x"), Some(Int(2N)))
  assert_eq(plan_test_field(xs[0], "y"), Some(Int(2N)))

  let nested_scc = eval_source(
    "u: { inner: { x: y, y: x } } & { inner: { x: 2 } }\n",
  )
  assert_false(nested_scc.is_bottom())
  let un = plan_test_field(nested_scc, "u").unwrap()
  let inner = plan_test_field(un, "inner").unwrap()
  assert_eq(plan_test_field(inner, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(inner, "y"), Some(Int(2N)))

  let embed_scc = eval_source(
    (
      #|#Base: { x: y, y: x }
      #|#D: { #Base }
      #|u: #D & { x: 2 }
    ),
  )
  assert_false(embed_scc.is_bottom())
  let ue = plan_test_field(embed_scc, "u").unwrap()
  assert_eq(plan_test_field(ue, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ue, "y"), Some(Int(2N)))

  let local_extra = eval_source(
    (
      #|#Base: { x: 1 }
      #|u: { #Base, z: 2 }
    ),
  )
  assert_false(local_extra.is_bottom())
  let ul = plan_test_field(local_extra, "u").unwrap()
  assert_eq(plan_test_field(ul, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(ul, "z"), Some(Int(2N)))
}

///|
test "batch2b r1 b18 read-only reference copies constraints without backwrite" {
  let both = eval_source("u: {a: {x: *1 | int, y: x}, b: a} & {a: {x: 2}}\n")
  assert_false(both.is_bottom())
  let ub = plan_test_field(both, "u").unwrap()
  let a = plan_test_field(ub, "a").unwrap()
  let b = plan_test_field(ub, "b").unwrap()
  assert_eq(plan_test_field(a, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(a, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(b, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(b, "y"), Some(Int(2N)))

  let b_only = eval_source("u: {a: {x: *1 | int, y: x}, b: a} & {b: {x: 2}}\n")
  assert_false(b_only.is_bottom())
  let ubo = plan_test_field(b_only, "u").unwrap()
  let ab = plan_test_field(ubo, "a").unwrap()
  let bb = plan_test_field(ubo, "b").unwrap()
  assert_eq(plan_test_field(ab, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(ab, "y"), Some(Int(1N)))
  assert_eq(plan_test_field(bb, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bb, "y"), Some(Int(2N)))

  let conflict_b = eval_source(
    "u: {a: {x: *1 | int, y: x}, b: a} & {b: {x: 2, y: 1}}\n",
  )
  assert_true(conflict_b.is_bottom())
  assert_eq(conflict_b.errors()[0].kind, ValueConflict)
  let conflict_a = eval_source(
    "u: {a: {x: *1 | int, y: x}, b: a} & {a: {x: 2, y: 1}}\n",
  )
  assert_true(conflict_a.is_bottom())
  assert_eq(conflict_a.errors()[0].kind, ValueConflict)
}

///|
test "batch2b r1 b19 mixed scalar lists and list definitions" {
  let mixed = eval_source("u: [{x: *1 | int, y: x}, 0] & [{x: 2}, 0]\n")
  assert_false(mixed.is_bottom())
  let u = plan_test_field(mixed, "u").unwrap()
  let xs = match u {
    List(l) => l.elems
    _ => fail("expected mixed list")
  }
  assert_eq(xs.length(), 2)
  assert_eq(plan_test_field(xs[0], "x"), Some(Int(2N)))
  assert_eq(plan_test_field(xs[0], "y"), Some(Int(2N)))
  assert_eq(xs[1], Int(0N))

  let def_list = eval_source("#L: [{x: *1 | int, y: x}]\nu: #L & [{x: 2}]\n")
  assert_false(def_list.is_bottom())
  let ud = plan_test_field(def_list, "u").unwrap()
  let dxs = match ud {
    List(l) => l.elems
    _ => fail("expected def list")
  }
  assert_eq(plan_test_field(dxs[0], "x"), Some(Int(2N)))
  assert_eq(plan_test_field(dxs[0], "y"), Some(Int(2N)))

  let conflict = eval_source(
    "u: [{x: *1 | int, y: x}, 0] & [{x: 2, y: 1}, 0]\n",
  )
  assert_true(conflict.is_bottom())
  assert_eq(conflict.errors()[0].kind, ValueConflict)

  let scalar_conflict = eval_source(
    "u: [{x: *1 | int, y: x}, 0] & [{x: 2}, 1]\n",
  )
  assert_true(scalar_conflict.is_bottom())
  assert_eq(scalar_conflict.errors()[0].kind, ValueConflict)

  let closed = eval_source("#L: [{x: 1}]\nu: #L & [{x: 1, z: 2}]\n")
  assert_true(closed.is_bottom())
  assert_eq(closed.errors()[0].kind, FieldNotAllowed)
}

///|
test "batch2b r1 b20 let and alias bound struct constraints" {
  let let_v = eval_source("let D = {x: *1 | int, y: x}\nu: D & {x: 2}\n")
  assert_false(let_v.is_bottom())
  let lu = plan_test_field(let_v, "u").unwrap()
  assert_eq(plan_test_field(lu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(lu, "y"), Some(Int(2N)))

  let multi = eval_source(
    (
      #|let D = {x: *1 | int, y: x}
      #|a: D & {x: 2}
      #|b: D & {x: 3}
    ),
  )
  assert_false(multi.is_bottom())
  let ma = plan_test_field(multi, "a").unwrap()
  let mb = plan_test_field(multi, "b").unwrap()
  assert_eq(plan_test_field(ma, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(mb, "y"), Some(Int(3N)))

  let alias_v = eval_source(
    (
      #|u: {
      #|  A=a: {x: *1 | int, y: x}
      #|  b: A & {x: 2}
      #|}
    ),
  )
  assert_false(alias_v.is_bottom())
  let au = plan_test_field(alias_v, "u").unwrap()
  let aa = plan_test_field(au, "a").unwrap()
  let ab = plan_test_field(au, "b").unwrap()
  assert_eq(plan_test_field(aa, "y"), Some(Int(1N)))
  assert_eq(plan_test_field(ab, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ab, "y"), Some(Int(2N)))

  let alias_conflict = eval_source(
    (
      #|u: {
      #|  A=a: {x: *1 | int, y: x}
      #|  b: A & {x: 2, y: 1}
      #|}
    ),
  )
  assert_true(alias_conflict.is_bottom())
  assert_eq(alias_conflict.errors()[0].kind, ValueConflict)

  let let_list = eval_source("let L = [{x: *1 | int, y: x}]\nu: L & [{x: 2}]\n")
  assert_false(let_list.is_bottom())
  let llu = plan_test_field(let_list, "u").unwrap()
  let lxs = match llu {
    List(l) => l.elems
    _ => fail("expected let list")
  }
  assert_eq(plan_test_field(lxs[0], "y"), Some(Int(2N)))
}

///|
test "batch2b r1 b21 mixed cycle ordering and support" {
  for
    src in [
      "u: {x: y, y: x + 0} & {x: 2}\n", "u: {y: x + 0, x: y} & {x: 2}\n", "u: {x: 2} & {y: x + 0, x: y}\n",
      "u: {x: y, y: x + 0, x: 2}\n", "u: {x: y, y: x + 0, x: 2} & {}\n", "u: {y: x + 0, x: y, y: 2}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let uu = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(uu, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(uu, "y"), Some(Int(2N)))
  }
  let c1 = eval_source("u: {x: y, y: x + 1} & {x: 2}\n")
  assert_true(c1.is_bottom())
  assert_eq(c1.errors()[0].kind, ValueConflict)
  let c2 = eval_source("u: {y: x + 1, x: y} & {x: 2}\n")
  assert_true(c2.is_bottom())
  assert_eq(c2.errors()[0].kind, ValueConflict)
  let c3 = eval_source("u: {x: y, y: x + 0} & {x: 2, y: 3}\n")
  assert_true(c3.is_bottom())
  assert_eq(c3.errors()[0].kind, ValueConflict)
}

///|
test "batch2b r1 b22 prescan, graph, and let chains are budgeted" {
  let wide_sb = StringBuilder()
  wide_sb.write_string("u: {")
  for i in 0..<80 {
    if i > 0 {
      wide_sb.write_string(", ")
    }
    wide_sb.write_string("f\{i}: \{i}")
  }
  wide_sb.write_string("}\n")
  let wide_src = wide_sb.to_string()
  assert_false(eval_source(wide_src).is_bottom())
  let tiny : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 8, }
  let wide_low = eval_source(wide_src, limits=tiny)
  assert_true(wide_low.is_bottom())
  assert_eq(wide_low.errors()[0].kind, ResourceLimit)

  let let_sb = StringBuilder()
  let_sb.write_string("let D0 = {x: *1 | int, y: x}\n")
  for i in 1..<24 {
    let_sb.write_string("let D\{i} = D\{i - 1}\n")
  }
  let_sb.write_string("u: D23 & {x: 2}\n")
  let let_src = let_sb.to_string()
  let let_ok = eval_source(let_src)
  assert_false(let_ok.is_bottom())
  let lu = plan_test_field(let_ok, "u").unwrap()
  assert_eq(plan_test_field(lu, "y"), Some(Int(2N)))
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 20, }
  let let_low = eval_source(let_src, limits=low_steps)
  assert_true(let_low.is_bottom())
  assert_eq(let_low.errors()[0].kind, ResourceLimit)
  let shallow : EvalLimits = { ..EvalLimits::default(), max_depth: 12, }
  let let_depth = eval_source(let_src, limits=shallow)
  assert_true(let_depth.is_bottom())
  assert_eq(let_depth.errors()[0].kind, ResourceLimit)

  let chain_sb = StringBuilder()
  chain_sb.write_string("u: {")
  for i in 0..<24 {
    if i > 0 {
      chain_sb.write_string(", ")
    }
    let next = if i == 23 { 0 } else { i + 1 }
    chain_sb.write_string("x\{i}: x\{next}")
  }
  chain_sb.write_string("} & {x0: 2}\n")
  let chain_src = chain_sb.to_string()
  let chain_ok = eval_source(chain_src)
  assert_false(chain_ok.is_bottom())
  let cu = plan_test_field(chain_ok, "u").unwrap()
  assert_eq(plan_test_field(cu, "x23"), Some(Int(2N)))
  let chain_low = eval_source(chain_src, limits=low_steps)
  assert_true(chain_low.is_bottom())
  assert_eq(chain_low.errors()[0].kind, ResourceLimit)
}

///|
test "batch2b r3 neutral conjunction keeps all constraint sources" {
  let a = "{x: *1 | int, y: x}"
  let b = "{x: 2}"
  for
    src in [
      "u: \{a} & _ & \{b}\n",
      "u: _ & \{a} & \{b}\n",
      "u: \{a} & \{b} & _\n",
      "u: (\{a} & _) & \{b}\n",
      "u: \{a} & (\{b} & _)\n",
      "let D = \{a}\nu: D & _ & \{b}\n",
      "let D = \{a}\nu: _ & D & \{b}\n",
      "u: {x: *1 | int, y: x, x: 2}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    if plan_test_field(u, "x") != Some(Int(2N)) ||
      plan_test_field(u, "y") != Some(Int(2N)) {
      fail("neutral conjunction mismatch: \{src}")
    }
  }
  let alias_ok = eval_source("u: {A=a: \{a}, b: A & _ & \{b}}\n")
  assert_false(alias_ok.is_bottom())
  let au = plan_test_field(alias_ok, "u").unwrap()
  let ab = plan_test_field(au, "b").unwrap()
  assert_eq(plan_test_field(ab, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ab, "y"), Some(Int(2N)))
  let direct_a = eval_source("u: {a: \{a}, b: a} & _ & {a: \{b}}\n")
  assert_false(direct_a.is_bottom())
  let dua = plan_test_field(direct_a, "u").unwrap()
  assert_eq(
    plan_test_field(plan_test_field(dua, "a").unwrap(), "y"),
    Some(Int(2N)),
  )
  assert_eq(
    plan_test_field(plan_test_field(dua, "b").unwrap(), "y"),
    Some(Int(2N)),
  )
  let direct_b = eval_source("u: {a: \{a}, b: a} & _ & {b: \{b}}\n")
  assert_false(direct_b.is_bottom())
  let dub = plan_test_field(direct_b, "u").unwrap()
  let dua2 = plan_test_field(dub, "a").unwrap()
  let dub2 = plan_test_field(dub, "b").unwrap()
  assert_eq(plan_test_field(dua2, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(dua2, "y"), Some(Int(1N)))
  assert_eq(plan_test_field(dub2, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(dub2, "y"), Some(Int(2N)))
  for
    src in [
      "u: \{a} & _ & {x: 2, y: 1}\n",
      "u: _ & \{a} & {x: 2, y: 1}\n",
      "u: \{a} & {x: 2, y: 1} & _\n",
      "u: {A=a: \{a}, b: A & _ & {x: 2, y: 1}}\n",
      "u: {a: \{a}, b: a} & _ & {b: {x: 2, y: 1}}\n",
      "u: {x: *1 | int, y: x, x: 2, y: 1}\n",
    ] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
  let list_conf = eval_source(
    "u: [{x: *1 | int, y: x}, [1]] & [{x: 2, y: 1}, _]\n",
  )
  assert_true(list_conf.is_bottom())
  assert_eq(list_conf.errors()[0].kind, ValueConflict)
}

///|
test "batch2b r3 list positions and cycle scheduler are order independent" {
  for
    src in [
      "u: [{x: *1 | int, y: x}, [1]] & [{x: 2}, _]\n", "u: [{x: 2}, _] & [{x: *1 | int, y: x}, [1]]\n",
      "u: [{x: 2}, [1]] & [{x: *1 | int, y: x}, _]\n", "u: [{x: *1 | int, y: x}, 0] & _ & [{x: 2}, 0]\n",
      "u: _ & [{x: *1 | int, y: x}, 0] & [{x: 2}, 0]\n", "let L = [{x: *1 | int, y: x}, 0]\nu: L & _ & [{x: 2}, 0]\n",
      "#L: [{x: *1 | int, y: x}, 0]\nu: #L & [{x: 2}, _]\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    let xs = match u {
      List(l) => l.elems
      _ => fail("expected list for \{src}")
    }
    if plan_test_field(xs[0], "x") != Some(Int(2N)) ||
      plan_test_field(xs[0], "y") != Some(Int(2N)) {
      fail("list mismatch: \{src}")
    }
  }
  let nested = eval_source(
    "u: [[{x: *1 | int, y: x}, 0], [1]] & [[{x: 2}, _], [1]]\n",
  )
  assert_false(nested.is_bottom())
  let nu = plan_test_field(nested, "u").unwrap()
  let nouter = match nu {
    List(l) => l.elems
    _ => fail("expected nested outer list")
  }
  let ninner = nouter[0]
  let nelem = match ninner {
    List(l) => l.elems
    _ => fail("expected nested inner list")
  }
  assert_eq(plan_test_field(nelem[0], "x"), Some(Int(2N)))
  assert_eq(plan_test_field(nelem[0], "y"), Some(Int(2N)))
  let len_conf = eval_source("u: [{x: 1}] & [{x: 1}, 2]\n")
  assert_true(len_conf.is_bottom())
  assert_eq(len_conf.errors()[0].kind, ValueConflict)
  for
    perm in [
      "{x: y, y: z + 0, z: x + 0}", "{x: y, z: x + 0, y: z + 0}", "{y: z + 0, x: y, z: x + 0}",
      "{y: z + 0, z: x + 0, x: y}", "{z: x + 0, x: y, y: z + 0}", "{z: x + 0, y: z + 0, x: y}",
    ] {
    for suffix in [" & {x: 2}", " & {x: 2} & {}", ""] {
      let body = if suffix == "" {
        perm[:perm.length() - 1] + ", x: 2}"
      } else {
        perm
      }
      let v = eval_source("u: \{body}\{suffix}\n")
      assert_false(v.is_bottom())
      let u = plan_test_field(v, "u").unwrap()
      assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
      assert_eq(plan_test_field(u, "y"), Some(Int(2N)))
      assert_eq(plan_test_field(u, "z"), Some(Int(2N)))
    }
  }
  for
    src in [
      "u: {x: y, y: x + 0} & {x: 2}\n", "u: {y: x + 0, x: y} & {x: 2}\n", "u: {x: 2} & {y: x + 0, x: y}\n",
      "u: {x: y, y: z + 0, z: x + 0, x: 2}\n", "u: {y: z + 0, z: x + 0, x: y, x: 2}\n",
      "u: {y: z + 0, z: x + 0, x: 2, x: y}\n", "u: {x: y + 0, y: x + 0} & {x: 2}\n",
      "u: {y: x + 0, x: y + 0} & {x: 2}\n", "u: {x: 2} & {x: y + 0, y: x + 0}\n",
      "u: {x: y + 0, y: x + 0, x: 2}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u, "y"), Some(Int(2N)))
  }
  for
    src in [
      "u: {x: y + 1, y: x + 0} & {x: 2}\n", "u: {x: y + 0, y: x + 0} & {x: 2, y: 3}\n",
      "u: {x: y, y: z + 0, z: x + 0} & {x: 2, y: 3}\n",
    ] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    if v.errors()[0].kind != ValueConflict {
      fail("conflict kind mismatch: \{src}")
    }
  }
  let self_ext = eval_source("u: {x: x} & {x: 2}\n")
  assert_false(self_ext.is_bottom())
  let self_u = plan_test_field(self_ext, "u").unwrap()
  assert_eq(plan_test_field(self_u, "x"), Some(Int(2N)))
  let leak = eval_source("u: {x: y + 0, y: x + 0, x: 2, z: x}\n")
  assert_false(leak.is_bottom())
  let lu = plan_test_field(leak, "u").unwrap()
  assert_eq(plan_test_field(lu, "z"), Some(Int(2N)))
  let bad_cycle = eval_source("u: {x: y + 0, y: x + 0}\n")
  assert_true(bad_cycle.is_bottom())
  for err in bad_cycle.errors() {
    assert_false(err.message.contains("__CUESMITH_PLAN_PENDING__"))
  }
}

///|
test "batch2b r3 plan classification and expression scans are budgeted" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let leaf : StructPlanNode = {
    decls: [],
    parent_scope: None,
    owner_pkg_id: 0,
    regular_fields: ["a"],
    static_errors: [],
  }
  ev.plan_nodes.push(PStruct(leaf))
  let mut prev = 0
  for _ in 0..<40 {
    ev.plan_nodes.push(PConjunction([prev, prev]))
    prev = ev.plan_nodes.length() - 1
  }
  match ev.plan_is_struct_like(prev) {
    Ok(true) => ()
    _ => fail("expected cached struct-like classification")
  }
  ev.plan_nodes.push(PList([]))
  ev.plan_nodes.push(PConjunction([prev, ev.plan_nodes.length() - 1]))
  let mixed = ev.plan_nodes.length() - 1
  match ev.plan_is_struct_like(mixed) {
    Ok(false) => ()
    _ => fail("expected mixed classification false")
  }
  let low_limits : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 5, }
  let low = Evaluator::new_with_config(EvalConfig::new(limits=low_limits))
  low.plan_nodes.push(PStruct(leaf))
  let mut low_prev = 0
  for _ in 0..<40 {
    low.plan_nodes.push(PConjunction([low_prev, low_prev]))
    low_prev = low.plan_nodes.length() - 1
  }
  match low.plan_is_struct_like(low_prev) {
    Err(v) => {
      assert_true(v.is_bottom())
      assert_eq(v.errors()[0].kind, ResourceLimit)
    }
    Ok(_) => fail("expected ResourceLimit for shared DAG classification")
  }
  let expr = @syntax.parse_expr("1 + (2 + (3 + (4 + (5 + 6))))").unwrap()
  let names : Map[String, Int32] = Map([])
  let out : Array[String] = []
  let low_scan = Evaluator::new_with_config(EvalConfig::new(limits=low_limits))
  match low_scan.collect_expr_ref_names(expr, names, out) {
    Err(v) => assert_eq(v.errors()[0].kind, ResourceLimit)
    Ok(_) => fail("expected expression node scan budget")
  }
}

///|
test "batch2b r3 selector and index recover nested constraint source" {
  let a = "{d: {x: *1 | int, y: x}}"
  for
    src in [
      "a: \{a}\nu: a.d & {x: 2}\n",
      "a: \{a}\nu: a.d & _ & {x: 2}\n",
      "a: [{x: *1 | int, y: x}]\nu: a[0] & {x: 2}\n",
      "a: [{x: *1 | int, y: x}]\nu: a[0] & _ & {x: 2}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    if plan_test_field(u, "x") != Some(Int(2N)) ||
      plan_test_field(u, "y") != Some(Int(2N)) {
      fail("selector/index mismatch: \{src}")
    }
  }
  for
    src in [
      "a: \{a}\nu: a.d & {x: 2, y: 1}\n",
      "a: [{x: *1 | int, y: x}]\nu: a[0] & {x: 2, y: 1}\n",
    ] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
}

///|
test "batch2b unified b23 projection preserves merged constraints" {
  let base = eval_source(
    "base: {d: {a: 1}}\ns: base & {d: {b: 2}}\nu: s.d & {}\nr: s.d\n",
  )
  assert_false(base.is_bottom())
  let bu = plan_test_field(base, "u").unwrap()
  assert_eq(plan_test_field(bu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(bu, "b"), Some(Int(2N)))
  let br = plan_test_field(base, "r").unwrap()
  assert_eq(plan_test_field(br, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(br, "b"), Some(Int(2N)))

  let extended = eval_source(
    "base: {d: {a: 1}}\ns: base & {d: {b: 2}}\nu: s.d & {c: 3}\n",
  )
  assert_false(extended.is_bottom())
  let eu = plan_test_field(extended, "u").unwrap()
  assert_eq(plan_test_field(eu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(eu, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(eu, "c"), Some(Int(3N)))

  let conflict = eval_source(
    "base: {d: {a: 1}}\ns: base & {d: {b: 2}}\nu: s.d & {a: 3}\n",
  )
  assert_true(conflict.is_bottom())
  assert_eq(conflict.errors()[0].kind, ValueConflict)

  let list_v = eval_source(
    "base: [{a: 1}]\ns: base & [{b: 2}]\nu: s[0] & {c: 3}\n",
  )
  assert_false(list_v.is_bottom())
  let lu = plan_test_field(list_v, "u").unwrap()
  assert_eq(plan_test_field(lu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(lu, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(lu, "c"), Some(Int(3N)))

  let list_conflict = eval_source(
    "base: [{a: 1}]\ns: base & [{b: 2}]\nu: s[0] & {a: 3}\n",
  )
  assert_true(list_conflict.is_bottom())
  assert_eq(list_conflict.errors()[0].kind, ValueConflict)

  let embedded = eval_source("s: {d: {a: 1}, {d: {b: 2}}}\nu: s.d & {c: 3}\n")
  assert_false(embedded.is_bottom())
  let emu = plan_test_field(embedded, "u").unwrap()
  assert_eq(plan_test_field(emu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(emu, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(emu, "c"), Some(Int(3N)))

  let nested = eval_source(
    "base: {outer: {d: {a: 1}}}\ns: base & {outer: {d: {b: 2}}}\nu: s.outer.d & {c: 3}\n",
  )
  assert_false(nested.is_bottom())
  let nu = plan_test_field(nested, "u").unwrap()
  assert_eq(plan_test_field(nu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(nu, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(nu, "c"), Some(Int(3N)))

  let dup = eval_source("s: {d: {a: 1}, d: {b: 2}}\nu: s.d & {c: 3}\n")
  assert_false(dup.is_bottom())
  let du = plan_test_field(dup, "u").unwrap()
  assert_eq(plan_test_field(du, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(du, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(du, "c"), Some(Int(3N)))

  let reverse = eval_source(
    "base: {d: {a: 1}}\ns: {d: {b: 2}} & base\nu: s.d & {c: 3}\n",
  )
  assert_false(reverse.is_bottom())
  let ru = plan_test_field(reverse, "u").unwrap()
  assert_eq(plan_test_field(ru, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(ru, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(ru, "c"), Some(Int(3N)))

  let let_v = eval_source(
    "let B = {d: {a: 1}}\ns: B & {d: {b: 2}}\nu: s.d & {c: 3}\n",
  )
  assert_false(let_v.is_bottom())
  let leu = plan_test_field(let_v, "u").unwrap()
  assert_eq(plan_test_field(leu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(leu, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(leu, "c"), Some(Int(3N)))

  let alias_v = eval_source(
    "s: {\n  D=d: {a: 1}\n  d: {b: 2}\n}\nu: s.d & {c: 3}\n",
  )
  assert_false(alias_v.is_bottom())
  let alu = plan_test_field(alias_v, "u").unwrap()
  assert_eq(plan_test_field(alu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(alu, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(alu, "c"), Some(Int(3N)))
}

///|
test "batch2b unified b24 derived instance keeps parent bindings" {
  let src =
    #|s: {x: *1 | int, d: {k: *3 | int, y: x + k}} & {x: 2}
    #|u: s.d & {k: 5}
    #|v: s.d & {k: 7}
    #|
  let v = eval_source(src)
  assert_false(v.is_bottom())
  let s = plan_test_field(v, "s").unwrap()
  let sd = plan_test_field(s, "d").unwrap()
  assert_eq(plan_test_field(s, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(sd, "k"), Some(Int(3N)))
  assert_eq(plan_test_field(sd, "y"), Some(Int(5N)))
  let u = plan_test_field(v, "u").unwrap()
  assert_eq(plan_test_field(u, "k"), Some(Int(5N)))
  assert_eq(plan_test_field(u, "y"), Some(Int(7N)))
  let vv = plan_test_field(v, "v").unwrap()
  assert_eq(plan_test_field(vv, "k"), Some(Int(7N)))
  assert_eq(plan_test_field(vv, "y"), Some(Int(9N)))

  let parent_conflict = eval_source(
    "s: {x: *1 | int, d: {y: x}} & {x: 2}\nu: s.d & {y: 1}\n",
  )
  assert_true(parent_conflict.is_bottom())
  assert_eq(parent_conflict.errors()[0].kind, ValueConflict)

  let nested_conflict = eval_source(
    "s: {\n  x: *1 | int\n  d: {k: *3 | int, y: x + k}\n} & {x: 2}\nu: s.d & {k: 5, y: 8}\n",
  )
  assert_true(nested_conflict.is_bottom())
  assert_eq(nested_conflict.errors()[0].kind, ValueConflict)
}

///|
test "batch2b unified b25 heterogeneous fixed list lengths converge" {
  let safe_limits : EvalLimits = {
    ..EvalLimits::default(),
    max_eval_steps: 120,
  }
  for
    src in [
      "u: [1]\nu: [1, 2]\nu: [1]\n", "u: [1] & [1, 2] & [1]\n", "u: [1, 2] & [1] & [1]\n",
      "u: [1] & [1] & [1, 2]\n", "u: [[1], 2] & [[1]] & [[1], 2]\n",
    ] {
    let v = eval_source(src, limits=safe_limits)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
}

///|
fn Evaluator::collect_expr_ref_names(
  self : Evaluator,
  expr : @syntax.Expr,
  names : Map[String, Int32],
  out : Array[String],
) -> Result[Unit, Value] {
  let stack : Array[@syntax.Expr] = [expr]
  while stack.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let cur = stack.pop().unwrap()
    let before_push = stack.length()
    match cur {
      Null(_)
      | Bool(_, _)
      | Int(_, _)
      | Float(_, _)
      | String(_, _)
      | Bytes(_, _)
      | Bottom(_) => ()
      StringInterp(parts, _) =>
        for part in parts {
          match part {
            Text(_) => ()
            Expr(e) => stack.push(e)
          }
        }
      BytesInterp(parts, _) =>
        for part in parts {
          match part {
            BytesChunk(_) => ()
            Expr(e) => stack.push(e)
          }
        }
      Ident(name, kind, _) =>
        if kind == Regular && names.contains(name) {
          out.push(name)
        }
      Unary(_, inner, _) => stack.push(inner)
      Binary(_, left, right, _) => {
        stack.push(left)
        stack.push(right)
      }
      Struct(decls, _) =>
        for decl in decls {
          match decl {
            Field(_, value, _, _) => stack.push(value)
            Let(_, e, _) => stack.push(e)
            Embed(e, _, _) => stack.push(e)
            Ellipsis(_) | Attribute(_) | Comprehension(_, _, _) => ()
          }
        }
      List(elems, tail, _, _) => {
        for elem in elems {
          match elem {
            Expr(e) => stack.push(e)
            Comprehension(clauses, body, _) => {
              for clause in clauses {
                match clause {
                  For(_, _, source, _) => stack.push(source)
                  If(cond, _) => stack.push(cond)
                  Let(_, value, _) => stack.push(value)
                }
              }
              stack.push(body)
            }
          }
        }
        match tail {
          Some(t) => stack.push(t)
          None => ()
        }
      }
      Selector(target, _, _) => stack.push(target)
      Index(target, index, _) => {
        stack.push(target)
        stack.push(index)
      }
      Slice(target, low, high, _) => {
        stack.push(target)
        match low {
          Some(e) => stack.push(e)
          None => ()
        }
        match high {
          Some(e) => stack.push(e)
          None => ()
        }
      }
      Call(callee, args, _) => {
        stack.push(callee)
        for arg in args {
          stack.push(arg)
        }
      }
      Paren(inner, _) => stack.push(inner)
      Alias(_, inner, _) => stack.push(inner)
    }
    let pushed = stack.length() - before_push
    for _ in 0..<pushed {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
    }
  }
  Ok(())
}

///|
test "batch2b unified b26 string and computable index projections" {
  let literal = eval_source(
    "s: {d: {k: *3 | int, y: k}}\nu: s[\"d\"] & {k: 5}\n",
  )
  assert_false(literal.is_bottom())
  let lu = plan_test_field(literal, "u").unwrap()
  assert_eq(plan_test_field(lu, "k"), Some(Int(5N)))
  assert_eq(plan_test_field(lu, "y"), Some(Int(5N)))
  let literal_empty = eval_source(
    "s: {d: {k: *3 | int, y: k}}\nu: s[\"d\"] & {k: 5, y: 5} & {}\n",
  )
  assert_false(literal_empty.is_bottom())
  let le = plan_test_field(literal_empty, "u").unwrap()
  assert_eq(plan_test_field(le, "k"), Some(Int(5N)))
  assert_eq(plan_test_field(le, "y"), Some(Int(5N)))
  let literal_conflict = eval_source(
    "s: {d: {k: *3 | int, y: k}}\nu: s[\"d\"] & {k: 5, y: 4}\n",
  )
  assert_true(literal_conflict.is_bottom())
  assert_eq(literal_conflict.errors()[0].kind, ValueConflict)

  let computed = eval_source(
    "s: {d: {k: *3 | int, y: k}}\nkey: \"d\"\nu: s[key] & {k: 5}\n",
  )
  assert_false(computed.is_bottom())
  let cu = plan_test_field(computed, "u").unwrap()
  assert_eq(plan_test_field(cu, "k"), Some(Int(5N)))
  assert_eq(plan_test_field(cu, "y"), Some(Int(5N)))
  let computed_conflict = eval_source(
    "s: {d: {k: *3 | int, y: k}}\nkey: \"d\"\nu: s[key] & {k: 5, y: 4}\n",
  )
  assert_true(computed_conflict.is_bottom())
  assert_eq(computed_conflict.errors()[0].kind, ValueConflict)

  let arithmetic = eval_source(
    "xs: [{k: *3 | int, y: k}]\nu: xs[0 + 0] & {k: 5}\n",
  )
  assert_false(arithmetic.is_bottom())
  let au = plan_test_field(arithmetic, "u").unwrap()
  assert_eq(plan_test_field(au, "k"), Some(Int(5N)))
  assert_eq(plan_test_field(au, "y"), Some(Int(5N)))
  let arithmetic_conflict = eval_source(
    "xs: [{k: *3 | int, y: k}]\nu: xs[0 + 0] & {k: 5, y: 4}\n",
  )
  assert_true(arithmetic_conflict.is_bottom())
  assert_eq(arithmetic_conflict.errors()[0].kind, ValueConflict)

  let parent = eval_source(
    "base: {key: *\"d\" | string, d: {k: *3 | int, y: k}, e: {k: *7 | int, y: k}}\ns: base & {key: \"e\"}\nu: s[s.key] & {k: 5}\nr: s[\"d\"]\n",
  )
  assert_false(parent.is_bottom())
  let pu = plan_test_field(parent, "u").unwrap()
  assert_eq(plan_test_field(pu, "k"), Some(Int(5N)))
  assert_eq(plan_test_field(pu, "y"), Some(Int(5N)))
  let pr = plan_test_field(parent, "r").unwrap()
  assert_eq(plan_test_field(pr, "k"), Some(Int(3N)))
  assert_eq(plan_test_field(pr, "y"), Some(Int(3N)))

  let multi = eval_source(
    "xs: [{x: *1 | int, y: x}]\na: xs[0] & {x: 2}\nb: xs[0] & {x: 3}\n",
  )
  assert_false(multi.is_bottom())
  let ma = plan_test_field(multi, "a").unwrap()
  let mb = plan_test_field(multi, "b").unwrap()
  assert_eq(plan_test_field(ma, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ma, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(mb, "x"), Some(Int(3N)))
  assert_eq(plan_test_field(mb, "y"), Some(Int(3N)))
}

///|
test "batch2b unified b27 neutral top inside projection targets" {
  for
    src in [
      "s: {d: {x: *1 | int, y: x}}\nu: (s & _).d & {x: 2}\n", "s: {d: {x: *1 | int, y: x}}\nu: (_ & s).d & {x: 2}\n",
      "s: {d: {x: *1 | int, y: x}}\nu: (s & _ & {}).d & {x: 2}\n", "s: {d: {x: *1 | int, y: x}}\nu: ({} & s & _).d & {x: 2}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u, "y"), Some(Int(2N)))
  }
  for
    src in [
      "s: {d: {x: *1 | int, y: x}}\nu: (s & _).d & {x: 2, y: 1}\n", "s: {d: {x: *1 | int, y: x}}\nu: (_ & s).d & {x: 2, y: 1}\n",
    ] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
  for
    src in [
      "xs: [{x: *1 | int, y: x}]\nu: (xs & _)[0] & {x: 2}\n", "xs: [{x: *1 | int, y: x}]\nu: (_ & xs)[0] & {x: 2}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u, "y"), Some(Int(2N)))
  }
  let list_conflict = eval_source(
    "xs: [{x: *1 | int, y: x}]\nu: (xs & _)[0] & {x: 2, y: 1}\n",
  )
  assert_true(list_conflict.is_bottom())
  assert_eq(list_conflict.errors()[0].kind, ValueConflict)
  let parent = eval_source(
    "s: {x: *1 | int, d: {y: x}} & {x: 2}\nu: (s & _).d & {y: 2}\n",
  )
  assert_false(parent.is_bottom())
  let pu = plan_test_field(parent, "u").unwrap()
  assert_eq(plan_test_field(pu, "y"), Some(Int(2N)))
}

///|
test "batch2b unified b28 projection cache path keys are unambiguous" {
  let special = plan_path_key([
    PlanPathField(FieldKey::new(Regular, "a:0/F:R:b", 0)),
  ])
  let nested = plan_path_key([
    PlanPathField(FieldKey::new(Regular, "a", 0)),
    PlanPathField(FieldKey::new(Regular, "b", 0)),
  ])
  assert_true(special != nested)
  let src =
    #|s: {
    #|  "a:0/F:R:b": 1
    #|  a: {b: 2}
    #|}
    #|
  let forward = eval_source(src + "u: [s[\"a:0/F:R:b\"], s.a.b] & [_, _]\n")
  assert_false(forward.is_bottom())
  match plan_test_field(forward, "u") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(l.elems[0], Int(1N))
      assert_eq(l.elems[1], Int(2N))
    }
    _ => fail("expected u list")
  }
  let reverse = eval_source(src + "u: [s.a.b, s[\"a:0/F:R:b\"]] & [_, _]\n")
  assert_false(reverse.is_bottom())
  match plan_test_field(reverse, "u") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(l.elems[0], Int(2N))
      assert_eq(l.elems[1], Int(1N))
    }
    _ => fail("expected reversed u list")
  }
  for
    conflict_src in [
      src + "u: s[\"a:0/F:R:b\"] & s.a.b\n",
      src + "u: s.a.b & s[\"a:0/F:R:b\"]\n",
    ] {
    let conflict = eval_source(conflict_src)
    assert_true(conflict.is_bottom())
    assert_eq(conflict.errors()[0].kind, ValueConflict)
  }
}

///|
test "batch3a conditions patterns dynamic labels and withdrawal" {
  let pat = eval_source(
    "u: {x: *1 | int, y: x, [=~\"^x$\"]: 2, if y == 2 {z: y + 1}}\n",
  )
  assert_false(pat.is_bottom())
  let pat_u = plan_test_field(pat, "u").unwrap()
  assert_eq(plan_test_field(pat_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(pat_u, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(pat_u, "z"), Some(Int(3N)))

  for
    src in [
      "#D: {x: *1 | int, y: x, if false {q: 1}}\nu: #D & {x: 2}\n", "#D: {x: *1 | int, y: x, [=~\"^never$\"]: int}\nu: #D & {x: 2}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u, "y"), Some(Int(2N)))
  }

  let cond = eval_source(
    "#D: {x: *1 | int, if x > 5 {flag: true}}\nu: #D & {x: 7}\n",
  )
  assert_false(cond.is_bottom())
  let cu = plan_test_field(cond, "u").unwrap()
  assert_eq(plan_test_field(cu, "flag"), Some(Bool(true)))

  let order = eval_source(
    "u: {x: *1 | int, if x == 1 {y: 1}, if true {x: 7}}\n",
  )
  assert_false(order.is_bottom())
  let ou = plan_test_field(order, "u").unwrap()
  assert_eq(plan_test_field(ou, "x"), Some(Int(7N)))
  assert_eq(plan_test_field(ou, "y"), None)

  let dynv = eval_source(
    "#D: {name: *\"k\" | string, \"\\(name)\": 8}\nu: #D & {name: \"b\"}\n",
  )
  assert_false(dynv.is_bottom())
  let du = plan_test_field(dynv, "u").unwrap()
  assert_eq(plan_test_field(du, "b"), Some(Int(8N)))
  assert_eq(plan_test_field(du, "k"), None)

  let withdrawn = eval_source("u: {x: *1 | int, if x == 1 {y: 1}} & {x: 2}\n")
  assert_false(withdrawn.is_bottom())
  let wu = plan_test_field(withdrawn, "u").unwrap()
  assert_eq(plan_test_field(wu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(wu, "y"), None)
}

///|
test "batch3a condition cycles and closure admission" {
  let unsupported = eval_source("u: {x: *1 | int, y: x, if y == 1 {x: 1}}\n")
  assert_true(unsupported.is_bottom())
  assert_eq(unsupported.errors()[0].kind, CycleError)
  let supported = eval_source(
    "u: {x: *1 | int, y: x, if y == 1 {x: 1}} & {x: 1}\n",
  )
  assert_false(supported.is_bottom())
  let su = plan_test_field(supported, "u").unwrap()
  assert_eq(plan_test_field(su, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(su, "y"), Some(Int(1N)))
  let if_true = eval_source(
    "u: {x: *1 | int, if x == 1 {x: 1}, if true {x: 2}}\n",
  )
  assert_false(if_true.is_bottom())
  let iu = plan_test_field(if_true, "u").unwrap()
  assert_eq(plan_test_field(iu, "x"), Some(Int(2N)))

  let closed_override = eval_source(
    "#D: {enabled: *true | bool, if enabled {port: 443}}\nu: #D & {enabled: false, port: 999}\n",
  )
  assert_false(closed_override.is_bottom())
  let cl = plan_test_field(closed_override, "u").unwrap()
  assert_eq(plan_test_field(cl, "port"), Some(Int(999N)))
  let closed_default = eval_source(
    "#D: {enabled: *true | bool, if enabled {port: 443}}\nu: #D\n",
  )
  assert_false(closed_default.is_bottom())
  let cd = plan_test_field(closed_default, "u").unwrap()
  assert_eq(plan_test_field(cd, "port"), Some(Int(443N)))
  for
    bad_src in [
      "#D: {enabled: *false | bool, if enabled {port: 443}}\nu: #D & {enabled: false, port: 999}\n",
      "#D: {enabled: *true | bool, if enabled {port: 443}}\nu: #D & {enabled: false, other: 999}\n",
    ] {
    let bad = eval_source(bad_src)
    assert_true(bad.is_bottom())
    assert_eq(bad.errors()[0].kind, FieldNotAllowed)
  }
}

///|
test "batch3a r7 fixed point carries contributions and patterns" {
  let cases : Array[String] = []
  cases.push(
    (
      #|u: {name: *"a" | string, (name): 1, if true {name: "b"}}
    ),
  )
  cases.push(
    (
      #|u: {if true {name: "b"}, name: *"a" | string, (name): 1}
    ),
  )
  cases.push(
    (
      #|u: {name: *"a" | string, (name): 1, [=~"^name$"]: "b"}
    ),
  )
  cases.push(
    (
      #|u: {name: *"a" | string, [=~"^name$"]: "b", (name): 1}
    ),
  )
  for src in cases {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "name"), Some(String("b")))
    assert_eq(plan_test_field(u, "b"), Some(Int(1N)))
    assert_eq(plan_test_field(u, "a"), None)
  }
  let bad_cases : Array[String] = []
  bad_cases.push(
    (
      #|u: {[=~"^x$"]: 2, if true {x: 1}}
    ),
  )
  bad_cases.push(
    (
      #|u: {if true {x: 1}, [=~"^x$"]: 2}
    ),
  )
  bad_cases.push(
    (
      #|u: {[=~"^x$"]: 2, ("x"): 1}
    ),
  )
  for src in bad_cases {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
  let withdrawn = eval_source(
    (
      #|u: {x: *1 | int, if x == 1 {y: 1}} & {x: 2}
    ),
  )
  assert_false(withdrawn.is_bottom())
  let wu = plan_test_field(withdrawn, "u").unwrap()
  assert_eq(plan_test_field(wu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(wu, "y"), None)
}

///|
test "batch3a r7 dependency graph scc and independent support" {
  let false_write = eval_source(
    (
      #|u: {x: *1 | int, if x == 1 {y: 1}, if false {x: 2}}
    ),
  )
  assert_false(false_write.is_bottom())
  let fu = plan_test_field(false_write, "u").unwrap()
  assert_eq(plan_test_field(fu, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(fu, "y"), Some(Int(1N)))

  let multi = eval_source(
    (
      #|u: {x: *1 | int, y: *1 | int, if y == 1 {z: 1}, if x == 2 {y: 2}, if true {x: 2}}
    ),
  )
  assert_false(multi.is_bottom())
  let mu = plan_test_field(multi, "u").unwrap()
  assert_eq(plan_test_field(mu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(mu, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(mu, "z"), None)

  let let_cycle = eval_source(
    (
      #|u: {x: *1 | int, let v = x, if v == 1 {x: 1}}
    ),
  )
  assert_true(let_cycle.is_bottom())
  assert_eq(let_cycle.errors()[0].kind, CycleError)

  let external_conflict = eval_source(
    (
      #|u: {
      #|  x: *1 | int
      #|  if x == 1 {x: 2}
      #|} & {x: 1}
    ),
  )
  assert_true(external_conflict.is_bottom())
  assert_eq(external_conflict.errors()[0].kind, ValueConflict)
}

///|
test "batch3a r7 closure rules and special declaration resilience" {
  let dyn_default = eval_source(
    (
      #|#D: {name: *"a" | string, (name): 1}
      #|u: #D
    ),
  )
  assert_false(dyn_default.is_bottom())
  let dd = plan_test_field(dyn_default, "u").unwrap()
  assert_eq(plan_test_field(dd, "name"), Some(String("a")))
  assert_eq(plan_test_field(dd, "a"), Some(Int(1N)))

  let dyn_override = eval_source(
    (
      #|#D: {name: *"a" | string, (name): 1}
      #|u: #D & {name: "b"}
    ),
  )
  assert_false(dyn_override.is_bottom())
  let dov = plan_test_field(dyn_override, "u").unwrap()
  assert_eq(plan_test_field(dov, "name"), Some(String("b")))
  assert_eq(plan_test_field(dov, "b"), Some(Int(1N)))
  assert_eq(plan_test_field(dov, "a"), None)

  let both_allow = eval_source(
    (
      #|#A: {[=~"^x$"]: int}
      #|#B: {[=~"^x$"]: int}
      #|u: #A & #B & {x: 1}
    ),
  )
  assert_false(both_allow.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(both_allow, "u").unwrap(), "x"),
    Some(Int(1N)),
  )
  let conj_ok = eval_source(
    (
      #|#D: {a: 1} & {b: 2}
      #|u: #D & {a: 1, b: 2}
    ),
  )
  assert_false(conj_ok.is_bottom())
  let conj_extra = eval_source(
    (
      #|#D: {a: 1} & {b: 2}
      #|u: #D & {a: 1, b: 2, c: 3}
    ),
  )
  assert_true(conj_extra.is_bottom())
  assert_eq(conj_extra.errors()[0].kind, FieldNotAllowed)

  let bad_closed : Array[String] = []
  bad_closed.push(
    (
      #|#A: {[string]: int}
      #|#B: {}
      #|u: #A & #B & {x: 1}
    ),
  )
  bad_closed.push(
    (
      #|#A: {[=~"^x$"]: int}
      #|#B: {[=~"^y$"]: int}
      #|u: #A & #B & {x: 1}
    ),
  )
  bad_closed.push(
    (
      #|#D: {name: *"a" | string, (name): 1}
      #|u: #D & {name: "b", a: 2}
    ),
  )
  for src in bad_closed {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, FieldNotAllowed)
  }

  let indirect = eval_source(
    (
      #|#D: {if true {x: 1}}
      #|#E: {#D}
      #|u: #E & {}
    ),
  )
  assert_false(indirect.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(indirect, "u").unwrap(), "x"),
    Some(Int(1N)),
  )

  let resilient : Array[String] = []
  resilient.push(
    (
      #|#D: {x: *1 | int, y: x, if false {let k = 1, z: k}}
      #|u: #D & {x: 2}
    ),
  )
  resilient.push(
    (
      #|#D: {x: *1 | int, y: x, [=~"^never$"]: x}
      #|u: #D & {x: 2}
    ),
  )
  resilient.push(
    (
      #|#D: {x: *1 | int, y: x, [=~"^never$"]: {z: 1}}
      #|u: #D & {x: 2}
    ),
  )
  resilient.push(
    (
      #|#D: {x: *1 | int, y: x, for k, v in {} {(k): v}}
      #|u: #D & {x: 2}
    ),
  )
  resilient.push(
    (
      #|#D: {x: *1 | int, y: x, for k, v in [] {(k): v}}
      #|u: #D & {x: 2}
    ),
  )
  for src in resilient {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u, "y"), Some(Int(2N)))
  }
}

///|
test "batch3a r3 declaration-level special sources preserve static plan" {
  let ok_cases : Array[String] = []
  ok_cases.push(
    (
      #|#D: {x: *1 | int, y: x, if false {if true {z: 1}}}
      #|u: #D & {x: 2}
    ),
  )
  ok_cases.push(
    (
      #|u: {x: 2} & #D
      #|#D: {x: *1 | int, y: x, if false {if true {z: 1}}}
    ),
  )
  ok_cases.push(
    (
      #|#D: {x: *1 | int, y: x, if false {z?: 1}}
      #|u: #D & {x: 2}
    ),
  )
  ok_cases.push(
    (
      #|#D: {x: *1 | int, y: x, [=~"^foo$"]: len("a")}
      #|u: #D & {x: 2}
    ),
  )
  ok_cases.push(
    (
      #|#D: {x: *1 | int, y: x}
      #|u: #D & {x: 2}
    ),
  )
  for src in ok_cases {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u, "y"), Some(Int(2N)))
  }
  let for_list = eval_source(
    (
      #|#D: {x: *1 | int, y: x, for v in [1] {z: v}}
      #|u: #D & {x: 2}
    ),
  )
  assert_false(for_list.is_bottom())
  let flu = plan_test_field(for_list, "u").unwrap()
  assert_eq(plan_test_field(flu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(flu, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(flu, "z"), Some(Int(1N)))

  let active_nested = eval_source(
    (
      #|#D: {x: *1 | int, y: x, if true {if true {z: 1}}}
      #|u: #D & {x: 2}
    ),
  )
  assert_false(active_nested.is_bottom())
  let anu = plan_test_field(active_nested, "u").unwrap()
  assert_eq(plan_test_field(anu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(anu, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(anu, "z"), Some(Int(1N)))

  let two = eval_source(
    (
      #|#D: {x: *1 | int, y: x, if false {if true {z: 1}}}
      #|u1: #D & {x: 2}
      #|u2: #D & {x: 3}
    ),
  )
  assert_false(two.is_bottom())
  let u1 = plan_test_field(two, "u1").unwrap()
  assert_eq(plan_test_field(u1, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(u1, "y"), Some(Int(2N)))
  let u2 = plan_test_field(two, "u2").unwrap()
  assert_eq(plan_test_field(u2, "x"), Some(Int(3N)))
  assert_eq(plan_test_field(u2, "y"), Some(Int(3N)))

  let conflict_cases : Array[String] = []
  conflict_cases.push(
    (
      #|#D: {x: *1 | int, y: x, if false {if true {z: 1}}}
      #|u: #D & {x: 2, y: 3}
    ),
  )
  conflict_cases.push(
    (
      #|#D: {x: *1 | int, y: x, if false {z?: 1}}
      #|u: #D & {x: 2, y: 3}
    ),
  )
  conflict_cases.push(
    (
      #|#D: {x: *1 | int, y: x, for v in [1] {z: v}}
      #|u: #D & {x: 2, y: 3}
    ),
  )
  conflict_cases.push(
    (
      #|#D: {x: *1 | int, y: x, [=~"^foo$"]: len("a")}
      #|u: #D & {x: 2, y: 3}
    ),
  )
  for src in conflict_cases {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
}

///|
test "batch3a r3 cyclic support determinism and external stabilization" {
  let b1 = eval_source(
    (
      #|u: {n: 0, x: *1 | int, x: >n, if x == 1 {x: 1}}
    ),
  )
  assert_true(b1.is_bottom())
  assert_eq(b1.errors()[0].kind, CycleError)
  let b2 = eval_source(
    (
      #|u: {n: 1, x: *1 | int, x: n | 2, if x == 1 {x: 1}}
    ),
  )
  assert_true(b2.is_bottom())
  assert_eq(b2.errors()[0].kind, CycleError)
  let b3 = eval_source(
    (
      #|u: {n: 0, x: *1 | int, x: >n, if x == 1 {x: 1}} & {x: 1}
    ),
  )
  assert_false(b3.is_bottom())
  let b3u = plan_test_field(b3, "u").unwrap()
  assert_eq(plan_test_field(b3u, "n"), Some(Int(0N)))
  assert_eq(plan_test_field(b3u, "x"), Some(Int(1N)))
  let b4 = eval_source(
    (
      #|u: {n: 1, x: *1 | int, x: >n, if x == 2 {x: 2}} & {x: 2}
    ),
  )
  assert_false(b4.is_bottom())
  let b4u = plan_test_field(b4, "u").unwrap()
  assert_eq(plan_test_field(b4u, "n"), Some(Int(1N)))
  assert_eq(plan_test_field(b4u, "x"), Some(Int(2N)))

  let c_cases : Array[String] = []
  c_cases.push(
    (
      #|u: {x: *1 | int, if x == 1 {x: 1}, if y == 1 {x: 2}, y: *0 | int, if true {y: 1}}
    ),
  )
  c_cases.push(
    (
      #|u: {y: *0 | int, if true {y: 1}, if y == 1 {x: 2}, if x == 1 {x: 1}, x: *1 | int}
    ),
  )
  c_cases.push(
    (
      #|u: {x: *1 | int, if x == 1 {x: 1}, if y == 1 {x: 2}, y: *0 | int, if true {y: 1}} & {}
    ),
  )
  for src in c_cases {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let u = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(u, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u, "y"), Some(Int(1N)))
  }
  let c_one = eval_source(
    (
      #|u: {x: *1 | int, if x == 1 {x: 1}, if y == 1 {x: 1}, y: *0 | int, if true {y: 1}}
    ),
  )
  assert_false(c_one.is_bottom())
  let cu = plan_test_field(c_one, "u").unwrap()
  assert_eq(plan_test_field(cu, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(cu, "y"), Some(Int(1N)))

  let low_budget = eval_source(
    (
      #|u: {x: *1 | int, if x == 1 {x: 1}}
    ),
    limits={ ..EvalLimits::default(), max_eval_steps: 8, },
  )
  assert_true(low_budget.is_bottom())
  assert_eq(low_budget.errors()[0].kind, ResourceLimit)
}

///|
test "batch3a r3 topological propagation long chains" {
  let build_chain = fn(n : Int32, reverse : Bool) -> String {
    let buf = StringBuilder()
    if reverse {
      let mut i = n
      while i >= 1 {
        buf.write_string("x" + i.to_string() + ": *false | bool\n")
        buf.write_string(
          "if x" + (i - 1).to_string() + " {x" + i.to_string() + ": true}\n",
        )
        i -= 1
      }
      buf.write_string("x0: true\n")
    } else {
      buf.write_string("x0: true\n")
      for i in 1..<(n + 1) {
        buf.write_string("x" + i.to_string() + ": *false | bool\n")
        buf.write_string(
          "if x" + (i - 1).to_string() + " {x" + i.to_string() + ": true}\n",
        )
      }
    }
    "u: {\n" + buf.to_string() + "} & {}\n"
  }
  let lengths : Array[Int32] = [15, 16, 17, 32]
  for n in lengths {
    for rev in [false, true] {
      let src = build_chain(n, rev)
      let v = eval_source(src)
      assert_false(v.is_bottom())
      let u = plan_test_field(v, "u").unwrap()
      for i in 0..<(n + 1) {
        assert_eq(plan_test_field(u, "x" + i.to_string()), Some(Bool(true)))
      }
    }
  }
}

///|
test "batch3a r10 comprehension lexical bodies embeds and conjunct evidence" {
  // B35: active comprehension body embeds must contribute and withdraw with
  // their activation instead of being dropped.
  let inline = eval_source("u: {if true {{z: 1}}}\n")
  assert_false(inline.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(inline, "u").unwrap(), "z"),
    Some(Int(1N)),
  )

  let def_case = eval_source("#Base: {z: 1}\nu: {if true {#Base}} & {}\n")
  assert_false(def_case.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(def_case, "u").unwrap(), "z"),
    Some(Int(1N)),
  )

  let for_case = eval_source("u: {for v in [1] {{z: v}}} & {}\n")
  assert_false(for_case.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(for_case, "u").unwrap(), "z"),
    Some(Int(1N)),
  )

  let conflict = eval_source("u: {if true {{z: 1}}} & {z: 2}\n")
  assert_true(conflict.is_bottom())
  assert_eq(conflict.errors()[0].kind, ValueConflict)

  let inline_lex = eval_source("u: {if true {a: 1, {z: a}}}\n")
  assert_false(inline_lex.is_bottom())
  let il = plan_test_field(inline_lex, "u").unwrap()
  assert_eq(plan_test_field(il, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(il, "z"), Some(Int(1N)))

  let def_fields = eval_source("#Base: {z: 1, y: z}\nu: {if true {#Base}}\n")
  assert_false(def_fields.is_bottom())
  let df = plan_test_field(def_fields, "u").unwrap()
  assert_eq(plan_test_field(df, "z"), Some(Int(1N)))
  assert_eq(plan_test_field(df, "y"), Some(Int(1N)))

  let nested_comp = eval_source("u: {if true {{for v in [1] {y: v}}}}\n")
  assert_false(nested_comp.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(nested_comp, "u").unwrap(), "y"),
    Some(Int(1N)),
  )

  let nested_if = eval_source("u: {if true {{if true {w: 2}}}}\n")
  assert_false(nested_if.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(nested_if, "u").unwrap(), "w"),
    Some(Int(2N)),
  )

  let def_nested_if = eval_source(
    "#Base: {if true {z: 1}}\nu: {if true {#Base}} & {}\n",
  )
  assert_false(def_nested_if.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(def_nested_if, "u").unwrap(), "z"),
    Some(Int(1N)),
  )

  let def_outer_extra = eval_source(
    "#Base: {z: 1}\nu: {if true {#Base}} & {extra: 2}\n",
  )
  assert_true(def_outer_extra.is_bottom())
  assert_eq(def_outer_extra.errors()[0].kind, FieldNotAllowed)

  let def_same_extra = eval_source(
    "#Base: {z: 1}\nu: {if true {#Base, extra: 2}}\n",
  )
  assert_true(def_same_extra.is_bottom())
  assert_eq(def_same_extra.errors()[0].kind, FieldNotAllowed)

  let def_static_extra = eval_source(
    "#Base: {z: 1}\nu: {if true {#Base}, extra: 2}\n",
  )
  assert_false(def_static_extra.is_bottom())
  let dse = plan_test_field(def_static_extra, "u").unwrap()
  assert_eq(plan_test_field(dse, "z"), Some(Int(1N)))
  assert_eq(plan_test_field(dse, "extra"), Some(Int(2N)))

  let inline_conflict = eval_source("u: {if true {{x: 1}}, x: 2}\n")
  assert_true(inline_conflict.is_bottom())
  assert_eq(inline_conflict.errors()[0].kind, ValueConflict)

  let inline_pattern = eval_source("u: {if true {{[=~\"^z$\"]: 1, z: 1}}}\n")
  assert_false(inline_pattern.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(inline_pattern, "u").unwrap(), "z"),
    Some(Int(1N)),
  )

  let withdrawn = eval_source("u: {if false {{z: 1}}}\n")
  assert_false(withdrawn.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(withdrawn, "u").unwrap(), "z"),
    None,
  )

  // B36: body lexical bindings stay local, including definitions, hidden
  // fields, aliases, lets, and forwarded bindings; outer bindings stay intact.
  let leak = eval_source("x: 9\nu: {if true {x: 2}, z: x}\n")
  assert_false(leak.is_bottom())
  let lu = plan_test_field(leak, "u").unwrap()
  assert_eq(plan_test_field(lu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(lu, "z"), Some(Int(9N)))

  let leak_swap = eval_source("x: 9\nu: {z: x, if true {x: 2}}\n")
  assert_false(leak_swap.is_bottom())
  let lsu = plan_test_field(leak_swap, "u").unwrap()
  assert_eq(plan_test_field(lsu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(lsu, "z"), Some(Int(9N)))

  let leak_conj = eval_source("x: 9\nu: {if true {x: 2}, z: x} & {}\n")
  assert_false(leak_conj.is_bottom())
  let lcu = plan_test_field(leak_conj, "u").unwrap()
  assert_eq(plan_test_field(lcu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(lcu, "z"), Some(Int(9N)))

  let condition = eval_source(
    "x: 9\nu: {if true {x: 2}, if x == 9 {z: 1}} & {}\n",
  )
  assert_false(condition.is_bottom())
  let cu = plan_test_field(condition, "u").unwrap()
  assert_eq(plan_test_field(cu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(cu, "z"), Some(Int(1N)))

  let body_sibling = eval_source("u: {if true {x: 2, z: x}}\n")
  assert_false(body_sibling.is_bottom())
  let bsu = plan_test_field(body_sibling, "u").unwrap()
  assert_eq(plan_test_field(bsu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bsu, "z"), Some(Int(2N)))

  let def_shadow = eval_source("#T: 9\nu: {if true {#T: 2, z: #T}} & {}\n")
  assert_false(def_shadow.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(def_shadow, "u").unwrap(), "z"),
    Some(Int(2N)),
  )

  let def_no_outer = eval_source("u: {if true {#T: 2, z: #T}} & {}\n")
  assert_false(def_no_outer.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(def_no_outer, "u").unwrap(), "z"),
    Some(Int(2N)),
  )

  let hidden_shadow = eval_source("_k: 9\nu: {if true {_k: 2, z: _k}} & {}\n")
  assert_false(hidden_shadow.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(hidden_shadow, "u").unwrap(), "z"),
    Some(Int(2N)),
  )

  let hidden_no_outer = eval_source("u: {if true {_k: 2, z: _k}} & {}\n")
  assert_false(hidden_no_outer.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(hidden_no_outer, "u").unwrap(), "z"),
    Some(Int(2N)),
  )

  let field_alias = eval_source("u: {if true {K=k: 2, z: K}} & {}\n")
  assert_false(field_alias.is_bottom())
  let fau = plan_test_field(field_alias, "u").unwrap()
  assert_eq(plan_test_field(fau, "k"), Some(Int(2N)))
  assert_eq(plan_test_field(fau, "z"), Some(Int(2N)))

  let field_alias_forward = eval_source("u: {if true {z: K, K=k: 2}} & {}\n")
  assert_false(field_alias_forward.is_bottom())
  let fafu = plan_test_field(field_alias_forward, "u").unwrap()
  assert_eq(plan_test_field(fafu, "k"), Some(Int(2N)))
  assert_eq(plan_test_field(fafu, "z"), Some(Int(2N)))

  let forward = eval_source("u: {if true {z: x, x: 2}}\n")
  assert_false(forward.is_bottom())
  let fwu = plan_test_field(forward, "u").unwrap()
  assert_eq(plan_test_field(fwu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(fwu, "z"), Some(Int(2N)))

  let forward_let = eval_source("u: {if true {z: y, let y = 3}}\n")
  assert_false(forward_let.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(forward_let, "u").unwrap(), "z"),
    Some(Int(3N)),
  )

  let nested_cond = eval_source("x: 9\nu: {if true {x: 2, if x == 2 {z: 1}}}\n")
  assert_false(nested_cond.is_bottom())
  let ncu = plan_test_field(nested_cond, "u").unwrap()
  assert_eq(plan_test_field(ncu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ncu, "z"), Some(Int(1N)))

  let nested_outer = eval_source(
    "x: 9\nu: {if true {x: 2, if x == 9 {z: 1}}}\n",
  )
  assert_false(nested_outer.is_bottom())
  let nou = plan_test_field(nested_outer, "u").unwrap()
  assert_eq(plan_test_field(nou, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(nou, "z"), None)

  let nested_shadow = eval_source(
    "x: 9\nu: {if true {x: 2, if true {y: 1, z: x}}, w: x}\n",
  )
  assert_false(nested_shadow.is_bottom())
  let nsu = plan_test_field(nested_shadow, "u").unwrap()
  assert_eq(plan_test_field(nsu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(nsu, "w"), Some(Int(9N)))
  assert_eq(plan_test_field(nsu, "y"), Some(Int(1N)))
  assert_eq(plan_test_field(nsu, "z"), Some(Int(2N)))

  let quoted = eval_source("x: 9\nu: {if true {\"x\": 2, z: x}}\n")
  assert_false(quoted.is_bottom())
  let qu = plan_test_field(quoted, "u").unwrap()
  assert_eq(plan_test_field(qu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(qu, "z"), Some(Int(9N)))

  let dynamic = eval_source("x: 9\nu: {if true {(\"x\"): 2, z: x}}\n")
  assert_false(dynamic.is_bottom())
  let du = plan_test_field(dynamic, "u").unwrap()
  assert_eq(plan_test_field(du, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(du, "z"), Some(Int(9N)))

  let quoted_no_outer = eval_source("u: {if true {\"x\": 2, z: x}}\n")
  assert_true(quoted_no_outer.is_bottom())
  assert_eq(quoted_no_outer.errors()[0].kind, UndefinedRef)

  let quoted_local = eval_source("u: {if true {a: 1, \"b\": a}}\n")
  assert_false(quoted_local.is_bottom())
  let qlu = plan_test_field(quoted_local, "u").unwrap()
  assert_eq(plan_test_field(qlu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(qlu, "b"), Some(Int(1N)))

  let dyn_local = eval_source("u: {if true {a: 1, (\"b\"): a}}\n")
  assert_false(dyn_local.is_bottom())
  let dlu = plan_test_field(dyn_local, "u").unwrap()
  assert_eq(plan_test_field(dlu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(dlu, "b"), Some(Int(1N)))

  let dyn_key_local = eval_source("u: {if true {n: \"b\", (n): 2}}\n")
  assert_false(dyn_key_local.is_bottom())
  let dkl = plan_test_field(dyn_key_local, "u").unwrap()
  assert_eq(plan_test_field(dkl, "n"), Some(String("b")))
  assert_eq(plan_test_field(dkl, "b"), Some(Int(2N)))

  let dyn_key_forward = eval_source("u: {if true {(n): 2, n: \"b\"}}\n")
  assert_false(dyn_key_forward.is_bottom())
  let dkf = plan_test_field(dyn_key_forward, "u").unwrap()
  assert_eq(plan_test_field(dkf, "n"), Some(String("b")))
  assert_eq(plan_test_field(dkf, "b"), Some(Int(2N)))

  let for_iter = eval_source("u: {for k, v in {a: 1, b: 2} {(k): v}}\n")
  assert_false(for_iter.is_bottom())
  let fiu = plan_test_field(for_iter, "u").unwrap()
  assert_eq(plan_test_field(fiu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(fiu, "b"), Some(Int(2N)))

  let for_isolated = eval_source("u: {for v in [\"a\", \"b\"] {(v): {z: v}}}\n")
  assert_false(for_isolated.is_bottom())
  let fou = plan_test_field(for_isolated, "u").unwrap()
  assert_eq(
    plan_test_field(plan_test_field(fou, "a").unwrap(), "z"),
    Some(String("a")),
  )
  assert_eq(
    plan_test_field(plan_test_field(fou, "b").unwrap(), "z"),
    Some(String("b")),
  )

  let multi_inst = eval_source(
    "x: 9\nu1: {if true {x: 2}, z: x}\nu2: {if true {x: 3}, z: x}\n",
  )
  assert_false(multi_inst.is_bottom())
  let m1 = plan_test_field(multi_inst, "u1").unwrap()
  let m2 = plan_test_field(multi_inst, "u2").unwrap()
  assert_eq(plan_test_field(m1, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(m1, "z"), Some(Int(9N)))
  assert_eq(plan_test_field(m2, "x"), Some(Int(3N)))
  assert_eq(plan_test_field(m2, "z"), Some(Int(9N)))

  // B31-R3: independent conjunctive concrete support must survive a default
  // disjunction, while final original constraints still decide conflicts.
  let and1 = eval_source("u: {x: (*1 | int) & 1, if x == 1 {x: 1}}\n")
  assert_false(and1.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(and1, "u").unwrap(), "x"),
    Some(Int(1N)),
  )

  let swap1 = eval_source("u: {x: 1 & (*1 | int), if x == 1 {x: 1}}\n")
  assert_false(swap1.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(swap1, "u").unwrap(), "x"),
    Some(Int(1N)),
  )

  let and2 = eval_source("u: {x: (*1 | int) & 2, if x == 2 {x: 2}}\n")
  assert_false(and2.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(and2, "u").unwrap(), "x"),
    Some(Int(2N)),
  )

  let dup = eval_source("u: {x: *1 | int, x: 1, if x == 1 {x: 1}}\n")
  assert_false(dup.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(dup, "u").unwrap(), "x"),
    Some(Int(1N)),
  )

  let conflict3 = eval_source(
    "u: {x: (*1 | int) & 1, if x == 1 {x: 1}} & {x: 3}\n",
  )
  assert_true(conflict3.is_bottom())
  assert_eq(conflict3.errors()[0].kind, ValueConflict)

  let conflict3_inner = eval_source(
    "u: {x: (*1 | int) & 1, x: 3, if x == 1 {x: 1}}\n",
  )
  assert_true(conflict3_inner.is_bottom())
  assert_eq(conflict3_inner.errors()[0].kind, ValueConflict)

  let unsupported : Array[String] = []
  unsupported.push("u: {x: (*1 | int) & int, if x == 1 {x: 1}}\n")
  unsupported.push("u: {n: 0, x: *1 | int, x: >n, if x == 1 {x: 1}}\n")
  unsupported.push("u: {n: 1, x: *1 | int, x: n | 2, if x == 1 {x: 1}}\n")
  unsupported.push("u: {x: *1 | int, if x == 1 {x: 1}}\n")
  for src in unsupported {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, CycleError)
  }

  let low_budget = eval_source("u: {x: (*1 | int) & 1, if x == 1 {x: 1}}\n", limits={
    ..EvalLimits::default(),
    max_eval_steps: 8,
  })
  assert_true(low_budget.is_bottom())
  assert_eq(low_budget.errors()[0].kind, ResourceLimit)
}

///|
test "batch3a r11 embed host separation and evidence provenance" {
  // B35-R10: inactive comprehension body must not veto the host plan, and
  // conjunction/optional embedded forms keep exact official semantics.
  let false_conj = eval_source(
    "#D: {x: *1 | int, y: x, if false {({z: 1} & {})}}\nu: #D & {x: 2}\n",
  )
  assert_false(false_conj.is_bottom())
  let fc = plan_test_field(false_conj, "u").unwrap()
  assert_eq(plan_test_field(fc, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(fc, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(fc, "z"), None)

  let true_conj = eval_source(
    "#D: {x: *1 | int, y: x, if true {({z: x} & {})}}\nu: #D & {x: 2}\n",
  )
  assert_false(true_conj.is_bottom())
  let tc = plan_test_field(true_conj, "u").unwrap()
  assert_eq(plan_test_field(tc, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(tc, "z"), Some(Int(2N)))

  let false_opt = eval_source(
    "#D: {x: *1 | int, y: x, if false {{z?: 1}}}\nu: #D & {x: 2}\n",
  )
  assert_false(false_opt.is_bottom())
  let fo = plan_test_field(false_opt, "u").unwrap()
  assert_eq(plan_test_field(fo, "y"), Some(Int(2N)))
  assert_true(
    match plan_test_field(fo, "z") {
      None | Some(Top) => true
      _ => false
    },
  )

  let true_opt = eval_source(
    "#D: {x: *1 | int, y: x, if true {{z?: 1}}}\nu: #D & {x: 2}\n",
  )
  assert_false(true_opt.is_bottom())
  let to_ = plan_test_field(true_opt, "u").unwrap()
  assert_eq(plan_test_field(to_, "y"), Some(Int(2N)))
  let to_z_optional = match to_ {
    Struct(s) =>
      match find_field_index(s.fields, Regular, "z") {
        Some(i) => s.fields[i].constraint == Optional
        None => true
      }
    _ => plan_test_field(to_, "z") is None
  }
  assert_true(to_z_optional)

  let conflict_srcs : Array[String] = []
  conflict_srcs.push(
    "#D: {x: *1 | int, y: x, if false {({z: 1} & {})}}\nu: #D & {x: 2, y: 3}\n",
  )
  conflict_srcs.push(
    "#D: {x: *1 | int, y: x, if true {({z: x} & {})}}\nu: #D & {x: 2, y: 3}\n",
  )
  conflict_srcs.push(
    "#D: {x: *1 | int, y: x, if false {{z?: 1}}}\nu: #D & {x: 2, y: 3}\n",
  )
  conflict_srcs.push(
    "#D: {x: *1 | int, y: x, if true {{z?: 1}}}\nu: #D & {x: 2, y: 3}\n",
  )
  for src in conflict_srcs {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }

  let swap_false = eval_source(
    "#D: {x: *1 | int, y: x, if false {({} & {z: 1})}}\nu: #D & {x: 2}\n",
  )
  assert_false(swap_false.is_bottom())
  let sf = plan_test_field(swap_false, "u").unwrap()
  assert_eq(plan_test_field(sf, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(sf, "z"), None)

  let swap_true = eval_source(
    "#D: {x: *1 | int, y: x, if true {({} & {z: x})}}\nu: #D & {x: 2}\n",
  )
  assert_false(swap_true.is_bottom())
  let st = plan_test_field(swap_true, "u").unwrap()
  assert_eq(plan_test_field(st, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(st, "z"), Some(Int(2N)))

  let noconj = eval_source(
    "#D: {x: *1 | int, y: x, if false {{z: 1}}}\nu: #D & {x: 2}\n",
  )
  assert_false(noconj.is_bottom())
  let nc = plan_test_field(noconj, "u").unwrap()
  assert_eq(plan_test_field(nc, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(nc, "z"), None)

  let two_inst = eval_source(
    "#D: {x: *1 | int, y: x, if false {({z: 1} & {})}}\nu1: #D & {x: 2}\nu2: #D & {x: 3}\n",
  )
  assert_false(two_inst.is_bottom())
  let u1 = plan_test_field(two_inst, "u1").unwrap()
  let u2 = plan_test_field(two_inst, "u2").unwrap()
  assert_eq(plan_test_field(u1, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(u2, "y"), Some(Int(3N)))
  assert_eq(plan_test_field(u1, "z"), None)
  assert_eq(plan_test_field(u2, "z"), None)

  let active_opt_consistent = eval_source(
    "#D: {x: *1 | int, y: x, if true {{z?: 1}}}\nu: #D & {x: 2, z: 1}\n",
  )
  assert_false(active_opt_consistent.is_bottom())
  let aoc = plan_test_field(active_opt_consistent, "u").unwrap()
  assert_eq(plan_test_field(aoc, "y"), Some(Int(2N)))
  let active_opt_conflict = eval_source(
    "#D: {x: *1 | int, y: x, if true {{z?: 1}}}\nu: #D & {x: 2, z: 2}\n",
  )
  assert_true(active_opt_conflict.is_bottom())

  let false_unknown = eval_source(
    "#D: {x: *1 | int, y: x, if false {bad: missing}}\nu: #D & {x: 2}\n",
  )
  assert_true(false_unknown.is_bottom())
  assert_eq(false_unknown.errors()[0].kind, UndefinedRef)

  // Layer 2 transparent binding resolution and layer 3 local compatibility.
  let let_embed = eval_source("x: 9\nlet t = {z: x}\nu: {x: 2, if true {t}}\n")
  assert_false(let_embed.is_bottom())
  let le = plan_test_field(let_embed, "u").unwrap()
  assert_eq(plan_test_field(le, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(le, "z"), Some(Int(9N)))

  let field_embed = eval_source("x: 9\nt: {z: x}\nu: {x: 2, if true {t}}\n")
  assert_false(field_embed.is_bottom())
  let fe = plan_test_field(field_embed, "u").unwrap()
  assert_eq(plan_test_field(fe, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(fe, "z"), Some(Int(9N)))

  let dup_field_embed = eval_source("t: {z: 1}\nt: {w: 2}\nu: {if true {t}}\n")
  assert_false(dup_field_embed.is_bottom())
  let dfe = plan_test_field(dup_field_embed, "u").unwrap()
  assert_eq(plan_test_field(dfe, "z"), Some(Int(1N)))
  assert_eq(plan_test_field(dfe, "w"), Some(Int(2N)))

  let close_ok = eval_source("u: {if true {close({z: 1})}}\n")
  assert_false(close_ok.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(close_ok, "u").unwrap(), "z"),
    Some(Int(1N)),
  )
  let close_extra = eval_source("u: {if true {close({z: 1})}} & {w: 2}\n")
  assert_true(close_extra.is_bottom())
  assert_eq(close_extra.errors()[0].kind, FieldNotAllowed)

  let scalar_embed = eval_source("u: {if true {({z: 1}).z}}\n")
  assert_false(scalar_embed.is_bottom())
  assert_eq(plan_test_field(scalar_embed, "u"), Some(Int(1N)))

  // B37: direct references/let/alias preserve choice provenance; computed
  // expressions only use inputs proven independent of the current SCC.
  let cycle_srcs : Array[String] = []
  cycle_srcs.push("u: {x: 1 | 2, x: >1, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: (1 | 2) & >1, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: 1 | 2, x: 2 | 3, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: 2 | 2, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {let a = 1 | 2, x: a, x: >1, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {a: 1 | 2, a: >1, x: a, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {let a = (1 | 2) & >1, x: a, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: *2 | int, a: x + 0, if a == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: >1, x: 1 | 2, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: (>1) & (1 | 2), if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: 2 | 3, x: 1 | 2, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {x: 1 | 2, x: >1, x: >0, if x == 2 {x: 2}}\n")
  cycle_srcs.push("u: {let a = 1 | 2, let b = a, x: b, if x == 2 {x: 2}}\n")
  for src in cycle_srcs {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, CycleError)
  }

  let positive_srcs : Array[String] = []
  positive_srcs.push("u: {x: 1 | 2, x: 2, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {n: 2, x: 1 | 2, x: n, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {a: 1 | 2, a: 2, x: a, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {x: 1 | 2, x: 1 + 1, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {x: 1 | 2, x: >1, if x == 2 {x: 2}} & {x: 2}\n")
  positive_srcs.push("u: {a: 1 | 2, a: >1, x: a + 0, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {a: *2 | int, x: a + 0, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {let a = (1 | 2) & >1, x: a + 0, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {x: 2, x: 1 | 2, if x == 2 {x: 2}}\n")
  positive_srcs.push("u: {x: 1 + 1, x: 1 | 2, if x == 2 {x: 2}}\n")
  for src in positive_srcs {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    assert_eq(
      plan_test_field(plan_test_field(v, "u").unwrap(), "x"),
      Some(Int(2N)),
    )
  }

  let noncycle = eval_source("u: {x: 1 | 2, x: >1, if x == 2 {z: 2}}\n")
  assert_false(noncycle.is_bottom())
  let ncu = plan_test_field(noncycle, "u").unwrap()
  assert_eq(plan_test_field(ncu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ncu, "z"), Some(Int(2N)))

  let conflict_final = eval_source(
    "u: {a: 1 | 2, a: >1, x: a + 0, if x == 2 {x: 3}}\n",
  )
  assert_true(conflict_final.is_bottom())
  assert_eq(conflict_final.errors()[0].kind, ValueConflict)

  let low_budget = eval_source("u: {x: 1 | 2, x: >1, if x == 2 {x: 2}}\n", limits={
    ..EvalLimits::default(),
    max_eval_steps: 8,
  })
  assert_true(low_budget.is_bottom())
  assert_eq(low_budget.errors()[0].kind, ResourceLimit)
}

///|
test "batch3a r12 rebindable embed sources and evidence provenance" {
  // B35-R11: structural selector/index/for embeds participate before fields
  // and conditions evaluate.
  let sel = eval_source(
    "box: {d: {x: 2}}\nu: {\n x: *1 | int\n y: x\n if true {box.d}\n}\n",
  )
  assert_false(sel.is_bottom())
  let sel_u = plan_test_field(sel, "u").unwrap()
  assert_eq(plan_test_field(sel_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(sel_u, "y"), Some(Int(2N)))

  let sel_conflict = eval_source(
    "box: {d: {x: 2}}\nu: {\n x: *1 | int\n y: x\n if true {box.d}\n} & {y: 3}\n",
  )
  assert_true(sel_conflict.is_bottom())
  assert_eq(sel_conflict.errors()[0].kind, ValueConflict)

  let sel_cond = eval_source(
    "u: {\n x: *1 | int\n y: x\n if true {({d: {x: 2}}).d}\n if x == 2 {z: 3}\n}\n",
  )
  assert_false(sel_cond.is_bottom())
  let sc_u = plan_test_field(sel_cond, "u").unwrap()
  assert_eq(plan_test_field(sc_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(sc_u, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(sc_u, "z"), Some(Int(3N)))

  let idx = eval_source(
    "u: {\n x: *1 | int\n y: x\n if true {[{x: 2}][0]}\n}\n",
  )
  assert_false(idx.is_bottom())
  let idx_u = plan_test_field(idx, "u").unwrap()
  assert_eq(plan_test_field(idx_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(idx_u, "y"), Some(Int(2N)))

  let for_ok = eval_source(
    "u: {\n x: *1 | int\n y: x\n for v in [{x: 2}] {v}\n}\n",
  )
  assert_false(for_ok.is_bottom())
  let fo_u = plan_test_field(for_ok, "u").unwrap()
  assert_eq(plan_test_field(fo_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(fo_u, "y"), Some(Int(2N)))

  let for_conflict = eval_source(
    "u: {\n x: *1 | int\n y: x\n for v in [{x: 2}] {v}\n} & {y: 3}\n",
  )
  assert_true(for_conflict.is_bottom())
  assert_eq(for_conflict.errors()[0].kind, ValueConflict)

  let for_swap = eval_source(
    "u: {\n for v in [{x: *1|int, y: x+1}] {v}\n x: 2\n}\n",
  )
  assert_false(for_swap.is_bottom())
  let fs_u = plan_test_field(for_swap, "u").unwrap()
  assert_eq(plan_test_field(fs_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(fs_u, "y"), Some(Int(3N)))

  let for_dep = eval_source(
    "u: {\n d: {x: *1|int, y: x}\n for v in [{d: {x: 2}}] {v}\n}\n",
  )
  assert_false(for_dep.is_bottom())
  let fd_u = plan_test_field(for_dep, "u").unwrap()
  let fd_d = plan_test_field(fd_u, "d").unwrap()
  assert_eq(plan_test_field(fd_d, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(fd_d, "y"), Some(Int(2N)))

  let for_dep_conflict = eval_source(
    "u: {\n d: {x: *1|int, y: x}\n for v in [{d: {x: 2}}] {v}\n} & {d: {y: 3}}\n",
  )
  assert_true(for_dep_conflict.is_bottom())
  assert_eq(for_dep_conflict.errors()[0].kind, ValueConflict)

  let sel_dep = eval_source(
    "u: {\n d: {x: *1|int, y: x}\n if true {({d: {x: 2}}).d}\n}\n",
  )
  assert_false(sel_dep.is_bottom())
  let sd_u = plan_test_field(sel_dep, "u").unwrap()
  assert_eq(plan_test_field(sd_u, "x"), Some(Int(2N)))
  let sd_d = plan_test_field(sd_u, "d").unwrap()
  assert_eq(plan_test_field(sd_d, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(sd_d, "y"), Some(Int(1N)))

  let sel_nested_dep = eval_source(
    "u: {\n d: {\n  x: *1|int\n  y: x\n  if true {({d: {x: 2}}).d}\n }\n}\n",
  )
  assert_false(sel_nested_dep.is_bottom())
  let snd_u = plan_test_field(sel_nested_dep, "u").unwrap()
  let snd_d = plan_test_field(snd_u, "d").unwrap()
  assert_eq(plan_test_field(snd_d, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(snd_d, "y"), Some(Int(2N)))

  let sel_dep_outer = eval_source(
    "u: {\n x: 2\n if true {({d: {x: *1|int, y: x+1}}).d}\n}\n",
  )
  assert_false(sel_dep_outer.is_bottom())
  let sdo_u = plan_test_field(sel_dep_outer, "u").unwrap()
  assert_eq(plan_test_field(sdo_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(sdo_u, "y"), Some(Int(3N)))

  // false/empty withdrawal and two-instance isolation
  let withdrawn = eval_source(
    "u: {\n x: *1 | int\n if false {box.d}\n for v in [] {v}\n}\nbox: {d: {x: 2}}\n",
  )
  assert_false(withdrawn.is_bottom())
  let w_u = plan_test_field(withdrawn, "u").unwrap()
  assert_eq(plan_test_field(w_u, "x"), Some(Int(1N)))

  let two_inst = eval_source(
    "box: {d: {x: 2}}\nu1: {x: *1|int, y: x, if true {box.d}}\nu2: {x: *1|int, y: x, if true {({d: {x: 3}}).d}}\n",
  )
  assert_false(two_inst.is_bottom())
  let t1 = plan_test_field(two_inst, "u1").unwrap()
  let t2 = plan_test_field(two_inst, "u2").unwrap()
  assert_eq(plan_test_field(t1, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(t2, "y"), Some(Int(3N)))

  // scalar/close/mixed embed compatibility
  let scalar = eval_source("u: {if true {({z: 1}).z}}\n")
  assert_false(scalar.is_bottom())
  assert_eq(plan_test_field(scalar, "u"), Some(Int(1N)))

  let close_extra = eval_source("u: {if true {close({z: 1})}} & {w: 2}\n")
  assert_true(close_extra.is_bottom())
  assert_eq(close_extra.errors()[0].kind, FieldNotAllowed)

  let close_scalar_field = eval_source(
    "u: {x: *1|int, y: x, if true {close(([{x: 2}][0]))}}\n",
  )
  assert_false(close_scalar_field.is_bottom())
  let csf_u = plan_test_field(close_scalar_field, "u").unwrap()
  assert_eq(plan_test_field(csf_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(csf_u, "y"), Some(Int(2N)))

  // B37-R11: outermost operation classification and projection provenance.
  let arith_srcs : Array[String] = []
  arith_srcs.push("u: {x: ((1 | 2) & >1) + 0, if x == 2 {x: 2}}\n")
  arith_srcs.push("u: {x: ((*1 | int) & 2) + 0, if x == 2 {x: 2}}\n")
  arith_srcs.push("u: {x: (*2 | int) + 0, if x == 2 {x: 2}}\n")
  arith_srcs.push("u: {let a = ((1 | 2) & >1), x: a + 0, if x == 2 {x: 2}}\n")
  for src in arith_srcs {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let vu = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(vu, "x"), Some(Int(2N)))
  }

  let arith_conflict = eval_source(
    "u: {x: ((1 | 2) & >1) + 0, if x == 2 {x: 3}}\n",
  )
  assert_true(arith_conflict.is_bottom())
  assert_eq(arith_conflict.errors()[0].kind, ValueConflict)

  let proj_cycles : Array[String] = []
  proj_cycles.push("u: {a: {k: 1 | 2, k: >1}, x: a.k, if x == 2 {x: 2}}\n")
  proj_cycles.push("u: {a: {k: 1 | 2, k: >1}, x: a[\"k\"], if x == 2 {x: 2}}\n")
  proj_cycles.push("u: {a: [(1 | 2) & >1], x: a[0], if x == 2 {x: 2}}\n")
  for src in proj_cycles {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, CycleError)
  }

  let proj_ok : Array[String] = []
  proj_ok.push("u: {a: {k: 1 | 2, k: >1}, x: a.k + 0, if x == 2 {x: 2}}\n")
  proj_ok.push("u: {a: {k: 1 | 2, k: 2}, x: a.k, if x == 2 {x: 2}}\n")
  proj_ok.push("u: {a: [(1 | 2) & >1], x: a[0] + 0, if x == 2 {x: 2}}\n")
  for src in proj_ok {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let vu = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(vu, "x"), Some(Int(2N)))
  }

  let real_cycle = eval_source("u: {x: *2 | int, a: x + 0, if a == 2 {x: 2}}\n")
  assert_true(real_cycle.is_bottom())
  assert_eq(real_cycle.errors()[0].kind, CycleError)

  let low_budget = eval_source(
    "u: {a: {k: 1 | 2, k: >1}, x: a.k, if x == 2 {x: 2}}\n",
    limits={ ..EvalLimits::default(), max_eval_steps: 10, },
  )
  assert_true(low_budget.is_bottom())
  assert_eq(low_budget.errors()[0].kind, ResourceLimit)
}

///|
test "batch3a r12 pvalue struct participant and list positions" {
  let inner = Value::Struct(
    StructValue::normalized(
      [{ name: "x", kind: Regular, constraint: Normal, value: Int(2N), }],
      [],
      [],
      true,
    ),
  )
  let outer = Value::Struct(
    StructValue::normalized(
      [{ name: "d", kind: Regular, constraint: Normal, value: inner, }],
      [],
      [],
      true,
    ),
  )
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let host = @syntax.parse_file("u: {d: {x: *1|int, y: x}}\n").unwrap()
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(scope, scope, host.decls, scoped, true, cursor)
  let u_fg = find_field_group(scope, Regular, "u").unwrap()
  let u_expr = match u_fg.entries[0].payload {
    FieldExpr(e) => e
    FieldValue(_, _, _) => fail("unexpected FieldValue entry")
  }
  let u_pid = match ev.plan_term_for_expr(scope, u_expr) {
    Ok(Some(pid)) => pid
    _ => fail("expected host plan")
  }
  let pval = match ev.alloc_plan(PValue(outer, FieldValueDerived, 0)) {
    Ok(pid) => pid
    Err(_) => fail("alloc PValue failed")
  }
  let combined = match ev.normalize_meet([u_pid, pval]) {
    Ok(pid) => pid
    Err(_) => fail("normalize PValue join failed")
  }
  let value = ev.materialize_plan(combined)
  let d_val = plan_test_field(value, "d").unwrap()
  assert_eq(plan_test_field(d_val, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(d_val, "y"), Some(Int(2N)))

  let list_host = @syntax.parse_file("u: [{x: *1|int, y: x}]\n").unwrap()
  let ev2 = Evaluator::new_with_config(EvalConfig::default())
  let scope2 = ev2.new_scope(None)
  let scoped2 : Array[ScopedDecl] = []
  let cursor2 : Ref[Int32] = { val: 0, }
  register_decls_scoped(scope2, scope2, list_host.decls, scoped2, true, cursor2)
  let a_fg = find_field_group(scope2, Regular, "u").unwrap()
  let a_expr = match a_fg.entries[0].payload {
    FieldExpr(e) => e
    FieldValue(_, _, _) => fail("unexpected FieldValue entry")
  }
  let a_pid = match ev2.plan_term_for_expr(scope2, a_expr) {
    Ok(Some(pid)) => pid
    _ => fail("expected list host plan")
  }
  let list_val = Value::List({ elems: [inner], tail: None, })
  let lval_pid = match ev2.plan_term_for_value(list_val, FieldValueDerived, 0) {
    Ok(pid) => pid
    Err(_) => fail("alloc list value failed")
  }
  let merged_list = match ev2.normalize_meet([a_pid, lval_pid]) {
    Ok(pid) => pid
    Err(_) => fail("normalize list join failed")
  }
  let lv = ev2.materialize_plan(merged_list)
  let elems = match lv {
    List(l) => l.elems
    _ => fail("expected list result")
  }
  assert_eq(elems.length(), 1)
  assert_eq(plan_test_field(elems[0], "x"), Some(Int(2N)))
  assert_eq(plan_test_field(elems[0], "y"), Some(Int(2N)))
}

///|
test "batch3a r13 unified embed descriptors and close boundaries" {
  let a_close = eval_source(
    "u: {\n x: 2\n if true { close(({d: {x: *1 | int, y: x + 1}}).d) }\n}\n",
  )
  assert_false(a_close.is_bottom())
  let ac_u = plan_test_field(a_close, "u").unwrap()
  assert_eq(plan_test_field(ac_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ac_u, "y"), Some(Int(3N)))

  let a_conflict = eval_source(
    "u: {\n x: 2\n if true { close(({d: {x: *1 | int, y: x + 1}}).d) }\n} & {y: 2}\n",
  )
  assert_true(a_conflict.is_bottom())
  assert_eq(a_conflict.errors()[0].kind, ValueConflict)

  let a_extra = eval_source(
    "u: {\n x: 2\n if true { close(({d: {x: *1 | int, y: x + 1}}).d) }\n} & {extra: 1}\n",
  )
  assert_true(a_extra.is_bottom())
  assert_eq(a_extra.errors()[0].kind, FieldNotAllowed)

  let a_box = eval_source(
    "box: {d: {x: *1 | int, y: x + 1}}\nu: {\n x: 2\n if true { close(box.d) }\n}\n",
  )
  assert_false(a_box.is_bottom())
  let ab_u = plan_test_field(a_box, "u").unwrap()
  assert_eq(plan_test_field(ab_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ab_u, "y"), Some(Int(3N)))

  let a_box_extra = eval_source(
    "box: {d: {x: *1 | int, y: x + 1}}\nu: {\n x: 2\n if true { close(box.d) }\n} & {extra: 1}\n",
  )
  assert_true(a_box_extra.is_bottom())
  assert_eq(a_box_extra.errors()[0].kind, FieldNotAllowed)

  let a_swap = eval_source(
    "u: {\n if true { close(box.d) }\n x: 2\n}\nbox: {d: {x: *1 | int, y: x + 1}}\n",
  )
  assert_false(a_swap.is_bottom())
  let as_u = plan_test_field(a_swap, "u").unwrap()
  assert_eq(plan_test_field(as_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(as_u, "y"), Some(Int(3N)))

  let a_plain = eval_source(
    "box: {d: {x: 2, y: x + 1}}\nu: {\n x: 2\n if true { close(box.d) }\n}\n",
  )
  assert_false(a_plain.is_bottom())
  let ap_u = plan_test_field(a_plain, "u").unwrap()
  assert_eq(plan_test_field(ap_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ap_u, "y"), Some(Int(3N)))

  // close(box).d closes box at the earlier boundary; the projected field d is
  // not closed when embedded.
  let a_after = eval_source(
    "box: {d: {x: *1 | int, y: x + 1}}\nu: {\n x: 2\n if true { (close(box)).d }\n} & {extra: 1}\n",
  )
  assert_false(a_after.is_bottom())
  let aa_u = plan_test_field(a_after, "u").unwrap()
  assert_eq(plan_test_field(aa_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(aa_u, "y"), Some(Int(3N)))
  assert_eq(plan_test_field(aa_u, "extra"), Some(Int(1N)))

  let a_dynamic = eval_source(
    "box: {d: {x: *1 | int, y: x + 1}}\nu: {\n x: 2\n n: \"d\"\n if true { close(box[n]) }\n}\n",
  )
  assert_false(a_dynamic.is_bottom())
  let ad_u = plan_test_field(a_dynamic, "u").unwrap()
  assert_eq(plan_test_field(ad_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ad_u, "y"), Some(Int(3N)))
  assert_true(plan_test_field(ad_u, "n") is Some(String(_)))

  let a_withdraw = eval_source(
    "box: {d: {x: 2}}\nu: {\n x: *1 | int\n if false { close(box.d) }\n}\n",
  )
  assert_false(a_withdraw.is_bottom())
  let aw_u = plan_test_field(a_withdraw, "u").unwrap()
  assert_eq(plan_test_field(aw_u, "x"), Some(Int(1N)))

  let a_two = eval_source(
    "u1: {x: 2, if true {close(({d: {x: *1 | int, y: x + 1}}).d)}}\nu2: {x: 4, if true {close(({d: {x: *1 | int, y: x + 1}}).d)}}\n",
  )
  assert_false(a_two.is_bottom())
  let at1 = plan_test_field(a_two, "u1").unwrap()
  let at2 = plan_test_field(a_two, "u2").unwrap()
  assert_eq(plan_test_field(at1, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(at1, "y"), Some(Int(3N)))
  assert_eq(plan_test_field(at2, "x"), Some(Int(4N)))
  assert_eq(plan_test_field(at2, "y"), Some(Int(5N)))

  let b_d = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  v.d\n }\n}\n",
  )
  assert_false(b_d.is_bottom())
  let bd_u = plan_test_field(b_d, "u").unwrap()
  assert_eq(plan_test_field(bd_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bd_u, "y"), Some(Int(3N)))

  let b_str = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  v[\"d\"]\n }\n}\n",
  )
  assert_false(b_str.is_bottom())
  let bstr_u = plan_test_field(b_str, "u").unwrap()
  assert_eq(plan_test_field(bstr_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bstr_u, "y"), Some(Int(3N)))

  let b_conflict = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  v.d\n }\n} & {y: 2}\n",
  )
  assert_true(b_conflict.is_bottom())
  assert_eq(b_conflict.errors()[0].kind, ValueConflict)

  let b_swap = eval_source(
    "u: {\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  v.d\n }\n x: 2\n}\n",
  )
  assert_false(b_swap.is_bottom())
  let bsw_u = plan_test_field(b_swap, "u").unwrap()
  assert_eq(plan_test_field(bsw_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bsw_u, "y"), Some(Int(3N)))

  let b_reverse = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}, {d: {x: *2 | int, y: x + 5}}] {\n  v.d\n }\n}\n",
  )
  assert_true(b_reverse.is_bottom())
  assert_eq(b_reverse.errors()[0].kind, ValueConflict)

  let b_close = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  close(v.d)\n }\n}\n",
  )
  assert_false(b_close.is_bottom())
  let bc_u = plan_test_field(b_close, "u").unwrap()
  assert_eq(plan_test_field(bc_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bc_u, "y"), Some(Int(3N)))

  let b_close_conflict = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  close(v.d)\n }\n} & {y: 2}\n",
  )
  assert_true(b_close_conflict.is_bottom())
  assert_eq(b_close_conflict.errors()[0].kind, ValueConflict)

  let b_close_extra = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  close(v.d)\n }\n} & {extra: 1}\n",
  )
  assert_true(b_close_extra.is_bottom())
  assert_eq(b_close_extra.errors()[0].kind, FieldNotAllowed)

  let b_struct_key = eval_source(
    "u: {\n x: 2\n for k, v in {a: {d: {x: *1 | int, y: x + 1}}} {\n  v.d\n }\n}\n",
  )
  assert_false(b_struct_key.is_bottom())
  let bsk_u = plan_test_field(b_struct_key, "u").unwrap()
  assert_eq(plan_test_field(bsk_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bsk_u, "y"), Some(Int(3N)))

  let b_struct_close = eval_source(
    "u: {\n x: 2\n for k, v in {a: {d: {x: *1 | int, y: x + 1}}} {\n  close(v.d)\n }\n}\n",
  )
  assert_false(b_struct_close.is_bottom())
  let bsc_u = plan_test_field(b_struct_close, "u").unwrap()
  assert_eq(plan_test_field(bsc_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bsc_u, "y"), Some(Int(3N)))

  let b_alias = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  let t = v\n  t.d\n }\n}\n",
  )
  assert_false(b_alias.is_bottom())
  let ba_u = plan_test_field(b_alias, "u").unwrap()
  assert_eq(plan_test_field(ba_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ba_u, "y"), Some(Int(3N)))

  let b_dynamic = eval_source(
    "u: {\n x: 2\n n: \"d\"\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  v[n]\n }\n}\n",
  )
  assert_false(b_dynamic.is_bottom())
  let bdy_u = plan_test_field(b_dynamic, "u").unwrap()
  assert_eq(plan_test_field(bdy_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bdy_u, "y"), Some(Int(3N)))
  assert_true(plan_test_field(bdy_u, "n") is Some(String(_)))

  let b_empty = eval_source(
    "u: {\n x: *1 | int\n for v in [] {\n  v.d\n }\n}\n",
  )
  assert_false(b_empty.is_bottom())
  let be_u = plan_test_field(b_empty, "u").unwrap()
  assert_eq(plan_test_field(be_u, "x"), Some(Int(1N)))

  let b_false_body = eval_source(
    "u: {\n x: *1 | int\n for v in [{d: {x: 2}}] {\n  if false {v.d}\n }\n}\n",
  )
  assert_false(b_false_body.is_bottom())
  let bf_u = plan_test_field(b_false_body, "u").unwrap()
  assert_eq(plan_test_field(bf_u, "x"), Some(Int(1N)))

  let b_two = eval_source(
    "u1: {x: 2, for v in [{d: {x: *1 | int, y: x + 1}}] {v.d}}\nu2: {x: 4, for v in [{d: {x: *1 | int, y: x + 1}}] {v.d}}\n",
  )
  assert_false(b_two.is_bottom())
  let bt1 = plan_test_field(b_two, "u1").unwrap()
  let bt2 = plan_test_field(b_two, "u2").unwrap()
  assert_eq(plan_test_field(bt1, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bt1, "y"), Some(Int(3N)))
  assert_eq(plan_test_field(bt2, "x"), Some(Int(4N)))
  assert_eq(plan_test_field(bt2, "y"), Some(Int(5N)))

  let nested_sel = eval_source(
    "box: {items: [{children: [{d: {x: *1 | int, y: x + 1}}]}]}\nu: {\n x: 2\n for it in box.items {\n  for ch in it.children {\n   close(ch.d)\n  }\n }\n}\n",
  )
  assert_false(nested_sel.is_bottom())
  let ns_u = plan_test_field(nested_sel, "u").unwrap()
  assert_eq(plan_test_field(ns_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ns_u, "y"), Some(Int(3N)))

  let nested_list = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  for w in [v] {\n   w.d\n  }\n }\n}\n",
  )
  assert_false(nested_list.is_bottom())
  let nl_u = plan_test_field(nested_list, "u").unwrap()
  assert_eq(plan_test_field(nl_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(nl_u, "y"), Some(Int(3N)))

  let shadow_same = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  for v in [{d: {x: *2 | int, y: x + 5}}] {\n   v.d\n  }\n }\n}\n",
  )
  assert_false(shadow_same.is_bottom())
  let ss_u = plan_test_field(shadow_same, "u").unwrap()
  assert_eq(plan_test_field(ss_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ss_u, "y"), Some(Int(7N)))
}

///|
test "batch3a r14 source env list provenance and close rules" {
  // B: list comprehension runtime yields carry per-element rebindable sources.
  let b_empty_front = eval_source(
    "u: {\n for v in [\n  for i in [] {{d: {a: 1}}},\n  {d: {b: 2}},\n  {d: {c: 3}},\n ] {\n  v.d\n }\n}\n",
  )
  assert_false(b_empty_front.is_bottom())
  let bef_u = plan_test_field(b_empty_front, "u").unwrap()
  assert_eq(plan_test_field(bef_u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(bef_u, "c"), Some(Int(3N)))
  assert_true(plan_test_field(bef_u, "a") is None)

  let b_empty_front_conflict = eval_source(
    "u: {\n for v in [\n  for i in [] {{d: {a: 1}}},\n  {d: {b: 2}},\n  {d: {c: 3}},\n ] {\n  v.d\n }\n} & {c: 4}\n",
  )
  assert_true(b_empty_front_conflict.is_bottom())
  assert_eq(b_empty_front_conflict.errors()[0].kind, ValueConflict)

  let b_multi_conflict_a = eval_source(
    "u: {\n for v in [\n  for i in [1, 2] {{d: {a: i}}},\n  {d: {b: 2}},\n ] {\n  v.d\n }\n}\n",
  )
  assert_true(b_multi_conflict_a.is_bottom())
  assert_eq(b_multi_conflict_a.errors()[0].kind, ValueConflict)

  let b_multi_bare = eval_source(
    "u: {\n for v in [\n  for i in [1, 2] {{d: {a: i}}},\n  {d: {b: 2}},\n ] {\n  v\n }\n}\n",
  )
  assert_true(b_multi_bare.is_bottom())
  assert_eq(b_multi_bare.errors()[0].kind, ValueConflict)

  let b_comp_one = eval_source(
    "u: {\n for v in [for i in [1] {{d: {a: i}}}, {d: {b: 2}}] {\n  v.d\n }\n}\n",
  )
  assert_false(b_comp_one.is_bottom())
  let bc1_u = plan_test_field(b_comp_one, "u").unwrap()
  assert_eq(plan_test_field(bc1_u, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(bc1_u, "b"), Some(Int(2N)))

  let b_filter = eval_source(
    "u: {\n x: *1 | int\n for v in [\n  for i in [1, 2] if i > 2 {{d: {a: i}}},\n  {d: {b: 2}},\n ] {\n  v.d\n }\n}\n",
  )
  assert_false(b_filter.is_bottom())
  let bf_u = plan_test_field(b_filter, "u").unwrap()
  assert_eq(plan_test_field(bf_u, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(bf_u, "b"), Some(Int(2N)))
  assert_true(plan_test_field(bf_u, "a") is None)

  let b_middle = eval_source(
    "u: {\n for v in [{d: {a: 1}}, for i in [] {{d: {b: 2}}}, {d: {c: 3}}] {\n  v.d\n }\n}\n",
  )
  assert_false(b_middle.is_bottom())
  let bm_u = plan_test_field(b_middle, "u").unwrap()
  assert_eq(plan_test_field(bm_u, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(bm_u, "c"), Some(Int(3N)))
  assert_true(plan_test_field(bm_u, "b") is None)

  let b_tail = eval_source(
    "u: {\n for v in [{d: {a: 1}}, for i in [] {{d: {b: 2}}}] {\n  v.d\n }\n}\n",
  )
  assert_false(b_tail.is_bottom())
  let bt_u = plan_test_field(b_tail, "u").unwrap()
  assert_eq(plan_test_field(bt_u, "a"), Some(Int(1N)))
  assert_true(plan_test_field(bt_u, "b") is None)

  let b_consecutive = eval_source(
    "u: {\n for v in [\n  for i in [1, 2] if i == 1 {{d: {a: 1}}},\n  for i in [3, 4] if i == 3 {{d: {b: 2}}},\n  {d: {c: 3}},\n ] {\n  v.d\n }\n}\n",
  )
  assert_false(b_consecutive.is_bottom())
  let bco_u = plan_test_field(b_consecutive, "u").unwrap()
  assert_eq(plan_test_field(bco_u, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(bco_u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(bco_u, "c"), Some(Int(3N)))

  let b_equal_values = eval_source(
    "u: {\n for v in [\n  for i in [1, 2] if i == 1 {{d: {a: 1}}},\n  {d: {a: 1}},\n ] {\n  v.d\n }\n}\n",
  )
  assert_false(b_equal_values.is_bottom())
  let bev_u = plan_test_field(b_equal_values, "u").unwrap()
  assert_eq(plan_test_field(bev_u, "a"), Some(Int(1N)))

  let b_named_field = eval_source(
    "xs: [for i in [] {{d: {a: 1}}}, {d: {b: 2}}, {d: {c: 3}}]\nu: {\n for v in xs {\n  v.d\n }\n}\n",
  )
  assert_false(b_named_field.is_bottom())
  let bnf_u = plan_test_field(b_named_field, "u").unwrap()
  assert_eq(plan_test_field(bnf_u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(bnf_u, "c"), Some(Int(3N)))
  assert_true(plan_test_field(bnf_u, "a") is None)

  let b_named_let = eval_source(
    "let xs = [for i in [] {{d: {a: 1}}}, {d: {b: 2}}, {d: {c: 3}}]\nu: {\n for v in xs {\n  v.d\n }\n}\n",
  )
  assert_false(b_named_let.is_bottom())
  let bnl_u = plan_test_field(b_named_let, "u").unwrap()
  assert_eq(plan_test_field(bnl_u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(bnl_u, "c"), Some(Int(3N)))
  assert_true(plan_test_field(bnl_u, "a") is None)

  let b_named_filter = eval_source(
    "xs: [for i in [1, 2] if i > 1 {{d: {a: i}}}, {d: {b: 2}}]\nu: {\n x: *1 | int\n for v in xs {\n  v.d\n }\n}\n",
  )
  assert_false(b_named_filter.is_bottom())
  let bnfilt_u = plan_test_field(b_named_filter, "u").unwrap()
  assert_eq(plan_test_field(bnfilt_u, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(bnfilt_u, "a"), Some(Int(2N)))
  assert_eq(plan_test_field(bnfilt_u, "b"), Some(Int(2N)))

  let b_host_dep = eval_source(
    "u: {\n x: *1 | int\n for v in [{d: {a: x}}, for i in [] {{d: {b: 2}}}] {\n  v.d\n }\n} & {x: 2}\n",
  )
  assert_false(b_host_dep.is_bottom())
  let bhd_u = plan_test_field(b_host_dep, "u").unwrap()
  assert_eq(plan_test_field(bhd_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bhd_u, "a"), Some(Int(2N)))
  assert_true(plan_test_field(bhd_u, "b") is None)

  let b_comp_host_dep = eval_source(
    "u: {\n x: *1 | int\n for v in [for i in [1] {{d: {a: x}}}, for i in [] {{d: {b: 2}}}] {\n  v.d\n }\n} & {x: 2}\n",
  )
  assert_false(b_comp_host_dep.is_bottom())
  let bchd_u = plan_test_field(b_comp_host_dep, "u").unwrap()
  assert_eq(plan_test_field(bchd_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bchd_u, "a"), Some(Int(2N)))
  assert_true(plan_test_field(bchd_u, "b") is None)

  // A: let bindings keep their declaration environment, not the use site.
  let a_file = eval_source(
    "box: {d: {z: 1}}\nlet t = box\nu: {\n box: {d: {z: 2}}\n if true {t.d}\n}\n",
  )
  assert_false(a_file.is_bottom())
  let af_u = plan_test_field(a_file, "u").unwrap()
  assert_eq(plan_test_field(af_u, "z"), Some(Int(1N)))
  let af_box = plan_test_field(af_u, "box").unwrap()
  assert_eq(
    plan_test_field(plan_test_field(af_box, "d").unwrap(), "z"),
    Some(Int(2N)),
  )

  let a_file_conflict = eval_source(
    "box: {d: {z: 1}}\nlet t = box\nu: {\n box: {d: {z: 2}}\n if true {t.d}\n} & {z: 2}\n",
  )
  assert_true(a_file_conflict.is_bottom())
  assert_eq(a_file_conflict.errors()[0].kind, ValueConflict)

  let a_inner_if = eval_source(
    "box: {d: {z: 1}}\nlet t = box\nu: {\n if true {\n  box: {d: {z: 2}}\n  t.d\n }\n}\n",
  )
  assert_false(a_inner_if.is_bottom())
  let aii_u = plan_test_field(a_inner_if, "u").unwrap()
  assert_eq(plan_test_field(aii_u, "z"), Some(Int(1N)))
  let aii_box = plan_test_field(aii_u, "box").unwrap()
  assert_eq(
    plan_test_field(plan_test_field(aii_box, "d").unwrap(), "z"),
    Some(Int(2N)),
  )

  let a_dynamic = eval_source(
    "box: {d: {z: 1}}\nlet t = box\nu: {\n box: {d: {z: 2}}\n n: \"d\"\n if true {t[n]}\n}\n",
  )
  assert_false(a_dynamic.is_bottom())
  let ady_u = plan_test_field(a_dynamic, "u").unwrap()
  assert_eq(plan_test_field(ady_u, "z"), Some(Int(1N)))
  assert_true(plan_test_field(ady_u, "n") is Some(String(_)))

  let a_chain = eval_source(
    "box: {d: {z: 1}}\nlet t = box\nlet s = t\nu: {\n box: {d: {z: 2}}\n if true {s.d}\n}\n",
  )
  assert_false(a_chain.is_bottom())
  let ac_u = plan_test_field(a_chain, "u").unwrap()
  assert_eq(plan_test_field(ac_u, "z"), Some(Int(1N)))

  let a_two = eval_source(
    "box: {d: {z: 1}}\nlet t = box\nu1: {box: {d: {z: 2}}, if true {t.d}}\nu2: {box: {d: {z: 3}}, if true {t.d}}\n",
  )
  assert_false(a_two.is_bottom())
  let a2_1 = plan_test_field(a_two, "u1").unwrap()
  let a2_2 = plan_test_field(a_two, "u2").unwrap()
  assert_eq(plan_test_field(a2_1, "z"), Some(Int(1N)))
  assert_eq(plan_test_field(a2_2, "z"), Some(Int(1N)))
  let a2_b1 = plan_test_field(a2_1, "box").unwrap()
  let a2_b2 = plan_test_field(a2_2, "box").unwrap()
  assert_eq(
    plan_test_field(plan_test_field(a2_b1, "d").unwrap(), "z"),
    Some(Int(2N)),
  )
  assert_eq(
    plan_test_field(plan_test_field(a2_b2, "d").unwrap(), "z"),
    Some(Int(3N)),
  )

  // C: close rules registered with target fields and current body identity.
  let c_proj_q = eval_source(
    "box: {d: {z: 1}}\nu: {\n if true {\n  q: 2\n  close(box.d)\n }\n}\n",
  )
  assert_true(c_proj_q.is_bottom())
  assert_eq(c_proj_q.errors()[0].kind, FieldNotAllowed)

  let c_lit_q = eval_source(
    "u: {\n if true {\n  q: 2\n  close({z: 1})\n }\n}\n",
  )
  assert_true(c_lit_q.is_bottom())
  assert_eq(c_lit_q.errors()[0].kind, FieldNotAllowed)

  let c_outside = eval_source(
    "box: {d: {z: 1}}\nu: {\n q: 2\n if true {close(box.d)}\n}\n",
  )
  assert_false(c_outside.is_bottom())
  let co_u = plan_test_field(c_outside, "u").unwrap()
  assert_eq(plan_test_field(co_u, "q"), Some(Int(2N)))
  assert_eq(plan_test_field(co_u, "z"), Some(Int(1N)))

  let c_swap = eval_source(
    "box: {d: {z: 1}}\nu: {\n if true {\n  close(box.d)\n  q: 2\n }\n}\n",
  )
  assert_true(c_swap.is_bottom())
  assert_eq(c_swap.errors()[0].kind, FieldNotAllowed)

  let c_dynamic = eval_source(
    "box: {d: {z: 1}}\nu: {\n n: \"d\"\n if true {\n  q: 2\n  close(box[n])\n }\n}\n",
  )
  assert_true(c_dynamic.is_bottom())
  assert_eq(c_dynamic.errors()[0].kind, FieldNotAllowed)

  let c_close_vd = eval_source(
    "u: {\n x: 2\n for v in [{d: {x: *1 | int, y: x + 1}}] {\n  q: 2\n  close(v.d)\n }\n}\n",
  )
  assert_true(c_close_vd.is_bottom())
  assert_eq(c_close_vd.errors()[0].kind, FieldNotAllowed)

  let c_withdraw = eval_source(
    "box: {d: {z: 1}}\nu: {\n x: *1 | int\n if false {\n  q: 2\n  close(box.d)\n }\n}\n",
  )
  assert_false(c_withdraw.is_bottom())
  let cw_u = plan_test_field(c_withdraw, "u").unwrap()
  assert_eq(plan_test_field(cw_u, "x"), Some(Int(1N)))
  assert_true(plan_test_field(cw_u, "q") is None)

  let c_after_open = eval_source(
    "box: {d: {x: *1 | int, y: x + 1}}\nu: {\n x: 2\n if true {\n  q: 2\n  (close(box)).d\n }\n}\n",
  )
  assert_false(c_after_open.is_bottom())
  let cao_u = plan_test_field(c_after_open, "u").unwrap()
  assert_eq(plan_test_field(cao_u, "q"), Some(Int(2N)))
  assert_eq(plan_test_field(cao_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(cao_u, "y"), Some(Int(3N)))

  let c_extra = eval_source(
    "box: {d: {z: 1}}\nu: {\n q: 2\n if true {close(box.d)}\n} & {extra: 1}\n",
  )
  assert_true(c_extra.is_bottom())
  assert_eq(c_extra.errors()[0].kind, FieldNotAllowed)
}

///|
test "batch3a r14 extra edge coverage" {
  let b_let_clause = eval_source(
    "u: {\n for v in [for i in [1, 2] let j = i + 1 if j == 3 {{d: {a: j}}}, {d: {b: 2}}] {\n  v.d\n }\n}\n",
  )
  assert_false(b_let_clause.is_bottom())
  let blc_u = plan_test_field(b_let_clause, "u").unwrap()
  assert_eq(plan_test_field(blc_u, "a"), Some(Int(3N)))
  assert_eq(plan_test_field(blc_u, "b"), Some(Int(2N)))

  let b_named_body_dep = eval_source(
    "u: {\n x: *1 | int\n xs: [for i in [1] {{d: {a: x}}}, for i in [] {{d: {b: 2}}}]\n for v in xs {\n  v.d\n }\n} & {x: 2}\n",
  )
  assert_false(b_named_body_dep.is_bottom())
  let bnbd_u = plan_test_field(b_named_body_dep, "u").unwrap()
  assert_eq(plan_test_field(bnbd_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bnbd_u, "a"), Some(Int(2N)))
  assert_true(plan_test_field(bnbd_u, "b") is None)

  let b_bare_let = eval_source(
    "u: {\n for v in [for i in [1, 2] let j = i + 1 if j == 3 {{d: {a: j}}}, {d: {b: 2}}] {\n  v\n }\n}\n",
  )
  assert_false(b_bare_let.is_bottom())
  let bbl_u = plan_test_field(b_bare_let, "u").unwrap()
  let bbl_d = plan_test_field(bbl_u, "d").unwrap()
  assert_eq(plan_test_field(bbl_d, "a"), Some(Int(3N)))
  assert_eq(plan_test_field(bbl_d, "b"), Some(Int(2N)))

  let b_internal_dep = eval_source(
    "u: {\n x: *1 | int\n for v in [for i in [1] {{d: {x: *1 | int, y: x + 1}}}] {\n  v.d\n }\n} & {x: 2}\n",
  )
  assert_false(b_internal_dep.is_bottom())
  let bid_u = plan_test_field(b_internal_dep, "u").unwrap()
  assert_eq(plan_test_field(bid_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(bid_u, "y"), Some(Int(3N)))

  let a_body_let = eval_source(
    "box: {d: {z: 1}}\nu: {\n box: {d: {z: 2}}\n if true {\n  let t = box\n  t.d\n }\n}\n",
  )
  assert_false(a_body_let.is_bottom())
  let abl_u = plan_test_field(a_body_let, "u").unwrap()
  assert_eq(plan_test_field(abl_u, "z"), Some(Int(2N)))

  let a_shadow_used = eval_source(
    "box: {d: {z: 1}}\nlet t = box\nv: t\nu: {\n box: {d: {z: 2}}\n let t = box\n if true {t.d}\n}\n",
  )
  assert_false(a_shadow_used.is_bottom())
  let asu_u = plan_test_field(a_shadow_used, "u").unwrap()
  let asu_v = plan_test_field(a_shadow_used, "v").unwrap()
  assert_eq(plan_test_field(asu_u, "z"), Some(Int(2N)))
  assert_eq(
    plan_test_field(plan_test_field(asu_v, "d").unwrap(), "z"),
    Some(Int(1N)),
  )

  let c_pattern_proj = eval_source(
    "box: {d: {[string]: int, z: 1}}\nu: {\n if true {\n  q: 2\n  close(box.d)\n }\n}\n",
  )
  assert_false(c_pattern_proj.is_bottom())
  let cpp_u = plan_test_field(c_pattern_proj, "u").unwrap()
  assert_eq(plan_test_field(cpp_u, "q"), Some(Int(2N)))
  assert_eq(plan_test_field(cpp_u, "z"), Some(Int(1N)))

  let c_pattern_bad = eval_source(
    "box: {d: {[string]: int, z: 1}}\nu: {\n if true {\n  q: \"s\"\n  close(box.d)\n }\n}\n",
  )
  assert_true(c_pattern_bad.is_bottom())

  let c_pattern_lit = eval_source(
    "u: {\n if true {\n  q: 2\n  close({[string]: int, z: 1})\n }\n}\n",
  )
  assert_false(c_pattern_lit.is_bottom())
  let cpl_u = plan_test_field(c_pattern_lit, "u").unwrap()
  assert_eq(plan_test_field(cpl_u, "q"), Some(Int(2N)))
  assert_eq(plan_test_field(cpl_u, "z"), Some(Int(1N)))

  let c_two_closes = eval_source(
    "b1: {d: {z: 1}}\nb2: {d: {w: 2}}\nu: {\n if true {\n  q: 3\n  close(b1.d)\n  close(b2.d)\n }\n}\n",
  )
  assert_true(c_two_closes.is_bottom())
  assert_eq(c_two_closes.errors()[0].kind, FieldNotAllowed)
}

///|
test "batch3a r14 resource limit propagation" {
  let low = eval_source(
    "u: {\n for v in [for i in [1, 2] {{d: {a: i}}}, {d: {b: 2}}] {\n  v.d\n }\n}\n",
    limits={ ..EvalLimits::default(), max_eval_steps: 8, },
  )
  assert_true(low.is_bottom())
  assert_eq(low.errors()[0].kind, ResourceLimit)
}

///|
test "batch3a r15 unified projected list provenance and yield close groups" {
  let a_box_xs = eval_source(
    "box: {\n xs: [for i in [1] {{d: {x: *1|int, y: x+1}}}]\n}\nu: {\n x: 2\n for v in box.xs { v.d }\n}\n",
  )
  assert_false(a_box_xs.is_bottom())
  let ab_u = plan_test_field(a_box_xs, "u").unwrap()
  assert_eq(plan_test_field(ab_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ab_u, "y"), Some(Int(3N)))
  let ab_box = plan_test_field(a_box_xs, "box").unwrap()
  let ab_xs = match plan_test_field(ab_box, "xs").unwrap() {
    List(l) => l.elems
    _ => fail("expected box.xs list")
  }
  assert_eq(ab_xs.length(), 1)
  let ab_d = plan_test_field(ab_xs[0], "d").unwrap()
  assert_eq(plan_test_field(ab_d, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(ab_d, "y"), Some(Int(2N)))

  let a_conflict = eval_source(
    "box: {\n xs: [for i in [1] {{d: {x: *1|int, y: x+1}}}]\n}\nu: {\n x: 2\n for v in box.xs { v.d }\n} & {y: 2}\n",
  )
  assert_true(a_conflict.is_bottom())
  assert_eq(a_conflict.errors()[0].kind, ValueConflict)

  for
    src in [
      "box: {\n xs: [for i in [1] {{d: {x: *1|int, y: x+1}}}]\n}\nu: {\n x: 2\n for v in box[\"xs\"] { v.d }\n}\n",
      "box: {xs: [for i in [1] {{d: {x: *1|int, y: x+1}}}]}\nxs: box.xs\nu: {\n x: 2\n for v in xs { v.d }\n}\n",
      "box: {xs: [for i in [1] {{d: {x: *1|int, y: x+1}}}]}\nlet t = box.xs\nu: {\n x: 2\n for v in t { v.d }\n}\n",
      "box: {inner: {xs: [for i in [1] {{d: {x: *1|int, y: x+1}}}]}}\nu: {\n x: 2\n n: \"xs\"\n for v in box.inner[n] { v.d }\n}\n",
      "box: {\n xs: [for i in [] {{d: {x: *1|int, y: x+1}}}, for i in [1,2] if i == 1 {{d: {x: *1|int, y: x+1}}}, {d: {x: *1|int, y: x+1}}]\n}\nu: {\n x: 2\n for v in box.xs { v.d }\n}\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let vu = plan_test_field(v, "u").unwrap()
    assert_eq(plan_test_field(vu, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(vu, "y"), Some(Int(3N)))
  }

  let a_two = eval_source(
    "box: {xs: [for i in [1] {{d: {x: *1|int, y: x+1}}}]}\nu1: {\n x: 2\n for v in box.xs { v.d }\n}\nu2: {\n x: 4\n for v in box.xs { v.d }\n}\n",
  )
  assert_false(a_two.is_bottom())
  let u1 = plan_test_field(a_two, "u1").unwrap()
  let u2 = plan_test_field(a_two, "u2").unwrap()
  assert_eq(plan_test_field(u1, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(u1, "y"), Some(Int(3N)))
  assert_eq(plan_test_field(u2, "x"), Some(Int(4N)))
  assert_eq(plan_test_field(u2, "y"), Some(Int(5N)))

  let b_diff = eval_source("u: {\n for v in [{b:2},{c:3}] { close(v) }\n}\n")
  assert_true(b_diff.is_bottom())
  let mut bd_b = false
  let mut bd_c = false
  for e in b_diff.errors() {
    if e.kind == FieldNotAllowed && e.path == ["u", "b"] {
      bd_b = true
    }
    if e.kind == FieldNotAllowed && e.path == ["u", "c"] {
      bd_c = true
    }
  }
  assert_true(bd_b && bd_c)

  let b_diff_proj = eval_source(
    "u: {\n for v in [{d: {b:2}},{d: {c:3}}] { close(v.d) }\n}\n",
  )
  assert_true(b_diff_proj.is_bottom())
  assert_eq(b_diff_proj.errors()[0].kind, FieldNotAllowed)

  let b_diff_rev = eval_source(
    "u: {\n for v in [{c:3},{b:2}] { close(v) }\n}\n",
  )
  assert_true(b_diff_rev.is_bottom())
  assert_eq(b_diff_rev.errors()[0].kind, FieldNotAllowed)

  let b_diff_superset = eval_source(
    "u: {\n for v in [{b:2},{b:2,c:3}] { close(v) }\n}\n",
  )
  assert_true(b_diff_superset.is_bottom())
  assert_eq(b_diff_superset.errors()[0].kind, FieldNotAllowed)

  let b_same = eval_source("u: {\n for v in [{b:2},{b:2}] { close(v) }\n}\n")
  assert_false(b_same.is_bottom())
  let bs_u = plan_test_field(b_same, "u").unwrap()
  assert_eq(plan_test_field(bs_u, "b"), Some(Int(2N)))
  assert_true(plan_test_field(bs_u, "c") is None)

  let b_same_q = eval_source(
    "u: {\n q: 2\n for v in [{b:2},{b:2}] { close(v) }\n}\n",
  )
  assert_false(b_same_q.is_bottom())
  let bsq_u = plan_test_field(b_same_q, "u").unwrap()
  assert_eq(plan_test_field(bsq_u, "q"), Some(Int(2N)))
  assert_eq(plan_test_field(bsq_u, "b"), Some(Int(2N)))

  let b_same_ext = eval_source(
    "u: {\n q: 2\n for v in [{b:2},{b:2}] { close(v) }\n} & {q: 2}\n",
  )
  assert_false(b_same_ext.is_bottom())
  let bse_u = plan_test_field(b_same_ext, "u").unwrap()
  assert_eq(plan_test_field(bse_u, "q"), Some(Int(2N)))
  assert_eq(plan_test_field(bse_u, "b"), Some(Int(2N)))

  let b_two_if = eval_source(
    "u: {\n if true { close({b:2}) }\n if true { close({c:3}) }\n}\n",
  )
  assert_false(b_two_if.is_bottom())
  let bti_u = plan_test_field(b_two_if, "u").unwrap()
  assert_eq(plan_test_field(bti_u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(bti_u, "c"), Some(Int(3N)))

  let b_filter = eval_source(
    "u: {\n for v in [for i in [1,2] if i == 1 {{b:2}}] { close(v) }\n}\n",
  )
  assert_false(b_filter.is_bottom())
  let bf_u = plan_test_field(b_filter, "u").unwrap()
  assert_eq(plan_test_field(bf_u, "b"), Some(Int(2N)))
  assert_true(plan_test_field(bf_u, "c") is None)

  let b_empty = eval_source("u: {\n x: *1|int\n for v in [] { close(v) }\n}\n")
  assert_false(b_empty.is_bottom())
  let be_u = plan_test_field(b_empty, "u").unwrap()
  assert_eq(plan_test_field(be_u, "x"), Some(Int(1N)))

  let b_open = eval_source("u: {\n for v in [{b:2},{c:3}] { v }\n}\n")
  assert_false(b_open.is_bottom())
  let bo_u = plan_test_field(b_open, "u").unwrap()
  assert_eq(plan_test_field(bo_u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(bo_u, "c"), Some(Int(3N)))

  let b_pattern = eval_source(
    "u: {\n for v in [{[string]:int,b:2},{[string]:int,c:3}] { close(v) }\n}\n",
  )
  assert_false(b_pattern.is_bottom())
  let bp_u = plan_test_field(b_pattern, "u").unwrap()
  assert_eq(plan_test_field(bp_u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(bp_u, "c"), Some(Int(3N)))

  let b_same_body_two_close = eval_source(
    "u: {\n for v in [1] {\n  close({b:v})\n  close({c:v})\n }\n}\n",
  )
  assert_false(b_same_body_two_close.is_bottom())
  let bsbtc_u = plan_test_field(b_same_body_two_close, "u").unwrap()
  assert_eq(plan_test_field(bsbtc_u, "b"), Some(Int(1N)))
  assert_eq(plan_test_field(bsbtc_u, "c"), Some(Int(1N)))

  let body_or = eval_source(
    "u: {\n if true {\n  q: 1\n  close({q:1})\n  close({c:2})\n }\n}\n",
  )
  assert_false(body_or.is_bottom())
  let bor_u = plan_test_field(body_or, "u").unwrap()
  assert_eq(plan_test_field(bor_u, "q"), Some(Int(1N)))
  assert_eq(plan_test_field(bor_u, "c"), Some(Int(2N)))

  let nested_open_inner_close = eval_source(
    "u: {\n for i in [1] {\n  b: 1\n  for j in [1] { close({c:1}) }\n }\n}\n",
  )
  assert_true(nested_open_inner_close.is_bottom())
  assert_eq(nested_open_inner_close.errors()[0].kind, FieldNotAllowed)

  let nested_close_inner_close = eval_source(
    "u: {\n for i in [1] {\n  close({b:1})\n  for j in [1] { close({c:1}) }\n }\n}\n",
  )
  assert_false(nested_close_inner_close.is_bottom())
  let nci_u = plan_test_field(nested_close_inner_close, "u").unwrap()
  assert_eq(plan_test_field(nci_u, "b"), Some(Int(1N)))
  assert_eq(plan_test_field(nci_u, "c"), Some(Int(1N)))

  let nested_close_inner_open = eval_source(
    "u: {\n for i in [1] {\n  close({b:1})\n  for j in [1] { c: 1 }\n }\n}\n",
  )
  assert_false(nested_close_inner_open.is_bottom())
  let nco_u = plan_test_field(nested_close_inner_open, "u").unwrap()
  assert_eq(plan_test_field(nco_u, "b"), Some(Int(1N)))
  assert_eq(plan_test_field(nco_u, "c"), Some(Int(1N)))

  let for_inner_if = eval_source(
    "u: {\n for v in [{b:1},{c:1}] {\n  if true { close(v) }\n }\n}\n",
  )
  assert_true(for_inner_if.is_bottom())
  let mut fif_b = false
  let mut fif_c = false
  for e in for_inner_if.errors() {
    if e.kind == FieldNotAllowed && e.path == ["u", "b"] {
      fif_b = true
    }
    if e.kind == FieldNotAllowed && e.path == ["u", "c"] {
      fif_c = true
    }
  }
  assert_true(fif_b && fif_c)

  let inner_two_diff = eval_source(
    "u: {\n for i in [1] {\n  for j in [1,2] {\n   if j == 1 { close({c:1}) }\n   if j == 2 { close({d:1}) }\n  }\n }\n}\n",
  )
  assert_true(inner_two_diff.is_bottom())
  assert_eq(inner_two_diff.errors()[0].kind, FieldNotAllowed)

  let nested_pattern = eval_source(
    "u: {\n for i in [1] {\n  x: 1\n  for j in [1,2] {\n   if j == 1 { close({c:1}) }\n   if j == 2 { close({[string]:int,c:1}) }\n  }\n }\n}\n",
  )
  assert_true(nested_pattern.is_bottom())
  assert_eq(nested_pattern.errors()[0].kind, FieldNotAllowed)

  let nested_outer_close_pattern = eval_source(
    "u: {\n for i in [1] {\n  close({b:1})\n  for j in [1,2] {\n   if j == 1 { close({c:1}) }\n   if j == 2 { close({[string]:int,c:1}) }\n  }\n }\n}\n",
  )
  assert_false(nested_outer_close_pattern.is_bottom())
  let nocp_u = plan_test_field(nested_outer_close_pattern, "u").unwrap()
  assert_eq(plan_test_field(nocp_u, "b"), Some(Int(1N)))
  assert_eq(plan_test_field(nocp_u, "c"), Some(Int(1N)))

  let b35_dynamic = eval_source(
    "#Base: {z: 1}\nu: {if true {#Base, (\"extra\"): 2}}\n",
  )
  assert_false(b35_dynamic.is_bottom())
  let b35d_u = plan_test_field(b35_dynamic, "u").unwrap()
  assert_eq(plan_test_field(b35d_u, "z"), Some(Int(1N)))
  assert_eq(plan_test_field(b35d_u, "extra"), Some(Int(2N)))

  let b35_inline = eval_source("#Base: {z: 1}\nu: {if true {#Base, {y: 2}}}\n")
  assert_false(b35_inline.is_bottom())
  let b35i_u = plan_test_field(b35_inline, "u").unwrap()
  assert_eq(plan_test_field(b35i_u, "z"), Some(Int(1N)))
  assert_eq(plan_test_field(b35i_u, "y"), Some(Int(2N)))

  let close_dynamic = eval_source(
    "u: {if true {close({z: 1}), (\"extra\"): 2}}\n",
  )
  assert_false(close_dynamic.is_bottom())
  let cd_u = plan_test_field(close_dynamic, "u").unwrap()
  assert_eq(plan_test_field(cd_u, "z"), Some(Int(1N)))
  assert_eq(plan_test_field(cd_u, "extra"), Some(Int(2N)))
}

///|
test "R16 list positions merge constraints before computing dependencies" {
  for
    rhs in [
      "[for i in [1] {{x:int,y:x+1}}] & [{x:2}]", "[{x:2}] & [for i in [1] {{x:*1|int,y:x+1}}]",
      "[for v in [{x:int,y:x+1}] {v}] & [{x:2}]", "[...{x:*1|int,y:x+1}] & [{x:2}]",
    ] {
    let result = eval_source("xs: " + rhs + "\nz: xs[0].y")
    assert_false(result.is_bottom())
    assert_eq(plan_test_field(result, "z"), Some(Int(3N)))
    let conflict = eval_source("xs: " + rhs + " & [{y:2}]")
    assert_true(conflict.is_bottom())
    assert_eq(conflict.errors()[0].kind, ValueConflict)
  }
  let unused_elem = eval_source("xs:[for v in [{x:int,y:x+1}] {1}]")
  assert_eq(
    plan_test_field(unused_elem, "xs"),
    Some(List({ elems: [Int(1N)], tail: None, })),
  )
  let cycle = eval_source("xs:[for i in [1] {xs[0]}] & [2]")
  assert_eq(
    plan_test_field(cycle, "xs"),
    Some(List({ elems: [Int(2N)], tail: None, })),
  )
  let bad = eval_source("xs:[for i in [1] {xs[0]+1}] & [2]")
  assert_true(bad.is_bottom())
  assert_eq(bad.errors()[0].kind, ValueConflict)
  assert_true(eval_source("xs:[...2]\nz:xs[0]").is_bottom())
}

///|
test "R16 projected list consumers agree across syntax and scale" {
  let pre = "box:{xs:[for i in [1] {{d:{x:*17|int,y:x+6}}}]}\n"
  for
    body in [
      "box.xs[0].d", "for v in box.xs {v.d}", "for v in [box.xs[0]] {v.d}", "for v in (box.xs & [_]) {v.d}",
    ] {
    let src = pre + "u:{x:41," + body + "}"
    let result = eval_source(src)
    assert_false(result.is_bottom())
    assert_eq(
      plan_test_field(plan_test_field(result, "u").unwrap(), "y"),
      Some(Int(47N)),
    )
    let bad = eval_source(src + " & {y:23}")
    assert_true(bad.is_bottom())
    assert_eq(bad.errors()[0].kind, ValueConflict)
  }
  for n in [2, 10, 25, 50, 100] {
    let data = Array::make(n, "1").join(",")
    let result = eval_source(
      "box:{xs:[for i in [" +
      data +
      "] {{d:{x:*1|int,y:x+1}}}]}\nu:{x:2,for v in box.xs {v.d}}",
    )
    assert_false(result.is_bottom())
    assert_eq(
      plan_test_field(plan_test_field(result, "u").unwrap(), "y"),
      Some(Int(3N)),
    )
  }
}

///|
test "R16 lexical wrappers keep yield ownership" {
  for body in ["close(v)", "{close(v)}", "{{close(v)}}", "{{{close(v)}}}"] {
    let bad = eval_source("u:{for v in [{b:2},{c:3}] {" + body + "}}")
    assert_true(bad.is_bottom())
    assert_eq(bad.errors()[0].kind, FieldNotAllowed)
  }
  let siblings = eval_source(
    "u:{for i in [1,2] {if true{close({b:2})},if true{close({c:3})}}}",
  )
  assert_false(siblings.is_bottom())
  let u = plan_test_field(siblings, "u").unwrap()
  assert_eq(plan_test_field(u, "b"), Some(Int(2N)))
  assert_eq(plan_test_field(u, "c"), Some(Int(3N)))
}

///|
fn plan_raw_field(v : Value, name : String) -> Value? {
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
fn plan_field_not_concrete(v : Value, name : String) -> Bool {
  match plan_raw_field(v, name) {
    Some(fv) =>
      match is_deeply_concrete(fv, EvalBudget::new(EvalLimits::default())) {
        Ok(false) => true
        _ => false
      }
    None => false
  }
}

///|
fn plan_has_error_path(
  errs : Array[CueError],
  kind : CueErrorKind,
  path : Array[String],
) -> Bool {
  for err in errs {
    if err.kind == kind && err.path == path {
      return true
    }
  }
  false
}

///|
test "batch3b disjunction choices preserve constraints and defaults" {
  let choice = "({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int})"
  let rev_choice = "({x: *1 | int, y: *1 | int} | {x: *1 | int, y: x})"
  for
    src in ["u: " + choice + " & {x: 2}\n", "u: " + rev_choice + " & {x: 2}\n"] {
    let result = eval_source(src)
    assert_false(result.is_bottom())
    assert_true(plan_field_not_concrete(result, "u"))
  }
  for expr in [choice, rev_choice] {
    let ok2 = eval_source("u: " + expr + " & {x: 2} & {y: 2}\n")
    assert_false(ok2.is_bottom())
    let u2 = plan_test_field(ok2, "u").unwrap()
    assert_eq(plan_test_field(u2, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u2, "y"), Some(Int(2N)))
    let ok3 = eval_source("u: " + expr + " & {x: 2} & {y: 3}\n")
    assert_false(ok3.is_bottom())
    let u3 = plan_test_field(ok3, "u").unwrap()
    assert_eq(plan_test_field(u3, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u3, "y"), Some(Int(3N)))
  }
  // Default selection and elimination metadata survive distribution.
  let def_value = eval_source("u: (*{x: 1} | {x: 2})\n")
  assert_false(def_value.is_bottom())
  match plan_raw_field(def_value, "u") {
    Some(Disjunction(d)) => {
      assert_false(d.default_eliminated)
      assert_true(d.items.any(fn(item) { item.is_default }))
    }
    _ => fail("expected default disjunction on u")
  }
  assert_eq(
    plan_test_field(plan_test_field(def_value, "u").unwrap(), "x"),
    Some(Int(1N)),
  )
  let def_selected = eval_source("u: (*{x: 1} | {x: 2}) & {x: 1}\n")
  assert_false(def_selected.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(def_selected, "u").unwrap(), "x"),
    Some(Int(1N)),
  )
  let def_eliminated = eval_source("u: (*{x: 1} | {x: 2}) & {x: 2}\n")
  assert_false(def_eliminated.is_bottom())
  match plan_raw_field(def_eliminated, "u") {
    Some(Disjunction(d)) => {
      assert_true(d.default_eliminated)
      assert_eq(d.items.length(), 1)
      assert_false(d.items[0].is_default)
    }
    _ => fail("expected eliminated default disjunction on u")
  }
  assert_eq(
    plan_test_field(plan_test_field(def_eliminated, "u").unwrap(), "x"),
    Some(Int(2N)),
  )
  let def_conflict = eval_source("u: (*{x: 1} | {x: 2}) & {x: 3}\n")
  assert_true(def_conflict.is_bottom())
  assert_eq(def_conflict.errors()[0].kind, ValueConflict)

  // Duplicate fields, single entries, let and aliases keep the plan.
  let dup = eval_source("u: " + choice + "\nu: {x: 2}\n")
  assert_false(dup.is_bottom())
  assert_true(plan_field_not_concrete(dup, "u"))
  let alias_bad = eval_source("A: " + choice + "\nu: A & {x: 2}\n")
  assert_false(alias_bad.is_bottom())
  assert_true(plan_field_not_concrete(alias_bad, "u"))
  let alias_ok = eval_source("A: " + choice + "\nu: A & {x: 2} & {y: 3}\n")
  assert_false(alias_ok.is_bottom())
  let alias_u = plan_test_field(alias_ok, "u").unwrap()
  assert_eq(plan_test_field(alias_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(alias_u, "y"), Some(Int(3N)))
  let let_ok = eval_source("let A = " + choice + "\nu: A & {x: 2} & {y: 3}\n")
  assert_false(let_ok.is_bottom())
  let let_u = plan_test_field(let_ok, "u").unwrap()
  assert_eq(plan_test_field(let_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(let_u, "y"), Some(Int(3N)))
  let ref_ok = eval_source("A: " + choice + "\nB: A\nu: B & {x: 2} & {y: 2}\n")
  assert_false(ref_ok.is_bottom())
  let ref_u = plan_test_field(ref_ok, "u").unwrap()
  assert_eq(plan_test_field(ref_u, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ref_u, "y"), Some(Int(2N)))

  // Direct plan inspection: structural disjunction is PChoice, pure scalar
  // keeps the legacy fast path.
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let struct_or = @syntax.parse_expr("({x: *1 | int, y: x} | {x: 1})").unwrap()
  match ev.plan_term_for_expr(scope, struct_or) {
    Ok(Some(pid)) =>
      match ev.plan_nodes[ev.plan_unwrap_bindings(pid)] {
        PChoice(arms, _) => assert_eq(arms.length(), 2)
        _ => fail("expected PChoice for structural disjunction")
      }
    Ok(None) => fail("structural disjunction fell back to PExpr")
    Err(v) =>
      fail("structural disjunction planning failed: \{v.errors()[0].message}")
  }
  let scalar_or = @syntax.parse_expr("(1 | 2)").unwrap()
  match ev.plan_term_for_expr(scope, scalar_or) {
    Ok(None) => ()
    Ok(Some(_)) => fail("pure scalar disjunction should keep the fast path")
    Err(v) =>
      fail("scalar disjunction planning failed: \{v.errors()[0].message}")
  }
}

///|
test "batch3b choices projects close products and lists" {
  // Product/filter, associativity and swapping.
  let prod = eval_source(
    "u: ({a: 1} | {a: 2}) & ({b: 1} | {b: 2}) & {a: 1, b: 2}\n",
  )
  assert_false(prod.is_bottom())
  let pu = plan_test_field(prod, "u").unwrap()
  assert_eq(plan_test_field(pu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(pu, "b"), Some(Int(2N)))
  for
    src in [
      "u: (({a: 1} | {a: 2}) & ({b: 1} | {b: 2})) & {a: 1, b: 2}\n", "u: ({a: 1} | {a: 2}) & (({b: 1} | {b: 2}) & {a: 1, b: 2})\n",
      "u: ({b: 1} | {b: 2}) & ({a: 1} | {a: 2}) & {a: 1, b: 2}\n",
    ] {
    let r = eval_source(src)
    assert_false(r.is_bottom())
    let u = plan_test_field(r, "u").unwrap()
    assert_eq(plan_test_field(u, "a"), Some(Int(1N)))
    assert_eq(plan_test_field(u, "b"), Some(Int(2N)))
  }
  let nested = eval_source("u: ({x: 1} | ({x: *1 | int} | {x: 3})) & {x: 3}\n")
  assert_false(nested.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(nested, "u").unwrap(), "x"),
    Some(Int(3N)),
  )
  let prod_lim : EvalLimits = {
    ..EvalLimits::default(),
    max_disjunction_branches: 4,
  }
  let boom = eval_source(
    "u: ({a: 1} | {a: 2}) & ({b: 1} | {b: 2} | {b: 3})\n",
    limits=prod_lim,
  )
  assert_true(boom.is_bottom())
  assert_eq(boom.errors()[0].kind, ResourceLimit)

  // Projection target choices resolve liveness/default before selecting the
  // parent, never by later projection constraints.
  for
    src in [
      "u: ({a: 1} | {a: 2}).a & 2\n", "u: ({a: 1, b: 1} | {a: 1, b: 2}).a\n", "u: ([1] | [2])[0] & 2\n",
      "u: ({a: 1} | {b: 2}).a\n", "u: ({a: 1} | {a: 1, b: 2}).a\n", "u: ([1] | [2])[0]\n",
      "u: ({a: {b: 1}} | {a: {b: 2}}).a.b\n",
    ] {
    let r = eval_source(src)
    assert_true(r.is_bottom())
    assert_eq(r.errors()[0].kind, Incomplete)
    assert_true(plan_has_error_path(r.errors(), Incomplete, ["u"]))
  }
  let proj_conflict = eval_source("u: (*{a: 1} | {a: 2}).a & 2\n")
  assert_true(proj_conflict.is_bottom())
  assert_eq(proj_conflict.errors()[0].kind, ValueConflict)
  assert_true(plan_has_error_path(proj_conflict.errors(), ValueConflict, ["u"]))
  let proj_selected = eval_source("u: (({a: 1} | {a: 2}) & {a: 2}).a\n")
  assert_false(proj_selected.is_bottom())
  assert_eq(plan_test_field(proj_selected, "u"), Some(Int(2N)))
  let proj_child = eval_source(
    "u: (*{a: {x: *1 | int, y: x}} | {a: {x: 9}}).a & {x: 2}\n",
  )
  assert_false(proj_child.is_bottom())
  let pcu = plan_test_field(proj_child, "u").unwrap()
  assert_eq(plan_test_field(pcu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(pcu, "y"), Some(Int(2N)))
  let proj_slot = eval_source(
    "u: {a: ({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int})}.a & {x: 2}\n",
  )
  assert_false(proj_slot.is_bottom())
  assert_true(plan_field_not_concrete(proj_slot, "u"))
  let proj_default_list = eval_source("u: (*[1] | [2])[0]\n")
  assert_false(proj_default_list.is_bottom())
  assert_eq(plan_test_field(proj_default_list, "u"), Some(Int(1N)))

  // Equal full target outputs keep all associated source arms.
  let equal_cases : Array[(String, Value?)] = [
    ("u: ({a: 1} | {a: 1}).a\n", Some(Int(1N))),
    ("u: ({a: 1} | {a: 1}).a & 1\n", Some(Int(1N))),
    ("u: (*{a: 1} | *{a: 1}).a\n", Some(Int(1N))),
    ("u: ([1] | [1])[0]\n", Some(Int(1N))),
  ]
  for pair in equal_cases {
    let (src, expected) = pair
    let r = eval_source(src)
    assert_false(r.is_bottom())
    assert_eq(plan_test_field(r, "u"), expected)
  }
  for
    src in [
      "u: ({a: 1} | {a: 1}).a & 2\n", "u: (*{a: 1} | *{a: 1}).a & 2\n", "u: ([1] | [1])[0] & 2\n",
    ] {
    let r = eval_source(src)
    assert_true(r.is_bottom())
    assert_true(
      r.errors().any(fn(e) { e.path == ["u"] && e.kind == ValueConflict }),
    )
  }
  let proj_equal_field = eval_source("u: {a: (({x: 1} | {x: 1}).x)}\n")
  assert_false(proj_equal_field.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(proj_equal_field, "u").unwrap(), "a"),
    Some(Int(1N)),
  )
  let proj_equal_outer = eval_source("u: ({a: 1} | {a: 1}).a | 2\n")
  assert_false(proj_equal_outer.is_bottom())
  assert_true(plan_field_not_concrete(proj_equal_outer, "u"))

  // Whole-list choice distributes before list preparation; element choices
  // distribute only at their own position.
  let list_ok = eval_source("xs: ([1, 2] | [2, 1]) & [1, _]\n")
  assert_false(list_ok.is_bottom())
  assert_eq(
    plan_test_field(list_ok, "xs"),
    Some(List({ elems: [Int(1N), Int(2N)], tail: None, })),
  )
  let list_bad = eval_source("xs: ([1, 2] | [2, 1]) & [1, 1]\n")
  assert_true(list_bad.is_bottom())
  assert_true(list_bad.errors().any(fn(e) { e.kind == ValueConflict }))
  let len_ok1 = eval_source("xs: ([1] | [1, 2]) & [1, 2]\n")
  assert_false(len_ok1.is_bottom())
  assert_eq(
    plan_test_field(len_ok1, "xs"),
    Some(List({ elems: [Int(1N), Int(2N)], tail: None, })),
  )
  let len_ok2 = eval_source("xs: ([1] | [1, 2]) & [1]\n")
  assert_false(len_ok2.is_bottom())
  assert_eq(
    plan_test_field(len_ok2, "xs"),
    Some(List({ elems: [Int(1N)], tail: None, })),
  )
  let elem_bad = eval_source(
    "xs: [({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int})] & [{x: 2}]\n",
  )
  assert_false(elem_bad.is_bottom())
  assert_true(plan_field_not_concrete(elem_bad, "xs"))
  let elem_ok = eval_source(
    "xs: [({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int})] & [{x: 2}] & [{y: 3}]\n",
  )
  assert_false(elem_ok.is_bottom())
  match plan_test_field(elem_ok, "xs") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 1)
      assert_eq(plan_test_field(l.elems[0], "x"), Some(Int(2N)))
      assert_eq(plan_test_field(l.elems[0], "y"), Some(Int(3N)))
    }
    _ => fail("expected list value for xs")
  }

  // Per-arm closure: fields are admitted per arm, never by union.
  let close_x = eval_source("#D: ({x: 1} | {y: 2})\nu: #D & {x: 1}\n")
  assert_false(close_x.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(close_x, "u").unwrap(), "x"),
    Some(Int(1N)),
  )
  let close_y = eval_source("#D: ({x: 1} | {y: 2})\nu: #D & {y: 2}\n")
  assert_false(close_y.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(close_y, "u").unwrap(), "y"),
    Some(Int(2N)),
  )
  let close_union = eval_source("#D: ({x: 1} | {y: 2})\nu: #D & {x: 1, y: 2}\n")
  assert_true(close_union.is_bottom())
  assert_true(
    plan_has_error_path(close_union.errors(), FieldNotAllowed, ["u", "x"]),
  )
  assert_true(
    plan_has_error_path(close_union.errors(), FieldNotAllowed, ["u", "y"]),
  )
  let close_extra = eval_source("#D: ({x: 1} | {y: 2})\nu: #D & {z: 3}\n")
  assert_true(close_extra.is_bottom())
  assert_true(
    close_extra
    .errors()
    .any(fn(e) { e.kind == FieldNotAllowed && e.path == ["u", "z"] }),
  )
  let close_default = eval_source("#D: (*{x: 1} | {y: 2})\nu: #D & {y: 2}\n")
  assert_false(close_default.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(close_default, "u").unwrap(), "y"),
    Some(Int(2N)),
  )
  let close_default2 = eval_source("#D: (*{x: 1} | {y: 2})\nu: #D & {x: 1}\n")
  assert_false(close_default2.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(close_default2, "u").unwrap(), "x"),
    Some(Int(1N)),
  )
  let close_conflict = eval_source("#D: ({x: 1} | {x: 2})\nu: #D & {x: 3}\n")
  assert_true(close_conflict.is_bottom())
  assert_eq(close_conflict.errors()[0].kind, ValueConflict)
  let close_single = eval_source("#D: close({x: 1, y: 2})\nu: #D & {x: 1}\n")
  assert_false(close_single.is_bottom())
  let csu = plan_test_field(close_single, "u").unwrap()
  assert_eq(plan_test_field(csu, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(csu, "y"), Some(Int(2N)))

  // Whitebox close_plan maps each arm to its own closure names and
  // collect_plan_instance_parts rejects an unresolved Choice.
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let expr = @syntax.parse_expr("({x: 1} | {y: 2})").unwrap()
  match ev.plan_term_for_expr(scope, expr) {
    Ok(Some(pid)) => {
      match ev.prepare_plan_instance_roots([pid]) {
        PreparedErr(v, _) => assert_eq(v.errors()[0].kind, InvalidOp)
        PreparedReady(_) => fail("choice must not enter instance preparation")
      }
      match ev.close_plan(pid) {
        Ok(cid) =>
          match ev.plan_nodes[cid] {
            PChoice(arms, _) => {
              assert_eq(arms.length(), 2)
              let mut saw_x = false
              let mut saw_y = false
              for arm in arms {
                match ev.plan_nodes[ev.plan_unwrap_bindings(arm.plan)] {
                  PClosed(_, names) =>
                    if names == ["x"] {
                      saw_x = true
                    } else if names == ["y"] {
                      saw_y = true
                    } else {
                      fail("closed fields came from another arm")
                    }
                  _ => fail("expected per-arm PClosed")
                }
              }
              assert_true(saw_x && saw_y)
            }
            _ => fail("expected close_plan to return PChoice")
          }
        Err(v) => fail("close_plan failed: \{v.errors()[0].message}")
      }
    }
    Ok(None) => fail("expected planned choice expression")
    Err(v) => fail("choice planning failed: \{v.errors()[0].message}")
  }
}

///|
test "batch3b choices isolate instances and schema session derivations" {
  // Shared field choice with different constraints across instances.
  let multi = eval_source(
    "A: ({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int})\n" +
    "u1: A & {x: 2, y: 2}\n" +
    "u2: A & {x: 2, y: 3}\n",
  )
  assert_false(multi.is_bottom())
  let u1 = plan_test_field(multi, "u1").unwrap()
  let u2 = plan_test_field(multi, "u2").unwrap()
  assert_eq(plan_test_field(u1, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(u1, "y"), Some(Int(2N)))
  assert_eq(plan_test_field(u2, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(u2, "y"), Some(Int(3N)))
  let multi_bad = eval_source(
    "A: ({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int})\nu: A & {x: 2}\n",
  )
  assert_false(multi_bad.is_bottom())
  assert_true(plan_field_not_concrete(multi_bad, "u"))

  // Same parent schema session, sequential success/failure/recovery.
  let sf = @syntax.parse_file(
    "#D: ({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int})\n",
  ).unwrap()
  let root = match
    SchemaSession::from_file(sf, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(errs) => fail("schema validate failed: \{errs[0].message}")
  }
  let parent = match root.select_def("#D", Def) {
    Ok(s) => s
    Err(errs) => fail("schema select_def failed: \{errs[0].message}")
  }
  match parent.schema_plan {
    Some(pid) =>
      match parent.ev.plan_nodes[parent.ev.plan_unwrap_bindings(pid)] {
        PChoice(arms, _) => assert_eq(arms.length(), 2)
        _ => fail("select_def did not preserve the choice plan")
      }
    None => fail("select_def dropped schema plan")
  }
  let data2 = @syntax.parse_expr("{x: 2, y: 2}").unwrap()
  let s2 = parent.unify_expr(data2).resolve_for_concrete()
  assert_true(collect_errors(s2).is_empty())
  assert_eq(plan_test_field(s2, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(s2, "y"), Some(Int(2N)))
  let bad = @syntax.parse_expr("{x: 2, y: \"bad\"}").unwrap()
  let s_bad = parent.unify_expr(bad).resolve_for_concrete()
  assert_true(!collect_errors(s_bad).is_empty())
  let data3 = @syntax.parse_expr("{x: 2, y: 3}").unwrap()
  let s3 = parent.unify_expr(data3).resolve_for_concrete()
  assert_true(collect_errors(s3).is_empty())
  assert_eq(plan_test_field(s3, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(s3, "y"), Some(Int(3N)))
  let file = @syntax.parse_file("x: 2\ny: 2\n").unwrap()
  let s_file = parent.unify_file(file).resolve_for_concrete()
  assert_true(collect_errors(s_file).is_empty())
  assert_eq(plan_test_field(s_file, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(s_file, "y"), Some(Int(2N)))
}

///|
test "batch3b recursive schema choices keep optional cycle deferral" {
  let mschema = "#Def: bool | { wrapped_matchn?: matchN(>=1, [{ [string]: #Def }, [...#Def]]) }\n"
  let sf = @syntax.parse_file(mschema).unwrap()
  let sess = match
    SchemaSession::from_file(sf, EvalConfig::default()).validate_schema() {
    Ok(s) => s
    Err(errs) => fail("validate failed: \{errs[0].message}")
  }
  assert_true(collect_errors(sess.schema).is_empty())
  let def_sess = match sess.select_def("#Def", Def) {
    Ok(s) => s
    Err(errs) => fail("select failed: \{errs[0].message}")
  }
  assert_true(collect_errors(def_sess.schema).is_empty())
  let data = @syntax.parse_expr("true").unwrap()
  let unified = def_sess.unify_expr(data)
  assert_true(collect_errors(unified.schema).is_empty())
  let concrete = unified.resolve_for_concrete()
  assert_true(collect_errors(concrete).is_empty())
}

///|
test "batch3b embed choices and close disjunction semantics" {
  // A disjunctive embed keeps its branches and couples references to sibling
  // fields; it must not snapshot a defaulted branch.
  let embed_red = eval_source(
    "u: { ({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int}), x: 2 }\n",
  )
  assert_false(embed_red.is_bottom())
  assert_true(plan_field_not_concrete(embed_red, "u"))
  let embed_y2 = eval_source(
    "u: { ({x: *1 | int, y: x} | {x: *1 | int, y: *1 | int}), x: 2, y: 2 }\n",
  )
  assert_false(embed_y2.is_bottom())
  let eu = plan_test_field(embed_y2, "u").unwrap()
  assert_eq(plan_test_field(eu, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(eu, "y"), Some(Int(2N)))
  let embed_select = eval_source("u: { ({x: 1} | {x: 2}), x: 2 }\n")
  assert_false(embed_select.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(embed_select, "u").unwrap(), "x"),
    Some(Int(2N)),
  )
  let embed_unresolved = eval_source("u: { ({x: 1} | {x: 2}), y: 3 }\n")
  assert_false(embed_unresolved.is_bottom())
  assert_true(plan_field_not_concrete(embed_unresolved, "u"))
  let embed_def = eval_source("#D: { ({x: 1} | {x: 2}) }\nu: #D & {x: 2}\n")
  assert_false(embed_def.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(embed_def, "u").unwrap(), "x"),
    Some(Int(2N)),
  )
  // Direct plan inspection: a struct with a disjunctive embed stays a
  // symbolic host plan; the source choice is resolved at the host boundary
  // instead of snapshotting the host as PExpr.
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let embed_expr = @syntax.parse_expr("{ ({x: 1} | {x: 2}), y: 3 }").unwrap()
  match ev.plan_term_for_expr(scope, embed_expr) {
    Ok(Some(pid)) =>
      match ev.plan_nodes[ev.plan_unwrap_bindings(pid)] {
        PStruct(_) => ()
        _ => fail("expected symbolic PStruct host for disjunctive embed")
      }
    Ok(None) => fail("disjunctive embed fell back to PExpr")
    Err(v) =>
      fail("disjunctive embed planning failed: \{v.errors()[0].message}")
  }

  // close() over a remaining disjunction is an unresolved-disjunction error,
  // both at top level and through an embedded close call. A conjunction that
  // collapses the disjunction, or a struct whose field holds a disjunction,
  // still closes.
  let close_choice = eval_source(
    "u: close({x: 1, y: 2} | {x: 2, y: 3}) & {x: 2}\n",
  )
  assert_true(close_choice.is_bottom())
  assert_eq(close_choice.errors()[0].kind, Incomplete)
  assert_true(plan_has_error_path(close_choice.errors(), Incomplete, ["u"]))
  let close_scalar_choice = eval_source("u: close(1 | 2) & 2\n")
  assert_true(close_scalar_choice.is_bottom())
  assert_eq(close_scalar_choice.errors()[0].kind, Incomplete)
  let close_embed = eval_source("u: { close({x: 1} | {x: 2}), x: 2 }\n")
  assert_true(close_embed.is_bottom())
  assert_eq(close_embed.errors()[0].kind, Incomplete)
  let close_collapsed = eval_source("u: close(({x: 1} | {x: 2}) & {x: 2})\n")
  assert_false(close_collapsed.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(close_collapsed, "u").unwrap(), "x"),
    Some(Int(2N)),
  )
  let close_field_choice = eval_source("u: close({x: *1 | int}) & {x: 2}\n")
  assert_false(close_field_choice.is_bottom())
  let cfu = plan_test_field(close_field_choice, "u").unwrap()
  assert_eq(plan_test_field(cfu, "x"), Some(Int(2N)))
}

///|
fn plan_assert_root_fields(
  src : String,
  root : String,
  fields : Array[(String, Value)],
) -> Unit raise {
  let r = eval_source(src)
  assert_false(r.is_bottom())
  let u = plan_test_field(r, root).unwrap()
  for pair in fields {
    let (name, expected) = pair
    assert_eq(plan_test_field(u, name), Some(expected))
  }
}

///|
fn plan_assert_u_fields(
  src : String,
  fields : Array[(String, Value)],
) -> Unit raise {
  plan_assert_root_fields(src, "u", fields)
}

///|
fn plan_assert_u_child_fields(
  src : String,
  child : String,
  fields : Array[(String, Value)],
) -> Unit raise {
  let r = eval_source(src)
  assert_false(r.is_bottom())
  let u = plan_test_field(r, "u").unwrap()
  let c = plan_test_field(u, child).unwrap()
  for pair in fields {
    let (name, expected) = pair
    assert_eq(plan_test_field(c, name), Some(expected))
  }
}

///|
fn plan_assert_choice_x(src : String, expected : Value?) -> Unit raise {
  let r = eval_source(src)
  assert_false(r.is_bottom())
  match expected {
    Some(v) =>
      assert_eq(plan_test_field(plan_test_field(r, "u").unwrap(), "x"), Some(v))
    None => assert_true(plan_field_not_concrete(r, "u"))
  }
}

///|
fn plan_assert_unresolved_u(src : String) -> Unit raise {
  let r = eval_source(src)
  assert_false(r.is_bottom())
  assert_true(plan_field_not_concrete(r, "u"))
}

///|
fn plan_check_error_path(
  src : String,
  kind : CueErrorKind,
  path : Array[String],
) -> Array[CueError] raise {
  let v = eval_source(src)
  assert_true(v.is_bottom())
  let errs = collect_errors(v)
  assert_true(plan_has_error_path(errs, kind, path))
  errs
}

///|
fn plan_assert_error_path(
  src : String,
  kind : CueErrorKind,
  path : Array[String],
) -> Unit raise {
  ignore(plan_check_error_path(src, kind, path))
}

///|
fn plan_assert_error_message(
  src : String,
  kind : CueErrorKind,
  path : Array[String],
  needle : String,
) -> Unit raise {
  let errs = plan_check_error_path(src, kind, path)
  assert_true(
    errs.any(fn(e) {
      e.kind == kind && e.path == path && e.message.contains(needle)
    }),
  )
}

///|
test "batch3b round2 B39 duplicate defaults keep equivalent selector arms" {
  let ok_cases : Array[(String, Value?)] = [
    ("u: (*{a:1} | *{a:1} | {a:2}).a\n", Some(Int(1N))),
    ("u: (*[1] | *[1] | [2])[0]\n", Some(Int(1N))),
    ("u: (*{a:1} | *{a:1 & int} | {a:2}).a\n", Some(Int(1N))),
    ("u: (*{a:1} | {a:2} | *{a:1}).a\n", Some(Int(1N))),
  ]
  for pair in ok_cases {
    let (src, expected) = pair
    let r = eval_source(src)
    assert_false(r.is_bottom())
    assert_eq(plan_test_field(r, "u"), expected)
  }
  let diff_default = eval_source("u: (*{a:1} | *{a:2} | {a:3}).a\n")
  assert_true(diff_default.is_bottom())
  assert_true(
    plan_has_error_path(collect_errors(diff_default), Incomplete, ["u"]),
  )
}

///|
test "batch3b round2 B40 layered preference tree matches official truth table" {
  let c_choices : Array[String] = [
    "{x:1} | {x:2}", "*{x:1} | {x:2}", "{x:1} | *{x:2}", "*{x:1} | {x:2} | {x:3}",
    "{x:1} | {x:2} | *{x:3}",
  ]
  let b_bases : Array[(String, Array[Value?])] = [
    ("{x:1} | {x:2}", [None, Some(Int(1N)), Some(Int(2N)), None, Some(Int(3N))]),
    ("*{x:1} | {x:2}", [None, None, None, None, Some(Int(3N))]),
  ]
  for base in b_bases {
    let (b_src, expected_list) = base
    for i, c_src in c_choices {
      let expected = expected_list[i]
      let direct = "let b = \{b_src}\nlet c = \{c_src}\nu: (b | *{x:3}) & c\n"
      plan_assert_choice_x(direct, expected)
      let swapped = "let b = \{b_src}\nlet c = \{c_src}\nu: c & (b | *{x:3})\n"
      plan_assert_choice_x(swapped, expected)
    }
  }
  let extra_cases : Array[(String, Value?)] = [
    ("let b = *{x:1} | {x:2}\nu: b | *{x:3}\n", Some(Int(3N))),
    ("let b = *{x:1} | {x:2}\nu: b | {x:3}\n", Some(Int(1N))),
    ("let b = {x:1} | {x:2}\nu: (*b | {x:3})\n", None),
    ("let b = *{x:1} | {x:2}\nu: (*b | {x:3})\n", Some(Int(1N))),
    ("let b = *{x:1} | {x:2}\nu: b & {x:2}\n", Some(Int(2N))),
    ("let b = *{x:1} | {x:2}\nu: (b | *{x:3}) & {x:1|2}\n", None),
    ("let b = *{x:1} | {x:2}\nu: (b | *{x:3}) & {x:3}\n", Some(Int(3N))),
    ("let b = *{x:1} | {x:2}\nu: (b | *{x:3}) & {x:2}\n", Some(Int(2N))),
    ("let b = *{x:1} | {x:2}\nu: (b | *{x:3}) & {x:1}\n", Some(Int(1N))),
    (
      "let b = {x:1} | {x:2}\nlet c = *{x:1} | {x:2}\nu: (b | *{x:3}) & c\n",
      Some(Int(1N)),
    ),
    (
      "let b = {x:1} | {x:2}\nlet c = *{x:1} | {x:2}\nu: (b | {x:3}) & c\n",
      Some(Int(1N)),
    ),
    ("u: (*{x:1} | {x:2}) | *{x:3}\n", Some(Int(3N))),
    ("u: (*{x:1} | {x:2}) | {x:3}\n", Some(Int(1N))),
    ("u: ({x:1} | {x:2}) | *{x:3}\n", Some(Int(3N))),
    ("u: ({x:1} | {x:2}) | {x:3}\n", None),
    ("u: ((*{x:1} | {x:2}) | *{x:3}) & {x:2}\n", Some(Int(2N))),
    ("u: ((*{x:1} | {x:2}) | *{x:3}) & {x:3}\n", Some(Int(3N))),
    ("u: ((*{x:1} | {x:2}) | {x:3}) & {x:1|2}\n", Some(Int(1N))),
    ("u: (*{x:1} | {x:2}) & (*{x:1} | {x:2})\n", Some(Int(1N))),
    ("u: (*{x:1} | {x:2}) & (*{x:2} | {x:3})\n", Some(Int(2N))),
    (
      "let b = *{x:1} | {x:2}\nlet c = *{x:2} | {x:3}\nu: b & c\n",
      Some(Int(2N)),
    ),
    ("let b = *{x:1} | {x:2}\nu: (b | *{x:3}) & (b | *{x:3})\n", Some(Int(3N))),
  ]
  for pair in extra_cases {
    let (src, expected) = pair
    plan_assert_choice_x(src, expected)
  }
  plan_assert_u_fields("u: (*{x:1} | {x:2}) & ({y:1} | *{y:2})\n", [
    ("x", Int(1N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields(
    "let b = *{x:1} | {x:2}\nlet c = *{y:1} | {y:2}\nu: b & c\n",
    [("x", Int(1N)), ("y", Int(1N))],
  )
}

///|
test "batch3b round2 B38 embed choices distribute at host boundaries" {
  let t = "(*{x:*1|int,y:x} | {x:*1|int,y:*1|int})"
  let tnd = "({x:*1|int,y:x} | {x:*1|int,y:*1|int})"
  let ts = "(*{x:*1|int,y:*1|int} | {x:*1|int,y:x})"
  plan_assert_u_fields("u: { \{t} } & {x:2}\n", [("x", Int(2N)), ("y", Int(2N))])
  plan_assert_u_fields("let t = \{t}\nu: {t} & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("#T: \{t}\nu: {#T} & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("u: { if true { \{t} } } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("u: { \{t}, q?: int } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("u: { \{t}, q?: int } & {x:2, q:1}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
    ("q", Int(1N)),
  ])
  plan_assert_u_fields("u: { \{t}, ... } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("u: { \{t}, ... } & {x:2, z:3}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
    ("z", Int(3N)),
  ])
  plan_assert_u_fields("u: { (\{t} & {}) } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  for
    src in [
      "let t = \{t}\nu: {t} & {x:2, y:2}\n",
      "let t = \{ts}\nu: {t} & {x:2, y:2}\n",
      "#T: \{t}\nu: {#T} & {x:2, y:2}\n",
    ] {
    plan_assert_u_fields(src, [("x", Int(2N)), ("y", Int(2N))])
  }
  for
    src in [
      "let t = \{t}\nu: {t} & {x:2, y:3}\n",
      "let t = \{ts}\nu: {t} & {x:2, y:3}\n",
      "#T: \{t}\nu: {#T} & {x:2, y:3}\n",
    ] {
    plan_assert_u_fields(src, [("x", Int(2N)), ("y", Int(3N))])
  }
  plan_assert_u_fields("u: { \{ts} } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(1N)),
  ])
  plan_assert_u_fields("let t = \{ts}\nu: {t} & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(1N)),
  ])
  plan_assert_u_fields("u: { for i in [1] { \{t} } } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("u: { for i in [] { \{t} }, z: 1 }\n", [("z", Int(1N))])
  plan_assert_u_fields("u: { if false { \{t} }, z: 1 }\n", [("z", Int(1N))])
  plan_assert_u_fields("let t = \{t}\nu: { if false { t }, z: 1 }\n", [
    ("z", Int(1N)),
  ])
  plan_assert_u_fields("u: { b: true, if b { \{t} } } & {x:2}\n", [
    ("b", Bool(true)),
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("let t = \{t}\nu: { t, q?: 5 } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("#T: \{t}\nu: { #T, q?: int } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("let t = \{t}\nu: { t, t } & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  for
    src in [
      "let t = \{t}\nu1: {t} & {x:2}\nu2: {t} & {x:3}\n",
      "#T: \{t}\nu1: {#T} & {x:2}\nu2: {#T} & {x:3}\n",
      "let t = \{t}\nu1: {t} & {x:2,y:2}\nu2: {t} & {x:3,y:3}\n",
    ] {
    let r = eval_source(src)
    assert_false(r.is_bottom())
    let u1 = plan_test_field(r, "u1").unwrap()
    assert_eq(plan_test_field(u1, "x"), Some(Int(2N)))
    assert_eq(plan_test_field(u1, "y"), Some(Int(2N)))
    let u2 = plan_test_field(r, "u2").unwrap()
    assert_eq(plan_test_field(u2, "x"), Some(Int(3N)))
    assert_eq(plan_test_field(u2, "y"), Some(Int(3N)))
  }
  for
    src in [
      "u: { \{tnd} } & {x:2}\n",
      "let t = \{tnd}\nu: {t} & {x:2}\n",
      "#T: \{tnd}\nu: {#T} & {x:2}\n",
      "u: { if true { \{tnd} } } & {x:2}\n",
      "u: { \{tnd}, q?: int } & {x:2}\n",
      "u: { (\{tnd} & {}) } & {x:2}\n",
    ] {
    plan_assert_unresolved_u(src)
  }
  plan_assert_error_message(
    "u: { \{t}, q?: int } & {x:2, q:\"bad\"}\n",
    TypeConflict,
    ["u", "q"],
    "conflicting types int and string",
  )
  plan_assert_u_fields("#D: { ({x:1} | {y:2}) }\nu: #D & {x:1}\n", [
    ("x", Int(1N)),
  ])
  plan_assert_u_fields("#D: { ({x:1} | {y:2}) }\nu: #D & {y:2}\n", [
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("#D: { ({x:1,y:1} | {x:2,y:2}) }\nu: #D & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_fields("#D: { ({x:1} | {x:2}) }\nu: #D & {x:2}\n", [
    ("x", Int(2N)),
  ])
  plan_assert_u_fields("#D: { (*{x:1} | {x:2}) }\nu: #D & {x:2}\n", [
    ("x", Int(2N)),
  ])
  plan_assert_u_fields(
    "#D: { ({x:1} | {x:2}), q?: int }\nu: #D & {x:2,q:1}\n",
    [("x", Int(2N)), ("q", Int(1N))],
  )
  let union_errs = plan_check_error_path(
    "#D: { ({x:1} | {y:2}) }\nu: #D & {x:1,y:2}\n",
    FieldNotAllowed,
    ["u", "x"],
  )
  assert_true(plan_has_error_path(union_errs, FieldNotAllowed, ["u", "y"]))
  let z_errs = plan_check_error_path(
    "#D: { ({x:1} | {x:2}) }\nu: #D & {x:2,z:1}\n",
    ValueConflict,
    ["u", "x"],
  )
  assert_true(plan_has_error_path(z_errs, FieldNotAllowed, ["u", "z"]))
  plan_assert_root_fields(
    "#Base: {name: string}\n#A: {type: \"a\", x: int}\n#B: {type: \"b\", y: string}\n#Obj: {\n\t#Base\n\t#A | #B\n}\nitem: #Obj & {name: \"t1\", type: \"b\", y: \"ok\"}\n",
    "item",
    [("name", String("t1")), ("type", String("b")), ("y", String("ok"))],
  )
}

///|
test "batch3b round2 B41 symbolic close builtin" {
  plan_assert_u_child_fields("u: close({a:{x:1}}) & {a:{b:1}}\n", "a", [
    ("x", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_child_fields("u: close({a:{x:1}}) & {a:{y:2}}\n", "a", [
    ("x", Int(1N)),
    ("y", Int(2N)),
  ])
  plan_assert_u_child_fields("u: close({a:{x:1}}) & {a:{x:1,b:1}}\n", "a", [
    ("x", Int(1N)),
    ("b", Int(1N)),
  ])
  let close_cases_1 : Array[(String, Array[(String, Value)])] = [
    ("u: close(*{a:1} | {a:2}) & {b:1}\n", [("a", Int(1N)), ("b", Int(1N))]),
    (
      "u: close(*{a:1} | {a:2}) & {a:1, b:2}\n",
      [("a", Int(1N)), ("b", Int(2N))],
    ),
    ("u: close((*{a:1} | {a:2}) & {a:2})\n", [("a", Int(2N))]),
    ("u: close((*{a:1} | {a:2}) & {a:2}) & {a:2}\n", [("a", Int(2N))]),
    ("u: close(({a:1} | {a:2}) & {a:2})\n", [("a", Int(2N))]),
    (
      "u: close(*{x:*1|int,y:x} | {x:3,y:4})\n",
      [("x", Int(1N)), ("y", Int(1N))],
    ),
    (
      "u: close(*{x:*1|int,y:x} | {x:3,y:4}) & {x:2, y:1}\n",
      [("x", Int(2N)), ("y", Int(1N))],
    ),
    (
      "u: close(*{x:*1|int,y:x} | {x:3,y:4}) & {x:2, y:2}\n",
      [("x", Int(2N)), ("y", Int(2N))],
    ),
    (
      "u: close(*{x:*1|int,y:x} | {x:3,y:4}) & {x:2, y:3}\n",
      [("x", Int(2N)), ("y", Int(3N))],
    ),
    (
      "u: close(*{x:*1|int,y:x} | {x:3,y:4}) & {z:0}\n",
      [("x", Int(1N)), ("y", Int(1N)), ("z", Int(0N))],
    ),
    (
      "u: close(*{x:*1|int,y:x} | {x:3,y:4}) & {x:2, z:0}\n",
      [("x", Int(2N)), ("y", Int(1N)), ("z", Int(0N))],
    ),
    ("u: close(*{x:*1|int,y:x+1} | {x:9})\n", [("x", Int(1N)), ("y", Int(2N))]),
    (
      "u: close(*{x:*1|int,y:x+1} | {x:9}) & {x:7, y:2}\n",
      [("x", Int(7N)), ("y", Int(2N))],
    ),
    (
      "u: close(*{x:*1|int,y:x+1} | {x:9}) & {z:0}\n",
      [("x", Int(1N)), ("y", Int(2N)), ("z", Int(0N))],
    ),
    (
      "u: close(*{a:1} | {a:2}) & {b:1, c:2}\n",
      [("a", Int(1N)), ("b", Int(1N)), ("c", Int(2N))],
    ),
  ]
  for pair in close_cases_1 {
    let (src, fields) = pair
    plan_assert_u_fields(src, fields)
  }
  plan_assert_u_child_fields(
    "u: close(*{a: {x:1}} | {a: {x:2}}) & {a:{x:1}}\n",
    "a",
    [("x", Int(1N))],
  )
  plan_assert_u_fields("u: close(*{a: {x:1}} | {a: {x:2}}) & {b:1}\n", [
    ("b", Int(1N)),
  ])
  plan_assert_u_child_fields(
    "u: close(*{a: {x:1}} | {a: {x:2}}) & {b:1}\n",
    "a",
    [("x", Int(1N))],
  )
  plan_assert_u_child_fields(
    "u: close(*{a: {x:1}} | {a: {x:2}}) & {a:{y:1}}\n",
    "a",
    [("x", Int(1N)), ("y", Int(1N))],
  )
  let close_cases_2 : Array[(String, Array[(String, Value)])] = [
    ("u: close(*{a:1} | {a:2})\n", [("a", Int(1N))]),
    ("u: close({a:1} | {a:1})\n", [("a", Int(1N))]),
    ("u: close({x:1} | {x:1})\n", [("x", Int(1N))]),
    ("u: close((*{a:1} | {a:2}) & {a:2})\n", [("a", Int(2N))]),
    ("u: close({x:*1|int,y:x+1}) & {x:7}\n", [("x", Int(7N)), ("y", Int(8N))]),
    (
      "u: close({x:*1|int,y:x+1}) & {x:7,y:8}\n",
      [("x", Int(7N)), ("y", Int(8N))],
    ),
    (
      "u: close((*{x:*1|int,y:x} | {x:3,y:4})) & {x:2}\n",
      [("x", Int(2N)), ("y", Int(1N))],
    ),
    (
      "u: close((*{x:*1|int,y:x+1} | {x:9})) & {x:7}\n",
      [("x", Int(7N)), ("y", Int(2N))],
    ),
    (
      "u: close((*{x:*1|int,y:x} | {x:9})) & {x:7}\n",
      [("x", Int(7N)), ("y", Int(1N))],
    ),
    ("u: close({x:*1|int,y:x+1})\n", [("x", Int(1N)), ("y", Int(2N))]),
    ("u: { close({x:*1|int,y:x+1}), x:7 }\n", [("x", Int(7N)), ("y", Int(8N))]),
    (
      "u: { close({x:*1|int,y:x+1}), x:7 } & {y:8}\n",
      [("x", Int(7N)), ("y", Int(8N))],
    ),
    ("u: { close(*{a:1} | {a:2}), b:3 }\n", [("a", Int(1N)), ("b", Int(3N))]),
  ]
  for pair in close_cases_2 {
    let (src, fields) = pair
    plan_assert_u_fields(src, fields)
  }
  plan_assert_error_path("u: close(*{a:1} | {a:2}) & {a:2}\n", ValueConflict, [
    "u", "a",
  ])
  plan_assert_error_path(
    "u: close((*{a:1} | {a:2}) & {a:2}) & {b:1}\n",
    FieldNotAllowed,
    ["u", "b"],
  )
  plan_assert_error_path("u: close({a:1} | {a:2}) & {a:2}\n", Incomplete, ["u"])
  plan_assert_error_path(
    "u: close(({a:1} | {a:2}) & {a:2}) & {b:1}\n",
    FieldNotAllowed,
    ["u", "b"],
  )
  plan_assert_error_path(
    "u: close(*{x:*1|int,y:x+1} | {x:9}) & {x:7, y:1}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_error_path(
    "u: close(*{x:*1|int,y:x+1} | {x:9}) & {x:7, y:3}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_error_path(
    "u: close({x:*1|int,y:x+1}) & {z:0}\n",
    FieldNotAllowed,
    ["u", "z"],
  )
  plan_assert_error_path("u: close({a:1}) & {b:1}\n", FieldNotAllowed, [
    "u", "b",
  ])
  plan_assert_error_path("u: close({a:1}) & {a:2}\n", ValueConflict, ["u", "a"])
  plan_assert_error_path("u: close(*{a:1} | *{a:2})\n", Incomplete, ["u"])
  plan_assert_error_path(
    "u: close(*{a:1} | {a:2}) & {a:2, b:1}\n",
    ValueConflict,
    ["u", "a"],
  )
  plan_assert_error_path("u: close(*{a:1} | {a:2}) & {a:2}\n", ValueConflict, [
    "u", "a",
  ])
  plan_assert_error_path(
    "u: close({x:*1|int,y:x}) & {x:2,y:1}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_error_message(
    "u: close(1)\n",
    InvalidArg,
    ["u"],
    "cannot use value (type int) as struct in argument 1 to close",
  )
  plan_assert_error_message(
    "u: close([1])\n",
    InvalidArg,
    ["u"],
    "cannot use value (type list) as struct in argument 1 to close",
  )
  plan_assert_error_path(
    "u: close(*{x:*1|int,y:x} | *{x:2,y:3})\n",
    Incomplete,
    ["u"],
  )
}

///|
fn plan_assert_u_value(src : String, expected : Value) -> Unit raise {
  let r = eval_source(src)
  assert_false(r.is_bottom())
  assert_eq(plan_test_field(r, "u"), Some(expected))
}

///|
test "batch3b round3 B41 R2-A close preserves equivalent plan sources" {
  let a = "{x:*1|int,y:x+1}"
  let b = "{x:*1|int,y:2}"
  let cases : Array[(String, Array[(String, Value)])] = [
    ("u: close(\{a} | \{a}) & {x:7}\n", [("x", Int(7N)), ("y", Int(8N))]),
    ("u: close(\{a} | \{a}) & {x:5}\n", [("x", Int(5N)), ("y", Int(6N))]),
    ("u: close(\{a} | \{a}) & {x:7, y:8}\n", [("x", Int(7N)), ("y", Int(8N))]),
    (
      "let v = (\{a} | \{a})\nu: close(v) & {x:7}\n",
      [("x", Int(7N)), ("y", Int(8N))],
    ),
    (
      "u: {\n if true {\n  close(\{a} | \{a})\n }\n} & {x:7}\n",
      [("x", Int(7N)), ("y", Int(8N))],
    ),
    ("u: close({x:7} & (\{a} | \{a}))\n", [("x", Int(7N)), ("y", Int(8N))]),
    (
      "u: close(({k:1,x:*1|int,y:x+1}|{k:2,x:3,y:0})&{k:1}) & {x:7}\n",
      [("k", Int(1N)), ("x", Int(7N)), ("y", Int(8N))],
    ),
    ("u: close(*\{a} | \{b}) & {x:7}\n", [("x", Int(7N)), ("y", Int(8N))]),
    ("u: close(\{a} | *\{b}) & {x:7}\n", [("x", Int(7N)), ("y", Int(2N))]),
    ("u: close(*\{a} | \{b}) & {x:7, y:2}\n", [("x", Int(7N)), ("y", Int(2N))]),
    ("u: close(\{a} | \{b}) & {x:7, y:2}\n", [("x", Int(7N)), ("y", Int(2N))]),
    ("u: close(\{a} | \{b}) & {x:7, y:8}\n", [("x", Int(7N)), ("y", Int(8N))]),
    (
      "u: close(*{x:*1|int,y:x}|{x:3,y:4}) & {x:2}\n",
      [("x", Int(2N)), ("y", Int(1N))],
    ),
    ("u: close(*{a:1}|{a:2}) & {b:1}\n", [("a", Int(1N)), ("b", Int(1N))]),
  ]
  for pair in cases {
    let (src, fields) = pair
    plan_assert_u_fields(src, fields)
  }
  let cross = eval_source(
    "u1: close(\{a} | \{a}) & {x:7}\nu2: close(\{a} | \{a}) & {x:5}\n",
  )
  assert_false(cross.is_bottom())
  let u1 = plan_test_field(cross, "u1").unwrap()
  let u2 = plan_test_field(cross, "u2").unwrap()
  assert_eq(plan_test_field(u1, "x"), Some(Int(7N)))
  assert_eq(plan_test_field(u1, "y"), Some(Int(8N)))
  assert_eq(plan_test_field(u2, "x"), Some(Int(5N)))
  assert_eq(plan_test_field(u2, "y"), Some(Int(6N)))
  let nested = eval_source("u: { v: close(\{a} | \{a}) } & {x:7}\n")
  assert_false(nested.is_bottom())
  let nu = plan_test_field(nested, "u").unwrap()
  assert_eq(plan_test_field(nu, "x"), Some(Int(7N)))
  let nv = plan_test_field(nu, "v").unwrap()
  assert_eq(plan_test_field(nv, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(nv, "y"), Some(Int(2N)))
  plan_assert_u_child_fields("u: { v: close(\{a} | \{a}) } & {x:7}\n", "v", [
    ("x", Int(1N)),
    ("y", Int(2N)),
  ])
  plan_assert_error_path(
    "u: close(\{a} | \{a}) & {x:7, y:2}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_error_path(
    "u: close(\{a} | \{a}) & {x:7, z:1}\n",
    FieldNotAllowed,
    ["u", "z"],
  )
  for
    src in [
      "u: close(\{a} | \{b}) & {x:7}\n",
      "u: close(\{b} | \{a}) & {x:7}\n",
    ] {
    let r = eval_source(src)
    assert_false(r.is_bottom())
    assert_true(plan_field_not_concrete(r, "u"))
  }
  plan_assert_error_path(
    "u: close(\{a} | \{b}) & {x:7, y:9}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_error_path("u: close(*{a:1}|{a:1}) & {b:1}\n", FieldNotAllowed, [
    "u", "b",
  ])
}

///|
test "batch3b round3 B39 B40 projection reuses layered preference" {
  plan_assert_u_value(
    "let b = {x:1} | {x:2}\nlet c = *{x:1} | {x:2}\nu: ((b | *{x:3}) & c).x\n",
    Int(1N),
  )
  plan_assert_u_value("u: (({x:1}|{x:2}|*{x:3}) & (*{x:1}|{x:2})).x\n", Int(1N))
  plan_assert_u_value(
    "let b = {x:1} | {x:2}\nlet c = *{x:1} | {x:2}\nu: ((b | *{x:3}) & c)[\"x\"]\n",
    Int(1N),
  )
  plan_assert_error_path(
    "let b = *{x:1} | {x:2}\nu: ((b | *{x:3}) & {x:1|2}).x\n",
    Incomplete,
    ["u"],
  )
  plan_assert_u_value("u: ((*{x:1}|{x:2}|*{x:3}) & {x:1|2}).x\n", Int(1N))
  plan_assert_u_value("u: ((*{x:1}|{x:2}|*{x:3}) & {x:1|2})[\"x\"]\n", Int(1N))
  let c_choices : Array[String] = [
    "{x:1} | {x:2}", "*{x:1} | {x:2}", "{x:1} | *{x:2}", "*{x:1} | {x:2} | {x:3}",
    "{x:1} | {x:2} | *{x:3}",
  ]
  let b_bases : Array[(String, Array[Value?])] = [
    ("{x:1} | {x:2}", [None, Some(Int(1N)), Some(Int(2N)), None, Some(Int(3N))]),
    ("*{x:1} | {x:2}", [None, None, None, None, Some(Int(3N))]),
  ]
  for pair in b_bases {
    let (b_src, expected_list) = pair
    for i, c_src in c_choices {
      let expected = expected_list[i]
      for swap in [false, true] {
        let expr = if swap { "c & (b | *{x:3})" } else { "(b | *{x:3}) & c" }
        let direct = "let b = \{b_src}\nlet c = \{c_src}\nu: \{expr}\n"
        plan_assert_choice_x(direct, expected)
        let dot = "let b = \{b_src}\nlet c = \{c_src}\nu: (\{expr}).x\n"
        let idx = "let b = \{b_src}\nlet c = \{c_src}\nu: (\{expr})[\"x\"]\n"
        match expected {
          Some(v) => {
            plan_assert_u_value(dot, v)
            plan_assert_u_value(idx, v)
          }
          None => {
            plan_assert_error_path(dot, Incomplete, ["u"])
            plan_assert_error_path(idx, Incomplete, ["u"])
          }
        }
      }
    }
  }
}

///|
test "batch3b round3 B41 R2-B close argument validation is unified" {
  for
    src in [
      "u: {\n if true {\n  close(({a:1}|{a:2}) & {})\n }\n} & {a:1}\n", "u: close(({a:1}|{a:2}) & {}) & {a:1}\n",
      "u: {if true {close({a:1}|{a:2})}} & {a:1}\n", "u: {\n if true {\n  close({} & ({a:1}|{a:2}))\n }\n} & {a:1}\n",
      "u: {if true {if true {close(({a:1}|{a:2}) & {})}}} & {a:1}\n", "u: {if true {close({} & ({a:1}|{a:2}))}} & {a:1}\n",
    ] {
    plan_assert_error_path(src, Incomplete, ["u"])
  }
  for
    src in [
      "u: close(*1|2)\n", "u: close(*[1]|[2])\n", "u: close(*1|{a:2})\n", "u: close(*1|int)\n",
    ] {
    plan_assert_error_path(src, InvalidArg, ["u"])
  }
  plan_assert_error_message(
    "u: close(_) & {a:2}\n",
    Incomplete,
    ["u"],
    "struct argument must be concrete",
  )
  plan_assert_error_message(
    "u: { if true { close(_) } } & {a:2}\n",
    Incomplete,
    ["u"],
    "struct argument must be concrete",
  )
  plan_assert_u_fields("u: close(*{a:2}|1)\n", [("a", Int(2N))])
  plan_assert_u_fields("u: close(*{x:*1|int,y:x}|{x:3,y:4}) & {x:2}\n", [
    ("x", Int(2N)),
    ("y", Int(1N)),
  ])
  plan_assert_u_fields("u: close(*{a:1}|{a:2}) & {b:1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {if true { close(({a:1}|{a:1}) & {}) }}\n", [
    ("a", Int(1N)),
  ])
  plan_assert_error_path("u: close(*{a:1}|{a:1}) & {b:1}\n", FieldNotAllowed, [
    "u", "b",
  ])
  plan_assert_error_path(
    "u: {if true { close(*{a:1}|{a:1}) }} & {b:1}\n",
    FieldNotAllowed,
    ["u", "b"],
  )
  let cross = eval_source(
    "u1: close(({a:1}|{a:2}) & {}) & {a:1}\nu2: close({a:1}) & {a:1}\n",
  )
  assert_true(cross.is_bottom())
  assert_true(plan_has_error_path(collect_errors(cross), Incomplete, ["u1"]))
  let shadow = eval_source("close: {a:1}\nu: close\n")
  assert_false(shadow.is_bottom())
  let su = plan_test_field(shadow, "u").unwrap()
  assert_eq(plan_test_field(su, "a"), Some(Int(1N)))
}

///|
test "batch3b round3 close keeps equivalent sources as plan arms" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let expr = @syntax.parse_expr("close({x:*1|int,y:x+1} | {x:*1|int,y:x+1})").unwrap()
  match ev.plan_term_for_expr(scope, expr) {
    Ok(Some(pid)) =>
      match ev.demand_close_term(pid) {
        DemandCloseReady(closed) => {
          let cur = ev.plan_unwrap_bindings(closed)
          match ev.plan_nodes[cur] {
            PChoice(arms, _) => {
              assert_eq(arms.length(), 2)
              let pids : Array[Int32] = []
              for arm in arms {
                match ev.plan_nodes[ev.plan_unwrap_bindings(arm.plan)] {
                  PShallowClosed(inner, names) => {
                    assert_eq(names, ["x", "y"])
                    pids.push(ev.plan_unwrap_bindings(inner))
                  }
                  _ => fail("expected shallow-closed arm source")
                }
              }
              assert_true(pids[0] != pids[1])
            }
            _ => fail("expected choice of closed sources")
          }
          match
            ev.plan_term_for_expr(scope, @syntax.parse_expr("{x:7}").unwrap()) {
            Ok(Some(spid)) =>
              match ev.normalize_meet([closed, spid]) {
                Ok(met) => {
                  match ev.plan_nodes[ev.plan_unwrap_bindings(met)] {
                    PChoice(arms, _) => assert_eq(arms.length(), 2)
                    _ => fail("expected distributed close choice in meet")
                  }
                  match ev.materialize_plan_outcome(met) {
                    PlanReady(v, _) => {
                      assert_eq(plan_test_field(v, "x"), Some(Int(7N)))
                      assert_eq(plan_test_field(v, "y"), Some(Int(8N)))
                    }
                    PlanPending => fail("unexpected pending meet")
                  }
                }
                Err(_) => fail("meet normalization failed")
              }
            Ok(None) => fail("expected struct plan for meet")
            Err(_) => fail("struct plan failed")
          }
        }
        DemandCloseWaiting => fail("unexpected waiting close demand")
        DemandCloseFailed(_) => fail("unexpected close failure")
      }
    Ok(None) => fail("expected plan term for close expression")
    Err(_) => fail("plan failed")
  }
}

///|
test "batch3b round4 structural projection keeps fields" {
  for
    src in [
      "u:close(({d:{y:2}}|{d:{y:2}}).d)&{}\n", "u:close(({d:{y:2}}|{d:{y:2}}).d)\n",
      "u:{}&close(({d:{y:2}}|{d:{y:2}}).d)\n", "u:({d:{y:2}}|{d:{y:2}}).d&{}\n",
      "u:close(({d:{y:2}}|{d:{y:2}})[\"d\"])&{}\n", "u:close(({d:{y:2}}).d)&{}\n",
      "let a = ({d:{y:2}}|{d:{y:2}})\nu:close(a.d)&{}\n", "u:{if true {close(({d:{y:2}}|{d:{y:2}}).d)}}&{}\n",
      "u:close(({({d:{y:2}}|{d:{y:2}})}|{d:{y:2}}).d)&{}\n", "u:close(({({d:{y:2}}|{d:{y:2}})}|{d:{y:2}})[\"d\"])&{}\n",
      "u:close(({({d:{y:2}}|{d:{y:2}})}|{d:{y:2}}).d)\n", "u:{}&close(({({d:{y:2}}|{d:{y:2}})}|{d:{y:2}}).d)\n",
    ] {
    plan_assert_u_fields(src, [("y", Int(2N))])
  }
  let multi = eval_source(
    "u:close(({d:{y:2,z:{q:3},arr:[1,2]}}|{d:{y:2,z:{q:3},arr:[1,2]}}).d)&{}\n",
  )
  assert_false(multi.is_bottom())
  let mu = plan_test_field(multi, "u").unwrap()
  assert_eq(plan_test_field(mu, "y"), Some(Int(2N)))
  assert_eq(
    plan_test_field(plan_test_field(mu, "z").unwrap(), "q"),
    Some(Int(3N)),
  )
  match plan_test_field(mu, "arr") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(l.elems[0], Int(1N))
      assert_eq(l.elems[1], Int(2N))
    }
    _ => fail("expected projected arr list")
  }
  let nested_arr = eval_source(
    "u:close(({d:{y:[1,{z:2}]}}|{d:{y:[1,{z:2}]}}).d)&{}\n",
  )
  assert_false(nested_arr.is_bottom())
  match plan_test_field(plan_test_field(nested_arr, "u").unwrap(), "y") {
    Some(List(l)) =>
      match l.elems[1] {
        Struct(sv) => assert_eq(plan_test_field(Struct(sv), "z"), Some(Int(2N)))
        _ => fail("expected nested struct in projected list")
      }
    _ => fail("expected projected nested list")
  }
  let two = eval_source(
    "u1: close(({d:{y:2}}|{d:{y:2}}).d) & {}\nu2: close(({d:{y:3}}|{d:{y:3}}).d) & {}\n",
  )
  assert_false(two.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(two, "u1").unwrap(), "y"),
    Some(Int(2N)),
  )
  assert_eq(
    plan_test_field(plan_test_field(two, "u2").unwrap(), "y"),
    Some(Int(3N)),
  )
  plan_assert_error_path(
    "u: close(({d:{y:2}}|{d:{y:2}}).d) & {q:1}\n",
    FieldNotAllowed,
    ["u", "q"],
  )
  let a2_let = eval_source(
    "let a = ({d:{y:2}}|{d:{y:2}})\nu: close(({a}|{d:{y:2}}).d) & {}\n",
  )
  assert_false(a2_let.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(a2_let, "u").unwrap(), "y"),
    Some(Int(2N)),
  )
  let a2_embed = eval_source(
    "u: {if true {close(({({d:{y:2}}|{d:{y:2}})}|{d:{y:2}}).d)}} & {}\n",
  )
  assert_false(a2_embed.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(a2_embed, "u").unwrap(), "y"),
    Some(Int(2N)),
  )
}

///|
test "batch3b round4 projection slot and selected host invariants" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  match ev.plan_term_for_expr(scope, @syntax.parse_expr("{d:{y:2}}").unwrap()) {
    Ok(Some(pid)) =>
      match ev.prepare_plan_instance_roots([pid]) {
        PreparedReady(prep) => {
          let mut d_index : Int32 = -1
          for i, g in prep.slot_groups {
            if g.name == "d" {
              d_index = i
            }
          }
          assert_true(d_index >= 0)
          match ev.projection_slot_term(prep, d_index) {
            ProjectionTerms(slot_pid) =>
              match ev.materialize_plan_outcome(slot_pid) {
                PlanReady(v, _) => {
                  assert_false(v.is_bottom())
                  assert_eq(plan_test_field(v, "y"), Some(Int(2N)))
                }
                PlanPending => fail("projection slot pending")
              }
            ProjectionPending
            | ProjectionFailed(_)
            | ProjectionAbsent
            | ProjectionUnsupported
            | ProjectionSlot(_, _) => fail("projection slot did not resolve")
          }
          match ev.force_prepared_slot(prep, d_index) {
            PlanReady(v, _) => {
              assert_false(v.is_bottom())
              assert_eq(plan_test_field(v, "y"), Some(Int(2N)))
            }
            PlanPending => fail("force prepared slot pending")
          }
        }
        PreparedErr(_, _) => fail("struct literal instance preparation failed")
      }
    Ok(None) => fail("expected plan for struct literal")
    Err(_) => fail("struct literal planning failed")
  }
  match
    ev.plan_term_for_expr(
      scope,
      @syntax.parse_expr("({d:{y:2}}|{d:{y:2}}).d").unwrap(),
    ) {
    Ok(Some(pid)) => {
      let cur = ev.plan_unwrap_bindings(pid)
      match ev.plan_nodes[cur] {
        PProjection(target, path) =>
          match ev.resolve_projection(target, path) {
            ProjectionTerms(resolved) =>
              match ev.materialize_plan_outcome(resolved) {
                PlanReady(v, _) => {
                  assert_false(v.is_bottom())
                  assert_eq(plan_test_field(v, "y"), Some(Int(2N)))
                }
                PlanPending => fail("resolved projection pending")
              }
            ProjectionPending
            | ProjectionFailed(_)
            | ProjectionAbsent
            | ProjectionUnsupported
            | ProjectionSlot(_, _) =>
              fail("A1 projection did not resolve to a field plan")
          }
        _ => fail("expected PProjection for selector expression")
      }
    }
    Ok(None) => fail("expected plan for projection expression")
    Err(_) => fail("projection planning failed")
  }
  match ev.plan_term_for_expr(scope, @syntax.parse_expr("{x:1}").unwrap()) {
    Ok(Some(host_root)) => {
      let roots = [host_root]
      let s0 : Array[(String, Int32)] = [("k", 0)]
      let s1 : Array[(String, Int32)] = [("k", 1)]
      let p0_res = ev.selected_host_plan(roots, s0)
      let p1_res = ev.selected_host_plan(roots, s1)
      match p0_res {
        Ok(p0) =>
          match p1_res {
            Ok(p1) => {
              assert_true(p0 != p1)
              let p0_again = match ev.selected_host_plan(roots, s0) {
                Ok(p) => p
                Err(_) => fail("selected host cache lookup failed")
              }
              assert_eq(p0_again, p0)
              match ev.plan_nodes[ev.plan_unwrap_bindings(p0)] {
                PSelectedHost(r0, sel0) => {
                  assert_eq(r0.length(), 1)
                  assert_eq(sel0.length(), 1)
                  let (k0, o0) = sel0[0]
                  assert_eq(k0, "k")
                  assert_eq(o0, 0)
                }
                _ => fail("expected PSelectedHost for first selection")
              }
              match ev.plan_nodes[ev.plan_unwrap_bindings(p1)] {
                PSelectedHost(r1, sel1) => {
                  assert_eq(r1.length(), 1)
                  assert_eq(sel1.length(), 1)
                  let (k1, o1) = sel1[0]
                  assert_eq(k1, "k")
                  assert_eq(o1, 1)
                }
                _ => fail("expected PSelectedHost for second selection")
              }
            }
            Err(_) => fail("second selected host plan failed")
          }
        Err(_) => fail("first selected host plan failed")
      }
      let merged = plan_merge_selection_pairs([("k", 0)], [("k", 1)])
      assert_eq(merged.length(), 1)
      let (mk, mo) = merged[0]
      assert_eq(mk, "k")
      assert_eq(mo, 1)
      let pref0 = plan_participant_prefix(3, 0)
      let pref1 = plan_participant_prefix(3, 1)
      let rebased = plan_rebase_selection_pairs(3, 1, [
        ("\{pref0}/x", 1),
        ("other", 2),
      ])
      assert_eq(rebased.length(), 2)
      let (rk0, ro0) = rebased[0]
      assert_eq(rk0, "\{pref1}/x")
      assert_eq(ro0, 1)
      let (rk1, ro1) = rebased[1]
      assert_eq(rk1, "other")
      assert_eq(ro1, 2)
    }
    Ok(None) => fail("expected plan for host struct")
    Err(_) => fail("host struct planning failed")
  }
  match
    ev.plan_term_for_expr(scope, @syntax.parse_expr("{a:1,b:{c:2}}").unwrap()) {
    Ok(Some(root_pid)) =>
      match
        ev.resolve_structural_origin(CandidateHostSelection([root_pid], [])) {
        StructuralOriginReady(host_pid) => {
          match ev.plan_nodes[ev.plan_unwrap_bindings(host_pid)] {
            PSelectedHost(host_roots, _) => assert_true(host_roots.length() > 0)
            _ => fail("expected PSelectedHost structural origin")
          }
          match ev.collect_plan_instance_parts([host_pid]) {
            Ok(parts) => {
              let (participants, _, _, _) = parts
              assert_true(participants.length() > 0)
            }
            Err(_) => fail("structural host origin had no participants")
          }
          match ev.prepare_plan_instance_roots([host_pid]) {
            PreparedReady(prep) =>
              match ev.force_prepared_instance(prep) {
                PlanReady(v, _) => {
                  assert_false(v.is_bottom())
                  assert_eq(plan_test_field(v, "a"), Some(Int(1N)))
                  let b = plan_test_field(v, "b").unwrap()
                  assert_eq(plan_test_field(b, "c"), Some(Int(2N)))
                }
                PlanPending => fail("structural origin force pending")
              }
            PreparedErr(_, _) => fail("structural origin prepare failed")
          }
        }
        StructuralOriginWaiting =>
          fail("structural origin unexpectedly waiting")
        StructuralOriginFailed(_) => fail("structural origin failed")
      }
    Ok(None) => fail("expected plan for structural origin root")
    Err(_) => fail("structural origin root planning failed")
  }
  match ev.resolve_structural_origin(CandidateOpaque) {
    StructuralOriginFailed(_) => ()
    _ => fail("opaque structural origin must not resolve")
  }
  match
    ev.plan_term_for_expr(
      scope,
      @syntax.parse_expr("({d:{y:2}}|{d:{y:2}}).d").unwrap(),
    ) {
    Ok(Some(proj_pid)) =>
      match ev.prepare_plan_instance_roots([proj_pid]) {
        PreparedReady(_) => fail("unresolved projection entered instance prep")
        PreparedErr(v, _) => assert_eq(v.errors()[0].kind, InvalidOp)
      }
    Ok(None) | Err(_) => fail("projection origin planning failed")
  }
  match
    ev.plan_term_for_expr(scope, @syntax.parse_expr("close({a:1})").unwrap()) {
    Ok(Some(close_pid)) => {
      let cur = ev.plan_unwrap_bindings(close_pid)
      match ev.plan_nodes[cur] {
        PCloseArg(_) => ()
        _ => fail("expected unresolved PCloseArg")
      }
      match ev.prepare_plan_instance_roots([close_pid]) {
        PreparedReady(_) => fail("unresolved close arg entered instance prep")
        PreparedErr(v, _) => assert_eq(v.errors()[0].kind, InvalidOp)
      }
    }
    Ok(None) | Err(_) => fail("close arg planning failed")
  }
}

///|
test "batch3b round4 close recomputes dependent fields" {
  for
    src in [
      "u: close(({({x:*1|int,y:x}|{x:*1|int,y:x})}|{x:3})&{x:1|7}) & {x:7}\n", "let c = ({({x:*1|int,y:x}|{x:*1|int,y:x})}|{x:3})&{x:1|7}\nu: close(c) & {x:7}\n",
      "u: {if true {close(({({x:*1|int,y:x}|{x:*1|int,y:x})}|{x:3})&{x:1|7})}} & {x:7}\n",
    ] {
    plan_assert_u_fields(src, [("x", Int(7N)), ("y", Int(7N))])
  }
  plan_assert_u_fields(
    "u: close(({({x:*1|int,y:x+1}|{x:*1|int,y:x+1})}|{x:3})&{x:1|7}) & {x:7}\n",
    [("x", Int(7N)), ("y", Int(8N))],
  )
  plan_assert_u_fields(
    "u: close(({({x:*1|int,y:x+1}|{x:*1|int,y:x+1})}|{x:3})&{x:1|7}) & {x:7,y:8}\n",
    [("x", Int(7N)), ("y", Int(8N))],
  )
  plan_assert_error_path(
    "u: close(({({x:*1|int,y:x+1}|{x:*1|int,y:x+1})}|{x:3})&{x:1|7}) & {x:7,y:2}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_unresolved_u(
    "u: close(({({x:*1|int,y:x+1}|{x:*1|int,y:2})}|{x:3})&{x:1|7}) & {x:7}\n",
  )
  plan_assert_error_path(
    "u: close(({({x:*1|int,a:x,b:x}|{x:*1|int,a:x,b:1})}|{x:3})&{x:1|7}) & {x:7}\n",
    Incomplete,
    ["u"],
  )
  plan_assert_u_fields(
    "u: close(({({x:*1|int,y:x+1}|{x:*1|int,y:2})}|{x:3})&{x:1|7}) & {x:7,y:8}\n",
    [("x", Int(7N)), ("y", Int(8N))],
  )
  plan_assert_u_fields(
    "u: close(({({x:*1|int,y:x+1}|{x:*1|int,y:2})}|{x:3})&{x:1|7}) & {x:7,y:2}\n",
    [("x", Int(7N)), ("y", Int(2N))],
  )
  let two = eval_source(
    "u1: close(({({x:*1|int,y:x}|{x:*1|int,y:x})}|{x:3})&{x:1|7}) & {x:7}\n" +
    "u2: close(({({x:*1|int,y:x}|{x:*1|int,y:x})}|{x:3})&{x:1|7}) & {x:5}\n",
  )
  assert_true(two.is_bottom())
  assert_true(
    collect_errors(two).any(fn(e) {
      e.kind == ValueConflict && e.path.length() > 0 && e.path[0] == "u2"
    }),
  )
}

///|
test "batch3b round4 structural target rejection" {
  for
    src in [
      "u: ({({d:{a:1}}|{d:{a:2}})}).d & {a:1}\n", "u: ({({d:{a:1}}|{d:{a:2}})})[\"d\"] & {a:1}\n",
      "u: {a:1} & ({({d:{a:1}}|{d:{a:2}})}).d\n", "k: \"d\"\nu: ({({d:{a:1}}|{d:{a:2}})})[k] & {a:1}\n",
      "u: ({({d:{a:1}}|{d:{a:2}})}).d\n", "u: ({(*{d:{a:1}}|*{d:{a:2}})}).d\n", "u: ({if true {({d:{a:1}}|{d:{a:2}})}}).d & {a:1}\n",
      "u: ({({({d:{a:1}}|{d:{a:2}})})}).d & {a:1}\n", "u: close({if true {({a:1}|{a:2})}}) & {a:1}\n",
      "u: close({if true {({a:1}|{a:2})}}) & {a:2}\n", "u: {a:1} & close({if true {({a:1}|{a:2})}})\n",
      "let x = {if true {({a:1}|{a:2})}}\nu: close(x) & {a:1}\n", "u: close({for i in [1] {({a:1}|{a:2})}}) & {a:1}\n",
      "u: {if true {close({if true {({a:1}|{a:2})}})}} & {a:1}\n", "u: {if true {{close({if true {({a:1}|{a:2})}})}}} & {a:1}\n",
    ] {
    plan_assert_error_path(src, Incomplete, ["u"])
  }
  for
    src in [
      "u: ({(*{d:{a:1}}|{d:{a:2}})}).d\n", "u: ({({d:{a:1}}|{d:{a:1}})}).d\n",
    ] {
    plan_assert_u_fields(src, [("a", Int(1N))])
  }
  for
    src in [
      "u: close({if false {({a:1}|{a:2})}})\n", "u: close({for i in [] {({a:1}|{a:2})}})\n",
    ] {
    let r = eval_source(src)
    assert_false(r.is_bottom())
    match plan_test_field(r, "u") {
      Some(Struct(sv)) => assert_eq(sv.fields.length(), 0)
      _ => fail("expected empty struct for closed empty embed")
    }
  }
}

///|
test "batch3b round4 close equivalent embedded arms" {
  for
    src in [
      "u: close({({a:1}|{a:1})}) & {a:1}\n", "u: {a:1} & close({({a:1}|{a:1})})\n",
      "u: close({({a:1}|{a:1})})\n", "let x = ({a:1}|{a:1})\nu: close({x}) & {a:1}\n",
      "u: close({if true {({a:1}|{a:1})}}) & {a:1}\n", "u: {if true {close({({a:1}|{a:1})})}} & {a:1}\n",
      "u: {if true {close({if true {({a:1}|{a:1})}})}} & {a:1}\n", "u: {if true {{close({({a:1}|{a:1})})}}} & {a:1}\n",
      "u: close({({a:1}|{a:1}), b?:2}) & {a:1}\n",
    ] {
    plan_assert_u_fields(src, [("a", Int(1N))])
  }
  plan_assert_u_fields("u: close({({a:1}|{a:1}), b?:2}) & {a:1, b:2}\n", [
    ("a", Int(1N)),
    ("b", Int(2N)),
  ])
  plan_assert_u_fields("u: close({[string]: int, ({a:1}|{a:1})}) & {b:1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_child_fields(
    "u: close({({a:{x:1}}|{a:{x:1}})}) & {a:{y:2}}\n",
    "a",
    [("x", Int(1N)), ("y", Int(2N))],
  )
  plan_assert_u_child_fields(
    "u: close({({a:{x:1}}|{a:{x:1}})}) & {a:{x:1}}\n",
    "a",
    [("x", Int(1N))],
  )
  plan_assert_error_path(
    "u: close({({a:1}|{a:1})}) & {b:1}\n",
    FieldNotAllowed,
    ["u", "b"],
  )
  plan_assert_error_path("u: close({({a:1}|{a:1})}) & {a:2}\n", ValueConflict, [
    "u", "a",
  ])
  plan_assert_error_path(
    "u: close({({a:1}|{a:1}), b?:2}) & {c:1}\n",
    FieldNotAllowed,
    ["u", "c"],
  )
  plan_assert_u_fields("u: close({({z:3}|{z:3})}) & {z:3}\n", [("z", Int(3N))])
  let two = eval_source(
    "u1: close({({a:1}|{a:1})}) & {a:1}\nu2: close({({a:2}|{a:2})}) & {a:2}\n",
  )
  assert_false(two.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(two, "u1").unwrap(), "a"),
    Some(Int(1N)),
  )
  assert_eq(
    plan_test_field(plan_test_field(two, "u2").unwrap(), "a"),
    Some(Int(2N)),
  )
}

///|
test "batch3b round4 pending siblings and budget propagation" {
  let p_sibling = "u: {\n x: 2\n c: close(({d:{y:x}}|{d:{y:x}}).d)\n}\n"
  plan_assert_u_fields(p_sibling, [("x", Int(2N))])
  plan_assert_u_child_fields(p_sibling, "c", [("y", Int(2N))])
  plan_assert_u_fields(
    "u: {\n x: 2\n if true { close(({d:{y:x}}|{d:{y:x}}).d) }\n}\n",
    [("x", Int(2N)), ("y", Int(2N))],
  )
  let p_forward = "u: {\n c: close(({d:{y:x}}|{d:{y:x}}).d)\n x: 2\n}\n"
  plan_assert_u_fields(p_forward, [("x", Int(2N))])
  plan_assert_u_child_fields(p_forward, "c", [("y", Int(2N))])
  let p_b_sibling = "u: {\n x: 2\n v: ({({d:{y:x}}|{d:{y:x}})}).d\n}\n"
  plan_assert_u_fields(p_b_sibling, [("x", Int(2N))])
  plan_assert_u_child_fields(p_b_sibling, "v", [("y", Int(2N))])
  let p_let_chain = "u: {\n a: x\n x: 2\n c: close(({d:{y:a}}|{d:{y:a}}).d)\n}\n"
  plan_assert_u_fields(p_let_chain, [("a", Int(2N)), ("x", Int(2N))])
  plan_assert_u_child_fields(p_let_chain, "c", [("y", Int(2N))])
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 2, }
  let low = eval_source(
    "u: close(({d:{y:2}}|{d:{y:2}}).d) & {}\n",
    limits=low_steps,
  )
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))
  let low_branch : EvalLimits = {
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  }
  let branch = eval_source(
    "u: close(({d:{y:2}}|{d:{y:3}}).d) & {}\n",
    limits=low_branch,
  )
  assert_true(branch.is_bottom())
  assert_true(collect_errors(branch).any(fn(e) { e.kind == ResourceLimit }))
}

///|
fn round5_plan_expr(ev : Evaluator, scope : Scope, src : String) -> Int32 raise {
  match ev.plan_term_for_expr(scope, @syntax.parse_expr(src).unwrap()) {
    Ok(Some(pid)) => pid
    Ok(None) => fail("round5 expected plan: \{src}")
    Err(_) => fail("round5 plan failed: \{src}")
  }
}

///|
fn round5_check_host_tree(
  ev : Evaluator,
  tree : PlanPreferenceTree,
) -> Unit raise {
  let leaves = match ev.resolve_plan_preference_leaves(tree, 0, []) {
    Ok(ls) => ls
    Err(_) => fail("round5 host tree leaves failed")
  }
  assert_eq(leaves.length(), 4)
  let mut saw_a3 = false
  let mut saw_a5 = false
  let mut saw_b7 = false
  let mut saw_b11 = false
  for leaf in leaves {
    match leaf.origin {
      CandidateHostSelection(roots, sel) => {
        assert_true(roots.length() > 0)
        let mut host_sel_count = 0
        for pair in sel {
          if pair.0 != "__sentinel__" {
            host_sel_count += 1
          }
        }
        assert_eq(host_sel_count, 2)
      }
      _ => fail("round5 host leaf origin must be host selection")
    }
    assert_eq(leaf.decision_path.length(), 2)
    assert_false(leaf.value.is_bottom())
    let a_val = plan_test_field(leaf.value, "a")
    let b_val = plan_test_field(leaf.value, "b")
    if a_val == Some(Int(3N)) {
      saw_a3 = true
    } else if a_val == Some(Int(5N)) {
      saw_a5 = true
    } else {
      fail("round5 host leaf missing a in 3/5")
    }
    if b_val == Some(Int(7N)) {
      saw_b7 = true
    } else if b_val == Some(Int(11N)) {
      saw_b11 = true
    } else {
      fail("round5 host leaf missing b in 7/11")
    }
    let q = plan_test_field(leaf.value, "q").unwrap()
    assert_eq(plan_test_field(q, "r"), Some(Int(1N)))
    match plan_test_field(leaf.value, "sib") {
      Some(List(l)) => {
        assert_eq(l.elems.length(), 2)
        assert_eq(l.elems[0], Int(1N))
        assert_eq(l.elems[1], Int(2N))
      }
      _ => fail("round5 host leaf missing sib list")
    }
    match ev.resolve_structural_origin(leaf.origin) {
      StructuralOriginReady(origin_pid) =>
        match ev.materialize_candidate_result(origin_pid).outcome {
          PlanReady(v, _) => {
            assert_false(v.is_bottom())
            assert_eq(plan_test_field(v, "a"), a_val)
            assert_eq(plan_test_field(v, "b"), b_val)
            let oq = plan_test_field(v, "q").unwrap()
            assert_eq(plan_test_field(oq, "r"), Some(Int(1N)))
            match plan_test_field(v, "sib") {
              Some(List(l)) => {
                assert_eq(l.elems.length(), 2)
                assert_eq(l.elems[0], Int(1N))
                assert_eq(l.elems[1], Int(2N))
              }
              _ => fail("round5 replayed host missing sib list")
            }
          }
          PlanPending => fail("round5 host origin replay pending")
        }
      StructuralOriginWaiting => fail("round5 host origin waiting")
      StructuralOriginFailed(_) => fail("round5 host origin failed")
    }
  }
  assert_true(saw_a3 && saw_a5 && saw_b7 && saw_b11)
}

///|
fn round5_assert_eval_state(ev : Evaluator) -> Unit raise {
  assert_true(ev.plan_choice_request is None)
  assert_eq(ev.plan_choice_selection.get("__sentinel__"), Some(7))
  assert_false(ev.plan_pending)
  assert_eq(ev.plan_active_instance_id, 23)
  assert_eq(ev.plan_eval_depth, 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
}

///|
test "batch3b round5 child fork ownership stays below parent" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let parent_pid = round5_plan_expr(ev, scope, "{x: 9, d: {({x: 1} | {x: 1})}}")
  let parent_res = ev.materialize_candidate_result(parent_pid)
  assert_true(parent_res.own_fork_tree is None)
  match parent_res.outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(plan_test_field(v, "x"), Some(Int(9N)))
      assert_eq(
        plan_test_field(plan_test_field(v, "d").unwrap(), "x"),
        Some(Int(1N)),
      )
    }
    PlanPending => fail("round5 parent materialization pending")
  }
  let child_pid = round5_plan_expr(ev, scope, "{({x: 1} | {x: 1})}")
  let child_res = ev.materialize_candidate_result(child_pid)
  match child_res.own_fork_tree {
    Some(tree) => {
      let leaves = match ev.resolve_plan_preference_leaves(tree, 0, []) {
        Ok(ls) => ls
        Err(_) => fail("round5 child tree leaves failed")
      }
      assert_true(leaves.length() > 0)
      for leaf in leaves {
        match leaf.origin {
          CandidateHostSelection(_, _) => ()
          _ => fail("round5 child leaf origin must be host selection")
        }
        match ev.resolve_structural_origin(leaf.origin) {
          StructuralOriginReady(origin_pid) =>
            match ev.materialize_plan_outcome(origin_pid) {
              PlanReady(ov, _) => {
                assert_false(ov.is_bottom())
                assert_eq(plan_test_field(ov, "x"), Some(Int(1N)))
              }
              PlanPending => fail("round5 child origin replay pending")
            }
          StructuralOriginWaiting => fail("round5 child origin waiting")
          StructuralOriginFailed(_) => fail("round5 child origin failed")
        }
      }
    }
    None => fail("round5 child host must own its fork tree")
  }
  let dup_src = "{x: 9, d: {({x: 1} | {x: 1})}} | {x: 9, d: {({x: 1} | {x: 1})}}"
  let dup_pid = round5_plan_expr(ev, scope, dup_src)
  let dup_res = ev.materialize_candidate_result(dup_pid)
  match dup_res.outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(plan_test_field(v, "x"), Some(Int(9N)))
      assert_eq(
        plan_test_field(plan_test_field(v, "d").unwrap(), "x"),
        Some(Int(1N)),
      )
    }
    PlanPending => fail("round5 duplicate host materialization pending")
  }
  match ev.build_plan_preference_tree(dup_pid) {
    Ok(PlanPrefBuildReady(tree)) => {
      let leaves = match ev.resolve_plan_preference_leaves(tree, 0, []) {
        Ok(ls) => ls
        Err(_) => fail("round5 duplicate leaves failed")
      }
      assert_true(leaves.length() > 0)
      for leaf in leaves {
        assert_false(leaf.value.is_bottom())
        assert_eq(plan_test_field(leaf.value, "x"), Some(Int(9N)))
        assert_eq(
          plan_test_field(plan_test_field(leaf.value, "d").unwrap(), "x"),
          Some(Int(1N)),
        )
        match ev.resolve_structural_origin(leaf.origin) {
          StructuralOriginReady(origin_pid) => {
            match ev.plan_regular_names(origin_pid) {
              Ok(names) =>
                assert_true(names.contains("x") && names.contains("d"))
              Err(_) => fail("round5 origin names failed")
            }
            match ev.materialize_plan_outcome(origin_pid) {
              PlanReady(ov, _) => {
                assert_false(ov.is_bottom())
                assert_eq(plan_test_field(ov, "x"), Some(Int(9N)))
                assert_eq(
                  plan_test_field(plan_test_field(ov, "d").unwrap(), "x"),
                  Some(Int(1N)),
                )
              }
              PlanPending => fail("round5 duplicate origin replay pending")
            }
          }
          StructuralOriginWaiting => fail("round5 duplicate origin waiting")
          StructuralOriginFailed(_) => fail("round5 duplicate origin failed")
        }
      }
    }
    Ok(PlanPrefBuildPending) => fail("round5 duplicate tree pending")
    Ok(PlanPrefBuildFailed(_)) => fail("round5 duplicate tree failed")
    Err(_) => fail("round5 duplicate tree build error")
  }
}

///|
test "batch3b round5 host decisions own tree and child fork isolation" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let host_src = "{ (*{a: 3} | {a: 5}), (*{b: 7} | {b: 11}), q: {({r: 1} | {r: 1})}, sib: [1, 2] }"
  let host_pid = round5_plan_expr(ev, scope, host_src)
  let host_res = ev.materialize_candidate_result(host_pid)
  match host_res.own_fork_tree {
    Some(tree) => round5_check_host_tree(ev, tree)
    None => fail("round5 host with two embeds must own fork tree")
  }
  match host_res.outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      let resolved = resolve_default(v, EvalBudget::new(EvalLimits::default()))
      assert_false(resolved.is_bottom())
      assert_eq(plan_test_field(resolved, "a"), Some(Int(3N)))
      assert_eq(plan_test_field(resolved, "b"), Some(Int(7N)))
      assert_eq(
        plan_test_field(plan_test_field(resolved, "q").unwrap(), "r"),
        Some(Int(1N)),
      )
    }
    PlanPending => fail("round5 host materialization pending")
  }
  let host_swap_src = "{ sib: [1, 2], q: {({r: 1} | {r: 1})}, (*{b: 7} | {b: 11}), (*{a: 3} | {a: 5}) }"
  let host_swap_pid = round5_plan_expr(ev, scope, host_swap_src)
  let host_swap_res = ev.materialize_candidate_result(host_swap_pid)
  match host_swap_res.own_fork_tree {
    Some(tree) => round5_check_host_tree(ev, tree)
    None => fail("round5 swapped host must own fork tree")
  }
  for
    src in [
      "u: { (*{a: 3} | {a: 5}), (*{b: 7} | {b: 11}), q: {({r: 1} | {r: 1})}, sib: 5 }\n",
      "u: { sib: 5, q: {({r: 1} | {r: 1})}, (*{b: 7} | {b: 11}), (*{a: 3} | {a: 5}) }\n",
    ] {
    plan_assert_u_fields(src, [("a", Int(3N)), ("b", Int(7N)), ("sib", Int(5N))])
    plan_assert_u_child_fields(src, "q", [("r", Int(1N))])
  }
  let two = eval_source(
    "u1: { (*{a: 3} | {a: 5}), q: {({r: 1} | {r: 1})} }\nu2: { (*{a: 7} | {a: 9}), q: {({r: 2} | {r: 2})} }\n",
  )
  assert_false(two.is_bottom())
  let u1 = plan_test_field(two, "u1").unwrap()
  let u2 = plan_test_field(two, "u2").unwrap()
  assert_eq(plan_test_field(u1, "a"), Some(Int(3N)))
  assert_eq(
    plan_test_field(plan_test_field(u1, "q").unwrap(), "r"),
    Some(Int(1N)),
  )
  assert_eq(plan_test_field(u2, "a"), Some(Int(7N)))
  assert_eq(
    plan_test_field(plan_test_field(u2, "q").unwrap(), "r"),
    Some(Int(2N)),
  )
  let deep_src = "let t = {p: 9, q: {p: 7, r: {({p: 5} | {p: 5})}}}\nu: t | t\n"
  let deep = eval_source(deep_src)
  assert_false(deep.is_bottom())
  let du = plan_test_field(deep, "u").unwrap()
  assert_eq(plan_test_field(du, "p"), Some(Int(9N)))
  let dq = plan_test_field(du, "q").unwrap()
  assert_eq(plan_test_field(dq, "p"), Some(Int(7N)))
  assert_eq(
    plan_test_field(plan_test_field(dq, "r").unwrap(), "p"),
    Some(Int(5N)),
  )
  plan_assert_u_value(
    "let t = {p: 9, q: {p: 7, r: {({p: 5} | {p: 5})}}}\nu: (((t | t).q).r).p\n",
    Int(5N),
  )
  plan_assert_error_path(
    "u: ({x: 9, d: {({x: 1} | {x: 1})}} | {x: 8, d: {({x: 1} | {x: 1})}}).x\n",
    Incomplete,
    ["u"],
  )
  plan_assert_error_path(
    "u: close({x: 9, d: {({x: 1} | {x: 1})}} | {x: 8, d: {({x: 1} | {x: 1})}})\n",
    Incomplete,
    ["u"],
  )
  plan_assert_u_value(
    "u: ({x: 9, d: {({x: 1} | {x: 1})}} | {x: 9, d: {({x: 1} | {x: 1})}}).x & 9\n",
    Int(9N),
  )
  plan_assert_error_path(
    "u: ({x: 9, d: {({x: 1} | {x: 1})}} | {x: 9, d: {({x: 1} | {x: 1})}}).x & 1\n",
    ValueConflict,
    ["u"],
  )
  let future_src = "let t = {p: 13, q: {({x: *1 | int, y: x + 1} | {x: *1 | int, y: x + 1})}}\nu: close(t | t) & {q: {x: 7}}\n"
  plan_assert_u_fields(future_src, [("p", Int(13N))])
  plan_assert_u_child_fields(future_src, "q", [("x", Int(7N)), ("y", Int(8N))])
  plan_assert_u_value(
    "let t = {p: 13, q: {({x: *1 | int, y: x + 1} | {x: *1 | int, y: x + 1})}}\nu: (t | t).q.x\n",
    Int(1N),
  )
  plan_assert_error_path(
    "let t = {p: 13, q: {({x: *1 | int, y: x + 1} | {x: *1 | int, y: x + 1})}}\nu: close(t | t) & {q: {x: 7, y: 2}}\n",
    ValueConflict,
    ["u", "q", "y"],
  )
}

///|
test "batch3b round5 eval frame restoration across exits" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  ev.plan_choice_selection.set("__sentinel__", 7)
  ev.plan_active_instance_id = 23
  round5_assert_eval_state(ev)
  let fail_pid = round5_plan_expr(ev, scope, "{x: 1} & {x: 2}")
  round5_assert_eval_state(ev)
  let steps0 = ev.budget.steps_used()
  let fail_res = ev.materialize_candidate_result(fail_pid)
  match fail_res.outcome {
    PlanReady(v, _) => assert_true(v.is_bottom())
    PlanPending => fail("round5 failure probe unexpectedly pending")
  }
  assert_true(fail_res.own_fork_tree is None)
  assert_true(ev.budget.steps_used() > steps0)
  round5_assert_eval_state(ev)
  let host_pid = round5_plan_expr(
    ev, scope, "{ (*{a: 3} | {a: 5}), (*{b: 7} | {b: 11}), q: {({r: 1} | {r: 1})}, sib: [1, 2] }",
  )
  round5_assert_eval_state(ev)
  let steps1 = ev.budget.steps_used()
  let trap_seen : Ref[Bool] = { val: false, }
  let request_clean : Ref[Bool] = { val: false, }
  let pending_clean : Ref[Bool] = { val: false, }
  let (ok_res, trapped) = ev.budget.with_matcher_fatal_trap(fn() {
    let res = ev.materialize_candidate_result(host_pid)
    trap_seen.val = ev.budget.matcher_fatal_trap is Some(_)
    request_clean.val = ev.plan_choice_request is None
    pending_clean.val = !ev.plan_pending
    res
  })
  assert_true(trap_seen.val)
  assert_true(request_clean.val)
  assert_true(pending_clean.val)
  assert_true(trapped.is_empty())
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.budget.steps_used() > steps1)
  match ok_res.own_fork_tree {
    Some(tree) => round5_check_host_tree(ev, tree)
    None => fail("round5 trapped host lost own tree")
  }
  round5_assert_eval_state(ev)
  let cyc_pid = match ev.alloc_plan(PList([])) {
    Ok(id) => id
    Err(_) => fail("round5 cyclic list allocation failed")
  }
  ev.plan_nodes[cyc_pid] = PListSources([cyc_pid])
  round5_assert_eval_state(ev)
  let steps_wait = ev.budget.steps_used()
  let wait_res = ev.materialize_candidate_result(cyc_pid)
  assert_true(wait_res.outcome is PlanPending)
  assert_true(wait_res.own_fork_tree is None)
  assert_true(ev.budget.steps_used() > steps_wait)
  round5_assert_eval_state(ev)
  let low_limits : EvalLimits = { ..EvalLimits::default(), max_depth: 3, }
  let ev_low = Evaluator::new_with_config(EvalConfig::new(limits=low_limits))
  let scope_low = ev_low.new_scope(None)
  ev_low.plan_choice_selection.set("__sentinel__", 7)
  ev_low.plan_active_instance_id = 23
  let low_pid = round5_plan_expr(
    ev_low, scope_low, "{x: 1, d: {e: {f: {g: {({z: 1} | {z: 1})}}}}}",
  )
  round5_assert_eval_state(ev_low)
  let low_steps = ev_low.budget.steps_used()
  let low_res = ev_low.materialize_candidate_result(low_pid)
  match low_res.outcome {
    PlanReady(v, _) => assert_true(v.is_bottom())
    PlanPending => fail("round5 low depth probe unexpectedly pending")
  }
  assert_true(ev_low.budget.steps_used() >= low_steps)
  round5_assert_eval_state(ev_low)
  let sibling_pid = round5_plan_expr(ev_low, scope_low, "{z: 2}")
  match ev_low.materialize_candidate_result(sibling_pid).outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(plan_test_field(v, "z"), Some(Int(2N)))
    }
    PlanPending => fail("round5 sibling materialization pending")
  }
  round5_assert_eval_state(ev_low)
}

///|
test "batch3b round6 projection target progress and bounds" {
  let ev_chk = Evaluator::new_with_config(EvalConfig::default())
  let scope_chk = ev_chk.new_scope(None)
  let min_src = "({x: 9, if false {({a: 1} | {a: 2})}}).x"
  let pid_chk = round5_plan_expr(ev_chk, scope_chk, min_src)
  let cur = ev_chk.plan_unwrap_bindings(pid_chk)
  match ev_chk.plan_nodes[cur] {
    PProjection(target, path) => {
      assert_eq(path.length(), 1)
      let tgt = ev_chk.plan_unwrap_bindings(target)
      match
        ev_chk.resolve_structural_target(tgt, StructuralTargetForProjection) {
        StructuralTargetReady(data) => {
          assert_true(data.structural_single)
          assert_eq(ev_chk.plan_unwrap_bindings(data.source_term), tgt)
        }
        StructuralTargetWaiting => fail("round6 structural target waiting")
        StructuralTargetFailed(_) => fail("round6 structural target failed")
      }
    }
    _ => fail("round6 expected projection plan")
  }
  let ev_min = Evaluator::new_with_config(EvalConfig::default())
  let pid_min = round5_plan_expr(ev_min, ev_min.new_scope(None), min_src)
  let s0 = ev_min.budget.steps_used()
  let res_min = ev_min.materialize_candidate_result(pid_min)
  let d_min = ev_min.budget.steps_used() - s0
  match res_min.outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(v, Int(9N))
    }
    PlanPending => fail("round6 minimal pending")
  }
  assert_true(d_min > 0 && d_min < 400)
  let long_src = "({x: 9, if false {({a: 1} | {a: 2})}, if false {({b: 1} | {b: 2})}, if false {({c: 1} | {c: 2})}}).x"
  let ev_long = Evaluator::new_with_config(EvalConfig::default())
  let pid_long = round5_plan_expr(ev_long, ev_long.new_scope(None), long_src)
  let s1 = ev_long.budget.steps_used()
  let res_long = ev_long.materialize_candidate_result(pid_long)
  let d_long = ev_long.budget.steps_used() - s1
  match res_long.outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(v, Int(9N))
    }
    PlanPending => fail("round6 long pending")
  }
  assert_true(d_long > d_min && d_long < 500)
  assert_true(d_long <= d_min * 3)
  let swap_src = "({if false {({a: 1} | {a: 2})}, x: 9}).x"
  let ev_swap = Evaluator::new_with_config(EvalConfig::default())
  let pid_swap = round5_plan_expr(ev_swap, ev_swap.new_scope(None), swap_src)
  let s2 = ev_swap.budget.steps_used()
  let res_swap = ev_swap.materialize_candidate_result(pid_swap)
  let d_swap = ev_swap.budget.steps_used() - s2
  match res_swap.outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(v, Int(9N))
    }
    PlanPending => fail("round6 swap pending")
  }
  assert_true(d_swap > 0 && d_swap < 400)
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 20, }
  let low = eval_source(
    "u: ({x: 9, if false {({a: 1} | {a: 2})}}).x\n",
    limits=low_steps,
  )
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))
  plan_assert_error_path(
    "let t = {x: 9, d: {x: 1, if true {({a: 1} | {a: 2})}}}\nu: (t | t).d.x\n",
    Incomplete,
    ["u"],
  )
  plan_assert_error_path(
    "u: ({x: 9, if false {unknown_name}}).x\n",
    UndefinedRef,
    ["u"],
  )
  let ev_p = Evaluator::new_with_config(EvalConfig::default())
  let scope_p = ev_p.new_scope(None)
  ev_p.plan_choice_selection.set("__sentinel__", 7)
  ev_p.plan_active_instance_id = 23
  let cyc_pid = match ev_p.alloc_plan(PList([])) {
    Ok(id) => id
    Err(_) => fail("round6 cyclic list allocation failed")
  }
  ev_p.plan_nodes[cyc_pid] = PListSources([cyc_pid])
  let wait_res = ev_p.materialize_candidate_result(cyc_pid)
  assert_true(wait_res.outcome is PlanPending)
  round5_assert_eval_state(ev_p)
  let p_pid = round5_plan_expr(ev_p, scope_p, min_src)
  let p_res = ev_p.materialize_candidate_result(p_pid)
  match p_res.outcome {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(v, Int(9N))
    }
    PlanPending => fail("round6 pending recovery materialization pending")
  }
  round5_assert_eval_state(ev_p)
}

///|
test "batch3b round6 inactive fork projection variants" {
  plan_assert_u_value(
    "u: ({x: 9, if false {({a: 1} | {a: 2})}})[\"x\"]\n",
    Int(9N),
  )
  plan_assert_u_value(
    "k: \"x\"\nu: ({x: 9, if false {({a: 1} | {a: 2})}})[k]\n",
    Int(9N),
  )
  plan_assert_u_value("u: ({if false {({a: 1} | {a: 2})}, x: 9}).x\n", Int(9N))
  plan_assert_u_value(
    "let t = {x: 9, d: {x: 1, if false {({a: 1} | {a: 2})}}}\nu: (t | t).d.x\n",
    Int(1N),
  )
  plan_assert_u_value(
    "let t = {x: 9, d: {x: 1, for i in [] {({a: 1} | {a: 2})}}}\nu: (t | t).d.x\n",
    Int(1N),
  )
  plan_assert_u_value(
    "u: ({x: 9, d: {x: 1, for i in [1, 2] if i > 5 {({a: 1} | {a: 2})}}}).d.x\n",
    Int(1N),
  )
  for
    src in [
      "flag: false\nu: ({x: 9, if flag {({a: 1} | {a: 2})}}).x\n", "flag: *false | bool\nu: ({x: 9, if flag {({a: 1} | {a: 2})}}).x\n",
      "u: ({x: 9, flag: *false | bool, if flag {({a: 1} | {a: 2})}}).x\n", "u: ({x: 9, flag: *true | bool, if flag {({a: 1} | {a: 2})}} & {flag: false}).x\n",
    ] {
    plan_assert_u_value(src, Int(9N))
  }
  for
    src in [
      "flag: true\nu: ({x: 9, if flag {({a: 1} | {a: 2})}}).x\n", "flag: *true | bool\nu: ({x: 9, if flag {({a: 1} | {a: 2})}}).x\n",
      "u: ({x: 9, flag: *false | bool, if flag {({a: 1} | {a: 2})}} & {flag: true}).x\n",
      "let t = {x: 9, d: {x: 1, if true {({a: 1} | {a: 2})}}}\nu: (t | t).d.x\n",
      "u: ({x: 9, d: {x: 1, for i in [6] if i > 5 {({a: 1} | {a: 2})}}}).d.x\n",
      "let t = {x: 9, if true {({a: 1} | {a: 2})}, d: {x: 1, if false {({b: 1} | {b: 2})}}}\nu: (t | t).d.x\n",
      "let t = {x: 9, flag: *false | bool, d: {x: 1, if flag {({a: 1} | {a: 2})}}}\nu: ((t & {flag: true}) | (t & {flag: true})).d.x\n",
    ] {
    plan_assert_error_path(src, Incomplete, ["u"])
  }
  plan_assert_u_value(
    "let t = {x: 9, if true {({a: 1} | {a: 1})}, d: {x: 1, if false {({b: 1} | {b: 2})}}}\nu: (t | t).d.x\n",
    Int(1N),
  )
  plan_assert_u_value(
    "let t = {x: 9, d: {x: 1, if true {({x: 1} | {x: 1})}}}\nu: (t | t).d.x\n",
    Int(1N),
  )
  plan_assert_u_value(
    "let t = {x: 9, d: {x: 1, e: {x: 2, if false {({x: 3} | {x: 4})}}}}\nu: ((t | t).d)[\"e\"][\"x\"]\n",
    Int(2N),
  )
  plan_assert_u_value(
    "let t = {x: 9, d: {x: 1, e: {x: 2, if false {({x: 3} | {x: 4})}}}}\nu: (t | t).d.e.x\n",
    Int(2N),
  )
  plan_assert_u_value(
    "let t = {x: 9, d: {x: 1, if false {({a: 1} | {a: 2})}, e: {x: 2}}}\nu: (t | t).d.e.x\n",
    Int(2N),
  )
  let list_proj = eval_source(
    "u: [({x: 9, if false {({a: 1} | {a: 2})}}).x, 5]\n",
  )
  assert_false(list_proj.is_bottom())
  match plan_test_field(list_proj, "u") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(l.elems[0], Int(9N))
      assert_eq(l.elems[1], Int(5N))
    }
    _ => fail("round6 expected projected list")
  }
  let box = eval_source("box: {x: 9, if false {({a: 1} | {a: 2})}}\nu: box.x\n")
  assert_false(box.is_bottom())
  assert_eq(plan_test_field(box, "u"), Some(Int(9N)))
  assert_eq(
    plan_test_field(plan_test_field(box, "box").unwrap(), "x"),
    Some(Int(9N)),
  )
  plan_assert_u_value(
    "let t = {x: 9, if false {({a: 1} | {a: 2})}}\nlet s = t\nu: (s | s).x\n",
    Int(9N),
  )
  let tmpl = eval_source(
    "let t = {x: 9, flag: *false | bool, d: {x: 1, if flag {({a: 1} | {a: 2})}}}\nu1: (t | t).d.x\nu2: (t | t).d.x & 1\n",
  )
  assert_false(tmpl.is_bottom())
  assert_eq(plan_test_field(tmpl, "u1"), Some(Int(1N)))
  assert_eq(plan_test_field(tmpl, "u2"), Some(Int(1N)))
  plan_assert_u_value("u: ({x: 9, if true {({x: 9} | {x: 9})}}).x\n", Int(9N))
  plan_assert_u_value("u: ({x: 9, if true {(*{x: 9} | {x: 8})}}).x\n", Int(9N))
  plan_assert_error_path(
    "u: ({x: 9, if false {({a: 1} | {a: 2})}} & {x: 8}).x\n",
    ValueConflict,
    ["u"],
  )
  let missing = eval_source("u: ({x: 9, if false {({a: 1} | {a: 2})}}).y\n")
  assert_true(missing.is_bottom())
  assert_true(collect_errors(missing).any(fn(e) { e.path == ["u"] }))
  let renamed_cases : Array[(String, Value)] = [
    ("u: ({m: 41, if false {({q: 17} | {q: 29})}}).m\n", Int(41N)),
    ("u: ({m: 41}).m\n", Int(41N)),
    (
      "let z = {m: 41, q: {k: 13, if false {({q: 17} | {q: 29})}}}\nu: (z | z).q.k\n",
      Int(13N),
    ),
    ("let z = {m: 41, q: {k: 13}}\nu: (z | z).q.k\n", Int(13N)),
    (
      "u: ({m: 41, q: {k: 13, r: {m: 7, if false {({k: 17} | {k: 29})}}}}).q.r.m\n",
      Int(7N),
    ),
    ("u: ({m: 41, q: {k: 13, r: {m: 7}}}).q.r.m\n", Int(7N)),
  ]
  for pair in renamed_cases {
    let (src, expected) = pair
    plan_assert_u_value(src, expected)
  }
}

///|
fn b44_decl_has_optional(decls : Array[@syntax.Decl], name : String) -> Bool {
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
          if first.constraint == Optional {
            match first.label {
              Ident(n, Regular, _) | StringLit(n, _) =>
                if n == name {
                  return true
                }
              _ => ()
            }
          }
        }
      _ => ()
    }
  }
  false
}

///|
test "batch3b b44 optional fields stay in structural plans" {
  let src_a = "#D: close({\n  x: *9 | int\n  opt?: int\n  y: x + 7\n})\nu: #D & {x: 23}\n"
  let src_b = "let t = close({\n  x: *7 | int\n  y: x + 9\n})\nu: t & {x: 14, opt?: int}\n"
  let cases : Array[(String, String, String, String, String, Bool)] = [
    ("A", src_a, "*9 | int", "23", "x + 7", true),
    ("B", src_b, "*7 | int", "14", "x + 9", false),
  ]
  for item in cases {
    let (label, src, default_rhs, override_rhs, y_rhs, optional_inside_close) = item
    let ev = Evaluator::new_with_config(EvalConfig::default())
    let file = @syntax.parse_file(src).unwrap()
    let scope = ev.new_scope(None)
    let scoped : Array[ScopedDecl] = []
    let cursor : Ref[Int32] = { val: 0, }
    register_decls_scoped(scope, scope, file.decls, scoped, true, cursor)
    let fg = find_field_group(scope, Regular, "u").unwrap()
    let expr = match fg.entries[0].payload {
      FieldExpr(e) => e
      _ => fail("\{label}: missing u expression")
    }
    let pid = match ev.plan_term_for_expr(scope, expr) {
      Ok(Some(p)) => p
      Ok(None) => fail("\{label}: expected structural plan")
      Err(_) => fail("\{label}: planning failed")
    }
    let norm = match ev.normalize_meet([pid]) {
      Ok(p) => p
      Err(_) => fail("\{label}: normalize_meet failed")
    }
    let participants = match ev.collect_plan_instance_parts([norm]) {
      Ok(parts) => {
        let (ps, _, _, _) = parts
        ps
      }
      Err(_) => fail("\{label}: instance parts failed")
    }
    assert_eq(participants.length(), 2)
    let mut optional_pid : Int32? = None
    for p in participants {
      match ev.plan_nodes[p] {
        PStruct(node) =>
          if b44_decl_has_optional(node.decls, "opt") {
            assert_true(optional_pid is None)
            optional_pid = Some(p)
          }
        _ => fail("\{label}: participant is not PStruct")
      }
    }
    let optional_pid = match optional_pid {
      Some(p) => p
      None => fail("\{label}: optional field lost structural plan")
    }
    let mut has_shallow_close = false
    let mut shallow_wraps_optional = false
    for i, _ in ev.plan_nodes {
      match ev.plan_nodes[i] {
        PShallowClosed(inner, _) => {
          has_shallow_close = true
          let inner_u = ev.plan_unwrap_bindings(inner)
          match ev.plan_nodes[inner_u] {
            PStruct(_) =>
              if inner_u == optional_pid {
                shallow_wraps_optional = true
              }
            _ => ()
          }
        }
        _ => ()
      }
    }
    assert_true(has_shallow_close)
    assert_eq(shallow_wraps_optional, optional_inside_close)
    match ev.prepare_plan_instance_roots([norm]) {
      PreparedReady(prep) => {
        let mut x_index : Int32 = -1
        let mut y_index : Int32 = -1
        let mut opt_index : Int32 = -1
        for i, g in prep.slot_groups {
          if g.name == "x" {
            x_index = i
          } else if g.name == "y" {
            y_index = i
          } else if g.name == "opt" {
            opt_index = i
          }
        }
        assert_true(x_index >= 0 && y_index >= 0 && opt_index >= 0)
        let x_group = prep.slot_groups[x_index]
        assert_true(x_group.constraint == Normal)
        assert_eq(x_group.entries.length(), 2)
        let x_rhs : Array[String] = []
        for entry in x_group.entries {
          match entry.payload {
            FieldExpr(e) => x_rhs.push(@syntax.format_expr(e))
            _ => fail("\{label}: x slot entry is not an expression")
          }
        }
        assert_true(x_rhs.contains(default_rhs))
        assert_true(x_rhs.contains(override_rhs))
        let y_group = prep.slot_groups[y_index]
        assert_eq(y_group.entries.length(), 1)
        match y_group.entries[0].payload {
          FieldExpr(e) => assert_eq(@syntax.format_expr(e), y_rhs)
          _ => fail("\{label}: y slot rhs missing")
        }
        let opt_group = prep.slot_groups[opt_index]
        assert_true(opt_group.constraint == Optional)
        assert_eq(opt_group.entries.length(), 1)
        match ev.force_prepared_instance(prep) {
          PlanReady(v, _) => {
            assert_eq(
              plan_test_field(v, "x"),
              Some(Int(if optional_inside_close { 23N } else { 14N })),
            )
            assert_eq(
              plan_test_field(v, "y"),
              Some(Int(if optional_inside_close { 30N } else { 23N })),
            )
            match v {
              Struct(s) =>
                match find_field_index(s.fields, Regular, "opt") {
                  Some(i) => assert_true(s.fields[i].constraint == Optional)
                  None => fail("\{label}: optional constraint dropped")
                }
              _ => fail("\{label}: expected struct result")
            }
          }
          PlanPending => fail("\{label}: force pending")
        }
      }
      PreparedErr(_, _) => fail("\{label}: prepare failed")
    }
  }
}

///|
test "batch3b b44 optional deformation positive matrix" {
  let positive : Array[(String, Array[(String, Value)])] = [
    (
      "#X: close({\n  p: *3 | int\n  q?: int\n  z: p * 2 + 1\n})\nout: #X & {p: 10}\n",
      [],
    ),
    (
      "u: {x: *2 | int, a: x + 1, opt?: int, y: a * 3 - 2} & {x: 5}\n",
      [("x", Int(5N)), ("a", Int(6N)), ("y", Int(16N))],
    ),
    (
      "#D: close({x: *9 | int, y: x + 7})\nu: (#D & {x: 23}) & {opt?: int}\n",
      [("x", Int(23N)), ("y", Int(30N))],
    ),
    (
      "#D: close({x: *9 | int, y: x + 7})\nu: #D & ({x: 23} & {opt?: int})\n",
      [("x", Int(23N)), ("y", Int(30N))],
    ),
    (
      "let t = close({x: *7 | int, y: x + 9})\nu: {x: 14, opt?: int} & t\n",
      [("x", Int(14N)), ("y", Int(23N))],
    ),
    (
      "let t = close({x: *7 | int, y: x + 9})\nu: t & {x: *1 | int} & {x: 14, opt?: int}\n",
      [("x", Int(14N)), ("y", Int(23N))],
    ),
    (
      "u: {a?: 1, x: *5 | int, y: x + 2} & {x: 9}\n",
      [("x", Int(9N)), ("y", Int(11N))],
    ),
    (
      "u: {x: *1 | int, x: 3, opt?: int, y: x + 1}\n",
      [("x", Int(3N)), ("y", Int(4N))],
    ),
    (
      "u: {y: x + 1, opt?: int, x: 3, x: *1 | int}\n",
      [("x", Int(3N)), ("y", Int(4N))],
    ),
    (
      "#D: close({X = x: *2 | int, opt?: int, y: X + 5})\nu: #D & {x: 8}\n",
      [("x", Int(8N)), ("y", Int(13N))],
    ),
    (
      "#D: close({x: *2 | int, let k = x + 1, opt?: int, y: k * 2})\nu: #D & {x: 8}\n",
      [("x", Int(8N)), ("y", Int(18N))],
    ),
    (
      "u: close({\"x\": *9 | int, \"opt\"?: int}) & {\"x\": 23}\n",
      [("x", Int(23N))],
    ),
    ("u: {x: 5, opt?: x + 1}\n", [("x", Int(5N))]),
    ("u: {x: 5, opt?: x + 1, opt: 6}\n", [("x", Int(5N)), ("opt", Int(6N))]),
    (
      "u: close({\n  x: *2 | int\n  opt?: int\n  y: x + 4\n  [string]: int\n}) & {x: 7}\n",
      [("x", Int(7N)), ("y", Int(11N))],
    ),
    (
      "#D: close({x: *9 | int, opt?: int, y: x + 7})\nu: #D & {x: 23, y: 30}\n",
      [("x", Int(23N)), ("y", Int(30N))],
    ),
    (
      "let t = close({x: *7 | int, y: x + 9})\nu: t & {x: 14, opt?: int, y: 23}\n",
      [("x", Int(14N)), ("y", Int(23N))],
    ),
    ("u: close({x?: int}) & {x: 1}\n", [("x", Int(1N))]),
  ]
  for pair in positive {
    let (src, fields) = pair
    if fields.is_empty() {
      let v = eval_source(src)
      assert_false(v.is_bottom())
      let out = plan_test_field(v, "out").unwrap()
      assert_eq(plan_test_field(out, "p"), Some(Int(10N)))
      assert_eq(plan_test_field(out, "z"), Some(Int(21N)))
    } else {
      plan_assert_u_fields(src, fields)
    }
  }
  let comp = eval_source(
    "#D: close({xs: *[1] | [...int], k: *2 | int, opt?: int, ys: [for v in xs {v + k}]})\nu: #D & {xs: [3, 4], k: 5}\n",
  )
  assert_false(comp.is_bottom())
  let comp_u = plan_test_field(comp, "u").unwrap()
  assert_eq(plan_test_field(comp_u, "k"), Some(Int(5N)))
  match plan_test_field(comp_u, "ys").unwrap() {
    List(l) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(l.elems[0], Int(8N))
      assert_eq(l.elems[1], Int(9N))
    }
    _ => fail("expected comprehension list result")
  }
  let nested = eval_source(
    "#D: close({s: {x: *2 | int, opt?: int, y: x + 3}})\nu: #D & {s: {x: 6}}\n",
  )
  assert_false(nested.is_bottom())
  plan_assert_u_child_fields(
    "#D: close({s: {x: *2 | int, opt?: int, y: x + 3}})\nu: #D & {s: {x: 6}}\n",
    "s",
    [("x", Int(6N)), ("y", Int(9N))],
  )
  plan_assert_u_child_fields(
    "#D: close({s: {x: *2 | int, y: x + 3}})\nu: #D & {s: {x: 6, opt?: int}}\n",
    "s",
    [("x", Int(6N)), ("y", Int(9N))],
  )
  let two = eval_source(
    "#D: close({x: *2 | int, opt?: int, y: x + 3})\nu: #D & {x: 5}\nv: #D & {x: 7, opt: 9}\n",
  )
  assert_false(two.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(two, "u").unwrap(), "y"),
    Some(Int(8N)),
  )
  assert_eq(
    plan_test_field(plan_test_field(two, "v").unwrap(), "y"),
    Some(Int(10N)),
  )
  let dotted = eval_source(
    "#D: close({x: *3 | int, a?: {v: x + 2}, y: x + 4})\nu: #D & {x: 10, a: {v: 12}}\n",
  )
  assert_false(dotted.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(dotted, "u").unwrap(), "y"),
    Some(Int(14N)),
  )
  let listed = eval_source(
    "#D: close({x: *2 | int, y: x + 3})\nu: [#D] & [{x: 5, opt?: int}]\n",
  )
  assert_false(listed.is_bottom())
  match plan_test_field(listed, "u").unwrap() {
    List(l) => {
      let elem = l.elems[0]
      assert_eq(plan_test_field(elem, "x"), Some(Int(5N)))
      assert_eq(plan_test_field(elem, "y"), Some(Int(8N)))
    }
    _ => fail("expected list result")
  }
  let recursive = eval_source(
    "#Node: {val: int, next?: #Node}\nu: #Node & {val: 1}\nv: #Node & {val: 1, next: {val: 2}}\n",
  )
  assert_false(recursive.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(recursive, "u").unwrap(), "val"),
    Some(Int(1N)),
  )
  let next = plan_test_field(plan_test_field(recursive, "v").unwrap(), "next").unwrap()
  assert_eq(plan_test_field(next, "val"), Some(Int(2N)))
}

///|
test "batch3b b44 optional deformation rejections and budget" {
  plan_assert_error_path("u: {a?: int} & {a: \"bad\"}\n", TypeConflict, [
    "u", "a",
  ])
  plan_assert_error_path("u: close({x?: int}) & {y: 1}\n", FieldNotAllowed, [
    "u", "y",
  ])
  plan_assert_error_path("u: close({x?: int}) & {x: \"b\"}\n", TypeConflict, [
    "u", "x",
  ])
  plan_assert_error_path("u: {x: 5, opt?: x + 1, opt: 7}\n", ValueConflict, [
    "u", "opt",
  ])
  plan_assert_error_path(
    "#D: close({x: *3 | int, a?: {v: x + 2}, y: x + 4})\nu: #D & {x: 10, a: {v: 13}}\n",
    ValueConflict,
    ["u", "a", "v"],
  )
  plan_assert_error_path(
    "#D: close({x: *9 | int, opt?: int, y: x + 7})\nu: #D & {x: 23, y: 16}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_error_path(
    "let t = close({x: *7 | int, y: x + 9})\nu: t & {x: 14, opt?: int, y: 16}\n",
    ValueConflict,
    ["u", "y"],
  )
  plan_assert_error_path(
    "u: {x: *2 | int, opt?: int, y: x + 4, [string]: int} & {x: \"bad\"}\n",
    TypeConflict,
    ["u", "x"],
  )
  plan_assert_error_path(
    "u: {\n  x?: string\n  [string]: int\n  y: 1\n} & {x: \"bad\"}\n",
    TypeConflict,
    ["u", "x"],
  )
  plan_assert_error_path(
    "#D: close({x?: 1, y: 2})\nu: #D\nv: u.x\n",
    UndefinedRef,
    ["v"],
  )
  plan_assert_error_path(
    "u: {x?: 1, y: 2}\nk: \"x\"\nv: u[k]\n",
    UndefinedRef,
    ["v"],
  )
  let low = eval_source(
    "#D: close({\n  x: *9 | int\n  opt?: int\n  y: x + 7\n})\nu: #D & {x: 23}\n",
    limits={ ..EvalLimits::default(), max_eval_steps: 4, },
  )
  assert_true(low.is_bottom())
  assert_eq(low.errors()[0].kind, ResourceLimit)
}

///|
fn b45_assert_error_message(
  src : String,
  kind : CueErrorKind,
  path : Array[String],
  needle : String,
) -> Unit raise {
  let v = eval_source(src)
  let errs = collect_errors(v)
  assert_true(errs.length() > 0)
  if !plan_has_error_path(errs, kind, path) {
    fail("missing error path for source:\n\{src}")
  }
  assert_true(
    errs.any(fn(e) {
      e.kind == kind && e.path == path && e.message.contains(needle)
    }),
  )
}

///|
fn b45_assert_error_path(
  src : String,
  kind : CueErrorKind,
  path : Array[String],
) -> Unit raise {
  let v = eval_source(src)
  let errs = collect_errors(v)
  assert_true(errs.length() > 0)
  assert_true(plan_has_error_path(errs, kind, path))
}

///|
test "batch3b b45 absent optional reads reject with official paths and messages" {
  let read_cases : Array[(String, Array[String])] = [
    ("u: {\n  a?: 1\n  b: a\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  b: a + 0\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  let t = a\n  b: t\n}\n", ["u", "b"]),
    ("u: {\n  b: a\n  a?: 1\n}\n", ["u", "b"]),
    ("a: 99\nu: {\n  a?: 1\n  b: a\n}\n", ["u", "b"]),
    ("u: {\n  string?: \"x\"\n  b: string\n}\n", ["u", "b"]),
    ("u: {\n  a?: {x: 1}\n  b: a.x\n}\n", ["u", "b"]),
    ("u: {\n  X = a?: 1\n  b: X\n}\n", ["u", "b"]),
    ("u: {\n  X=a?: 1\n  b: X + 0\n}\n", ["u", "b"]),
    ("a: 99\nu: {\n  X=a?: 1\n  b: X\n}\n", ["u", "b"]),
    ("u: {\n  let t = a\n  a?: 1\n  b: t\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  let t = a\n  let u2 = t\n  b: u2\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  s: {b: a}\n}\n", ["u", "s", "b"]),
    ("u: {\n  a?: 1\n  s: {a?: 2, b: a}\n}\n", ["u", "s", "b"]),
    ("u: {\n  a: 1\n  s: {a?: 2, b: a}\n}\n", ["u", "s", "b"]),
    ("u: {\n  _a?: 1\n  b: _a\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  [string]: int\n  b: a\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  [=~\"^a$\"]: 1\n  b: a\n}\n", ["u", "b"]),
    ("u: {\n  a?: b\n  b?: a\n  c: a\n}\n", ["u", "c"]),
    ("#D: {a?: 1}\n#E: {a?: 1, #D, b: a}\nu: #E\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  xs: [a]\n}\n", ["u", "xs", "0"]),
    ("u: {\n  a?: 1\n  xs: [for i in [1, 2] {i + a}]\n}\n", ["u", "xs", "0"]),
    ("#D: {int?: 1, b: int}\nu: #D\n", ["u", "b"]),
    ("#D: close({\n  a?: 1\n  b: a\n})\nu: #D\n", ["u", "b"]),
    ("u: [{a?: 1, b: a}]\n", ["u", "0", "b"]),
    ("#D: {a?: 1, b: a}\nv: #D\n", ["v", "b"]),
    ("u: {\n  x: 1\n  a?: 1\n  if x == 2 {a: 1}\n  b: a\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  b: a\n  if b == 1 {a: 1}\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  b: a\n  if b + 0 == 1 {a: 1}\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  b: a\n  if b {x: 1}\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  let t = a\n  if t == 1 {x: 1}\n}\n", ["u", "t"]),
  ]
  for item in read_cases {
    let (src, path) = item
    let v = eval_source(src)
    if !v.is_bottom() {
      fail(
        "expected bottom for source:\n\{src}\nerrors=\{collect_errors(v).length()}",
      )
    }
    let errs = collect_errors(v)
    assert_true(plan_has_error_path(errs, UndefinedRef, path))
    assert_true(
      errs.any(fn(e) {
        e.kind == UndefinedRef &&
        e.path == path &&
        e.message.contains("cannot reference optional field")
      }),
    )
  }
  b45_assert_error_message(
    "u: {\n  \"a\"?: 1\n  b: a\n}\n",
    UndefinedRef,
    ["u", "b"],
    "undefined reference",
  )
  b45_assert_error_message(
    "u: {\n  \"a\": 1\n  b: a\n}\n",
    UndefinedRef,
    ["u", "b"],
    "undefined reference",
  )
  b45_assert_error_message(
    "u: {\n  a?: 1\n  if a == 1 {b: 1}\n}\n",
    UndefinedRef,
    ["u"],
    "cannot reference optional field: a",
  )
  b45_assert_error_path("u: {\n  a?: b\n  b?: a\n} & {a: 1}\n", UndefinedRef, [
    "u", "a",
  ])
  b45_assert_error_path(
    "u: {\n  a?: 1\n  b: 2\n  if a + b == 3 {x: 1}\n}\n",
    UndefinedRef,
    ["u"],
  )
}

///|
test "batch3b b45 present optional reads remain admissible and recompute" {
  let positive : Array[(String, Array[(String, Value)])] = [
    ("u: {a?: 1, b: a} & {a: 1}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {a: 1} & {a?: 1, b: a}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {a?: 1, b: a}\nu: {a: 1}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {a?: 1, a: 1, b: a}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {a: 1, a?: 1, b: a}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {a?: 1, b: a + 0} & {a: 1}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {a?: 1, let t = a, b: t} & {a: 1}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {let t = a, a?: 1, b: t} & {a: 1}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {X=a?: 1, b: X} & {a: 1}\n", [("a", Int(1N)), ("b", Int(1N))]),
    ("u: {X=a?: 1, b: X + 0} & {a: 1}\n", [("a", Int(1N)), ("b", Int(1N))]),
  ]
  for item in positive {
    let (src, fields) = item
    plan_assert_u_fields(src, fields)
  }
  plan_assert_u_child_fields("u: {\n  a?: 1\n  s: {b: a}\n} & {a: 1}\n", "s", [
    ("b", Int(1N)),
  ])
  plan_assert_u_fields(
    "u: {\n  x: 1\n  a?: 1\n  if x == 1 {a: 1}\n  b: a\n}\n",
    [("x", Int(1N)), ("a", Int(1N)), ("b", Int(1N))],
  )
  plan_assert_u_fields(
    "u: {\n  x: 1\n  a?: 1\n  for i in [x] {a: i}\n  b: a\n}\n",
    [("x", Int(1N)), ("a", Int(1N)), ("b", Int(1N))],
  )
  plan_assert_u_fields("u: {\n  a?: 1\n  \"a\": 1\n  b: a\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a?: 1\n  [string]: int\n  a: 1\n  b: a\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("#D: close({\n  X=a?: 1\n  b: X\n})\nu: #D & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("#D: close({a?: 1, b: a})\nu: #D & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_child_fields("u: {\n  a?: 1\n  s: {a: 2, b: a}\n}\n", "s", [
    ("a", Int(2N)),
    ("b", Int(2N)),
  ])
  plan_assert_u_fields("u: {\n  a?: {x: 1}\n  b: a.x\n} & {a: {x: 1}}\n", [
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  _a?: 1\n  _a: 1\n  b: _a\n}\n", [("b", Int(1N))])
  // Root-level dot/index/dynamic projections on an actually present optional.
  for
    src in [
      "u: {a?: 1} & {a: 1}\nv: u.a\n", "u: {a?: 1} & {a: 1}\nv: u[\"a\"]\n", "u: {a?: 1} & {a: 1}\nk: \"a\"\nv: u[k]\n",
    ] {
    let r = eval_source(src)
    assert_false(r.is_bottom())
    assert_eq(plan_test_field(r, "v"), Some(Int(1N)))
  }
  // Unmanifested optional RHS and unactivated reads do not poison host.
  for
    src in [
      "u: {a?: 1}\n", "u: {\n  a?: 1\n  if false {b: a}\n}\n", "u: {\n  a?: b\n  b?: a\n}\n",
      "u: {\n  a?: a + 1\n  x: 1\n}\n", "u: {\n  a?: 1 & 2\n  x: 1\n}\n", "u: {\n  a?: 1\n  [string]: a\n}\n",
    ] {
    let r = eval_source(src)
    assert_false(r.is_bottom())
  }
  // Two independent instances of one template: present succeeds, absent fails.
  plan_assert_u_fields("#D: {a?: 1, b: a}\nu: #D & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_error_path("#D: {a?: 1, b: a}\nv: #D\n", UndefinedRef, ["v", "b"])
  // Shared definition with both instances present recomputes each.
  let both = eval_source("#D: {a?: 1, b: a}\nu: #D & {a: 1}\nv: #D & {a: 2}\n")
  assert_true(both.is_bottom())
  plan_assert_u_fields("#D: {a?: 1, b: a}\nu: #D & {a: 1}\nv: #D & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
}

///|
test "batch3b b45 optional disjunction recursion projection and list boundaries" {
  // Default/non-default disjunction arms reading an absent optional: only
  // viable fallback remains; selected default reads present optional.
  plan_assert_u_fields("u: {\n  a?: 1\n  b: *1 | a\n}\n", [("b", Int(1N))])
  plan_assert_u_fields("u: {\n  a?: 1\n  b: *a | 2\n}\n", [("b", Int(2N))])
  plan_assert_u_fields("u: {\n  a?: 1\n  b: 2 | a\n}\n", [("b", Int(2N))])
  plan_assert_u_fields("u: {\n  a?: 1\n  b: *a | 2\n} & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  // Present optional list literal and list element; absent rejects at position.
  plan_assert_u_fields("u: {\n  a?: 1\n  xs: [a]\n} & {a: 1}\n", [
    ("a", Int(1N)),
  ])
  plan_assert_error_path("u: {\n  a?: 1\n  xs: [a]\n}\n", UndefinedRef, [
    "u", "xs", "0",
  ])
  plan_assert_error_path("u: [{a?: 1, b: a}]\n", UndefinedRef, ["u", "0", "b"])
  // Nested r#Node recursion with an unused optional self-read must not hit
  // max-depth ResourceLimit and must keep actual next values stable.
  for
    src in [
      "#Node: {val: int, next?: #Node}\nu: #Node & {val: 1}\n", "#Node: {val: int, next?: #Node, bad?: next}\nu: #Node & {val: 1}\n",
      "#Node: {val: int, next?: #Node, bad?: next}\nu: #Node & {val: 1, next: {val: 2}}\n",
    ] {
    let r = eval_source(src)
    assert_false(r.is_bottom())
  }
  let node = eval_source(
    "#Node: {val: int, next?: #Node, bad?: next}\nu: #Node & {val: 1, next: {val: 2}}\n",
  )
  assert_false(node.is_bottom())
  let next = plan_test_field(plan_test_field(node, "u").unwrap(), "next").unwrap()
  assert_eq(plan_test_field(next, "val"), Some(Int(2N)))
  // Quoted optional declaration has no lexical binding; quoted outer field can
  // still be read from nested scope when no optional binding shadows it.
  let quoted_outer = eval_source("a: 99\nu: {\n  \"a\"?: 1\n  b: a\n}\n")
  assert_false(quoted_outer.is_bottom())
  let uq = plan_test_field(quoted_outer, "u").unwrap()
  assert_eq(plan_test_field(uq, "b"), Some(Int(99N)))
  // Actual external conflict is not hidden by optional read precedence.
  plan_assert_error_path("u: {\n  a?: 1\n  b: a\n} & {a: 2}\n", ValueConflict, [
    "u", "a",
  ])
  // Low budget stays ResourceLimit instead of becoming a semantic absence.
  let low = eval_source("u: {\n  a?: 1\n  b: a\n} & {a: 1}\n", limits={
    ..EvalLimits::default(),
    max_eval_steps: 2,
  })
  assert_true(low.is_bottom())
  assert_eq(low.errors()[0].kind, ResourceLimit)
}

///|
test "batch3b b45 whitebox absent optional has no direct copy edge and recovers" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let file = @syntax.parse_file("u: {a?: 1, b: a}\n").unwrap()
  let scope = ev.new_scope(None)
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(scope, scope, file.decls, scoped, true, cursor)
  let u_fg = find_field_group(scope, Regular, "u").unwrap()
  let u_expr = match u_fg.entries[0].payload {
    FieldExpr(e) => e
    _ => fail("missing u expression")
  }
  let pid = match ev.plan_term_for_expr(scope, u_expr) {
    Ok(Some(p)) => p
    _ => fail("expected u struct plan")
  }
  let norm = match ev.normalize_meet([pid]) {
    Ok(p) => p
    Err(_) => fail("normalize failed")
  }
  let prep = match ev.prepare_plan_instance_roots([norm]) {
    PreparedReady(p) => p
    PreparedErr(_, _) => fail("prepare failed")
  }
  let mut a_si : Int32 = -1
  let mut b_si : Int32 = -1
  for i, g in prep.slot_groups {
    if g.name == "a" {
      a_si = i
    } else if g.name == "b" {
      b_si = i
    }
  }
  assert_true(a_si >= 0 && b_si >= 0)
  assert_true(prep.slot_groups[a_si].constraint == Optional)
  assert_true(prep.slot_groups[b_si].constraint == Normal)
  assert_true(prep.ctx_id > 0)
  let ctx = ev.plan_contexts[prep.ctx_id - 1]
  let b_root = ctx.comp_root[b_si]
  let b_units = ctx.comp_units[b_root]
  // The absent optional target must stay a guarded expression read, not a
  // copied value/constraint unit from slot a.
  assert_eq(b_units.length(), 1)
  match ev.plan_nodes[ev.plan_unwrap_bindings(b_units[0].plan)] {
    PExpr(_, expr) => assert_eq(@syntax.format_expr(expr), "a")
    _ => fail("absent optional read was copied into a direct plan unit")
  }
  match ev.force_prepared_instance(prep) {
    PlanReady(v, _) => {
      let errs = collect_errors(v)
      assert_true(errs.length() > 0)
      assert_eq(errs[0].kind, UndefinedRef)
      assert_true(errs[0].message.contains("cannot reference optional field"))
    }
    PlanPending => fail("force unexpectedly pending")
  }
  // Presenting a real field rebuilds the effective slot as Normal and lets
  // direct resolution read the final value (not the old absent error).
  let present_src = "u: {a?: int, b: a} & {a: 9}\n"
  let pfile = @syntax.parse_file(present_src).unwrap()
  let pscope = ev.new_scope(None)
  let scoped2 : Array[ScopedDecl] = []
  let cursor2 : Ref[Int32] = { val: 0, }
  register_decls_scoped(pscope, pscope, pfile.decls, scoped2, true, cursor2)
  let pu_fg = find_field_group(pscope, Regular, "u").unwrap()
  let pu_expr = match pu_fg.entries[0].payload {
    FieldExpr(e) => e
    _ => fail("missing present u expression")
  }
  let ppid = match ev.plan_term_for_expr(pscope, pu_expr) {
    Ok(Some(p)) => p
    _ => fail("expected present u plan")
  }
  let pnorm = match ev.normalize_meet([ppid]) {
    Ok(p) => p
    Err(_) => fail("present normalize failed")
  }
  let pprep = match ev.prepare_plan_instance_roots([pnorm]) {
    PreparedReady(p) => p
    PreparedErr(_, _) => fail("present prepare failed")
  }
  match ev.force_prepared_instance(pprep) {
    PlanReady(v, _) => {
      assert_eq(plan_test_field(v, "a"), Some(Int(9N)))
      assert_eq(plan_test_field(v, "b"), Some(Int(9N)))
    }
    PlanPending => fail("present force unexpectedly pending")
  }
  // A rejected evaluation must not poison the next independent expression.
  let bad_expr = @syntax.parse_expr("{a?: 1, b: a}").unwrap()
  let bad = ev.eval_expr_in_scope(ev.new_scope(None), bad_expr)
  assert_true(collect_errors(bad).length() > 0)
  let good_expr = @syntax.parse_expr("{a?: 1, b: a} & {a: 1}").unwrap()
  let good = ev.eval_expr_in_scope(ev.new_scope(None), good_expr)
  let good_errs = collect_errors(good)
  assert_eq(good_errs.length(), 0)
  assert_eq(plan_test_field(good, "b"), Some(Int(1N)))
  let bad_again = ev.eval_expr_in_scope(ev.new_scope(None), bad_expr)
  assert_true(collect_errors(bad_again).length() > 0)
}

///|
test "batch3b b45 dynamic labels and conditional retraction boundaries" {
  let dyn_present = eval_source(
    "u: {\n  x: 1\n  a?: 1\n  k: \"a\"\n  \"\\(k)\": x\n  b: a\n}\n",
  )
  assert_false(dyn_present.is_bottom())
  let du = plan_test_field(dyn_present, "u").unwrap()
  assert_eq(plan_test_field(du, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(du, "b"), Some(Int(1N)))
  let dyn_comp_present = eval_source(
    "u: {\n  x: 1\n  a?: 1\n  for k in [\"a\"] {\"\\(k)\": x}\n  b: a\n}\n",
  )
  assert_false(dyn_comp_present.is_bottom())
  let dcu = plan_test_field(dyn_comp_present, "u").unwrap()
  assert_eq(plan_test_field(dcu, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(dcu, "b"), Some(Int(1N)))
  b45_assert_error_message(
    "u: {\n  x: 1\n  a?: 1\n  for k in [] {\"\\(k)\": x}\n  b: a\n}\n",
    UndefinedRef,
    ["u", "b"],
    "cannot reference optional field: a",
  )
  b45_assert_error_message(
    "u: {\n  a?: 1\n  k: \"a\"\n  x: {\"\\(k)\": a}\n}\n",
    UndefinedRef,
    ["u", "x", "a"],
    "cannot reference optional field: a",
  )
  plan_assert_u_fields("u: {\n  a?: 1\n  b: a\n} & {if true {a: 1}}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  b45_assert_error_message(
    "u: {\n  a?: 1\n  b: a\n} & {if false {a: 1}}\n",
    UndefinedRef,
    ["u", "b"],
    "cannot reference optional field: a",
  )
  plan_assert_u_fields("u: {\n  a?: 1\n  b: a\n} & {for i in [1] {a: i}}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  let sources = eval_source(
    "u: {\n  a?: 1\n  if true {b: a}\n  if true {a: 1}\n}\n",
  )
  assert_false(sources.is_bottom())
  let su = plan_test_field(sources, "u").unwrap()
  assert_eq(plan_test_field(su, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(su, "b"), Some(Int(1N)))
}

///|
fn b46_struct_scope(ev : Evaluator, src : String) -> Scope raise {
  let expr = @syntax.parse_expr(src).unwrap()
  let decls = match expr {
    Struct(ds, _) => ds
    _ => fail("expected struct expression for B46 test scope")
  }
  let scope = ev.new_scope(None)
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(scope, scope, decls, scoped, true, cursor)
  scope
}

///|
fn b46_let_is_unstarted(scope : Scope, name : String) -> Bool {
  for lb in scope.lets {
    if lb.name == name {
      match lb.state {
        Unstarted => return true
        _ => return false
      }
    }
  }
  false
}

///|
fn b46_let_errors(scope : Scope, name : String) -> Array[CueError]? {
  for lb in scope.lets {
    if lb.name == name {
      match lb.state {
        Evaluated(Bottom(errs), _) => return Some(errs)
        _ => return None
      }
    }
  }
  None
}

///|
fn b46_field_errors(scope : Scope, name : String) -> Array[CueError]? {
  match find_field_group(scope, Regular, name) {
    Some(fg) =>
      match fg.state {
        Evaluated(Bottom(errs), _) => Some(errs)
        _ => None
      }
    None => None
  }
}

///|
fn b46_first_path_and_kind(v : Value) -> (CueErrorKind, Array[String]) raise {
  let errs = collect_errors(v)
  if errs.is_empty() {
    fail("expected an error value")
  }
  (errs[0].kind, errs[0].path)
}

///|
test "batch3b b46 annotate_read copies only root optional errors" {
  let opt = CueError::new(UndefinedRef, "cannot reference optional field: a")
  let conflict = CueError::new(ValueConflict, "conflicting values 1 and 2")
  let already = CueError::new(
    UndefinedRef,
    "cannot reference optional field: a",
  ).with_prefix("u")
  let mixed = Bottom([opt, conflict, already])
  match annotate_read(ConditionOperand, Bound("b"), mixed) {
    Bottom(es) => {
      assert_eq(es.length(), 3)
      assert_eq(es[0].kind, UndefinedRef)
      assert_eq(es[0].path, ["b"])
      assert_eq(es[0].message, "cannot reference optional field: a")
      assert_eq(es[1].kind, ValueConflict)
      assert_eq(es[1].path, [])
      assert_eq(es[2].kind, UndefinedRef)
      assert_eq(es[2].path, ["u"])
    }
    _ => fail("expected Bottom result from annotate_read")
  }
  // The caller's original error array is never mutated.
  match mixed {
    Bottom(es) => {
      assert_eq(es[0].path, [])
      assert_eq(es[2].path, ["u"])
    }
    _ => fail("expected mixed Bottom input")
  }
  for
    pair in [
      (ConditionOperand, DirectAbsent),
      (ConditionOperand, Other),
      (Ordinary, Bound("b")),
    ] {
    let (read_use, origin) = pair
    match annotate_read(read_use, origin, Bottom([opt])) {
      Bottom(es) => assert_eq(es[0].path, [])
      _ => fail("expected unannotated Bottom")
    }
  }
  match
    annotate_read(
      ConditionOperand,
      Bound("b"),
      Bottom([CueError::new(ResourceLimit, "evaluation steps exceeded")]),
    ) {
    Bottom(es) => {
      assert_eq(es[0].kind, ResourceLimit)
      assert_eq(es[0].path, [])
    }
    _ => fail("expected resource Bottom")
  }
  assert_eq(annotate_read(ConditionOperand, Bound("b"), Int(1N)), Int(1N))
}

///|
test "batch3b b46 condition paths come from the executed operand" {
  let cases : Array[(String, Array[String])] = [
    (
      "u: {\n  a?: bool\n  let zz = a\n  let aa = a\n  if zz || aa {x: 1}\n}\n",
      ["u", "zz"],
    ),
    (
      "u: {\n  a?: bool\n  let zz = a\n  let aa = a\n  if zz && aa {x: 1}\n}\n",
      ["u", "zz"],
    ),
    (
      "u: {\n  a?: bool\n  let zz = a\n  let aa = a\n  if (zz || aa) {x: 1}\n}\n",
      ["u", "zz"],
    ),
    (
      "u: {\n  a?: bool\n  let zz = a\n  let aa = a\n  if !zz || aa {x: 1}\n}\n",
      ["u", "zz"],
    ),
    (
      "u: {\n  a?: bool\n  let ok = false\n  let aa = a\n  if ok || aa {x: 1}\n}\n",
      ["u", "aa"],
    ),
    (
      "u: {\n  a?: bool\n  let ok = true\n  let aa = a\n  if ok && aa {x: 1}\n}\n",
      ["u", "aa"],
    ),
    ("u: {\n  a?: 1\n  b: a\n  if (b == 1) {a: 1}\n}\n", ["u", "b"]),
    ("u: {\n  a?: bool\n  b: a\n  if !b {x: 1}\n}\n", ["u", "b"]),
    ("u: {\n  a?: 1\n  let t = a\n  if t == 1 {x: 1}\n}\n", ["u", "t"]),
    ("u: {\n  a?: 1\n  if a == 1 {b: 1}\n}\n", ["u"]),
    ("u: {\n  a?: 1\n  b: 2\n  if a + b == 3 {x: 1}\n}\n", ["u"]),
  ]
  for item in cases {
    let (src, path) = item
    b45_assert_error_message(
      src,
      UndefinedRef,
      path,
      "cannot reference optional field: a",
    )
  }
  plan_assert_u_fields(
    "u: {\n  a?: 1\n  b: a\n  if b == 1 {x: 1}\n} & {a: 1}\n",
    [("a", Int(1N)), ("b", Int(1N)), ("x", Int(1N))],
  )
  plan_assert_u_fields(
    "u: {\n  a?: 1\n  b: a\n  if b == 1 {x: 1}\n} & {if true {a: 1}}\n",
    [("a", Int(1N)), ("b", Int(1N)), ("x", Int(1N))],
  )
  plan_assert_u_fields(
    "u: {\n  x: 1\n  a?: 1\n  for k in [\"a\"] {\"\\(k)\": x}\n  b: a\n  if b == 1 {y: 1}\n}\n",
    [("a", Int(1N)), ("b", Int(1N)), ("y", Int(1N))],
  )
  // Existing recursive definition boundary remains admissible.
  let recursive = eval_source(
    "#Node: {val: int, next?: #Node, bad?: next}\nu: #Node & {val: 1, next: {val: 2}}\n",
  )
  assert_false(recursive.is_bottom())
}

///|
test "batch3b b46 skipped condition rhs stays unstarted and costs no steps" {
  let decl_src = "{\n  a?: bool\n  let zz = a\n  let aa = a\n}"
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = b46_struct_scope(ev, decl_src)
  let cond = @syntax.parse_expr("zz || aa").unwrap()
  let before = ev.budget.steps_used()
  let v = ev.eval_expr_in_scope_with_use(scope, cond, ConditionOperand)
  let after = ev.budget.steps_used()
  let (kind, path) = b46_first_path_and_kind(v)
  assert_eq(kind, UndefinedRef)
  assert_eq(path, ["zz"])
  assert_true(b46_let_is_unstarted(scope, "aa"))
  assert_eq(ev.budget.current_depth(), 0)

  // Same top-level short-circuit shape with a literal RHS must spend the
  // same steps; the skipped `aa` binding is never touched.
  let ev_ctrl = Evaluator::new_with_config(EvalConfig::default())
  let scope_ctrl = b46_struct_scope(ev_ctrl, decl_src)
  let cond_ctrl = @syntax.parse_expr("zz || false").unwrap()
  let b0 = ev_ctrl.budget.steps_used()
  let v_ctrl = ev_ctrl.eval_expr_in_scope_with_use(
    scope_ctrl,
    cond_ctrl,
    ConditionOperand,
  )
  let delta_ctrl = ev_ctrl.budget.steps_used() - b0
  let (kind_ctrl, path_ctrl) = b46_first_path_and_kind(v_ctrl)
  assert_eq(kind_ctrl, UndefinedRef)
  assert_eq(path_ctrl, ["zz"])
  assert_eq(after - before, delta_ctrl)

  // && short-circuits on the same left Bottom error.
  let ev_and = Evaluator::new_with_config(EvalConfig::default())
  let scope_and = b46_struct_scope(ev_and, decl_src)
  let cond_and = @syntax.parse_expr("zz && aa").unwrap()
  let v_and = ev_and.eval_expr_in_scope_with_use(
    scope_and,
    cond_and,
    ConditionOperand,
  )
  let (kind_and, path_and) = b46_first_path_and_kind(v_and)
  assert_eq(kind_and, UndefinedRef)
  assert_eq(path_and, ["zz"])
  assert_true(b46_let_is_unstarted(scope_and, "aa"))

  // Actual RHS execution is a positive control and attributes to `aa`.
  let ev_pos = Evaluator::new_with_config(EvalConfig::default())
  let scope_pos = b46_struct_scope(
    ev_pos, "{\n  a?: bool\n  let ok = false\n  let aa = a\n}",
  )
  let cond_pos = @syntax.parse_expr("ok || aa").unwrap()
  let v_pos = ev_pos.eval_expr_in_scope_with_use(
    scope_pos,
    cond_pos,
    ConditionOperand,
  )
  let (kind_pos, path_pos) = b46_first_path_and_kind(v_pos)
  assert_eq(kind_pos, UndefinedRef)
  assert_eq(path_pos, ["aa"])
  assert_true(!b46_let_is_unstarted(scope_pos, "aa"))
  match b46_let_errors(scope_pos, "aa") {
    Some(errs) => assert_eq(errs[0].path, [])
    None => fail("expected cached raw aa error")
  }

  let ev_and_pos = Evaluator::new_with_config(EvalConfig::default())
  let scope_and_pos = b46_struct_scope(
    ev_and_pos, "{\n  a?: bool\n  let ok = true\n  let aa = a\n}",
  )
  let cond_and_pos = @syntax.parse_expr("ok && aa").unwrap()
  let v_and_pos = ev_and_pos.eval_expr_in_scope_with_use(
    scope_and_pos,
    cond_and_pos,
    ConditionOperand,
  )
  let (kind_and_pos, path_and_pos) = b46_first_path_and_kind(v_and_pos)
  assert_eq(kind_and_pos, UndefinedRef)
  assert_eq(path_and_pos, ["aa"])
  assert_true(!b46_let_is_unstarted(scope_and_pos, "aa"))
}

///|
test "batch3b b46 cached reads stay raw across ordinary and condition uses" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = b46_struct_scope(ev, "{\n  a?: bool\n  let ax = a\n}")
  let ident = @syntax.parse_expr("ax").unwrap()
  let ordinary = ev.eval_expr_in_scope(scope, ident)
  let (kind_o1, path_o1) = b46_first_path_and_kind(ordinary)
  assert_eq(kind_o1, UndefinedRef)
  assert_eq(path_o1, [])
  match b46_let_errors(scope, "ax") {
    Some(errs) => assert_eq(errs[0].path, [])
    None => fail("expected raw cached ax error")
  }
  let conditional = ev.eval_expr_in_scope_with_use(
    scope,
    ident,
    ConditionOperand,
  )
  let (kind_c1, path_c1) = b46_first_path_and_kind(conditional)
  assert_eq(kind_c1, UndefinedRef)
  assert_eq(path_c1, ["ax"])
  match b46_let_errors(scope, "ax") {
    Some(errs) => assert_eq(errs[0].path, [])
    None => fail("condition read polluted ax cache")
  }
  let ordinary2 = ev.eval_expr_in_scope(scope, ident)
  let (_, path_o2) = b46_first_path_and_kind(ordinary2)
  assert_eq(path_o2, [])
  let conditional2 = ev.eval_expr_in_scope_with_use(
    scope,
    ident,
    ConditionOperand,
  )
  let (_, path_c2) = b46_first_path_and_kind(conditional2)
  assert_eq(path_c2, ["ax"])

  let fscope = b46_struct_scope(ev, "{\n  a?: 1\n  b: a\n}")
  let bident = @syntax.parse_expr("b").unwrap()
  let fb = ev.eval_expr_in_scope(fscope, bident)
  let (_, fpath1) = b46_first_path_and_kind(fb)
  assert_eq(fpath1, [])
  match b46_field_errors(fscope, "b") {
    Some(errs) => assert_eq(errs[0].path, [])
    None => fail("expected raw cached field error")
  }
  let fbc = ev.eval_expr_in_scope_with_use(fscope, bident, ConditionOperand)
  let (_, fpath2) = b46_first_path_and_kind(fbc)
  assert_eq(fpath2, ["b"])
  match b46_field_errors(fscope, "b") {
    Some(errs) => assert_eq(errs[0].path, [])
    None => fail("condition read polluted field cache")
  }
  let fb2 = ev.eval_expr_in_scope(fscope, bident)
  let (_, fpath3) = b46_first_path_and_kind(fb2)
  assert_eq(fpath3, [])
}

///|
test "batch3b b46 condition reads preserve resource limit and recover" {
  let low_limits : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = Evaluator::new_with_config(EvalConfig::new(limits=low_limits))
  let low_scope = b46_struct_scope(low, "{\n  a?: bool\n  let zz = a\n}")
  let low_cond = @syntax.parse_expr("zz || zz").unwrap()
  let low_v = low.eval_expr_in_scope_with_use(
    low_scope,
    low_cond,
    ConditionOperand,
  )
  let (low_kind, low_path) = b46_first_path_and_kind(low_v)
  assert_eq(low_kind, ResourceLimit)
  assert_eq(low_path, [])
  assert_eq(low.budget.current_depth(), 0)

  let ev = Evaluator::new_with_config(EvalConfig::default())
  let bad_scope = b46_struct_scope(
    ev, "{\n  a?: bool\n  let zz = a\n  let aa = a\n}",
  )
  let bad = ev.eval_expr_in_scope_with_use(
    bad_scope,
    @syntax.parse_expr("zz || aa").unwrap(),
    ConditionOperand,
  )
  let (bad_kind, bad_path) = b46_first_path_and_kind(bad)
  assert_eq(bad_kind, UndefinedRef)
  assert_eq(bad_path, ["zz"])
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  let good_scope = b46_struct_scope(ev, "{\n  a: 1\n  b: a + 1\n}")
  let good = ev.eval_expr_in_scope(good_scope, @syntax.parse_expr("b").unwrap())
  assert_eq(good, Int(2N))
  assert_eq(ev.budget.current_depth(), 0)
}
