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
    "s: {\n  D=d: {a: 1}\n  d: {b: 2}\n  #Keep: D\n}\nu: s.d & {c: 3}\n",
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

///|
test "batch4a n31 self projection reads sibling slots" {
  plan_assert_u_fields("u: {\n  a: 1\n  b: u.a\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1\n  b: u[\"a\"]\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a?: 1\n  \"a\": 1\n  b: u.a\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a?: 1\n  \"a\": 1\n  b: u[\"a\"]\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a?: 1\n  a: 1\n  b: u[\"a\"]\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a?: 1\n  a: 1\n  k: \"a\"\n  b: u[k]\n}\n", [
    ("a", Int(1N)),
    ("k", String("a")),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  \"a\": 1\n  b: u[\"a\"]\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  \"a\"?: 1\n  \"a\": 1\n  b: u[\"a\"]\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  for
    src in ["u: {\n  a?: 1\n  b: u.a\n}\n", "u: {\n  a?: 1\n  b: u[\"a\"]\n}\n"] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    let errs = collect_errors(v)
    assert_true(errs.length() > 0)
    let mut found = false
    for e in errs {
      if e.kind == UndefinedRef &&
        e.path == ["u", "b"] &&
        e.message.contains("cannot reference optional field: a") {
        found = true
        match e.span {
          Some(sp) => {
            assert_eq(sp.start.line, 3)
            assert_eq(sp.start.column, 8)
          }
          None => fail("expected source span for optional absence")
        }
      }
    }
    assert_true(found)
  }
}

///|
fn batch4a_find_error(
  src : String,
  kind : CueErrorKind,
  path : Array[String],
  needle : String,
) -> CueError? {
  let v = eval_source(src)
  for e in collect_errors(v) {
    if e.kind == kind && e.path == path && e.message.contains(needle) {
      return Some(e)
    }
  }
  None
}

///|
fn batch4a_eval_toplevel(ev : Evaluator, src : String) -> Value raise {
  let scope = b46_struct_scope(ev, "{\n\{src}\n}")
  ev.eval_expr_in_scope(scope, @syntax.parse_expr("u").unwrap())
}

///|
test "batch4a n31 nested host projections and choices" {
  plan_assert_u_child_fields(
    "u: {\n  s: {\n    b: u.a\n  }\n  a: 1\n}\n",
    "s",
    [("b", Int(1N))],
  )
  let parent_child = eval_source(
    "u: {\n  a: 1\n  u: {\n    a: 2\n    b: u.a\n  }\n}\n",
  )
  assert_false(parent_child.is_bottom())
  let pc_u = plan_test_field(parent_child, "u").unwrap()
  assert_eq(plan_test_field(pc_u, "a"), Some(Int(1N)))
  let pc_inner = plan_test_field(pc_u, "u").unwrap()
  assert_eq(plan_test_field(pc_inner, "a"), Some(Int(2N)))
  assert_eq(plan_test_field(pc_inner, "b"), Some(Int(2N)))
  plan_assert_u_child_fields(
    "u: {\n  s: {\n    a: 3\n    b: s.a\n  }\n  x: s.b\n}\n",
    "s",
    [("a", Int(3N)), ("b", Int(3N))],
  )
  plan_assert_u_fields("u: {\n  a: {x: 1}\n  b: u.a\n  c: u.a.x\n}\n", [
    ("c", Int(1N)),
  ])
  plan_assert_u_child_fields("u: {\n  s: {a: {x: 3}, b: s.a.x}\n}\n", "s", [
    ("b", Int(3N)),
  ])
  plan_assert_u_fields("u: {\n  a: {x: 1}\n  b: u.a\n  c: b.x\n}\n", [
    ("c", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1\n  c: *{b: u.a} | {b: 2}\n}\n", [
    ("a", Int(1N)),
  ])
  let branch = eval_source("u: {\n  a: 1\n  c: *{b: u.a} | {b: 2}\n}\n")
  assert_false(branch.is_bottom())
  let branch_c = plan_test_field(plan_test_field(branch, "u").unwrap(), "c").unwrap()
  assert_eq(plan_test_field(branch_c, "b"), Some(Int(1N)))
  let host_c = eval_source("u: {\n  c: *{a: 1, b: c.a} | {a: 2, b: c.a}\n}\n")
  assert_false(host_c.is_bottom())
  let hc = plan_test_field(plan_test_field(host_c, "u").unwrap(), "c").unwrap()
  assert_eq(plan_test_field(hc, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(hc, "b"), Some(Int(1N)))
  plan_assert_u_fields("u: {\n  a: 1\n  c: *{b: u.a} | {b: 2}\n  d: c.b\n}\n", [
    ("d", Int(1N)),
  ])
  plan_assert_u_fields(
    "u: {\n  a: 1\n  c: (*{b: u.a} | {b: 2}) & {b: 1}\n}\n",
    [("a", Int(1N))],
  )
  plan_assert_u_fields("u: {\n  u: {a: 2, b: u.a}\n  a: 1\n  c: u.a\n}\n", [
    ("a", Int(1N)),
    ("c", Int(2N)),
  ])
}

///|
test "batch4a n31 cycles conflicts and optional diagnostics" {
  for
    src in [
      "u: {\n  a: *1 | b\n  b: u.a\n}\n", "u: {\n  a: b\n  b: u.a & 1\n}\n", "u: {\n  a: b\n  b: u.a\n} & {a: 1}\n",
    ] {
    plan_assert_u_fields(src, [("a", Int(1N)), ("b", Int(1N))])
  }
  plan_assert_unresolved_u("u: {\n  a: b\n  b: u.a\n}\n")
  plan_assert_u_fields("u: {\n  a?: 1\n  b: u.a\n} & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  match
    batch4a_find_error(
      "u: {\n  a?: 1\n  b: u.a\n} & {a: 2}\n",
      ValueConflict,
      ["u", "a"],
      "conflicting values",
    ) {
    Some(_) => ()
    None => fail("missing optional conjunction conflict at u.a")
  }
  match
    batch4a_find_error(
      "u: {\n  a: 1\n  b: u.a\n} & {a: 2}\n",
      ValueConflict,
      ["u", "a"],
      "conflicting values",
    ) {
    Some(_) => ()
    None => fail("missing required override conflict at u.a")
  }
  plan_assert_u_fields("u: {\n  a: 1\n  b: u.a\n} & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  b: u.a\n  a?: 1\n} & {a: 1}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  match
    batch4a_find_error(
      "u: {\n  b: u.a\n  if false {a: 1}\n}\n",
      Incomplete,
      ["u", "b"],
      "incomplete value",
    ) {
    Some(_) => ()
    None => fail("missing incomplete false-conditional projection")
  }
  match
    batch4a_find_error(
      "u: {\n  a?: 1\n  b: u.a\n  if false {a: 1}\n}\n",
      UndefinedRef,
      ["u", "b"],
      "cannot reference optional field: a",
    ) {
    Some(e) =>
      match e.span {
        Some(sp) => {
          assert_eq(sp.start.line, 3)
          assert_eq(sp.start.column, 8)
        }
        None => fail("missing optional span")
      }
    None => fail("missing optional false-conditional error")
  }
  match
    batch4a_find_error(
      "u: {\n  s: {\n    b: u.a\n  }\n  a?: 1\n}\n",
      UndefinedRef,
      ["u", "s", "b"],
      "cannot reference optional field: a",
    ) {
    Some(e) =>
      match e.span {
        Some(sp) => {
          assert_eq(sp.start.line, 3)
          assert_eq(sp.start.column, 10)
        }
        None => fail("missing nested optional span")
      }
    None => fail("missing nested optional error")
  }
  let nested_present = eval_source(
    "u: {\n  s: {\n    b: u.a\n  }\n  a?: 1\n  a: 2\n}\n",
  )
  let mut saw_nested_conflict = false
  for e in collect_errors(nested_present) {
    if e.path == ["u", "s", "b"] && e.kind == ValueConflict {
      saw_nested_conflict = true
    }
  }
  assert_true(saw_nested_conflict)
  plan_assert_u_fields("u: {\n  a?: 1\n  b: u.a\n  if true {a: 1}\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1 | _|_\n  b: u.a\n  if false {a: 1}\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  match
    batch4a_find_error(
      "u: {\n  b: u.a\n}\n",
      UndefinedRef,
      ["u", "b"],
      "undefined field: a",
    ) {
    Some(e) =>
      match e.span {
        Some(sp) => {
          assert_eq(sp.start.line, 2)
          assert_eq(sp.start.column, 8)
        }
        None => fail("missing undefined field span")
      }
    None => fail("missing undefined field error")
  }
  match
    batch4a_find_error(
      "u: {\n  k: \"a\"\n  b: u[k]\n}\n",
      UndefinedRef,
      ["u", "b"],
      "undefined field: a",
    ) {
    Some(e) =>
      match e.span {
        Some(sp) => {
          assert_eq(sp.start.line, 3)
          assert_eq(sp.start.column, 8)
        }
        None => fail("missing dynamic undefined field span")
      }
    None => fail("missing dynamic undefined field error")
  }
}

///|
test "batch4a n31 source generated and dynamic key projections" {
  plan_assert_u_fields("u: {\n  a: 1\n  k: \"a\"\n  b: u[k]\n}\n", [
    ("a", Int(1N)),
    ("k", String("a")),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  b: u[k]\n  k: \"a\"\n  a: 1\n}\n", [
    ("a", Int(1N)),
    ("k", String("a")),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields(
    "u: {\n  b: u[k]\n  k: \"a\"\n  a?: 1\n  \"a\": 1\n}\n",
    [("a", Int(1N)), ("k", String("a")), ("b", Int(1N))],
  )
  plan_assert_u_fields("u: {\n  a: 1\n  k: \"a\" + \"\"\n  b: u[k]\n}\n", [
    ("a", Int(1N)),
    ("k", String("a")),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  k: \"a\"\n  \"\\(k)\": 1\n  b: u[k]\n}\n", [
    ("k", String("a")),
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  b: u[k]\n  k: \"a\"\n  if true {a: 1}\n}\n", [
    ("a", Int(1N)),
    ("k", String("a")),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields(
    "u: {\n  b: u[k]\n  k: \"a\"\n  for x in [1] {\"\\(k)\": x}\n}\n",
    [("a", Int(1N)), ("k", String("a")), ("b", Int(1N))],
  )
  plan_assert_u_fields(
    "u: {\n  k: \"a\"\n  for x in [1] {\"\\(k)\": x}\n  b: u[k]\n}\n",
    [("a", Int(1N)), ("k", String("a")), ("b", Int(1N))],
  )
  plan_assert_u_fields(
    "u: {\n  a: 1\n  for k in [\"b\"] {\"\\(k)\": u.a}\n}\n",
    [("a", Int(1N)), ("b", Int(1N))],
  )
  plan_assert_u_fields("u: {\n  a: 1\n  b: u.a\n  if true {c: 2}\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
    ("c", Int(2N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1\n  b: u.a\n  if a == 1 {c: 2}\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
    ("c", Int(2N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1\n  if true {b: u.a}\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1\n  if a == 1 {b: u.a}\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields(
    "u: {\n  a: 1\n  k: \"a\"\n  b: u[k]\n  if false {a: 2}\n}\n",
    [("a", Int(1N)), ("k", String("a")), ("b", Int(1N))],
  )
  plan_assert_u_fields("u: {\n  a: 1\n  b: u.a\n  if b == 1 {c: 2}\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
    ("c", Int(2N)),
  ])
  let list_v = eval_source("u: {\n  a: 1\n  xs: [u.a, u.a]\n}\n")
  assert_false(list_v.is_bottom())
  let list_u = plan_test_field(list_v, "u").unwrap()
  match plan_test_field(list_u, "xs") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N), Int(1N)])
    _ => fail("expected host sibling list projection")
  }
}

///|
test "batch4a n31 aliases instances isolation budget recovery" {
  plan_assert_u_fields("u: {\n  a: 1\n  let X = u\n  b: X.a\n}\n", [
    ("a", Int(1N)),
    ("b", Int(1N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1\n  let X = {a: 9}\n  b: X.a\n}\n", [
    ("a", Int(1N)),
    ("b", Int(9N)),
  ])
  plan_assert_u_fields("u: {\n  a: 1\n  xs: [for u in [{a: 9}] {u.a}]\n}\n", [
    ("a", Int(1N)),
  ])
  let instances = eval_source(
    "x: {\n  a: 1\n  b: x.a\n}\ny: {\n  a: 2\n  b: y.a\n}\n",
  )
  assert_false(instances.is_bottom())
  let xv = plan_test_field(instances, "x").unwrap()
  let yv = plan_test_field(instances, "y").unwrap()
  assert_eq(plan_test_field(xv, "b"), Some(Int(1N)))
  assert_eq(plan_test_field(yv, "b"), Some(Int(2N)))
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let good = batch4a_eval_toplevel(ev, "u: {\n  a: 1\n  b: u.a\n}\n")
  assert_false(good.is_bottom())
  assert_eq(plan_test_field(good, "b"), Some(Int(1N)))
  assert_true(ev.host_frames.is_empty())
  assert_false(ev.plan_pending)
  assert_eq(ev.budget.current_depth(), 0)
  let bad = batch4a_eval_toplevel(ev, "u: {\n  a?: 1\n  b: u.a\n}\n")
  assert_true(bad.is_bottom())
  assert_true(ev.host_frames.is_empty())
  assert_false(ev.plan_pending)
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
  let recovered = batch4a_eval_toplevel(ev, "u: {\n  a: 2\n  b: u.a\n}\n")
  assert_false(recovered.is_bottom())
  assert_eq(plan_test_field(recovered, "b"), Some(Int(2N)))
  assert_true(ev.host_frames.is_empty())
  let low_limits : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = Evaluator::new_with_config(EvalConfig::new(limits=low_limits))
  let limited = batch4a_eval_toplevel(low, "u: {\n  a: 1\n  b: u.a\n}\n")
  assert_true(limited.is_bottom())
  let mut saw_limit = false
  for e in collect_errors(limited) {
    if e.kind == ResourceLimit {
      saw_limit = true
    }
  }
  assert_true(saw_limit)
  assert_true(low.host_frames.is_empty())
  assert_false(low.plan_pending)
  assert_eq(low.budget.current_depth(), 0)
}

///|
fn batch4a_r2_part_fields(
  value : Value,
  part : String,
  n : Int32,
  rate : Int32,
) -> Unit raise {
  let node = plan_test_field(value, part).unwrap()
  assert_eq(plan_test_field(node, "n"), Some(Int(BigInt::from_int(n))))
  assert_eq(plan_test_field(node, "rate"), Some(Int(BigInt::from_int(rate))))
}

///|
test "batch4a r2 n31a constraint head keeps original rhs plan" {
  for
    src in [
      "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: close(v.part) & {n: 11}\n}\n",
      "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: {n: 11} & close(v.part)\n}\n",
      "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: v.part & {n: 11}\n}\n",
      "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: {v.part, n: 11}\n}\n",
    ] {
    let value = eval_source(src)
    assert_false(value.is_bottom())
    let v = plan_test_field(value, "v").unwrap()
    batch4a_r2_part_fields(v, "part", 3, 6)
    batch4a_r2_part_fields(v, "copy", 11, 22)
  }
  let multiple = eval_source(
    "v: {\n  part: {n: *3 | int, rate: n * 2}\n  c1: close(v.part) & {n: 11}\n  c2: close(v.part) & {n: 12}\n  c3: {v.part, n: 13}\n}\n",
  )
  assert_false(multiple.is_bottom())
  let mv = plan_test_field(multiple, "v").unwrap()
  batch4a_r2_part_fields(mv, "part", 3, 6)
  batch4a_r2_part_fields(mv, "c1", 11, 22)
  batch4a_r2_part_fields(mv, "c2", 12, 24)
  batch4a_r2_part_fields(mv, "c3", 13, 26)
  let rate6 = eval_source(
    "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: close(v.part) & {n: 11, rate: 6}\n}\n",
  )
  assert_true(rate6.is_bottom())
  let mut saw_rate_conflict = false
  for e in collect_errors(rate6) {
    if e.kind == ValueConflict &&
      e.path == ["v", "copy", "rate"] &&
      e.message.contains("conflicting values") {
      saw_rate_conflict = true
    }
  }
  assert_true(saw_rate_conflict)
  let rate22 = eval_source(
    "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: close(v.part) & {n: 11, rate: 22}\n}\n",
  )
  assert_false(rate22.is_bottom())
  let rv = plan_test_field(rate22, "v").unwrap()
  batch4a_r2_part_fields(rv, "part", 3, 6)
  batch4a_r2_part_fields(rv, "copy", 11, 22)
  let dot_proj = eval_source(
    "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: (v[\"part\"] & {n: 11}).rate\n}\n",
  )
  assert_false(dot_proj.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(dot_proj, "v").unwrap(), "copy"),
    Some(Int(22N)),
  )
  let list_proj = eval_source(
    "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: [v.part & {n: 11}]\n}\n",
  )
  assert_false(list_proj.is_bottom())
  match plan_test_field(plan_test_field(list_proj, "v").unwrap(), "copy") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "n"), Some(Int(11N)))
          assert_eq(plan_test_field(item, "rate"), Some(Int(22N)))
        }
        _ => fail("expected one projected copy element")
      }
    _ => fail("expected projected copy list")
  }
  let override_src = eval_source("v: {x: *1 | int, y: x + 1} & {x: 5}\n")
  assert_false(override_src.is_bottom())
  let ov = plan_test_field(override_src, "v").unwrap()
  assert_eq(plan_test_field(ov, "x"), Some(Int(5N)))
  assert_eq(plan_test_field(ov, "y"), Some(Int(6N)))
}

///|
test "batch4a r2 n31b host projection embed descriptor" {
  for
    src in [
      "u: {\n  a: {x: 2}\n  b: {u.a}\n}\n", "u: {\n  a: {x: 2}\n  b: {u[\"a\"]}\n}\n",
      "u: {\n  a: {x: 2}\n  b: {if true {u.a}}\n}\n", "u: {\n  a: {x: 2}\n  b: {let t = u.a, t}\n}\n",
      "u: {\n  a: {x: 2}\n  b: {close(u.a)}\n}\n",
    ] {
    let value = eval_source(src)
    assert_false(value.is_bottom())
    let u = plan_test_field(value, "u").unwrap()
    let b = plan_test_field(u, "b").unwrap()
    assert_eq(plan_test_field(b, "x"), Some(Int(2N)))
  }
  let extra = eval_source("u: {\n  a: {x: 2}\n  b: {u.a, z: 4}\n}\n")
  assert_false(extra.is_bottom())
  let eu = plan_test_field(extra, "u").unwrap()
  let eb = plan_test_field(eu, "b").unwrap()
  assert_eq(plan_test_field(eb, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(eb, "z"), Some(Int(4N)))
  let conflict = eval_source("u: {\n  a: {x: 2}\n  b: {u.a, x: 3}\n}\n")
  assert_true(conflict.is_bottom())
  let mut saw_conflict = false
  for e in collect_errors(conflict) {
    if e.kind == ValueConflict && e.path == ["u", "b", "x"] {
      saw_conflict = true
    }
  }
  assert_true(saw_conflict)
  let vcopy = eval_source(
    "v: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: {v.part, n: 11}\n}\n",
  )
  assert_false(vcopy.is_bottom())
  let vv = plan_test_field(vcopy, "v").unwrap()
  batch4a_r2_part_fields(vv, "part", 3, 6)
  batch4a_r2_part_fields(vv, "copy", 11, 22)
}

///|
test "batch4a r2 head resolver original terms merge before force" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let part_expr = @syntax.parse_expr("{n: *3 | int, rate: n * 2}").unwrap()
  let part_group : FieldGroup = {
    name: "part",
    kind: Regular,
    constraint: Normal,
    entries: [{ scope, payload: FieldExpr(part_expr), }],
    state: Unstarted,
    plan_ctx_id: 0,
    plan_slot_idx: -1,
  }
  let binding : HostBinding = {
    host_id: 1,
    owner_scope_id: scope.id,
    key: FieldKey::new(Regular, "u", scope.owner_pkg_id),
    owner_pkg: scope.owner_pkg_id,
    parent_host_id: 0,
  }
  let slot_index : Map[String, Int32] = Map([])
  slot_index.set(
    field_key_cache_key(FieldKey::new(Regular, "part", scope.owner_pkg_id)),
    0,
  )
  let env : HostSlotEnv = {
    binding,
    view_generation: 1,
    slot_groups: [part_group],
    slot_owner_scopes: [scope],
    slot_index,
    phase: HostBuildingContext,
    selection_identity: "",
    ctx_id: 0,
    potential_fields: [],
    dynamic_sources: false,
    dynamic_keys: Map([]),
  }
  ev.host_frames.push({ binding, env: Some(env), prep: None, })
  let slot_ref : HostSlotRef = {
    host_binding: binding,
    segment: HostSlotField(FieldKey::new(Regular, "part", scope.owner_pkg_id)),
    access_span: None,
    view_generation: 1,
    selection_identity: "",
  }
  let slot_pid = match ev.alloc_plan(PHostSlot(slot_ref)) {
    Ok(pid) => pid
    Err(_) => fail("alloc host slot plan failed")
  }
  let term = match ev.resolve_constraint_head(slot_pid) {
    ConstraintHeadReady(term) => term
    ConstraintHeadWaiting => fail("head resolution unexpectedly pending")
    ConstraintHeadFailed(_) => fail("head resolution unexpectedly failed")
  }
  assert_true(term != slot_pid)
  let (participants, _, _, _) = match ev.collect_plan_instance_parts([term]) {
    Ok(parts) => parts
    Err(_) => fail("resolved head participants failed")
  }
  assert_true(participants.length() > 0)
  let mut saw_part = false
  for pid in participants {
    match ev.plan_nodes[pid] {
      PStruct(node) =>
        if node.regular_fields.contains("n") &&
          node.regular_fields.contains("rate") {
          saw_part = true
        }
      _ => ()
    }
  }
  assert_true(saw_part)
  let override_pid = match
    ev.plan_term_for_expr(scope, @syntax.parse_expr("{n: 11}").unwrap()) {
    Ok(Some(pid)) => pid
    Ok(None) => fail("override plan missing")
    Err(_) => fail("override plan failed")
  }
  let merged = match ev.normalize_meet([slot_pid, override_pid]) {
    Ok(pid) => pid
    Err(_) => fail("normalize merge failed")
  }
  match ev.materialize_plan_outcome(merged) {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(plan_test_field(v, "n"), Some(Int(11N)))
      assert_eq(plan_test_field(v, "rate"), Some(Int(22N)))
    }
    PlanPending => fail("merged host constraint pending")
  }
  let closed = match ev.demand_close_term(term) {
    DemandCloseReady(pid) => pid
    DemandCloseWaiting => fail("close head pending")
    DemandCloseFailed(_) => fail("close head failed")
  }
  let closed_merged = match ev.normalize_meet([closed, override_pid]) {
    Ok(pid) => pid
    Err(_) => fail("close normalize merge failed")
  }
  match ev.materialize_plan_outcome(closed_merged) {
    PlanReady(v, _) => {
      assert_false(v.is_bottom())
      assert_eq(plan_test_field(v, "n"), Some(Int(11N)))
      assert_eq(plan_test_field(v, "rate"), Some(Int(22N)))
    }
    PlanPending => fail("closed host constraint pending")
  }
  assert_eq(ev.plan_constraint_head_active.length(), 0)
  assert_eq(ev.host_frames.length(), 1)
  assert_true(ev.host_frames[0].prep is None)
  assert_eq(ev.budget.current_depth(), 0)
  ignore(ev.host_frames.pop())
}

///|
test "batch4a r2 head resolver dynamic key retry and view expand" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let struct_expr = @syntax.parse_expr("{x: 2}").unwrap()
  let a_group : FieldGroup = {
    name: "a",
    kind: Regular,
    constraint: Normal,
    entries: [{ scope, payload: FieldExpr(struct_expr), }],
    state: Unstarted,
    plan_ctx_id: 0,
    plan_slot_idx: -1,
  }
  let binding : HostBinding = {
    host_id: 2,
    owner_scope_id: scope.id,
    key: FieldKey::new(Regular, "u", scope.owner_pkg_id),
    owner_pkg: scope.owner_pkg_id,
    parent_host_id: 0,
  }
  let slot_index : Map[String, Int32] = Map([])
  slot_index.set(
    field_key_cache_key(FieldKey::new(Regular, "a", scope.owner_pkg_id)),
    0,
  )
  let env : HostSlotEnv = {
    binding,
    view_generation: 1,
    slot_groups: [a_group],
    slot_owner_scopes: [scope],
    slot_index,
    phase: HostBuildingContext,
    selection_identity: "",
    ctx_id: 0,
    potential_fields: [],
    dynamic_sources: false,
    dynamic_keys: Map([]),
  }
  ev.host_frames.push({ binding, env: Some(env), prep: None, })
  let key_pid = match
    ev.plan_or_expr(scope, @syntax.parse_expr("\"a\"").unwrap(), Map([])) {
    Ok(pid) => pid
    Err(_) => fail("dynamic key plan failed")
  }
  let slot_ref : HostSlotRef = {
    host_binding: binding,
    segment: HostSlotDynamicKey(key_pid),
    access_span: None,
    view_generation: 1,
    selection_identity: "",
  }
  let slot_pid = match ev.alloc_plan(PHostSlot(slot_ref)) {
    Ok(pid) => pid
    Err(_) => fail("alloc dynamic host slot failed")
  }
  let term = match ev.resolve_constraint_head(slot_pid) {
    ConstraintHeadReady(term) => term
    ConstraintHeadWaiting => fail("dynamic head unexpectedly pending")
    ConstraintHeadFailed(_) => fail("dynamic head unexpectedly failed")
  }
  match ev.materialize_plan_outcome(term) {
    PlanReady(v, _) => assert_eq(plan_test_field(v, "x"), Some(Int(2N)))
    PlanPending => fail("dynamic head term pending")
  }
  assert_eq(env.dynamic_keys.length(), 1)
  assert_true(env.dynamic_keys.contains(key_pid))
  ev.plan_nodes[key_pid] = PConflict([
    CueError::new(InvalidOp, "dynamic key must not be reevaluated"),
  ])
  let term2 = match ev.resolve_constraint_head(slot_pid) {
    ConstraintHeadReady(term) => term
    ConstraintHeadWaiting => fail("cached dynamic head pending")
    ConstraintHeadFailed(_) => fail("cached dynamic head failed")
  }
  match ev.materialize_plan_outcome(term2) {
    PlanReady(v, _) => assert_eq(plan_test_field(v, "x"), Some(Int(2N)))
    PlanPending => fail("cached dynamic head term pending")
  }
  assert_eq(env.dynamic_keys.length(), 1)
  let view = match ev.build_plan_source_view([], Map([]), []) {
    Ok(v) => v
    Err(_) => fail("empty source view creation failed")
  }
  let desc : PlanEmbedSourceDesc = {
    source_key: "r2_src",
    spec_key: "r2_spec",
    steps: [],
    steps_parent_depth: 0,
    expr: @syntax.parse_expr("u.a").unwrap(),
    path: [],
    recipes: [],
    closes: [],
    owner_pkg: 0,
    under_closed: false,
    lexical: false,
    identity: "r2_id",
    fallback_value: None,
    fallback_origin: FieldValueDerived,
    resolved_fields: [],
    closed: false,
  }
  match
    ev.expand_plan_embed_term_into_view(view, term, desc, 0, "r2", false, -1) {
    Err(_) => fail("view expansion of resolved head failed")
    Ok(_) => ()
  }
  assert_false(view.pending)
  assert_eq(view.slot_groups.length(), 1)
  assert_eq(view.slot_groups[0].name, "x")
  assert_eq(ev.plan_constraint_head_active.length(), 0)
  assert_eq(ev.host_frames.length(), 1)
  assert_eq(ev.budget.current_depth(), 0)
  ignore(ev.host_frames.pop())
  // Pending retry in HostCollecting: an empty view waits, then resolves the
  // slot added to the current view generation without caching Waiting.
  let ev2 = Evaluator::new_with_config(EvalConfig::default())
  let scope2 = ev2.new_scope(None)
  let binding2 : HostBinding = {
    host_id: 3,
    owner_scope_id: scope2.id,
    key: FieldKey::new(Regular, "u", scope2.owner_pkg_id),
    owner_pkg: scope2.owner_pkg_id,
    parent_host_id: 0,
  }
  let env2 : HostSlotEnv = {
    binding: binding2,
    view_generation: 1,
    slot_groups: [],
    slot_owner_scopes: [],
    slot_index: Map([]),
    phase: HostCollecting,
    selection_identity: "",
    ctx_id: 0,
    potential_fields: [],
    dynamic_sources: false,
    dynamic_keys: Map([]),
  }
  ev2.host_frames.push({ binding: binding2, env: Some(env2), prep: None, })
  let slot_ref2 : HostSlotRef = {
    host_binding: binding2,
    segment: HostSlotField(FieldKey::new(Regular, "a", scope2.owner_pkg_id)),
    access_span: None,
    view_generation: 1,
    selection_identity: "",
  }
  let slot_pid2 = match ev2.alloc_plan(PHostSlot(slot_ref2)) {
    Ok(pid) => pid
    Err(_) => fail("alloc pending host slot failed")
  }
  match ev2.resolve_constraint_head(slot_pid2) {
    ConstraintHeadWaiting => ()
    _ => fail("missing collecting slot must be waiting")
  }
  match ev2.materialize_plan_outcome(slot_pid2) {
    PlanPending => ()
    _ => fail("missing collecting slot must materialize pending")
  }
  let retry_group : FieldGroup = {
    name: "a",
    kind: Regular,
    constraint: Normal,
    entries: [
      { scope: scope2, payload: FieldExpr(@syntax.parse_expr("3").unwrap()), },
    ],
    state: Unstarted,
    plan_ctx_id: 0,
    plan_slot_idx: -1,
  }
  env2.slot_groups.push(retry_group)
  env2.slot_owner_scopes.push(scope2)
  env2.slot_index.set(
    field_key_cache_key(FieldKey::new(Regular, "a", scope2.owner_pkg_id)),
    0,
  )
  let retry_term = match ev2.resolve_constraint_head(slot_pid2) {
    ConstraintHeadReady(term) => term
    ConstraintHeadWaiting => fail("retry head still pending")
    ConstraintHeadFailed(_) => fail("retry head failed")
  }
  match ev2.materialize_plan_outcome(retry_term) {
    PlanReady(v, _) => assert_eq(v, Int(3N))
    PlanPending => fail("retry term pending")
  }
  match ev2.materialize_plan_outcome(slot_pid2) {
    PlanReady(v, _) => assert_eq(v, Int(3N))
    PlanPending => fail("retry slot pending")
  }
  assert_eq(ev2.plan_constraint_head_active.length(), 0)
  assert_eq(ev2.host_frames.length(), 1)
  assert_eq(ev2.budget.current_depth(), 0)
  ignore(ev2.host_frames.pop())
}

///|
test "batch4a r2 close embed budget and sibling recovery" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let base_src = "u: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: close(u.part) & {n: 11}\n}\n"
  let good = batch4a_eval_toplevel(ev, base_src)
  assert_false(good.is_bottom())
  batch4a_r2_part_fields(good, "part", 3, 6)
  batch4a_r2_part_fields(good, "copy", 11, 22)
  assert_true(ev.host_frames.is_empty())
  assert_false(ev.plan_pending)
  assert_eq(ev.plan_constraint_head_active.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
  let bad = batch4a_eval_toplevel(
    ev, "u: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: close(u.part) & {n: 11, rate: 6}\n}\n",
  )
  assert_true(bad.is_bottom())
  let mut saw_conflict = false
  for e in collect_errors(bad) {
    if e.kind == ValueConflict &&
      e.path.length() > 0 &&
      e.path[e.path.length() - 1] == "rate" {
      saw_conflict = true
    }
  }
  assert_true(saw_conflict)
  assert_true(ev.host_frames.is_empty())
  assert_false(ev.plan_pending)
  assert_eq(ev.plan_constraint_head_active.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  let recovered = batch4a_eval_toplevel(
    ev, "u: {\n  part: {n: *3 | int, rate: n * 2}\n  copy: close(u.part) & {n: 12}\n}\n",
  )
  assert_false(recovered.is_bottom())
  batch4a_r2_part_fields(recovered, "part", 3, 6)
  batch4a_r2_part_fields(recovered, "copy", 12, 24)
  let embed = batch4a_eval_toplevel(ev, "u: {\n  a: {x: 2}\n  b: {u.a}\n}\n")
  assert_false(embed.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(embed, "b").unwrap(), "x"),
    Some(Int(2N)),
  )
  assert_true(ev.host_frames.is_empty())
  assert_false(ev.plan_pending)
  assert_eq(ev.plan_constraint_head_active.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
  let scalar_embed = batch4a_eval_toplevel(ev, "u: {\n  a: 2\n  b: {u.a}\n}\n")
  assert_false(scalar_embed.is_bottom())
  assert_eq(plan_test_field(scalar_embed, "b"), Some(Int(2N)))
  let list_embed = batch4a_eval_toplevel(ev, "u: {\n  a: [1]\n  b: {u.a}\n}\n")
  assert_false(list_embed.is_bottom())
  match plan_test_field(list_embed, "b") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected scalar list host embed")
  }
  let choice_embed = batch4a_eval_toplevel(
    ev, "u: {\n  a: *2 | 3\n  b: {u.a}\n}\n",
  )
  assert_false(choice_embed.is_bottom())
  assert_eq(plan_test_field(choice_embed, "b"), Some(Int(2N)))
  assert_true(ev.host_frames.is_empty())
  assert_false(ev.plan_pending)
  assert_eq(ev.plan_constraint_head_active.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  let cycle_ev = Evaluator::new_with_config(EvalConfig::default())
  let cyclic = batch4a_eval_toplevel(cycle_ev, "u: {\n  a: b\n  b: u.a\n}\n")
  assert_false(cyclic.is_bottom())
  assert_true(cycle_ev.host_frames.is_empty())
  assert_false(cycle_ev.plan_pending)
  assert_eq(cycle_ev.plan_constraint_head_active.length(), 0)
  assert_eq(cycle_ev.budget.current_depth(), 0)
  let solved = batch4a_eval_toplevel(
    cycle_ev, "u: {\n  a: b\n  b: u.a\n} & {a: 1}\n",
  )
  assert_false(solved.is_bottom())
  assert_eq(plan_test_field(solved, "a"), Some(Int(1N)))
  assert_eq(plan_test_field(solved, "b"), Some(Int(1N)))
  let low_limits : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = Evaluator::new_with_config(EvalConfig::new(limits=low_limits))
  let limited = batch4a_eval_toplevel(low, base_src)
  assert_true(limited.is_bottom())
  let mut saw_limit = false
  for e in collect_errors(limited) {
    if e.kind == ResourceLimit {
      saw_limit = true
    }
  }
  assert_true(saw_limit)
  assert_true(low.host_frames.is_empty())
  assert_false(low.plan_pending)
  assert_eq(low.plan_constraint_head_active.length(), 0)
  assert_eq(low.budget.current_depth(), 0)
}

///|
fn batch4a_r3_single_item_named(
  value : Value,
  field : String,
  n : Int32,
  y : Int32,
) -> Unit raise {
  match plan_test_field(value, field) {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "n"), Some(Int(BigInt::from_int(n))))
          assert_eq(plan_test_field(item, "y"), Some(Int(BigInt::from_int(y))))
        }
        _ => fail("expected one list item")
      }
    _ => fail("expected list field")
  }
}

///|
fn batch4a_r3_has_conflict_at(
  value : Value,
  path : Array[String],
) -> Unit raise {
  assert_true(value.is_bottom())
  let mut saw = false
  for e in collect_errors(value) {
    if e.kind == ValueConflict && e.path == path {
      saw = true
    }
  }
  assert_true(saw)
}

///|
test "batch4a r3 n31a list embed keeps original element constraints" {
  let cases : Array[String] = [
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: {u.a} & [{n: 8}]\n}\n", "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: [{n: 8}] & {u.a}\n}\n",
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: {if true {u.a}} & [{n: 8}]\n}\n",
    "u: {\n  a: [for i in [1] {{n: *2 | int, y: n + 3}}]\n  b: {u.a} & [{n: 8}]\n}\n",
    "u: {\n  a: [{n: *2 | int, y: n + 3}, ...]\n  b: {u.a} & [{n: 8}]\n}\n",
  ]
  for src in cases {
    let value = eval_source(src)
    assert_false(value.is_bottom())
    let u = plan_test_field(value, "u").unwrap()
    batch4a_r3_single_item_named(u, "a", 2, 5)
    batch4a_r3_single_item_named(u, "b", 8, 11)
  }
  let conflict = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: {u.a} & [{n: 8, y: 5}]\n}\n",
  )
  batch4a_r3_has_conflict_at(conflict, ["u", "b", "0", "y"])
  let explicit = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: {u.a} & [{n: 8, y: 11}]\n}\n",
  )
  assert_false(explicit.is_bottom())
  let u = plan_test_field(explicit, "u").unwrap()
  batch4a_r3_single_item_named(u, "a", 2, 5)
  batch4a_r3_single_item_named(u, "b", 8, 11)
}

///|
test "batch4a r3 n31b close choice embed replays selected arm" {
  for
    src in [
      "u: {\n  a: {x: 2} | {x: 2}\n  b: {close(u.a)}\n}\n", "u: {\n  a: {x: 2} | {x: 2}\n  b: {close(u[\"a\"])}\n}\n",
      "u: {\n  a: {x: 2} | {x: 2}\n  b: {close(u[\"a\"]), x: 2}\n}\n",
    ] {
    let value = eval_source(src)
    assert_false(value.is_bottom())
    let u = plan_test_field(value, "u").unwrap()
    let b = plan_test_field(u, "b").unwrap()
    assert_eq(plan_test_field(b, "x"), Some(Int(2N)))
  }
  let arith = eval_source(
    "u: {\n  a: {n: *2 | int, y: n + 3} |\n     {n: *2 | int, y: n + 3}\n  b: {close(u.a), n: 8}\n}\n",
  )
  assert_false(arith.is_bottom())
  let ab = plan_test_field(plan_test_field(arith, "u").unwrap(), "b").unwrap()
  assert_eq(plan_test_field(ab, "n"), Some(Int(8N)))
  assert_eq(plan_test_field(ab, "y"), Some(Int(11N)))
  let nested = eval_source(
    "u: {\n  a: {\n    n: *2 | int\n    y: n + 3\n    ({z: 4} | {z: 4})\n  }\n  b: {close(u.a), n: 8}\n}\n",
  )
  assert_false(nested.is_bottom())
  let nb = plan_test_field(plan_test_field(nested, "u").unwrap(), "b").unwrap()
  assert_eq(plan_test_field(nb, "n"), Some(Int(8N)))
  assert_eq(plan_test_field(nb, "y"), Some(Int(11N)))
  assert_eq(plan_test_field(nb, "z"), Some(Int(4N)))
  let conflict = eval_source(
    "u: {\n  a: {x: 2} | {x: 2}\n  b: {close(u.a), x: 3}\n}\n",
  )
  batch4a_r3_has_conflict_at(conflict, ["u", "b", "x"])
}

///|
test "batch4a r3 close view keeps open fields and rejects list close" {
  let extra = eval_source("u: {\n  a: {x: 2}\n  b: {close(u.a), z: 4}\n}\n")
  assert_false(extra.is_bottom())
  let eb = plan_test_field(plan_test_field(extra, "u").unwrap(), "b").unwrap()
  assert_eq(plan_test_field(eb, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(eb, "z"), Some(Int(4N)))
  let ambiguous = eval_source(
    "u: {\n  a: {x: 2} | {x: 3}\n  b: {close(u.a)}\n}\n",
  )
  assert_true(ambiguous.is_bottom())
  let list_close = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: {close(u.a)} & [{n: 8}]\n}\n",
  )
  assert_true(list_close.is_bottom())
}

///|
test "batch4a r3 n31a broader list embed variants" {
  let two = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}, {n: *3 | int, y: n + 4}]\n  b: {u.a} & [{n: 8}, {n: 9}]\n}\n",
  )
  assert_false(two.is_bottom())
  let u = plan_test_field(two, "u").unwrap()
  match plan_test_field(u, "b") {
    Some(List(l)) =>
      match l.elems {
        [first, second] => {
          assert_eq(plan_test_field(first, "y"), Some(Int(11N)))
          assert_eq(plan_test_field(second, "y"), Some(Int(13N)))
        }
        _ => fail("expected two list elements")
      }
    _ => fail("expected two element list")
  }
  for
    i, src in [
      "u: {\n  let k = \"a\"\n  a: [{n: *2 | int, y: n + 3}]\n  b: {u[k]} & [{n: 8}]\n}\n",
      "u: {\n  a: [{n: *2 | int, y: n + 3}, ...]\n  b: {u.a} & [{n: 8}, ...]\n}\n",
      "u: {\n  a: [{n: *2 | int, y: n + 3} | {n: *2 | int, y: n + 3}]\n  b: {u.a} & [{n: 8}]\n}\n",
      "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: [{n: 8}] & {u.a}\n}\n",
    ] {
    let value = eval_source(src)
    assert_false(value.is_bottom())
    let ub = plan_test_field(value, "u").unwrap()
    match plan_test_field(ub, "b") {
      Some(List(_)) => batch4a_r3_single_item_named(ub, "b", 8, 11)
      _ => fail("case failed: " + i.to_string() + " -> " + repr(ub))
    }
  }
  let in_comp = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: [for i in [1] {{x: {u.a} & [{n: 8}]}}]\n}\n",
  )
  assert_false(in_comp.is_bottom())
  match plan_test_field(plan_test_field(in_comp, "u").unwrap(), "b") {
    Some(List(l)) =>
      match l.elems {
        [item] =>
          match plan_test_field(item, "x") {
            Some(List(l2)) =>
              match l2.elems {
                [elem] => {
                  assert_eq(plan_test_field(elem, "n"), Some(Int(8N)))
                  assert_eq(plan_test_field(elem, "y"), Some(Int(11N)))
                }
                _ => fail("expected one nested list item")
              }
            _ => fail("expected x list field")
          }
        _ => fail("expected one comprehension item")
      }
    _ => fail("expected comprehension list")
  }
  let choice = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}] | [{n: *2 | int, y: n + 3}]\n  b: {u.a} & [{n: 8}]\n}\n",
  )
  if choice.is_bottom() {
    fail("choice bottom: " + repr(choice))
  }
  let cu = plan_test_field(choice, "u").unwrap()
  match plan_test_field(cu, "b") {
    Some(List(_)) => batch4a_r3_single_item_named(cu, "b", 8, 11)
    _ => fail("choice bad b: " + repr(cu))
  }
  let len_conflict = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: {u.a} & [{n: 8}, {n: 9}]\n}\n",
  )
  assert_true(len_conflict.is_bottom())
  let list_choice_diff = eval_source(
    "u: {\n  a: [{n: 1, y: 2}] | [{n: 3, y: 4}]\n  b: {u.a} & [{n: 8}]\n}\n",
  )
  assert_true(list_choice_diff.is_bottom())
  let struct_close = eval_source(
    "u: {\n  a: {L: [{n: *2 | int, y: n + 3}]}\n  b: close(u.a) & {L: [{n: 8}]}\n}\n",
  )
  assert_false(struct_close.is_bottom())
  let sb = plan_test_field(plan_test_field(struct_close, "u").unwrap(), "b").unwrap()
  match plan_test_field(sb, "L") {
    Some(List(_)) => batch4a_r3_single_item_named(sb, "L", 8, 11)
    _ => fail("struct_close bad b: " + repr(sb))
  }
}

///|
test "batch4a r3 n31b broader close choice variants" {
  for
    src in [
      "u: {\n  a: {s: {x: 2} | {x: 2}}\n  b: {close(u.a.s)}\n}\n", "u: {\n  let k = \"a\"\n  a: {x: 2} | {x: 2}\n  b: {close(u[k])}\n}\n",
    ] {
    let value = eval_source(src)
    assert_false(value.is_bottom())
    let b = plan_test_field(plan_test_field(value, "u").unwrap(), "b").unwrap()
    assert_eq(plan_test_field(b, "x"), Some(Int(2N)))
  }
  let extra = eval_source(
    "u: {\n  a: {x: 2} | {x: 2}\n  b: {close(u.a), z: 4}\n}\n",
  )
  assert_false(extra.is_bottom())
  let eb = plan_test_field(plan_test_field(extra, "u").unwrap(), "b").unwrap()
  assert_eq(plan_test_field(eb, "z"), Some(Int(4N)))
  let ambiguous = eval_source(
    "u: {\n  a: {x: 2, p: 1} | {x: 2, q: 2}\n  b: {close(u.a), x: 2}\n}\n",
  )
  assert_true(ambiguous.is_bottom())
  let optional = eval_source(
    "u: {\n  a: {x: 2, y?: 1} | {x: 2, z?: 3}\n  b: {close(u.a), x: 2}\n}\n",
  )
  assert_true(optional.is_bottom())
}

///|
test "batch4a r3 embed conjunction and choice forms" {
  let and_list = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}]\n  b: {u.a & [{n: 8}]}\n}\n",
  )
  assert_false(and_list.is_bottom())
  batch4a_r3_single_item_named(
    plan_test_field(and_list, "u").unwrap(),
    "b",
    8,
    11,
  )
  let and_struct = eval_source("u: {\n  a: {x: 2}\n  b: {u.a & {y: 3}}\n}\n")
  assert_false(and_struct.is_bottom())
  let ab = plan_test_field(plan_test_field(and_struct, "u").unwrap(), "b").unwrap()
  assert_eq(plan_test_field(ab, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(ab, "y"), Some(Int(3N)))
  let close_and = eval_source(
    "u: {\n  a: {x: 2}\n  b: {close(u.a) & {x: 2}}\n}\n",
  )
  assert_false(close_and.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(close_and, "u").unwrap(), "b").unwrap(),
      "x",
    ),
    Some(Int(2N)),
  )
  let choice_struct = eval_source("u: {\n  a: {x: 2} | {x: 2}\n  b: {u.a}\n}\n")
  assert_false(choice_struct.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(choice_struct, "u").unwrap(), "b").unwrap(),
      "x",
    ),
    Some(Int(2N)),
  )
  let choice_list = eval_source(
    "u: {\n  a: [{n: *2 | int, y: n + 3}] | [{n: *2 | int, y: n + 3}]\n  b: {u.a}\n}\n",
  )
  assert_false(choice_list.is_bottom())
  batch4a_r3_single_item_named(
    plan_test_field(choice_list, "u").unwrap(),
    "b",
    2,
    5,
  )
}

///|
test "batch4a r3 close choice boundary official variants" {
  let conj = eval_source(
    "u: {\n  a: {n: *2 | int, y: n + 3} | {n: *2 | int, y: n + 3}\n  b: close(u.a) & {n: 8}\n}\n",
  )
  assert_false(conj.is_bottom())
  let cb = plan_test_field(plan_test_field(conj, "u").unwrap(), "b").unwrap()
  assert_eq(plan_test_field(cb, "n"), Some(Int(8N)))
  assert_eq(plan_test_field(cb, "y"), Some(Int(11N)))
  let extra = eval_source(
    "u: {\n  a: {n: *2 | int, y: n + 3} | {n: *2 | int, y: n + 3}\n  b: close(u.a) & {n: 8, z: 1}\n}\n",
  )
  assert_true(extra.is_bottom())
  let mut saw_extra = false
  for e in collect_errors(extra) {
    if e.kind == FieldNotAllowed && e.path == ["u", "b", "z"] {
      saw_extra = true
    }
  }
  assert_true(saw_extra)
  let optional_bad = eval_source(
    "u: {\n  a: {x: 2, y?: 1} | {x: 2, y?: 1}\n  b: {close(u.a), y: 5}\n}\n",
  )
  assert_true(optional_bad.is_bottom())
  let mut saw_y_conflict = false
  for e in collect_errors(optional_bad) {
    if e.kind == ValueConflict && e.path == ["u", "b", "y"] {
      saw_y_conflict = true
    }
  }
  assert_true(saw_y_conflict)
  let pattern = eval_source(
    "u: {\n  a: {[string]: int, x: 2}\n  b: close(u.a) & {z: 3}\n}\n",
  )
  assert_false(pattern.is_bottom())
  let pb = plan_test_field(plan_test_field(pattern, "u").unwrap(), "b").unwrap()
  assert_eq(plan_test_field(pb, "x"), Some(Int(2N)))
  assert_eq(plan_test_field(pb, "z"), Some(Int(3N)))
  let optional_braces = eval_source(
    "u: {\n  a: {x: 2, y?: 1}\n  b: {close(u.a), y: 5}\n}\n",
  )
  assert_true(optional_braces.is_bottom())
  let diff_rhs = eval_source(
    "u: {\n  a: {n: *2 | int, y: n + 3} | {n: *2 | int, y: n + 4}\n  b: {close(u.a), n: 8}\n}\n",
  )
  assert_true(diff_rhs.is_bottom())
  let mut saw_incomplete = false
  for e in collect_errors(diff_rhs) {
    if e.kind == Incomplete && e.path == ["u", "b"] {
      saw_incomplete = true
    }
  }
  assert_true(saw_incomplete)
}

///|
test "batch4a r3cont u0 unified effective constraints" {
  let one = eval_source("s: {\n  raw: [{x: 1, y: 2}]\n  z: {{s.raw}[0]}\n}\n")
  assert_false(one.is_bottom())
  let z1 = plan_test_field(plan_test_field(one, "s").unwrap(), "z").unwrap()
  assert_eq(plan_test_field(z1, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(z1, "y"), Some(Int(2N)))
  let conflict1 = eval_source(
    "s: {\n  raw: [{x: 1, y: 2}]\n  z: {{s.raw}[0], x: 7}\n}\n",
  )
  batch4a_r3_has_conflict_at(conflict1, ["s", "z", "x"])
  let nested = eval_source(
    "s: {\n  raw: [{x: 1, y: 2}]\n  b: {s.raw}\n  c: {s.b[0]}\n}\n",
  )
  assert_false(nested.is_bottom())
  let ns = plan_test_field(nested, "s").unwrap()
  let nb = plan_test_field(ns, "b").unwrap()
  match nb {
    List(l) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(1N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(2N)))
        }
        _ => fail("expected nested b element")
      }
    _ => fail("expected nested b list")
  }
  let nc = plan_test_field(ns, "c").unwrap()
  assert_eq(plan_test_field(nc, "x"), Some(Int(1N)))
  assert_eq(plan_test_field(nc, "y"), Some(Int(2N)))

  let list_and = eval_source("z: [{x: *1 | int, y: x + 2}] & {[{x: 7}]}\n")
  assert_false(list_and.is_bottom())
  match plan_test_field(list_and, "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(9N)))
        _ => fail("expected list_and item")
      }
    _ => fail("expected list_and list")
  }
  let list_and_swap = eval_source("z: {[{x: 7}]} & [{x: *1 | int, y: x + 2}]\n")
  assert_false(list_and_swap.is_bottom())
  match plan_test_field(list_and_swap, "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(9N)))
        _ => fail("expected swapped list item")
      }
    _ => fail("expected swapped list")
  }
  for
    src in [
      "s: {\n  raw: [{qty: *4 | int, cost: qty * 7}]\n  z: {s.raw} & [{qty: 9}]\n}\n",
      "s: {\n  raw: [{qty: *4 | int, cost: qty * 7}]\n  z: {s.raw, [{qty: 9}]}\n}\n",
    ] {
    let value = eval_source(src)
    assert_false(value.is_bottom())
    let s = plan_test_field(value, "s").unwrap()
    let raw = plan_test_field(s, "raw").unwrap()
    let z = plan_test_field(s, "z").unwrap()
    match (raw, z) {
      (List(rl), List(zl)) =>
        match (rl.elems, zl.elems) {
          ([ri], [zi]) => {
            assert_eq(plan_test_field(ri, "cost"), Some(Int(28N)))
            assert_eq(plan_test_field(zi, "cost"), Some(Int(63N)))
          }
          _ => fail("expected one raw and z item")
        }
      _ => fail("expected raw and z lists")
    }
  }
  let reject28 = eval_source(
    "s: {\n  raw: [{qty: *4 | int, cost: qty * 7}]\n  z: {s.raw} & [{qty: 9, cost: 28}]\n}\n",
  )
  batch4a_r3_has_conflict_at(reject28, ["s", "z", "0", "cost"])
  let accept63 = eval_source(
    "s: {\n  raw: [{qty: *4 | int, cost: qty * 7}]\n  z: {s.raw} & [{qty: 9, cost: 63}]\n}\n",
  )
  assert_false(accept63.is_bottom())

  let required = eval_source(
    "z: {x: *1 | int, y: x + 2, a!: int} & {a: 2, x: 7}\n",
  )
  assert_false(required.is_bottom())
  let rz = plan_test_field(required, "z").unwrap()
  assert_eq(plan_test_field(rz, "a"), Some(Int(2N)))
  assert_eq(plan_test_field(rz, "y"), Some(Int(9N)))
  let ellipsis = eval_source("z: {x: *1 | int, y: x + 2, ...} & {x: 7}\n")
  assert_false(ellipsis.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(ellipsis, "z").unwrap(), "y"),
    Some(Int(9N)),
  )

  let proj = eval_source(
    "s: {\n  raw: [{x: *1 | int, y: x + 2}]\n  z: {s.raw}[0] & {x: 7}\n}\n",
  )
  assert_false(proj.is_bottom())
  let ps = plan_test_field(proj, "s").unwrap()
  match plan_test_field(ps, "raw") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(3N)))
        _ => fail("expected raw item")
      }
    _ => fail("expected raw list")
  }
  assert_eq(
    plan_test_field(plan_test_field(ps, "z").unwrap(), "y"),
    Some(Int(9N)),
  )
  let derived = eval_source(
    "s: {\n  raw: [{x: *1 | int, y: x + 2}]\n  z: [for p in s.raw {p}] & [{x: 7}]\n}\n",
  )
  assert_false(derived.is_bottom())
  match plan_test_field(plan_test_field(derived, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(9N)))
        _ => fail("expected derived item")
      }
    _ => fail("expected derived list")
  }
  let and_builtin = eval_source(
    "s: {\n  raw: {x: *1 | int, y: x + 2}\n  z: and([s.raw, {x: 7}])\n}\n",
  )
  assert_false(and_builtin.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(and_builtin, "s").unwrap(), "z").unwrap(),
      "y",
    ),
    Some(Int(9N)),
  )
  let or_builtin = eval_source(
    "s: {\n  raw: {x: *1 | int, y: x + 2}\n  z: or([s.raw]) & {x: 7}\n}\n",
  )
  assert_false(or_builtin.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(or_builtin, "s").unwrap(), "z").unwrap(),
      "y",
    ),
    Some(Int(9N)),
  )
  let slice = eval_source(
    "s: {\n  raw: [{x: *1 | int, y: x + 2}]\n  z: s.raw[:1] & [{x: 7}]\n}\n",
  )
  assert_false(slice.is_bottom())
  match plan_test_field(plan_test_field(slice, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(9N)))
        _ => fail("expected slice item")
      }
    _ => fail("expected slice list")
  }
  let if_false = eval_source("z: {if false {x: 1}} & [2]\n")
  assert_false(if_false.is_bottom())
  match plan_test_field(if_false, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected conditional-false list")
  }
  let zero_for = eval_source("z: [for x in [] {x}] & []\n")
  assert_false(zero_for.is_bottom())
  match plan_test_field(zero_for, "z") {
    Some(List(l)) => assert_eq(l.elems.length(), 0)
    _ => fail("expected zero-for list")
  }
  let if_true_empty = eval_source("z: {if true {}} & [2]\n")
  assert_true(if_true_empty.is_bottom())
  let empty_struct = eval_source("z: {} & [2]\n")
  assert_true(empty_struct.is_bottom())
}

///|
test "batch4a r3cont u0 broad metadata list slice variants" {
  let opt_absent = eval_source("z: {x: *1 | int, y: x + 2, a?: int} & {x: 7}\n")
  assert_false(opt_absent.is_bottom())
  let oa = plan_test_field(opt_absent, "z").unwrap()
  assert_eq(plan_test_field(oa, "y"), Some(Int(9N)))
  let opt_present = eval_source(
    "z: {x: *1 | int, y: x + 2, a?: int} & {x: 7, a: 2}\n",
  )
  assert_false(opt_present.is_bottom())
  let op = plan_test_field(opt_present, "z").unwrap()
  assert_eq(plan_test_field(op, "a"), Some(Int(2N)))
  assert_eq(plan_test_field(op, "y"), Some(Int(9N)))
  let pattern = eval_source(
    "z: {x: *1 | int, y: x + 2, [string]: int} & {x: 7, w: 3}\n",
  )
  assert_false(pattern.is_bottom())
  let pt = plan_test_field(pattern, "z").unwrap()
  assert_eq(plan_test_field(pt, "w"), Some(Int(3N)))
  assert_eq(plan_test_field(pt, "y"), Some(Int(9N)))
  let ellipsis_extra = eval_source(
    "z: {x: *1 | int, y: x + 2, ...} & {x: 7, w: 3}\n",
  )
  assert_false(ellipsis_extra.is_bottom())
  let ee = plan_test_field(ellipsis_extra, "z").unwrap()
  assert_eq(plan_test_field(ee, "w"), Some(Int(3N)))
  assert_eq(plan_test_field(ee, "y"), Some(Int(9N)))
  let req_missing = eval_source(
    "z: {x: *1 | int, y: x + 2, a!: int} & {x: 7}\n",
  )
  assert_false(req_missing.is_bottom())
  let rmz = plan_test_field(req_missing, "z").unwrap()
  assert_eq(plan_test_field(rmz, "y"), Some(Int(9N)))
  match rmz {
    Struct(s) =>
      match find_field_index(s.fields, Regular, "a") {
        Some(i) => assert_true(s.fields[i].constraint == Required)
        None => fail("expected required field a preserved")
      }
    _ => fail("expected required struct")
  }

  let multi = eval_source(
    "s: {\n  raw: [{qty: *4 | int, cost: qty * 7}, {qty: *5 | int, cost: qty * 3}]\n  z: {s.raw} & [{qty: 9}, {qty: 2}]\n}\n",
  )
  assert_false(multi.is_bottom())
  let ms = plan_test_field(multi, "s").unwrap()
  match plan_test_field(ms, "z") {
    Some(List(l)) =>
      match l.elems {
        [first, second] => {
          assert_eq(plan_test_field(first, "cost"), Some(Int(63N)))
          assert_eq(plan_test_field(second, "cost"), Some(Int(6N)))
        }
        _ => fail("expected two z items")
      }
    _ => fail("expected multi z list")
  }
  match plan_test_field(ms, "raw") {
    Some(List(l)) =>
      match l.elems {
        [first, second] => {
          assert_eq(plan_test_field(first, "cost"), Some(Int(28N)))
          assert_eq(plan_test_field(second, "cost"), Some(Int(15N)))
        }
        _ => fail("expected two raw items")
      }
    _ => fail("expected multi raw list")
  }
  let nested_wrap = eval_source(
    "s: {\n  raw: [{qty: *4 | int, cost: qty * 7}]\n  z: {{s.raw}} & [{qty: 9}]\n}\n",
  )
  assert_false(nested_wrap.is_bottom())
  match plan_test_field(plan_test_field(nested_wrap, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "cost"), Some(Int(63N)))
        _ => fail("expected nested wrapper item")
      }
    _ => fail("expected nested wrapper list")
  }
  let direct_index = eval_source(
    "s: {\n  raw: [{x: *1 | int, y: x + 2}]\n  z: s.raw[0] & {x: 7}\n}\n",
  )
  assert_false(direct_index.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(direct_index, "s").unwrap(), "z").unwrap(),
      "y",
    ),
    Some(Int(9N)),
  )
  let slice_dynamic = eval_source(
    "s: {\n  raw: [{x: *1 | int, y: x + 2}, {x: 2, y: 4}]\n  n: 1\n  z: s.raw[:s.n] & [{x: 7}]\n}\n",
  )
  assert_false(slice_dynamic.is_bottom())
  match plan_test_field(plan_test_field(slice_dynamic, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(9N)))
        _ => fail("expected dynamic slice item")
      }
    _ => fail("expected dynamic slice list")
  }
  let slice_nested = eval_source(
    "s: {\n  raw: [{x: *1 | int, y: x + 2}, {x: 2, y: 4}]\n  z: s.raw[:2][0:1] & [{x: 7}]\n}\n",
  )
  assert_false(slice_nested.is_bottom())
  match plan_test_field(plan_test_field(slice_nested, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(9N)))
        _ => fail("expected nested slice item")
      }
    _ => fail("expected nested slice list")
  }
  let slice_empty = eval_source(
    "s: {\n  raw: [{x: *1 | int, y: x + 2}]\n  z: s.raw[:0] & []\n}\n",
  )
  assert_false(slice_empty.is_bottom())
  match plan_test_field(plan_test_field(slice_empty, "s").unwrap(), "z") {
    Some(List(l)) => assert_eq(l.elems.length(), 0)
    _ => fail("expected empty slice list")
  }
  let or_two = eval_source(
    "s: {\n  raw: {x: *1 | int, y: x + 2}\n  z: or([s.raw, {x: 9, y: 11}]) & {x: 7}\n}\n",
  )
  assert_false(or_two.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(or_two, "s").unwrap(), "z").unwrap(),
      "y",
    ),
    Some(Int(9N)),
  )
  let and_two = eval_source(
    "s: {\n  raw: {x: *1 | int, y: x + 2}\n  z: and([s.raw, {x: 7}, {y: 9}])\n}\n",
  )
  assert_false(and_two.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(and_two, "s").unwrap(), "z").unwrap(),
      "y",
    ),
    Some(Int(9N)),
  )
}

///|
test "batch4a r3 round2 contribution witness and list choice variants" {
  for
    src in [
      "z: {if false {x: 1}} & [2]\n", "z: {if false {x: 1}, ...} & [2]\n", "z: {if true {if false {x: 1}}} & [2]\n",
      "z: {if true {if false {x: 1}}} & {[2]}\n", "z: {if true {if false {x: 1}}} & 2\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
  }
  for
    src in [
      "z: {} & [2]\n", "z: {} & 2\n", "z: {} & {[2]}\n", "z: {if true {}} & [2]\n",
      "z: {if true {}} & 2\n", "z: {...} & 2\n",
    ] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
  let rec_bad = eval_source("#A: { next?: #A }\ny: #A & { next: 0 }\n")
  assert_true(rec_bad.is_bottom())
  assert_eq(rec_bad.errors()[0].kind, TypeConflict)
  assert_eq(rec_bad.errors()[0].path, ["y", "next"])
  let or_two = eval_source("z: or([[1], [2]]) & [2]\n")
  assert_false(or_two.is_bottom())
  match plan_test_field(or_two, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected or-two list")
  }
  let or_same = eval_source("z: or([[1], [1]]) & [1]\n")
  assert_false(or_same.is_bottom())
  match plan_test_field(or_same, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected or-same list")
  }
  let slice_y24 = eval_source(
    "s: {\n  raw: [{x: *2 | int, y: x * 3}]\n  z: {s.raw[:1]} & [{x: 8, y: 24}]\n}\n",
  )
  assert_false(slice_y24.is_bottom())
  match plan_test_field(plan_test_field(slice_y24, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(24N)))
        _ => fail("expected slice y24 item")
      }
    _ => fail("expected slice y24 list")
  }
  let slice_y24_bad = eval_source(
    "s: {\n  raw: [{x: *2 | int, y: x * 3}]\n  z: {s.raw[:1]} & [{x: 8, y: 6}]\n}\n",
  )
  assert_true(slice_y24_bad.is_bottom())
  assert_eq(slice_y24_bad.errors()[0].kind, ValueConflict)
  let and_slice = eval_source(
    "s: {\n  raw: [{x: *2 | int, y: x * 3}]\n  z: and(s.raw[:1]) & {x: 8}\n}\n",
  )
  assert_false(and_slice.is_bottom())
  assert_eq(
    plan_test_field(
      plan_test_field(plan_test_field(and_slice, "s").unwrap(), "z").unwrap(),
      "y",
    ),
    Some(Int(24N)),
  )
  let union_for = eval_source(
    "s: {\n  raw: [{x: *2 | int, y: x * 3}]\n  z: [for p in (s.raw | s.raw) {p}] & [{x: 8}]\n}\n",
  )
  assert_false(union_for.is_bottom())
  match plan_test_field(plan_test_field(union_for, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => assert_eq(plan_test_field(item, "y"), Some(Int(24N)))
        _ => fail("expected union-for item")
      }
    _ => fail("expected union-for list")
  }
}

///|
test "batch4a r3 round2 list slice and cycle compatibility" {
  let slice_ok = eval_source(
    "ls: [1, 2, 3] & matchN(1, [[...int]])\nsl: ls[1:3]\n",
  )
  assert_false(slice_ok.is_bottom())
  match plan_test_field(slice_ok, "sl") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N), Int(3N)])
    _ => fail("expected matchN slice list")
  }
  let list_self = eval_source("xs: [for i in [1] {xs[0]}] & [2]\n")
  assert_false(list_self.is_bottom())
  match plan_test_field(list_self, "xs") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected self-support list")
  }
  let struct_cycle = eval_source("u: {x: y, y: x + 0} & {x: 2, y: 3}\n")
  assert_true(struct_cycle.is_bottom())
  assert_eq(struct_cycle.errors()[0].kind, ValueConflict)
  let self_ext = eval_source("u: {x: x} & {x: 2}\n")
  assert_false(self_ext.is_bottom())
  assert_eq(
    plan_test_field(plan_test_field(self_ext, "u").unwrap(), "x"),
    Some(Int(2N)),
  )
}

///|
fn r3_f1_view(ev : Evaluator, key : String) -> PlanSourceView {
  let scope = ev.new_scope(None)
  let spec : SourceSpec = {
    key,
    participant: 0,
    boundary: -1,
    owner_pkg: 0,
    under_closed: false,
    scope,
    kind: PlanSourceProjection(@syntax.parse_expr("z").unwrap()),
  }
  let root_arcs = []
  {
    root_arcs,
    arc_cursor: root_arcs,
    embed_arcs: Map([]),
    participant_arc_starts: [0],
    slot_groups: [],
    slot_owner_scopes: [],
    slot_index: Map([]),
    slot_evidence: [],
    plan_scope_ids: Map([]),
    sources: [spec],
    closed_flags: [],
    ellipsis_flags: [],
    static_entry_counts: [],
    injected_entries: Map([]),
    body_scopes: Map([]),
    contribution_entries: Map([]),
    scope_pkgs: Map([]),
    value_patterns: [],
    value_closed_rules: [],
    value_deferred_ids: [],
    plan_source_aliases: Map([]),
    plan_alias_projections: Map([]),
    list_roots: Map([]),
    participant_selections: [[]],
    struct_boundaries: [],
    participant_shapes: [ContributionNoContribution],
    participant_has_ellipsis: [false],
    participant_list_terms: [[]],
    current_allow_ellipsis: false,
    pending: false,
  }
}

///|
fn r3_f1_result(expr_text : String) -> SourceResult {
  {
    list_uses: [],
    contributions: [
      {
        source_key: "k",
        spec_key: "k",
        steps: [],
        kind: Regular,
        name: "x",
        constraint: Normal,
        expr: @syntax.parse_expr(expr_text).unwrap(),
        owner_pkg: 0,
        lexical: true,
        dynamic_key: false,
        pattern_generated: false,
      },
    ],
    value_contributions: StoredContributions::new(),
    embed_sources: [],
    embed_lists: [],
    patterns: [],
    raw_patterns: [],
    embed_values: [],
    reads: [],
    writes: [],
    errors: [],
    pending: false,
    closed_any: false,
    zero_yield: false,
    yield_groups: [],
    shape: ContributionTransparentList,
  }
}

///|
fn r3_f1_sig(
  ev : Evaluator,
  view : PlanSourceView,
  results : Map[String, SourceResult],
) -> String raise {
  match ev.plan_source_results_signature(view, results) {
    Ok(s) => s
    Err(_) => fail("signature computation failed")
  }
}

///|
test "batch4a r3 round3 f1 fixed point signature and list embed convergence" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let view = r3_f1_view(ev, "k")
  let results : Map[String, SourceResult] = Map([])
  results.set("k", r3_f1_result("[1]"))
  let sig_before = r3_f1_sig(ev, view, results)
  let p1 = match ev.alloc_plan(PList([])) {
    Ok(id) => id
    Err(_) => fail("alloc p1 failed")
  }
  let p2 = match ev.alloc_plan(PList([])) {
    Ok(id) => id
    Err(_) => fail("alloc p2 failed")
  }
  assert_true(p1 != p2)
  results.set("k", r3_f1_result("[1]"))
  let sig_after = r3_f1_sig(ev, view, results)
  assert_eq(sig_before, sig_after)
  let results_diff : Map[String, SourceResult] = Map([])
  results_diff.set("k", r3_f1_result("[2]"))
  let sig_diff = r3_f1_sig(ev, view, results_diff)
  assert_true(sig_before != sig_diff)
  assert_eq(contribution_shape_tag(ContributionTransparentList), "list")
  assert_eq(contribution_shape_tag(ContributionNoContribution), "none")

  let s0 = ev.budget.steps_used()
  let v_true = batch4a_eval_toplevel(ev, "u: {\n  z: {if true {[2]}}\n}\n")
  assert_false(v_true.is_bottom())
  match plan_test_field(v_true, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected conditional list embed")
  }
  let delta_true = ev.budget.steps_used() - s0
  assert_true(delta_true < 5000)
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_false(ev.plan_pending)

  let v_for = batch4a_eval_toplevel(ev, "u: {\n  z: {for x in [1] {[x]}}\n}\n")
  assert_false(v_for.is_bottom())
  match plan_test_field(v_for, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected for list embed")
  }
  let v_instances = batch4a_eval_toplevel(
    ev, "u: {\n  a: {if true {[1]}}\n  b: {if true {[2]}}\n}\n",
  )
  assert_false(v_instances.is_bottom())
  match plan_test_field(v_instances, "a") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected instance a list")
  }
  match plan_test_field(v_instances, "b") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected instance b list")
  }
  let s1 = ev.budget.steps_used()
  let v_again = batch4a_eval_toplevel(ev, "u: {\n  z: {if true {[2]}}\n}\n")
  assert_false(v_again.is_bottom())
  match plan_test_field(v_again, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected repeated conditional list embed")
  }
  assert_true(ev.budget.steps_used() - s1 < 5000)
  let v_withdraw = batch4a_eval_toplevel(ev, "u: {\n  z: {if false {[2]}}\n}\n")
  assert_false(v_withdraw.is_bottom())
  match plan_test_field(v_withdraw, "z") {
    Some(Struct(s)) => assert_eq(s.fields.length(), 0)
    _ => fail("expected withdrawn list embed to contribute no fields")
  }

  let low_limits : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = eval_source("z: {if true {[2]}}\n", limits=low_limits)
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))

  let bad = batch4a_eval_toplevel(ev, "u: {\n  z: {if true {[1]}} & [2]\n}\n")
  assert_true(bad.is_bottom())
  assert_true(collect_errors(bad).any(fn(e) { e.kind == ValueConflict }))
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_false(ev.plan_pending)
  let recovered = batch4a_eval_toplevel(ev, "u: {\n  z: {if true {[3]}}\n}\n")
  assert_false(recovered.is_bottom())
  match plan_test_field(recovered, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(3N)])
    _ => fail("expected sibling recovery list")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
}

///|
test "batch4a r3 round3 f2 empty struct optional embed boundaries" {
  let failed = combine_contribution_shape(
    ContributionExplicitStruct,
    ContributionScalarContribution,
  )
  match failed {
    ContributionFailed(v) =>
      match v {
        Bottom(errs) =>
          assert_true(errs.length() > 0 && errs[0].kind == ValueConflict)
        _ => fail("expected Bottom mismatch error")
      }
    _ => fail("expected explicit struct plus scalar to fail")
  }
  assert_eq(
    contribution_shape_tag(
      combine_contribution_shape(
        ContributionNoContribution,
        ContributionNoContribution,
      ),
    ),
    "none",
  )
  assert_eq(
    contribution_shape_tag(
      combine_contribution_shape(
        ContributionNoContribution,
        ContributionTransparentList,
      ),
    ),
    "list",
  )
  for
    src in [
      "z: {if true {}} & [2]\n", "z: {if true {}} & {[2]}\n", "z: {if true {}} & 2\n",
      "z: {if true {2}} & {}\n", "z: {if true {{}}} & [2]\n",
    ] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, ValueConflict)
  }
  let opt_list = eval_source("z: {if true {a?: int}} & [2]\n")
  assert_false(opt_list.is_bottom())
  match plan_test_field(opt_list, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected optional struct list boundary")
  }
  let opt_emblist = eval_source("z: {if true {a?: int}} & {[2]}\n")
  assert_false(opt_emblist.is_bottom())
  match plan_test_field(opt_emblist, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected optional struct emblist boundary")
  }
  let opt_scalar = eval_source("z: {if true {a?: int}} & 2\n")
  assert_false(opt_scalar.is_bottom())
  assert_eq(plan_test_field(opt_scalar, "z"), Some(Int(2N)))
  let nested_list = eval_source("z: {if true {if true {[2]}}} & [2]\n")
  assert_false(nested_list.is_bottom())
  match plan_test_field(nested_list, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected nested explicit list boundary")
  }
}

///|
test "batch4a r3 round3 f3 demand resolved list choice and unified for" {
  let let_union = eval_source(
    "let t = [{x: *3 | int, y: x + 5}] | [{x: *3 | int, y: x + 5}]\nz: [for v in t {v}] & [{x: 9}]\n",
  )
  assert_false(let_union.is_bottom())
  match plan_test_field(let_union, "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(9N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(14N)))
        }
        _ => fail("expected one let-union item")
      }
    _ => fail("expected let-union list")
  }
  let slice_union = eval_source(
    "s: {\n  r: [{x: *3 | int, y: x + 5}]\n  z: [for p in ((s.r | s.r)[:]) {p}] & [{x: 9}]\n}\n",
  )
  assert_false(slice_union.is_bottom())
  let su = plan_test_field(slice_union, "s").unwrap()
  match plan_test_field(su, "r") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(3N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(8N)))
        }
        _ => fail("expected one source r item")
      }
    _ => fail("expected source r list")
  }
  match plan_test_field(su, "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(9N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(14N)))
        }
        _ => fail("expected one slice-union item")
      }
    _ => fail("expected slice-union list")
  }
  let struct_union = eval_source(
    "s: {\n  r: [{x: *3 | int, y: x + 5}]\n  z: [for p in ({s.r | s.r})[:] {p}] & [{x: 9}]\n}\n",
  )
  assert_false(struct_union.is_bottom())
  match plan_test_field(plan_test_field(struct_union, "s").unwrap(), "z") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(9N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(14N)))
        }
        _ => fail("expected one struct-union item")
      }
    _ => fail("expected struct-union list")
  }
  let or_embed_2 = eval_source("z: {or([[1], [2]])} & [2]\n")
  assert_false(or_embed_2.is_bottom())
  match plan_test_field(or_embed_2, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected or embed list 2")
  }
  let or_embed_1 = eval_source("z: {or([[1], [2]])} & [1]\n")
  assert_false(or_embed_1.is_bottom())
  match plan_test_field(or_embed_1, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected or embed list 1")
  }
  let or_embed_3 = eval_source("z: {or([[1], [2]])} & [3]\n")
  assert_true(or_embed_3.is_bottom())
  assert_eq(or_embed_3.errors()[0].kind, ValueConflict)
  let for_amb = eval_source("z: [for v in ([1] | [2]) {v}] & [2]\n")
  assert_true(for_amb.is_bottom())
  assert_true(collect_errors(for_amb).any(fn(e) { e.kind == Incomplete }))
  let for_default = eval_source("z: [for v in (*[1] | [2]) {v}] & [2]\n")
  assert_true(for_default.is_bottom())
  assert_eq(for_default.errors()[0].kind, ValueConflict)
  let slice_amb = eval_source("z: ([1] | [2])[:] & [2]\n")
  assert_true(slice_amb.is_bottom())
  let mut saw_slice_subject = false
  for e in collect_errors(slice_amb) {
    if e.kind == Incomplete && e.message.contains("non-concrete slice subject") {
      saw_slice_subject = true
    }
  }
  assert_true(saw_slice_subject)
  let slice_eq = eval_source("z: ([1] | [1])[:] & [1]\n")
  assert_false(slice_eq.is_bottom())
  match plan_test_field(slice_eq, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected equal slice list")
  }

  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let pid = round5_plan_expr(ev, scope, "([1] | [2])")
  let unwrapped = ev.plan_unwrap_bindings(pid)
  match ev.resolve_effective_list(pid, demand=EffectiveListDemandConstraint) {
    EffectiveListChoice(c) => assert_eq(c, unwrapped)
    _ => fail("expected constraint demand to preserve arms")
  }
  match ev.resolve_effective_list(pid, demand=EffectiveListDemandEmbed) {
    EffectiveListChoice(c) => assert_eq(c, unwrapped)
    _ => fail("expected embed demand to preserve arms")
  }
  match ev.resolve_effective_list(pid, demand=EffectiveListDemandFinalValue) {
    EffectiveListChoice(c) => assert_eq(c, unwrapped)
    _ => fail("expected final demand to preserve arms")
  }
  match ev.resolve_effective_list(pid, demand=EffectiveListDemandIteration) {
    EffectiveListNeedChoice(_) => ()
    _ => fail("expected iteration ambiguity to need a choice")
  }
  match ev.resolve_effective_list(pid, demand=EffectiveListDemandConstraint) {
    EffectiveListChoice(c) => assert_eq(c, unwrapped)
    _ => fail("expected demand cache separation")
  }
  let eq_pid = round5_plan_expr(ev, scope, "([1] | [1])")
  match ev.resolve_effective_list(eq_pid, demand=EffectiveListDemandIteration) {
    EffectiveListEquivalent(cid) => {
      assert_true(cid != eq_pid)
      match ev.plan_nodes[ev.plan_unwrap_bindings(cid)] {
        PChoice(arms, _) => assert_eq(arms.length(), 2)
        _ => fail("expected rebuilt equivalent choice")
      }
      match ev.plan_choice_meta.get(cid) {
        Some(meta) => assert_eq(meta.arm_decisions.length(), 2)
        None => fail("expected rebuilt choice metadata")
      }
      match ev.materialize_plan_outcome(cid) {
        PlanReady(v, _) =>
          match v {
            List(l) => assert_eq(l.elems, [Int(1N)])
            _ => fail("expected materialized equivalent list")
          }
        PlanPending => fail("unexpected pending equivalent choice")
      }
    }
    _ => fail("expected equivalent iteration choice")
  }
  let def_pid = round5_plan_expr(ev, scope, "(*[1] | [2])")
  match
    ev.resolve_effective_list(def_pid, demand=EffectiveListDemandIteration) {
    EffectiveListReady(shape) => assert_eq(shape.positions.length(), 1)
    _ => fail("expected unique default iteration shape")
  }
  assert_eq(ev.budget.current_depth(), 0)
}

///|
test "batch4a r3 round3 f3 future rhs isolation and bounded mapping" {
  let two = eval_source(
    "s: {\n  r: [{x: *3 | int, y: x + 5}]\n  z9: [for p in (s.r | s.r) {p}] & [{x: 9}]\n  z11: [for p in (s.r | s.r) {p}] & [{x: 11}]\n}\n",
  )
  assert_false(two.is_bottom())
  let s = plan_test_field(two, "s").unwrap()
  match plan_test_field(s, "r") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(3N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(8N)))
        }
        _ => fail("expected one source item")
      }
    _ => fail("expected source list")
  }
  match plan_test_field(s, "z9") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(9N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(14N)))
        }
        _ => fail("expected one z9 item")
      }
    _ => fail("expected z9 list")
  }
  match plan_test_field(s, "z11") {
    Some(List(l)) =>
      match l.elems {
        [item] => {
          assert_eq(plan_test_field(item, "x"), Some(Int(11N)))
          assert_eq(plan_test_field(item, "y"), Some(Int(16N)))
        }
        _ => fail("expected one z11 item")
      }
    _ => fail("expected z11 list")
  }
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let s0 = ev.budget.steps_used()
  let nested = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {if true {[2]}}}\n}\n",
  )
  assert_false(nested.is_bottom())
  match plan_test_field(nested, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(2N)])
    _ => fail("expected nested list embed")
  }
  assert_true(ev.budget.steps_used() - s0 < 5000)
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_false(ev.plan_pending)
  let low_branch : EvalLimits = {
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  }
  let branch = eval_source(
    "z: [for v in ([1] | [1]) {v}] & [1]\n",
    limits=low_branch,
  )
  assert_true(branch.is_bottom())
  assert_true(collect_errors(branch).any(fn(e) { e.kind == ResourceLimit }))
}

///|
fn r3_f2_decls(src : String) -> Array[@syntax.Decl] raise {
  match @syntax.parse_expr(src).unwrap() {
    Struct(decls, _) => decls
    _ => fail("expected struct expression")
  }
}

///|
fn r3_f2_finalize_tag(
  src : String,
  role : StructBoundaryRole,
  produced : ContributionShape,
) -> String raise {
  contribution_shape_tag(
    finalize_struct_boundary(
      collect_struct_boundary_facts(r3_f2_decls(src), role),
      produced,
    ),
  )
}

///|
fn r3_operand_boundary_tag(b : PlanResultBoundary) -> String {
  match b {
    BoundaryOrdinary => "ordinary"
    BoundaryBuiltinAnd => "builtin_and"
  }
}

///|
fn r3_f3_get_z(v : Value, uses_s : Bool) -> Value? {
  if v.is_bottom() {
    return None
  }
  let target = if uses_s {
    match plan_test_field(v, "s") {
      Some(s) => s
      None => return None
    }
  } else {
    v
  }
  plan_test_field(target, "z")
}

///|
fn r3_f3_wrap(uses_s : Bool, body : String) -> String {
  if uses_s {
    "s: {\n  r: [5]\n" + body + "\n}\n"
  } else {
    body + "\n"
  }
}

///|
test "batch4a r3 remediation f2 w1 boundary roles and facts" {
  assert_eq(
    r3_f2_finalize_tag(
      "{a?: int}",
      ComprehensionYield,
      ContributionNoContribution,
    ),
    "none",
  )
  assert_eq(
    r3_f2_finalize_tag(
      "{a?: int}",
      StructExpression,
      ContributionNoContribution,
    ),
    "struct",
  )
  assert_eq(
    r3_f2_finalize_tag(
      "{a?: int, [1]}",
      StructExpression,
      ContributionTransparentList,
    ),
    "list",
  )
  assert_eq(
    r3_f2_finalize_tag(
      "{a?: int, 2}",
      StructExpression,
      ContributionScalarContribution,
    ),
    "scalar",
  )
  assert_eq(
    r3_f2_finalize_tag(
      "{if false {x: 1}}",
      StructExpression,
      ContributionNoContribution,
    ),
    "none",
  )
  assert_eq(
    r3_f2_finalize_tag("{}", StructExpression, ContributionNoContribution),
    "struct",
  )
  assert_eq(
    r3_f2_finalize_tag("{}", ComprehensionYield, ContributionNoContribution),
    "struct",
  )
  let optional_embed = collect_struct_boundary_facts(
    r3_f2_decls("{a?: int, 2}"),
    StructExpression,
  )
  assert_true(
    optional_embed.has_optional_field &&
    optional_embed.has_embed_source &&
    !optional_embed.has_regular_field &&
    !optional_embed.syntactically_empty,
  )
  let zero_struct = collect_struct_boundary_facts(
    r3_f2_decls("{if false {x: 1}}"),
    StructExpression,
  )
  assert_true(
    zero_struct.has_comprehension_source && !zero_struct.has_embed_source,
  )
  let not_executed = eval_source("z: {if false {{a?: int}}} & [1]\n")
  assert_false(not_executed.is_bottom())
  match plan_test_field(not_executed, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected list from unexecuted conditional body")
  }
  let zero_yield = eval_source("z: {for i in [] {{a?: i}}} & [1]\n")
  assert_false(zero_yield.is_bottom())
  match plan_test_field(zero_yield, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected list from zero-yield for")
  }
}

///|
test "batch4a r3 remediation f2 w2 optional constraints stay live" {
  let present = eval_source("z: {if true {{a?: int}}} & {a: 7}\n")
  assert_false(present.is_bottom())
  match plan_test_field(present, "z") {
    Some(z) => assert_eq(plan_test_field(z, "a"), Some(Int(7N)))
    _ => fail("expected optional struct witness")
  }
  let bad = eval_source("z: {if true {{a?: int}}} & {a: \"bad\"}\n")
  assert_true(bad.is_bottom())
  let absent = eval_source("z: {if true {{a?: int}}}\n")
  assert_false(absent.is_bottom())
  match plan_test_field(absent, "z") {
    Some(z) =>
      match z {
        Struct(s) =>
          match find_field_index(s.fields, Regular, "a") {
            Some(i) => assert_true(s.fields[i].constraint == Optional)
            None => ()
          }
        _ => fail("expected struct result for optional-only witness")
      }
    None => fail("expected z field for optional-only witness")
  }
  match plan_test_field(absent, "z") {
    Some(z) =>
      match plan_test_field(z, "a") {
        Some(Int(_)) =>
          fail("optional absence must not export a concrete field")
        _ => ()
      }
    None => ()
  }
}

///|
test "batch4a r3 remediation f2 w3 multi instance and boundary forms" {
  let multi = eval_source(
    "u: {\n  a: {if true {{x?: int}}} & {x: 1}\n  b: {if false {{x?: int}}} & 2\n}\n",
  )
  assert_false(multi.is_bottom())
  match plan_test_field(multi, "u") {
    Some(u) => {
      match plan_test_field(u, "a") {
        Some(a) => assert_eq(plan_test_field(a, "x"), Some(Int(1N)))
        None => fail("expected instance a")
      }
      assert_eq(plan_test_field(u, "b"), Some(Int(2N)))
    }
    None => fail("expected multi instance struct")
  }
  for
    src in [
      "z: {if true {{a?: 1, b?: 2}}} & [7]\n", "z: {if true {{{a?: 1}}}} & [7]\n",
      "let t = {a?: int}\nz: {if true {t}} & [7]\n", "z: {for i in [1] {{a?: i}}} & 3\n",
      "z: {if true {{(\"a\")?: int}}} & [7]\n", "z: {a?: int} & [1]\n", "z: {if true {{a?: int}, [7]}}\n",
      "z: {if true {{a?: int}}} & {[7]}\n", "z: {if true {{a?: int, ...}}} & [1]\n",
      "z: {if true {{let t = int, a?: t}}} & [1]\n", "z: {if true {{a?: int}}} & 2\n",
      "z: {if true {{(\"a\")?: 1}}} & [1]\n", "z: {if true {a: *1 | int}} & [1]\n",
      "z: {if true {a!: 1}} & [1]\n", "z: {if true {a?: 1, ...}} & [1]\n", "z: {if true {[string]: int}} & [1]\n",
      "z: [1] & {if true {{a?: int}}}\n", "z: {if true {{a?: int}}} & \"ok\"\n",
      "z: {a?: int} & {[1]}\n",
    ] {
    let v = eval_source(src)
    assert_true(v.is_bottom())
  }
  for
    src in [
      "z: {if true {a?: int}} & [1]\n", "z: {if true {a?: int}} & 2\n", "z: {if true {if true {a?: int}}} & [1]\n",
      "z: {if true {{if false {x: 1}}}} & [1]\n", "z: {if true {{if true {a?: 1}}}} & [1]\n",
      "z: {a?: int, [1]} & [1]\n", "z: {if true {{a?: int, [1]}}} & [1]\n", "z: {a?: int, 2} & 2\n",
      "z: {a?: int, if false {b: 1}} & [1]\n", "z: {a?: int, if true {[1]}} & [1]\n",
      "z: {a?: int, _} & [1]\n", "z: {if false {{a?: int}}} & [1]\n", "z: {..., [2]} & [2]\n",
      "z: {..., 2} & 2\n", "z: {if true {_h: 1}} & [1]\n", "z: {if true {#D: 1}} & [1]\n",
      "z: {if true {let x = 1, [x]}} & [1]\n", "z: {if true {[string]: int, [1]}} & [1]\n",
      "z: {if true {[string]: int, if false {a: 1}}} & [1]\n", "z: {a?: int, if true {b?: 2}} & [2]\n",
      "z: {if true {{a?: 1, 2}}} & 2\n", "z: {a?: 1, _} & 2\n",
    ] {
    let v = eval_source(src)
    assert_false(v.is_bottom())
  }
  let promoted = eval_source("z: {if true {let x = 1, a?: x}}\n")
  assert_false(promoted.is_bottom())
  match plan_test_field(promoted, "z") {
    Some(zv) => assert_eq(plan_test_field(zv, "a"), Some(Int(1N)))
    None => fail("expected promoted optional field struct")
  }
}

///|
test "batch4a r3 remediation f2 w4 embed expansion state propagation" {
  let failure = Bottom([CueError::new(ValueConflict, "embed failure witness")])
  assert_eq(
    contribution_shape_tag(
      merge_embed_expansion(ContributionNoContribution, EmbedWaiting),
    ),
    "pending",
  )
  assert_eq(
    contribution_shape_tag(
      merge_embed_expansion(ContributionNoContribution, EmbedNeedChoice),
    ),
    "pending",
  )
  match
    merge_embed_expansion(ContributionNoContribution, EmbedFailed(failure)) {
    ContributionFailed(v) => assert_true(v.is_bottom())
    _ => fail("failed embed must propagate")
  }
  assert_eq(
    contribution_shape_tag(
      merge_embed_expansion(
        ContributionNoContribution,
        EmbedExpanded(false, ContributionTransparentList),
      ),
    ),
    "list",
  )
  assert_eq(
    contribution_shape_tag(
      merge_embed_expansion(ContributionScalarContribution, EmbedNoContribution),
    ),
    "scalar",
  )
  match
    combine_embed_expansion(
      EmbedWaiting,
      EmbedExpanded(false, ContributionTransparentList),
    ) {
    EmbedWaiting => ()
    _ => fail("combined waiting must remain waiting")
  }
  match
    combine_embed_expansion(
      EmbedNeedChoice,
      EmbedExpanded(false, ContributionTransparentList),
    ) {
    EmbedNeedChoice => ()
    _ => fail("combined need-choice must remain need-choice")
  }
  match
    combine_embed_expansion(
      EmbedFailed(failure),
      EmbedExpanded(false, ContributionTransparentList),
    ) {
    EmbedFailed(_) => ()
    _ => fail("combined failed must remain failed")
  }
  let facts = collect_struct_boundary_facts(
    r3_f2_decls("{a?: int}"),
    StructExpression,
  )
  assert_eq(
    contribution_shape_tag(finalize_struct_boundary(facts, ContributionPending)),
    "pending",
  )
  match finalize_struct_boundary(facts, ContributionFailed(failure)) {
    ContributionFailed(_) => ()
    _ => fail("finalize must preserve failure")
  }
}

///|
test "batch4a r3 remediation f3 w1 operand boundaries and admission" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let boundary_of = fn(src : String) {
    plan_expr_result_boundary(scope, @syntax.parse_expr(src).unwrap())
  }
  assert_eq(r3_operand_boundary_tag(boundary_of("and([[5]])")), "builtin_and")
  assert_eq(r3_operand_boundary_tag(boundary_of("(and([[5]]))")), "builtin_and")
  assert_eq(
    r3_operand_boundary_tag(boundary_of("((and([[5]])))")),
    "builtin_and",
  )
  assert_eq(r3_operand_boundary_tag(boundary_of("or([[5]])")), "ordinary")
  assert_eq(
    r3_operand_boundary_tag(boundary_of("and([[5]]) & [5]")),
    "ordinary",
  )
  assert_eq(r3_operand_boundary_tag(boundary_of("{and([[5]])}")), "ordinary")
  assert_eq(r3_operand_boundary_tag(boundary_of("t")), "ordinary")
  let shadow = ev.new_scope(None)
  shadow.lets.push({
    name: "and",
    expr: @syntax.parse_expr("[5]").unwrap(),
    decl_scope: shadow,
    state: Unstarted,
  })
  assert_eq(
    r3_operand_boundary_tag(
      plan_expr_result_boundary(
        shadow,
        @syntax.parse_expr("and([[5]])").unwrap(),
      ),
    ),
    "ordinary",
  )
  match
    ev.plan_operand_with_boundary(
      scope,
      @syntax.parse_expr("and([[5]])").unwrap(),
      [],
      Map([]),
    ) {
    Ok(Some(op)) =>
      assert_eq(r3_operand_boundary_tag(op.boundary), "builtin_and")
    _ => fail("expected planned builtin and operand")
  }
  let let_scope = ev.new_scope(None)
  let_scope.lets.push({
    name: "t",
    expr: @syntax.parse_expr("and([[5]])").unwrap(),
    decl_scope: let_scope,
    state: Unstarted,
  })
  match
    ev.plan_operand_with_boundary(
      let_scope,
      @syntax.parse_expr("t").unwrap(),
      [],
      Map([]),
    ) {
    Ok(Some(op)) => assert_eq(r3_operand_boundary_tag(op.boundary), "ordinary")
    _ => fail("expected planned let binding operand")
  }
  let field_scope = b46_struct_scope(ev, "{\n  t: and([[5]])\n}")
  match
    ev.plan_operand_with_boundary(
      field_scope,
      @syntax.parse_expr("t").unwrap(),
      [],
      Map([]),
    ) {
    Ok(Some(op)) => assert_eq(r3_operand_boundary_tag(op.boundary), "ordinary")
    _ => fail("expected planned field binding operand")
  }
  let pid = round5_plan_expr(ev, scope, "[5]")
  let builtin_op : PlannedOperand = {
    term: pid,
    boundary: BoundaryBuiltinAnd,
    span: None,
  }
  for
    demand in [
      OperandConstraint,
      OperandFinalValue,
      OperandEmbed,
      OperandFieldBinding,
      OperandLetBinding,
    ] {
    match ev.admit_planned_operand(builtin_op, demand) {
      OperandReady(id) => assert_eq(id, pid)
      _ => fail("builtin and must be admitted for constraint-like demand")
    }
  }
  for
    demand in [
      OperandSelector,
      OperandIndex,
      OperandSlice,
      OperandIteration,
      OperandBuiltinListArgument,
    ] {
    match ev.admit_planned_operand(builtin_op, demand) {
      OperandFailed(v) => assert_true(v.is_bottom())
      _ => fail("builtin and must be rejected for consumer demand")
    }
  }
  let ordinary_op : PlannedOperand = {
    term: pid,
    boundary: BoundaryOrdinary,
    span: None,
  }
  for
    demand in [
      OperandConstraint,
      OperandFinalValue,
      OperandEmbed,
      OperandFieldBinding,
      OperandLetBinding,
      OperandSelector,
      OperandIndex,
      OperandSlice,
      OperandIteration,
      OperandBuiltinListArgument,
    ] {
    match ev.admit_planned_operand(ordinary_op, demand) {
      OperandReady(id) => assert_eq(id, pid)
      _ => fail("ordinary operand must be ready for every demand")
    }
  }
}

///|
test "batch4a r3 remediation f3 w2 consumption matrix" {
  let cases : Array[(String, String, Bool, Value)] = [
    ("S1", "and([[5]])", false, Int(5N)),
    ("S2", "and([[5], [5]])", false, Int(5N)),
    ("S3", "and([[5], [int]])", false, Int(5N)),
    ("S4", "and([[5], [...]])", false, Int(5N)),
    ("S5", "and([[1,2], [int,int]])", false, Int(1N)),
    ("S6", "and([s.r, s.r])", true, Int(5N)),
    ("S7", "and([s.r, [...]])", true, Int(5N)),
  ]
  for item in cases {
    let (_, src_expr, uses_s, first) = item
    let final_cue = r3_f3_wrap(uses_s, "  z: \{src_expr}")
    let final_v = eval_source(final_cue)
    assert_false(final_v.is_bottom())
    match r3_f3_get_z(final_v, uses_s) {
      Some(List(l)) => {
        assert_true(l.elems.length() > 0)
        assert_eq(l.elems[0], first)
      }
      _ => fail("expected final export list")
    }
    for
      body in [
        "  z: \{src_expr}[0]",
        "  z: (\{src_expr})[0]",
        "  z: \{src_expr}[:]",
        "  z: [for v in \{src_expr} {v}]",
        "  z: and(\{src_expr})",
        "  z: or(\{src_expr})",
      ] {
      let v = eval_source(r3_f3_wrap(uses_s, body))
      assert_true(v.is_bottom())
      assert_true(collect_errors(v).any(fn(e) { e.kind == Incomplete }))
    }
    let dyn_cue = if uses_s {
      "s: {\n  r: [5]\n  i: 0\n  z: \{src_expr}[i]\n}\n"
    } else {
      "i: 0\nz: \{src_expr}[i]\n"
    }
    let dyn_v = eval_source(dyn_cue)
    assert_true(dyn_v.is_bottom())
    assert_true(collect_errors(dyn_v).any(fn(e) { e.kind == Incomplete }))
    let embed_body = "  z: {" + "\{src_expr}" + "}[0]"
    for
      spec in [
        ("  t: \{src_expr}\n  z: t[0]", first),
        ("  z: (\{src_expr} & [...])[0]", first),
        (embed_body, first),
      ] {
      let (body, expected) = spec
      let v = eval_source(r3_f3_wrap(uses_s, body))
      assert_false(v.is_bottom())
      match r3_f3_get_z(v, uses_s) {
        Some(got) => assert_eq(got, expected)
        None => fail("expected bound or embedded consumer value")
      }
    }
    if !uses_s {
      let let_body = "let t = \{src_expr}\nz: t[0]"
      let v = eval_source(let_body)
      assert_false(v.is_bottom())
      match plan_test_field(v, "z") {
        Some(got) => assert_eq(got, first)
        None => fail("expected let bound consumer value")
      }
    } else {
      let let_cue = "let t = \{src_expr}\ns: {\n  r: [5]\n  z: t[0]\n}\n"
      let v = eval_source(let_cue)
      assert_false(v.is_bottom())
      match r3_f3_get_z(v, true) {
        Some(got) => assert_eq(got, first)
        None => fail("expected nested let bound consumer value")
      }
    }
  }
  let err_top = collect_errors(eval_source("z: and([[5]])[0]\n"))
  assert_true(err_top.length() > 0 && err_top[0].path == ["z"])
  let err_nested = collect_errors(
    eval_source("s: {\n  r: [5]\n  z: and([s.r, s.r])[0]\n}\n"),
  )
  assert_true(err_nested.length() > 0 && err_nested[0].path == ["s", "z"])
  let outer_err = collect_errors(eval_source("z: and(and([[5]]))\n"))
  assert_true(outer_err.length() > 0 && outer_err[0].path == ["z"])
  let sel_err = collect_errors(eval_source("z: and([{x: 5}]).x\n"))
  assert_true(sel_err.length() > 0 && sel_err[0].kind == Incomplete)
  assert_true(sel_err[0].path == ["z"])
  let sel_paren_err = collect_errors(eval_source("z: (and([{x: 5}])).x\n"))
  assert_true(sel_paren_err.length() > 0 && sel_paren_err[0].kind == Incomplete)
  assert_true(sel_paren_err[0].path == ["z"])
  let sel_file = @syntax.parse_file("z: and([{x: 5}]).x\n").unwrap()
  let sel_sess = SchemaSession::from_file(sel_file, EvalConfig::default())
  let plan_errs = collect_errors(sel_sess.resolve_for_concrete())
  assert_true(plan_errs.length() > 0 && plan_errs[0].kind == Incomplete)
  assert_true(plan_errs[0].path == ["z"])
}

///|
test "batch4a r3 remediation f3 w3 original plan fidelity" {
  let src = "s: {\n  raw: {n: *4 | int, total: n * 7}\n  a: and([s.raw, {n: 9}])\n  b: and([s.raw, {n: 11}])\n}\n"
  let v = eval_source(src)
  assert_false(v.is_bottom())
  match plan_test_field(v, "s") {
    Some(s) => {
      let raw = match plan_test_field(s, "raw") {
        Some(x) => x
        None => fail("expected raw")
      }
      assert_eq(plan_test_field(raw, "n"), Some(Int(4N)))
      assert_eq(plan_test_field(raw, "total"), Some(Int(28N)))
      let a = match plan_test_field(s, "a") {
        Some(x) => x
        None => fail("expected a")
      }
      assert_eq(plan_test_field(a, "n"), Some(Int(9N)))
      assert_eq(plan_test_field(a, "total"), Some(Int(63N)))
      let b = match plan_test_field(s, "b") {
        Some(x) => x
        None => fail("expected b")
      }
      assert_eq(plan_test_field(b, "n"), Some(Int(11N)))
      assert_eq(plan_test_field(b, "total"), Some(Int(77N)))
    }
    None => fail("expected s")
  }
  let ok = eval_source(
    "s: {\n  raw: {n: *4 | int, total: n * 7}\n  a: and([s.raw, {n: 9}])\n  c: a & {total: 63}\n}\n",
  )
  assert_false(ok.is_bottom())
  let bad = eval_source(
    "s: {\n  raw: {n: *4 | int, total: n * 7}\n  a: and([s.raw, {n: 9}])\n  c: a & {total: 64}\n}\n",
  )
  assert_true(bad.is_bottom())
}

///|
test "batch4a r3 remediation f3 w4 cache isolation budget and recovery" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let direct = batch4a_eval_toplevel(ev, "u: {\n  z: and([[5]])[0]\n}\n")
  assert_true(direct.is_bottom())
  let direct_errs = collect_errors(direct)
  if !direct_errs.any(fn(e) { e.kind == Incomplete }) {
    let tag = if direct_errs.is_empty() {
      "none"
    } else {
      plan_error_kind_tag(direct_errs[0].kind) +
      ":" +
      direct_errs[0].message +
      ":" +
      direct_errs[0].format_path()
    }
    fail("direct error kind: " + tag)
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  let field = batch4a_eval_toplevel(ev, "u: {\n  t: and([[5]])\n  z: t[0]\n}\n")
  assert_false(field.is_bottom())
  assert_eq(plan_test_field(field, "z"), Some(Int(5N)))
  let direct_again = batch4a_eval_toplevel(ev, "u: {\n  z: and([[5]])[0]\n}\n")
  assert_true(direct_again.is_bottom())
  let conjunction = batch4a_eval_toplevel(
    ev, "u: {\n  z: (and([[5]]) & [5])[0]\n}\n",
  )
  assert_false(conjunction.is_bottom())
  assert_eq(plan_test_field(conjunction, "z"), Some(Int(5N)))
  assert_eq(ev.budget.current_depth(), 0)
  let ev_swap = Evaluator::new_with_config(EvalConfig::default())
  let conj_first = batch4a_eval_toplevel(
    ev_swap, "u: {\n  z: (and([[5]]) & [5])[0]\n}\n",
  )
  assert_false(conj_first.is_bottom())
  let bad_second = batch4a_eval_toplevel(
    ev_swap, "u: {\n  z: and([[5]])[0]\n}\n",
  )
  assert_true(bad_second.is_bottom())
  let field_third = batch4a_eval_toplevel(
    ev_swap, "u: {\n  t: and([[5]])\n  z: t[0]\n}\n",
  )
  assert_false(field_third.is_bottom())
  let ev_cold = Evaluator::new_with_config(EvalConfig::default())
  let first_final = batch4a_eval_toplevel(ev_cold, "u: {\n  z: and([[5]])\n}\n")
  assert_false(first_final.is_bottom())
  match plan_test_field(first_final, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(5N)])
    _ => fail("expected cold final list")
  }
  let second_final = batch4a_eval_toplevel(
    ev_cold, "u: {\n  z: and([[5]])\n}\n",
  )
  assert_false(second_final.is_bottom())
  let cold_reject = batch4a_eval_toplevel(
    ev_cold, "u: {\n  z: and([[5]])[0]\n}\n",
  )
  assert_true(cold_reject.is_bottom())
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = eval_source("z: and([[5]])[0]\n", limits=low_steps)
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth : EvalLimits = { ..EvalLimits::default(), max_depth: 2, }
  let low_d = eval_source(
    "s: {\n  raw: [{x: *3 | int, y: x + 5}]\n  z: [for p in (s.raw | s.raw) {p}] & [{x: 9}]\n}\n",
    limits=low_depth,
  )
  assert_true(low_d.is_bottom())
  let low_branch : EvalLimits = {
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  }
  let low_b = eval_source(
    "s: {\n  raw: [{x: *3 | int, y: x + 5}]\n  z: [for p in (s.raw | s.raw) {p}] & [{x: 9}]\n}\n",
    limits=low_branch,
  )
  assert_true(low_b.is_bottom())
  let recovered = batch4a_eval_toplevel(ev_swap, "u: {\n  w: [1]\n}\n")
  assert_false(recovered.is_bottom())
  assert_eq(ev_swap.budget.current_depth(), 0)
  assert_true(ev_swap.budget.matcher_fatal_trap is None)
  let recompute = eval_source(
    "s: {\n  raw: [{n: *4 | int, total: n * 7}]\n  a: [for p in (s.raw | s.raw) {p}] & [{n: 9}]\n  b: [for p in (s.raw | s.raw) {p}] & [{n: 11}]\n}\n",
  )
  assert_false(recompute.is_bottom())
  match plan_test_field(recompute, "s") {
    Some(s) => {
      let raw = match plan_test_field(s, "raw") {
        Some(x) => x
        None => fail("expected recompute raw")
      }
      match raw {
        List(l) =>
          match l.elems {
            [item] => {
              assert_eq(plan_test_field(item, "n"), Some(Int(4N)))
              assert_eq(plan_test_field(item, "total"), Some(Int(28N)))
            }
            _ => fail("expected one recompute raw item")
          }
        _ => fail("expected recompute raw list")
      }
      let a = match plan_test_field(s, "a") {
        Some(x) => x
        None => fail("expected recompute a")
      }
      match a {
        List(l) =>
          match l.elems {
            [item] => {
              assert_eq(plan_test_field(item, "n"), Some(Int(9N)))
              assert_eq(plan_test_field(item, "total"), Some(Int(63N)))
            }
            _ => fail("expected one recompute a item")
          }
        _ => fail("expected recompute a list")
      }
      let b = match plan_test_field(s, "b") {
        Some(x) => x
        None => fail("expected recompute b")
      }
      match b {
        List(l) =>
          match l.elems {
            [item] => {
              assert_eq(plan_test_field(item, "n"), Some(Int(11N)))
              assert_eq(plan_test_field(item, "total"), Some(Int(77N)))
            }
            _ => fail("expected one recompute b item")
          }
        _ => fail("expected recompute b list")
      }
    }
    None => fail("expected recompute s")
  }
  let shadow = eval_source("let and = [5]\nz: and[0]\n")
  assert_false(shadow.is_bottom())
  assert_eq(plan_test_field(shadow, "z"), Some(Int(5N)))
}

///|
fn r3_r2_body_decls(src : String) -> Array[@syntax.Decl] raise {
  match @syntax.parse_expr(src).unwrap() {
    Struct(decls, _) => decls
    _ => fail("expected struct expression")
  }
}

///|
fn r3_r2_body_analysis(
  ev : Evaluator,
  src : String,
  body_key : String,
  is_yield_body : Bool,
  iter_names : Array[String],
) -> BodyBindingAnalysis raise {
  let base = ev.new_scope(None)
  for name in iter_names {
    base.iteration_bindings.push((name, body_key + ":iter:" + name))
  }
  let decls = r3_r2_body_decls(src)
  let ctx = build_body_binding_context(decls, body_key, is_yield_body)
  {
    current: ctx,
    parent_scope: base,
    dep_cache: Map([]),
    dep_visiting: Map([]),
    presence_cache: Map([]),
    presence_visiting: Map([]),
    evidence_scope: None,
    evidence_cache: Map([]),
    evidence_visiting: Map([]),
  }
}

///|
fn r3_r2_dep_tag(dep : BindingDependency) -> String {
  match dep {
    Independent => "indep"
    IterationDependent => "iter"
    DependencyWaiting => "wait"
    DependencyUnknown => "unknown"
  }
}

///|
fn r3_r2_presence_tag(p : OptionalPresenceEvidence) -> String {
  match p {
    OptionalAbsent => "absent"
    OptionalPresent => "present"
    OptionalRequiredPresent => "required"
    OptionalPresenceWaiting => "wait"
    OptionalPresenceUnknown => "unknown"
  }
}

///|
fn r3_r2_body_dep(
  ev : Evaluator,
  analysis : BodyBindingAnalysis,
  name : String,
) -> String raise {
  let decl = match find_body_decl_by_name(analysis.current, name, Regular) {
    Some(d) => d
    None => fail("missing body decl: " + name)
  }
  match ev.classify_body_binding_dependency(analysis, decl.id, 0) {
    Ok(dep) => r3_r2_dep_tag(dep)
    Err(_) => fail("classification failed for " + name)
  }
}

///|
fn r3_r2_body_decisions_with_scope(
  ev : Evaluator,
  base : Scope,
  src : String,
  body_key : String,
  is_yield : Bool,
) -> Map[String, (String, String, String)] raise {
  let decls = r3_r2_body_decls(src)
  let ctx = build_body_binding_context(decls, body_key, is_yield)
  let analysis : BodyBindingAnalysis = {
    current: ctx,
    parent_scope: base,
    dep_cache: Map([]),
    dep_visiting: Map([]),
    presence_cache: Map([]),
    presence_visiting: Map([]),
    evidence_scope: None,
    evidence_cache: Map([]),
    evidence_visiting: Map([]),
  }
  let decisions = match
    ev.compute_body_field_decisions(analysis, ctx, base, decls) {
    Ok(d) => d
    Err(_) => fail("compute_body_field_decisions failed")
  }
  let out : Map[String, (String, String, String)] = Map([])
  for di, decl in decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
          let name = match first.label {
            Ident(n, _, _) => n
            StringLit(n, _) => n
            DynamicExpr(e, _) =>
              match unwrap_plan_parens(e) {
                String(n, _) => n
                _ => "?"
              }
            DynamicInterp(_, _) | Pattern(_, _, _) => "?"
          }
          match decisions.get(di) {
            Some(d) =>
              out.set(
                name,
                (
                  plan_constraint_tag(d.declared_constraint),
                  plan_constraint_tag(d.effective_constraint),
                  r3_r2_presence_tag(d.presence),
                ),
              )
            None => ()
          }
        }
      _ => ()
    }
  }
  out
}

///|
fn r3_r2_body_decisions(
  ev : Evaluator,
  src : String,
  body_key : String,
  is_yield : Bool,
  iter_names : Array[String],
) -> Map[String, (String, String, String)] raise {
  let base = ev.new_scope(None)
  for name in iter_names {
    base.iteration_bindings.push((name, body_key + ":iter:" + name))
  }
  r3_r2_body_decisions_with_scope(ev, base, src, body_key, is_yield)
}

///|
fn r3_r2_field_constraint(v : Value, name : String) -> String? {
  match v {
    Struct(s) =>
      match find_field_index(s.fields, Regular, name) {
        Some(i) => Some(plan_constraint_tag(s.fields[i].constraint))
        None => None
      }
    _ => None
  }
}

///|
fn r3_r2_expect_decision(
  m : Map[String, (String, String, String)],
  name : String,
  declared : String,
  effective : String,
  presence : String,
  src : String,
) -> Unit raise {
  match m.get(name) {
    Some(entry) => {
      let (dc, ec, pr) = entry
      if dc != declared || ec != effective || pr != presence {
        fail(
          "decision mismatch for " +
          src +
          " field " +
          name +
          ": " +
          dc +
          "/" +
          ec +
          "/" +
          pr,
        )
      }
    }
    None => fail("missing decision for " + src + " field " + name)
  }
}

///|
fn r3_r2_assert_absent_optional(v : Value, name : String) -> Unit raise {
  match r3_r2_field_constraint(v, name) {
    Some(c) => assert_eq(c, plan_constraint_tag(Optional))
    None => ()
  }
}

///|
fn r3_r2_assert_z_a(v : Value, expected : BigInt, src : String) -> Unit raise {
  assert_false(v.is_bottom())
  let z = match plan_test_field(v, "z") {
    Some(z) => z
    None => fail("missing z for " + src)
  }
  match plan_test_field(z, "a") {
    Some(Int(n)) => assert_eq(n, expected)
    _ => fail("missing concrete a for " + src)
  }
}

///|
test "batch4a r3 r2 f2 w1 binding identity and iteration dependency" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let src =
    #|{
    #|  let x = 2
    #|  let y = i
    #|  let z = i + 1
    #|  let w = i - i + 2
    #|  let s = {k: i}
    #|  let q = y
    #|  let chain = q
    #|  let c1 = 2
    #|  let c2 = c1
    #|  let c3 = c2
    #|  let shadow = {for i in [1] {i}}
    #|  b?: 2
    #|  let ref_field = b
    #|}
  let analysis = r3_r2_body_analysis(ev, src, "w1", true, ["i"])
  assert_eq(r3_r2_body_dep(ev, analysis, "x"), "indep")
  assert_eq(r3_r2_body_dep(ev, analysis, "y"), "iter")
  assert_eq(r3_r2_body_dep(ev, analysis, "z"), "iter")
  assert_eq(r3_r2_body_dep(ev, analysis, "w"), "iter")
  assert_eq(r3_r2_body_dep(ev, analysis, "s"), "iter")
  assert_eq(r3_r2_body_dep(ev, analysis, "q"), "iter")
  assert_eq(r3_r2_body_dep(ev, analysis, "chain"), "iter")
  assert_eq(r3_r2_body_dep(ev, analysis, "c1"), "indep")
  assert_eq(r3_r2_body_dep(ev, analysis, "c2"), "indep")
  assert_eq(r3_r2_body_dep(ev, analysis, "c3"), "indep")
  assert_eq(r3_r2_body_dep(ev, analysis, "shadow"), "indep")
  assert_eq(r3_r2_body_dep(ev, analysis, "ref_field"), "indep")
  let shadow_analysis = r3_r2_body_analysis(
    ev,
    "{let i = 2, let x = i}",
    "w1s",
    true,
    ["i"],
  )
  assert_eq(r3_r2_body_dep(ev, shadow_analysis, "i"), "indep")
  assert_eq(r3_r2_body_dep(ev, shadow_analysis, "x"), "indep")
  let cycle_analysis = r3_r2_body_analysis(
    ev,
    "{let a = b, let b = a}",
    "w1c",
    true,
    [],
  )
  let ca = r3_r2_body_dep(ev, cycle_analysis, "a")
  assert_true(ca == "unknown" || ca == "wait")
}

///|
test "batch4a r3 r2 f2 w2 optional presence cross forms" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let opt = plan_constraint_tag(Optional)
  let norm = plan_constraint_tag(Normal)
  let present_srcs : Array[String] = [
    "{let x = 2, a?: x}", "{let x = 2, a?: (x)}", "{let s = {k: 2}, a?: s.k}", "{let s = {k: 2}, a?: s[\"k\"]}",
    "{let x = 2, a?: x & int}", "{let x = 2, a?: int & x}", "{let x = 2, a?: x | _|_}",
    "{let x = 2, a?: x | x}", "{let x = 2, let y = x, a?: y}", "{let x = 2, (\"a\")?: x}",
    "{b: 2, a?: b}", "{let x = 2, a?: x, b: x}",
  ]
  let mut i = 0
  for src in present_srcs {
    i += 1
    let m = r3_r2_body_decisions(ev, src, "w2p\{i}", true, [])
    r3_r2_expect_decision(m, "a", opt, norm, "present", src)
  }
  let absent_srcs : Array[String] = [
    "{let x = 2, a?: x + 1}", "{let x = 2, a?: x * 2}", "{let x = 2, a?: x | 2}",
    "{let x = [2], a?: x[0]}", "{let x = 2, a?: [x]}", "{let x = 2, a?: {v: x}}",
    "{let x = 2, a?: 2}", "{b: 2, a?: b + 0}", "{let x = i, a?: x}", "{let x = i, (\"a\")?: x}",
    "{(\"a\")?: 1}",
  ]
  let mut j = 0
  for src in absent_srcs {
    j += 1
    let m = r3_r2_body_decisions(ev, src, "w2a\{j}", true, ["i"])
    r3_r2_expect_decision(m, "a", opt, opt, "absent", src)
  }
  let hidden_m = r3_r2_body_decisions(ev, "{let x = 2, _h?: x}", "w2h", true, [])
  r3_r2_expect_decision(hidden_m, "_h", opt, opt, "absent", "hidden optional")
  let def_m = r3_r2_body_decisions(ev, "{let x = 2, #D?: x}", "w2d", true, [])
  r3_r2_expect_decision(def_m, "#D", opt, opt, "absent", "def optional")
  let outer = b46_struct_scope(ev, "{\n  let x = 2\n}")
  let outer_m = r3_r2_body_decisions_with_scope(
    ev, outer, "{a?: x}", "w2o", true,
  )
  r3_r2_expect_decision(
    outer_m, "a", opt, opt, "absent", "outer lexical let direct",
  )
  let non_opt = r3_r2_body_decisions(ev, "{b: 2}", "w2n", true, [])
  r3_r2_expect_decision(non_opt, "b", norm, norm, "present", "{b: 2}")
  let promoted = eval_source("z: {if true {let x = 2, a?: x}}\n")
  r3_r2_assert_z_a(promoted, 2N, "promoted plain")
  match plan_test_field(promoted, "z") {
    Some(z) => assert_eq(r3_r2_field_constraint(z, "a"), Some(norm))
    None => fail("missing promoted z")
  }
  let export_cases : Array[String] = [
    "z: {if true {let x = 2, a?: (x)}}\n", "z: {if true {let s = {k: 2}, a?: s.k}}\n",
    "z: {if true {let s = {k: 2}, a?: s[\"k\"]}}\n", "z: {if true {let x = 2, a?: x & int}}\n",
    "z: {if true {let x = 2, a?: int & x}}\n", "z: {if true {let x = 2, a?: x | _|_}}\n",
    "z: {if true {let x = 2, let y = x, a?: y}}\n", "z: {if true {let x = 2, (\"a\")?: x}}\n",
    "z: {if true {let x = 2, a?: x, b: x}}\n",
  ]
  for src in export_cases {
    let v = eval_source(src)
    r3_r2_assert_z_a(v, 2N, src)
  }
  let absent_export_cases : Array[String] = [
    "z: {if true {let x = 2, a?: x + 1}}\n", "z: {if true {let x = [2], a?: x[0]}}\n",
    "z: {if true {let x = 2, a?: [x]}}\n", "z: {if true {let x = 2, a?: {v: x}}}\n",
    "z: {if true {let x = 2, a?: x | 2}}\n", "let x = 2\nz: {if true {a?: x}}\n",
    "z: {let x = 2, if true {a?: x}}\n",
  ]
  for src in absent_export_cases {
    let v = eval_source(src)
    assert_false(v.is_bottom())
    let z = match plan_test_field(v, "z") {
      Some(z) => z
      None => fail("missing z for " + src)
    }
    r3_r2_assert_absent_optional(z, "a")
  }
  let conflict = eval_source("z: {if true {let x = 2, a?: x}} & [1]\n")
  assert_true(conflict.is_bottom())
  let transparent = eval_source("z: {if true {let x = 2, a?: x + 1}} & [1]\n")
  assert_false(transparent.is_bottom())
  match plan_test_field(transparent, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected transparent list contribution")
  }
  let active_ok = eval_source("z: {if true {let x = 2, a?: x + 1}} & {a: 3}\n")
  r3_r2_assert_z_a(active_ok, 3N, "external activation ok")
  let active_bad = eval_source("z: {if true {let x = 2, a?: x + 1}} & {a: 4}\n")
  assert_true(active_bad.is_bottom())
  let dyn_lit = eval_source("z: {if true {(\"a\")?: 1}} & [1]\n")
  assert_true(dyn_lit.is_bottom())
  let dyn_lit_embed = eval_source("z: {if true {{(\"a\")?: 1, [1]}}} & [1]\n")
  assert_true(dyn_lit_embed.is_bottom())
  let hidden_ok = eval_source("z: {if true {let x = 1, _h?: x}} & [1]\n")
  assert_false(hidden_ok.is_bottom())
  match plan_test_field(hidden_ok, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("hidden optional must stay transparent list")
  }
  let def_ok = eval_source("z: {if true {let x = 1, #D?: x}} & [1]\n")
  assert_false(def_ok.is_bottom())
  match plan_test_field(def_ok, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("def optional must stay transparent list")
  }
}

///|
test "batch4a r3 r2 f2 w3 multi iteration and external activation" {
  let multi_abs = eval_source("z: {for i in [3, 4] {let x = i, a?: x}}\n")
  assert_false(multi_abs.is_bottom())
  match plan_test_field(multi_abs, "z") {
    Some(z) => r3_r2_assert_absent_optional(z, "a")
    None => fail("missing multi absent z")
  }
  let multi_const = eval_source("z: {for i in [3, 4] {let x = 2, a?: x}}\n")
  r3_r2_assert_z_a(multi_const, 2N, "multi const")
  let meet_const_ok = eval_source(
    "z: {for i in [3] {let x = 2, a?: x}} & {a: 2}\n",
  )
  r3_r2_assert_z_a(meet_const_ok, 2N, "meet const ok")
  let meet_const_bad = eval_source(
    "z: {for i in [3] {let x = 2, a?: x}} & {a: 3}\n",
  )
  assert_true(meet_const_bad.is_bottom())
  let meet_iter_ok = eval_source(
    "z: {for i in [3] {let x = i, a?: x}} & {a: 3}\n",
  )
  r3_r2_assert_z_a(meet_iter_ok, 3N, "meet iter ok")
  let meet_iter_bad = eval_source(
    "z: {for i in [3] {let x = i, a?: x}} & {a: 4}\n",
  )
  assert_true(meet_iter_bad.is_bottom())
  let meet_iter_list = eval_source(
    "z: {for i in [3] {let x = i, a?: x}} & [1]\n",
  )
  assert_false(meet_iter_list.is_bottom())
  match plan_test_field(meet_iter_list, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(1N)])
    _ => fail("expected list for absent optional")
  }
  let meet_const_list = eval_source(
    "z: {for i in [3] {let x = 2, a?: x}} & [1]\n",
  )
  assert_true(meet_const_list.is_bottom())
  let two_if_same = eval_source(
    "z: {if true {let x = 2, a?: x}, if true {let y = 2, a?: y}}\n",
  )
  r3_r2_assert_z_a(two_if_same, 2N, "two if same")
  let two_if_diff = eval_source(
    "z: {if true {let x = 2, a?: x}, if true {let y = 3, a?: y}}\n",
  )
  assert_true(two_if_diff.is_bottom())
  let outer_let = eval_source("let i = 2\nz: {if true {let y = i, a?: y}}\n")
  r3_r2_assert_z_a(outer_let, 2N, "inner local outer let")
  let for_outer_let = eval_source(
    "let k = 2\nz: {for i in [3] {let y = k, a?: y}}\n",
  )
  r3_r2_assert_z_a(for_outer_let, 2N, "for inner local outer let")
  let nested_if = eval_source("z: {if true {let x = 2, if true {a?: x}}}\n")
  r3_r2_assert_z_a(nested_if, 2N, "nested if")
  let nested_embed = eval_source("z: {if true {let x = 2, {a?: x}}}\n")
  r3_r2_assert_z_a(nested_embed, 2N, "nested embed")
}

///|
test "batch4a r3 r2 f2 w4 phase consistency and sibling recovery" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let opt = plan_constraint_tag(Optional)
  let norm = plan_constraint_tag(Normal)
  let bad = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = 2, a?: x}} & [1]\n}\n",
  )
  assert_true(bad.is_bottom())
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  let good = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = 2, a?: x, b?: x + 1, (\"c\")?: x}}\n}\n",
  )
  assert_false(good.is_bottom())
  let z = match plan_test_field(good, "z") {
    Some(z) => z
    None => fail("missing z sibling witness")
  }
  assert_eq(plan_test_field(z, "a"), Some(Int(2N)))
  assert_eq(r3_r2_field_constraint(z, "a"), Some(norm))
  assert_eq(r3_r2_field_constraint(z, "b"), Some(opt))
  assert_eq(plan_test_field(z, "c"), Some(Int(2N)))
  assert_eq(r3_r2_field_constraint(z, "c"), Some(norm))
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = eval_source("z: {if true {let x = 2, a?: x}}\n", limits=low_steps)
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))
  let after = eval_source("z: {if true {let x = 2, a?: x}}\n")
  r3_r2_assert_z_a(after, 2N, "after low resource failure")
  let sibling_failure = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = 2, a?: x + 1}} & {a: 4}\n}\n",
  )
  assert_true(sibling_failure.is_bottom())
  let recovered = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let y = 3, d?: y}}\n}\n",
  )
  assert_false(recovered.is_bottom())
  let rz = match plan_test_field(recovered, "z") {
    Some(rz) => rz
    None => fail("missing recovered z")
  }
  assert_eq(plan_test_field(rz, "d"), Some(Int(3N)))
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.host_frames.is_empty())
}

///|
fn r3_r2_embed_desc(
  ev : Evaluator,
  view : PlanSourceView,
  scope : Scope,
  expr_src : String,
) -> PlanEmbedSourceDesc raise {
  let expr = @syntax.parse_expr(expr_src).unwrap()
  match
    ev.build_plan_embed_descriptor(
      view,
      scope,
      scope,
      expr,
      [],
      0,
      0,
      false,
      true,
      "r3_r2_src",
      "r3_r2_spec",
      "r3_r2_id",
      None,
      FieldValueDerived,
      false,
    ) {
    Ok(d) => d
    Err(_) => fail("descriptor build failed: " + expr_src)
  }
}

///|
fn r3_r2_boundary_error(v : Value?) -> Bool {
  match v {
    Some(err) =>
      err.is_bottom() && collect_errors(err).any(fn(e) { e.kind == Incomplete })
    None => false
  }
}

///|
fn r3_r2_recipe_boundary(d : PlanEmbedSourceDesc, idx : Int32) -> String raise {
  match embed_desc_recipe_at(d, idx) {
    Some(r) => r3_operand_boundary_tag(r.boundary)
    None => fail("missing recipe at " + idx.to_string())
  }
}

///|
test "batch4a r3 r2 f3 w1 descriptor recipes preserve operand boundaries" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let view = r3_f1_view(ev, "r3_r2_w1")
  let scope = ev.new_scope(None)
  let d_and = r3_r2_embed_desc(ev, view, scope, "and([[5]])[0]")
  assert_eq(d_and.path.length(), 1)
  match d_and.path[0] {
    PlanEmbedPathIndex(0) => ()
    _ => fail("and projection path must index zero")
  }
  assert_eq(d_and.recipes.length(), 1)
  assert_eq(r3_r2_recipe_boundary(d_and, 0), "builtin_and")
  match embed_desc_recipe_at(d_and, 0) {
    Some(r) => {
      assert_eq(plan_operand_demand_tag(r.demand), "index")
      assert_true(
        r3_r2_boundary_error(
          plan_operand_boundary_error(r.boundary, r.demand, r.span),
        ),
      )
      match r.original_operand {
        Call(_, _, _) => ()
        _ => fail("builtin and recipe must keep original call operand")
      }
    }
    None => fail("missing and recipe")
  }
  let d_paren = r3_r2_embed_desc(ev, view, scope, "(and([[5]]))[0]")
  assert_eq(r3_r2_recipe_boundary(d_paren, 0), "builtin_and")
  match embed_desc_recipe_at(d_paren, 0) {
    Some(r) =>
      assert_true(
        r3_r2_boundary_error(
          plan_operand_boundary_error(r.boundary, r.demand, r.span),
        ),
      )
    None => fail("missing parenthesized recipe")
  }
  let d_struct = r3_r2_embed_desc(ev, view, scope, "{and([[5]])}[0]")
  assert_eq(d_struct.path.length(), 1)
  assert_eq(r3_r2_recipe_boundary(d_struct, 0), "ordinary")
  match embed_desc_recipe_at(d_struct, 0) {
    Some(r) => {
      assert_true(
        !r3_r2_boundary_error(
          plan_operand_boundary_error(r.boundary, r.demand, r.span),
        ),
      )
      match r.original_operand {
        Struct(_, _) => ()
        _ => fail("struct projection recipe must keep struct operand")
      }
    }
    None => fail("missing struct recipe")
  }
  let let_scope = b46_struct_scope(ev, "{\n  let t = and([[5]])\n}")
  let d_let = r3_r2_embed_desc(ev, view, let_scope, "t[0]")
  assert_eq(d_let.path.length(), 1)
  assert_eq(r3_r2_recipe_boundary(d_let, 0), "ordinary")
  match embed_desc_recipe_at(d_let, 0) {
    Some(r) => {
      assert_true(
        !r3_r2_boundary_error(
          plan_operand_boundary_error(r.boundary, r.demand, r.span),
        ),
      )
      match r.original_operand {
        Ident(_, _, _) => ()
        _ => fail("let projection recipe must keep let reference operand")
      }
    }
    None => fail("missing let recipe")
  }
  let d_multi = r3_r2_embed_desc(ev, view, scope, "and([[[5]]])[0][0]")
  assert_eq(d_multi.path.length(), 2)
  assert_eq(d_multi.recipes.length(), 2)
  assert_eq(r3_r2_recipe_boundary(d_multi, 0), "builtin_and")
  assert_eq(r3_r2_recipe_boundary(d_multi, 1), "ordinary")
  match embed_desc_recipe_at(d_multi, 0) {
    Some(r) =>
      assert_true(
        r3_r2_boundary_error(
          plan_operand_boundary_error(r.boundary, r.demand, r.span),
        ),
      )
    None => fail("missing first multi recipe")
  }
  match embed_desc_recipe_at(d_multi, 1) {
    Some(r) =>
      assert_true(
        !r3_r2_boundary_error(
          plan_operand_boundary_error(r.boundary, r.demand, r.span),
        ),
      )
    None => fail("missing second multi recipe")
  }
  match d_multi.path[0] {
    PlanEmbedPathIndex(0) => ()
    _ => fail("first multi path must be index zero")
  }
  match d_multi.path[1] {
    PlanEmbedPathIndex(0) => ()
    _ => fail("second multi path must be index zero")
  }
  let shadow_scope = b46_struct_scope(ev, "{\n  let and = [[5]]\n}")
  let d_shadow = r3_r2_embed_desc(ev, view, shadow_scope, "and([[5]])[0]")
  assert_eq(r3_r2_recipe_boundary(d_shadow, 0), "ordinary")
  assert_true(
    plan_embed_source_signature_line(d_and) !=
    plan_embed_source_signature_line(d_shadow),
  )
  assert_true(plan_embed_choice_key(d_and) != plan_embed_choice_key(d_shadow))
  let operand = @syntax.parse_expr("and([[5]])").unwrap()
  let recipe_builtin : EmbedOperandRecipe = {
    original_operand: operand,
    boundary: BoundaryBuiltinAnd,
    demand: OperandIndex,
    span: None,
  }
  let recipe_ordinary : EmbedOperandRecipe = {
    original_operand: operand,
    boundary: BoundaryOrdinary,
    demand: OperandIndex,
    span: None,
  }
  let proj_builtin : PlanListProjectionRef = {
    root: operand,
    steps: [],
    parent_depth: 0,
    path: [PlanEmbedPathIndex(0)],
    recipes: [Some(recipe_builtin)],
    elem_index: 0,
    owner_pkg: 0,
    under_closed: false,
    identity: "r3_r2_id",
  }
  let proj_ordinary : PlanListProjectionRef = {
    root: operand,
    steps: [],
    parent_depth: 0,
    path: [PlanEmbedPathIndex(0)],
    recipes: [Some(recipe_ordinary)],
    elem_index: 0,
    owner_pkg: 0,
    under_closed: false,
    identity: "r3_r2_id",
  }
  assert_true(
    plan_list_projection_ref_key(proj_builtin) !=
    plan_list_projection_ref_key(proj_ordinary),
  )
}

///|
fn r3_r2_assert_z_value(
  v : Value,
  expected : BigInt,
  uses_s : Bool,
  src : String,
) -> Unit raise {
  assert_false(v.is_bottom())
  match r3_f3_get_z(v, uses_s) {
    Some(got) => assert_eq(got, Int(expected))
    None => fail("missing z value for " + src)
  }
}

///|
fn r3_r2_assert_incomplete(
  v : Value,
  path : Array[String],
  src : String,
) -> Unit raise {
  assert_true(v.is_bottom())
  let errs = collect_errors(v)
  if !errs.any(fn(e) { e.kind == Incomplete }) {
    fail("expected incomplete error for " + src)
  }
  if !path.is_empty() {
    if !errs.any(fn(e) { e.kind == Incomplete && e.path == path }) {
      fail("expected incomplete error path for " + src)
    }
  }
}

///|
test "batch4a r3 r2 f3 w2 active view choice and fallback consistency" {
  let accept_cases : Array[(String, Bool)] = [
    ("z: {and([[5]])}[0]\n", false),
    ("z: {let t = and([[5]]), t[0]}\n", false),
    ("z: {if true {let t = and([[5]]), t[0]}}\n", false),
    ("z: {(and([[5]]) & _)[0]}\n", false),
    ("z: {or([[5]])[0]}\n", false),
    ("z: {({and([[[5]]])}[0])[0]}\n", false),
    ("let t = and([[5]])\nz: {t[0]}\n", false),
    ("let t = and([[5]])\nz: {if true {t[0]}}\n", false),
    ("z: {if true {if true {let t = and([[5]]), t[0]}}}\n", false),
    ("z: (and([[5]])[0] | 5)\n", false),
    ("s: {\n  r: [5]\n  t: and([s.r])\n  z: {t[0]}\n}\n", true),
    ("s: {\n  r: [5]\n  z: {s.r[0]}\n}\n", true),
    ("s: {\n  r: [5]\n  a: and([s.r])\n  z: a[0]\n}\n", true),
  ]
  for spec in accept_cases {
    let (src, uses_s) = spec
    let v = eval_source(src)
    r3_r2_assert_z_value(v, 5N, uses_s, src)
  }
  let nested_and = eval_source("z: {and([[[5]]]) & _}\n")
  assert_false(nested_and.is_bottom())
  match plan_test_field(nested_and, "z") {
    Some(List(outer)) =>
      match outer.elems {
        [List(inner)] => assert_eq(inner.elems, [Int(5N)])
        _ => fail("expected nested final list")
      }
    _ => fail("expected nested final list value")
  }
  let empty_if = eval_source("z: {if false {and([[5]])[0]}}\n")
  assert_false(empty_if.is_bottom())
  match plan_test_field(empty_if, "z") {
    Some(Struct(s)) => assert_eq(s.fields.length(), 0)
    _ => fail("expected empty struct for false comprehension")
  }
  let false_let = eval_source("z: {if false {let t = and([[5]]), t[0]}}\n")
  assert_false(false_let.is_bottom())
  let choice_ok = eval_source("z: {and([[5]])[0]} | {x: 1}\n")
  assert_false(choice_ok.is_bottom())
  match plan_test_field(choice_ok, "z") {
    Some(z) => assert_eq(plan_test_field(z, "x"), Some(Int(1N)))
    None => fail("missing choice z")
  }
  let reject_cases : Array[(String, Array[String])] = [
    ("z: {and([[5]])[0]}\n", ["z"]),
    ("z: {if true {and([[5]])[0]}}\n", ["z"]),
    ("z: {(and([[5]]))[0]}\n", ["z"]),
    ("z: {and([[5],[5]])[0]}\n", ["z"]),
    ("z: {and([{x:5}]).x}\n", ["z"]),
    ("z: {if true {and([{x:5}]).x}}\n", ["z"]),
    ("z: {and([{x:5}])[\"x\"]}\n", ["z"]),
    ("z: {and([[{key:4}]])[0]}\n", ["z"]),
    ("z: {and([[5]])[0]} & 5\n", ["z"]),
    ("let t = and([[5]])[0]\nz: {t}\n", []),
    ("z: {and([[[5]]])[0][0]}\n", ["z"]),
    ("z: {if true {if true {and([[5]])[0]}}}\n", ["z"]),
    ("z: (and([[5]])[0] | and([[5]])[0])\n", ["z"]),
    ("s: {\n  r: [5]\n  z: and([s.r])[0]\n}\n", ["s", "z"]),
    ("s: {\n  r: [5]\n  z: {and([s.r])[0]}\n}\n", ["s", "z"]),
    ("i: 0\nz: {and([[5]])[i]}\n", ["z"]),
  ]
  for spec in reject_cases {
    let (src, path) = spec
    r3_r2_assert_incomplete(eval_source(src), path, src)
  }
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let view = r3_f1_view(ev, "r3_r2_w2")
  let scope = ev.new_scope(None)
  let d_and = r3_r2_embed_desc(ev, view, scope, "and([[5]])[0]")
  match ev.eval_embed_descriptor_fallback_value(view, scope, d_and) {
    Ok(PlanEmbedResFailed(v)) =>
      assert_true(collect_errors(v).any(fn(e) { e.kind == Incomplete }))
    Ok(_) => fail("fallback builtin-and descriptor must fail")
    Err(_) => fail("fallback builtin-and descriptor returned resource error")
  }
  let d_struct = r3_r2_embed_desc(ev, view, scope, "{and([[5]])}[0]")
  match ev.eval_embed_descriptor_fallback_value(view, scope, d_struct) {
    Ok(PlanEmbedResScalar(v)) => assert_eq(v, Int(5N))
    Ok(_) => fail("fallback struct descriptor must resolve scalar")
    Err(_) => fail("fallback struct descriptor returned resource error")
  }
  let let_scope = b46_struct_scope(ev, "{\n  let t = and([[5]])\n}")
  let d_let = r3_r2_embed_desc(ev, view, let_scope, "t[0]")
  match ev.eval_embed_descriptor_fallback_value(view, let_scope, d_let) {
    Ok(PlanEmbedResScalar(v)) => assert_eq(v, Int(5N))
    Ok(_) => fail("fallback let descriptor must resolve scalar")
    Err(_) => fail("fallback let descriptor returned resource error")
  }
}

///|
test "batch4a r3 r2 f3 w3 original constraint fidelity" {
  let src =
    #|s: {
    #|  raw: [{n: *4 | int, total: n * 7}]
    #|  copy: {and([s.raw])} & [{n: 9}]
    #|  other: {and([s.raw])} & [{n: 11}]
    #|}
  let v = eval_source(src)
  assert_false(v.is_bottom())
  let s = match plan_test_field(v, "s") {
    Some(s) => s
    None => fail("missing s constraint witness")
  }
  let raw = match plan_test_field(s, "raw") {
    Some(List(l)) => l
    _ => fail("expected raw list")
  }
  match raw.elems {
    [item] => {
      assert_eq(plan_test_field(item, "n"), Some(Int(4N)))
      assert_eq(plan_test_field(item, "total"), Some(Int(28N)))
    }
    _ => fail("expected one raw item")
  }
  let copy = match plan_test_field(s, "copy") {
    Some(List(l)) => l
    _ => fail("expected copy list")
  }
  match copy.elems {
    [item] => {
      assert_eq(plan_test_field(item, "n"), Some(Int(9N)))
      assert_eq(plan_test_field(item, "total"), Some(Int(63N)))
    }
    _ => fail("expected one copy item")
  }
  let other = match plan_test_field(s, "other") {
    Some(List(l)) => l
    _ => fail("expected other list")
  }
  match other.elems {
    [item] => {
      assert_eq(plan_test_field(item, "n"), Some(Int(11N)))
      assert_eq(plan_test_field(item, "total"), Some(Int(77N)))
    }
    _ => fail("expected one other item")
  }
  let final_and = eval_source("z: {and([[5]])}\n")
  assert_false(final_and.is_bottom())
  match plan_test_field(final_and, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(5N)])
    _ => fail("expected final and list")
  }
  let recompute = eval_source(
    "s: {\n  raw: [{n: *4 | int, total: n * 7}]\n  a: [for p in (s.raw | s.raw) {p}] & [{n: 9}]\n  b: [for p in (s.raw | s.raw) {p}] & [{n: 11}]\n}\n",
  )
  assert_false(recompute.is_bottom())
  match plan_test_field(recompute, "s") {
    Some(rs) => {
      let ra = match plan_test_field(rs, "a") {
        Some(List(l)) => l
        _ => fail("expected recompute a list")
      }
      match ra.elems {
        [item] => {
          assert_eq(plan_test_field(item, "n"), Some(Int(9N)))
          assert_eq(plan_test_field(item, "total"), Some(Int(63N)))
        }
        _ => fail("expected one recompute a item")
      }
      let rb = match plan_test_field(rs, "b") {
        Some(List(l)) => l
        _ => fail("expected recompute b list")
      }
      match rb.elems {
        [item] => {
          assert_eq(plan_test_field(item, "n"), Some(Int(11N)))
          assert_eq(plan_test_field(item, "total"), Some(Int(77N)))
        }
        _ => fail("expected one recompute b item")
      }
    }
    None => fail("missing recompute s")
  }
}

///|
test "batch4a r3 r2 f3 w4 cache budget and recovery" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let cold_final = batch4a_eval_toplevel(ev, "u: {\n  z: {and([[5]])}\n}\n")
  assert_false(cold_final.is_bottom())
  match plan_test_field(cold_final, "z") {
    Some(List(l)) => assert_eq(l.elems, [Int(5N)])
    _ => fail("expected cold final list")
  }
  let hot_reject = batch4a_eval_toplevel(ev, "u: {\n  z: {and([[5]])[0]}\n}\n")
  r3_r2_assert_incomplete(hot_reject, ["z"], "hot reject")
  let hot_accept = batch4a_eval_toplevel(ev, "u: {\n  z: {and([[5]])}[0]\n}\n")
  assert_false(hot_accept.is_bottom())
  assert_eq(plan_test_field(hot_accept, "z"), Some(Int(5N)))
  let hot_field = batch4a_eval_toplevel(
    ev, "u: {\n  t: and([[5]])\n  z: t[0]\n}\n",
  )
  assert_false(hot_field.is_bottom())
  assert_eq(plan_test_field(hot_field, "z"), Some(Int(5N)))
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.host_frames.is_empty())
  let switch_ev = Evaluator::new_with_config(EvalConfig::default())
  let first_accept = batch4a_eval_toplevel(
    switch_ev, "u: {\n  z: {and([[5]])}[0]\n}\n",
  )
  assert_false(first_accept.is_bottom())
  let second_reject = batch4a_eval_toplevel(
    switch_ev, "u: {\n  z: {and([[5]])[0]}\n}\n",
  )
  r3_r2_assert_incomplete(second_reject, ["z"], "switched reject")
  let third_field = batch4a_eval_toplevel(
    switch_ev, "u: {\n  t: and([[5]])\n  z: t[0]\n}\n",
  )
  assert_false(third_field.is_bottom())
  assert_eq(plan_test_field(third_field, "z"), Some(Int(5N)))
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = eval_source("z: {and([[5]])[0]}\n", limits=low_steps)
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth : EvalLimits = { ..EvalLimits::default(), max_depth: 2, }
  let low_d = eval_source(
    "z: {if true {if true {and([[5]])[0]}}}\n",
    limits=low_depth,
  )
  assert_true(low_d.is_bottom())
  let low_branch : EvalLimits = {
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  }
  let low_b = eval_source(
    "z: (and([[5]])[0] | and([[5]])[0])\n",
    limits=low_branch,
  )
  assert_true(low_b.is_bottom())
  assert_true(collect_errors(low_b).any(fn(e) { e.kind == ResourceLimit }))
  let dyn_view = r3_f1_view(ev, "r3_r2_w4_dyn")
  let dyn_scope = ev.new_scope(None)
  let key_expr = @syntax.parse_expr("missing_key").unwrap()
  let operand = @syntax.parse_expr("and([[5]])").unwrap()
  let dyn_recipe : EmbedOperandRecipe = {
    original_operand: operand,
    boundary: BoundaryBuiltinAnd,
    demand: OperandIndex,
    span: None,
  }
  let dyn_desc : PlanEmbedSourceDesc = {
    source_key: "r3_r2_dyn",
    spec_key: "r3_r2_dyn",
    steps: [],
    steps_parent_depth: 0,
    expr: @syntax.parse_expr("and([[5]])").unwrap(),
    path: [PlanEmbedPathDynamic(key_expr, [], 0)],
    recipes: [Some(dyn_recipe)],
    closes: [],
    owner_pkg: 0,
    under_closed: false,
    lexical: true,
    identity: "r3_r2_dyn",
    fallback_value: None,
    fallback_origin: FieldValueDerived,
    resolved_fields: [],
    closed: false,
  }
  let dyn_steps0 = ev.budget.steps_used()
  match ev.resolve_plan_embed_descriptor(dyn_view, dyn_scope, dyn_desc) {
    Ok(PlanEmbedResFailed(v)) => {
      let errs = collect_errors(v)
      assert_true(errs.any(fn(e) { e.kind == Incomplete }))
      assert_false(errs.any(fn(e) { e.kind == UndefinedRef }))
    }
    Ok(_) => fail("dynamic key recipe must be rejected before key eval")
    Err(_) => fail("dynamic key recipe returned resource error")
  }
  assert_true(ev.budget.steps_used() - dyn_steps0 < 500)
  let dyn_steps1 = ev.budget.steps_used()
  match ev.resolve_plan_embed_descriptor(dyn_view, dyn_scope, dyn_desc) {
    Ok(PlanEmbedResFailed(v)) =>
      assert_true(collect_errors(v).any(fn(e) { e.kind == Incomplete }))
    Ok(_) => fail("second dynamic key recipe must be rejected")
    Err(_) => fail("second dynamic key recipe returned resource error")
  }
  assert_true(ev.budget.steps_used() - dyn_steps1 < 500)
  assert_false(ev.plan_pending)
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.host_frames.is_empty())
  let recovered = batch4a_eval_toplevel(
    ev, "u: {\n  w: [1]\n  z: {and([[5]])}[0]\n}\n",
  )
  assert_false(recovered.is_bottom())
  assert_eq(plan_test_field(recovered, "z"), Some(Int(5N)))
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.host_frames.is_empty())
  assert_true(switch_ev.budget.current_depth() == 0)
  assert_false(switch_ev.plan_pending)
  assert_true(switch_ev.host_frames.is_empty())
}

///|
fn r3_evidence_analysis(
  ev : Evaluator,
  src : String,
  body_key : String,
  is_yield : Bool,
  iter_names : Array[String],
) -> (BodyBindingAnalysis, BodyBindingContext, Scope) raise {
  let base = ev.new_scope(None)
  for name in iter_names {
    base.iteration_bindings.push((name, body_key + ":iter:" + name))
  }
  let decls = r3_r2_body_decls(src)
  let ctx = build_body_binding_context(decls, body_key, is_yield)
  let analysis : BodyBindingAnalysis = {
    current: ctx,
    parent_scope: base,
    dep_cache: Map([]),
    dep_visiting: Map([]),
    presence_cache: Map([]),
    presence_visiting: Map([]),
    evidence_scope: None,
    evidence_cache: Map([]),
    evidence_visiting: Map([]),
  }
  match ev.compute_body_field_decisions(analysis, ctx, base, decls) {
    Ok(_) => ()
    Err(_) => fail("compute decisions failed for evidence analysis")
  }
  (analysis, ctx, base)
}

///|
fn r3_evidence_ref_with_purpose(
  ev : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base : Scope,
  expr_src : String,
  purpose : BodyEvidencePurpose,
) -> String raise {
  let expr = @syntax.parse_expr(expr_src).unwrap()
  match ev.analyze_body_expr_evidence(analysis, ctx, base, expr, purpose, 0) {
    Ok(EvidenceReady(ce)) =>
      match ce.reference {
        ReferencePresent => "present"
        ReferenceAbsent => "absent"
        ReferenceUnknown => "unknown"
      }
    Ok(EvidenceWaiting) => "waiting"
    Ok(EvidenceFailed(_)) => fail("evidence failed for " + expr_src)
    Err(_) => fail("evidence error for " + expr_src)
  }
}

///|
fn r3_evidence_expect(
  ev : Evaluator,
  src : String,
  body_key : String,
  expr_src : String,
  purpose : BodyEvidencePurpose,
  expected : String,
) -> Unit raise {
  let (analysis, ctx, base) = r3_evidence_analysis(ev, src, body_key, true, [])
  let got = r3_evidence_ref_with_purpose(
    ev, analysis, ctx, base, expr_src, purpose,
  )
  if got != expected {
    fail(
      "evidence mismatch " +
      src +
      " :: " +
      expr_src +
      " => " +
      got +
      " expected " +
      expected,
    )
  }
}

///|
test "batch4a r3 r3 f2 w1 real projection presence evidence" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let dead_state : BodyConstraintState = ConstraintDead(Bottom([]))
  match dead_state {
    ConstraintDead(v) => assert_true(v.is_bottom())
    _ => fail("expected dead state payload")
  }
  let undetermined : BodyConstraintState = ConstraintUndetermined
  match undetermined {
    ConstraintUndetermined => ()
    _ => fail("expected undetermined state")
  }
  let p_target : BodyEvidencePurpose = ProjectionTarget
  let p_seg : BodyEvidencePurpose = ProjectionSegment
  match p_target {
    ProjectionTarget => ()
    ProjectionSegment => ()
    _ => ()
  }
  match p_seg {
    ProjectionSegment => ()
    ProjectionTarget => ()
    _ => ()
  }
  let cases : Array[(String, String, String)] = [
    ("{let x = {k: 2}}", "x.k", "present"),
    ("{let x = {k: 2}}", "x[\"k\"]", "present"),
    ("{let x = {k: 2}}", "x.missing", "absent"),
    ("{let x = {k: 2}}", "x.k.foo", "absent"),
    ("{let x = {k?: 2}}", "x.k", "absent"),
    ("{let x = {k?: 2}}", "x[\"k\"]", "absent"),
    ("{let x = {k: {v: 2}}}", "x.k", "present"),
    ("{let x = {k: {v: 2}}}", "x.k.v", "present"),
    ("{let x = {k: {v?: 2}}}", "x.k.v", "absent"),
    ("{let x = 2}", "x", "present"),
    ("{let x = 2}", "x.foo", "absent"),
    ("{let x = {k: 2}, let i = \"k\"}", "x[i]", "present"),
    ("{let x = {k: 2}}", "x[\"k\" + \"\"]", "present"),
    ("{let x = [2], let i = 0}", "x[i]", "absent"),
    ("{let x = [2]}", "x[0]", "absent"),
    ("{b: {k: 2}}", "b.k", "present"),
    ("{b: 2}", "b.foo", "absent"),
    ("{let x = {k: 2} & {}}", "x.k", "absent"),
    ("{let x = close({k: 2})}", "x.k", "absent"),
    ("{let x = {k: {v: 2}}, let y = x.k}", "y.v", "present"),
    ("{let x = {k: {v: 2}}, let y = x.k}", "y", "present"),
    ("{let x = {k: {v?: 2}}, let y = x.k}", "y.v", "absent"),
  ]
  let mut idx = 0
  for spec in cases {
    idx += 1
    let (src, expr_src, expected) = spec
    let key = "w1\{idx}"
    r3_evidence_expect(ev, src, key, expr_src, PresenceRoot, expected)
  }
  r3_evidence_expect(
    ev,
    "{let x = {k: 2}}",
    "w1pt",
    "x.k",
    ProjectionTarget,
    "present",
  )
  r3_evidence_expect(
    ev,
    "{let x = {k: 2}}",
    "w1ps",
    "x.k",
    ProjectionSegment,
    "present",
  )
  let present = eval_source("z: {if true {let x = {k: 2}, a?: x.k}}\n")
  r3_r2_assert_z_a(present, 2N, "projection present export")
  match plan_test_field(present, "z") {
    Some(z) =>
      assert_eq(
        r3_r2_field_constraint(z, "a"),
        Some(plan_constraint_tag(Normal)),
      )
    None => fail("missing projected z")
  }
  let absent = eval_source("z: {if true {let x = {k?: 2}, a?: x.k}}\n")
  assert_false(absent.is_bottom())
  match plan_test_field(absent, "z") {
    Some(z) => r3_r2_assert_absent_optional(z, "a")
    None => fail("missing absent projected z")
  }
  let activated_present = eval_source(
    "z: {if true {let x = {k: 2}, a?: x.k}} & {a: 2}\n",
  )
  r3_r2_assert_z_a(activated_present, 2N, "external meet on present projection")
  let activated_conflict = eval_source(
    "z: {if true {let x = {k: 2}, a?: x.k}} & {a: 3}\n",
  )
  assert_true(activated_conflict.is_bottom())
  let activated_optional = eval_source(
    "z: {if true {let x = {k?: 2}, a?: x.k}} & {a: 2}\n",
  )
  assert_true(activated_optional.is_bottom())
  let scalar_missing = eval_source("z: {if true {a: 2, b?: a.foo}}\n")
  assert_false(scalar_missing.is_bottom())
  match plan_test_field(scalar_missing, "z") {
    Some(z) => {
      assert_eq(plan_test_field(z, "a"), Some(Int(2N)))
      r3_r2_assert_absent_optional(z, "b")
    }
    None => fail("missing scalar projection z")
  }
}

///|
test "batch4a r3 r3 f2 w2 reference source boundaries" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let opt = plan_constraint_tag(Optional)
  let norm = plan_constraint_tag(Normal)
  let sources : Array[(String, Bool)] = [
    ("{k:2}", true),
    ("{k:2,k?:2}", true),
    ("{k?:2,k:2}", true),
    ("{k?:2}&{k:2}", false),
    ("{k:2}&{k?:2}", false),
    ("{k:2}&{}", false),
    ("{}&{k:2}", false),
    ("close({k:2})", false),
    ("{k:2}|{k:2}", false),
  ]
  let mut idx = 0
  for spec in sources {
    idx += 1
    let (source, proj_present) = spec
    let direct_src = "{let x = " + source + ", a?: x}"
    let proj_src = "{let x = " + source + ", a?: x.k}"
    let dm = r3_r2_body_decisions(ev, direct_src, "w2d\{idx}", true, [])
    r3_r2_expect_decision(dm, "a", opt, norm, "present", direct_src)
    let pm = r3_r2_body_decisions(ev, proj_src, "w2p\{idx}", true, [])
    if proj_present {
      r3_r2_expect_decision(pm, "a", opt, norm, "present", proj_src)
    } else {
      r3_r2_expect_decision(pm, "a", opt, opt, "absent", proj_src)
    }
    let expr_expected = if proj_present { "present" } else { "absent" }
    r3_evidence_expect(
      ev,
      "{let x = " + source + "}",
      "w2e\{idx}",
      "x.k",
      PresenceRoot,
      expr_expected,
    )
  }
  let merged = eval_source(
    "z: {if true {let x = {k:2}, a?: x}} & {a: {k: 2}}\n",
  )
  assert_false(merged.is_bottom())
  let merged_bad = eval_source("z: {if true {let x = {k:2} & {}, a?: x.k}}\n")
  assert_false(merged_bad.is_bottom())
  r3_r2_assert_absent_optional(plan_test_field(merged_bad, "z").unwrap(), "a")
}

///|
test "batch4a r3 r3 f2 w3 disjunction liveness and source identity" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let opt = plan_constraint_tag(Optional)
  let norm = plan_constraint_tag(Normal)
  let present_exprs : Array[String] = [
    "x", "x | x", "*x | x", "x | *x", "*x | _|_", "x | (1 & 2)", "x | (3 & 4)", "x | (int & string)",
    "x | (1 / 0)", "x | (_|_ & int)", "x | (x & 3)", "x | (x & \"a\")", "x | (x & 2)",
    "x & int", "int & x", "(1 & 2) | x", "(x & 3) | x", "((x)) | ((1 & 2))", "2 | *x",
    "*2 | x", "_|_ | x", "x | _|_",
  ]
  let absent_exprs : Array[String] = [
    "x | 2", "*x | 2", "x | *2", "x | 3", "x | int", "x | string", "x | _", "x | (3 & int)",
    "x | (2 & int)", "x | (x + 0)", "x + 0", "x * 2", "[x]", "{v:x}", "x | 2 | 3",
    "2 | x | 3", "3 | x | 2", "x | x | 2",
  ]
  let mut idx = 0
  for expr in present_exprs {
    idx += 1
    let src = "{let x = 2, a?: " + expr + "}"
    let m = r3_r2_body_decisions(ev, src, "w3p\{idx}", true, [])
    r3_r2_expect_decision(m, "a", opt, norm, "present", src)
  }
  for expr in absent_exprs {
    idx += 1
    let src = "{let x = 2, a?: " + expr + "}"
    let m = r3_r2_body_decisions(ev, src, "w3a\{idx}", true, [])
    r3_r2_expect_decision(m, "a", opt, opt, "absent", src)
  }
  let indirect_present = r3_r2_body_decisions(
    ev,
    "{let x = 2, let y = x, a?: y | (1 & 2)}",
    "w3i",
    true,
    [],
  )
  r3_r2_expect_decision(
    indirect_present, "a", opt, norm, "present", "indirect present",
  )
  let indirect_absent = r3_r2_body_decisions(
    ev,
    "{let x = 2, let y = x, a?: y | 2}",
    "w3j",
    true,
    [],
  )
  r3_r2_expect_decision(
    indirect_absent, "a", opt, opt, "absent", "indirect absent",
  )
  let dyn_present = r3_r2_body_decisions(
    ev,
    "{let x = {k:2}, let i = \"k\", a?: x[i] | (1 & 2)}",
    "w3k",
    true,
    [],
  )
  r3_r2_expect_decision(
    dyn_present, "a", opt, norm, "present", "dynamic projection present",
  )
  let dyn_absent = r3_r2_body_decisions(
    ev,
    "{let x = {k:2}, let i = \"k\", a?: x[i] | 2}",
    "w3l",
    true,
    [],
  )
  r3_r2_expect_decision(
    dyn_absent, "a", opt, opt, "absent", "dynamic projection absent",
  )
  let same_value_present = eval_source("z: {if true {let x = 2, a?: x | x}}\n")
  r3_r2_assert_z_a(same_value_present, 2N, "same value present")
  let same_value_absent = eval_source("z: {if true {let x = 2, a?: x | 2}}\n")
  assert_false(same_value_absent.is_bottom())
  match plan_test_field(same_value_absent, "z") {
    Some(z) => r3_r2_assert_absent_optional(z, "a")
    None => fail("missing same value absent z")
  }
  let meet_present = eval_source(
    "z: {if true {let x = 2, a?: x | (1 & 2)}} & {a: 2}\n",
  )
  r3_r2_assert_z_a(meet_present, 2N, "meet present branch")
  let meet_conflict = eval_source(
    "z: {if true {let x = 2, a?: x | (1 & 2)}} & {a: 3}\n",
  )
  assert_true(meet_conflict.is_bottom())
  let multi_absent = eval_source(
    "z: {for i in [1,2] {let x = {k:i}, a?: x.k}}\n",
  )
  assert_false(multi_absent.is_bottom())
  match plan_test_field(multi_absent, "z") {
    Some(z) => r3_r2_assert_absent_optional(z, "a")
    None => fail("missing multi projection z")
  }
  let multi_present = eval_source(
    "z: {for i in [1,2] {let x = {k:2}, a?: x.k}}\n",
  )
  r3_r2_assert_z_a(multi_present, 2N, "multi projection present")
}

///|
test "batch4a r3 r3 f2 w4 laziness budget and recovery" {
  let lazy_self = eval_source("z: {a?: a + 1}\n")
  assert_false(lazy_self.is_bottom())
  let lazy_cycle = eval_source("z: {a?: b, b?: a}\n")
  assert_false(lazy_cycle.is_bottom())
  let lazy_false = eval_source("z: {if false {let x = 2, a?: x & 3}}\n")
  assert_false(lazy_false.is_bottom())
  let empty_loop = eval_source("z: {for i in [] {let x = 2, a?: x}}\n")
  assert_false(empty_loop.is_bottom())
  let active_conflict = eval_source("z: {if true {let x = 2, a?: x & 3}}\n")
  assert_true(active_conflict.is_bottom())
  let iter_absent = eval_source("z: {for i in [3] {let x = i, a?: x}}\n")
  assert_false(iter_absent.is_bottom())
  match plan_test_field(iter_absent, "z") {
    Some(z) => r3_r2_assert_absent_optional(z, "a")
    None => fail("missing iter absent z")
  }
  let iter_const = eval_source("z: {for i in [3] {let x = 2, a?: x}}\n")
  r3_r2_assert_z_a(iter_const, 2N, "iter constant present")
  let iter_multi = eval_source("z: {for i in [3,4] {let x = i, a?: x}}\n")
  assert_false(iter_multi.is_bottom())
  let json_iter_multi = plan_test_field(iter_multi, "z").unwrap()
  r3_r2_assert_absent_optional(json_iter_multi, "a")
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let ok = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = 2, a?: x | x}}\n}\n",
  )
  assert_false(ok.is_bottom())
  let bad = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = 2, a?: x & 3}}\n}\n",
  )
  assert_true(bad.is_bottom())
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.host_frames.is_empty())
  let sibling = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let y = 3, b?: y | (1 & 2)}}\n}\n",
  )
  assert_false(sibling.is_bottom())
  match plan_test_field(sibling, "z") {
    Some(z) => assert_eq(plan_test_field(z, "b"), Some(Int(3N)))
    None => fail("missing sibling z")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.host_frames.is_empty())
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = eval_source(
    "z: {if true {let x = 2, a?: x | (1 & 2)}}\n",
    limits=low_steps,
  )
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth : EvalLimits = { ..EvalLimits::default(), max_depth: 2, }
  let low_d = eval_source(
    "z: {if true {if true {let x = 2, a?: x | (1 & 2)}}}\n",
    limits=low_depth,
  )
  assert_true(low_d.is_bottom())
  let low_branch : EvalLimits = {
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  }
  let low_b = eval_source(
    "z: {if true {let x = 2, a?: x | x}}\n",
    limits=low_branch,
  )
  assert_true(low_b.is_bottom())
  let after = eval_source("z: {if true {let x = 2, a?: x | (1 & 2)}}\n")
  r3_r2_assert_z_a(after, 2N, "after low resource failure")
}

///|
fn r4_assert_absent_optional_src(src : String) -> Unit raise {
  let v = eval_source(src)
  assert_false(v.is_bottom())
  match plan_test_field(v, "z") {
    Some(z) => r3_r2_assert_absent_optional(z, "a")
    None => fail("missing z for " + src)
  }
}

///|
fn r4_assert_toplevel_a(
  v : Value,
  expected : BigInt,
  src : String,
) -> Unit raise {
  assert_false(v.is_bottom())
  match plan_test_field(v, "z") {
    Some(z) =>
      match plan_test_field(z, "a") {
        Some(Int(n)) => assert_eq(n, expected)
        _ => fail("missing concrete a for " + src)
      }
    None => fail("missing z for " + src)
  }
}

///|
fn r4_assert_toplevel_absent_a(v : Value, src : String) -> Unit raise {
  assert_false(v.is_bottom())
  match plan_test_field(v, "z") {
    Some(z) => r3_r2_assert_absent_optional(z, "a")
    None => fail("missing z for " + src)
  }
}

///|
fn r4_expect_missing_required(src : String) -> Unit raise {
  let v = eval_source(src)
  if v.is_bottom() {
    assert_true(
      collect_errors(v).any(fn(e) {
        e.kind == MissingRequired || e.kind == Incomplete
      }),
    )
  } else {
    match plan_test_field(v, "z") {
      Some(z) =>
        assert_eq(
          r3_r2_field_constraint(z, "a"),
          Some(plan_constraint_tag(Required)),
        )
      None => fail("missing z for required source: " + src)
    }
  }
}

///|
test "batch4a r4 f2 w1 merged slots ignore declaration order" {
  let present_2 : Array[String] = [
    "z: {if true {let x = {k:{v:2},k:{w:3}}, a?: x.k.v}}\n", "z: {if true {let x = {k:{w:3},k:{v:2}}, a?: x.k.v}}\n",
    "z: {if true {let x = {k:{v:2},k:{}}, a?: x.k.v}}\n", "z: {if true {let x = {k:{v:2},k:_}, a?: x.k.v}}\n",
    "z: {if true {let x = {k:{v:2},k:{v?:int}}, a?: x.k.v}}\n", "z: {if true {let x = {if true{k:2}}, a?: x.k}}\n",
    "z: {if true {let x = {if true{k:{v:2}}, k:{w:3}}, a?: x.k.v}}\n", "z: {if true {let x = {q:{r:2}, q:{s:3}}, a?: x.q.r}}\n",
    "z: {if true {let x = {k:{v:2}, k:{w:3}}, let y = x.k, a?: y.v}}\n", "z: {if true {let x = {k:{v:2}, k:{w:3}}, a?: x[\"k\"][\"v\"]}}\n",
    "z: {if true {let x = {k:{v:2}, k:{w:3}}, let i = \"k\", a?: x[i].v}}\n",
  ]
  for src in present_2 {
    r3_r2_assert_z_a(eval_source(src), 2N, src)
  }
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let d1 = r3_r2_body_decisions(
    ev,
    "{let x = {k:{v:2},k:{w:3}}, a?: x.k.v}",
    "r4w1a",
    true,
    [],
  )
  r3_r2_expect_decision(d1, "a", "O", "N", "present", "r4w1a")
  let d2 = r3_r2_body_decisions(
    ev,
    "{let x = {k:{w:3},k:{v:2}}, a?: x.k.v}",
    "r4w1b",
    true,
    [],
  )
  r3_r2_expect_decision(d2, "a", "O", "N", "present", "r4w1b")
  let absent_sources : Array[String] = [
    "z: {if true {let x = {k:1,k:2}, a?: x.k}}\n", "z: {if true {let x = {k:{v:2},k:{v:3}}, a?: x.k.v}}\n",
    "z: {if true {let x = {k:2,other:1&2}, a?: x.k}}\n",
  ]
  for src in absent_sources {
    r4_assert_absent_optional_src(src)
  }
  assert_true(
    eval_source("z: {if true {let x = {k:2}, a?: x.k & 3}}\n").is_bottom(),
  )
  r4_expect_missing_required("z: {if true {let x = {k!:2}, a?: x.k}}\n")
  let req_ok = eval_source("z: {if true {let x = {k!:2}, a?: x.k}} & {a: 2}\n")
  r3_r2_assert_z_a(req_ok, 2N, "required meet ok")
  assert_true(
    eval_source("z: {if true {let x = {k!:2}, a?: x.k}} & {a: 3}\n").is_bottom(),
  )
}

///|
test "batch4a r4 f2 w2 real source eligibility boundaries" {
  let present_2 : Array[String] = [
    "z: {if true {let x = {k:2}, a?: x.k}}\n", "z: {if true {let x = {k:{v:2}, k:{w:3}&{}}, a?: x.k.v}}\n",
    "z: {if true {let x = {k:{v:2}, k:{v:2}&{}}, a?: x.k.v}}\n", "z: {if true {let y={v:2}, let x={k:y}, a?: x.k.v}}\n",
    "z: {if true {let x={a:{v:2}, k:a}, a?: x.k.v}}\n",
  ]
  for src in present_2 {
    r3_r2_assert_z_a(eval_source(src), 2N, src)
  }
  let absent_sources : Array[String] = [
    "z: {if true {let x = {k:2} & {}, a?: x.k}}\n", "z: {if true {let x = close({k:2}), a?: x.k}}\n",
    "z: {if true {let x = {k:2} | {k:2}, a?: x.k}}\n", "z: {if true {let x = {k:{v:2}&{}}, a?: x.k.v}}\n",
    "z: {if true {let x = {k:{v:2}, k:{w:3}&{}}, a?: x.k.w}}\n", "z: {if true {let x = {k:{m:{v:2}&{}}}, a?: x.k.m.v}}\n",
    "z: {if true {let y={v:2}&{}, let x={k:y}, a?: x.k.v}}\n",
  ]
  for src in absent_sources {
    r4_assert_absent_optional_src(src)
  }
  let actual = eval_source("z: {if true {let x={k:2}&{}, b: x.k, a?: x.k}}\n")
  assert_false(actual.is_bottom())
  match plan_test_field(actual, "z") {
    Some(z) =>
      match plan_test_field(z, "b") {
        Some(Int(n)) => assert_eq(n, 2N)
        _ => fail("actual projection b must remain 2")
      }
    None => fail("missing z for eligibility value check")
  }
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let reqd = r3_r2_body_decisions(
    ev,
    "{let x = {k!:2}, a?: x.k}",
    "r4w2req",
    true,
    [],
  )
  r3_r2_expect_decision(reqd, "a", "O", "R", "required", "r4w2req")
  let norm = r3_r2_body_decisions(
    ev,
    "{let x = {k!:2}, let y = x.k, a?: y}",
    "r4w2norm",
    true,
    [],
  )
  r3_r2_expect_decision(norm, "a", "O", "N", "present", "r4w2norm")
  let absd = r3_r2_body_decisions(
    ev,
    "{let x = {k:2} & {}, a?: x.k}",
    "r4w2abs",
    true,
    [],
  )
  r3_r2_expect_decision(absd, "a", "O", "O", "absent", "r4w2abs")
}

///|
test "batch4a r4 f2 w3 real container branch liveness" {
  let present_7 : Array[String] = [
    "z: {if true {let x = 7\n a?: x | [3&4]}}\n", "z: {if true {let x = 7\n a?: x | {p:1,p:2}}}\n",
    "z: {if true {let x = 7\n a?: x | {k:1&2}}}\n", "z: {if true {let x = 7\n a?: x | [{k:1&2}]}}\n",
    "z: {if true {let x = 7\n a?: x | {k:[1&2]}}}\n", "z: {if true {let x = 7\n a?: x | [[1&2]]}}\n",
    "z: {if true {let x = 7\n a?: x | {k:{v:1,v:2}}}}\n", "z: {if true {let x = 7\n a?: x | {if true {k:1,k:2}}}}\n",
    "z: {if true {let x = 7\n a?: x | [1, 2&3]}}\n", "z: {if true {let x = 7\n a?: x | \"\\(1&2)\"}}\n",
    "z: {if true {let x = 7\n a?: x | \"\\(int)\"}}\n", "z: {if true {let x = 7\n a?: [1&2] | x}}\n",
    "z: {if true {let x = 7\n a?: x | ([1]&[2])}}\n",
  ]
  for src in present_7 {
    r3_r2_assert_z_a(eval_source(src), 7N, src)
  }
  let absent_sources : Array[String] = [
    "z: {if true {let x = 7\n a?: x | [4]}}\n", "z: {if true {let x = 7\n a?: x | {k:int}}}\n",
    "z: {if true {let x = 7\n a?: x | {k?:1&2}}}\n", "z: {if true {let x = 7\n a?: x | [int]}}\n",
    "z: {if true {let x = 7\n a?: x | [{k:int}]}}\n", "z: {if true {let x = 7\n a?: x | {if false {k:1,k:2}}}}\n",
    "z: {if true {let x = 7\n a?: x | 3}}\n", "z: {if true {let x = 7\n a?: x | *3}}\n",
    "z: {if true {let x = 7\n a?: x | \"\\(x)\"}}\n",
  ]
  for src in absent_sources {
    r4_assert_absent_optional_src(src)
  }
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let (analysis, _ctx, _base) = r3_evidence_analysis(
    ev,
    "{let x = 7}",
    "r4w3live",
    true,
    [],
  )
  let live_exprs : Array[String] = [
    "{k: int}", "[int]", "{k?: 1&2}", "[{k: int}]", "[{k: int, j: 2}]",
  ]
  for src in live_exprs {
    let e = @syntax.parse_expr(src).unwrap()
    match ev.body_evidence_branch_liveness(analysis, e) {
      Ok(ConstraintLive) => ()
      Ok(_) => fail("expected live branch: " + src)
      Err(_) => fail("branch liveness error: " + src)
    }
  }
  let dead_exprs : Array[String] = [
    "[3&4]", "{p:1,p:2}", "{k:1&2}", "[{k:1&2}]", "{if true {k:1,k:2}}", "[1, 2&3]",
    "\"\\(int)\"",
  ]
  for src in dead_exprs {
    let e = @syntax.parse_expr(src).unwrap()
    match ev.body_evidence_branch_liveness(analysis, e) {
      Ok(ConstraintDead(_)) => ()
      Ok(_) => fail("expected dead branch: " + src)
      Err(_) => fail("branch liveness error: " + src)
    }
  }
}

///|
test "batch4a r4 f2 w4 disjunction source order and identity" {
  let present_7 : Array[String] = [
    "z: {if true {let x = 7\n a?: x | [3&4]}}\n", "z: {if true {let x = 7\n a?: [3&4] | x}}\n",
    "z: {if true {let x = 7\n a?: *x | [3&4]}}\n", "z: {if true {let x = 7\n a?: x | *[3&4]}}\n",
    "z: {if true {let x = 7, let y = x, a?: y | [3&4]}}\n", "z: {for i in [1,2] {let x = 7, a?: x | [3&4]}}\n",
  ]
  for src in present_7 {
    r3_r2_assert_z_a(eval_source(src), 7N, src)
  }
  let absent_sources : Array[String] = [
    "z: {if true {let x = 7\n a?: x | [3&4] | 3}}\n", "z: {if true {let x = 7\n a?: x | 3}}\n",
    "z: {if true {let x = 7\n a?: x | *3}}\n", "z: {if true {let x = 7\n a?: x | [4]}}\n",
    "z: {if true {let x = 7\n a?: x | {k:int}}}\n", "z: {if true {let x = 7\n a?: x | [int]}}\n",
    "z: {if true {let x = 7, let y = x, a?: y | 3}}\n", "z: {if true {let x = 2, a?: x | 2}}\n",
    "z: {if true {let x = 2, a?: x | x | 2}}\n",
  ]
  for src in absent_sources {
    r4_assert_absent_optional_src(src)
  }
  let present_2 : Array[String] = [
    "z: {if true {let x = 2, a?: x | x}}\n", "z: {if true {let x = 2, a?: 2 | x}}\n",
    "z: {if true {let x = 2, a?: x | 2 | x}}\n",
  ]
  for src in present_2 {
    r3_r2_assert_z_a(eval_source(src), 2N, src)
  }
  let required_sources : Array[String] = [
    "z: {if true {let x = {k!:2}, a?: x.k}}\n", "z: {if true {let x = {k!:2}, a?: 3 | x.k}}\n",
    "z: {if true {let x = {k!:2}, a?: x.k | x.k}}\n", "z: {if true {let x = {k!:2}, a?: x.k & 2}}\n",
    "z: {if true {let x = {k!:2}, a?: x.k | [3&4]}}\n", "z: {if true {let x = {k!:2}, a?: [3&4] | x.k}}\n",
  ]
  for src in required_sources {
    r4_expect_missing_required(src)
  }
  let normal_2 : Array[String] = [
    "z: {if true {let x = {k!:2}, let y = x.k, a?: y}}\n", "z: {if true {let x = {k!:{v:2}}, a?: x.k.v}}\n",
    "z: {if true {let x = {k!:2}, a?: x.k}} & {a: 2}\n",
  ]
  for src in normal_2 {
    r3_r2_assert_z_a(eval_source(src), 2N, src)
  }
  assert_true(
    eval_source("z: {if true {let x = {k!:2}, a?: x.k}} & {a: 3}\n").is_bottom(),
  )
}

///|
test "batch4a r4 f2 w5 instance and cache isolation" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let first = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = {k:{v:2},k:{w:3}}, a?: x.k.v}}\n}\n",
  )
  r4_assert_toplevel_a(first, 2N, "w5 first instance")
  let second = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = {k:{v:4},k:{w:5}}, a?: x.k.v}}\n}\n",
  )
  r4_assert_toplevel_a(second, 4N, "w5 second instance")
  let dyn_ok = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = {k:{v:2},k:{w:3}}, let i = \"k\", a?: x[i].v}}\n}\n",
  )
  r4_assert_toplevel_a(dyn_ok, 2N, "w5 dynamic key present")
  let dyn_miss = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = {k:{v:2},k:{w:3}}, let i = \"m\", a?: x[i].v}}\n}\n",
  )
  r4_assert_toplevel_absent_a(dyn_miss, "w5 dynamic key missing")
  let d1 = r3_r2_body_decisions(ev, "{let x = {k:2}, a?: x.k}", "r4w5a", true, [])
  r3_r2_expect_decision(d1, "a", "O", "N", "present", "r4w5a")
  let d2 = r3_r2_body_decisions(ev, "{let x = {k:2}, a?: x.k}", "r4w5b", true, [])
  r3_r2_expect_decision(d2, "a", "O", "N", "present", "r4w5b")
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.host_frames.is_empty())
  let scope = ev.new_scope(None)
  let host_binding : HostBinding = {
    host_id: 91,
    owner_scope_id: scope.id,
    key: FieldKey::new(Regular, "host", scope.owner_pkg_id),
    owner_pkg: scope.owner_pkg_id,
    parent_host_id: 0,
  }
  let host_env : HostSlotEnv = {
    binding: host_binding,
    view_generation: 7,
    slot_groups: [],
    slot_owner_scopes: [],
    slot_index: Map([]),
    phase: HostReady,
    selection_identity: "r4w5",
    ctx_id: 0,
    potential_fields: [],
    dynamic_sources: false,
    dynamic_keys: Map([]),
  }
  ev.host_frames.push({
    binding: host_binding,
    env: Some(host_env),
    prep: None,
  })
  let hosted = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x = {k:{v:2},k:{w:3}}, let i = \"k\", a?: x[i].v}}\n}\n",
  )
  r4_assert_toplevel_a(hosted, 2N, "w5 host generation")
  assert_eq(ev.host_frames.length(), 1)
  match ev.host_frames[0].env {
    Some(env) => assert_eq(env.view_generation, 7)
    None => fail("host env lost after evidence query")
  }
  assert_true(ev.host_frames[0].prep is None)
  assert_eq(ev.current_host_view_generation(), 7)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  ignore(ev.host_frames.pop())
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r4 f2 w6 budget failure and recovery" {
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let low = eval_source(
    "z: {if true {let x = {k:{v:2},k:{w:3}}, a?: x.k.v}}\n",
    limits=low_steps,
  )
  assert_true(low.is_bottom())
  assert_true(collect_errors(low).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth : EvalLimits = { ..EvalLimits::default(), max_depth: 2, }
  let low_d = eval_source(
    "z: {if true {if true {let x = {k:{v:2},k:{w:3}}, a?: x.k.v}}}\n",
    limits=low_depth,
  )
  assert_true(low_d.is_bottom())
  assert_true(collect_errors(low_d).any(fn(e) { e.kind == ResourceLimit }))
  let low_branch : EvalLimits = {
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  }
  let low_b = eval_source(
    "z: {if true {let x = 7\n a?: x | [3&4]}}\n",
    limits=low_branch,
  )
  assert_true(low_b.is_bottom())
  assert_true(collect_errors(low_b).any(fn(e) { e.kind == ResourceLimit }))
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let good_scope = b46_struct_scope(
    ev, "{\n u: {\n  z: {if true {let x = {k:{v:2},k:{w:3}}, a?: x.k.v}}\n }\n}",
  )
  let bad_scope = b46_struct_scope(
    ev, "{\n u: {\n  z: {if true {let x = {k:2}, a?: x.k & 3}}\n }\n}",
  )
  let u_expr = @syntax.parse_expr("u").unwrap()
  let saw_trap : Ref[Bool] = { val: false, }
  let (results, trapped) = ev.budget.with_matcher_fatal_trap(fn() {
    let bad = ev.eval_expr_in_scope(bad_scope, u_expr)
    let after_bad : Bool = ev.budget.matcher_fatal_trap is Some(_)
    let good = ev.eval_expr_in_scope(good_scope, u_expr)
    let after_good : Bool = ev.budget.matcher_fatal_trap is Some(_)
    saw_trap.val = after_bad && after_good
    (bad, good)
  })
  assert_true(saw_trap.val)
  assert_true(trapped.is_empty())
  assert_true(ev.budget.matcher_fatal_trap is None)
  let (bad_u, good_u) = results
  assert_true(bad_u.is_bottom())
  assert_true(collect_errors(bad_u).any(fn(e) { e.kind == ValueConflict }))
  r4_assert_toplevel_a(good_u, 2N, "w6 trap sibling")
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
  let rec_ev = Evaluator::new_with_config(EvalConfig::default())
  let rec_bad = batch4a_eval_toplevel(
    rec_ev, "u: {\n  z: {if true {let x = {k:2}, a?: x.k & 3}}\n}\n",
  )
  assert_true(rec_bad.is_bottom())
  assert_eq(rec_ev.budget.current_depth(), 0)
  assert_false(rec_ev.plan_pending)
  assert_true(rec_ev.budget.matcher_fatal_trap is None)
  assert_true(rec_ev.host_frames.is_empty())
  let sibling = batch4a_eval_toplevel(
    rec_ev, "u: {\n  z: {if true {let x = {k:{v:2},k:{w:3}}, a?: x.k.v}}\n}\n",
  )
  r4_assert_toplevel_a(sibling, 2N, "w6 sibling recovery")
  assert_eq(rec_ev.budget.current_depth(), 0)
  assert_false(rec_ev.plan_pending)
  assert_true(rec_ev.budget.matcher_fatal_trap is None)
  assert_true(rec_ev.host_frames.is_empty())
  let visit_limits : EvalLimits = { ..EvalLimits::default(), max_depth: 1, }
  let depth_ev = Evaluator::new_with_config({
    ..EvalConfig::default(),
    limits: visit_limits,
  })
  let visit_base = depth_ev.new_scope(None)
  let visit_decls : Array[@syntax.Decl] = []
  let visit_ctx = build_body_binding_context(visit_decls, "r4w6visit", true)
  let visit_analysis : BodyBindingAnalysis = {
    current: visit_ctx,
    parent_scope: visit_base,
    dep_cache: Map([]),
    dep_visiting: Map([]),
    presence_cache: Map([]),
    presence_visiting: Map([]),
    evidence_scope: None,
    evidence_cache: Map([]),
    evidence_visiting: Map([]),
  }
  let visit_expr = @syntax.parse_expr("1 & (2 & (3 & 4))").unwrap()
  let visit_res = depth_ev.analyze_body_expr_evidence(
    visit_analysis,
    visit_ctx,
    visit_base,
    visit_expr,
    PresenceRoot,
    0,
  )
  assert_true(
    match visit_res {
      Err(_) => true
      Ok(_) => false
    },
  )
  let visit_key = body_evidence_expr_key(
    visit_ctx,
    visit_base,
    visit_expr,
    PresenceRoot,
  )
  assert_true(visit_analysis.evidence_visiting.get(visit_key) != Some(true))
}

///|
test "batch4a r5 w2b fallback projection and self reference" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let msg = StringBuilder()
  let dump_cause = fn(e : CueError, ev : Evaluator) -> String {
    let f = ev.ensure_eval_failure(e)
    let c = match f.cause {
      ConstraintConflict => "constraint_conflict"
      MissingProjection => "missing_projection"
      AbsentOptionalRead => "absent_optional"
      NonConcreteInterpolation => "nonconc_interp"
      NonConcreteOperation => "nonconc_op"
      InvalidOperand => "invalid_operand"
      StaticReferenceError => "static_ref"
      UnresolvedDependency => "unresolved"
      AmbiguousChoice => "ambiguous"
      ResourceFailure => "resource"
      MatcherFatal => "matcher"
      OtherFailure => "other"
    }
    let orig = match f.origin_operand {
      Some(ConcreteOperand) => "concrete"
      Some(PredeclaredConstraint) => "predeclared"
      Some(BoundConstraint(_)) => "bound"
      Some(DerivedConstraint) => "derived"
      Some(PendingOperand) => "pending"
      None => "none"
    }
    "(cause=\{c} depth=\{f.container_depth} orig=\{orig} msg=\{e.message})"
  }
  let describe = fn(
    res : Result[BodyProjectionSourceOutcome, Value],
    ev : Evaluator,
    msg : StringBuilder,
  ) {
    match res {
      Ok(BodySourcePresent(r)) => msg.write_string("Present(\{r})")
      Ok(BodySourceAbsent) => msg.write_string("Absent")
      Ok(BodySourceWaiting) => msg.write_string("Waiting")
      Ok(BodySourceUnknown) => msg.write_string("Unknown")
      Err(v) => {
        msg.write_string("Err(")
        for e in collect_errors(v) {
          msg.write_string(dump_cause(e, ev))
        }
        msg.write_string(")")
      }
    }
  }
  let e14 = @syntax.parse_expr("{k:9,bad:{}.p & int}").unwrap()
  let sc = ev.new_scope(None)
  let r14 = ev.resolve_body_projection_struct_query(
    e14,
    sc,
    0,
    FieldKey::new(Regular, "k", 0),
    [],
    0,
  )
  describe(r14, ev, msg)
  msg.write_string(" | raw=")
  let rv = ev.eval_expr_in_scope(sc, e14)
  for e in collect_errors(rv) {
    msg.write_string(dump_cause(e, ev))
  }
  let e11 = @syntax.parse_expr("{k:9,bad:x}").unwrap()
  let sc2 = ev.new_scope(None)
  sc2.lets.push({ name: "x", expr: e11, decl_scope: sc2, state: Unstarted, })
  let r11 = ev.resolve_body_projection_struct_query(
    e11,
    sc2,
    0,
    FieldKey::new(Regular, "k", 0),
    [],
    0,
  )
  msg.write_string(" || 11=")
  describe(r11, ev, msg)
  let _ = msg.to_string()
  match r14 {
    Ok(BodySourcePresent(false)) => ()
    _ => fail("fallback projection must report availability")
  }
  match r11 {
    Err(v) => {
      let errs = collect_errors(v)
      assert_true(errs.length() > 0)
      match ev.ensure_eval_failure(errs[0]).cause {
        StaticReferenceError => ()
        _ => fail("self-reference must be a static reference failure")
      }
    }
    _ => fail("self-reference in let rhs must fail")
  }
  match rv {
    Bottom(errs) =>
      match ev.ensure_eval_failure(errs[0]).cause {
        MissingProjection => ()
        _ => fail("read failure inside conjunction must remain projection")
      }
    _ => fail("projection conjunction in sibling must fail raw eval")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
fn r5_cause_tag(c : EvalCause) -> String {
  match c {
    ConstraintConflict => "constraint_conflict"
    MissingProjection => "missing_projection"
    AbsentOptionalRead => "absent_optional"
    NonConcreteInterpolation => "nonconc_interp"
    NonConcreteOperation => "nonconc_op"
    InvalidOperand => "invalid_operand"
    StaticReferenceError => "static_ref"
    UnresolvedDependency => "unresolved"
    AmbiguousChoice => "ambiguous"
    ResourceFailure => "resource"
    MatcherFatal => "matcher"
    OtherFailure => "other"
  }
}

///|
fn r5_origin_tag(o : OperandOrigin?) -> String {
  match o {
    Some(ConcreteOperand) => "concrete"
    Some(PredeclaredConstraint) => "predeclared"
    Some(BoundConstraint(_)) => "bound"
    Some(DerivedConstraint) => "derived"
    Some(PendingOperand) => "pending"
    None => "none"
  }
}

///|
fn r5_first_failure(ev : Evaluator, v : Value) -> EvalFailure raise {
  let errs = collect_errors(v)
  if errs.is_empty() {
    fail("expected an error payload")
  }
  ev.ensure_eval_failure(errs[0])
}

///|
fn r5_outcome(ev : Evaluator, src : String) -> EvalOutcome {
  let expr = @syntax.parse_expr(src).unwrap()
  let sc = ev.new_scope(None)
  ev.body_evidence_eval_outcome(sc, expr)
}

///|
fn r5_failure_of_outcome(o : EvalOutcome) -> EvalFailure raise {
  match o {
    EvalFailed(fs) =>
      if fs.is_empty() {
        fail("empty EvalFailed payload")
      } else {
        fs[0]
      }
    _ => fail("expected EvalFailed outcome")
  }
}

///|
fn r5_disposition_tag(ev : Evaluator, src : String) -> String {
  match r5_outcome(ev, src) {
    EvalReady(_) => "ready"
    EvalWaiting => "waiting"
    EvalFatal(_) => "fatal"
    EvalFailed(fs) => {
      let original = ev.eval_outcome_to_value(EvalFailed(fs))
      match ev.classify_candidate_failures(fs, original) {
        CandidateLive => "live"
        CandidateDead(_) => "dead"
        CandidateWaiting => "waiting"
        CandidateReject(_) => "reject"
        CandidateFatal(_) => "fatal"
      }
    }
  }
}

///|
test "batch4a r5 w1 local projection demand and target reads" {
  let ok_src = "z: {if true {let x={k:9,bad:{}.p}, a?: x.k}}\n"
  r3_r2_assert_z_a(eval_source(ok_src), 9N, ok_src)
  let bad_src = "z: {if true {let x={k:9,bad:{}.p}, a?: x.bad}}\n"
  let bad_v = eval_source(bad_src)
  assert_true(bad_v.is_bottom())
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let expr = @syntax.parse_expr("{k:9,bad:{}.p}").unwrap()
  let sc = ev.new_scope(None)
  match
    ev.resolve_body_projection_struct_query(
      expr,
      sc,
      0,
      FieldKey::new(Regular, "k", 0),
      [],
      0,
    ) {
    Ok(BodySourcePresent(false)) => ()
    _ => fail("target k must be present without evaluating sibling bad")
  }
  match
    ev.resolve_body_projection_struct_query(
      expr,
      sc,
      0,
      FieldKey::new(Regular, "bad", 0),
      [],
      0,
    ) {
    Err(v) => {
      let f = r5_first_failure(ev, v)
      assert_eq(r5_cause_tag(f.cause), "missing_projection")
    }
    _ => fail("target bad read must propagate its failure")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r5 w2 source consistency vs read failure causes" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let read_expr = @syntax.parse_expr("{k:9,bad:{}.p}").unwrap()
  let read_v = ev.eval_expr_in_scope(ev.new_scope(None), read_expr)
  let read_f = r5_first_failure(ev, read_v)
  assert_eq(r5_cause_tag(read_f.cause), "missing_projection")
  assert_eq(read_f.container_depth, 1)
  let conf_expr = @syntax.parse_expr("{k:9,bad:1&2}").unwrap()
  let conf_v = ev.eval_expr_in_scope(ev.new_scope(None), conf_expr)
  let conf_f = r5_first_failure(ev, conf_v)
  assert_eq(r5_cause_tag(conf_f.cause), "constraint_conflict")
  assert_true(conf_f.container_depth >= 1)
  match
    ev.resolve_body_projection_struct_query(
      read_expr,
      ev.new_scope(None),
      0,
      FieldKey::new(Regular, "k", 0),
      [],
      0,
    ) {
    Ok(BodySourcePresent(false)) => ()
    _ => fail("read error in sibling must keep source available")
  }
  match
    ev.resolve_body_projection_struct_query(
      conf_expr,
      ev.new_scope(None),
      0,
      FieldKey::new(Regular, "k", 0),
      [],
      0,
    ) {
    Ok(BodySourceAbsent) => ()
    _ => fail("source conflict must mark projection source absent")
  }
  assert_true(
    eval_source("z: {if true {let x={k:9,bad:{}.p}, a?: x.bad}}\n").is_bottom(),
  )
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r5 w3 abstract constraints vs failed computations" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  match r5_outcome(ev, "[int]") {
    EvalReady(List(_)) => ()
    _ => fail("abstract list constraint must stay ready")
  }
  let f_interp = r5_failure_of_outcome(r5_outcome(ev, "[\"\\(int)\"]"))
  assert_eq(r5_cause_tag(f_interp.cause), "nonconc_interp")
  assert_eq(f_interp.container_depth, 1)
  let f_op = r5_failure_of_outcome(r5_outcome(ev, "[int+1]"))
  assert_eq(r5_cause_tag(f_op.cause), "invalid_operand")
  assert_eq(r5_origin_tag(f_op.origin_operand), "predeclared")
  assert_eq(f_op.container_depth, 1)
  let f_bound = r5_failure_of_outcome(r5_outcome(ev, "{p:int,q:p+1}"))
  assert_eq(r5_cause_tag(f_bound.cause), "nonconc_op")
  assert_eq(r5_origin_tag(f_bound.origin_operand), "bound")
  assert_eq(f_bound.container_depth, 1)
  let f_concrete = r5_failure_of_outcome(r5_outcome(ev, "[1+true]"))
  assert_eq(r5_cause_tag(f_concrete.cause), "invalid_operand")
  assert_eq(r5_origin_tag(f_concrete.origin_operand), "concrete")
  let part = @syntax.BytesInterpPart::Expr(@syntax.parse_expr("int").unwrap())
  let bspan = @syntax.parse_expr("1").unwrap().span()
  let bv = ev.eval_bytes_interp(ev.new_scope(None), [part], bspan)
  let bf = r5_first_failure(ev, bv)
  assert_eq(r5_cause_tag(bf.cause), "nonconc_interp")
  let (analysis, _ctx, _base) = r3_evidence_analysis(
    ev,
    "{let x = 7}",
    "r5w3",
    true,
    [],
  )
  match
    ev.body_evidence_branch_liveness(
      analysis,
      @syntax.parse_expr("[int]").unwrap(),
    ) {
    Ok(ConstraintLive) => ()
    _ => fail("abstract list branch must be live")
  }
  match
    ev.body_evidence_branch_liveness(
      analysis,
      @syntax.parse_expr("[\"\\(int)\"]").unwrap(),
    ) {
    Ok(ConstraintDead(_)) => ()
    _ => fail("interpolation failure branch must be dead")
  }
  match
    ev.body_evidence_branch_liveness(
      analysis,
      @syntax.parse_expr("[int+1]").unwrap(),
    ) {
    Err(_) => ()
    _ => fail("non-concrete predeclared operand must reject")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r5 w4 cause propagation across containers" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let depth0 = r5_failure_of_outcome(r5_outcome(ev, "\"\\(int)\""))
  assert_eq(r5_cause_tag(depth0.cause), "nonconc_interp")
  assert_eq(depth0.container_depth, 0)
  let depth1 = r5_failure_of_outcome(r5_outcome(ev, "[\"\\(int)\"]"))
  assert_eq(depth1.container_depth, 1)
  let depth2a = r5_failure_of_outcome(r5_outcome(ev, "[[\"\\(int)\"]]"))
  assert_eq(r5_cause_tag(depth2a.cause), "nonconc_interp")
  assert_eq(depth2a.container_depth, 2)
  let depth2b = r5_failure_of_outcome(r5_outcome(ev, "{k:{v:\"\\(int)\"}}"))
  assert_eq(depth2b.container_depth, 2)
  let depth2c = r5_failure_of_outcome(r5_outcome(ev, "[{k:\"\\(int)\"}]"))
  assert_eq(depth2c.container_depth, 2)
  let depth2d = r5_failure_of_outcome(r5_outcome(ev, "{k:[\"\\(int)\"]}"))
  assert_eq(depth2d.container_depth, 2)
  let conf2 = r5_failure_of_outcome(r5_outcome(ev, "[[1&2]]"))
  assert_eq(r5_cause_tag(conf2.cause), "constraint_conflict")
  assert_eq(conf2.container_depth, 2)
  assert_eq(r5_disposition_tag(ev, "\"\\(int)\""), "dead")
  assert_eq(r5_disposition_tag(ev, "[\"\\(int)\"]"), "dead")
  assert_eq(r5_disposition_tag(ev, "[[\"\\(int)\"]]"), "live")
  assert_eq(r5_disposition_tag(ev, "{k:{v:\"\\(int)\"}}"), "live")
  assert_eq(r5_disposition_tag(ev, "{k:[\"\\(int)\"]}"), "live")
  assert_eq(r5_disposition_tag(ev, "[[1&2]]"), "dead")
  assert_eq(r5_disposition_tag(ev, "[int+1]"), "reject")
  assert_eq(r5_disposition_tag(ev, "int+1"), "reject")
}

///|
test "batch4a r5 w5 candidate isolation and inner resolution" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  match r5_outcome(ev, "1&2 | 3") {
    EvalReady(Int(n)) => assert_eq(n, 3N)
    _ => fail("resolved inner disjunction must yield concrete 3")
  }
  let (analysis, _ctx, _base) = r3_evidence_analysis(
    ev,
    "{let x = 7}",
    "r5w5",
    true,
    [],
  )
  let parse = fn(src : String) -> @syntax.Expr {
    @syntax.parse_expr(src).unwrap()
  }
  match ev.body_evidence_branch_liveness(analysis, parse("[1&2]")) {
    Ok(ConstraintDead(_)) => ()
    _ => fail("failed inner branch must remain dead")
  }
  match ev.body_evidence_branch_liveness(analysis, parse("3")) {
    Ok(ConstraintLive) => ()
    _ => fail("resolved inner value must stay live")
  }
  let interp_e = parse("\"\\(int)\"")
  match ev.body_evidence_branch_liveness(analysis, interp_e) {
    Ok(ConstraintDead(_)) => ()
    _ => fail("interp branch must be dead after sibling resolution")
  }
  match ev.body_evidence_branch_liveness(analysis, parse("[int]")) {
    Ok(ConstraintLive) => ()
    _ => fail("abstract branch must stay live")
  }
  r4_assert_absent_optional_src("z: {if true {let x=7\n a?: x|(1&2 | 3)}}\n")
  let dec_a = r3_r2_body_decisions(
    ev,
    "{let x=7, a?: x|[1&2]}",
    "r5w5a",
    true,
    [],
  )
  r3_r2_expect_decision(dec_a, "a", "O", "N", "present", "r5w5a")
  let dec_b = r3_r2_body_decisions(
    ev,
    "{let x=7, a?: x|[1&2]}",
    "r5w5b",
    true,
    [],
  )
  r3_r2_expect_decision(dec_b, "a", "O", "N", "present", "r5w5b")
  match r5_outcome(ev, "[int]") {
    EvalReady(List(_)) => ()
    _ => fail("next candidate must not inherit failure")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r5 w6 cache cold hot consistency" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let sc = ev.new_scope(None)
  let expr = @syntax.parse_expr("[1&2]").unwrap()
  let v1 = ev.eval_expr_in_scope(sc, expr)
  let errs1 = collect_errors(v1)
  let f1 = r5_first_failure(ev, v1)
  let path1 = errs1[0].path.copy()
  let msg1 = errs1[0].message
  let cause1 = r5_cause_tag(f1.cause)
  let depth1 = f1.container_depth
  let (analysis, _ctx, _base) = r3_evidence_analysis(
    ev,
    "{let x = 7}",
    "r5w6",
    true,
    [],
  )
  match ev.body_evidence_branch_liveness(analysis, expr) {
    Ok(ConstraintDead(_)) => ()
    _ => fail("cached failure must stay dead after liveness query")
  }
  let v2 = ev.eval_expr_in_scope(sc, expr)
  let errs2 = collect_errors(v2)
  let f2 = r5_first_failure(ev, v2)
  assert_eq(r5_cause_tag(f2.cause), cause1)
  assert_eq(f2.container_depth, depth1)
  assert_eq(errs2[0].path, path1)
  assert_eq(errs2[0].message, msg1)
  let good_src = "u: {\n  z: {if true {let x={k:9,bad:{}.p}, a?: x.k}}\n}\n"
  let a1 = batch4a_eval_toplevel(ev, good_src)
  r4_assert_toplevel_a(a1, 9N, "w6 good first")
  let proj_expr = @syntax.parse_expr("{k:9,bad:{}.p}").unwrap()
  match
    ev.resolve_body_projection_struct_query(
      proj_expr,
      ev.new_scope(None),
      0,
      FieldKey::new(Regular, "k", 0),
      [],
      0,
    ) {
    Ok(BodySourcePresent(false)) => ()
    _ => fail("projection presence must survive cache alternation")
  }
  let a2 = batch4a_eval_toplevel(ev, good_src)
  r4_assert_toplevel_a(a2, 9N, "w6 good second")
  let bad_src = "u: {\n  z: {if true {let x={k:9,bad:missingName}, a?: x.k}}\n}\n"
  let b1 = batch4a_eval_toplevel(ev, bad_src)
  let be1 = collect_errors(b1)
  assert_true(be1.length() > 0)
  let bf1 = ev.ensure_eval_failure(be1[0])
  assert_eq(r5_cause_tag(bf1.cause), "static_ref")
  let b2 = batch4a_eval_toplevel(ev, bad_src)
  let be2 = collect_errors(b2)
  assert_true(be2.length() > 0)
  let bf2 = ev.ensure_eval_failure(be2[0])
  assert_eq(r5_cause_tag(bf2.cause), "static_ref")
  assert_eq(be2[0].path, be1[0].path)
  let a3 = batch4a_eval_toplevel(ev, good_src)
  r4_assert_toplevel_a(a3, 9N, "w6 good after failure")
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r5 w7 budget pending recovery and traps" {
  let low_steps = eval_source(
    "z: {if true {let x={k:9,bad:{}.p & int}, a?: x.k}}\n",
    limits={ ..EvalLimits::default(), max_eval_steps: 1, },
  )
  assert_true(low_steps.is_bottom())
  assert_true(collect_errors(low_steps).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth = eval_source(
    "z: {if true {if true {let x={k:9,bad:{}.p}, a?: x.k}}}\n",
    limits={ ..EvalLimits::default(), max_depth: 2, },
  )
  assert_true(low_depth.is_bottom())
  assert_true(collect_errors(low_depth).any(fn(e) { e.kind == ResourceLimit }))
  let low_branch = eval_source("z: {if true {let x=7\n a?: x|[3&4]}}\n", limits={
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  })
  assert_true(low_branch.is_bottom())
  assert_true(collect_errors(low_branch).any(fn(e) { e.kind == ResourceLimit }))
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let bad = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x={k:9,bad:missingName}, a?: x.k}}\n}\n",
  )
  assert_true(collect_errors(bad).length() > 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
  assert_true(ev.budget.matcher_fatal_trap is None)
  let good = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x={k:9,bad:{}.p & int}, a?: x.k}}\n}\n",
  )
  r4_assert_toplevel_a(good, 9N, "w7 failure sibling recovery")
  let recursive = eval_source(
    "#Node: {val: int, next?: #Node, bad?: next}\nu: #Node & {val: 1, next: {val: 2}}\n",
  )
  assert_false(recursive.is_bottom())
  let hscope = ev.new_scope(None)
  let hbind : HostBinding = {
    host_id: 97,
    owner_scope_id: hscope.id,
    key: FieldKey::new(Regular, "host", hscope.owner_pkg_id),
    owner_pkg: hscope.owner_pkg_id,
    parent_host_id: 0,
  }
  let henv : HostSlotEnv = {
    binding: hbind,
    view_generation: 13,
    slot_groups: [],
    slot_owner_scopes: [],
    slot_index: Map([]),
    phase: HostReady,
    selection_identity: "r5w7",
    ctx_id: 0,
    potential_fields: [],
    dynamic_sources: false,
    dynamic_keys: Map([]),
  }
  ev.host_frames.push({ binding: hbind, env: Some(henv), prep: None, })
  let hosted = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x={k:9,bad:{}.p}, a?: x.k}}\n}\n",
  )
  r4_assert_toplevel_a(hosted, 9N, "w7 host generation")
  assert_eq(ev.host_frames.length(), 1)
  match ev.host_frames[0].env {
    Some(env) => assert_eq(env.view_generation, 13)
    None => fail("host env lost after r5 query")
  }
  assert_true(ev.host_frames[0].prep is None)
  assert_eq(ev.current_host_view_generation(), 13)
  ignore(ev.host_frames.pop())
  let trap_scope = b46_struct_scope(
    ev, "{\n z: {if true {let x={k:9,bad:1+true}, a?: x.k}}\n}",
  )
  let trap_expr = @syntax.parse_expr("z").unwrap()
  let (trap_out, trapped) = ev.budget.with_matcher_fatal_trap(fn() {
    ev.eval_expr_in_scope(trap_scope, trap_expr)
  })
  let _ = trap_out
  assert_true(trapped.is_empty())
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r5 w8 declaration order and supplementation" {
  let order_ok = [
    "z: {if true {let x={k:9,bad:{}.p}, a?: x.k}}\n", "z: {if true {let x={bad:{}.p,k:9}, a?: x.k}}\n",
  ]
  for src in order_ok {
    r3_r2_assert_z_a(eval_source(src), 9N, src)
  }
  let order_absent = [
    "z: {if true {let x={k:9,bad:1&2}, a?: x.k}}\n", "z: {if true {let x={bad:1&2,k:9}, a?: x.k}}\n",
  ]
  for src in order_absent {
    r4_assert_absent_optional_src(src)
  }
  let merged_order = [
    "z: {if true {let x={k:{v:2},k:{w:3}}, a?: x.k.v}}\n", "z: {if true {let x={k:{w:3},k:{v:2}}, a?: x.k.v}}\n",
  ]
  for src in merged_order {
    r3_r2_assert_z_a(eval_source(src), 2N, src)
  }
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let dead1 = r5_failure_of_outcome(r5_outcome(ev, "{p:int,q:p+1}"))
  assert_eq(r5_cause_tag(dead1.cause), "nonconc_op")
  assert_eq(r5_origin_tag(dead1.origin_operand), "bound")
  match r5_outcome(ev, "{p:int,q:p+1,p:2}") {
    EvalReady(Struct(_)) => ()
    _ => fail("later declaration must supplement unresolved operand")
  }
  let dead2 = r5_failure_of_outcome(r5_outcome(ev, "{p:int,q:p+1}"))
  assert_eq(r5_cause_tag(dead2.cause), "nonconc_op")
  match r5_outcome(ev, "({p:int,q:p+1}&{p:2})") {
    EvalReady(_) => ()
    _ => fail("external supplementation must resolve operand")
  }
  match r5_outcome(ev, "{p:int,q:p+1,p:2}") {
    EvalReady(Struct(_)) => ()
    _ => fail("repeated supplemented instance must stay ready")
  }
  r3_r2_assert_z_a(
    eval_source("z: {if true {let x={p:int}, a?: x.p & 2}}\n"),
    2N,
    "w8 external p:int & 2",
  )
  r3_r2_assert_z_a(
    eval_source("z: {if true {let x={p:2}, a?: x.p & 2}}\n"),
    2N,
    "w8 concrete p:2 & 2",
  )
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
fn r6_slot_origin_tag(o : SlotContributionOrigin) -> String {
  match o {
    StaticDeclaration => "static"
    ActiveYield => "active"
    DynamicLabel => "dynamic"
    PatternContribution => "pattern"
    EmbeddedContribution => "embedded"
    ExternalContribution => "external"
  }
}

///|
fn r6_target_presence_tag(o : TargetPresenceOrigin) -> String {
  match o {
    NoTarget => "none"
    OptionalOnly => "optional_only"
    StaticTarget => "static"
    ActiveRegularTarget => "active_regular"
    ActiveRequiredTarget => "active_required"
    UndeterminedTarget => "undetermined"
  }
}

///|
fn r6_target_evidence_tag(o : TargetEvidenceOutcome) -> String {
  match o {
    TargetEvidencePresent(_) => "present"
    TargetEvidenceAbsent => "absent"
    TargetEvidenceWaiting => "waiting"
    TargetEvidenceFailed(_) => "failed"
  }
}

///|
fn r6_requirement_tag(r : OperandRequirement) -> String {
  match r {
    Satisfied => "satisfied"
    NeedsBoundValue => "bound"
    InvalidConstraintOperand => "invalid"
    OperandWaiting => "waiting"
    ExistingFailure => "existing"
  }
}

///|
fn r6_disposition_tag(d : BinaryDisposition) -> String {
  match d {
    BinaryReject => "reject"
    BinaryWaiting => "waiting"
    BinaryNonConcrete => "nonconcrete"
    BinaryFatal => "fatal"
    BinaryOrdinary => "ordinary"
  }
}

///|
fn r6_prepare_struct_instance(
  ev : Evaluator,
  src : String,
) -> PreparedInstance raise {
  let expr = @syntax.parse_expr(src).unwrap()
  let scope = ev.new_scope(None)
  let pid = match ev.plan_term_for_expr(scope, expr) {
    Err(_) => fail("r6 plan term error: " + src)
    Ok(Some(id)) => id
    Ok(None) =>
      match expr {
        Struct(ds, _) =>
          match ev.plan_from_struct_decls(ds, Some(scope), 0) {
            Ok(id) => id
            Err(_) => fail("r6 fallback plan error: " + src)
          }
        _ => fail("r6 expected struct plan: " + src)
      }
  }
  match ev.prepare_plan_instance_roots_typed([pid]) {
    PreparedCheckReady(p) => p
    PreparedCheckPending => fail("r6 preparation pending: " + src)
    PreparedCheckErr(_, _) => fail("r6 preparation error: " + src)
  }
}

///|
fn r6_slot_for(
  prep : PreparedInstance,
  name : String,
) -> (Int32, FieldGroup, SlotEvidence) raise {
  let fk = FieldKey::new(Regular, name, 0)
  let si = match prep.slot_index.get(field_key_cache_key(fk)) {
    Some(si) => si
    None => fail("r6 slot missing: " + name)
  }
  (si, prep.slot_groups[si], prep.slot_evidence[si])
}

///|
fn r6_count_origin(slot : SlotEvidence, origin_tag : String) -> Int32 {
  let mut n = 0
  for c in slot.contributions {
    if r6_slot_origin_tag(c.origin) == origin_tag {
      n += 1
    }
  }
  n
}

///|
fn r6_resolve_target_outcome(
  ev : Evaluator,
  src : String,
  name : String,
) -> TargetEvidenceOutcome raise {
  let prep = r6_prepare_struct_instance(ev, src)
  ev.resolve_target_evidence(
    prep,
    FieldKey::new(Regular, name, 0),
    ProjectionRead,
  )
}

///|
fn r6_binary_failure_of_outcome(
  ev : Evaluator,
  o : EvalOutcome,
) -> EvalFailure raise {
  let fs = match o {
    EvalFailed(fs) => fs
    EvalFatal(v) => ev.eval_failures_of_errors(collect_errors(v))
    EvalWaiting => fail("r6 outcome waiting")
    EvalReady(v) => ev.eval_failures_of_errors(collect_errors(v))
  }
  for f in fs {
    if f.binary_evidence is Some(_) {
      return f
    }
  }
  fail("r6 no binary failure in outcome")
}

///|
fn r6_binary_evidence(f : EvalFailure) -> BinaryFailureEvidence raise {
  match f.binary_evidence {
    Some(ev) => ev
    None => fail("r6 failure lacks binary evidence")
  }
}

///|
test "batch4a r6 w1 slot contribution provenance identity" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let key = FieldKey::new(Regular, "k", 0)
  let prep = r6_prepare_struct_instance(ev, "{k:11,if true{k:5}}")
  let (_si, group, slot) = r6_slot_for(prep, "k")
  assert_true(group.entries.length() >= 2)
  assert_eq(slot.contributions.length(), group.entries.length())
  let mut saw_static = false
  let mut saw_active = false
  for c in slot.contributions {
    assert_eq(c.field_key.kind, Regular)
    assert_eq(c.field_key.name, "k")
    assert_true(!c.source_key.is_empty())
    assert_true(!c.spec_key.is_empty())
    assert_true(c.entry_index >= 0 && c.entry_index < group.entries.length())
    assert_false(c.dynamic_key)
    assert_false(c.pattern_generated)
    match c.origin {
      StaticDeclaration => {
        saw_static = true
        assert_true(c.declared_constraint == Normal)
        assert_true(c.effective_constraint == Normal)
      }
      ActiveYield => {
        saw_active = true
        assert_true(c.declared_constraint == Normal)
        assert_true(c.effective_constraint == Normal)
      }
      _ => fail("unexpected origin for static+active slot")
    }
  }
  assert_true(saw_static && saw_active)
  assert_eq(
    r6_target_presence_tag(ev.resolve_target_presence_origin(prep, key)),
    "active_regular",
  )
  let static_only = r6_prepare_struct_instance(ev, "{k:11}")
  let (_, _, static_slot) = r6_slot_for(static_only, "k")
  assert_eq(r6_count_origin(static_slot, "static"), 1)
  assert_eq(r6_count_origin(static_slot, "active"), 0)
  assert_eq(
    r6_target_presence_tag(ev.resolve_target_presence_origin(static_only, key)),
    "static",
  )
  let inactive = r6_prepare_struct_instance(ev, "{k:11,if false{k:5}}")
  let (_, _, inactive_slot) = r6_slot_for(inactive, "k")
  assert_eq(r6_count_origin(inactive_slot, "active"), 0)
  assert_eq(
    r6_target_presence_tag(ev.resolve_target_presence_origin(inactive, key)),
    "static",
  )
  let active_only = r6_prepare_struct_instance(ev, "{if true{k:5}}")
  let (_, _, active_slot) = r6_slot_for(active_only, "k")
  assert_eq(r6_count_origin(active_slot, "active"), 1)
  assert_eq(
    r6_target_presence_tag(ev.resolve_target_presence_origin(active_only, key)),
    "active_regular",
  )
  let optional_active = r6_prepare_struct_instance(ev, "{k:11,if true{k?:5}}")
  let (_, _, opt_slot) = r6_slot_for(optional_active, "k")
  let mut saw_optional_active = false
  for c in opt_slot.contributions {
    if c.origin is ActiveYield {
      saw_optional_active = true
      assert_true(c.effective_constraint == Optional)
    }
  }
  assert_true(saw_optional_active)
  assert_eq(
    r6_target_presence_tag(
      ev.resolve_target_presence_origin(optional_active, key),
    ),
    "static",
  )
  let required_active = r6_prepare_struct_instance(ev, "{k:11,if true{k!:5}}")
  let (_, _, req_slot) = r6_slot_for(required_active, "k")
  let mut saw_required_active = false
  for c in req_slot.contributions {
    if c.origin is ActiveYield {
      saw_required_active = true
      assert_true(c.effective_constraint == Required)
    }
  }
  assert_true(saw_required_active)
  assert_eq(
    r6_target_presence_tag(
      ev.resolve_target_presence_origin(required_active, key),
    ),
    "active_required",
  )
  let dynamic_mixed = r6_prepare_struct_instance(ev, "{k:11,(\"k\"):5}")
  let (_, _, dyn_slot) = r6_slot_for(dynamic_mixed, "k")
  assert_eq(r6_count_origin(dyn_slot, "dynamic"), 1)
  let mut saw_dynamic = false
  for c in dyn_slot.contributions {
    if c.origin is DynamicLabel {
      saw_dynamic = true
      assert_true(c.dynamic_key)
    }
  }
  assert_true(saw_dynamic)
  assert_eq(
    r6_target_presence_tag(
      ev.resolve_target_presence_origin(dynamic_mixed, key),
    ),
    "static",
  )
  let dynamic_only = r6_prepare_struct_instance(ev, "{(\"k\"):5}")
  let (_, _, dyn_only_slot) = r6_slot_for(dynamic_only, "k")
  assert_eq(r6_count_origin(dyn_only_slot, "dynamic"), 1)
  assert_eq(
    r6_target_presence_tag(ev.resolve_target_presence_origin(dynamic_only, key)),
    "none",
  )
  let optional_only = r6_prepare_struct_instance(ev, "{k?:11}")
  let (_si_opt, opt_only_group, opt_only_slot) = r6_slot_for(optional_only, "k")
  assert_true(opt_only_group.constraint == Optional)
  let mut saw_optional_static = false
  for c in opt_only_slot.contributions {
    if c.origin is StaticDeclaration {
      saw_optional_static = true
      assert_true(c.declared_constraint == Optional)
      assert_true(c.effective_constraint == Optional)
    }
  }
  assert_true(saw_optional_static)
  assert_eq(
    r6_target_presence_tag(
      ev.resolve_target_presence_origin(optional_only, key),
    ),
    "optional_only",
  )
  let req_static = r6_prepare_struct_instance(ev, "{k!:11}")
  let (_, _, req_static_slot) = r6_slot_for(req_static, "k")
  let mut saw_required_static = false
  for c in req_static_slot.contributions {
    if c.origin is StaticDeclaration {
      saw_required_static = true
      assert_true(c.declared_constraint == Required)
    }
  }
  assert_true(saw_required_static)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r6 w2 fixed point withdrawal and instance isolation" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let key = FieldKey::new(Regular, "k", 0)
  let prep_true = r6_prepare_struct_instance(ev, "{k:11,if true{k:5}}")
  let (_, _, slot_true) = r6_slot_for(prep_true, "k")
  assert_eq(r6_count_origin(slot_true, "active"), 1)
  let prep_false = r6_prepare_struct_instance(ev, "{k:11,if false{k:5}}")
  let (_, _, slot_false) = r6_slot_for(prep_false, "k")
  assert_eq(r6_count_origin(slot_false, "active"), 0)
  let (_, _, slot_true_again) = r6_slot_for(prep_true, "k")
  assert_eq(r6_count_origin(slot_true_again, "active"), 1)
  let prep_true2 = r6_prepare_struct_instance(ev, "{k:11,if true{k:5}}")
  let (_, _, slot_true2) = r6_slot_for(prep_true2, "k")
  assert_eq(r6_count_origin(slot_true2, "active"), 1)
  assert_eq(
    r6_target_presence_tag(ev.resolve_target_presence_origin(prep_true2, key)),
    "active_regular",
  )
  let prep_nested_false = r6_prepare_struct_instance(
    ev, "{k:11,if true{if false{k:5}}}",
  )
  let (_, _, slot_nested) = r6_slot_for(prep_nested_false, "k")
  assert_eq(r6_count_origin(slot_nested, "active"), 0)
  let prep_for_empty = r6_prepare_struct_instance(ev, "{k:11,for i in []{k:5}}")
  let (_, _, slot_empty) = r6_slot_for(prep_for_empty, "k")
  assert_eq(r6_count_origin(slot_empty, "active"), 0)
  let prep_for_one = r6_prepare_struct_instance(ev, "{k:11,for i in [5]{k:i}}")
  let (_, _, slot_one) = r6_slot_for(prep_for_one, "k")
  assert_eq(r6_count_origin(slot_one, "active"), 1)
  assert_eq(
    r6_target_presence_tag(ev.resolve_target_presence_origin(prep_for_one, key)),
    "active_regular",
  )
  let prep_conj = r6_prepare_struct_instance(ev, "{k:11,if false{k:5}} & {q:1}")
  let (_, _, slot_conj) = r6_slot_for(prep_conj, "k")
  assert_eq(r6_count_origin(slot_conj, "active"), 0)
  assert_true(
    eval_source("z: {if true {let x={k:11,if true{k:5}}, a?: x.k}}\n").is_bottom(),
  )
  let good = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x={k:11,if false{k:5}}, a?: x.k}}\n}\n",
  )
  r4_assert_toplevel_a(good, 11N, "r6 w2 fresh instance")
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r6 w3 target conflict versus source conflict" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let key = FieldKey::new(Regular, "k", 0)
  let static_conflict = r6_prepare_struct_instance(ev, "{k:11,k:5}")
  assert_eq(
    r6_target_presence_tag(
      ev.resolve_target_presence_origin(static_conflict, key),
    ),
    "static",
  )
  let facts_static = ev.collect_source_consistency(static_conflict)
  assert_false(facts_static.pending)
  assert_true(facts_static.fatal is None)
  assert_true(facts_static.conflicts.length() > 0)
  assert_eq(
    r6_target_evidence_tag(
      ev.resolve_target_evidence(static_conflict, key, ProjectionRead),
    ),
    "absent",
  )
  let active_conflict = r6_prepare_struct_instance(ev, "{k:11,if true{k:5}}")
  assert_eq(
    r6_target_presence_tag(
      ev.resolve_target_presence_origin(active_conflict, key),
    ),
    "active_regular",
  )
  let facts_active = ev.collect_source_consistency(active_conflict)
  assert_true(facts_active.conflicts.length() > 0)
  match ev.resolve_target_evidence(active_conflict, key, ProjectionRead) {
    TargetEvidenceFailed(v) => {
      let f = r5_first_failure(ev, v)
      assert_eq(r5_cause_tag(f.cause), "constraint_conflict")
    }
    _ => fail("active target conflict must propagate a real failure")
  }
  let active_with_sibling = r6_prepare_struct_instance(
    ev, "{if true{k:11},q:1&2}",
  )
  let facts_sibling = ev.collect_source_consistency(active_with_sibling)
  assert_true(facts_sibling.conflicts.length() > 0)
  match ev.resolve_target_evidence(active_with_sibling, key, ProjectionRead) {
    TargetEvidencePresent(required) => assert_false(required)
    _ => fail("active target must stay present despite sibling conflict")
  }
  let active_with_read = r6_prepare_struct_instance(
    ev, "{k:11,if true{k:5},bad:{}.p}",
  )
  let facts_read = ev.collect_source_consistency(active_with_read)
  assert_true(facts_read.conflicts.length() > 0)
  assert_true(facts_read.deferred_reads.length() >= 0)
  match ev.resolve_target_evidence(active_with_read, key, ProjectionRead) {
    TargetEvidenceFailed(v) => {
      let f = r5_first_failure(ev, v)
      assert_eq(r5_cause_tag(f.cause), "constraint_conflict")
    }
    _ => fail("active target conflict must survive sibling read failure")
  }
  let static_with_sibling = r6_prepare_struct_instance(
    ev, "{k:11,if true{bad:5},bad:6}",
  )
  assert_eq(
    r6_target_presence_tag(
      ev.resolve_target_presence_origin(static_with_sibling, key),
    ),
    "static",
  )
  let facts_static_sib = ev.collect_source_consistency(static_with_sibling)
  assert_true(facts_static_sib.conflicts.length() > 0)
  assert_eq(
    r6_target_evidence_tag(
      ev.resolve_target_evidence(static_with_sibling, key, ProjectionRead),
    ),
    "absent",
  )
  let fatal_prep = r6_prepare_struct_instance(ev, "{k:11,if true{k:5},q:int+1}")
  let facts_fatal = ev.collect_source_consistency(fatal_prep)
  assert_true(facts_fatal.fatal is Some(_))
  match ev.resolve_target_evidence(fatal_prep, key, ProjectionRead) {
    TargetEvidenceFailed(v) => {
      let errs = collect_errors(v)
      assert_true(errs.length() > 0)
      let mut saw_global = false
      for e in errs {
        let f = ev.ensure_eval_failure(e)
        if failure_requires_global_rejection(f) {
          saw_global = true
          assert_eq(r5_cause_tag(f.cause), "invalid_operand")
        }
      }
      assert_true(saw_global)
    }
    _ => fail("global invalid operand must take fatal precedence")
  }
  r4_assert_absent_optional_src("z: {if true {let x={k:11,k:5}, a?: x.k}}\n")
  let active_v = eval_source(
    "z: {if true {let x={k:11,if true{k:5}}, a?: x.k}}\n",
  )
  assert_true(active_v.is_bottom())
  r3_r2_assert_z_a(
    eval_source("z: {if true {let x={if true{k:11},q:1&2}, a?: x.k}}\n"),
    11N,
    "r6 w3 active target with sibling conflict",
  )
  assert_true(
    eval_source("z: {if true {let x={k:11,if true{k:5},bad:{}.p}, a?: x.k}}\n").is_bottom(),
  )
  assert_eq(
    r6_target_evidence_tag(
      r6_resolve_target_outcome(ev, "{k:11,if false{k:5}}", "k"),
    ),
    "present",
  )
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r6 w4 binary operand evidence fidelity" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let f_bound_pre = r6_binary_failure_of_outcome(
    ev,
    r5_outcome(ev, "{v:int, t: v+int}"),
  )
  let e_bound_pre = r6_binary_evidence(f_bound_pre)
  assert_eq(r5_origin_tag(Some(e_bound_pre.lhs.origin)), "bound")
  assert_eq(r5_origin_tag(Some(e_bound_pre.rhs.origin)), "predeclared")
  assert_false(e_bound_pre.lhs.concrete)
  assert_false(e_bound_pre.rhs.concrete)
  assert_true(e_bound_pre.lhs.span is Some(_))
  assert_true(e_bound_pre.rhs.span is Some(_))
  assert_eq(r5_cause_tag(f_bound_pre.cause), "invalid_operand")
  assert_true(failure_requires_global_rejection(f_bound_pre))
  assert_eq(
    r6_disposition_tag(
      classify_binary_failure(e_bound_pre, f_bound_pre.errors[0]),
    ),
    "reject",
  )
  let ev2 = Evaluator::new_with_config(EvalConfig::default())
  let f_pre_bound = r6_binary_failure_of_outcome(
    ev2,
    r5_outcome(ev2, "{v:int, t: int+v}"),
  )
  let e_pre_bound = r6_binary_evidence(f_pre_bound)
  assert_eq(r5_origin_tag(Some(e_pre_bound.lhs.origin)), "predeclared")
  assert_eq(r5_origin_tag(Some(e_pre_bound.rhs.origin)), "bound")
  assert_true(failure_requires_global_rejection(f_pre_bound))
  assert_eq(
    r6_disposition_tag(
      classify_binary_failure(e_pre_bound, f_pre_bound.errors[0]),
    ),
    "reject",
  )
  assert_eq(r5_disposition_tag(ev, "{v:int, t: v+int}"), "reject")
  assert_eq(r5_disposition_tag(ev2, "{v:int, t: int+v}"), "reject")
  let ev3 = Evaluator::new_with_config(EvalConfig::default())
  let f_int1 = r6_binary_failure_of_outcome(ev3, r5_outcome(ev3, "int+1"))
  let e_int1 = r6_binary_evidence(f_int1)
  assert_eq(r5_origin_tag(Some(e_int1.lhs.origin)), "predeclared")
  assert_eq(r5_origin_tag(Some(e_int1.rhs.origin)), "concrete")
  assert_true(e_int1.rhs.concrete)
  assert_eq(r5_cause_tag(f_int1.cause), "invalid_operand")
  assert_eq(r5_origin_tag(f_int1.origin_operand), "predeclared")
  assert_true(failure_requires_global_rejection(f_int1))
  let ev4 = Evaluator::new_with_config(EvalConfig::default())
  let f_bound = r6_binary_failure_of_outcome(
    ev4,
    r5_outcome(ev4, "{p:int,q:p+1}"),
  )
  let e_pbound = r6_binary_evidence(f_bound)
  assert_eq(r5_origin_tag(Some(e_pbound.lhs.origin)), "bound")
  assert_eq(r5_origin_tag(Some(e_pbound.rhs.origin)), "concrete")
  assert_eq(r5_cause_tag(f_bound.cause), "nonconc_op")
  assert_eq(r5_origin_tag(f_bound.origin_operand), "bound")
  assert_false(failure_requires_global_rejection(f_bound))
  assert_eq(
    r6_disposition_tag(classify_binary_failure(e_pbound, f_bound.errors[0])),
    "nonconcrete",
  )
  let ev5 = Evaluator::new_with_config(EvalConfig::default())
  let f_concrete = r6_binary_failure_of_outcome(ev5, r5_outcome(ev5, "1+true"))
  let e_concrete = r6_binary_evidence(f_concrete)
  assert_true(e_concrete.lhs.concrete && e_concrete.rhs.concrete)
  assert_eq(r5_cause_tag(f_concrete.cause), "invalid_operand")
  assert_eq(r5_origin_tag(f_concrete.origin_operand), "concrete")
  assert_false(failure_requires_global_rejection(f_concrete))
  let pre : BinaryOperandEvidence = {
    origin: PredeclaredConstraint,
    concrete: false,
    span: None,
  }
  let bound : BinaryOperandEvidence = {
    origin: BoundConstraint("v"),
    concrete: false,
    span: None,
  }
  let derived : BinaryOperandEvidence = {
    origin: DerivedConstraint,
    concrete: false,
    span: None,
  }
  let pending : BinaryOperandEvidence = {
    origin: PendingOperand,
    concrete: false,
    span: None,
  }
  let existing : BinaryOperandEvidence = {
    origin: ConcreteOperand,
    concrete: false,
    span: None,
  }
  let concrete : BinaryOperandEvidence = {
    origin: ConcreteOperand,
    concrete: true,
    span: None,
  }
  assert_eq(
    r6_requirement_tag(classify_operand_requirement(Add, LeftOperand, pre)),
    "invalid",
  )
  assert_eq(
    r6_requirement_tag(classify_operand_requirement(Add, RightOperand, bound)),
    "bound",
  )
  assert_eq(
    r6_requirement_tag(classify_operand_requirement(Add, LeftOperand, derived)),
    "bound",
  )
  assert_eq(
    r6_requirement_tag(classify_operand_requirement(Add, LeftOperand, pending)),
    "waiting",
  )
  assert_eq(
    r6_requirement_tag(classify_operand_requirement(Add, LeftOperand, existing)),
    "existing",
  )
  assert_eq(
    r6_requirement_tag(classify_operand_requirement(Add, LeftOperand, concrete)),
    "satisfied",
  )
  let ev_reject : BinaryFailureEvidence = { op: Add, lhs: pre, rhs: bound, }
  assert_eq(
    r6_disposition_tag(
      classify_binary_failure(ev_reject, CueError::new(Incomplete, "x")),
    ),
    "reject",
  )
  let ev_wait : BinaryFailureEvidence = { op: Add, lhs: pending, rhs: bound, }
  assert_eq(
    r6_disposition_tag(
      classify_binary_failure(ev_wait, CueError::new(Incomplete, "x")),
    ),
    "waiting",
  )
  let ev_nonconc : BinaryFailureEvidence = {
    op: Add,
    lhs: bound,
    rhs: concrete,
  }
  assert_eq(
    r6_disposition_tag(
      classify_binary_failure(ev_nonconc, CueError::new(Incomplete, "x")),
    ),
    "nonconcrete",
  )
  let ev_ordinary : BinaryFailureEvidence = {
    op: Add,
    lhs: concrete,
    rhs: concrete,
  }
  assert_eq(
    r6_disposition_tag(
      classify_binary_failure(ev_ordinary, CueError::new(InvalidOp, "x")),
    ),
    "ordinary",
  )
  assert_eq(
    r6_disposition_tag(
      classify_binary_failure(ev_ordinary, CueError::new(ResourceLimit, "x")),
    ),
    "fatal",
  )
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r6 w5 binary evidence through containers and caches" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let f_list = r6_binary_failure_of_outcome(
    ev,
    r5_outcome(ev, "{v:int, t: [v+int]}"),
  )
  let e_list = r6_binary_evidence(f_list)
  assert_eq(r5_origin_tag(Some(e_list.lhs.origin)), "bound")
  assert_eq(r5_origin_tag(Some(e_list.rhs.origin)), "predeclared")
  assert_true(failure_requires_global_rejection(f_list))
  let f_nested = r6_binary_failure_of_outcome(
    ev,
    r5_outcome(ev, "{v:int, t: {u: int+v}}"),
  )
  let e_nested = r6_binary_evidence(f_nested)
  assert_eq(r5_origin_tag(Some(e_nested.lhs.origin)), "predeclared")
  assert_eq(r5_origin_tag(Some(e_nested.rhs.origin)), "bound")
  assert_true(failure_requires_global_rejection(f_nested))
  let f_deep_list = r6_binary_failure_of_outcome(
    ev,
    r5_outcome(ev, "{v:int, t: [[v+int]]}"),
  )
  let e_deep_list = r6_binary_evidence(f_deep_list)
  assert_eq(r5_origin_tag(Some(e_deep_list.lhs.origin)), "bound")
  assert_eq(r5_origin_tag(Some(e_deep_list.rhs.origin)), "predeclared")
  let prefix_err = ev.prefix_eval_failure_error(f_list.errors[0], "wrap")
  let prefix_failure = ev.ensure_eval_failure(prefix_err)
  let e_prefix = r6_binary_evidence(prefix_failure)
  assert_eq(r5_origin_tag(Some(e_prefix.lhs.origin)), "bound")
  assert_eq(r5_origin_tag(Some(e_prefix.rhs.origin)), "predeclared")
  assert_true(failure_requires_global_rejection(prefix_failure))
  let f_list_hot = r6_binary_failure_of_outcome(
    ev,
    r5_outcome(ev, "{v:int, t: [v+int]}"),
  )
  let e_list_hot = r6_binary_evidence(f_list_hot)
  assert_eq(r5_origin_tag(Some(e_list_hot.lhs.origin)), "bound")
  assert_eq(r5_origin_tag(Some(e_list_hot.rhs.origin)), "predeclared")
  let f_swapped = r6_binary_failure_of_outcome(
    ev,
    r5_outcome(ev, "{v:int, t: {u: int+v}}"),
  )
  let e_swapped = r6_binary_evidence(f_swapped)
  assert_eq(r5_origin_tag(Some(e_swapped.lhs.origin)), "predeclared")
  assert_eq(r5_origin_tag(Some(e_swapped.rhs.origin)), "bound")
  let re_list = ev.ensure_eval_failure(f_list.errors[0])
  let e_re_list = r6_binary_evidence(re_list)
  assert_eq(r5_origin_tag(Some(e_re_list.lhs.origin)), "bound")
  assert_eq(r5_origin_tag(Some(e_re_list.rhs.origin)), "predeclared")
  let re_swapped = ev.ensure_eval_failure(f_swapped.errors[0])
  let e_re_swapped = r6_binary_evidence(re_swapped)
  assert_eq(r5_origin_tag(Some(e_re_swapped.lhs.origin)), "predeclared")
  assert_eq(r5_origin_tag(Some(e_re_swapped.rhs.origin)), "bound")
  match r5_outcome(ev, "{p:int,q:p+1,p:2}") {
    EvalReady(Struct(_)) => ()
    _ => fail("valid supplemented struct must recover after failures")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
test "batch4a r6 w6 budget and failure recovery" {
  let low_steps = eval_source(
    "z: {if true {let x={k:11,if true{k:5}}, a?: x.k}}\n",
    limits={ ..EvalLimits::default(), max_eval_steps: 1, },
  )
  assert_true(low_steps.is_bottom())
  assert_true(collect_errors(low_steps).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth = eval_source(
    "z: {if true {let x={k:11,if true{k:5}}, a?: x.k}}\n",
    limits={ ..EvalLimits::default(), max_depth: 2, },
  )
  assert_true(low_depth.is_bottom())
  assert_true(collect_errors(low_depth).any(fn(e) { e.kind == ResourceLimit }))
  let low_branch = eval_source("z: {if true {let x=7\n a?: x|[3&4]}}\n", limits={
    ..EvalLimits::default(),
    max_disjunction_branches: 1,
  })
  assert_true(low_branch.is_bottom())
  assert_true(collect_errors(low_branch).any(fn(e) { e.kind == ResourceLimit }))
  let fatal_f2b = eval_source(
    "z: {if true {let n=31\n a?: n | {v:int, t: v+int}}}\n",
  )
  assert_true(fatal_f2b.is_bottom())
  assert_true(collect_errors(fatal_f2b).length() > 0)
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let bad = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x={k:11,if true{k:5}}, a?: x.k}}\n}\n",
  )
  assert_true(bad.is_bottom())
  assert_true(collect_errors(bad).length() > 0)
  let good = batch4a_eval_toplevel(
    ev, "u: {\n  z: {if true {let x={k:11,if false{k:5}}, a?: x.k}}\n}\n",
  )
  r4_assert_toplevel_a(good, 11N, "r6 w6 sibling recovery")
  let cyc_pid = match ev.alloc_plan(PList([])) {
    Ok(id) => id
    Err(_) => fail("r6 cycle plan alloc failed")
  }
  ev.plan_nodes[cyc_pid] = PListSources([cyc_pid])
  match ev.materialize_plan_outcome(cyc_pid) {
    PlanPending => ()
    _ => fail("r6 cyclic plan must stay pending")
  }
  match ev.materialize_plan_outcome(cyc_pid) {
    PlanPending => ()
    _ => fail("r6 pending must not be cached as final")
  }
  let trap_scope = b46_struct_scope(
    ev, "{\n z: {if true {let x={k:11,if true{k:5},bad:missingName}, a?: x.k}}\n}",
  )
  let trap_expr = @syntax.parse_expr("z").unwrap()
  let (trap_out, trapped) = ev.budget.with_matcher_fatal_trap(fn() {
    ev.eval_expr_in_scope(trap_scope, trap_expr)
  })
  let _ = trap_out
  assert_true(trapped.is_empty())
  assert_true(ev.budget.matcher_fatal_trap is None)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
fn b4b_u_xs_value(src : String) -> Value? raise {
  let r = eval_source(src)
  assert_false(r.is_bottom())
  let u = plan_test_field(r, "u").unwrap()
  plan_test_field(u, "xs")
}

///|
fn b4b_assert_list_ints(
  v : Value?,
  expected : Array[BigInt],
  src : String,
) -> Unit raise {
  match v {
    Some(List(l)) => {
      assert_true(l.tail is None)
      assert_eq(l.elems.length(), expected.length())
      for i, want in expected {
        match l.elems[i] {
          Int(got) => assert_eq(got, want)
          _ => fail("non-integer list element: " + src)
        }
      }
    }
    _ => fail("missing integer list value: " + src)
  }
}

///|
fn b4b_assert_u_xs_ints(src : String, expected : Array[BigInt]) -> Unit raise {
  b4b_assert_list_ints(b4b_u_xs_value(src), expected, src)
}

///|
fn b4b_assert_conflict(src : String) -> Unit raise {
  let r = eval_source(src)
  assert_true(r.is_bottom())
  assert_true(collect_errors(r).any(fn(e) { e.kind == ValueConflict }))
}

///|
fn b4b_classify_binding(
  ev : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  owner : ListOwnerContext,
) -> ListIterationBinding raise {
  match ev.classify_list_source_binding(scope, expr, owner) {
    Ok(v) => v
    Err(_) => fail("list binding classification failed")
  }
}

///|
test "batch4b w1 list owner identity and binding classification" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let sc1 = b46_struct_scope(ev, "{\n  xs: [1]\n}")
  let fg1 = find_field_group(sc1, Regular, "xs").unwrap()
  let owner1 = ev.make_list_owner_context(sc1, fg1, None)
  assert_true(same_list_owner(sc1, fg1, owner1))
  let sc2 = b46_struct_scope(ev, "{\n  xs: [2]\n}")
  let fg2 = find_field_group(sc2, Regular, "xs").unwrap()
  let owner2 = ev.make_list_owner_context(sc2, fg2, None)
  assert_false(same_list_owner(sc2, fg2, owner1))
  assert_true(list_owner_cache_tag(owner1) != list_owner_cache_tag(owner2))
  let child = ev.new_scope(Some(sc1))
  let child_decls = match @syntax.parse_expr("{\n  xs: [3]\n}").unwrap() {
    Struct(ds, _) => ds
    _ => fail("expected child struct")
  }
  let child_scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(child, child, child_decls, child_scoped, true, cursor)
  let child_fg = find_field_group(child, Regular, "xs").unwrap()
  assert_false(same_list_owner(child, child_fg, owner1))
  let ident_xs = @syntax.parse_expr("xs").unwrap()
  let paren_xs = @syntax.parse_expr("(xs)").unwrap()
  assert_true(
    b4b_classify_binding(ev, sc1, ident_xs, owner1) is ListIterationOwner,
  )
  assert_true(
    b4b_classify_binding(ev, sc1, paren_xs, owner1) is ListIterationOwner,
  )
  assert_true(
    b4b_classify_binding(ev, child, ident_xs, owner1) is ListIterationOther,
  )
  let let_alias = ev.new_scope(Some(sc1))
  let_alias.lets.push({
    name: "a",
    expr: ident_xs,
    decl_scope: sc1,
    state: Unstarted,
  })
  let ident_a = @syntax.parse_expr("a").unwrap()
  assert_true(
    b4b_classify_binding(ev, let_alias, ident_a, owner1) is ListIterationOwner,
  )
  let loop_scope = ev.new_scope(Some(sc1))
  loop_scope.element_terms.set("xs", 0)
  assert_true(
    b4b_classify_binding(ev, loop_scope, ident_xs, owner1) is ListIterationOther,
  )
  let shadow = ev.new_scope(Some(sc1))
  shadow.lets.push({
    name: "xs",
    expr: @syntax.parse_expr("[2]").unwrap(),
    decl_scope: sc1,
    state: Unstarted,
  })
  assert_true(
    b4b_classify_binding(ev, shadow, ident_xs, owner1) is ListIterationOther,
  )
  let pkg_scope = ev.new_scope(None)
  pkg_scope.owner_pkg_id = 7
  let pkg_fg : FieldGroup = {
    name: "_xs",
    kind: Hidden,
    constraint: Normal,
    entries: [],
    state: Unstarted,
    plan_ctx_id: 0,
    plan_slot_idx: -1,
  }
  let pkg_owner = ev.make_list_owner_context(pkg_scope, pkg_fg, None)
  let other_pkg_scope = ev.new_scope(None)
  other_pkg_scope.owner_pkg_id = 8
  let other_pkg_fg : FieldGroup = {
    name: "_xs",
    kind: Hidden,
    constraint: Normal,
    entries: [],
    state: Unstarted,
    plan_ctx_id: 0,
    plan_slot_idx: -1,
  }
  let other_pkg_owner = ev.make_list_owner_context(
    other_pkg_scope,
    other_pkg_fg,
    None,
  )
  assert_true(pkg_owner.key.owner_pkg == 7)
  assert_true(other_pkg_owner.key.owner_pkg == 8)
  assert_false(same_list_owner(other_pkg_scope, other_pkg_fg, pkg_owner))
  let inst_owner = { ..owner1, instance_id: owner1.instance_id + 1, }
  assert_true(list_owner_cache_tag(inst_owner) != list_owner_cache_tag(owner1))
  let view_owner = { ..owner1, view_generation: owner1.view_generation + 1, }
  assert_true(list_owner_cache_tag(view_owner) != list_owner_cache_tag(owner1))
  let sel_owner = {
    ..owner1,
    selection_identity: owner1.selection_identity + "/alt",
  }
  assert_true(list_owner_cache_tag(sel_owner) != list_owner_cache_tag(owner1))
  let hb = ev.push_field_host_frame(sc1, fg1)
  let host_owner = ev.make_list_owner_context(sc1, fg1, Some(hb))
  ignore(ev.host_frames.pop())
  assert_true(list_owner_cache_tag(host_owner) != list_owner_cache_tag(owner1))
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.effective_list_building.is_empty())
}

///|
test "batch4b w2 independent basis keeps original position plans" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = b46_struct_scope(ev, "{\n  xs?: [1]\n  xs: [for x in xs {x}]\n}")
  let fg = find_field_group(scope, Regular, "xs").unwrap()
  assert_true(fg.constraint == Normal)
  let owner = ev.make_list_owner_context(scope, fg, None)
  let indep_id = match
    ev.plan_or_expr(scope, @syntax.parse_expr("[1]").unwrap(), Map([])) {
    Ok(id) => id
    Err(_) => fail("plan independent list failed")
  }
  let elem_pid = match ev.plan_nodes[indep_id] {
    PList(ids) => {
      assert_eq(ids.length(), 1)
      ids[0]
    }
    _ => fail("independent plan must be PList")
  }
  match ev.prepare_independent_list_basis([indep_id]) {
    ListIndependentReady(shape) => {
      assert_eq(shape.positions.length(), 1)
      assert_eq(shape.positions[0], elem_pid)
      assert_true(shape.tails.is_empty())
      assert_false(shape.open_list)
    }
    _ => fail("independent basis must keep raw positions")
  }
  let tpl_id = match
    ev.plan_or_expr(
      scope,
      @syntax.parse_expr("[for x in xs {x}]").unwrap(),
      Map([]),
    ) {
    Ok(id) => id
    Err(_) => fail("plan template failed")
  }
  match ev.classify_list_term_role(tpl_id, owner, 0) {
    Ok(DirectSelfTemplate) => ()
    _ => fail("template source must classify as direct self")
  }
  match ev.classify_list_term_role(indep_id, owner, 0) {
    Ok(IndependentSource) => ()
    _ => fail("literal list source must classify as independent")
  }
  let combined = match ev.combine_plan_ids([indep_id, tpl_id]) {
    Ok(id) => id
    Err(_) => fail("combine list plans failed")
  }
  match
    ev.resolve_effective_list(
      combined,
      demand=EffectiveListDemandFinalValue,
      owner=Some(owner),
    ) {
    EffectiveListReady(shape) => {
      assert_eq(shape.positions.length(), 1)
      match ev.plan_nodes[indep_id] {
        PList(ids) => assert_eq(ids[0], elem_pid)
        _ => fail("independent plan changed shape")
      }
      match ev.materialize_plan_outcome(shape.positions[0]) {
        PlanReady(v, _) => assert_eq(v, Int(1N))
        PlanPending => fail("position plan stayed pending")
      }
    }
    _ => fail("expected ready owned list outcome")
  }
  match
    ev.resolve_effective_list(
      combined,
      demand=EffectiveListDemandFinalValue,
      owner=Some(owner),
    ) {
    EffectiveListReady(shape) => assert_eq(shape.positions.length(), 1)
    _ => fail("repeated owned list resolution failed")
  }
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.effective_list_building.is_empty())
}

///|
test "batch4b w3 declaration order independence" {
  let ok_cases : Array[(Array[String], Array[BigInt])] = [
    (
      [
        "u: {\n  xs?: [1]\n  xs: [for x in xs {x}]\n}\n", "u: {\n  xs: [for x in xs {x}]\n  xs?: [1]\n}\n",
      ],
      [1N],
    ),
    (
      [
        "u: {\n  xs: [1,2]\n  xs?: [for x in xs {x}]\n}\n", "u: {\n  xs?: [for x in xs {x}]\n  xs: [1,2]\n}\n",
      ],
      [1N, 2N],
    ),
    (
      [
        "u: {\n  xs: [1]\n  xs: [for x in xs {x}]\n}\n", "u: {\n  xs: [for x in xs {x}]\n  xs: [1]\n}\n",
      ],
      [1N],
    ),
    (
      [
        "u: {\n  xs?: [1,...int]\n  xs: [for x in xs {x}]\n}\n", "u: {\n  xs: [for x in xs {x}]\n  xs?: [1,...int]\n}\n",
      ],
      [1N],
    ),
    (
      [
        "u: {\n  xs: [1]\n  xs: [for x in xs {x}]\n  xs: [for x in xs {x}]\n}\n",
        "u: {\n  xs: [for x in xs {x}]\n  xs: [for x in xs {x}]\n  xs: [1]\n}\n",
      ],
      [1N],
    ),
  ]
  for pair in ok_cases {
    let (srcs, expected) = pair
    for src in srcs {
      b4b_assert_u_xs_ints(src, expected)
    }
    assert_eq(b4b_u_xs_value(srcs[0]), b4b_u_xs_value(srcs[1]))
  }
  let bad_srcs = [
    "u: {\n  xs: [1]\n  xs: [2]\n  xs: [for x in xs {x}]\n}\n", "u: {\n  xs: [for x in xs {x}]\n  xs: [1]\n  xs: [2]\n}\n",
  ]
  for src in bad_srcs {
    b4b_assert_conflict(src)
  }
}

///|
test "batch4b w4 optional activation and constraint retention" {
  let only = eval_source("u: {\n  xs?: [1]\n  xs?: [for x in xs {x}]\n}\n")
  assert_false(only.is_bottom())
  r3_r2_assert_absent_optional(plan_test_field(only, "u").unwrap(), "xs")
  let only_r = eval_source("u: {\n  xs?: [for x in xs {x}]\n  xs?: [1]\n}\n")
  assert_false(only_r.is_bottom())
  r3_r2_assert_absent_optional(plan_test_field(only_r, "u").unwrap(), "xs")
  b4b_assert_u_xs_ints("u: {\n  xs?: [1]\n  xs: [for x in xs {x}]\n}\n", [1N])
  b4b_assert_u_xs_ints("u: {\n  xs: [for x in xs {x}]\n  xs?: [1]\n}\n", [1N])
  b4b_assert_u_xs_ints("u: {\n  xs: [1]\n  xs?: [for x in xs {x}]\n}\n", [1N])
  b4b_assert_u_xs_ints("u: {\n  xs?: [for x in xs {x}]\n  xs: [1]\n}\n", [1N])
  b4b_assert_u_xs_ints(
    "u: {\n  xs?: [for x in xs {x}]\n} & {\n  xs: [1,2]\n}\n",
    [1N, 2N],
  )
  b4b_assert_u_xs_ints(
    "u: {\n  xs?: [1,2]\n} & {\n  xs: [for x in xs {x}]\n}\n",
    [1N, 2N],
  )
  b4b_assert_u_xs_ints(
    "u: {\n  base: [1,2]\n  xs?: base\n  xs: [for x in xs {x}]\n}\n",
    [1N, 2N],
  )
  b4b_assert_u_xs_ints(
    "u: {\n  base: [1,2]\n  xs: base\n  xs: [for x in xs {x}]\n}\n",
    [1N, 2N],
  )
  b4b_assert_u_xs_ints(
    "u: {\n  xs?: and([[1]])\n  xs: [for x in xs {x}]\n}\n",
    [1N],
  )
  b4b_assert_u_xs_ints("u: {\n  xs?: or([[1]])\n  xs: [for x in xs {x}]\n}\n", [
    1N,
  ])
}

///|
test "batch4b w5 comprehension bodies execute against basis" {
  b4b_assert_u_xs_ints("u: {\n  xs?: [1]\n  xs: [for x in xs {x}]\n}\n", [1N])
  b4b_assert_u_xs_ints(
    "u: {\n  xs?: [1,2]\n  xs: [for x in xs {x & int}]\n}\n",
    [1N, 2N],
  )
  b4b_assert_u_xs_ints("u: {\n  xs?: [1]\n  xs: [for i, x in xs {x+i}]\n}\n", [
    1N,
  ])
  let add = eval_source("u: {\n  xs?: [1]\n  xs: [for x in xs {x+1}]\n}\n")
  assert_true(add.is_bottom())
  assert_true(
    collect_errors(add).any(fn(e) {
      e.kind == ValueConflict && e.path == ["u", "xs", "0"]
    }),
  )
  let idx = eval_source("u: {\n  xs?: [1,2]\n  xs: [for i, x in xs {x+i}]\n}\n")
  assert_true(idx.is_bottom())
  assert_true(
    collect_errors(idx).any(fn(e) {
      e.kind == ValueConflict && e.path == ["u", "xs", "1"]
    }),
  )
  let filter = eval_source(
    "u: {\n  xs?: [1]\n  xs: [for x in xs if x > 1 {x}]\n}\n",
  )
  assert_true(filter.is_bottom())
  assert_true(collect_errors(filter).any(fn(e) { e.kind == ValueConflict }))
  let pure = eval_source("xs: [for x in xs {x+1}]\n")
  assert_false(pure.is_bottom())
  assert_eq(plan_test_field(pure, "xs"), Some(List({ elems: [], tail: None, })))
}

///|
test "batch4b w6 original element plans stay live through struct elements" {
  let r = eval_source(
    "u: {\n  xs?: [{x: *1 | int, y: x + 2}]\n  xs: [for p in xs {p}]\n}\n",
  )
  assert_false(r.is_bottom())
  let xs = plan_test_field(plan_test_field(r, "u").unwrap(), "xs").unwrap()
  match xs {
    List(l) => {
      assert_eq(l.elems.length(), 1)
      let elem = l.elems[0]
      assert_eq(plan_test_field(elem, "x"), Some(Int(1N)))
      assert_eq(plan_test_field(elem, "y"), Some(Int(3N)))
    }
    _ => fail("expected struct element list")
  }
  let ext = eval_source(
    "u: {\n  xs?: [{x: *1 | int, y: x + 2}]\n  xs: [for p in xs {p}]\n} & {\n  xs: [{x: 7}]\n}\n",
  )
  assert_false(ext.is_bottom())
  let exts = plan_test_field(plan_test_field(ext, "u").unwrap(), "xs").unwrap()
  match exts {
    List(l) => {
      assert_eq(l.elems.length(), 1)
      let elem = l.elems[0]
      assert_eq(plan_test_field(elem, "x"), Some(Int(7N)))
      assert_eq(plan_test_field(elem, "y"), Some(Int(9N)))
    }
    _ => fail("expected external struct element list")
  }
  let conflict = eval_source(
    "u: {\n  xs?: [{x: *1 | int, y: x + 2}]\n  xs: [for p in xs {p}]\n} & {\n  xs: [{x: 7, y: 8}]\n}\n",
  )
  assert_true(conflict.is_bottom())
  assert_true(collect_errors(conflict).any(fn(e) { e.kind == ValueConflict }))
}

///|
test "batch4b w7 instance and cache isolation" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let src = "u: {\n  #D: {\n    xs?: [for x in xs {x}]\n  }\n  a: #D & {xs: [1]}\n  b: #D & {xs: [2,3]}\n}\n"
  let first = batch4a_eval_toplevel(ev, src)
  let a = plan_test_field(first, "a").unwrap()
  let b = plan_test_field(first, "b").unwrap()
  b4b_assert_list_ints(plan_test_field(a, "xs"), [1N], "instance a first")
  b4b_assert_list_ints(plan_test_field(b, "xs"), [2N, 3N], "instance b first")
  let second = batch4a_eval_toplevel(ev, src)
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(second, "a").unwrap(), "xs"),
    [1N],
    "instance a hot",
  )
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(second, "b").unwrap(), "xs"),
    [2N, 3N],
    "instance b hot",
  )
  let swapped = "u: {\n  #D: {\n    xs?: [for x in xs {x}]\n  }\n  b: #D & {xs: [2,3]}\n  a: #D & {xs: [1]}\n}\n"
  let s = batch4a_eval_toplevel(ev, swapped)
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(s, "a").unwrap(), "xs"),
    [1N],
    "instance a swapped",
  )
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(s, "b").unwrap(), "xs"),
    [2N, 3N],
    "instance b swapped",
  )
  let c1 = batch4a_eval_toplevel(
    ev, "u: {\n  xs?: *[1] | [2]\n  xs: [for x in xs {x}]\n}\n",
  )
  b4b_assert_list_ints(plan_test_field(c1, "xs"), [1N], "choice first")
  let c2 = batch4a_eval_toplevel(
    ev, "u: {\n  xs?: *[3] | [4]\n  xs: [for x in xs {x}]\n}\n",
  )
  b4b_assert_list_ints(plan_test_field(c2, "xs"), [3N], "choice second")
  let c3 = batch4a_eval_toplevel(
    ev, "u: {\n  xs?: [4] | *[3]\n  xs: [for x in xs {x}]\n}\n",
  )
  b4b_assert_list_ints(plan_test_field(c3, "xs"), [3N], "choice swapped")
  assert_true(ev.effective_list_building.is_empty())
}

///|
test "batch4b w8 budget cycle and failure recovery" {
  let src = "u: {\n  xs?: [1]\n  xs: [for x in xs {x}]\n}\n"
  let low_steps = eval_source(src, limits={
    ..EvalLimits::default(),
    max_eval_steps: 1,
  })
  assert_true(low_steps.is_bottom())
  assert_true(collect_errors(low_steps).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth = eval_source(src, limits={
    ..EvalLimits::default(),
    max_depth: 2,
  })
  assert_true(low_depth.is_bottom())
  assert_true(collect_errors(low_depth).any(fn(e) { e.kind == ResourceLimit }))
  let low_branch = eval_source(
    "u: {\n  xs?: *[1] | [2]\n  xs: [for x in xs {x}]\n}\n",
    limits={ ..EvalLimits::default(), max_disjunction_branches: 1, },
  )
  assert_true(low_branch.is_bottom())
  assert_true(collect_errors(low_branch).any(fn(e) { e.kind == ResourceLimit }))
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let bad = batch4a_eval_toplevel(
    ev, "u: {\n  xs?: [1]\n  xs: [for x in xs {x+1}]\n}\n",
  )
  assert_true(bad.is_bottom())
  assert_true(collect_errors(bad).any(fn(e) { e.kind == ValueConflict }))
  assert_eq(ev.effective_list_building.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
  let good = batch4a_eval_toplevel(
    ev, "u: {\n  xs?: [1,2]\n  xs: [for x in xs {x}]\n}\n",
  )
  assert_false(good.is_bottom())
  b4b_assert_list_ints(plan_test_field(good, "xs"), [1N, 2N], "sibling")
  let cyc = match ev.alloc_plan(PList([])) {
    Ok(id) => id
    Err(_) => fail("cycle plan allocation failed")
  }
  ev.plan_nodes[cyc] = PListSources([cyc])
  match ev.materialize_plan_outcome(cyc) {
    PlanPending => ()
    _ => fail("cyclic list plan must remain pending")
  }
  match ev.materialize_plan_outcome(cyc) {
    PlanPending => ()
    _ => fail("pending list plan must not be cached")
  }
  let pure = eval_source("xs: [for x in xs {x}]\n")
  assert_eq(plan_test_field(pure, "xs"), Some(List({ elems: [], tail: None, })))
  let pos = eval_source("u: {\n  xs: [for i in [1] {xs[0]}] & [2]\n}\n")
  assert_false(pos.is_bottom())
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(pos, "u").unwrap(), "xs"),
    [2N],
    "position cycle",
  )
  let mutual = eval_source("x: [for v in y {v}]\ny: [for v in x {v}]\n")
  assert_true(mutual.is_bottom())
  assert_true(collect_errors(mutual).any(fn(e) { e.kind == CycleError }))
  let sel_self = eval_source("x: [for v in x.other {v}]\n")
  assert_true(sel_self.is_bottom())
  assert_true(collect_errors(sel_self).any(fn(e) { e.kind == CycleError }))
  let prefix = eval_source("xs: [1, for x in xs {x}]\n")
  assert_true(prefix.is_bottom())
  assert_true(collect_errors(prefix).any(fn(e) { e.kind == CycleError }))
  let suffix = eval_source("xs: [for x in xs {x}, 1]\n")
  assert_true(suffix.is_bottom())
  assert_true(collect_errors(suffix).any(fn(e) { e.kind == CycleError }))
  let nested = eval_source("u: {\n  xs: [[for y in xs {y}]]\n}\n")
  assert_true(nested.is_bottom())
  assert_true(collect_errors(nested).any(fn(e) { e.kind == CycleError }))
  let box = eval_source(
    "u: {\n  box: {\n    xs?: [1]\n    xs: [for x in xs {x}]\n  }\n}\n",
  )
  assert_false(box.is_bottom())
  let bu = plan_test_field(box, "u").unwrap()
  let boxv = plan_test_field(bu, "box").unwrap()
  b4b_assert_list_ints(plan_test_field(boxv, "xs"), [1N], "box xs")
  assert_eq(ev.effective_list_building.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
fn b4b_plan_expr_id(ev : Evaluator, scope : Scope, src : String) -> Int32 raise {
  match ev.plan_or_expr(scope, @syntax.parse_expr(src).unwrap(), Map([])) {
    Ok(pid) => pid
    Err(_) => fail("plan expr failed: " + src)
  }
}

///|
fn b4b_independent_shape(
  ev : Evaluator,
  scope : Scope,
  src : String,
) -> PreparedList raise {
  let pid = b4b_plan_expr_id(ev, scope, src)
  match ev.prepare_independent_list_basis([pid]) {
    ListIndependentReady(shape) => shape
    _ => fail("expected independent ready shape: " + src)
  }
}

///|
fn b4b_iteration_snapshot(
  ev : Evaluator,
  state : ListExpansionState,
) -> ListIterationSnapshot raise {
  match ev.build_supported_iteration_snapshot(state) {
    ListSnapshotReady(snapshot) => snapshot
    ListSnapshotFailed(_) => fail("expected ready iteration snapshot")
  }
}

///|
fn b4b_assert_xs_ints(src : String, expected : Array[BigInt]) -> Unit raise {
  let r = eval_source(src)
  assert_false(r.is_bottom())
  b4b_assert_list_ints(plan_test_field(r, "xs"), expected, src)
}

///|
test "batch4b r2 w9 position support sources" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = b46_struct_scope(ev, "{\n  xs: [1]\n}")
  let p1 = b4b_plan_expr_id(ev, scope, "1")
  let none_support : ListPositionSupport = {
    independent: None,
    grounded_prefix: [p1],
  }
  assert_eq(supported_position_count(none_support), 1)
  let shape2 = b4b_independent_shape(ev, scope, "[1,2]")
  let original_positions = shape2.positions.copy()
  let support2 : ListPositionSupport = {
    independent: Some(shape2),
    grounded_prefix: [p1],
  }
  assert_eq(supported_position_count(support2), 2)
  assert_eq(shape2.positions.length(), original_positions.length())
  for i, pid in original_positions {
    assert_eq(shape2.positions[i], pid)
  }
  let shape_open : PreparedList = b4b_independent_shape(ev, scope, "[...int]")
  let support_open : ListPositionSupport = {
    independent: Some(shape_open),
    grounded_prefix: [p1],
  }
  assert_eq(supported_position_count(support_open), 1)
  let shape_open1 = b4b_independent_shape(ev, scope, "[1,...int]")
  let support_open1 : ListPositionSupport = {
    independent: Some(shape_open1),
    grounded_prefix: [p1],
  }
  assert_eq(supported_position_count(support_open1), 1)
  let state : ListExpansionState = {
    support: Some(none_support),
    terms: [],
    self_iteration_seen: false,
    first_self_output_index: None,
    is_default: false,
  }
  let snap = b4b_iteration_snapshot(ev, state)
  assert_eq(snap.supported_count, 1)
  assert_eq(snap.positions.length(), 1)
  assert_false(snap.open_list)
  assert_true(snap.tails.is_empty())
  let open_state : ListExpansionState = {
    support: Some(support_open),
    terms: [],
    self_iteration_seen: false,
    first_self_output_index: None,
    is_default: false,
  }
  let open_snap = b4b_iteration_snapshot(ev, open_state)
  assert_eq(open_snap.supported_count, 1)
  assert_true(open_snap.open_list)
  assert_eq(open_snap.tails.length(), 1)
  assert_eq(ev.budget.current_depth(), 0)
}

///|
test "batch4b r2 w10 prefix snapshot unifies constraints" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = b46_struct_scope(ev, "{\n  xs: [1]\n}")
  let p1 = b4b_plan_expr_id(ev, scope, "1")
  let shape = b4b_independent_shape(ev, scope, "[int,2]")
  let second_pid = shape.positions[1]
  let support : ListPositionSupport = {
    independent: Some(shape),
    grounded_prefix: [p1],
  }
  let state : ListExpansionState = {
    support: Some(support),
    terms: [],
    self_iteration_seen: false,
    first_self_output_index: None,
    is_default: false,
  }
  let snap = b4b_iteration_snapshot(ev, state)
  assert_eq(snap.supported_count, 2)
  assert_eq(snap.positions.length(), 2)
  match ev.materialize_plan_outcome(snap.positions[0]) {
    PlanReady(v, _) => assert_eq(v, Int(1N))
    PlanPending => fail("first unified position stayed pending")
  }
  assert_eq(snap.positions[1], second_pid)
  assert_eq(shape.positions[1], second_pid)
  let ok = eval_source("xs: [1, for x in xs if x == 1 {2}] & [int,2]\n")
  assert_false(ok.is_bottom())
  match plan_test_field(ok, "xs") {
    Some(List(l)) => {
      assert_eq(l.elems.length(), 2)
      assert_eq(l.elems[0], Int(1N))
      assert_eq(l.elems[1], Int(2N))
    }
    _ => fail("expected [1,2]")
  }
  let conflict = eval_source("xs: [1, for x in xs if x == 1 {2}] & [1,3]\n")
  assert_true(conflict.is_bottom())
  assert_true(
    collect_errors(conflict).any(fn(e) {
      e.kind == ValueConflict && e.path == ["xs", "1"]
    }),
  )
  assert_eq(ev.budget.current_depth(), 0)
}

///|
test "batch4b r2 w11 zero output and owner consumption" {
  b4b_assert_xs_ints("xs: [1, for x in xs if false {x}]\n", [1N])
  b4b_assert_xs_ints("xs: [for y in [1] if false for x in xs {x}, 1]\n", [1N])
  b4b_assert_xs_ints("xs: [for x in xs if false {x}, 1] & [1]\n", [1N])
  let consumed = eval_source("xs: [for x in xs if false {x}, 1]\n")
  assert_true(consumed.is_bottom())
  assert_true(
    collect_errors(consumed).any(fn(e) {
      e.kind == CycleError && e.message.contains("index 0")
    }),
  )
  let no_basis = eval_source("xs: [1, for x in xs if false {x}, 2]\n")
  assert_true(no_basis.is_bottom())
  assert_true(
    collect_errors(no_basis).any(fn(e) {
      e.kind == CycleError && e.message.contains("index 1")
    }),
  )
}

///|
test "batch4b r2 w12 output position admission" {
  b4b_assert_xs_ints("xs: [1, for x in xs if x == 1 {2}] & [1,2]\n", [1N, 2N])
  b4b_assert_xs_ints("xs: [1, 2, for x in xs if x > 2 {x}] & [1,2]\n", [1N, 2N])
  b4b_assert_xs_ints("xs: [1, for x in xs if false {x}, 2] & [1,2]\n", [1N, 2N])
  let first_unsupported = eval_source("xs: [1, for x in xs if x == 1 {2}]\n")
  assert_true(first_unsupported.is_bottom())
  assert_true(
    collect_errors(first_unsupported).any(fn(e) {
      e.kind == CycleError && e.message.contains("index 1")
    }),
  )
  let shifted = eval_source("xs: [for x in xs if true {x}, 1] & [1,...int]\n")
  assert_true(shifted.is_bottom())
  assert_true(
    collect_errors(shifted).any(fn(e) {
      e.kind == CycleError && e.message.contains("index 1")
    }),
  )
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = b46_struct_scope(ev, "{\n  xs: [1]\n}")
  let p1 = b4b_plan_expr_id(ev, scope, "1")
  let support : ListPositionSupport = {
    independent: None,
    grounded_prefix: [p1],
  }
  let state : ListExpansionState = {
    support: Some(support),
    terms: [p1],
    self_iteration_seen: true,
    first_self_output_index: None,
    is_default: false,
  }
  assert_eq(supported_position_count(support), 1)
  match ev.append_supported_list_term(state, p1) {
    Err(v) =>
      assert_true(
        collect_errors(v).any(fn(e) {
          e.kind == CycleError && e.message.contains("index 1")
        }),
      )
    Ok(_) => fail("unsupported dependent output must be rejected")
  }
  assert_eq(state.terms.length(), 1)
  assert_eq(ev.budget.current_depth(), 0)
}

///|
test "batch4b r2 w13 choice instance cache isolation" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = b46_struct_scope(ev, "{\n  xs: [1]\n}")
  let p1 = b4b_plan_expr_id(ev, scope, "1")
  let p2 = b4b_plan_expr_id(ev, scope, "2")
  let base : ListExpansionState = {
    support: Some({ independent: None, grounded_prefix: [], }),
    terms: [],
    self_iteration_seen: false,
    first_self_output_index: None,
    is_default: false,
  }
  let s1 = match ev.append_supported_list_term(base, p1) {
    Ok(s) => s
    Err(_) => fail("append p1 failed")
  }
  let s2 = match ev.append_supported_list_term(base, p2) {
    Ok(s) => s
    Err(_) => fail("append p2 failed")
  }
  assert_eq(base.terms.length(), 0)
  assert_eq(s1.terms.length(), 1)
  assert_eq(s2.terms.length(), 1)
  assert_eq(s1.terms[0], p1)
  assert_eq(s2.terms[0], p2)
  b4b_assert_u_xs_ints(
    "u: {\n  xs?: *[1,2] | [9]\n  xs: [1, for x in xs if x == 1 {2}]\n}\n",
    [1N, 2N],
  )
  b4b_assert_u_xs_ints(
    "u: {\n  xs?: [1] | [2]\n  xs: [1, for x in xs if false {x}]\n}\n",
    [1N],
  )
  let src =
    #|u: {
    #|  #D: {
    #|    xs?: [1, for x in xs if x > 1 {x}]
    #|  }
    #|  a: #D & {xs: [1]}
    #|  b: #D & {xs: [1,2]}
    #|}
  let first = batch4a_eval_toplevel(ev, src)
  assert_false(first.is_bottom())
  let u1 = first
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(u1, "a").unwrap(), "xs"),
    [1N],
    "r2 instance a first",
  )
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(u1, "b").unwrap(), "xs"),
    [1N, 2N],
    "r2 instance b first",
  )
  let second = batch4a_eval_toplevel(ev, src)
  let u2 = second
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(u2, "a").unwrap(), "xs"),
    [1N],
    "r2 instance a hot",
  )
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(u2, "b").unwrap(), "xs"),
    [1N, 2N],
    "r2 instance b hot",
  )
  let swapped =
    #|u: {
    #|  #D: {
    #|    xs?: [1, for x in xs if x > 1 {x}]
    #|  }
    #|  b: #D & {xs: [1,2]}
    #|  a: #D & {xs: [1]}
    #|}
  let s = batch4a_eval_toplevel(ev, swapped)
  let us = s
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(us, "a").unwrap(), "xs"),
    [1N],
    "r2 instance a swapped",
  )
  b4b_assert_list_ints(
    plan_test_field(plan_test_field(us, "b").unwrap(), "xs"),
    [1N, 2N],
    "r2 instance b swapped",
  )
  assert_eq(ev.effective_list_building.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
}

///|
test "batch4b r2 w14 budget and failure recovery" {
  let src = "u: {\n  xs?: [1]\n  xs: [1, for x in xs if x > 1 {x}]\n}\n"
  let low_steps = eval_source(src, limits={
    ..EvalLimits::default(),
    max_eval_steps: 1,
  })
  assert_true(low_steps.is_bottom())
  assert_true(collect_errors(low_steps).any(fn(e) { e.kind == ResourceLimit }))
  let low_depth = eval_source(src, limits={
    ..EvalLimits::default(),
    max_depth: 2,
  })
  assert_true(low_depth.is_bottom())
  assert_true(collect_errors(low_depth).any(fn(e) { e.kind == ResourceLimit }))
  let low_branch = eval_source(
    "u: {\n  xs?: *[1] | [2]\n  xs: [1, for x in xs if false {x}]\n}\n",
    limits={ ..EvalLimits::default(), max_disjunction_branches: 1, },
  )
  assert_true(low_branch.is_bottom())
  assert_true(collect_errors(low_branch).any(fn(e) { e.kind == ResourceLimit }))
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let bad = batch4a_eval_toplevel(
    ev, "u: {\n  xs: [1, for x in xs if x == 1 {2}] & [1,3]\n}\n",
  )
  assert_true(bad.is_bottom())
  assert_true(
    collect_errors(bad).any(fn(e) {
      e.kind == ValueConflict && e.path == ["xs", "1"]
    }),
  )
  assert_eq(ev.effective_list_building.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
  assert_true(ev.budget.matcher_fatal_trap is None)
  let good = batch4a_eval_toplevel(
    ev, "u: {\n  xs?: [1]\n  xs: [1, for x in xs if x > 1 {x}]\n}\n",
  )
  assert_false(good.is_bottom())
  b4b_assert_list_ints(plan_test_field(good, "xs"), [1N], "r2 sibling recovery")
  assert_eq(ev.effective_list_building.length(), 0)
  assert_eq(ev.budget.current_depth(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
}

///|
fn b4c_parse_struct_decls(src : String) -> Array[@syntax.Decl] raise {
  match @syntax.parse_expr(src).unwrap() {
    Struct(decls, _) => decls
    _ => fail("expected struct expression: " + src)
  }
}

///|
fn b4c_static_check_decls(
  decls : Array[@syntax.Decl],
  prefix : Array[String],
) -> (StaticCheckCtx, StaticEnv) {
  let ctx = StaticCheckCtx::new(EvalBudget::new(EvalLimits::default()))
  let (frame, primary_ids) = collect_static_frame_bindings(
    ctx,
    None,
    decls,
    prefix,
    [],
  )
  static_check_registered_decls(ctx, frame, decls, prefix, primary_ids)
  finalize_static_frame(ctx, frame)
  (ctx, frame)
}

///|
fn b4c_decl_let_ids(ctx : StaticCheckCtx, name : String) -> Array[Int32] {
  let out : Array[Int32] = []
  for i, rec in ctx.bindings {
    if rec.name == name {
      match rec.kind {
        DeclLet => out.push(i)
        _ => ()
      }
    }
  }
  out
}

///|
test "batch4c n34 w1 lexical declaration identity" {
  let decls = b4c_parse_struct_decls(
    "{\n  let x = 1\n  child: {\n    let x = 2\n    a: x\n  }\n}\n",
  )
  let (ctx, _) = b4c_static_check_decls(decls, ["u"])
  let xs = b4c_decl_let_ids(ctx, "x")
  assert_eq(xs.length(), 2)
  assert_true(xs[0] != xs[1])
  assert_false(ctx.usages[xs[0]].referenced)
  assert_true(ctx.usages[xs[1]].referenced)
  assert_eq(ctx.errors.length(), 1)
  assert_true(
    ctx.errors[0].message.contains("unreferenced alias or let clause x"),
  )
  assert_eq(ctx.errors[0].path, ["u"])
  let outer = b4c_parse_struct_decls(
    "{\n  let x = 1\n  child: {\n    a: x\n  }\n}\n",
  )
  let (ctx_outer, _) = b4c_static_check_decls(outer, ["u"])
  let outer_x = b4c_decl_let_ids(ctx_outer, "x")
  assert_eq(outer_x.length(), 1)
  assert_true(ctx_outer.usages[outer_x[0]].referenced)
  assert_true(ctx_outer.errors.is_empty())
  let siblings = b4c_parse_struct_decls(
    "{\n  a: {\n    let x = 1\n    y: x\n  }\n  b: {\n    let x = 2\n    z: 3\n  }\n}\n",
  )
  let (ctx_sib, _) = b4c_static_check_decls(siblings, [])
  let sib_x = b4c_decl_let_ids(ctx_sib, "x")
  assert_eq(sib_x.length(), 2)
  assert_true(sib_x[0] != sib_x[1])
  let mut ref_count = 0
  for id in sib_x {
    if ctx_sib.usages[id].referenced {
      ref_count += 1
    }
  }
  assert_eq(ref_count, 1)
  assert_eq(ctx_sib.errors.length(), 1)
  assert_eq(ctx_sib.errors[0].path, ["b"])
  assert_true(
    ctx_sib.errors[0].message.contains("unreferenced alias or let clause x"),
  )
}

///|
test "batch4c n34 w2 pure query and reference registration" {
  let decls = b4c_parse_struct_decls("{\n  let x = 1\n  a: 1\n}\n")
  let ctx = StaticCheckCtx::new(EvalBudget::new(EvalLimits::default()))
  let (frame, _) = collect_static_frame_bindings(ctx, None, decls, [], [])
  let xid = match resolve_static_binding(ctx, frame, Regular, "x") {
    ResolvedDeclaration(id) => id
    _ => fail("expected let x declaration")
  }
  assert_false(ctx.usages[xid].referenced)
  assert_true(static_name_is_bound(ctx, frame, Regular, "x"))
  assert_false(ctx.usages[xid].referenced)
  static_check_expr(ctx, frame, @syntax.parse_expr("x").unwrap(), [])
  assert_true(ctx.usages[xid].referenced)
  let ctx2 = StaticCheckCtx::new(EvalBudget::new(EvalLimits::default()))
  let (frame2, _) = collect_static_frame_bindings(ctx2, None, decls, [], [])
  let xid2 = match resolve_static_binding(ctx2, frame2, Regular, "x") {
    ResolvedDeclaration(id) => id
    _ => fail("expected let x declaration")
  }
  static_check_expr(ctx2, frame2, @syntax.parse_expr("a.x").unwrap(), [])
  assert_false(ctx2.usages[xid2].referenced)
  static_check_expr(ctx2, frame2, @syntax.parse_expr("a[x]").unwrap(), [])
  assert_true(ctx2.usages[xid2].referenced)
}

///|
test "batch4c n34 w3 declaration and clause let policies" {
  let r = eval_source("u: {\n    let x = 1\n    a: 2\n}\n")
  assert_true(r.is_bottom())
  let errs = collect_errors(r)
  assert_eq(errs.length(), 1)
  assert_eq(errs[0].kind, SyntaxError)
  assert_eq(errs[0].path, ["u"])
  assert_eq(errs[0].message, "unreferenced alias or let clause x")
  let list_clause = eval_source("u: [for x in [1] let y = 2 {x}]\n")
  assert_false(list_clause.is_bottom())
  let struct_clause = eval_source(
    "u: {\n    for x in [1] let y = 2 {\n        a: x\n    }\n}\n",
  )
  assert_false(struct_clause.is_bottom())
  let pattern = eval_source("u: {\n    [K=string]: int\n}\n")
  assert_false(pattern.is_bottom())
  let forward = eval_source("u: {\n    a: x\n    let x = 1\n}\n")
  assert_false(forward.is_bottom())
  let two = eval_source("u: {\n    let y = 1\n    let x = 2\n    a: 3\n}\n")
  assert_true(two.is_bottom())
  assert_eq(collect_errors(two).length(), 2)
}

///|
test "batch4c n34 w4 optional runtime laziness" {
  let src =
    #|u: {
    #|    a?: int
    #|    let t = a
    #|    if false {
    #|        x: t
    #|    }
    #|}
  let r = eval_source(src)
  assert_false(r.is_bottom())
  assert_true(collect_errors(r).is_empty())
  let decls = b4c_parse_struct_decls(
    "{\n    a?: int\n    let t = a\n    if false {\n        x: t\n    }\n}\n",
  )
  let (ctx, _) = b4c_static_check_decls(decls, ["u"])
  assert_true(ctx.errors.is_empty())
  let tids = b4c_decl_let_ids(ctx, "t")
  assert_eq(tids.length(), 1)
  assert_true(ctx.usages[tids[0]].referenced)
}

///|
test "batch4c n34 w5 diagnostic path and span" {
  let r1 = eval_source("u: {\n    a?: 1\n    let t = a\n    x: 2\n}\n")
  assert_true(r1.is_bottom())
  let errs1 = collect_errors(r1)
  assert_eq(errs1.length(), 1)
  assert_eq(errs1[0].kind, SyntaxError)
  assert_eq(errs1[0].path, ["u"])
  assert_eq(errs1[0].message, "unreferenced alias or let clause t")
  match errs1[0].span {
    Some(span) => {
      assert_eq(span.start.line, 3)
      assert_eq(span.start.column, 5)
    }
    None => fail("missing unused let span")
  }
  let r2 = eval_source(
    "u: {\n    a?: bool\n    let zz = a\n    let aa = a\n    if zz || false {x: 1}\n}\n",
  )
  assert_true(r2.is_bottom())
  let errs2 = collect_errors(r2)
  assert_eq(errs2.length(), 1)
  assert_eq(errs2[0].path, ["u"])
  assert_eq(errs2[0].message, "unreferenced alias or let clause aa")
  let r3 = eval_source(
    "u: {\n    a?: bool\n    let zz = a\n    let aa = a\n    if zz && true {x: 1}\n}\n",
  )
  assert_true(r3.is_bottom())
  let errs3 = collect_errors(r3)
  assert_eq(errs3.length(), 1)
  assert_eq(errs3[0].path, ["u"])
  assert_eq(errs3[0].message, "unreferenced alias or let clause aa")
  let multi = eval_source("u: {\n    let x = 1\n    let y = 2\n    a: 3\n}\n")
  assert_true(multi.is_bottom())
  let errs_m = collect_errors(multi)
  assert_eq(errs_m.length(), 2)
  let x_span : Ref[@syntax.Position?] = { val: None, }
  let y_span : Ref[@syntax.Position?] = { val: None, }
  for err in errs_m {
    assert_eq(err.path, ["u"])
    if err.message.contains("clause x") {
      match err.span {
        Some(span) => x_span.val = Some(span.start)
        None => fail("missing x span")
      }
    } else if err.message.contains("clause y") {
      match err.span {
        Some(span) => y_span.val = Some(span.start)
        None => fail("missing y span")
      }
    } else {
      fail("unexpected unused message: " + err.message)
    }
  }
  match x_span.val {
    Some(pos) => {
      assert_eq(pos.line, 2)
      assert_eq(pos.column, 5)
    }
    None => fail("missing x diagnostic")
  }
  match y_span.val {
    Some(pos) => {
      assert_eq(pos.line, 3)
      assert_eq(pos.column, 5)
    }
    None => fail("missing y diagnostic")
  }
}

///|
test "batch4c n34 w6 ordinary eval file eval and plan consistency" {
  let file = @syntax.parse_file("u: {\n    let x = 1\n    a: 2\n}\n").unwrap()
  let decls = file.decls
  let ev1 = Evaluator::new_with_config(EvalConfig::default())
  let s1 = ev1.new_scope(None)
  let raw1 = match ev1.eval_struct_decls_raw(s1, decls, None) {
    Ok(raw) => raw
    Err(_) => fail("eval_struct_decls_raw failed")
  }
  let errs1 = match raw1.items[0].value {
    Bottom(errs) => errs
    _ => fail("expected struct raw static bottom")
  }
  let ev2 = Evaluator::new_with_config(EvalConfig::default())
  let raw2 = match ev2.eval_files_raw_with_expr([file], None, []) {
    Ok(raw) => raw
    Err(_) => fail("eval_files_raw_with_expr failed")
  }
  let errs2 = match raw2.items[0].value {
    Bottom(errs) => errs
    _ => fail("expected file raw static bottom")
  }
  let ev3 = Evaluator::new_with_config(EvalConfig::default())
  let pid = match ev3.plan_from_struct_decls(decls, None, 0) {
    Ok(id) => id
    Err(_) => fail("plan_from_struct_decls failed")
  }
  let errs3 = ev3.plan_static_errors(pid)
  for errs in [errs1, errs2, errs3] {
    let found : Array[CueError] = []
    for err in errs {
      if err.message.contains("unreferenced alias or let clause x") {
        found.push(err)
      }
    }
    assert_eq(found.length(), 1)
    let err = found[0]
    assert_eq(err.kind, SyntaxError)
    assert_eq(err.path, ["u"])
    assert_eq(err.message, "unreferenced alias or let clause x")
    match err.span {
      Some(span) => {
        assert_eq(span.start.line, 2)
        assert_eq(span.start.column, 5)
      }
      None => fail("missing static span")
    }
  }
}

///|
test "batch4c n34 w7 cache and scope isolation" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let file = @syntax.parse_file("u: {\n    let x = 1\n    a: 2\n}\n").unwrap()
  let errs1 = static_check_scope_for_decls(scope, file.decls, ev.budget)
  assert_true(scope.static_checked)
  assert_eq(errs1.length(), 1)
  let errs2 = static_check_scope_for_decls(scope, file.decls, ev.budget)
  assert_eq(errs2.length(), 1)
  assert_eq(errs2[0].message, errs1[0].message)
  assert_eq(scope.static_errors.length(), 1)
  let ev_fail = Evaluator::new_with_config(EvalConfig::default())
  let bad = batch4a_eval_toplevel(ev_fail, "u: {\n    let x = 1\n    a: 2\n}\n")
  assert_true(bad.is_bottom())
  let good = batch4a_eval_toplevel(
    ev_fail, "u: {\n    let y = 1\n    a: y\n}\n",
  )
  assert_false(good.is_bottom())
  let ev_files = Evaluator::new_with_config(EvalConfig::default())
  let fa = @syntax.parse_file("package p\nlet x = 1\na: x\n").unwrap()
  let fb = @syntax.parse_file("package p\nlet x = 2\nb: 2\n").unwrap()
  let raw = match ev_files.eval_files_raw_with_expr([fa, fb], None, []) {
    Ok(raw) => raw
    Err(_) => fail("multi-file raw eval failed")
  }
  let file_errs = match raw.items[0].value {
    Bottom(errs) => errs
    _ => fail("expected multi-file static bottom")
  }
  let unref = file_errs.filter(fn(e) {
    e.message.contains("unreferenced alias or let clause x")
  })
  assert_eq(unref.length(), 1)
}

///|
test "batch4c n34 w8 budget and failure recovery" {
  let low_steps : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 1, }
  let ev_steps = Evaluator::new_with_config(EvalConfig::new(limits=low_steps))
  let scope_steps = ev_steps.new_scope(None)
  let file_steps = @syntax.parse_file("u: {\n    let x = 1\n    a: 2\n}\n").unwrap()
  let errs_steps = static_check_scope_for_decls(
    scope_steps,
    file_steps.decls,
    ev_steps.budget,
  )
  assert_true(errs_steps.any(fn(e) { e.kind == ResourceLimit }))
  assert_false(scope_steps.static_checked)
  let low_depth : EvalLimits = { ..EvalLimits::default(), max_depth: 2, }
  let ev_depth = Evaluator::new_with_config(EvalConfig::new(limits=low_depth))
  let scope_depth = ev_depth.new_scope(None)
  let file_depth = @syntax.parse_file(
    "u: {\n    a: {\n        b: {\n            c: {\n                d: 1\n            }\n        }\n    }\n}\n",
  ).unwrap()
  let errs_depth = static_check_scope_for_decls(
    scope_depth,
    file_depth.decls,
    ev_depth.budget,
  )
  assert_true(errs_depth.any(fn(e) { e.kind == ResourceLimit }))
  assert_false(scope_depth.static_checked)
  let sb = StringBuilder()
  sb.write_string("u: {\n")
  for i in 0..<100 {
    sb.write_string("    let x\{i} = \{i}\n")
  }
  for i in 0..<100 {
    sb.write_string("    f\{i}: x\{i}\n")
  }
  sb.write_string("}\n")
  let big_file = @syntax.parse_file(sb.to_string()).unwrap()
  let ev_big = Evaluator::new_with_config(EvalConfig::default())
  let big_scope = ev_big.new_scope(None)
  let big_errs = static_check_scope_for_decls(
    big_scope,
    big_file.decls,
    ev_big.budget,
  )
  assert_true(big_errs.is_empty())
  assert_true(big_scope.static_checked)
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let bad = batch4a_eval_toplevel(ev, "u: {\n    let x = 1\n    a: 2\n}\n")
  assert_true(bad.is_bottom())
  assert_eq(ev.budget.current_depth(), 0)
  assert_eq(ev.effective_list_building.length(), 0)
  assert_false(ev.plan_pending)
  assert_true(ev.host_frames.is_empty())
  assert_true(ev.budget.matcher_fatal_trap is None)
  let good = batch4a_eval_toplevel(ev, "u: {\n    let x = 1\n    a: x\n}\n")
  assert_false(good.is_bottom())
}

///|
test "5A list projection keeps the source through a binding and a slot" {
  let body = "{xs?: [1], xs: [for x in xs {x}], first: xs[0]}"
  plan_assert_u_fields("u: \{body}\n", [("first", Int(1N))])
  plan_assert_u_fields("#B: \{body}\nu: #B\n", [("first", Int(1N))])
  plan_assert_u_fields(
    "u: {a: {xs?: [2], xs: [for x in xs {x}]}, v: a.xs[0]}\n",
    [("v", Int(2N))],
  )
  plan_assert_u_fields(
    "u: {let base = [1,3], xs?: base, xs: [1, for x in xs if x < 2 let y = x+2 {y}], first: xs[1], a: b, b: a, a: first}\n",
    [("first", Int(3N)), ("b", Int(3N))],
  )
}

///|
test "5A projected elements use the right instance and nested owner" {
  let src =
    #|#I: {qty: *1 | int, cost: qty * 3}
    #|#B: {
    #|  xs?: [#I]
    #|  xs: [for x in xs {x}]
    #|  wrap: {xs?: [8], xs: [for x in xs {x}], v: xs[0]}
    #|  total: xs[0].cost + wrap.v
    #|}
    #|u: {a: #B & {xs: [{qty: 4}]}, b: #B & {xs: [{qty: 9}]}}
  let ev = Evaluator::new_with_config(EvalConfig::default())
  for _ in 0..<2 {
    let v = batch4a_eval_toplevel(ev, src)
    assert_false(v.is_bottom())
    assert_eq(
      plan_test_field(plan_test_field(v, "a").unwrap(), "total"),
      Some(Int(20N)),
    )
    assert_eq(
      plan_test_field(plan_test_field(v, "b").unwrap(), "total"),
      Some(Int(35N)),
    )
    assert_true(ev.effective_list_building.length() == 0)
    assert_false(ev.plan_pending)
    assert_eq(ev.budget.current_depth(), 0)
  }
}

///|
test "5A failed projection does not publish optional or poison retries" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  for src in ["u: {xs?: [1], v: xs[0]}", "u: {a: b + 1, b: a + 1}"] {
    let bad = batch4a_eval_toplevel(ev, src)
    assert_true(bad.is_bottom())
    assert_false(collect_errors(bad).any(fn(e) { e.kind == ResourceLimit }))
    assert_true(ev.plan_projection_active.values().to_array().all(fn(v) { !v }))
    assert_true(ev.list_frames.is_empty())
    assert_false(ev.plan_pending)
  }
  let ok = "u: {xs?: [1], xs: [for x in xs {x}], v: xs[0]}"
  assert_eq(plan_test_field(batch4a_eval_toplevel(ev, ok), "v"), Some(Int(1N)))
  let limits = { ..EvalLimits::default(), max_eval_steps: 5, }
  let low = Evaluator::new_with_config(EvalConfig::new(limits~))
  let failed = batch4a_eval_toplevel(low, ok)
  assert_true(collect_errors(failed).any(fn(e) { e.kind == ResourceLimit }))
  assert_eq(low.budget.current_depth(), 0)
  assert_true(low.effective_list_building.length() == 0)
}

///|
test "5A waiting list guard remains owned by the active evaluation" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let pid = ev.alloc_plan(PList([])).unwrap()
  let key = ev.effective_list_cache_key(
    pid,
    EffectiveListDemandProjectionTarget,
  )
  ev.effective_list_building.set(key, true)
  assert_true(
    ev.resolve_effective_list(pid, demand=EffectiveListDemandProjectionTarget)
    is EffectiveListWaiting,
  )
  assert_true(ev.effective_list_building.contains(key))
  ev.effective_list_building.remove(key)
  assert_true(
    ev.resolve_effective_list(pid, demand=EffectiveListDemandProjectionTarget)
    is EffectiveListReady(_),
  )
  assert_eq(ev.budget.current_depth(), 0)
}

///|
fn b5b_find_error(
  src : String,
  path : Array[String],
  needle : String,
) -> CueError? {
  batch4a_find_error(src, ValueConflict, path, needle)
}

///|
fn b5b_any_error_contains(src : String, needle : String) -> Bool {
  let v = eval_source(src)
  for e in collect_errors(v) {
    if e.message.contains(needle) {
      return true
    }
  }
  false
}

///|
fn b5b_rejected(
  src : String,
  path : Array[String],
  field : String,
) -> Unit raise {
  let needle = "cannot add field " + field + ": was already used"
  assert_true(b5b_find_error(src, path, needle) is Some(_))
}

///|
fn b5b_list_elem_field_from_u(u : Value, idx : Int32, field : String) -> Value? {
  if u.is_bottom() {
    return None
  }
  match plan_test_field(u, "xs") {
    Some(v) =>
      match v {
        List(l) =>
          if idx >= 0 && idx < l.elems.length() {
            plan_test_field(l.elems[idx], field)
          } else {
            None
          }
        _ => None
      }
    None => None
  }
}

///|
fn b5b_u_list_elem_field(src : String, idx : Int32, field : String) -> Value? {
  let r = eval_source(src)
  if r.is_bottom() {
    return None
  }
  match plan_test_field(r, "u") {
    Some(u) => b5b_list_elem_field_from_u(u, idx, field)
    None => None
  }
}

///|
test "5B list self-ref field use blocks same-field contribution" {
  let a04 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}
  b5b_rejected(a04, ["u", "xs"], "x")
  let inner =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {inner: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}}
  b5b_rejected(inner, ["u", "inner", "xs"], "x")
  let a03 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs {v & {x: 7}}]}
  assert_eq(b5b_u_list_elem_field(a03, 0, "x"), Some(Int(7N)))
  let a02 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v}]}
  assert_eq(b5b_u_list_elem_field(a02, 0, "x"), Some(Int(1N)))
  let b01 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {y: 7}}]}
  assert_eq(b5b_u_list_elem_field(b01, 0, "y"), Some(Int(7N)))
  let b02 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.y > 0 {v & {x: 7}}]}
  assert_eq(b5b_u_list_elem_field(b02, 0, "x"), Some(Int(7N)))
  let b05 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if true {v & {x: 7}}]}
  assert_eq(b5b_u_list_elem_field(b05, 0, "x"), Some(Int(7N)))
  let g08 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v}]}
  assert_eq(b5b_u_list_elem_field(g08, 0, "x"), Some(Int(1N)))
  let b06 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if false {v & {x: 7}}]}
  assert_true(b5b_any_error_contains(b06, "incompatible list lengths"))
  assert_false(b5b_any_error_contains(b06, "cannot add field"))
}

///|
test "5B list self-ref derived field dependency closure" {
  let z_add_x =
    #|#D: {x: *1 | int, y: *2 | int, z: x + y, k: *5 | int}
    #|u: {xs?: [#D], xs: [for v in xs if v.z > 0 {v & {x: 7}}]}
  b5b_rejected(z_add_x, ["u", "xs"], "x")
  let z_add_y =
    #|#D: {x: *1 | int, y: *2 | int, z: x + y, k: *5 | int}
    #|u: {xs?: [#D], xs: [for v in xs if v.z > 0 {v & {y: 7}}]}
  b5b_rejected(z_add_y, ["u", "xs"], "y")
  let w_add_x =
    #|#D: {x: *1 | int, y: *2 | int, z: x + y, w: z + 1, k: *5 | int}
    #|u: {xs?: [#D], xs: [for v in xs if v.w > 0 {v & {x: 7}}]}
  b5b_rejected(w_add_x, ["u", "xs"], "x")
  let w_add_y =
    #|#D: {x: *1 | int, y: *2 | int, z: x + y, w: z + 1, k: *5 | int}
    #|u: {xs?: [#D], xs: [for v in xs if v.w > 0 {v & {y: 7}}]}
  b5b_rejected(w_add_y, ["u", "xs"], "y")
  let z_add_k =
    #|#D: {x: *1 | int, y: *2 | int, z: x + y, k: *5 | int}
    #|u: {xs?: [#D], xs: [for v in xs if v.z > 0 {v & {k: 7}}]}
  assert_eq(b5b_u_list_elem_field(z_add_k, 0, "k"), Some(Int(7N)))
}

///|
test "5B list self-ref read forms selector index dynamic let" {
  let d01 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}
  b5b_rejected(d01, ["u", "xs"], "x")
  let d02 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v["x"] > 0 {v & {x: 7}}]}
  b5b_rejected(d02, ["u", "xs"], "x")
  let d03 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {
    #|  let key = "x"
    #|  xs?: [#I]
    #|  xs: [for v in xs if v[key] > 0 {v & {x: 7}}]
    #|}
  b5b_rejected(d03, ["u", "xs"], "x")
  let d04_clause =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs let n = v.x if n > 0 {v & {x: 7}}]}
  b5b_rejected(d04_clause, ["u", "xs"], "x")
  let d06 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if (v.x + 1) > 0 {v & {x: 7}}]}
  b5b_rejected(d06, ["u", "xs"], "x")
  let d07 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 && v.y > 0 {v & {x: 7}}]}
  b5b_rejected(d07, ["u", "xs"], "x")
  let d12 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if (v.x > 0) || (v.y > 0) {v & {x: 7}}]}
  b5b_rejected(d12, ["u", "xs"], "x")
  let d13 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 && v.x < 10 {v & {x: 7}}]}
  b5b_rejected(d13, ["u", "xs"], "x")
  let d14 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 || v.x < 0 {v & {x: 7}}]}
  b5b_rejected(d14, ["u", "xs"], "x")
}

///|
test "5B list self-ref contribution forms" {
  let b01_base =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {BODY}]}
  let bodies : Array[String] = [
    "v & {x: 7}", "{x: 7} & v", "v & {x: 7, y: 8}", "{x: 7}", "v & {x?: 7}", "v & {x: 7, y: v.y}",
    "v & {x: *1 | 7}", "v & {x: 1}", "v & {x: int}", "v & {x: >=0}", "v & {x: v.x}",
    "v & {x: v.x + 1}", "v & {x: 2}",
  ]
  for body in bodies {
    let src = b01_base.replace(old="BODY", new=body)
    b5b_rejected(src, ["u", "xs"], "x")
  }
  let g04 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|#O: {x: 7}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & #O}]}
  b5b_rejected(g04, ["u", "xs"], "x")
  let g05 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|#O: {x: int}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & #O}]}
  b5b_rejected(g05, ["u", "xs"], "x")
  let g09 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|#O: {x: 7}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {#O}}]}
  b5b_rejected(g09, ["u", "xs"], "x")
  let g11 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {
    #|  let k = "x"
    #|  xs?: [#I]
    #|  xs: [for v in xs if v.x > 0 {v & {"\(k)": 7}}]
    #|}
  b5b_rejected(g11, ["u", "xs"], "x")
}

///|
test "5B list self-ref different field and nested path allowed" {
  let b01 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {y: 7}}]}
  assert_eq(b5b_u_list_elem_field(b01, 0, "y"), Some(Int(7N)))
  let b02 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.y > 0 {v & {x: 7}}]}
  assert_eq(b5b_u_list_elem_field(b02, 0, "x"), Some(Int(7N)))
  let f06 =
    #|#K: {a: {x: *1 | int}, b: {x: *2 | int}}
    #|u: {xs?: [#K], xs: [for v in xs if v.a.x > 0 {v & {b: {x: 7}}}]}
  match b5b_u_list_elem_field(f06, 0, "b") {
    Some(bv) => assert_eq(plan_test_field(bv, "x"), Some(Int(7N)))
    None => fail("expected b field")
  }
  let f07 =
    #|#K: {a: {x: *1 | int, y: *2 | int}}
    #|u: {xs?: [#K], xs: [for v in xs if v.a.x > 0 {v & {a: {y: 7}}}]}
  match b5b_u_list_elem_field(f07, 0, "a") {
    Some(av) => {
      assert_eq(plan_test_field(av, "x"), Some(Int(1N)))
      assert_eq(plan_test_field(av, "y"), Some(Int(7N)))
    }
    None => fail("expected a field")
  }
  let f05 =
    #|#J: {meta: {x: *1 | int, y: *2 | int}}
    #|u: {xs?: [#J], xs: [for v in xs if v.meta.x > 0 {v & {meta: {x: 7}}}]}
  b5b_rejected(f05, ["u", "xs"], "x")
  let f10 =
    #|#J: {meta: {x: *1 | int}}
    #|u: {xs?: [#J], xs: [for v in xs if v.meta.x > 0 {v & {meta: {x: 7}}}]}
  b5b_rejected(f10, ["u", "xs"], "x")
  let nested_allowed =
    #|#J: {meta: {x: *1 | int, y: *2 | int}}
    #|u: {xs?: [#J], xs: [for v in xs if v.meta.y > 0 {v & {meta: {x: 7}}}]}
  match b5b_u_list_elem_field(nested_allowed, 0, "meta") {
    Some(mv) => {
      assert_eq(plan_test_field(mv, "x"), Some(Int(7N)))
      assert_eq(plan_test_field(mv, "y"), Some(Int(2N)))
    }
    None => fail("expected meta field")
  }
}

///|
test "5B list self-ref external source and empty basis allowed" {
  let e01 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|base: [#I]
    #|u: {xs: [for v in base if v.x > 0 {v & {x: 7}}]}
  assert_eq(b5b_u_list_elem_field(e01, 0, "x"), Some(Int(7N)))
  let e11 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs: [for v in xs if v.x > 0 {v & {x: 7}}]}
  let r = eval_source(e11)
  assert_false(r.is_bottom())
  match plan_test_field(plan_test_field(r, "u").unwrap(), "xs") {
    Some(List(l)) => assert_eq(l.elems.length(), 0)
    _ => fail("expected empty list for E11 self basis")
  }
  let e03 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {
    #|  let base = [#I]
    #|  xs?: base
    #|  xs: [for v in xs if v.x > 0 {v & {x: 7}}]
    #|}
  b5b_rejected(e03, ["u", "xs"], "x")
}

///|
test "5B list self-ref nested owner and multiple positions" {
  let e06 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {
    #|  inner: {
    #|    xs?: [#I]
    #|    xs: [for v in xs if v.x > 0 {v & {x: 7}}]
    #|  }
    #|  xs?: [#I]
    #|  xs: [for v in xs {v}]
    #|}
  b5b_rejected(e06, ["u", "inner", "xs"], "x")
  let f01 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I, #I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}
  b5b_rejected(f01, ["u", "xs"], "x")
  let e08 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|#J: {x: *3 | int, w: *4 | int}
    #|u: {
    #|  xs?: [#I]
    #|  ys?: [#J]
    #|  xs: [for v in xs if v.x > 0 {v & {x: 7}}]
    #|  ys: [for v in ys if v.x > 0 {v & {x: 7}}]
    #|}
  assert_true(
    b5b_any_error_contains(e08, "cannot add field x: was already used"),
  )
  let e10 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}
    #|v: u.xs[0]
  b5b_rejected(e10, ["u", "xs"], "x")
  let f04 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {
    #|  xs?: [#I, #I]
    #|  xs: [
    #|    for i, v in xs if i == 0 {v & {x: 7}},
    #|    for i, v in xs if i == 1 {v},
    #|  ]
    #|}
  assert_eq(b5b_u_list_elem_field(f04, 0, "x"), Some(Int(7N)))
  assert_eq(b5b_u_list_elem_field(f04, 1, "x"), Some(Int(1N)))
  let f02 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I, #I], xs: [for i, v in xs if i == 0 {v & {x: 7}}]}
  assert_true(b5b_any_error_contains(f02, "incompatible list lengths"))
}

///|
test "5B list self-ref same value and constraints still reject" {
  let cases : Array[(String, String)] = [
    (
      "#I: {x: *1 | int, y: *2 | int, z: x + y}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}\n",
      "v & {x: 7}",
    ),
    (
      "#I: {x: *1 | int, y: *2 | int, z: x + y}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 1}}]}\n",
      "same value",
    ),
    (
      "#I: {x: *1 | int, y: *2 | int, z: x + y}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: int}}]}\n",
      "int constraint",
    ),
    (
      "#I: {x: *1 | int, y: *2 | int, z: x + y}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: >=0}}]}\n",
      "bound",
    ),
    (
      "#I: {x: *1 | int, y: *2 | int, z: x + y}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: v.x}}]}\n",
      "same selector",
    ),
    (
      "#I: {x: *1 | int, y: *2 | int, z: x + y}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: v.x + 1}}]}\n",
      "computed",
    ),
    (
      "#I: {x: *1 | 2}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 1}}]}\n",
      "choice1",
    ),
    (
      "#I: {x: *1 | int}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 2}}]}\n",
      "default2",
    ),
    (
      "#I: {x: *1 | int}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x?: 7}}]}\n",
      "optional",
    ),
    (
      "#I: {x: *1 | int}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: *1 | 7}}]}\n",
      "default disj",
    ),
    (
      "#I: {x: *1 | int}\nu: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7, y: 8}}]}\n",
      "two fields",
    ),
  ]
  for pair in cases {
    let (src, _label) = pair
    b5b_rejected(src, ["u", "xs"], "x")
  }
}

///|
test "5B list self-ref false filter does not add-field reject" {
  let false_literal =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if false {v & {x: 7}}]}
  assert_true(
    b5b_any_error_contains(false_literal, "incompatible list lengths"),
  )
  assert_false(b5b_any_error_contains(false_literal, "cannot add field"))
  let false_value =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 10000 {v & {x: 7}}]}
  assert_true(b5b_any_error_contains(false_value, "incompatible list lengths"))
  assert_false(b5b_any_error_contains(false_value, "cannot add field"))
  let false_and =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 && false {v & {x: 7}}]}
  assert_true(b5b_any_error_contains(false_and, "incompatible list lengths"))
  assert_false(b5b_any_error_contains(false_and, "cannot add field"))
  let false_lhs =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if false && v.x > 0 {v & {x: 7}}]}
  assert_true(b5b_any_error_contains(false_lhs, "incompatible list lengths"))
  assert_false(b5b_any_error_contains(false_lhs, "cannot add field"))
}

///|
test "5B list self-ref struct brace conditional forms" {
  let d04 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs { let n = v.x, if n > 0 {v & {x: 7}} }]}
  b5b_rejected(d04, ["u", "xs", "0"], "x")
  let g06 =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs {let ov = {x: 7}, if v.x > 0 {v & ov}}]}
  b5b_rejected(g06, ["u", "xs", "0"], "x")
  let brace_allowed =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs { let n = v.x, if n > 0 {v & {y: 7}} }]}
  assert_eq(b5b_u_list_elem_field(brace_allowed, 0, "y"), Some(Int(7N)))
}

///|
test "5B list self-ref cleanup and retry state" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let bad =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}
  let good =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {y: 7}}]}
  for _ in 0..<2 {
    let bad_v = batch4a_eval_toplevel(ev, bad)
    assert_true(bad_v.is_bottom())
    assert_true(
      collect_errors(bad_v).any(fn(e) {
        e.message.contains("cannot add field x: was already used")
      }),
    )
    assert_eq(ev.budget.current_depth(), 0)
    assert_eq(ev.effective_list_building.length(), 0)
    assert_eq(ev.list_read_frames.length(), 0)
    assert_true(ev.list_frames.is_empty())
    assert_false(ev.plan_pending)
    assert_true(ev.host_frames.is_empty())
    assert_true(ev.budget.matcher_fatal_trap is None)
    assert_true(ev.plan_projection_active.values().to_array().all(fn(v) { !v }))
    let good_v = batch4a_eval_toplevel(ev, good)
    assert_false(good_v.is_bottom())
    assert_eq(b5b_list_elem_field_from_u(good_v, 0, "y"), Some(Int(7N)))
    assert_eq(ev.list_read_frames.length(), 0)
    assert_eq(ev.budget.current_depth(), 0)
    assert_true(ev.effective_list_building.length() == 0)
  }
  let limits : EvalLimits = { ..EvalLimits::default(), max_eval_steps: 40, }
  let low = Evaluator::new_with_config(EvalConfig::new(limits~))
  let low_v = batch4a_eval_toplevel(low, bad)
  assert_true(low_v.is_bottom())
  assert_eq(low.budget.current_depth(), 0)
  assert_eq(low.effective_list_building.length(), 0)
  assert_eq(low.list_read_frames.length(), 0)
  assert_false(low.plan_pending)
}

///|
test "5B list self-ref choice default and cache consistency" {
  let good =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {y: 7}}]}
  let bad =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.x > 0 {v & {x: 7}}]}
  let ev = Evaluator::new_with_config(EvalConfig::default())
  for _ in 0..<2 {
    let gv = batch4a_eval_toplevel(ev, good)
    assert_false(gv.is_bottom())
    assert_eq(b5b_list_elem_field_from_u(gv, 0, "y"), Some(Int(7N)))
    let bv = batch4a_eval_toplevel(ev, bad)
    assert_true(bv.is_bottom())
    assert_true(
      collect_errors(bv).any(fn(e) {
        e.message.contains("cannot add field x: was already used")
      }),
    )
    assert_eq(ev.list_read_frames.length(), 0)
    assert_eq(ev.budget.current_depth(), 0)
  }
  let other_good =
    #|#I: {x: *1 | int, y: *2 | int, z: x + y}
    #|u: {xs?: [#I], xs: [for v in xs if v.y > 0 {v & {x: 7}}]}
  assert_eq(b5b_u_list_elem_field(other_good, 0, "x"), Some(Int(7N)))
}

///|
fn b5br2_force(
  ev : Evaluator,
  frame : ListForceFrame,
  i : Int32,
  reject : Bool,
) -> Unit raise {
  match ev.force_list_position(frame, i) {
    PlanReady(v, _) =>
      if reject {
        assert_true(
          collect_errors(v).any(fn(e) {
            e.message.contains("cannot add field x: was already used")
          }),
        )
        assert_false(frame.ready.contains(i))
      } else {
        assert_eq(plan_test_field(v, "x"), Some(Int(7N)))
        assert_true(frame.ready.contains(i))
      }
    PlanPending => fail("unexpected pending occurrence")
  }
  assert_true(frame.active.is_empty())
  assert_true(ev.list_read_frames.is_empty())
  assert_eq(ev.budget.current_depth(), 0)
}

///|
test "5B R2 same raw struct, private yields and normalized list meet" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  // Dynamic declaration is a provably strict write; a plain deferred
  // literal may be admitted as a no-op on an owner-consumed path.
  let raw = b4b_plan_expr_id(ev, scope, "{if true {(\"x\"): 7}}")
  let before_parent = match ev.plan_nodes[raw] {
    PStruct(node) => node.parent_scope.unwrap().id
    _ => fail("fixture did not construct one raw PStruct")
  }
  let create = fn(key : String, label : String) -> Int32 raise {
    let owner_scope = ev.new_scope(None)
    let group : FieldGroup = {
      name: key,
      kind: Regular,
      constraint: Normal,
      entries: [],
      state: Unstarted,
      plan_ctx_id: 0,
      plan_slot_idx: -1,
    }
    let host = ev.push_field_host_frame(owner_scope, group)
    let instance = match
      ev.prepare_plan_instance_roots([raw], host=Some(host)) {
      PreparedReady(p) => p.id
      _ => fail("expected prepared instance")
    }
    let old = ev.plan_active_instance_id
    ev.plan_active_instance_id = instance
    let prep = ev.new_list_preparation_context(
      ev.make_list_owner_context(owner_scope, group, Some(host)),
      NoIndependentBasis,
    )
    ev.plan_active_instance_id = old
    ignore(ev.host_frames.pop())
    let origin = b4b_plan_expr_id(ev, owner_scope, "{x:1, y:2}")
    let f : ListReadFrame = {
      origin_plan: origin,
      origin_parts: Map([(origin, true)]),
      reads: [[label]],
      recording: false,
      slot_prefixes: Map([]),
      dep_stack: [],
      violation: None,
    }
    ev.list_read_frames.push(f)
    let id = match ev.list_yield_term(raw) {
      Ok(id) => id
      Err(_) => fail("failed yield")
    }
    ignore(ev.list_read_frames.pop())
    // Later writes to this execution frame must never alter the saved snapshot.
    f.reads.push(["x"])
    assert_true(prep.preparation_id > 0)
    println(
      "5BR2 yield owner=\{owner_scope.id} instance=\{prep.owner.instance_id} prep=\{prep.preparation_id} branch=\{key} origin=\{origin} raw=\{raw} contribution=\{id} read=\{label}",
    )
    id
  }
  for reversed in [false, true] {
    let first = create("A", if reversed { "y" } else { "x" })
    let second = create("B", if reversed { "x" } else { "y" })
    assert_true(first != raw && second != raw && first != second)
    let shape : PreparedList = {
      positions: [first, second],
      open_list: false,
      tails: [],
    }
    let frame : ListForceFrame = {
      shape,
      owner: None,
      host: None,
      ready: Map([]),
      active: Map([]),
      owner_diagnostics: Map([]),
    }
    for _ in 0..<2 {
      b5br2_force(ev, frame, 0, !reversed)
      b5br2_force(ev, frame, 1, reversed)
    }
    // One output position, both contribution orders, only one source conflicts.
    let a : PreparedList = { ..shape, positions: [first], }
    let b : PreparedList = { ..shape, positions: [second], }
    for pair in [[a, b], [b, a]] {
      match ev.meet_prepared_list_shapes(pair) {
        EffectiveListReady(merged) => {
          let shared : ListForceFrame = {
            shape: merged,
            owner: None,
            host: None,
            ready: Map([]),
            active: Map([]),
            owner_diagnostics: Map([]),
          }
          println(
            "5BR2 meet input=0,0 output=0 branch=\{reversed} participant=\{pair[0].positions[0]},\{pair[1].positions[0]} normalized=\{merged.positions[0]}",
          )
          b5br2_force(ev, shared, 0, true)
        }
        _ => fail("list meet did not preserve joint output")
      }
    }
    match ev.plan_nodes[raw] {
      PStruct(node) => {
        assert_eq(node.parent_scope.unwrap().id, before_parent)
        assert_true(list_source_occurrence(node.parent_scope.unwrap()) is None)
      }
      _ => fail("shared raw node changed")
    }
  }
}

///|
test "5B R2 nested contributions and per-path negative controls" {
  let head = "#J:{meta:{x:*1|int,y:*2|int}}\nov:{n:{x:7}}\nu:{xs?:[#J],xs:[for v in xs if v.meta.x>0 {v & {"
  let tail = "}}]}\n"
  for
    rhs in [
      "meta:{x:7},meta:{y:8}", "meta:{y:8},meta:{x:7}", "meta:{x:int},meta:{x:1}",
      "meta:ov.n", "meta:ov[\"n\"]",
    ] {
    b5b_rejected(head + rhs + tail, ["u", "xs"], "x")
  }
  b5b_rejected(head + "meta:{(\"x\"):7}" + tail, ["u", "xs", "0", "meta"], "x")
  for control in ["meta:{(\"y\"):8}", "meta:v.meta"] {
    assert_false(
      b5b_any_error_contains(head + control + tail, "cannot add field"),
    )
  }
}

///|
test "5B R2 independent active support is concrete, occurrence-local and order independent" {
  let head = "#J:{x:*1|int,y:*2|int}\nu:{xs?:[#J],xs:[for v in xs {v & {"
  let tail = "}}]}\n"
  for
    body in [
      "if v.x>0 {x:7}, if v.y>0 {x:7}", "if v.y>0 {x:7}, if v.x>0 {x:7}", "if v.x>0 {x:int}, if v.y>0 {x:7}",
      "if v.x>0 {x:7}, if v.y>0 {x:v.y+5}",
    ] {
    assert_eq(b5b_u_list_elem_field(head + body + tail, 0, "x"), Some(Int(7N)))
  }
  for
    body in [
      "if v.x>0 {x:7}, if v.y>0 {x:int}", "if v.x>0 {x:7}, if false {x:7}", "if v.x>0 {v & {x:7}}, if v.y>0 {x:7}",
    ] {
    assert_true(
      b5b_any_error_contains(head + body + tail, "cannot add field x"),
    )
  }
}

///|
test "5B R2 same raw element aliases route separate read frames" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let sc = ev.new_scope(None)
  let raw = b4b_plan_expr_id(ev, sc, "{x:1,y:2}")
  let bind = fn(name : String) -> Int32 raise {
    match ev.plan_bind_ref(sc.id, name, raw, Map([])) {
      Ok(id) => id
      Err(_) => fail("could not allocate test binding")
    }
  }
  let a = bind("a")
  let b = bind("b")
  assert_true(
    a != b &&
    ev.plan_unwrap_bindings(a) == raw &&
    ev.plan_unwrap_bindings(b) == raw,
  )
  let frame = fn(id : Int32) -> ListReadFrame {
    {
      origin_plan: id,
      origin_parts: Map([(id, true)]),
      reads: [],
      recording: true,
      slot_prefixes: Map([]),
      dep_stack: [],
      violation: None,
    }
  }
  let fa = frame(a)
  let fb = frame(b)
  ev.list_read_frames.push(fa)
  ev.list_read_frames.push(fb)
  let x = [PlanPathField(FieldKey::new(Regular, "x", 0))]
  let y = [PlanPathField(FieldKey::new(Regular, "y", 0))]
  ignore(ev.resolve_projection(a, x))
  ignore(ev.resolve_projection(b, y))
  assert_true(list_path_contains(fa.reads, ["x"]))
  assert_false(list_path_contains(fa.reads, ["y"]))
  assert_true(list_path_contains(fb.reads, ["y"]))
  assert_false(list_path_contains(fb.reads, ["x"]))
  // The raw structural term is a distinct *new* contribution when passed
  // explicitly, even if it equals the payload of the passthrough binding.
  let additions = []
  ev.collect_list_term_contribs(a, fa.origin_parts, [], additions, 0)
  assert_true(additions.is_empty())
  ev.collect_list_term_contribs(raw, fa.origin_parts, [], additions, 0)
  assert_true(list_path_contains(additions, ["x"]))
  ignore(ev.list_read_frames.pop())
  ignore(ev.list_read_frames.pop())
}

///|
test "5B R2 resolved dynamic projection and declaration contributions" {
  let head = "#J:{meta:{x:*1|int,y:*2|int}}\n"
  let tail = "u:{xs?:[#J],xs:[for v in xs if v.meta.x>0 {v & {meta:ov[key2]}}]}\n"
  assert_true(
    b5b_any_error_contains(
      head + "ov:{n:{x:7}}\nkey2:\"n\"\n" + tail,
      "cannot add field x",
    ),
  )
  assert_false(
    b5b_any_error_contains(
      head + "ov:{n:{y:8}}\nkey2:\"n\"\n" + tail,
      "cannot add field",
    ),
  )
  let alias_tail = "u:{xs?:[#J],xs:[for v in xs if v.meta.x>0 {v & {meta:ov}}]}\n"
  assert_true(
    b5b_any_error_contains(
      head + "ov:{(\"x\"):7}\n" + alias_tail,
      "cannot add field x",
    ),
  )
  assert_false(
    b5b_any_error_contains(
      head + "ov:{(\"y\"):8}\n" + alias_tail,
      "cannot add field",
    ),
  )
}

///|
test "5B R2 source-level dependency is independent of yield iteration order" {
  let head = "#J:{x:*1|int,y:*2|int}\nu:{xs?:[#J],xs:[for v in xs {v & {for k in ["
  let tail = "] if v[k] == 2 {x:7}}}]}\n"
  for labels in ["\"x\",\"y\"", "\"y\",\"x\""] {
    assert_true(
      b5b_any_error_contains(head + labels + tail, "cannot add field x"),
    )
  }
}

///|
test "5B R2 dynamic and embedded actual support uses resolved source contribution" {
  let head = "#J:{x:*1|int,y:*2|int}\nu:{xs?:[#J],xs:[for v in xs {v & {"
  let tail = "}}]}\n"
  for
    body in [
      "if v.x>0 {x:7},if v.y>0 {(\"x\"):7}", "if v.y>0 {(\"x\"):7},if v.x>0 {x:7}",
      "if v.x>0 {x:7},if v.y>0 {{x:7}}",
    ] {
    assert_eq(b5b_u_list_elem_field(head + body + tail, 0, "x"), Some(Int(7N)))
  }
  for
    body in [
      "if v.x>0 {(\"x\"):7},if v.y>0 {x:7}", "if v.x>0 {(\"x\"):7},if v.y>0 {(\"x\"):7}",
      "if v.x>0 {x:7},if v.y>0 {(\"x\"):int}", "if v.x>0 {x:7},if false {(\"x\"):7}",
    ] {
    assert_true(
      b5b_any_error_contains(head + body + tail, "cannot add field x"),
    )
  }
}

///|
test "5B R2 actual pending list position recovers same frame and caches only ready" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let binding : HostBinding = {
    host_id: 71,
    owner_scope_id: scope.id,
    key: FieldKey::new(Regular, "u", scope.owner_pkg_id),
    owner_pkg: scope.owner_pkg_id,
    parent_host_id: 0,
  }
  let env : HostSlotEnv = {
    binding,
    view_generation: 1,
    slot_groups: [],
    slot_owner_scopes: [],
    slot_index: Map([]),
    phase: HostCollecting,
    selection_identity: "",
    ctx_id: 0,
    potential_fields: [],
    dynamic_sources: false,
    dynamic_keys: Map([]),
  }
  ev.host_frames.push({ binding, env: Some(env), prep: None, })
  let key = FieldKey::new(Regular, "a", scope.owner_pkg_id)
  let raw = ev
    .alloc_plan(
      PHostSlot({
        host_binding: binding,
        segment: HostSlotField(key),
        access_span: None,
        view_generation: 1,
        selection_identity: "",
      }),
    )
    .unwrap()
  let shape : PreparedList = { positions: [raw], tails: [], open_list: false, }
  let frame : ListForceFrame = {
    owner: None,
    host: Some(binding),
    shape,
    active: Map([]),
    ready: Map([]),
    owner_diagnostics: Map([]),
  }
  assert_true(ev.force_list_position(frame, 0) is PlanPending)
  assert_true(frame.active.is_empty())
  assert_true(frame.ready.is_empty())
  assert_true(ev.list_use_checks.is_empty())
  assert_true(ev.list_actual_supports.is_empty())
  assert_true(ev.list_direct_dynamic_checks.is_empty())
  assert_true(ev.list_read_frames.is_empty())
  assert_eq(ev.budget.current_depth(), 0)
  let group : FieldGroup = {
    name: "a",
    kind: Regular,
    constraint: Normal,
    entries: [{ scope, payload: FieldExpr(@syntax.parse_expr("7").unwrap()), }],
    state: Unstarted,
    plan_ctx_id: 0,
    plan_slot_idx: -1,
  }
  env.slot_groups.push(group)
  env.slot_owner_scopes.push(scope)
  env.slot_index.set(field_key_cache_key(key), 0)
  for _ in 0..<2 {
    match ev.force_list_position(frame, 0) {
      PlanReady(v, _) => assert_eq(v, Int(7N))
      PlanPending => fail("ready slot never recovered")
    }
    assert_eq(frame.ready.get(0), Some(Int(7N)))
    assert_true(frame.active.is_empty())
    assert_true(ev.list_use_checks.is_empty())
    assert_true(ev.list_actual_supports.is_empty())
    assert_true(ev.list_direct_dynamic_checks.is_empty())
  }
  assert_true(ev.plan_nodes[raw] is PHostSlot(_))
  assert_eq(ev.host_frames.length(), 1)
  ignore(ev.host_frames.pop())
}

///|
test "5B R2 ordinary and actual nested leaf source grounding" {
  let head = "#J:{x:*1|int,y:*2|int}\nu:{xs?:[#J],xs:[for v in xs {v & {"
  let tail = "}}]}\n"
  for
    body in ["if v.x>0 {x:7},x:7", "x:7,if v.x>0 {x:7}", "if v.x>0 {x:7},x?:7"] {
    assert_eq(b5b_u_list_elem_field(head + body + tail, 0, "x"), Some(Int(7N)))
  }
  for
    body in ["if v.x>0 {x:7},x:int", "if v.x>0 {x:7},x:_", "if v.x>0 {x:7},y:7"] {
    assert_true(
      b5b_any_error_contains(head + body + tail, "cannot add field x"),
    )
  }
  let nh = "#J:{meta:{x:*1|int,y:*2|int}}\nsupport:{box:{x:7}}\npick:\"box\"\nu:{xs?:[#J],xs:[for v in xs {v & {"
  for
    body in [
      "if v.meta.x>0 {meta:{x:7}},if v.meta.y>0 {meta:{x:7}}", "if v.meta.y>0 {meta:{x:7}},if v.meta.x>0 {meta:{x:7}}",
      "if v.meta.x>0 {meta:{x:7}},if v.meta.y>0 {meta:support[pick]}", "if v.meta.x>0 {meta:{x:7}},meta:{x:7}",
    ] {
    match b5b_u_list_elem_field(nh + body + tail, 0, "meta") {
      Some(v) => assert_eq(plan_test_field(v, "x"), Some(Int(7N)))
      _ => fail("missing nested support")
    }
  }
}

///|
test "5B R2 admitted deferred ordinary leaves and strict new writes" {
  let head = "#J:{meta:{x:*1|int,y:*2|int}}\nu:{xs?:[#J],xs:[for v in xs if v.meta.x>0 {v & {"
  let tail = "}}]}\n"
  for
    body in [
      "if true {meta:{x:7,y:8}}", "if true {meta:{(\"y\"):8,x:7}}", "if true {meta:{x:7}},if true {meta:{x:9,y:8}}",
    ] {
    match b5b_u_list_elem_field(head + body + tail, 0, "meta") {
      Some(v) => {
        assert_eq(plan_test_field(v, "x"), Some(Int(1N)))
        assert_eq(plan_test_field(v, "y"), Some(Int(8N)))
      }
      _ => fail("deferred body lacked meta")
    }
  }
  for
    body in [
      "if true {meta:{(\"x\"):7,y:8}}", "if true {v & {meta:{x:7}}}", "meta:{x:7}",
    ] {
    assert_true(
      b5b_any_error_contains(head + body + tail, "cannot add field x"),
    )
  }
}

///|
test "5B R2 shared delayed source keeps owner-specific admitted leaves" {
  for rev in [false, true] {
    let (first, second) = if rev { ("y", "x") } else { ("x", "y") }
    for both in [false, true] {
      let shared = if both { "if true {x:7,y:8}" } else { "if true {x:7}" }
      let src = "#J:{x:*1|int,y:*2|int}\nshare:{" +
        shared +
        "}\na:{xs?:[#J],xs:[for v in xs if v." +
        first +
        ">0 {v & share}]}\nb:{xs?:[#J],xs:[for v in xs if v." +
        second +
        ">0 {v & share}]}\n"
      let ev = Evaluator::new_with_config(EvalConfig::default())
      let scope = b46_struct_scope(ev, "{\n" + src + "\n}")
      for _ in 0..<2 {
        let a = ev.eval_expr_in_scope(scope, @syntax.parse_expr("a").unwrap())
        let b = ev.eval_expr_in_scope(scope, @syntax.parse_expr("b").unwrap())
        assert_false(a.is_bottom())
        assert_false(b.is_bottom())
        assert_eq(
          b5b_list_elem_field_from_u(a, 0, "x"),
          Some(Int(if rev { 7N } else { 1N })),
        )
        assert_eq(
          b5b_list_elem_field_from_u(a, 0, "y"),
          Some(Int(if both && !rev { 8N } else { 2N })),
        )
        assert_eq(
          b5b_list_elem_field_from_u(b, 0, "x"),
          Some(Int(if rev { 1N } else { 7N })),
        )
        assert_eq(
          b5b_list_elem_field_from_u(b, 0, "y"),
          Some(Int(if both && rev { 8N } else { 2N })),
        )
        assert_true(ev.list_actual_supports.is_empty())
        assert_true(ev.list_read_frames.is_empty())
        assert_eq(ev.budget.current_depth(), 0)
      }
    }
  }
}

///|
test "5B R2 actual RHS dependency and contributor path fixed point" {
  let head = "#J:{x:*1|int,y:*2|int,z:*3|int}\nu:{xs?:[#J],xs:[for v in xs {v & {"
  let tail = "}}]}\n"
  for
    body in [
      "if v.x>0 {x:7},if v.y>0 {x:v.x+6}", "if v.x>0 {x:7},if v.y>0 {x:v.y+5},if v.x>0 {y:2}",
      "if v.x>0 {x:7,y:8},if v.y>0 {x:7,y:8}",
    ] {
    assert_true(
      b5b_any_error_contains(head + body + tail, "cannot add field x"),
    )
  }
  for
    body in [
      "if v.x>0 {x:7},x:v.y+5", "if v.x>0 {x:7,y:8},if v.y>0 {x:7,y:8},x:7", "if v.x>0 {x:7},if v.y>0 {x:7},if v.y>0 {y:8},y:8",
    ] {
    assert_eq(b5b_u_list_elem_field(head + body + tail, 0, "x"), Some(Int(7N)))
  }
}

///|
test "5B R2 consumed declaration keeps origin lexical binding without a write" {
  let head = "#J:{x:*1|int,y:*2|int}\nu:{xs?:[#J],xs:[for v in xs if v.x>0 {v & {"
  let tail = "}}]}\n"
  for
    body in [
      "if true {x:7,y:x+1}", "if true {x:7,y:v.x+1}", "if true {X=x:7,y:X+1}",
    ] {
    assert_eq(b5b_u_list_elem_field(head + body + tail, 0, "x"), Some(Int(1N)))
    assert_eq(b5b_u_list_elem_field(head + body + tail, 0, "y"), Some(Int(2N)))
  }
  let nested = "#J:{meta:{x:*1|int,y:*2|int}}\nu:{xs?:[#J],xs:[for v in xs if v.meta.x>0 {v & {if true {meta:{x:7,y:x+1}}}}]}\n"
  match b5b_u_list_elem_field(nested, 0, "meta") {
    Some(v) => {
      assert_eq(plan_test_field(v, "x"), Some(Int(1N)))
      assert_eq(plan_test_field(v, "y"), Some(Int(2N)))
    }
    _ => fail("nested consumed binding not retained")
  }
  let external = "#J:{x:*1|int,y:*2|int}\nshare:{if true {x:7,y:x+1}}\nu:{xs?:[#J],xs:[for v in xs if v.x>0 {v & share}]}\n"
  assert_eq(b5b_u_list_elem_field(external, 0, "x"), Some(Int(1N)))
  assert_eq(b5b_u_list_elem_field(external, 0, "y"), Some(Int(2N)))
}

///|
test "5B R2 mode is per actual leaf, not the parent field or whole structure" {
  let head = "#J:{meta:{x:*1|int,y:*2|int}}\nextra:{x:7,y:8}\nother:{y:8}\ncond:{if true {x:7,y:8}}\nu:{xs?:[#J],xs:[for v in xs if v.meta.x>0 {v & {if true {meta:"
  let tail = "}}}]}\n"
  for
    rhs in [
      "({x:7,y:8})", "{x:7 & int,y:8}", "{x:extra.x,y:8}", "{x:7,{y:8}}", "{other,x:7}",
      "{v.meta,x:7,y:8}", "v.meta & {y:8}", "({y:8}&v.meta)", "cond", "cond & {}",
      "{cond,y:8}", "{if true {cond},y:8}",
    ] {
    match b5b_u_list_elem_field(head + rhs + tail, 0, "meta") {
      Some(v) => {
        assert_eq(plan_test_field(v, "x"), Some(Int(1N)))
        assert_eq(plan_test_field(v, "y"), Some(Int(8N)))
      }
      _ => fail("missing admissible leaf")
    }
  }
  for
    rhs in [
      "extra", "(extra)", "{extra}", "{x:7}&{y:8}", "extra&{y:8}", "{{x:7},y:8}",
      "{x:7,y:8}&{}", "v.meta&{x:7,y:8}", "{extra,x:7}",
    ] {
    assert_true(b5b_any_error_contains(head + rhs + tail, "cannot add field x"))
  }
}

///|
test "5B R2 origin projection requires same binding and same resolved path" {
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let scope = ev.new_scope(None)
  let raw = b4b_plan_expr_id(ev, scope, "{meta:{x:1,y:2},other:{x:1,y:2}}")
  let a = ev.plan_bind_ref(scope.id, "a", raw, Map([])).unwrap()
  let b = ev.plan_bind_ref(scope.id, "b", raw, Map([])).unwrap()
  ev.list_element_binding_ids.set(a, true)
  ev.list_element_binding_ids.set(b, true)
  assert_true(
    a != b &&
    ev.plan_unwrap_bindings(a) == raw &&
    ev.plan_unwrap_bindings(b) == raw,
  )
  let link : ListOccurrence = {
    occurrence: 1,
    prefix: ["meta"],
    route: None,
    track_ordinary: true,
    origin: a,
    parts: Map([(a, true)]),
    reads: [["meta", "x"]],
  }
  let key = b4b_plan_expr_id(ev, scope, "\"meta\"")
  let choose = fn(
    origin : Int32,
    seg : PlanPathSeg,
    expected : String,
  ) -> Int32 raise {
    let captured = []
    let selected = match
      ev.resolve_projection(origin, [seg], capture=Some(captured)) {
      ProjectionTerms(pid) => pid
      ProjectionSlot(prep, si) =>
        match ev.projection_slot_term(prep, si) {
          ProjectionTerms(pid) => pid
          _ => fail("actual projection slot had no term")
        }
      _ => fail("actual projection failed")
    }
    assert_eq(captured, [expected])
    ev.list_wrap_origin_projection(origin, selected, captured).unwrap()
  }
  let same = choose(a, PlanPathDynamic(key), "meta")
  let wrong_path = choose(
    a,
    PlanPathField(FieldKey::new(Regular, "other", 0)),
    "other",
  )
  let wrong_owner = choose(
    b,
    PlanPathField(FieldKey::new(Regular, "meta", 0)),
    "meta",
  )
  assert_true(ev.list_exact_origin_projection(same, link))
  assert_false(ev.list_exact_origin_projection(wrong_path, link))
  assert_false(ev.list_exact_origin_projection(wrong_owner, link))
  assert_true(ev.plan_nodes[raw] is PStruct(_))
  assert_true(
    list_body_route_key(link) !=
    list_body_route_key({ ..link, reads: [["meta", "y"]], }),
  )
  assert_true(
    list_body_route_key(link) !=
    list_body_route_key({ ..link, track_ordinary: false, }),
  )
}

///|
test "5B R2 rendered dynamic same-origin passthrough and equal-value negatives" {
  let head = "#J:{meta:{x:*1|int,y:*2|int},other:{x:*1|int,y:*2|int}}\npick:\"meta\"\ncopy:{x:1,y:2}\nu:{xs?:[#J],xs:[for v in xs if v.meta.x>0 {v & {if true {meta:"
  let tail = "}}}]}\n"
  for rhs in ["v[pick]&{y:8}", "{v[pick],y:8}", "v[\"meta\"]&{y:8}"] {
    match b5b_u_list_elem_field(head + rhs + tail, 0, "meta") {
      Some(v) => {
        assert_eq(plan_test_field(v, "x"), Some(Int(1N)))
        assert_eq(plan_test_field(v, "y"), Some(Int(8N)))
      }
      _ => fail("same resolved origin path should pass")
    }
  }
  for
    rhs in [
      "v.other", "v.other&{y:8}", "{v.other,y:8}", "copy", "{copy}", "v.meta&{x:1}",
    ] {
    assert_true(b5b_any_error_contains(head + rhs + tail, "cannot add field x"))
  }
}

///|
fn c08_expected_conflict(src : String, name : String) -> Unit raise {
  let v = eval_source(src)
  assert_true(v.is_bottom())
  let errors = collect_errors(v)
  assert_eq(errors.length(), 1)
  assert_eq(errors[0].kind, SyntaxError)
  assert_eq(
    errors[0].message,
    "cannot have both alias and field with name \"\{name}\" in same scope",
  )
}

///|
test "C08 bare field declaration cannot capture a declaration let" {
  for
    src in [
      "u: {\n let x = \"x\"\n a: {x: 2}\n b: a[x]\n}\n", "u: {\n let x = 1\n a: {x: 2}\n b: a.x\n}\n",
      "u: {\n let x = 1\n a: {x: 2}\n b: x\n}\n", "u: {let x=1,a:x:2,b:x}\n", "u:{let x=1,a:{b:{x:2}},c:x}\n",
      "u:{let x=1,a:{x?:int},b:x}\n", "u: {let x=1,x:2,b:x}\n", "u: {x:2,let x=1,b:x}\n",
    ] {
    c08_expected_conflict(src, "x")
  }
}

///|
test "C08 legitimate lexical boundaries and initializer visibility" {
  for
    src in [
      "u:{let x=\"x\", a:{\"x\":2}, b:a[x]}\n", "u:{let x=\"x\", a:{(x):2}, b:a[x]}\n",
      "u:{a:{let x=1,b:x}, d:{x:2}}\n", "u:{let x=1, a:{let x=2,b:x}, b:x}\n", "u:{x:1,a:{x:2,b:x}}\n",
      "u:{let x={x:2}, b:x.x}\n", "u:{x:1,a:[for x in [2] {x}]}\n", "u:{x:1,a:{let x=2,b:x}}\n",
      "u:{let x=1,a:{x=\"y\":2,b:x},b:x}\n",
    ] {
    assert_false(eval_source(src).is_bottom())
  }
  c08_expected_conflict("u:{let x=1,a:{let x={x:2},b:x.x},b:x}\n", "x")
}

///|
test "C08 source lexical conflict is checked in inactive branches" {
  for
    src in [
      "u:{let x=1,a:{if false {x:2}},b:x}\n", "u:{let x=1,a:[for v in [] {{x:v}}],b:x}\n",
      "u:{let x=1,#D:{x:2},b:x}\n",
    ] {
    c08_expected_conflict(src, "x")
  }
}

///|
test "C08 file-local declarations are not a merged package collision scope" {
  let multi = eval_sources(["package p\nx:2\n", "package p\nlet x=1\nb:x\n"])
  assert_false(multi.is_bottom())
  assert_eq(plan_test_field(multi, "b"), Some(Int(1N)))
  let nested = eval_sources(["package p\nx:2\n", "package p\nu:{let x=1,b:x}\n"])
  assert_false(nested.is_bottom())
  let alias_other = eval_sources([
    "package p\nlet x=1\nb:x\n", "package p\nu:{x:2}\n",
  ])
  assert_false(alias_other.is_bottom())
}

///|
test "C08 conflict is independent of ordinary reference attribution" {
  let decls = b4c_parse_struct_decls("{let x=\"x\", a:{x:2}, b:a[x]}")
  let ctx = StaticCheckCtx::new(EvalBudget::new(EvalLimits::default()))
  let outcome = run_static_declaration_check_with_ctx(ctx, None, [], decls, [
    "u",
  ])
  assert_true(outcome.completed)
  assert_eq(outcome.errors.length(), 1)
  assert_eq(outcome.errors[0].path, ["u", "a"])
  assert_eq(ctx.declaration_conflicts.length(), 1)
  let ids = b4c_decl_let_ids(ctx, "x")
  assert_eq(ids.length(), 1)
  assert_true(ctx.usages[ids[0]].referenced)
}
