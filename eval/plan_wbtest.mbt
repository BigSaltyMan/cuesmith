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
