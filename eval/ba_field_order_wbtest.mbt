///|
// BA01: check effective CUE data, not the ordering of object keys in a serializer.
fn ba_order_field(v : Value, name : String) -> Value raise {
  match v {
    Struct(s) =>
      for f in s.fields {
        if f.kind == Regular && f.name == name {
          return f.value
        }
      }
    _ => ()
  }
  fail("missing regular key \{name}")
}

///|
fn ba_order_keys(v : Value) -> Array[String] raise {
  match v {
    List(xs) =>
      xs.elems.map(fn(item) raise {
        match item {
          String(s) => s
          _ => fail("non-string observed key")
        }
      })
    _ => fail("observation not a list")
  }
}

///|
fn ba_order_snapshot(v : Value) -> Array[String] raise {
  assert_true(collect_errors(v).is_empty())
  match v {
    Struct(s) => {
      let out : Array[String] = []
      for f in s.iteration_fields() {
        if f.kind == Regular && f.constraint == Normal {
          out.push(f.name)
        }
      }
      out
    }
    _ => fail("observation not a struct")
  }
}

///|
fn ba_order_check(
  src : String,
  keys : Array[String],
  vals : Array[Value],
) -> Unit raise {
  let v = eval_source(src)
  assert_true(collect_errors(v).is_empty())
  let obs = ba_order_field(v, "obs")
  assert_eq(ba_order_keys(ba_order_field(obs, "keys")), keys)
  assert_eq(ba_order_field(obs, "vals"), List({ elems: vals, tail: None, }))
  assert_eq(ba_order_field(obs, "first"), vals[0])
}

///|
test "BA01 W03 repeated contributions and latent optional slots" {
  ba_order_check(
    (
      #|s:{z?:int,a:2}
      #|s:{b:3,z:1}
      #|obs: {keys: [for k, _ in s {k}], vals: [for _, v in s {v}], first: [for _, v in s {v}][0]}
    ),
    ["z", "a", "b"],
    [Int(1N), Int(2N), Int(3N)],
  )
  ba_order_check(
    (
      #|s:{b:3,z:1}
      #|s:{z?:int,a:2}
      #|obs: {keys: [for k, _ in s {k}], vals: [for _, v in s {v}], first: [for _, v in s {v}][0]}
    ),
    ["b", "z", "a"],
    [Int(3N), Int(1N), Int(2N)],
  )
}

///|
test "BA01 W04 multi-source dynamic contributions and reverse operand order" {
  let common =
    #|lab:"d"
    #|oth:"e"
    #|baseA:{z:1,(lab):4,a:2}
    #|baseB:{q:3,(oth):5,b:2}
  let out = "\nobs: {keys: [for k, _ in s {k}], vals: [for _, v in s {v}], first: [for _, v in s {v}][0]}\n"
  ba_order_check(
    common + "\ns:baseA&baseB" + out,
    ["z", "a", "q", "b", "d", "e"],
    [Int(1N), Int(2N), Int(3N), Int(2N), Int(4N), Int(5N)],
  )
  ba_order_check(
    common + "\ns:baseB&baseA" + out,
    ["q", "b", "z", "a", "e", "d"],
    [Int(3N), Int(2N), Int(1N), Int(2N), Int(5N), Int(4N)],
  )
}

///|
test "BA01 W05 conditional embedding is not ordinary embedding" {
  let common =
    #|lab:"d"
    #|oth:"e"
    #|baseA:{z:1,(lab):4,a:2}
    #|baseB:{q:3,(oth):5,b:2}
  let out = "\nobs: {keys: [for k, _ in s {k}], vals: [for _, v in s {v}], first: [for _, v in s {v}][0]}\n"
  ba_order_check(
    common + "\ns:{if true {baseA},x:7}&baseB" + out,
    ["x", "q", "b", "e", "z", "a", "d"],
    [Int(7N), Int(3N), Int(2N), Int(5N), Int(1N), Int(2N), Int(4N)],
  )
  ba_order_check(
    common + "\ns:{baseA,x:7}&baseB" + out,
    ["z", "a", "x", "q", "b", "d", "e"],
    [Int(1N), Int(2N), Int(7N), Int(3N), Int(2N), Int(4N), Int(5N)],
  )
}

///|
test "BA01 W07 nested conditional phase and empty-loop static vs computed slot" {
  ba_order_check(
    (
      #|s:{z:1,if true{b:2,if true{c:6}},a:3}
      #|obs: {keys: [for k, _ in s {k}], vals: [for _, v in s {v}], first: [for _, v in s {v}][0]}
    ),
    ["z", "b", "a", "c"],
    [Int(1N), Int(2N), Int(3N), Int(6N)],
  )
  ba_order_check(
    (
      #|s:{for v in [] {b:2},z:1,a:3,b:2}
      #|obs: {keys: [for k, _ in s {k}], vals: [for _, v in s {v}], first: [for _, v in s {v}][0]}
    ),
    ["b", "z", "a"],
    [Int(2N), Int(1N), Int(3N)],
  )
  ba_order_check(
    (
      #|lab:"b"
      #|s:{for v in [] {(lab):2},z:1,a:3,b:2}
      #|obs: {keys: [for k, _ in s {k}], vals: [for _, v in s {v}], first: [for _, v in s {v}][0]}
    ),
    ["z", "a", "b"],
    [Int(1N), Int(3N), Int(2N)],
  )
}

///|
fn ba_order_clean(ev : Evaluator) -> Unit raise {
  assert_eq(ev.budget.current_depth(), 0)
  assert_true(ev.active_keys.is_empty())
  assert_true(ev.host_frames.is_empty())
  assert_true(ev.list_frames.is_empty())
  assert_true(ev.effective_list_building.is_empty())
  assert_false(ev.plan_pending)
  assert_true(ev.budget.matcher_fatal_trap is None)
}

///|
fn ba_order_session(src : String, label : String) -> SchemaSession raise {
  let root = SchemaSession::from_sources([src], EvalConfig::default())
    .validate_schema()
    .unwrap()
  let parent = root.select_def(label, Def).unwrap()
  assert_true(parent.schema_plan is Some(_))
  parent
}

///|
test "BA01 W06 W11 W12 same schema parent instantiation conflict recovery and file/expr entry" {
  // Official witness: w06-session.cue and w11-conflict.cue
  let parent = ba_order_session("#D: {p?: int, ...}", "#D")
  let one = parent.unify_expr(@syntax.parse_expr("{z:1,x:2}").unwrap())
  let ov = one.resolve_for_concrete()
  assert_eq(ba_order_snapshot(ov), ["z", "x"])
  ba_order_clean(parent.ev)
  let two = parent.unify_file(@syntax.parse_file("x:2\nz:1").unwrap())
  let tv = two.resolve_for_concrete()
  assert_eq(ba_order_snapshot(tv), ["x", "z"])
  assert_true(ov == tv)
  ba_order_clean(parent.ev)
  let failure = parent
    .unify_expr(@syntax.parse_expr("{p:\"bad\", x:2,z:1}").unwrap())
    .resolve_for_concrete()
  assert_false(collect_errors(failure).is_empty())
  assert_true(
    collect_errors(failure)
    .iter()
    .any(fn(err) { err.kind == TypeConflict || err.kind == ValueConflict }),
  )
  ba_order_clean(parent.ev)
  let three = parent
    .unify_expr(@syntax.parse_expr("{z:1,x:2,p:3}").unwrap())
    .resolve_for_concrete()
  assert_eq(ba_order_snapshot(three), ["p", "z", "x"])
  assert_eq(ba_order_snapshot(one.resolve_for_concrete()), ["z", "x"])
  assert_eq(ba_order_snapshot(two.resolve_for_concrete()), ["x", "z"])
  ba_order_clean(parent.ev)
}

///|
test "BA01 W09 selected branch snapshots never borrow a different arm order" {
  let src = "#Choice: ({tag:\"L\", z:1,a:2}|{a:2,z:1,tag:\"R\"})"
  let parent = ba_order_session(src, "#Choice")
  let right = parent.unify_expr(@syntax.parse_expr("{tag:\"R\"}").unwrap())
  let left = parent.unify_expr(@syntax.parse_expr("{tag:\"L\"}").unwrap())
  assert_eq(ba_order_snapshot(right.resolve_for_concrete()), ["tag", "a", "z"])
  assert_eq(ba_order_snapshot(left.resolve_for_concrete()), ["tag", "z", "a"])
  let rejected = parent.unify_expr(
    @syntax.parse_expr("{tag:\"none\"}").unwrap(),
  )
  assert_false(collect_errors(rejected.resolve_for_concrete()).is_empty())
  ba_order_clean(parent.ev)
  // Warm the same plans in reverse order after a failed branch.
  assert_eq(ba_order_snapshot(left.resolve_for_concrete()), ["tag", "z", "a"])
  assert_eq(ba_order_snapshot(right.resolve_for_concrete()), ["tag", "a", "z"])
  ba_order_clean(parent.ev)
  // A genuine list comprehension checks the defaulted equal-valued branch.
  ba_order_check(
    (
      #|aa:{z:1,a:2}
      #|bb:{a:2,z:1}
      #|s:aa | *bb
      #|obs:{keys:[for k,_ in s{k}], vals:[for _,v in s{v}], first:[for _,v in s{v}][0]}
    ),
    ["a", "z"],
    [Int(2N), Int(1N)],
  )
}

///|
test "BA01 W10 W12 identical structure across warm/cold projections and reversed evaluation order" {
  let p = @syntax.parse_file(
    (
      #|a:{z:1,x:2}
      #|b:{x:2,z:1}
      #|ak:[for k,_ in a{k}]
      #|bk:[for k,_ in b{k}]
    ),
  ).unwrap()
  let expr_a = @syntax.parse_expr("ak").unwrap()
  let expr_b = @syntax.parse_expr("bk").unwrap()
  let ev = Evaluator::new_with_config(EvalConfig::default())
  let warm_scope = ev.new_scope(None)
  let warm = ev.eval_struct_decls_in_scope(warm_scope, p.decls, None)
  assert_true(collect_errors(warm).is_empty())
  // Same registered Scope and Evaluator: explicitly reuse the existing field
  // groups, not merely rebuild an equivalent source in the same process.
  assert_eq(ba_order_keys(ev.eval_expr_in_scope(warm_scope, expr_b)), ["x", "z"])
  assert_eq(ba_order_keys(ev.eval_expr_in_scope(warm_scope, expr_a)), ["z", "x"])
  assert_eq(ba_order_keys(ev.eval_expr_in_scope(warm_scope, expr_b)), ["x", "z"])
  ba_order_clean(ev)
  for _ in 0..<2 {
    assert_eq(ba_order_keys(ev.eval_files_expr_impl([p], expr_b)), ["x", "z"])
    assert_eq(ba_order_keys(ev.eval_files_expr_impl([p], expr_a)), ["z", "x"])
    assert_eq(ba_order_keys(ev.eval_files_expr_impl([p], expr_b)), ["x", "z"])
    ba_order_clean(ev)
  }
  assert_eq(
    ba_order_keys(
      SchemaSession::from_files_expr([p], expr_a, EvalConfig::default()).resolve_for_concrete(),
    ),
    ["z", "x"],
  )
  let ev2 = Evaluator::new_with_config(EvalConfig::default())
  assert_eq(ba_order_keys(ev2.eval_files_expr_impl([p], expr_a)), ["z", "x"])
  assert_eq(ba_order_keys(ev2.eval_files_expr_impl([p], expr_b)), ["x", "z"])
  ba_order_clean(ev2)
  let standalone = @syntax.parse_expr(
    "{let s={z:1,(\"d\"):4,x:2}, out:[for k,_ in s{k}]}.out",
  ).unwrap()
  assert_eq(ba_order_keys(eval_expr(standalone)), ["z", "x", "d"])
}

///|
test "BA01 W11 depth guard unwinds then uses the same evaluator" {
  let limits : EvalLimits = { ..EvalLimits::default(), max_depth: 24, }
  let ev = Evaluator::new_with_config(EvalConfig::new(limits~))
  let deep = StringBuilder()
  for _ in 0..<40 {
    deep.write_string("{z:{x:")
  }
  deep.write_string("1")
  for _ in 0..<40 {
    deep.write_string("}, a:2}")
  }
  let bad = ev.eval_expr_in_scope(
    ev.new_scope(None),
    @syntax.parse_expr(deep.to_string()).unwrap(),
  )
  assert_true(
    collect_errors(bad).iter().any(fn(err) { err.kind == ResourceLimit }),
  )
  ba_order_clean(ev)
  assert_eq(
    ba_order_keys(
      ev.eval_expr_in_scope(
        ev.new_scope(None),
        @syntax.parse_expr("[for k,_ in {z:1,x:2}{k}]").unwrap(),
      ),
    ),
    ["z", "x"],
  )
  ba_order_clean(ev)
  let failing = ev.eval_expr_in_scope(
    ev.new_scope(None),
    @syntax.parse_expr("[for k,_ in ({z:1,x:2}&{x:3}){k}]").unwrap(),
  )
  assert_false(collect_errors(failing).is_empty())
  ba_order_clean(ev)
  assert_eq(
    ba_order_keys(
      ev.eval_expr_in_scope(
        ev.new_scope(None),
        @syntax.parse_expr("[for k,_ in {x:2,z:1}{k}]").unwrap(),
      ),
    ),
    ["x", "z"],
  )
  ba_order_clean(ev)
}

///|
test "BA01 W13 derived slices indexes strings and values" {
  let v = eval_source(
    (
      #|items:[{z:1,x:2},{x:2,z:1},{b:3,a:4}]
      #|slice:items[0:2]
      #|take:slice[1]
      #|keys:[for k,_ in take{k}]
      #|strings:[for k,_ in take {"p"+k}]
      #|vals:[for _,v in slice[0]{v}]
      #|obs:{k:keys,text:strings,v:vals,first:vals[0],piece:strings[0:1]}
    ),
  )
  assert_true(collect_errors(v).is_empty())
  let o = ba_order_field(v, "obs")
  assert_eq(ba_order_keys(ba_order_field(o, "k")), ["x", "z"])
  assert_eq(ba_order_keys(ba_order_field(o, "text")), ["px", "pz"])
  assert_eq(ba_order_keys(ba_order_field(o, "piece")), ["px"])
  assert_eq(
    ba_order_field(o, "v"),
    List({ elems: [Int(1N), Int(2N)], tail: None, }),
  )
  assert_eq(ba_order_field(o, "first"), Int(1N))
}

///|
test "BA01 W14 canonical labels remain deduplicated and closed structs reject additions" {
  let v = eval_source(
    (
      #|s: close({"x":1,z:2,x:1,"_h":4,_h:5})
      #|obs:[for k,v in s {"\(k):\(v)"}]
    ),
  )
  assert_true(collect_errors(v).is_empty())
  assert_eq(ba_order_keys(ba_order_field(v, "obs")), ["x:1", "z:2", "_h:4"])
  let bad = eval_source(
    (
      #|s:close({z:1,x:2}) & {extra:3}
      #|obs:[for k,_ in s{k}]
    ),
  )
  assert_false(collect_errors(bad).is_empty())
  // Identical regular string keys are equal independent of iteration order.
  let a = eval_source("{z:1,x:2}")
  let b = eval_source("{x:2,\"z\":1}")
  assert_true(collect_errors(a).is_empty() && collect_errors(b).is_empty())
  assert_true(a == b)
  assert_eq(ba_order_snapshot(a), ["z", "x"])
  assert_eq(ba_order_snapshot(b), ["x", "z"])
}

///|
test "BA01 import phase provenance is not value or observed-order equality" {
  let first = @syntax.parse_file(
    (
      #|package lib
      #|label: "d"
      #|Late:   {z:1,(label):4,_x:2,a:_x}
      #|Nested: {y: {z:1,(label):4,a:2}}
      #|Single: {(label):4}
      #|OffOne: {if false {ghost:1}}
      #|OffTwo: {if false {z:1}}
      #|Empty: {}
    ),
  ).unwrap()
  let other = @syntax.parse_file(
    (
      #|package lib
      #|Fixed: {z:1,a:2,d:4}
      #|One: {d:4}
    ),
  ).unwrap()
  let mid = @syntax.parse_file(
    (
      #|package mid
      #|import "example.org/reg/lib"
      #|F: lib.Fixed
      #|L: lib.Late
      #|N: lib.Nested
      #|O: lib.One
      #|S: lib.Single
      #|A: lib.OffOne
      #|B: lib.OffTwo
      #|E: lib.Empty
    ),
  ).unwrap()
  let app = @syntax.parse_file(
    (
      #|package app
      #|import "example.org/reg/mid"
      #|fixed:  [for k,_ in (mid.F & {q:3}) {k}]
      #|late:   [for k,_ in (mid.L & {q:3}) {k}]
      #|nested: [for k,_ in (mid.N.y & {q:3}) {k}]
      #|fixed2: [for k,_ in (mid.F & {q:3}) {k}]
      #|one:    [for k,_ in (mid.O & {q:3}) {k}]
      #|single: [for k,_ in (mid.S & {q:3}) {k}]
      #|offOne: [for k,_ in (mid.A & {q:3,ghost:1,z:1}) {k}]
      #|offTwo: [for k,_ in (mid.B & {q:3,ghost:1,z:1}) {k}]
      #|empty:  [for k,_ in (mid.E & {q:3,ghost:1,z:1}) {k}]
    ),
  ).unwrap()
  let deps : Array[PackageUnit] = [
    {
      import_path: "example.org/reg/lib",
      pkg_name: "lib",
      files: [first, other],
    },
    { import_path: "example.org/reg/mid", pkg_name: "mid", files: [mid], },
  ]
  let got = eval_package_graph_with_config(deps, [app], EvalConfig::new())
  assert_true(collect_errors(got).is_empty())
  for name in ["fixed", "fixed2"] {
    assert_eq(ba_order_keys(ba_order_field(got, name)), ["z", "a", "d", "q"])
  }
  for name in ["late", "nested"] {
    assert_eq(ba_order_keys(ba_order_field(got, name)), ["z", "a", "q", "d"])
  }
  assert_eq(ba_order_keys(ba_order_field(got, "one")), ["d", "q"])
  assert_eq(ba_order_keys(ba_order_field(got, "single")), ["q", "d"])
  assert_eq(ba_order_keys(ba_order_field(got, "offOne")), ["ghost", "q", "z"])
  assert_eq(ba_order_keys(ba_order_field(got, "offTwo")), ["z", "q", "ghost"])
  assert_eq(ba_order_keys(ba_order_field(got, "empty")), ["q", "ghost", "z"])
}

///|
test "BA01 detached registration outlives its evaluator and does not own its scope" {
  let first = @syntax.parse_file(
    "package good\nkey:\"m\"\nV:{(key):2}\nStatic:{m:2}",
  ).unwrap()
  let again = @syntax.parse_file("package bad\nv:1 & 2").unwrap()
  let ev = Evaluator::new_with_config(EvalConfig::new())
  let dep : PackageUnit = {
    import_path: "example.org/good",
    pkg_name: "good",
    files: [first],
  }
  assert_true(ev.preload_package_deps([dep], Map([])) is Ok(_))
  let saved = ev.imported_packages["example.org/good:good"]
  let own = ba_order_field(saved, "V")
  let copied = clone_value_detached(own, 128, 10000)
  let fixed = ba_order_field(saved, "Static")
  let bad : PackageUnit = {
    import_path: "example.org/bad",
    pkg_name: "bad",
    files: [again],
  }
  assert_true(ev.preload_package_deps([bad], Map([])) is Err(_))
  // Public raw unification has no evaluator registry to consult.
  let other = eval_source("{a:6}")
  assert_eq(
    ba_order_snapshot(
      unify(copied, other, EvalBudget::new(EvalLimits::default())),
    ),
    ["a", "m"],
  )
  assert_eq(
    ba_order_snapshot(
      unify(fixed, other, EvalBudget::new(EvalLimits::default())),
    ),
    ["m", "a"],
  )
}

///|
test "BA01 repeated unification never multiplies retained phase occurrences" {
  let base = eval_source("{(\"d\"):1,z:2}")
  let mut repeated = base
  for _ in 0..<22 {
    repeated = unify(repeated, repeated, EvalBudget::new(EvalLimits::default()))
  }
  guard repeated is Struct(s) else { fail("expected struct") }
  guard s.iteration_order.registration is Some(arcs) else {
    fail("phase missing")
  }
  let mut labels = 0
  let mut total = 0
  let work = arcs.events.copy()
  while work.pop() is Some(node) {
    total = total + 1
    match node {
      FrozenLabel(_, _) => labels = labels + 1
      FrozenDynamic(xs) | FrozenYield(xs) | FrozenLate(xs) =>
        for x in xs {
          work.push(x)
        }
    }
  }
  assert_eq(labels, 2)
  assert_true(total <= 5)
  let combined = unify(
    repeated,
    eval_source("{a:6}"),
    EvalBudget::new(EvalLimits::default()),
  )
  assert_eq(ba_order_snapshot(combined), ["z", "a", "d"])
}
