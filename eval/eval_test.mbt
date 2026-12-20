///|
fn lookup_regular_field(val : @eval.Value, name : String) -> @eval.Value? {
  match val {
    Struct(s) =>
      for f in s.fields {
        if f.kind == Regular && f.name == name {
          return Some(f.value)
        }
      }
    _ => ()
  }
  None
}

///|
fn eval_expr_src(src : String, limits? : @eval.EvalLimits) -> @eval.Value {
  match @syntax.parse_expr(src) {
    Err(err) => @eval.bottom_err(SyntaxError, err.message(), span=err.span())
    Ok(expr) =>
      match limits {
        Some(lim) => @eval.eval_expr(expr, limits=lim)
        None => @eval.eval_expr(expr)
      }
  }
}

///|
test "eval scalars, SI/IEC ints, floats, strings, bytes, interpolations" {
  let src =
    #|n_null: null
    #|b_t: true
    #|b_f: false
    #|i_dec: 42
    #|i_hex: 0xff
    #|i_si: 1.5K
    #|i_iec: 2Mi
    #|f_val: 3.5
    #|s_val: "hello"
    #|by_val: 'abc'
    #|name: "moon"
    #|port: 8080
    #|interp_s: "svc=\(name):\(port)"
    #|interp_b: 'id=\(name)-\(port)'
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  assert_eq(lookup_regular_field(v, "n_null"), Some(Null))
  assert_eq(lookup_regular_field(v, "b_t"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "b_f"), Some(Bool(false)))
  assert_eq(lookup_regular_field(v, "i_dec"), Some(Int(BigInt::from_int(42))))
  assert_eq(lookup_regular_field(v, "i_hex"), Some(Int(BigInt::from_int(255))))
  assert_eq(lookup_regular_field(v, "i_si"), Some(Int(BigInt::from_int(1500))))
  assert_eq(
    lookup_regular_field(v, "i_iec"),
    Some(Int(BigInt::from_int(2_097_152))),
  )
  assert_eq(lookup_regular_field(v, "f_val"), Some(@eval.Value::float(3.5)))
  assert_eq(lookup_regular_field(v, "s_val"), Some(String("hello")))
  assert_eq(lookup_regular_field(v, "by_val"), Some(Bytes(b"abc")))
  assert_eq(lookup_regular_field(v, "interp_s"), Some(String("svc=moon:8080")))
  assert_eq(lookup_regular_field(v, "interp_b"), Some(Bytes(b"id=moon-8080")))
  assert_eq(@eval.eval_source("_"), Top)
}

///|
test "eval arithmetic, negative div/mod vs quo/rem, logic, comparison" {
  let src =
    #|add_i: 10 + 5
    #|sub_i: 10 - 25
    #|mul_i: 6 * 7
    #|div_f: 5 / 2
    #|mix_add: 1 + 2.5
    #|s_cat: "a" + "b"
    #|s_rep: "ab" * 3
    #|b_cat: 'a' + 'b'
    #|b_rep: 'xy' * 2
    #|l_rep: [1, 2] * 2
    #|e_div1: -5 div 3
    #|e_mod1: -5 mod 3
    #|e_div2: -5 div -3
    #|e_mod2: -5 mod -3
    #|t_quo1: -5 quo 3
    #|t_rem1: -5 rem 3
    #|t_quo2: -5 quo -3
    #|t_rem2: -5 rem -3
    #|t_quo3: 5 quo -3
    #|t_rem3: 5 rem -3
    #|eq_num: 1 == 1.0
    #|neq_num: 1 != 2
    #|cmp_lt: 2 < 2.5
    #|cmp_str: "apple" < "banana"
    #|log_or: false || true
    #|log_and: true && false
    #|log_not: !false
    #|neg_i: -42
    #|pos_f: +1.5
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  assert_eq(lookup_regular_field(v, "add_i"), Some(Int(BigInt::from_int(15))))
  assert_eq(lookup_regular_field(v, "sub_i"), Some(Int(BigInt::from_int(-15))))
  assert_eq(lookup_regular_field(v, "mul_i"), Some(Int(BigInt::from_int(42))))
  assert_eq(lookup_regular_field(v, "div_f"), Some(@eval.Value::float(2.5)))
  assert_eq(lookup_regular_field(v, "mix_add"), Some(@eval.Value::float(3.5)))
  assert_eq(lookup_regular_field(v, "s_cat"), Some(String("ab")))
  assert_eq(lookup_regular_field(v, "s_rep"), Some(String("ababab")))
  assert_eq(lookup_regular_field(v, "b_cat"), Some(Bytes(b"ab")))
  assert_eq(lookup_regular_field(v, "b_rep"), Some(Bytes(b"xyxy")))
  let list_add_err = @eval.eval_source("l_cat: [1, 2] + [3]")
  assert_true(list_add_err.is_bottom())
  assert_eq(list_add_err.errors()[0].kind, InvalidOp)
  assert_eq(
    lookup_regular_field(v, "l_rep"),
    Some(
      List({
        elems: [
          Int(BigInt::from_int(1)),
          Int(BigInt::from_int(2)),
          Int(BigInt::from_int(1)),
          Int(BigInt::from_int(2)),
        ],
        tail: None,
      }),
    ),
  )
  // Euclidean div/mod: remainder always >= 0
  assert_eq(lookup_regular_field(v, "e_div1"), Some(Int(BigInt::from_int(-2))))
  assert_eq(lookup_regular_field(v, "e_mod1"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(v, "e_div2"), Some(Int(BigInt::from_int(2))))
  assert_eq(lookup_regular_field(v, "e_mod2"), Some(Int(BigInt::from_int(1))))
  // Truncated quo/rem: remainder has dividend's sign
  assert_eq(lookup_regular_field(v, "t_quo1"), Some(Int(BigInt::from_int(-1))))
  assert_eq(lookup_regular_field(v, "t_rem1"), Some(Int(BigInt::from_int(-2))))
  assert_eq(lookup_regular_field(v, "t_quo2"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(v, "t_rem2"), Some(Int(BigInt::from_int(-2))))
  assert_eq(lookup_regular_field(v, "t_quo3"), Some(Int(BigInt::from_int(-1))))
  assert_eq(lookup_regular_field(v, "t_rem3"), Some(Int(BigInt::from_int(2))))
  assert_eq(lookup_regular_field(v, "eq_num"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "neq_num"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "cmp_lt"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "cmp_str"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "log_or"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "log_and"), Some(Bool(false)))
  assert_eq(lookup_regular_field(v, "log_not"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "neg_i"), Some(Int(BigInt::from_int(-42))))
  assert_eq(lookup_regular_field(v, "pos_f"), Some(@eval.Value::float(1.5)))
  // Division by zero & negative repeat
  let div0 = eval_expr_src("10 div 0")
  assert_true(div0.is_bottom())
  assert_eq(div0.errors()[0].kind, InvalidOp)
  let slash0 = eval_expr_src("1 / 0")
  assert_true(slash0.is_bottom())
  assert_eq(slash0.errors()[0].kind, InvalidOp)
  let neg_rep = eval_expr_src("\"a\" * -1")
  assert_true(neg_rep.is_bottom())
  assert_eq(neg_rep.errors()[0].kind, InvalidOp)
}

///|
test "eval bounds, regex, lists, selectors, indexing, and slicing" {
  let src =
    #|port: int & >=1 & <=65535 & 8080
    #|narrow: int & >=1.5 & <4.2 & 3
    #|bad_narrow: int & >=1.5 & <4.2
    #|rx_ok: =~"^[a-z]+$" & !~"bad" & "hello"
    #|rx_bool1: "hello123" =~ "[0-9]+"
    #|rx_bool2: "hello" !~ "[0-9]+"
    #|obj: {
    #|  a: 10
    #|  "k-v": 20
    #|  _hidden: 30
    #|  #D: { z: 99 }
    #|}
    #|sel_a: obj.a
    #|sel_q: obj."k-v"
    #|sel_h: obj._hidden
    #|sel_d: obj.#D.z
    #|idx_s: obj["k-v"]
    #|xs: [10, 20, 30, 40]
    #|xs_1: xs[1]
    #|xs_slice: xs[1:3]
    #|open_l: [1, ...int]
    #|open_idx: open_l[5]
    #|open_unify: [1, ...int] & [1, 2, 3]
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  assert_eq(lookup_regular_field(v, "port"), Some(Int(BigInt::from_int(8080))))
  assert_eq(lookup_regular_field(v, "narrow"), Some(Int(BigInt::from_int(3))))
  assert_eq(
    lookup_regular_field(v, "bad_narrow"),
    Some(
      NumKind({
        kind: Int,
        lower: Some((Int(BigInt::from_int(2)), true)),
        upper: Some((Int(BigInt::from_int(4)), true)),
        excluded: [],
      }),
    ),
  )
  assert_eq(lookup_regular_field(v, "rx_ok"), Some(String("hello")))
  assert_eq(lookup_regular_field(v, "rx_bool1"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "rx_bool2"), Some(Bool(true)))
  assert_eq(lookup_regular_field(v, "sel_a"), Some(Int(BigInt::from_int(10))))
  assert_eq(lookup_regular_field(v, "sel_q"), Some(Int(BigInt::from_int(20))))
  assert_eq(lookup_regular_field(v, "sel_h"), Some(Int(BigInt::from_int(30))))
  assert_eq(lookup_regular_field(v, "sel_d"), Some(Int(BigInt::from_int(99))))
  assert_eq(lookup_regular_field(v, "idx_s"), Some(Int(BigInt::from_int(20))))
  assert_eq(lookup_regular_field(v, "xs_1"), Some(Int(BigInt::from_int(20))))
  assert_eq(
    lookup_regular_field(v, "xs_slice"),
    Some(
      List({
        elems: [Int(BigInt::from_int(20)), Int(BigInt::from_int(30))],
        tail: None,
      }),
    ),
  )
  assert_eq(
    lookup_regular_field(v, "open_idx"),
    Some(NumKind(@eval.NumBounds::of_kind(Int))),
  )
  assert_eq(
    lookup_regular_field(v, "open_unify"),
    Some(
      List({
        elems: [
          Int(BigInt::from_int(1)),
          Int(BigInt::from_int(2)),
          Int(BigInt::from_int(3)),
        ],
        tail: None,
      }),
    ),
  )
  let bad_rx = @eval.eval_source("x: =~\"^a\" & \"bbb\"")
  assert_true(bad_rx.is_bottom())
  assert_eq(bad_rx.errors()[0].kind, RegexConflict)
  assert_eq(bad_rx.errors()[0].path, ["x"])
}

///|
test "eval forward refs, let, aliases, chained labels, dynamic labels, multi-source" {
  let src =
    #|a: b + 1
    #|b: 2
    #|server: #Server & { host: "localhost", port: 8080 }
    #|#Server: {
    #|  host: string
    #|  port: int
    #|}
    #|nested_ref: box.x + 5
    #|box: { x: 10 }
    #|let factor = 3
    #|scaled: b * factor
    #|X=orig: 7
    #|from_alias: X + 1
    #|self_ref: S={ p: 4, q: S.p + 6 }
    #|deep: mid: leaf: 99
    #|deep_val: deep.mid.leaf
    #|k: "dyn"
    #|(k): 11
    #|"\(k)_2": 22
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  assert_eq(lookup_regular_field(v, "a"), Some(Int(BigInt::from_int(3))))
  assert_eq(
    lookup_regular_field(v, "nested_ref"),
    Some(Int(BigInt::from_int(15))),
  )
  assert_eq(lookup_regular_field(v, "scaled"), Some(Int(BigInt::from_int(6))))
  assert_eq(
    lookup_regular_field(v, "from_alias"),
    Some(Int(BigInt::from_int(8))),
  )
  assert_eq(
    lookup_regular_field(v, "deep_val"),
    Some(Int(BigInt::from_int(99))),
  )
  assert_eq(lookup_regular_field(v, "dyn"), Some(Int(BigInt::from_int(11))))
  assert_eq(lookup_regular_field(v, "dyn_2"), Some(Int(BigInt::from_int(22))))
  match lookup_regular_field(v, "self_ref") {
    Some(sr) =>
      assert_eq(lookup_regular_field(sr, "q"), Some(Int(BigInt::from_int(10))))
    None => fail("expected self_ref struct")
  }
  // Multi-source: shared package fields/defs, file-scoped let
  let base =
    #|let offset = 100
    #|#Cfg: { port: int }
    #|base_port: offset + 80
  let overlay =
    #|svc: #Cfg & { port: base_port }
  let merged = @eval.eval_sources([base, overlay])
  assert_false(merged.is_bottom())
  assert_eq(
    lookup_regular_field(merged, "base_port"),
    Some(Int(BigInt::from_int(180))),
  )
  match lookup_regular_field(merged, "svc") {
    Some(svc) =>
      assert_eq(
        lookup_regular_field(svc, "port"),
        Some(Int(BigInt::from_int(180))),
      )
    None => fail("expected svc struct")
  }
  // File-scoped let must NOT leak across files
  let leak = @eval.eval_sources(["let secret = 1\na: secret", "b: secret"])
  assert_true(leak.is_bottom())
  assert_eq(leak.errors()[0].kind, UndefinedRef)
  assert_eq(leak.errors()[0].path, ["b"])
  // Separate file closedness conjunct: file 1 embeds closed #A, file 2 adds extra field
  let closed_f1 =
    #|#A: { a: int }
    #|#A
    #|a: 1
  let closed_f2 = "extra: 2"
  let cross_closed = @eval.eval_sources([closed_f1, closed_f2])
  assert_true(cross_closed.is_bottom())
  assert_eq(cross_closed.errors()[0].kind, FieldNotAllowed)
  assert_eq(cross_closed.errors()[0].path, ["extra"])
}

///|
test "eval closedness end-to-end: defs, close(), ellipsis, patterns, embedding OR vs AND" {
  // #A & { extra: 1 } -> FieldNotAllowed with exact path ["x", "extra"]
  let bad_extra = @eval.eval_source(
    (
      #|#A: { a: int, nested: { p: int } }
      #|x: #A & { a: 1, nested: { p: 2 }, extra: 1 }
    ),
  )
  assert_true(bad_extra.is_bottom())
  assert_eq(bad_extra.errors()[0].kind, FieldNotAllowed)
  assert_eq(bad_extra.errors()[0].path, ["x", "extra"])
  // Recursive closure inside #A rejects nested extra field
  let bad_nested = @eval.eval_source(
    (
      #|#A: { nested: { p: int } }
      #|x: #A & { nested: { p: 1, q: 2 } }
    ),
  )
  assert_true(bad_nested.is_bottom())
  assert_eq(bad_nested.errors()[0].kind, FieldNotAllowed)
  assert_eq(bad_nested.errors()[0].path, ["x", "nested", "q"])
  // Embedding-group OR: { #A, b: int } allows a and b, rejects c
  let embed_ok = @eval.eval_source(
    (
      #|#A: { a: int }
      #|#Ext: { #A, b: int }
      #|ok: #Ext & { a: 1, b: 2 }
    ),
  )
  assert_false(embed_ok.is_bottom())
  let embed_bad_c = @eval.eval_source(
    (
      #|#A: { a: int }
      #|#Ext: { #A, b: int }
      #|bad: #Ext & { a: 1, b: 2, c: 3 }
    ),
  )
  assert_true(embed_bad_c.is_bottom())
  assert_eq(embed_bad_c.errors()[0].kind, FieldNotAllowed)
  assert_eq(embed_bad_c.errors()[0].path, ["bad", "c"])
  // Conjunction #A & { b: int } rejects b!
  let and_bad_b = @eval.eval_source(
    (
      #|#A: { a: int }
      #|bad: #A & { b: int }
    ),
  )
  assert_true(and_bad_b.is_bottom())
  assert_eq(and_bad_b.errors()[0].kind, FieldNotAllowed)
  assert_eq(and_bad_b.errors()[0].path, ["bad", "b"])
  // #A & #B AND closedness rejects non-overlapping required fields, allows shared
  let ab_conflict = @eval.eval_source(
    (
      #|#A: { a: int }
      #|#B: { b: int }
      #|x: #A & #B
    ),
  )
  assert_true(ab_conflict.is_bottom())
  assert_eq(ab_conflict.errors()[0].kind, FieldNotAllowed)
  let ab_overlap = @eval.eval_source(
    (
      #|#A: { a: int, b?: int }
      #|#B: { a?: int, b: int }
      #|x: #A & #B & { a: 1, b: 2 }
    ),
  )
  assert_false(ab_overlap.is_bottom())
  // close({...}), ellipsis (...), pattern constraints, hidden/def exempt, optional & required
  let features = @eval.eval_source(
    (
      #|#OpenDef: { a: int, ... }
      #|open_ok: #OpenDef & { a: 1, any_extra: "ok" }
      #|#Map: { [string]: int }
      #|map_ok: #Map & { foo: 1, bar: 2 }
      #|#App: { [=~"^app-"]: string }
      #|app_ok: #App & { "app-web": "running" }
      #|#Named: { [K=string]: { name: K, port: int } }
      #|aliased: { [K=string]: { name: K, port: int }, web: { port: 80 } }
      #|#Closed: { a: int, opt?: string, req!: int }
      #|with_exempt: #Closed & { a: 1, req: 2, _h: "ok", #Sub: { z: 1 } }
      #|explicit_close: close({ x: int }) & { x: 10 }
    ),
  )
  assert_false(features.is_bottom())
  match lookup_regular_field(features, "aliased") {
    Some(al) =>
      match lookup_regular_field(al, "web") {
        Some(web) => {
          assert_eq(lookup_regular_field(web, "name"), Some(String("web")))
          assert_eq(
            lookup_regular_field(web, "port"),
            Some(Int(BigInt::from_int(80))),
          )
        }
        None => fail("expected aliased.web")
      }
    None => fail("expected aliased")
  }
  let app_bad = @eval.eval_source(
    (
      #|#App: { [=~"^app-"]: string }
      #|bad: #App & { "db-main": "nope" }
    ),
  )
  assert_true(app_bad.is_bottom())
  assert_eq(app_bad.errors()[0].kind, FieldNotAllowed)
  assert_eq(app_bad.errors()[0].path, ["bad", "db-main"])
  let close_bad = @eval.eval_source("x: close({ a: int }) & { a: 1, b: 2 }")
  assert_true(close_bad.is_bottom())
  assert_eq(close_bad.errors()[0].kind, FieldNotAllowed)
  assert_eq(close_bad.errors()[0].path, ["x", "b"])
}

///|
test "eval disjunctions, defaults, overrides, and branch explosion limit" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let src =
    #|def_v: *8080 | int
    #|overridden: (*8080 | int) & 9090
    #|filtered: (*1 | int) & >5
    #|no_def: (*1 | int) & (*2 | int)
    #|ambig: *1 | *2 | int
    #|use_def: def_v + 1
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  match lookup_regular_field(v, "def_v") {
    Some(dv) =>
      assert_eq(@eval.resolve_default(dv, budget), Int(BigInt::from_int(8080)))
    None => fail("expected def_v")
  }
  match lookup_regular_field(v, "overridden") {
    Some(ov) => {
      assert_eq(
        ov,
        Disjunction({
          items: [{ value: Int(BigInt::from_int(9090)), is_default: false, }],
          default_eliminated: true,
        }),
      )
      assert_eq(@eval.resolve_default(ov, budget), Int(BigInt::from_int(9090)))
    }
    None => fail("expected overridden")
  }
  match lookup_regular_field(v, "filtered") {
    Some(fv) =>
      match @eval.resolve_default(fv, budget) {
        NumKind(nb) =>
          assert_eq(nb, {
            kind: Int,
            lower: Some((Int(BigInt::from_int(6)), true)),
            upper: None,
            excluded: [],
          })
        _ => fail("expected narrowed Int >5 NumKind")
      }
    None => fail("expected filtered")
  }
  // default((*1|int) & (*2|int)) = 1 & 2 = _|_ -> no default survives
  match lookup_regular_field(v, "no_def") {
    Some(nv) =>
      match @eval.resolve_default(nv, budget) {
        Disjunction(d) => assert_eq(d.items.length(), 3)
        _ =>
          fail("expected unresolved 3-branch disjunction for (*1|int)&(*2|int)")
      }
    None => fail("expected no_def")
  }
  // Multiple distinct marked defaults -> AmbiguousDefault
  match lookup_regular_field(v, "ambig") {
    Some(av) => {
      let resolved = @eval.resolve_default(av, budget)
      assert_true(resolved.is_bottom())
      assert_eq(resolved.errors()[0].kind, AmbiguousDefault)
    }
    None => fail("expected ambig")
  }
  assert_eq(
    lookup_regular_field(v, "use_def"),
    Some(Int(BigInt::from_int(8081))),
  )
  // Combinatorial disjunction explosion hits DisjunctionBranchesExceeded
  let small_lim : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_disjunction_branches: 16,
  }
  let explode = @eval.eval_source(
    "x: (1|2|3) & (1|2|3) & (1|2|3) & (1|2|3) & (1|2|3)",
    limits=small_lim,
  )
  // Note: (1|2|3)&(1|2|3) deduplicates to 3 branches; use distinct structs/tuples!
  let _ = explode
  let explode2 = @eval.eval_source(
    "x: ({a:1}|{a:2}) & ({b:1}|{b:2}) & ({c:1}|{c:2}) & ({d:1}|{d:2}) & ({e:1}|{e:2})",
    limits=small_lim,
  )
  assert_true(explode2.is_bottom())
  assert_eq(explode2.errors()[0].kind, ResourceLimit)
}

///|
test "eval core builtins: close, len, and, or, div, mod, quo, rem" {
  let src =
    #|l_ascii: len("hello")
    #|l_utf8: len("你好")
    #|l_bytes: len('abcd')
    #|l_list: len([1, 2, 3])
    #|l_struct: len({ a: 1, b: 2, c?: 3, _h: 4, #D: { z: 5 } })
    #|a_empty: and([])
    #|a_vals: and([int, >=1, <=10, 5])
    #|o_vals: or([1, 2, 3]) & 2
    #|b_div: div(-5, 3)
    #|b_mod: mod(-5, 3)
    #|b_quo: quo(-5, 3)
    #|b_rem: rem(-5, 3)
    #|c_ok: close({ x: int }) & { x: 42 }
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  assert_eq(lookup_regular_field(v, "l_ascii"), Some(Int(BigInt::from_int(5))))
  assert_eq(lookup_regular_field(v, "l_utf8"), Some(Int(BigInt::from_int(6))))
  assert_eq(lookup_regular_field(v, "l_bytes"), Some(Int(BigInt::from_int(4))))
  assert_eq(lookup_regular_field(v, "l_list"), Some(Int(BigInt::from_int(3))))
  assert_eq(lookup_regular_field(v, "l_struct"), Some(Int(BigInt::from_int(2))))
  assert_eq(lookup_regular_field(v, "a_empty"), Some(Top))
  assert_eq(lookup_regular_field(v, "a_vals"), Some(Int(BigInt::from_int(5))))
  assert_eq(lookup_regular_field(v, "o_vals"), Some(Int(BigInt::from_int(2))))
  assert_eq(lookup_regular_field(v, "b_div"), Some(Int(BigInt::from_int(-2))))
  assert_eq(lookup_regular_field(v, "b_mod"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(v, "b_quo"), Some(Int(BigInt::from_int(-1))))
  assert_eq(lookup_regular_field(v, "b_rem"), Some(Int(BigInt::from_int(-2))))
  let o_empty = eval_expr_src("or([])")
  assert_true(o_empty.is_bottom())
  assert_eq(o_empty.errors()[0].kind, ValueConflict)
  let len_open = eval_expr_src("len([1, ...int])")
  assert_true(len_open.is_bottom())
  assert_eq(len_open.errors()[0].kind, Incomplete)
}

///|
test "eval cycle detection, EvalLimits guardrails, and unsupported Phase 2 features" {
  // Direct cycle: a: a
  let cyc1 = @eval.eval_source("a: a")
  assert_true(cyc1.is_bottom())
  assert_eq(cyc1.errors()[0].kind, CycleError)
  // Mutual cycle: a: b, b: a
  let cyc2 = @eval.eval_source("a: b\nb: a")
  assert_true(cyc2.is_bottom())
  assert_eq(cyc2.errors()[0].kind, CycleError)
  // Arithmetic mutual cycle: a: b + 1, b: a + 1
  let cyc3 = @eval.eval_source("a: b + 1\nb: a + 1")
  assert_true(cyc3.is_bottom())
  assert_eq(cyc3.errors()[0].kind, CycleError)
  // Guardrail: source bytes
  let lim_src : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_source_bytes: 5,
  }
  let r_src = @eval.eval_source("a: 123456", limits=lim_src)
  assert_true(r_src.is_bottom())
  assert_eq(r_src.errors()[0].kind, ResourceLimit)
  // Guardrail: AST nodes
  let lim_ast : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 3,
  }
  let r_ast = @eval.eval_source("a: 1 + 2 + 3 + 4", limits=lim_ast)
  assert_true(r_ast.is_bottom())
  assert_eq(r_ast.errors()[0].kind, ResourceLimit)
  // Guardrail: eval steps
  let lim_steps : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 4,
  }
  let r_steps = @eval.eval_source("a: 1 + 2 + 3 + 4 + 5", limits=lim_steps)
  assert_true(r_steps.is_bottom())
  assert_eq(r_steps.errors()[0].kind, ResourceLimit)
  // Guardrail: max depth
  let lim_depth : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 3,
  }
  let r_depth = @eval.eval_source("a: { b: { c: { d: 1 } } }", limits=lim_depth)
  assert_true(r_depth.is_bottom())
  assert_eq(r_depth.errors()[0].kind, ResourceLimit)
  // Guardrail: output bytes on string repeat & concat
  let lim_out : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 10,
  }
  let r_out = @eval.eval_source("x: \"abcd\" * 4", limits=lim_out)
  assert_true(r_out.is_bottom())
  assert_eq(r_out.errors()[0].kind, ResourceLimit)
  // Duplicate comprehension field conflict & missing package resolver diagnostics
  let comp = @eval.eval_source("for k, v in [1, 2] { a: v }")
  assert_true(comp.is_bottom())
  assert_eq(comp.errors()[0].kind, ValueConflict)
  let imp = @eval.eval_source("import \"strings\"\na: strings.ToUpper(\"hi\")")
  assert_true(imp.is_bottom())
  assert_eq(imp.errors()[0].kind, InvalidOp)
}

///|
test "eval regressions: embedded field unify, open embed ellipsis, list concat limit, eq/utf8/paren default" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  // 1. Embedded fields do NOT create bare-identifier bindings in official CUE.
  // Keep the original input as the standard negative: `url1` cannot see
  // `port` introduced only by embedded #A/#B.
  let emb_unify = @eval.eval_source(
    (
      #|#A: { port: int }
      #|#B: { port: 8080 }
      #|#A
      #|#B
      #|url1: ":\(port)"
      #|#Base: { host: "localhost" }
      #|sub: {
      #|  #Base
      #|  host: string
      #|  url2: "http://\(host)"
      #|}
    ),
  )
  assert_true(emb_unify.is_bottom())
  assert_eq(emb_unify.errors()[0].kind, UndefinedRef)
  assert_eq(emb_unify.errors()[0].path, ["url1"])
  // Legal nearby positive: an explicitly declared local field can be
  // constrained by an embedded definition and read by a later interpolation.
  let emb_local = @eval.eval_source(
    (
      #|#Base: { host: "localhost" }
      #|sub: {
      #|  #Base
      #|  host: string
      #|  url2: "http://\(host)"
      #|}
    ),
  )
  assert_false(emb_local.is_bottom())
  match lookup_regular_field(emb_local, "sub") {
    Some(sub) => {
      assert_eq(lookup_regular_field(sub, "host"), Some(String("localhost")))
      assert_eq(
        lookup_regular_field(sub, "url2"),
        Some(String("http://localhost")),
      )
    }
    None => fail("expected sub struct")
  }
  // 2. Embedding an ellipsis-opened definition preserves allow_ellipsis
  let open_embed = @eval.eval_source(
    (
      #|#Open: { a: int, ... }
      #|#Sub: { #Open, b: int }
      #|x: #Sub & { a: 1, b: 2, extra: 3 }
    ),
  )
  assert_false(open_embed.is_bottom())
  match lookup_regular_field(open_embed, "x") {
    Some(x) =>
      assert_eq(
        lookup_regular_field(x, "extra"),
        Some(Int(BigInt::from_int(3))),
      )
    None => fail("expected x struct")
  }
  // 3. List repetition enforces max_output_bytes against exponential doubling
  let lim_list : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  }
  let list_boom = @eval.eval_source(
    (
      #|a0: [1, 2]
      #|a1: a0 * 2
      #|a2: a1 * 2
      #|a3: a2 * 2
      #|a4: a3 * 2
    ),
    limits=lim_list,
  )
  assert_true(list_boom.is_bottom())
  assert_eq(list_boom.errors()[0].kind, ResourceLimit)
  // 4a. Equality: null vs concrete -> false/true; mismatched non-null concrete -> InvalidOp
  assert_eq(eval_expr_src("null == 1"), Bool(false))
  assert_eq(eval_expr_src("null != \"a\""), Bool(true))
  let eq_bad1 = eval_expr_src("1 == \"1\"")
  assert_true(eq_bad1.is_bottom())
  assert_eq(eq_bad1.errors()[0].kind, InvalidOp)
  let eq_bad2 = eval_expr_src("true == 1")
  assert_true(eq_bad2.is_bottom())
  assert_eq(eq_bad2.errors()[0].kind, InvalidOp)
  // 4b. UTF-8 multi-byte Bytes interpolation succeeds; invalid UTF-8 bytes rejected
  let utf8_ok = @eval.eval_source(
    (
      #|b: '你好😀'
      #|s: "hi-\(b)"
    ),
  )
  assert_false(utf8_ok.is_bottom())
  assert_eq(lookup_regular_field(utf8_ok, "s"), Some(String("hi-你好😀")))
  let utf8_bad = @eval.eval_source(
    (
      #|b: '\xff\xfe'
      #|s: "\(b)"
    ),
  )
  assert_true(utf8_bad.is_bottom())
  assert_eq(utf8_bad.errors()[0].kind, InvalidOp)
  // 4c. Nested parentheses around default disjunct preserve default marker
  let nested_def = eval_expr_src("((*1)) | 2")
  assert_eq(@eval.resolve_default(nested_def, budget), Int(BigInt::from_int(1)))
}

///|
test "eval codex review fixes #19-#25 regressions" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  // #19: Int * Int / Int + Int / Int - Int BigInt bit-length DoS guard
  let lim_bits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  }
  let sq_boom = @eval.eval_source(
    (
      #|a0: 2
      #|a1: a0 * a0
      #|a2: a1 * a1
      #|a3: a2 * a2
      #|a4: a3 * a3
      #|a5: a4 * a4
      #|a6: a5 * a5
      #|a7: a6 * a6
      #|a8: a7 * a7
    ),
    limits=lim_bits,
  )
  assert_true(sq_boom.is_bottom())
  assert_eq(sq_boom.errors()[0].kind, ResourceLimit)
  let add_boom = @eval.eval_source(
    (
      #|a0: 2
      #|a1: a0 * a0
      #|a2: a1 * a1
      #|a3: a2 * a2
      #|a4: a3 * a3
      #|a5: a4 * a4
      #|a6: a5 * a5
      #|a7: a6 * a6
      #|b: a7 + a7
    ),
    limits=lim_bits,
  )
  assert_true(add_boom.is_bottom())
  assert_eq(add_boom.errors()[0].kind, ResourceLimit)
  // #20: embedded fields do not create bare bindings (official CUE). Keep the
  // original probe inputs as standard negatives; add legal explicit-binding
  // positives nearby, preserving order-independence coverage.
  let probe1 = @eval.eval_source(
    (
      #|a: b
      #|{ b: 1 }
      #|{ c: d }
      #|d: a
    ),
  )
  assert_true(probe1.is_bottom())
  assert_eq(probe1.errors()[0].kind, UndefinedRef)
  assert_eq(probe1.errors()[0].path, ["a"])
  let probe2 = @eval.eval_source(
    (
      #|{ c: d }
      #|a: b
      #|{ b: 1 }
      #|d: a
    ),
  )
  assert_true(probe2.is_bottom())
  assert_eq(probe2.errors()[0].kind, UndefinedRef)
  assert_eq(probe2.errors()[0].path, ["a"])
  let probe_opaque = @eval.eval_source(
    (
      #|e: { c: d }
      #|a: b
      #|e
      #|{ b: 1 }
      #|d: a
    ),
  )
  assert_true(probe_opaque.is_bottom())
  assert_eq(probe_opaque.errors()[0].kind, UndefinedRef)
  assert_eq(probe_opaque.errors()[0].path, ["a"])
  let probe1_pos = @eval.eval_source(
    (
      #|a: b
      #|b: 1
      #|{ c: d }
      #|d: a
    ),
  )
  assert_false(probe1_pos.is_bottom())
  assert_eq(
    lookup_regular_field(probe1_pos, "a"),
    Some(Int(BigInt::from_int(1))),
  )
  assert_eq(
    lookup_regular_field(probe1_pos, "d"),
    Some(Int(BigInt::from_int(1))),
  )
  assert_eq(
    lookup_regular_field(probe1_pos, "c"),
    Some(Int(BigInt::from_int(1))),
  )
  let probe2_pos = @eval.eval_source(
    (
      #|{ c: d }
      #|a: b
      #|b: 1
      #|d: a
    ),
  )
  assert_false(probe2_pos.is_bottom())
  assert_eq(
    lookup_regular_field(probe2_pos, "a"),
    Some(Int(BigInt::from_int(1))),
  )
  assert_eq(
    lookup_regular_field(probe2_pos, "d"),
    Some(Int(BigInt::from_int(1))),
  )
  assert_eq(
    lookup_regular_field(probe2_pos, "c"),
    Some(Int(BigInt::from_int(1))),
  )
  let probe_opaque_pos = @eval.eval_source(
    (
      #|e: { c: d }
      #|a: b
      #|b: 1
      #|e
      #|d: a
    ),
  )
  assert_false(probe_opaque_pos.is_bottom())
  assert_eq(
    lookup_regular_field(probe_opaque_pos, "a"),
    Some(Int(BigInt::from_int(1))),
  )
  assert_eq(
    lookup_regular_field(probe_opaque_pos, "d"),
    Some(Int(BigInt::from_int(1))),
  )
  assert_eq(
    lookup_regular_field(probe_opaque_pos, "c"),
    Some(Int(BigInt::from_int(1))),
  )
  match lookup_regular_field(probe_opaque_pos, "e") {
    Some(ev) =>
      assert_eq(lookup_regular_field(ev, "c"), Some(Int(BigInt::from_int(1))))
    None => fail("expected e struct")
  }
  // #21: finite recursive definitions (#Node: { val?: int, next?: #Node })
  let rec_ok = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|x: #Node & { val: 1, next: { val: 2, next: {} } }
    ),
  )
  assert_false(rec_ok.is_bottom())
  match lookup_regular_field(rec_ok, "x") {
    Some(xv) => {
      assert_eq(lookup_regular_field(xv, "val"), Some(Int(BigInt::from_int(1))))
      match lookup_regular_field(xv, "next") {
        Some(n1) => {
          assert_eq(
            lookup_regular_field(n1, "val"),
            Some(Int(BigInt::from_int(2))),
          )
          assert_true(lookup_regular_field(n1, "next") is Some(Struct(_)))
        }
        None => fail("expected x.next")
      }
    }
    None => fail("expected x")
  }
  let rec_extra = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|bad: #Node & { next: { extra: 1 } }
    ),
  )
  assert_true(rec_extra.is_bottom())
  assert_eq(rec_extra.errors()[0].kind, FieldNotAllowed)
  assert_eq(rec_extra.errors()[0].path, ["bad", "next", "extra"])
  let rec_type = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|bad2: #Node & { next: { val: "oops" } }
    ),
  )
  assert_true(rec_type.is_bottom())
  assert_eq(rec_type.errors()[0].kind, TypeConflict)
  assert_eq(rec_type.errors()[0].path, ["bad2", "next", "val"])
  let rec_bad_cycle = @eval.eval_source(
    (
      #|#Bad: { next: #Bad }
    ),
  )
  assert_true(rec_bad_cycle.is_bottom())
  assert_eq(rec_bad_cycle.errors()[0].kind, CycleError)
  let rec_two_step = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|x: #Node & { val: 1 }
      #|y: x & { next: { val: "oops" } }
    ),
  )
  assert_true(rec_two_step.is_bottom())
  assert_eq(rec_two_step.errors()[0].kind, TypeConflict)
  assert_eq(rec_two_step.errors()[0].path, ["y", "next", "val"])
  let rec_embed = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|z: { #Node, next: { extra: 1 } }
    ),
  )
  assert_true(rec_embed.is_bottom())
  assert_eq(rec_embed.errors()[0].kind, FieldNotAllowed)
  assert_eq(rec_embed.errors()[0].path, ["z", "next", "extra"])
  // #22: aliased pattern [K=string]: "\(K)" must not pollute concrete fields
  let alias_pat = @eval.eval_source(
    (
      #|x: { [K=string]: "\(K)", foo: string }
    ),
  )
  assert_false(alias_pat.is_bottom())
  match lookup_regular_field(alias_pat, "x") {
    Some(xv) => assert_eq(lookup_regular_field(xv, "foo"), Some(String("foo")))
    None => fail("expected x")
  }
  let alias_pat_bad = @eval.eval_source(
    (
      #|x: { [K=string]: "\(K)", foo: "bar" }
    ),
  )
  assert_true(alias_pat_bad.is_bottom())
  assert_eq(alias_pat_bad.errors()[0].kind, ValueConflict)
  // #23: self-alias selector with embeds & disjunction embed sibling correlation
  let self_alias = @eval.eval_source(
    (
      #|s: S={{x: 1}, y: S.x}
    ),
  )
  assert_false(self_alias.is_bottom())
  match lookup_regular_field(self_alias, "s") {
    Some(sv) => {
      assert_eq(lookup_regular_field(sv, "x"), Some(Int(BigInt::from_int(1))))
      assert_eq(lookup_regular_field(sv, "y"), Some(Int(BigInt::from_int(1))))
    }
    None => fail("expected s")
  }
  let disj_emb = @eval.eval_source(
    (
      #|({x: 1} | {x: 2})
      #|y: x
    ),
  )
  assert_true(disj_emb.is_bottom())
  assert_eq(disj_emb.errors()[0].kind, UndefinedRef)
  assert_eq(disj_emb.errors()[0].path, ["y"])
  // Legal nearby positive: a field declared in the same struct is a lexical
  // binding even when read from an embedded struct.
  let disj_emb_pos = @eval.eval_source(
    (
      #|u: {
      #|  x: 2
      #|  {
      #|    y: x
      #|  }
      #|}
    ),
  )
  assert_false(disj_emb_pos.is_bottom())
  match lookup_regular_field(disj_emb_pos, "u") {
    Some(uv) => {
      assert_eq(lookup_regular_field(uv, "x"), Some(Int(BigInt::from_int(2))))
      assert_eq(lookup_regular_field(uv, "y"), Some(Int(BigInt::from_int(2))))
    }
    None => fail("expected u struct")
  }
  let disj_emb_def = @eval.eval_source(
    (
      #|y: x
      #|*({x: 1}) | {x: 2}
    ),
  )
  assert_true(disj_emb_def.is_bottom())
  assert_eq(disj_emb_def.errors()[0].kind, UndefinedRef)
  assert_eq(disj_emb_def.errors()[0].path, ["y"])
  let disj_def_res = @eval.resolve_default(disj_emb_def, budget)
  assert_true(disj_def_res.is_bottom())
  // Legal nearby positive: ordinary declared field with default disjunction.
  let disj_emb_def_pos = @eval.eval_source(
    (
      #|x: *1 | int
      #|y: x
    ),
  )
  let disj_def_pos_res = @eval.resolve_default(disj_emb_def_pos, budget)
  assert_false(disj_def_pos_res.is_bottom())
  assert_eq(
    lookup_regular_field(disj_def_pos_res, "x"),
    Some(Int(BigInt::from_int(1))),
  )
  assert_eq(
    lookup_regular_field(disj_def_pos_res, "y"),
    Some(Int(BigInt::from_int(1))),
  )
  // #24: iterative collect_or_branches & combine_struct_with_embeds depth/branch guards
  let long_or_buf = StringBuilder()
  for g in 0..<15 {
    if g > 0 {
      long_or_buf.write_string(" | ")
    }
    long_or_buf.write_char('(')
    for j in 0..<20 {
      if j > 0 {
        long_or_buf.write_string(" | ")
      }
      long_or_buf.write_string((g * 20 + j).to_string())
    }
    long_or_buf.write_char(')')
  }
  let long_or = eval_expr_src(long_or_buf.to_string())
  assert_true(long_or.is_bottom())
  assert_eq(long_or.errors()[0].kind, ResourceLimit)
  let small_depth : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 4,
  }
  let deep_emb = @eval.eval_source(
    (
      #|({a: 1} | {a: 2})
      #|({b: 1} | {b: 2})
      #|({c: 1} | {c: 2})
      #|({d: 1} | {d: 2})
      #|({e: 1} | {e: 2})
    ),
    limits=small_depth,
  )
  assert_true(deep_emb.is_bottom())
  assert_eq(deep_emb.errors()[0].kind, ResourceLimit)
  // #25: scalar embed order sensitivity with _
  assert_eq(@eval.eval_source("_\n1"), Int(BigInt::from_int(1)))
  assert_eq(@eval.eval_source("1\n_"), Int(BigInt::from_int(1)))
  assert_eq(@eval.eval_source("_\n_"), Top)
}

///|
test "eval verifier regressions: deferred disjunction defaults, multi-embed defaults, pattern/tail deferred" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  // 1a. unify_with_deferred preserves CUE disjunction default rules when recursive defs exist in file
  let def_conflict = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|a: (*1 | int) & (*2 | int)
      #|b: (*{x: 1} | {x: 2}) & (*{y: 1} | {y: 2})
      #|c: (*#Node | { val: 1 }) & (*{ val: 2 } | { val: int })
    ),
  )
  assert_false(def_conflict.is_bottom())
  match lookup_regular_field(def_conflict, "a") {
    Some(Disjunction(d)) =>
      for item in d.items {
        assert_false(item.is_default)
      }
    _ => fail("expected disjunction without conflicting defaults for a")
  }
  match lookup_regular_field(def_conflict, "b") {
    Some(bv) => {
      let resolved = @eval.resolve_default(bv, budget)
      assert_false(resolved.is_bottom())
      assert_eq(
        lookup_regular_field(resolved, "x"),
        Some(Int(BigInt::from_int(1))),
      )
      assert_eq(
        lookup_regular_field(resolved, "y"),
        Some(Int(BigInt::from_int(1))),
      )
    }
    None => fail("expected b")
  }
  match lookup_regular_field(def_conflict, "c") {
    Some(cv) => {
      let resolved = @eval.resolve_default(cv, budget)
      assert_false(resolved.is_bottom())
      assert_eq(
        lookup_regular_field(resolved, "val"),
        Some(Int(BigInt::from_int(2))),
      )
    }
    None => fail("expected c")
  }
  // 1b. unify_with_deferred enforces branch-product cap
  let lim_br : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_disjunction_branches: 4,
  }
  let prod_boom = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|x: (#Node | {a: 1} | {a: 2}) & ({b: 1} | {b: 2})
    ),
    limits=lim_br,
  )
  assert_true(prod_boom.is_bottom())
  assert_eq(prod_boom.errors()[0].kind, ResourceLimit)
  // 2. Multi-disjunction-embed default propagation: default(D1 & D2) = default(D1) & default(D2)
  let emb_def1 = @eval.eval_source(
    (
      #|s: {
      #|  (*{x: 1} | {x: 2})
      #|  (*{y: 10} | {y: 20})
      #|}
    ),
  )
  assert_false(emb_def1.is_bottom())
  match lookup_regular_field(emb_def1, "s") {
    Some(sv) => {
      let res = @eval.resolve_default(sv, budget)
      assert_false(res.is_bottom())
      assert_eq(lookup_regular_field(res, "x"), Some(Int(BigInt::from_int(1))))
      assert_eq(lookup_regular_field(res, "y"), Some(Int(BigInt::from_int(10))))
    }
    None => fail("expected s")
  }
  let emb_def2 = @eval.eval_source(
    (
      #|s: {
      #|  (*{x: 1} | {x: int})
      #|  (*{x: 2} | {x: int})
      #|}
    ),
  )
  assert_false(emb_def2.is_bottom())
  match lookup_regular_field(emb_def2, "s") {
    Some(Disjunction(d)) =>
      for item in d.items {
        assert_false(item.is_default)
      }
    _ => fail("expected disjunction with no defaults for s")
  }
  // 3a. Deferred recursive template inside struct pattern constraint
  let pat_rec_bad = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|x: { [string]: #Node } & { a: { next: { val: "bad" } } }
    ),
  )
  assert_true(pat_rec_bad.is_bottom())
  assert_eq(pat_rec_bad.errors()[0].kind, TypeConflict)
  assert_eq(pat_rec_bad.errors()[0].path, ["x", "a", "next", "val"])
  let pat_rec_ok = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|x: { [string]: #Node } & { a: { val: 1, next: { val: 2 } } }
    ),
  )
  assert_false(pat_rec_ok.is_bottom())
  // 3b. Deferred recursive template inside open list tail
  let tail_rec_bad = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|l: [...#Node] & [...{ next: { val: "bad" } }]
      #|bad: l & [{}]
    ),
  )
  assert_true(tail_rec_bad.is_bottom())
  assert_eq(tail_rec_bad.errors()[0].kind, TypeConflict)
  assert_eq(tail_rec_bad.errors()[0].path, ["bad", "0", "next", "val"])
  let tail_rec_closed = @eval.eval_source(
    (
      #|#Node: { val?: int, next?: #Node }
      #|#ListWrap: [...#Node]
      #|bad: #ListWrap & [...{ val: 1 }] & [{ next: { extra: 1 } }]
    ),
  )
  assert_true(tail_rec_closed.is_bottom())
  assert_eq(tail_rec_closed.errors()[0].kind, FieldNotAllowed)
  assert_eq(tail_rec_closed.errors()[0].path, ["bad", "0", "next", "extra"])
}

///|
test "round 3 #1 & #5: deferred_ids prevents template collision and bounds DAG-shared lists" {
  // #5: #A has deferred recursive optional `next?: #A`, while #B has `next?: _`.
  // Unifying #B with `{next: 0}` must NOT inherit #A's deferred constraint!
  let ok = @eval.eval_source(
    (
      #|#A: { next?: #A }
      #|#B: { next?: _ }
      #|x: #B & { next: 0 }
    ),
  )
  assert_false(ok.is_bottom())
  match lookup_regular_field(ok, "x") {
    Some(xv) =>
      assert_eq(
        lookup_regular_field(xv, "next"),
        Some(Int(BigInt::from_int(0))),
      )
    None => fail("expected x")
  }
  let bad = @eval.eval_source(
    (
      #|#A: { next?: #A }
      #|#B: { next?: _ }
      #|y: #A & { next: 0 }
    ),
  )
  assert_true(bad.is_bottom())
  assert_eq(bad.errors()[0].kind, TypeConflict)
  assert_eq(bad.errors()[0].path, ["y", "next"])
  // #1: DAG-shared list DoS must hit EvalStepsExceeded under tight budget
  let buf = StringBuilder()
  buf.write_string("#Node: { next?: #Node }\n")
  buf.write_string("a0: [0]\n")
  for i in 1..<=25 {
    buf.write_string("a\{i}: [a\{i - 1}, a\{i - 1}]\n")
  }
  buf.write_string("x: a25 & a25\n")
  let tight : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 500,
  }
  let dag_res = @eval.eval_source(buf.to_string(), limits=tight)
  assert_true(dag_res.is_bottom())
  assert_eq(dag_res.errors()[0].kind, ResourceLimit)
}

///|
test "round 3 #2: eval associativity of eliminated single-branch default" {
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let src =
    #|a: *0 | bool
    #|b: bool | null
    #|c: *true | false
    #|lhs: (a & b) & c
    #|rhs: a & (b & c)
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  let lhs = lookup_regular_field(v, "lhs").unwrap()
  let rhs = lookup_regular_field(v, "rhs").unwrap()
  assert_eq(lhs, rhs)
  assert_eq(
    @eval.resolve_default(lhs, budget),
    @eval.resolve_default(rhs, budget),
  )
  match lhs {
    Disjunction(d) => {
      assert_true(d.default_eliminated)
      for item in d.items {
        assert_false(item.is_default)
      }
    }
    _ => fail("expected disjunction with eliminated default")
  }
}

///|
test "round 3 #6: exact bigint boundary on +, -, * under max_output_bytes = 1" {
  let lim1 : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 1,
  }
  let ok = @eval.eval_source(
    (
      #|a: 128 * 1
      #|b: 128 - 128
      #|c: 128 + 127
      #|d: 16 * 15
    ),
    limits=lim1,
  )
  assert_false(ok.is_bottom())
  assert_eq(lookup_regular_field(ok, "a"), Some(Int(BigInt::from_int(128))))
  assert_eq(lookup_regular_field(ok, "b"), Some(Int(BigInt::from_int(0))))
  assert_eq(lookup_regular_field(ok, "c"), Some(Int(BigInt::from_int(255))))
  assert_eq(lookup_regular_field(ok, "d"), Some(Int(BigInt::from_int(240))))
  let over_add = @eval.eval_source("x: 128 + 128", limits=lim1)
  assert_true(over_add.is_bottom())
  assert_eq(over_add.errors()[0].kind, ResourceLimit)
  let over_mul = @eval.eval_source("x: 16 * 16", limits=lim1)
  assert_true(over_mul.is_bottom())
  assert_eq(over_mul.errors()[0].kind, ResourceLimit)
  // Repeated squaring still blocked before multiplying
  let lim16 : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_output_bytes: 16,
  }
  let sq_boom = @eval.eval_source(
    (
      #|a0: 65536
      #|a1: a0 * a0
      #|a2: a1 * a1
      #|a3: a2 * a2
      #|a4: a3 * a3
    ),
    limits=lim16,
  )
  assert_true(sq_boom.is_bottom())
  assert_eq(sq_boom.errors()[0].kind, ResourceLimit)
}

///|
test "round 3 #8a: nested outer cycle inside optional field does not poison let cache" {
  let src =
    #|{b: d}
    #|E
    #|let E = {c?: d}
    #|d: e
    #|e: 1
    #|c: 1
  let v = @eval.eval_source(src)
  assert_false(v.is_bottom())
  assert_eq(lookup_regular_field(v, "b"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(v, "c"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(v, "d"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(v, "e"), Some(Int(BigInt::from_int(1))))
}

///|
test "round 3 #8b: cross-embed and conjunction aliased pattern propagation" {
  let emb_bad = @eval.eval_source(
    (
      #|x: {
      #|  { [K=string]: "\(K)" }
      #|  foo: "bar"
      #|}
    ),
  )
  assert_true(emb_bad.is_bottom())
  assert_eq(emb_bad.errors()[0].kind, ValueConflict)
  assert_eq(emb_bad.errors()[0].path, ["x", "foo"])
  let emb_ok = @eval.eval_source(
    (
      #|x: {
      #|  { [K=string]: "\(K)" }
      #|  foo: "foo"
      #|}
    ),
  )
  assert_false(emb_ok.is_bottom())
  match lookup_regular_field(emb_ok, "x") {
    Some(xv) => assert_eq(lookup_regular_field(xv, "foo"), Some(String("foo")))
    None => fail("expected x")
  }
  let conj_bad = @eval.eval_source(
    (
      #|x: { [K=string]: "\(K)" } & { foo: "bar" }
    ),
  )
  assert_true(conj_bad.is_bottom())
  assert_eq(conj_bad.errors()[0].kind, ValueConflict)
  assert_eq(conj_bad.errors()[0].path, ["x", "foo"])
  let conj_ok = @eval.eval_source(
    (
      #|x: { [K=string]: "\(K)" } & { foo: "foo" }
    ),
  )
  assert_false(conj_ok.is_bottom())
  match lookup_regular_field(conj_ok, "x") {
    Some(xv) => assert_eq(lookup_regular_field(xv, "foo"), Some(String("foo")))
    None => fail("expected x")
  }
}

///|
test "round 3 #8c: multi-embed disjunction correlation and multi-file branch specialization" {
  // Single-file multi-embed correlation: embedded fields do not bind `x`
  // lexically in official CUE, so both variants reject with UndefinedRef.
  let single_bad = @eval.eval_source(
    (
      #|s: {
      #|  { y: x }
      #|  ({ x: 1 } | { x: 2 })
      #|} & { x: 1, y: 2 }
    ),
  )
  assert_true(single_bad.is_bottom())
  assert_eq(single_bad.errors()[0].kind, UndefinedRef)
  assert_eq(single_bad.errors()[0].path, ["s", "y"])
  let single_ok = @eval.eval_source(
    (
      #|s: {
      #|  { y: x }
      #|  ({ x: 1 } | { x: 2 })
      #|} & { x: 1, y: 1 }
    ),
  )
  assert_true(single_ok.is_bottom())
  assert_eq(single_ok.errors()[0].kind, UndefinedRef)
  assert_eq(single_ok.errors()[0].path, ["s", "y"])
  // Two disjunction embeds in the same struct: z cannot see embedded x/y.
  let two_disj = @eval.eval_source(
    (
      #|s: {
      #|  ({ x: 1 } | { x: 2 })
      #|  ({ y: 10 } | { y: 20 })
      #|  { z: x + y }
      #|} & { x: 2, y: 10 }
    ),
  )
  assert_true(two_disj.is_bottom())
  assert_eq(two_disj.errors()[0].kind, UndefinedRef)
  assert_eq(two_disj.errors()[0].path, ["s", "z"])
  // Legal nearby positive: explicitly declared fields in the same struct.
  let local_pos = @eval.eval_source(
    (
      #|s: {
      #|  x: 2
      #|  y: 10
      #|  z: x + y
      #|}
    ),
  )
  assert_false(local_pos.is_bottom())
  match lookup_regular_field(local_pos, "s") {
    Some(sv) => {
      assert_eq(lookup_regular_field(sv, "x"), Some(Int(BigInt::from_int(2))))
      assert_eq(lookup_regular_field(sv, "y"), Some(Int(BigInt::from_int(10))))
      assert_eq(lookup_regular_field(sv, "z"), Some(Int(BigInt::from_int(12))))
    }
    None => fail("expected s")
  }
  // Multi-file disjunction embed correlation
  let multi_bad = @eval.eval_sources([
    "({ x: 1 } | { x: 2 })", "{ y: x }\nx: 1\ny: 2",
  ])
  assert_true(multi_bad.is_bottom())
  assert_eq(multi_bad.errors()[0].kind, ValueConflict)
  let multi_ok = @eval.eval_sources([
    "({ x: 1 } | { x: 2 })", "{ y: x }\nx: 1\ny: 1",
  ])
  assert_false(multi_ok.is_bottom())
  assert_eq(lookup_regular_field(multi_ok, "x"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(multi_ok, "y"), Some(Int(BigInt::from_int(1))))
  let multi_field = @eval.eval_sources(["({ x: 1 } | { x: 2 })", "y: x\nx: 2"])
  assert_false(multi_field.is_bottom())
  assert_eq(
    lookup_regular_field(multi_field, "x"),
    Some(Int(BigInt::from_int(2))),
  )
  assert_eq(
    lookup_regular_field(multi_field, "y"),
    Some(Int(BigInt::from_int(2))),
  )
}

///|
test "commit 4: EvalOptions pkg_resolver, lexical shadowing, and duplicate import conflict" {
  let resolver = fn(
    pkg : String,
    fn_name : String,
    args : Array[@eval.Value],
    _budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    match (pkg, fn_name) {
      ("strings", "ToUpper") =>
        if args.length() == 1 {
          match args[0] {
            String(s) => Some(String(s.to_upper()))
            _ => Some(@eval.bottom_err(InvalidArg, "expected string"))
          }
        } else {
          Some(@eval.bottom_err(InvalidArg, "expected 1 arg"))
        }
      ("encoding/json", "Marshal") => Some(String("{\"ok\":true}"))
      _ => None
    }
  }
  let opts : @eval.EvalOptions = {
    limits: @eval.EvalLimits::default(),
    pkg_resolver: Some(resolver),
  }
  let ok = @eval.eval_source_with_options(
    (
      #|import (
      #|  "strings"
      #|  js "encoding/json"
      #|)
      #|up: strings.ToUpper("hello")
      #|encoded: js.Marshal({a: 1})
    ),
    opts,
  )
  assert_false(ok.is_bottom())
  assert_eq(lookup_regular_field(ok, "up"), Some(String("HELLO")))
  assert_eq(lookup_regular_field(ok, "encoded"), Some(String("{\"ok\":true}")))

  // Unknown function on known package returns descriptive InvalidOp mentioning pkg & fn
  let unknown = @eval.eval_source_with_options(
    (
      #|import "strings"
      #|x: strings.NoSuchFn("a")
    ),
    opts,
  )
  assert_true(unknown.is_bottom())
  assert_eq(unknown.errors()[0].kind, InvalidOp)
  assert_true(unknown.errors()[0].message.contains("strings"))
  assert_true(unknown.errors()[0].message.contains("NoSuchFn"))

  // Lexical shadowing: local `strings` binding must NOT be hijacked by import!
  let shadowed = @eval.eval_source_with_options(
    (
      #|import "strings"
      #|inner: {
      #|  let strings = { ToUpper: 123 }
      #|  bad: strings.ToUpper("hi")
      #|}
    ),
    opts,
  )
  assert_true(shadowed.is_bottom())
  assert_eq(shadowed.errors()[0].kind, InvalidOp)
  assert_true(shadowed.errors()[0].message.contains("cannot call"))

  // Duplicate same-alias different-path imports in the same file -> InvalidOp
  let dup_conflict = @eval.eval_source_with_options(
    (
      #|import (
      #|  s "strings"
      #|  s "struct"
      #|)
      #|a: 1
    ),
    opts,
  )
  assert_true(dup_conflict.is_bottom())
  assert_eq(dup_conflict.errors()[0].kind, InvalidOp)
}

///|
test "commit 4: RawPattern closedness and open S coexisting with #D: S" {
  // #D closes aliased pattern template without mutating open template S
  let src =
    #|S: {
    #|  [K=string]: {
    #|    name: "\(K)"
    #|  }
    #|}
    #|#D: S
    #|open_ok: S & { foo: { name: "foo", extra: 1 } }
    #|closed_ok: #D & { foo: { name: "foo" } }
  let ok = @eval.eval_source(src)
  assert_false(ok.is_bottom())
  let open_foo = lookup_regular_field(
    lookup_regular_field(ok, "open_ok").unwrap(),
    "foo",
  ).unwrap()
  assert_eq(lookup_regular_field(open_foo, "name"), Some(String("foo")))
  assert_eq(
    lookup_regular_field(open_foo, "extra"),
    Some(Int(BigInt::from_int(1))),
  )
  let closed_foo = lookup_regular_field(
    lookup_regular_field(ok, "closed_ok").unwrap(),
    "foo",
  ).unwrap()
  assert_eq(lookup_regular_field(closed_foo, "name"), Some(String("foo")))

  // Closed #D must reject extra field inside aliased pattern instantiation!
  let closed_bad = @eval.eval_source(
    (
      #|S: {
      #|  [K=string]: {
      #|    name: "\(K)"
      #|  }
      #|}
      #|#D: S
      #|bad: #D & { foo: { name: "foo", extra: 1 } }
    ),
  )
  assert_true(closed_bad.is_bottom())
  assert_eq(closed_bad.errors()[0].kind, FieldNotAllowed)
  assert_eq(closed_bad.errors()[0].path, ["bad", "foo", "extra"])

  // Direct #D with aliased pattern also rejects extra field
  let direct_bad = @eval.eval_source(
    (
      #|#D: { [K=string]: { name: "\(K)" } }
      #|bad: #D & { bar: { name: "bar", extra: 2 } }
    ),
  )
  assert_true(direct_bad.is_bottom())
  assert_eq(direct_bad.errors()[0].kind, FieldNotAllowed)
  assert_eq(direct_bad.errors()[0].path, ["bad", "bar", "extra"])
}

///|
test "commit 4: cross-dependent multi-disjunction embeds (single-file, multi-file, indirect)" {
  // Single-file direct: embedded fields do not bind `x` lexically (official CUE).
  let single_bad = @eval.eval_source(
    (
      #|s: {
      #|  ({y: x, tag: 0} | {y: x, tag: 1})
      #|  ({x: 1} | {x: 2})
      #|} & { x: 1, y: 2 }
    ),
  )
  assert_true(single_bad.is_bottom())
  assert_eq(single_bad.errors()[0].kind, UndefinedRef)
  assert_eq(single_bad.errors()[0].path, ["s", "y"])

  let single_ok = @eval.eval_source(
    (
      #|s: {
      #|  ({y: x, tag: 0} | {y: x, tag: 1})
      #|  ({x: 1} | {x: 2})
      #|} & { x: 1, y: 1, tag: 1 }
    ),
  )
  assert_true(single_ok.is_bottom())
  assert_eq(single_ok.errors()[0].kind, UndefinedRef)
  assert_eq(single_ok.errors()[0].path, ["s", "y"])

  // Multi-file split across two files: x and y are declared package fields, so
  // embedded contributions still correlate through ordinary unification.
  let multi_bad = @eval.eval_sources([
    "({y: x, tag: 0} | {y: x, tag: 1})", "({x: 1} | {x: 2})\nx: 1\ny: 2",
  ])
  assert_true(multi_bad.is_bottom())
  assert_eq(multi_bad.errors()[0].kind, ValueConflict)

  let multi_ok = @eval.eval_sources([
    "({y: x, tag: 0} | {y: x, tag: 1})", "({x: 1} | {x: 2})\nx: 2\ny: 2\ntag: 0",
  ])
  assert_false(multi_ok.is_bottom())
  assert_eq(lookup_regular_field(multi_ok, "y"), Some(Int(BigInt::from_int(2))))

  // Indirect via let bindings & defs: x is still only embedded, so reject.
  let ind_let_bad = @eval.eval_source(
    (
      #|s: {
      #|  let d1 = ({y: x, tag: 0} | {y: x, tag: 1})
      #|  let d2 = ({x: 1} | {x: 2})
      #|  d1
      #|  d2
      #|} & { x: 1, y: 2 }
    ),
  )
  assert_true(ind_let_bad.is_bottom())
  assert_eq(ind_let_bad.errors()[0].kind, UndefinedRef)
  assert_eq(ind_let_bad.errors()[0].path, ["s", "let[]", "y"])

  let ind_def_bad = @eval.eval_source(
    (
      #|s: {
      #|  #D1: ({y: x, tag: 0} | {y: x, tag: 1})
      #|  #D2: ({x: 1} | {x: 2})
      #|  #D1
      #|  #D2
      #|} & { x: 1, y: 2 }
    ),
  )
  assert_true(ind_def_bad.is_bottom())
  assert_eq(ind_def_bad.errors()[0].kind, UndefinedRef)
  assert_eq(ind_def_bad.errors()[0].path, ["s", "#D1", "y"])
  // Legal nearby positive: declared local fields correlate normally.
  let local_pos = @eval.eval_source(
    (
      #|s: {
      #|  x: 1
      #|  y: x
      #|  tag: 1
      #|}
    ),
  )
  assert_false(local_pos.is_bottom())
  let lsv = lookup_regular_field(local_pos, "s").unwrap()
  assert_eq(lookup_regular_field(lsv, "x"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(lsv, "y"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(lsv, "tag"), Some(Int(BigInt::from_int(1))))

  // Branch product budget check before enumerating
  let tight_br : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_disjunction_branches: 3,
  }
  let br_boom = @eval.eval_source(
    (
      #|s: {
      #|  ({a: 1} | {a: 2})
      #|  ({b: 1} | {b: 2})
      #|}
    ),
    limits=tight_br,
  )
  assert_true(br_boom.is_bottom())
  assert_eq(br_boom.errors()[0].kind, ResourceLimit)
}

///|
test "commit 5: EvalConfig pkg_value_resolver, lexical shadowing, and validator_resolver pruning" {
  let pkg_resolver = fn(
    pkg : String,
    name : String,
    args : Array[@eval.Value],
    budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    match (pkg, name) {
      ("strings", "MinRunes") =>
        Some(
          @eval.make_constrained(
            StringKind(
              @eval.StringBounds::any(),
              @eval.RegexConstraints::empty(),
            ),
            [@eval.ValidatorConstraint::Builtin("strings", "MinRunes", args)],
            budget,
          ),
        )
      _ => None
    }
  }
  let pkg_value_resolver = fn(
    pkg : String,
    field_name : String,
    _budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    match (pkg, field_name) {
      ("math", "Pi") => Some(@eval.Value::float(3.141592653589793))
      ("time", "RFC3339") => Some(String("2006-01-02T15:04:05Z07:00"))
      _ => None
    }
  }
  let validator_resolver = fn(
    pkg : String,
    name : String,
    args : Array[@eval.Value],
    candidate : @eval.Value,
    _budget : @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult {
    match (pkg, name) {
      ("strings", "MinRunes") =>
        match (args, candidate) {
          ([Int(min_n)], String(s)) =>
            if BigInt::from_int(s.to_array().length()) >= min_n {
              Pass
            } else {
              Fail([
                @eval.CueError::new(
                  BoundsConflict,
                  "string shorter than \{min_n.to_string()} runes",
                ),
              ])
            }
          ([Int(_)], StringKind(_, _)) | ([Int(_)], Top) => Pending
          _ => Fail([@eval.CueError::new(TypeConflict, "expected string")])
        }
      _ => Unknown
    }
  }
  let cfg = @eval.EvalConfig::new(
    pkg_resolver~,
    pkg_value_resolver~,
    validator_resolver~,
  )

  // 1. pkg_value_resolver resolves constants; lexical field/let shadows import
  let val_res = @eval.eval_source_with_config(
    (
      #|import (
      #|  "math"
      #|  "time"
      #|)
      #|pi: math.Pi
      #|fmt: time.RFC3339
      #|shadowed: {
      #|  math: { Pi: 3 }
      #|  v: math.Pi
      #|}
      #|let_shadow: {
      #|  let time = { RFC3339: "custom" }
      #|  v: time.RFC3339
      #|}
    ),
    cfg,
  )
  assert_false(val_res.is_bottom())
  assert_eq(
    lookup_regular_field(val_res, "pi"),
    Some(@eval.Value::float(3.141592653589793)),
  )
  assert_eq(
    lookup_regular_field(val_res, "fmt"),
    Some(String("2006-01-02T15:04:05Z07:00")),
  )
  assert_eq(
    lookup_regular_field(
      lookup_regular_field(val_res, "shadowed").unwrap(),
      "v",
    ),
    Some(Int(BigInt::from_int(3))),
  )
  assert_eq(
    lookup_regular_field(
      lookup_regular_field(val_res, "let_shadow").unwrap(),
      "v",
    ),
    Some(String("custom")),
  )

  // Unknown member -> InvalidOp
  let unk_member = @eval.eval_source_with_config(
    (
      #|import "math"
      #|x: math.NoSuchConst
    ),
    cfg,
  )
  assert_true(unk_member.is_bottom())
  assert_eq(unk_member.errors()[0].kind, InvalidOp)

  // Missing pkg_value_resolver -> InvalidOp
  let no_resolver = @eval.eval_source_with_config(
    (
      #|import "math"
      #|x: math.Pi
    ),
    @eval.EvalConfig::default(),
  )
  assert_true(no_resolver.is_bottom())
  assert_eq(no_resolver.errors()[0].kind, InvalidOp)

  // 2. validator_resolver prunes failing default branches inside expressions and resolve_default
  let pruned = @eval.eval_source_with_config(
    (
      #|import "strings"
      #|pick: (*"ab" | "hello") & strings.MinRunes(3)
      #|greeting: pick + "!"
      #|match_ok: matchN(1, [strings.MinRunes(3), int]) & "abcd"
      #|match_bad: matchN(1, [strings.MinRunes(3), int]) & "ab"
    ),
    cfg,
  )
  assert_false(pruned.is_bottom())
  assert_eq(lookup_regular_field(pruned, "greeting"), Some(String("hello!")))
  let budget = @eval.EvalBudget::new(@eval.EvalLimits::default())
  let pick_res = @eval.resolve_default(
    lookup_regular_field(pruned, "pick").unwrap(),
    budget,
    validator=validator_resolver,
  )
  match pick_res {
    Constrained(String("hello"), _) => ()
    _ => fail("expected constrained \"hello\" after pruning default \"ab\"")
  }
  let match_ok_res = @eval.resolve_default(
    lookup_regular_field(pruned, "match_ok").unwrap(),
    budget,
    validator=validator_resolver,
  )
  assert_false(match_ok_res.is_bottom())
  let match_bad_res = @eval.resolve_default(
    lookup_regular_field(pruned, "match_bad").unwrap(),
    budget,
    validator=validator_resolver,
  )
  assert_true(match_bad_res.is_bottom())
  assert_eq(match_bad_res.errors()[0].kind, ValueConflict)
}

///|
test "eval_files_expr_with_config: cross-file fields, defs, selectors, and isolation" {
  let pkg_resolver = fn(
    pkg : String,
    fn_name : String,
    args : Array[@eval.Value],
    _budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    if pkg == "strings" && fn_name == "ToUpper" && args.length() == 1 {
      match args[0] {
        String(s) => Some(String(s.to_upper()))
        _ => None
      }
    } else if pkg == "strings" && fn_name == "ToLower" && args.length() == 1 {
      match args[0] {
        String(s) => Some(String(s.to_lower()))
        _ => None
      }
    } else {
      None
    }
  }
  let cfg = @eval.EvalConfig::new(pkg_resolver~)
  let file_a =
    #|import s "strings"
    #|let secret = 10
    #|a: secret + 5
    #|#Def: {
    #|  x: int & >0
    #|  tag: s.ToUpper("ok")
    #|}
    #|nested: {
    #|  b: [100, 200]
    #|}
  let file_b =
    #|import st "strings"
    #|let secret = 20
    #|b: secret + 7
    #|label: st.ToLower("HI")
    #|for k, v in {dyn1: 1, dyn2: 2} {
    #|  (k): v * 10
    #|}
  // Cross-file arithmetic
  assert_eq(
    @eval.eval_sources_expr_with_config([file_a, file_b], "a + b", cfg),
    Int(42N),
  )
  // Definition lookup
  let def_v = @eval.eval_sources_expr_with_config([file_a, file_b], "#Def", cfg)
  assert_false(def_v.is_bottom())
  assert_eq(lookup_regular_field(def_v, "tag"), Some(String("OK")))
  // Nested selector and index
  assert_eq(
    @eval.eval_sources_expr_with_config([file_a, file_b], "nested.b[0]", cfg),
    Int(100N),
  )
  // Dynamic comprehension fields visible in package scope
  assert_eq(
    @eval.eval_sources_expr_with_config([file_a, file_b], "dyn1 + dyn2", cfg),
    Int(30N),
  )
  // Cross-file distinct import aliases do not interfere
  assert_eq(
    @eval.eval_sources_expr_with_config([file_a, file_b], "label", cfg),
    String("hi"),
  )
  // File-private let does NOT leak into expr (both multi-file and single-file)
  let leak_multi = @eval.eval_sources_expr_with_config(
    [file_a, file_b],
    "secret",
    cfg,
  )
  assert_true(leak_multi.is_bottom())
  assert_eq(leak_multi.errors()[0].kind, UndefinedRef)
  let leak_single = @eval.eval_sources_expr_with_config([file_a], "secret", cfg)
  assert_true(leak_single.is_bottom())
  assert_eq(leak_single.errors()[0].kind, UndefinedRef)
  // File-private import alias does NOT leak into expr
  let leak_imp = @eval.eval_sources_expr_with_config(
    [file_a],
    "s.ToUpper(\"x\")",
    cfg,
  )
  assert_true(leak_imp.is_bottom())
  assert_eq(leak_imp.errors()[0].kind, UndefinedRef)
  // Root embedded struct fields visible to expr
  let emb_src =
    #|#Base: {x: 7}
    #|#Base
  assert_eq(@eval.eval_sources_expr_with_config([emb_src], "x", cfg), Int(7N))

  // Package-root pattern constraint conflict MUST be enforced when evaluating `-e x`
  let pat_bad =
    #|[string]: int
    #|x: "bad"
  let pat_bad_res = @eval.eval_sources_expr_with_config([pat_bad], "x", cfg)
  assert_true(pat_bad_res.is_bottom())
  assert_eq(pat_bad_res.errors()[0].kind, TypeConflict)

  // Cross-file package-root pattern constraint conflict MUST also be enforced
  let cross_pat_bad = @eval.eval_sources_expr_with_config(
    ["[string]: int", "x: \"bad\""],
    "x",
    cfg,
  )
  assert_true(cross_pat_bad.is_bottom())
  assert_eq(cross_pat_bad.errors()[0].kind, TypeConflict)

  // Satisfied package-root pattern constraint returns constrained field value
  let pat_ok =
    #|[string]: int
    #|x: 42
  assert_eq(@eval.eval_sources_expr_with_config([pat_ok], "x", cfg), Int(42N))

  // Package-root pattern injecting nested fields is visible to `-e svc.port`
  let pat_inject =
    #|[string]: { port: *80 | int }
    #|svc: { name: "web" }
  assert_eq(
    @eval.eval_sources_expr_with_config([pat_inject], "svc.name", cfg),
    String("web"),
  )
  let port_v = @eval.eval_sources_expr_with_config(
    [pat_inject],
    "svc.port",
    cfg,
  )
  assert_false(port_v.is_bottom())
  assert_eq(
    @eval.resolve_default(
      port_v,
      @eval.EvalBudget::new(@eval.EvalLimits::default()),
    ),
    Int(80N),
  )

  // Package-root closedness violation MUST be enforced on `-e` (cross-file and close() conjunction)
  let closed_schema =
    #|#Strict: { a: int }
    #|#Strict
  let closed_extra =
    #|a: 1
    #|extra: 2
  let closed_bad_res = @eval.eval_sources_expr_with_config(
    [closed_schema, closed_extra],
    "a",
    cfg,
  )
  assert_true(closed_bad_res.is_bottom())
  assert_eq(closed_bad_res.errors()[0].kind, FieldNotAllowed)
  let closed_single_bad = @eval.eval_sources_expr_with_config(
    ["close({ a: int }) & { a: 1, extra: 2 }"],
    "a",
    cfg,
  )
  assert_true(closed_single_bad.is_bottom())
  assert_eq(closed_single_bad.errors()[0].kind, FieldNotAllowed)
}

///|
test "eval_files_expr_with_config: cumulative source bytes, AST nodes, and step budgets" {
  let tiny_bytes = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_source_bytes: 10,
  })
  let b_res = @eval.eval_sources_expr_with_config(
    ["a: 1", "b: 2"],
    "a + b",
    tiny_bytes,
  )
  assert_true(b_res.is_bottom())
  assert_eq(b_res.errors()[0].kind, ResourceLimit)
  let f1 = @syntax.parse_file("a: 1").unwrap()
  let f2 = @syntax.parse_file("b: 2").unwrap()
  let expr = @syntax.parse_expr("a + b").unwrap()
  let tiny_ast = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 8,
  })
  let ast_res = @eval.eval_files_expr_with_config([f1, f2], expr, tiny_ast)
  assert_true(ast_res.is_bottom())
  assert_eq(ast_res.errors()[0].kind, ResourceLimit)
  let tiny_steps = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 2,
  })
  let step_res = @eval.eval_files_expr_with_config([f1, f2], expr, tiny_steps)
  assert_true(step_res.is_bottom())
  assert_eq(step_res.errors()[0].kind, ResourceLimit)
}

///|
test "eval_sources_expr_with_config: optional fields, defs, hidden fields, and root constraints" {
  let cfg = @eval.EvalConfig::default()

  // Uninstantiated optional field MUST fail on `-e a`
  let opt_only = @eval.eval_sources_expr_with_config(["a?: 1"], "a", cfg)
  assert_true(opt_only.is_bottom())
  assert_eq(opt_only.errors()[0].kind, UndefinedRef)
  assert_true(opt_only.errors()[0].message.contains("optional field"))

  // Expression referencing uninstantiated optional field in arithmetic or nested struct MUST fail
  let opt_expr = @eval.eval_sources_expr_with_config(["a?: 1"], "a + 1", cfg)
  assert_true(opt_expr.is_bottom())
  assert_eq(opt_expr.errors()[0].kind, UndefinedRef)
  let opt_nested = @eval.eval_sources_expr_with_config(
    ["a?: 1"],
    "{ x: a }",
    cfg,
  )
  assert_true(opt_nested.is_bottom())
  assert_eq(opt_nested.errors()[0].kind, UndefinedRef)

  // Embedded uninstantiated optional field MUST fail, instantiated MUST succeed
  let emb_opt_missing = @eval.eval_sources_expr_with_config(
    ["#Base: { a?: 1 }\n#Base"],
    "a",
    cfg,
  )
  assert_true(emb_opt_missing.is_bottom())
  assert_eq(emb_opt_missing.errors()[0].kind, UndefinedRef)
  assert_eq(
    @eval.eval_sources_expr_with_config(
      ["#Base: { a?: 1 }\n#Base\na: 1"],
      "a",
      cfg,
    ),
    Int(1N),
  )

  // Instantiated optional field `{a?: 1, a: 1}` MUST succeed and return 1
  assert_eq(
    @eval.eval_sources_expr_with_config(["a?: 1\na: 1"], "a", cfg),
    Int(1N),
  )

  // `{a?: 1, b: a}`: `b` matches normal evaluation, while `-e a` still fails
  let normal_ab = @eval.eval_source("a?: 1\nb: a")
  assert_eq(
    Some(@eval.eval_sources_expr_with_config(["a?: 1\nb: a"], "b", cfg)),
    lookup_regular_field(normal_ab, "b"),
  )
  let opt_a_in_ab = @eval.eval_sources_expr_with_config(
    ["a?: 1\nb: a"],
    "a",
    cfg,
  )
  assert_true(opt_a_in_ab.is_bottom())
  assert_eq(opt_a_in_ab.errors()[0].kind, UndefinedRef)

  // Uninstantiated optional field named like predeclared/builtin does NOT shadow it
  assert_eq(
    @eval.eval_sources_expr_with_config(["int?: 1"], "int", cfg),
    @eval.eval_source("x: int")
    |> v => { lookup_regular_field(v, "x").unwrap() },
  )
  assert_eq(
    @eval.eval_sources_expr_with_config(["len?: 1"], "len([1, 2])", cfg),
    Int(2N),
  )

  // Definitions (#User, _#Secret) and hidden fields (_x) remain resolvable
  let defs_src =
    #|#User: {
    #|  name: string
    #|  role?: string
    #|}
    #|_#Secret: {
    #|  token: string
    #|}
    #|_x: 42
  let user_def = @eval.eval_sources_expr_with_config([defs_src], "#User", cfg)
  assert_false(user_def.is_bottom())
  assert_true(lookup_regular_field(user_def, "name") is Some(_))
  let user_opt = @eval.eval_sources_expr_with_config(
    [defs_src],
    "#User.role",
    cfg,
  )
  assert_true(user_opt.is_bottom())
  assert_eq(user_opt.errors()[0].kind, UndefinedRef)
  let secret_def = @eval.eval_sources_expr_with_config(
    [defs_src],
    "_#Secret",
    cfg,
  )
  assert_false(secret_def.is_bottom())
  assert_true(lookup_regular_field(secret_def, "token") is Some(_))
  assert_eq(
    @eval.eval_sources_expr_with_config([defs_src], "_x", cfg),
    Int(42N),
  )

  // Root pattern constraint & closedness violations remain enforced with optional fields
  let pat_conflict = @eval.eval_sources_expr_with_config(
    ["[string]: int\na?: 1\nb: \"bad\""],
    "a",
    cfg,
  )
  assert_true(pat_conflict.is_bottom())
  assert_eq(pat_conflict.errors()[0].kind, TypeConflict)
  let closed_conflict = @eval.eval_sources_expr_with_config(
    ["#Strict: { a?: int }\n#Strict", "extra: 1"],
    "a",
    cfg,
  )
  assert_true(closed_conflict.is_bottom())
  assert_eq(closed_conflict.errors()[0].kind, FieldNotAllowed)
  let closed_conj_conflict = @eval.eval_sources_expr_with_config(
    ["close({ a?: int }) & { extra: 1 }"],
    "a",
    cfg,
  )
  assert_true(closed_conj_conflict.is_bottom())
  assert_eq(closed_conj_conflict.errors()[0].kind, FieldNotAllowed)
}

///|
test "eval_source_with_config: UTF-8 byte limit counts exact bytes with Int64 early exit" {
  // Four 3-byte Chinese characters in `a: "你好世界"` -> 18 UTF-8 bytes (`a: "`=4 + 12 + `"`=1 = 17 bytes)
  let src = "a: \"你好世界\""
  let ok_limits = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_source_bytes: 17,
  })
  let ok_v = @eval.eval_source_with_config(src, ok_limits)
  assert_false(ok_v.is_bottom())
  assert_eq(lookup_regular_field(ok_v, "a"), Some(String("你好世界")))
  let tight_limits = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_source_bytes: 16,
  })
  let err_v = @eval.eval_source_with_config(src, tight_limits)
  assert_true(err_v.is_bottom())
  assert_eq(err_v.errors()[0].kind, ResourceLimit)
  let neg_limits = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_source_bytes: -1,
  })
  let neg_v = @eval.eval_source_with_config("", neg_limits)
  assert_true(neg_v.is_bottom())
  assert_eq(neg_v.errors()[0].kind, ResourceLimit)
}

///|
test "eval_package_graph_with_config: cross-package defs, selectors, deferred patterns, hidden stripping, and budgets" {
  let base_file = @syntax.parse_file(
    (
      #|package base
      #|_secret: "shh"
      #|_#Internal: { token: string }
      #|prefix: "svc"
      #|"quoted-key": 99
      #|#Config: {
      #|  name: string
      #|  kind?: string
      #|  _hidden_in_def: 123
      #|  opt?: {
      #|    port: int & >0
      #|  }
      #|  items: {
      #|    [K=string]: {
      #|      label: K
      #|    }
      #|  }
      #|}
      #|nested: {
      #|  ok: true
      #|  _priv: "nope"
      #|  _#PrivSub: { v: 1 }
      #|}
    ),
  ).unwrap()
  let mid_file = @syntax.parse_file(
    (
      #|package api
      #|import "example.com/base"
      #|#Service: base.#Config & {
      #|  kind: base.prefix
      #|}
    ),
  ).unwrap()
  let root_file = @syntax.parse_file(
    (
      #|package app
      #|import (
      #|  "example.com/base"
      #|  "example.com/v2:api"
      #|  a2 "example.com/v2:api"
      #|)
      #|q: base."quoted-key"
      #|ok: base.nested.ok
      #|svc1: api.#Service & {
      #|  name: "auth"
      #|  opt: { port: 8080 }
      #|  items: {
      #|    primary: {}
      #|  }
      #|}
      #|svc2: a2.#Service & {
      #|  name: "edge"
      #|  items: {
      #|    fallback: {}
      #|  }
      #|}
    ),
  ).unwrap()
  let deps : Array[@eval.PackageUnit] = [
    { import_path: "example.com/base", pkg_name: "base", files: [base_file], },
    { import_path: "example.com/v2", pkg_name: "api", files: [mid_file], },
  ]
  let cfg = @eval.EvalConfig::default()
  let res = @eval.eval_package_graph_with_config(deps, [root_file], cfg)
  assert_eq(res.errors(), [])
  assert_eq(lookup_regular_field(res, "q"), Some(Int(99N)))
  assert_eq(lookup_regular_field(res, "ok"), Some(Bool(true)))
  let svc1 = lookup_regular_field(res, "svc1").unwrap()
  assert_eq(lookup_regular_field(svc1, "kind"), Some(String("svc")))
  assert_eq(
    lookup_regular_field(lookup_regular_field(svc1, "opt").unwrap(), "port"),
    Some(Int(8080N)),
  )
  let items1 = lookup_regular_field(svc1, "items").unwrap()
  let primary = lookup_regular_field(items1, "primary").unwrap()
  assert_eq(lookup_regular_field(primary, "label"), Some(String("primary")))
  let svc2 = lookup_regular_field(res, "svc2").unwrap()
  let items2 = lookup_regular_field(svc2, "items").unwrap()
  let fallback = lookup_regular_field(items2, "fallback").unwrap()
  assert_eq(lookup_regular_field(fallback, "label"), Some(String("fallback")))

  // Top-level & nested hidden fields/defs must be blocked
  let hid_top = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file("import \"example.com/base\"\nx: base._secret").unwrap(),
    ],
    cfg,
  )
  assert_true(hid_top.is_bottom())
  assert_eq(hid_top.errors()[0].kind, UndefinedRef)
  let hid_def = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file("import \"example.com/base\"\nx: base._#Internal").unwrap(),
    ],
    cfg,
  )
  assert_true(hid_def.is_bottom())
  assert_eq(hid_def.errors()[0].kind, UndefinedRef)
  let hid_nested = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file("import \"example.com/base\"\nx: base.nested._priv").unwrap(),
    ],
    cfg,
  )
  assert_true(hid_nested.is_bottom())
  assert_eq(hid_nested.errors()[0].kind, UndefinedRef)
  let hid_nested_def = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "import \"example.com/base\"\nx: base.nested._#PrivSub",
      ).unwrap(),
    ],
    cfg,
  )
  assert_true(hid_nested_def.is_bottom())
  assert_eq(hid_nested_def.errors()[0].kind, UndefinedRef)
  let hid_in_def = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "import \"example.com/base\"\nx: base.#Config._hidden_in_def",
      ).unwrap(),
    ],
    cfg,
  )
  assert_true(hid_in_def.is_bottom())
  assert_eq(hid_in_def.errors()[0].kind, UndefinedRef)

  // Bare imported user package evaluates to exported struct value; calling package member still errors
  let bare_ok = @eval.eval_package_graph_with_config(
    deps,
    [@syntax.parse_file("import \"example.com/base\"\nx: base").unwrap()],
    cfg,
  )
  assert_eq(bare_ok.errors(), [])
  assert_true(
    lookup_regular_field(lookup_regular_field(bare_ok, "x").unwrap(), "prefix")
    is Some(_),
  )
  let call_err = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file("import \"example.com/base\"\nx: base.prefix(1)").unwrap(),
    ],
    cfg,
  )
  assert_true(call_err.is_bottom())
  assert_eq(call_err.errors()[0].kind, InvalidOp)
  assert_true(call_err.errors()[0].message.contains("cannot call member"))

  // Cumulative AST budget across deps + root_files
  let tight_ast = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 12,
  })
  let ast_boom = @eval.eval_package_graph_with_config(
    deps,
    [root_file],
    tight_ast,
  )
  assert_true(ast_boom.is_bottom())
  assert_eq(ast_boom.errors()[0].kind, ResourceLimit)

  // Step budget exhaustion across deps + root
  let tight_steps = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 5,
  })
  let step_boom = @eval.eval_package_graph_with_config(
    deps,
    [root_file],
    tight_steps,
  )
  assert_true(step_boom.is_bottom())
  assert_eq(step_boom.errors()[0].kind, ResourceLimit)

  // Expression evaluation against package graph
  let expr = @syntax.parse_expr("svc1.name + \":\" + svc2.name").unwrap()
  assert_eq(
    @eval.eval_package_graph_with_config(deps, [root_file], cfg, expr~),
    String("auth:edge"),
  )

  // Missing and optional fields on imported package -> UndefinedRef
  let missing_v = @eval.eval_package_graph_with_config(
    deps,
    [@syntax.parse_file("import \"example.com/base\"\nx: base.nope").unwrap()],
    cfg,
  )
  assert_true(missing_v.is_bottom())
  assert_eq(missing_v.errors()[0].kind, UndefinedRef)

  let dep_with_opt = @eval.PackageUnit::{
    import_path: "example.com/optpkg",
    pkg_name: "optpkg",
    files: [@syntax.parse_file("package optpkg\nopt?: 1\nreq: 2").unwrap()],
  }
  let opt_err = @eval.eval_package_graph_with_config(
    [dep_with_opt],
    [
      @syntax.parse_file("import \"example.com/optpkg\"\nx: optpkg.opt").unwrap(),
    ],
    cfg,
  )
  assert_true(opt_err.is_bottom())
  assert_eq(opt_err.errors()[0].kind, UndefinedRef)

  // Non-regular labels on stdlib import -> InvalidOp
  let stdlib_def_err = @eval.eval_source(
    "import \"strings\"\nx: strings.#NoSuch",
  )
  assert_true(stdlib_def_err.is_bottom())
  assert_eq(stdlib_def_err.errors()[0].kind, InvalidOp)
  let stdlib_str_err = @eval.eval_source(
    "import \"strings\"\nx: strings.\"NoSuch\"",
  )
  assert_true(stdlib_str_err.is_bottom())
  assert_eq(stdlib_str_err.errors()[0].kind, InvalidOp)

  // Dependency with failing determined constraint fails preload
  let validator_cfg = @eval.EvalConfig::new(
    pkg_resolver=fn(pkg, name, args, budget) {
      if pkg == "strings" && name == "MinRunes" {
        Some(
          @eval.make_constrained(
            StringKind(
              @eval.StringBounds::any(),
              @eval.RegexConstraints::empty(),
            ),
            [@eval.ValidatorConstraint::Builtin("strings", "MinRunes", args)],
            budget,
          ),
        )
      } else {
        None
      }
    },
    validator_resolver=fn(pkg, name, args, candidate, _budget) {
      match (pkg, name, args, candidate) {
        ("strings", "MinRunes", [Int(n)], String(s)) =>
          if BigInt::from_int(s.to_array().length()) >= n {
            Pass
          } else {
            Fail([@eval.CueError::new(BoundsConflict, "too short")])
          }
        _ => Unknown
      }
    },
  )
  let bad_dep : @eval.PackageUnit = {
    import_path: "example.com/bad",
    pkg_name: "bad",
    files: [
      @syntax.parse_file(
        "package bad\nimport \"strings\"\ns: strings.MinRunes(5) & \"hi\"",
      ).unwrap(),
    ],
  }
  let dep_fail = @eval.eval_package_graph_with_config(
    [bad_dep],
    [@syntax.parse_file("import \"example.com/bad\"\nx: bad.s").unwrap()],
    validator_cfg,
  )
  assert_true(dep_fail.is_bottom())
  assert_eq(dep_fail.errors()[0].kind, BoundsConflict)
}

///|
test "eval_package_graph_with_config: blocks hidden fields in patterns, aliased patterns, and deferred optionals" {
  let dep_file = @syntax.parse_file(
    (
      #|package dep
      #|m: [string]: {
      #|  a: 1
      #|  _priv: "secret"
      #|  pub: _priv
      #|}
      #|am: [K=string]: {
      #|  _priv: K
      #|  pub: _priv
      #|}
      #|#Cfg: {
      #|  _opt?: int
      #|  opt?: {
      #|    _priv: "secret"
      #|    out: _priv
      #|    mine?: string
      #|  }
      #|}
      #|#Node: {
      #|  val: int
      #|  _hid?: int
      #|  next?: #Node
      #|  detail?: {
      #|    _inner: "hidden_node"
      #|    pub: _inner
      #|  }
      #|}
    ),
  ).unwrap()
  let deps : Array[@eval.PackageUnit] = [
    { import_path: "example.com/dep", pkg_name: "dep", files: [dep_file], },
  ]
  let cfg = @eval.EvalConfig::default()

  // 1. Non-aliased pattern: pub resolves via dep's _priv, direct access fails
  let ok_non_alias = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "package app\nimport \"example.com/dep\"\nx: dep.m & { foo: {} }\n",
      ).unwrap(),
    ],
    cfg,
  )
  assert_eq(ok_non_alias.errors(), [])
  let foo_v = lookup_regular_field(
    lookup_regular_field(ok_non_alias, "x").unwrap(),
    "foo",
  ).unwrap()
  assert_eq(lookup_regular_field(foo_v, "pub"), Some(String("secret")))

  let leak_non_alias = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "package app\nimport \"example.com/dep\"\nx: dep.m & { foo: {} }\ny: x.foo._priv\n",
      ).unwrap(),
    ],
    cfg,
  )
  assert_true(leak_non_alias.is_bottom())
  assert_eq(leak_non_alias.errors()[0].kind, UndefinedRef)

  // 2. Aliased pattern: [K=string] computes pub from K without exposing _priv
  let ok_alias = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "package app\nimport \"example.com/dep\"\nx: dep.am & { bar: {} }\n",
      ).unwrap(),
    ],
    cfg,
  )
  assert_eq(ok_alias.errors(), [])
  let bar_v = lookup_regular_field(
    lookup_regular_field(ok_alias, "x").unwrap(),
    "bar",
  ).unwrap()
  assert_eq(lookup_regular_field(bar_v, "pub"), Some(String("bar")))

  let leak_alias = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "package app\nimport \"example.com/dep\"\nx: dep.am & { bar: {} }\ny: x.bar._priv\n",
      ).unwrap(),
    ],
    cfg,
  )
  assert_true(leak_alias.is_bottom())
  assert_eq(leak_alias.errors()[0].kind, UndefinedRef)

  // 3. Optional struct in #Def & recursive #Node: no cross-pkg collision or leak
  let ok_opt = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        (
          #|package app
          #|import "example.com/dep"
          #|_opt: "local_str"
          #|c: dep.#Cfg & {
          #|  _opt: "still_local"
          #|  opt: {
          #|    _priv: "local"
          #|    mine: _priv
          #|  }
          #|}
          #|n: dep.#Node & {
          #|  val: 1
          #|  _hid: "not_int"
          #|  detail: {}
          #|}
        ),
      ).unwrap(),
    ],
    cfg,
  )
  assert_eq(ok_opt.errors(), [])
  let c_opt = lookup_regular_field(
    lookup_regular_field(ok_opt, "c").unwrap(),
    "opt",
  ).unwrap()
  assert_eq(lookup_regular_field(c_opt, "out"), Some(String("secret")))
  assert_eq(lookup_regular_field(c_opt, "mine"), Some(String("local")))
  let n_det = lookup_regular_field(
    lookup_regular_field(ok_opt, "n").unwrap(),
    "detail",
  ).unwrap()
  assert_eq(lookup_regular_field(n_det, "pub"), Some(String("hidden_node")))

  let leak_opt = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "package app\nimport \"example.com/dep\"\nc: dep.#Cfg & { opt: {} }\ny: c.opt._priv\n",
      ).unwrap(),
    ],
    cfg,
  )
  assert_true(leak_opt.is_bottom())
  assert_eq(leak_opt.errors()[0].kind, UndefinedRef)

  let leak_rec = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file(
        "package app\nimport \"example.com/dep\"\nn: dep.#Node & { val: 1, detail: {} }\ny: n.detail._inner\n",
      ).unwrap(),
    ],
    cfg,
  )
  assert_true(leak_rec.is_bottom())
  assert_eq(leak_rec.errors()[0].kind, UndefinedRef)

  // 4. Bare user package reference evaluates to its exported struct value;
  //    bare stdlib package reference remains disallowed.
  let pkg_as_val = @eval.eval_package_graph_with_config(
    deps,
    [
      @syntax.parse_file("package app\nimport \"example.com/dep\"\nx: dep\n").unwrap(),
    ],
    cfg,
  )
  assert_eq(pkg_as_val.errors(), [])
  let xv = lookup_regular_field(pkg_as_val, "x").unwrap()
  assert_true(lookup_regular_field(xv, "m") is Some(_))
  assert_eq(lookup_regular_field(xv, "_priv"), None)

  let stdlib_as_val = @eval.eval_source("import \"strings\"\nx: strings\n")
  assert_true(stdlib_as_val.is_bottom())
  assert_eq(stdlib_as_val.errors()[0].kind, InvalidOp)
}

///|
test "wave 4: recursive optional-field cycle deferral for structured Draft-07 and cross-def meta-schemas" {
  let list_pkg_resolver = fn(
    pkg : String,
    name : String,
    args : Array[@eval.Value],
    budget : @eval.EvalBudget,
  ) -> @eval.Value? {
    match (pkg, name) {
      ("list", "MinItems") =>
        Some(
          @eval.make_constrained(
            Top,
            [@eval.ValidatorConstraint::Builtin("list", "MinItems", args)],
            budget,
          ),
        )
      ("list", "MatchN") =>
        Some(
          @eval.make_constrained(
            Top,
            [@eval.ValidatorConstraint::Builtin("list", "MatchN", args)],
            budget,
          ),
        )
      _ => None
    }
  }
  let list_validator_resolver = fn(
    pkg : String,
    name : String,
    args : Array[@eval.Value],
    candidate : @eval.Value,
    budget : @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult {
    match (pkg, name) {
      ("list", "MinItems") =>
        match (args, candidate) {
          ([Int(min_n)], List(l)) =>
            if l.tail is Some(_) {
              Pending
            } else if BigInt::from_int(l.elems.length()) >= min_n {
              Pass
            } else {
              Fail([
                @eval.CueError::new(
                  BoundsConflict,
                  "list length \{l.elems.length()} is less than MinItems(\{min_n.to_string()})",
                ),
              ])
            }
          ([Int(_)], Top) => Pending
          _ => Fail([@eval.CueError::new(TypeConflict, "expected list")])
        }
      ("list", "MatchN") =>
        match (args, candidate) {
          ([count_v, List(pats)], List(l)) =>
            if l.tail is Some(_) {
              Pending
            } else {
              let mut matched = 0
              for elem in l.elems {
                let mut ok_elem = false
                for pat in pats.elems {
                  let u = @eval.unify(elem, pat, budget)
                  if !u.is_bottom() && @eval.collect_errors(u).is_empty() {
                    ok_elem = true
                    break
                  }
                }
                if ok_elem {
                  matched += 1
                }
              }
              let cnt_u = @eval.unify(
                Int(BigInt::from_int(matched)),
                count_v,
                budget,
              )
              if cnt_u.is_bottom() {
                Fail([
                  @eval.CueError::new(
                    ValueConflict,
                    "list.MatchN matched \{matched} elements",
                  ),
                ])
              } else {
                Pass
              }
            }
          _ => Pending
        }
      _ => Unknown
    }
  }
  let cfg = @eval.EvalConfig::new(
    pkg_resolver=list_pkg_resolver,
    validator_resolver=list_validator_resolver,
  )
  let check_concrete = fn(
    schema_src : String,
    def_name : String,
    data_src : String,
  ) -> Result[@eval.Value, Array[@eval.CueError]] {
    let sf = @syntax.parse_file(schema_src).unwrap()
    let sess = match @eval.SchemaSession::from_file(sf, cfg).validate_schema() {
      Err(errs) => return Err(errs)
      Ok(s) => s
    }
    let def_sess = match sess.select_def(def_name, Def) {
      Err(errs) => return Err(errs)
      Ok(s) => s
    }
    let de = @syntax.parse_expr(data_src).unwrap()
    let concrete = def_sess.unify_expr(de).resolve_for_concrete()
    let errs = @eval.collect_errors(concrete)
    if !errs.is_empty() {
      return Err(errs)
    }
    match @eval.is_deeply_concrete(concrete, def_sess.budget()) {
      Ok(true) => Ok(concrete)
      Ok(false) =>
        Err([@eval.CueError::new(Incomplete, "expected deeply concrete value")])
      Err(rl) => Err([rl])
    }
  }

  // 1. Exact Draft-07 meta-schema recursive #Def shape with #schemaArray
  let draft7_schema =
    #|import "list"
    #|#Def: bool | close({
    #|  additionalProperties?: #Def
    #|  definitions?: {
    #|    [string]: #Def
    #|  }
    #|  properties?: {
    #|    [string]: #Def
    #|  }
    #|  items?: matchN(>=1, [#Def, #schemaArray])
    #|  allOf?: #schemaArray
    #|  not?: #Def
    #|  type?: string | [...string]
    #|})
    #|#schemaArray: [...#Def] & list.MinItems(1)
  for
    ok_data in [
      "true", "{}", "{ definitions: { foo: { type: \"integer\" } } }", "{ definitions: { foo: { properties: { bar: { type: \"string\" } } } } }",
      "{ definitions: { foo: { items: [{ additionalProperties: { type: \"boolean\" } }] } } }",
      "{ items: { definitions: { nested: { allOf: [{ not: false }] } } } }",
    ] {
    match check_concrete(draft7_schema, "#Def", ok_data) {
      Ok(_) => ()
      Err(errs) =>
        fail(
          "expected Draft-07 instance \{ok_data} to pass, got \{errs[0].message}",
        )
    }
  }

  // Reversed declaration order (#schemaArray before #Def) and selecting #schemaArray directly
  let draft7_reversed =
    #|import "list"
    #|#schemaArray: [...#Def] & list.MinItems(1)
    #|#Def: bool | close({
    #|  definitions?: {
    #|    [string]: #Def
    #|  }
    #|  items?: matchN(>=1, [#Def, #schemaArray])
    #|})
  match
    check_concrete(
      draft7_reversed, "#schemaArray", "[{ definitions: { a: { items: [true] } } }]",
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail("expected reversed #schemaArray to pass, got \{errs[0].message}")
  }

  // Invalid Draft-07 instances at depth 1, 2, 3 must fail with conflict, never CycleError
  for
    bad_case in [
      (
        "{ definitions: { foo: { type: 1 } } }",
        @eval.CueErrorKind::TypeConflict,
      ),
      (
        "{ definitions: { foo: { properties: { bar: { type: 1 } } } } }",
        @eval.CueErrorKind::TypeConflict,
      ),
      (
        "{ definitions: { foo: { items: [{ additionalProperties: { type: 1 } }] } } }",
        @eval.CueErrorKind::ValueConflict,
      ),
      ("{ items: [] }", @eval.CueErrorKind::ValueConflict),
      (
        "{ definitions: { foo: { unknown_kw: 1 } } }",
        @eval.CueErrorKind::FieldNotAllowed,
      ),
    ] {
    let (bad_data, expected_kind) = bad_case
    match check_concrete(draft7_schema, "#Def", bad_data) {
      Ok(_) => fail("expected \{bad_data} to fail")
      Err(errs) => {
        let mut saw_expected = false
        for e in errs {
          assert_true(e.kind != CycleError)
          if e.kind == expected_kind {
            saw_expected = true
          }
        }
        assert_true(saw_expected)
      }
    }
  }
  let closed_obj_schema =
    #|#ObjDef: close({
    #|  definitions?: {
    #|    [string]: #ObjDef
    #|  }
    #|  type?: string
    #|})
  match
    check_concrete(
      closed_obj_schema, "#ObjDef", "{ definitions: { foo: { unknown_kw: 1 } } }",
    ) {
    Ok(_) => fail("expected unknown_kw to fail closedness")
    Err(errs) => assert_eq(errs[0].kind, FieldNotAllowed)
  }

  // 2. Cross-definition mutual recursion (#Meta = #Core & #App, {#Core, #App}, and #Core <-> #App)
  let mutual_schema =
    #|#Meta: #Core & #App
    #|#Core: {
    #|  $defs?: {
    #|    [string]: #Meta
    #|  }
    #|  type?: string
    #|  ...
    #|}
    #|#App: {
    #|  properties?: {
    #|    [string]: #Meta
    #|  }
    #|  allOf?: [...#Meta]
    #|  ...
    #|}
  for
    ok_mutual in [
      "{}", "{ $defs: { a: { type: \"string\" } } }", "{ properties: { p: { allOf: [{ type: \"integer\" }] } } }",
      "{ $defs: { a: { properties: { b: { allOf: [{ $defs: { c: { type: \"boolean\" } } }] } } } } }",
    ] {
    match check_concrete(mutual_schema, "#Meta", ok_mutual) {
      Ok(_) => ()
      Err(errs) =>
        fail(
          "expected mutual recursion \{ok_mutual} to pass, got \{errs[0].message}",
        )
    }
  }
  let mutual_embed_closed =
    #|#Meta: {
    #|  #Core
    #|  #App
    #|}
    #|#Core: {
    #|  $defs?: {
    #|    [string]: #Meta
    #|  }
    #|  type?: string
    #|}
    #|#App: {
    #|  properties?: {
    #|    [string]: #Meta
    #|  }
    #|  allOf?: [...#Meta]
    #|}
  match
    check_concrete(
      mutual_embed_closed, "#Meta", "{ $defs: { a: { properties: { b: { allOf: [{ $defs: { c: { type: \"boolean\" } } }] } } } } }",
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail(
        "expected closed embed mutual recursion to pass, got \{errs[0].message}",
      )
  }
  match
    check_concrete(
      mutual_schema, "#Meta", "{ $defs: { a: { properties: { b: { allOf: [{ $defs: { c: { type: 123 } } }] } } } } }",
    ) {
    Ok(_) => fail("expected mutual depth-3 invalid type to fail")
    Err(errs) => {
      for e in errs {
        assert_true(e.kind != CycleError)
      }
      assert_eq(errs[0].kind, TypeConflict)
    }
  }

  let direct_mutual =
    #|#Core: {
    #|  $defs?: {
    #|    [string]: #App
    #|  }
    #|  type?: string
    #|}
    #|#App: {
    #|  properties?: {
    #|    [string]: #Core
    #|  }
    #|}
  match
    check_concrete(
      direct_mutual, "#Core", "{ $defs: { a: { properties: { b: { $defs: { c: { properties: { d: { type: \"ok\" } } } } } } } } }",
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail("expected direct #Core<->#App to pass, got \{errs[0].message}")
  }

  // 3. Structured optional cycle wrappers: matchN with non-Bottom items, list.MatchN,
  //    disjunction with cyclic branch, and dynamic optional field
  let wrapped_schema =
    #|import "list"
    #|#Def: bool | {
    #|  wrapped_matchn?: matchN(>=1, [{ [string]: #Def }, [...#Def]])
    #|  list_matchn?: list.MatchN(1, [{ [string]: #Def }, [...#Def]])
    #|  disj_opt?: #Def | int
    #|  ("dyn_opt")?: {
    #|    [string]: #Def
    #|  }
    #|  tag?: string
    #|}
  match
    check_concrete(
      wrapped_schema, "#Def", "{ wrapped_matchn: { a: { tag: \"ok\" } }, list_matchn: [[{ tag: \"x\" }]], disj_opt: { disj_opt: 7 }, dyn_opt: { k: { tag: \"v\" } } }",
    ) {
    Ok(_) => ()
    Err(errs) =>
      fail("expected wrapped optional cycles to pass, got \{errs[0].message}")
  }
  match
    check_concrete(
      wrapped_schema, "#Def", "{ disj_opt: { disj_opt: \"bad\" } }",
    ) {
    Ok(_) => fail("expected invalid disj_opt to fail")
    Err(errs) => {
      for e in errs {
        assert_true(e.kind != CycleError)
      }
      assert_eq(errs[0].kind, TypeConflict)
    }
  }

  // 4. True unguarded cycles MUST still return CycleError
  for
    bad_cycle_src in [
      "#Bad: #Bad", "a: b\nb: a", "#Req: { next!: #Req }", "#Req: { next!: #Req }\nx: #Req",
      "#Bad: #Bad\nx: #Bad",
    ] {
    let res = @eval.eval_source(bad_cycle_src)
    let errs = @eval.collect_errors(res)
    assert_false(errs.is_empty())
    assert_eq(errs[0].kind, CycleError)
  }

  // 5. ResourceLimit inside optional field (including sibling of CycleError and DAG)
  //    must fail closed immediately instead of deferring as DeferredCycle
  let rl_sibling_buf = StringBuilder()
  rl_sibling_buf.write_string("#Def: {\n")
  rl_sibling_buf.write_string("  a0: [0]\n")
  for i in 1..<=25 {
    rl_sibling_buf.write_string("  a\{i}: [a\{i - 1}, a\{i - 1}]\n")
  }
  rl_sibling_buf.write_string(
    "  opt?: { cyc: { [string]: #Def }, boom: a25 }\n",
  )
  rl_sibling_buf.write_string("}\n")
  let rl_res = @eval.eval_source(rl_sibling_buf.to_string(), limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 400,
  })
  assert_true(rl_res.is_bottom())
  assert_eq(rl_res.errors()[0].kind, ResourceLimit)
}

///|
test "eval embed contributions are preserved when plan fallback is used" {
  let pos = @eval.eval_source(
    (
      #|u: {
      #|    x: {a: 1}
      #|    {x: {b: 2}}
      #|    y: x & {c: 3}
      #|}
    ),
  )
  assert_false(pos.is_bottom())
  let u_pos = lookup_regular_field(pos, "u").unwrap()
  let x_pos = lookup_regular_field(u_pos, "x").unwrap()
  assert_eq(lookup_regular_field(x_pos, "a"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(x_pos, "b"), Some(Int(BigInt::from_int(2))))
  let y_pos = lookup_regular_field(u_pos, "y").unwrap()
  assert_eq(lookup_regular_field(y_pos, "a"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(y_pos, "b"), Some(Int(BigInt::from_int(2))))
  assert_eq(lookup_regular_field(y_pos, "c"), Some(Int(BigInt::from_int(3))))

  let swap = @eval.eval_source(
    (
      #|u: {
      #|    x: {a: 1}
      #|    {x: {b: 2}}
      #|    y: {c: 3} & x
      #|}
    ),
  )
  assert_false(swap.is_bottom())
  let u_swap = lookup_regular_field(swap, "u").unwrap()
  let y_swap = lookup_regular_field(u_swap, "y").unwrap()
  assert_eq(lookup_regular_field(y_swap, "a"), Some(Int(BigInt::from_int(1))))
  assert_eq(lookup_regular_field(y_swap, "b"), Some(Int(BigInt::from_int(2))))
  assert_eq(lookup_regular_field(y_swap, "c"), Some(Int(BigInt::from_int(3))))

  let conflict = @eval.eval_source(
    (
      #|u: {
      #|    x: {a: 1}
      #|    {x: {b: 2}}
      #|    y: x & {b: 3}
      #|}
    ),
  )
  assert_true(conflict.is_bottom())
  assert_eq(conflict.errors()[0].kind, ValueConflict)
  assert_eq(conflict.errors()[0].path, ["u", "y", "b"])

  let inc = @eval.eval_source(
    (
      #|u: {
      #|    x: {a: int}
      #|    {x: {a: 2}}
      #|    y: x & {b: 3}
      #|}
    ),
  )
  assert_false(inc.is_bottom())
  let u_inc = lookup_regular_field(inc, "u").unwrap()
  let y_inc = lookup_regular_field(u_inc, "y").unwrap()
  assert_eq(lookup_regular_field(y_inc, "a"), Some(Int(BigInt::from_int(2))))
  assert_eq(lookup_regular_field(y_inc, "b"), Some(Int(BigInt::from_int(3))))
}

///|
test "static builtin names allowed in inactive branches but unknown refs fail" {
  let inactive = @eval.eval_source("u: {if false {x: len}, a: 1}")
  assert_false(inactive.is_bottom())
  let u_in = lookup_regular_field(inactive, "u").unwrap()
  assert_eq(lookup_regular_field(u_in, "a"), Some(Int(BigInt::from_int(1))))
  let paren = @eval.eval_source("u: {if false {x: (len)(\"hi\")}, a: 1}")
  assert_false(paren.is_bottom())
  let unknown = @eval.eval_source("u: {if false {x: missing(\"hi\")}, a: 1}")
  assert_true(unknown.is_bottom())
  assert_eq(unknown.errors()[0].kind, UndefinedRef)
  assert_eq(unknown.errors()[0].path, ["u", "x"])
}
