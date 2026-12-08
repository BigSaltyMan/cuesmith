// ============================================================================
// Red-Team Security, DoS Hardening, & Lattice Algebra Property Suite
// ============================================================================

///|
fn rt_fresh_budget() -> @eval.EvalBudget {
  @eval.EvalBudget::new(@eval.EvalLimits::default())
}

///|
fn rt_eval_expr(src : String, limits? : @eval.EvalLimits) -> @eval.Value {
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
fn rt_repeat_str(chunk : String, count : Int32) -> String {
  let sb = StringBuilder()
  for _ in 0..<count {
    sb.write_string(chunk)
  }
  sb.to_string()
}

///|
fn rt_has_error_kind(val : @eval.Value, expected : @eval.CueErrorKind) -> Bool {
  for err in @eval.collect_errors(val) {
    if err.kind == expected {
      return true
    }
  }
  for err in val.errors() {
    if err.kind == expected {
      return true
    }
  }
  false
}

///|
fn rt_is_cycle_or_limit(val : @eval.Value) -> Bool {
  rt_has_error_kind(val, CycleError) || rt_has_error_kind(val, ResourceLimit)
}

///|
/// Semantic normalization for lattice property comparison.
///
/// Normalizes `Bottom` payloads to a single canonical sentinel (so semantic
/// comparison ignores raw error message text, spans, or error counts), normalizes
/// `-0.0` to `0.0`, and recursively normalizes structs, lists, disjunctions, and
/// constraints.
fn rt_canonical_bottom() -> @eval.Value {
  Bottom([@eval.CueError::new(ValueConflict, "_|_")])
}

///|
fn rt_normalize_allowed_set(rule : @eval.AllowedSet) -> @eval.AllowedSet {
  let fields = rule.fields.copy()
  fields.sort()
  let uniq_fields : Array[String] = []
  for f in fields {
    if uniq_fields.is_empty() || uniq_fields[uniq_fields.length() - 1] != f {
      uniq_fields.push(f)
    }
  }
  let pats : Array[(String, @eval.Value)] = []
  for p in rule.patterns {
    let np = rt_normalize_semantic(p)
    pats.push((rt_sem_key(np), np))
  }
  pats.sort_by(fn(a, b) { a.0.compare(b.0) })
  let uniq_pats : Array[@eval.Value] = []
  for i, pair in pats {
    if i == 0 || pair.0 != pats[i - 1].0 {
      uniq_pats.push(pair.1)
    }
  }
  { fields: uniq_fields, patterns: uniq_pats, allow_all: rule.allow_all, }
}

///|
fn rt_normalize_semantic(val : @eval.Value) -> @eval.Value {
  match val {
    Top => Top
    Bottom(_) => rt_canonical_bottom()
    Null => Null
    BoolKind => BoolKind
    Bool(b) => Bool(b)
    NumKind(nb) => NumKind(nb)
    Int(n) => Int(n)
    Float(d) => Float(if d.is_zero() { @eval.Decimal::zero() } else { d })
    StringKind(sb, rc) => StringKind(sb, rc)
    String(s) => String(s)
    BytesKind(bb) => BytesKind(bb)
    Bytes(bs) => Bytes(bs)
    Struct(s) => {
      let norm_fields : Array[@eval.StructField] = []
      for f in s.fields {
        norm_fields.push({ ..f, value: rt_normalize_semantic(f.value), })
      }
      let norm_pats : Array[@eval.PatternConstraint] = []
      for p in s.patterns {
        norm_pats.push({
          key_constraint: rt_normalize_semantic(p.key_constraint),
          value_constraint: rt_normalize_semantic(p.value_constraint),
          alias_name: p.alias_name,
        })
      }
      let norm_rules : Array[@eval.AllowedSet] = []
      for r in s.closed_rules {
        norm_rules.push(rt_normalize_allowed_set(r))
      }
      Struct(
        @eval.StructValue::normalized(
          norm_fields,
          norm_pats,
          norm_rules,
          s.allow_ellipsis,
        ),
      )
    }
    List(l) => {
      let norm_elems : Array[@eval.Value] = []
      for e in l.elems {
        norm_elems.push(rt_normalize_semantic(e))
      }
      let norm_tail = match l.tail {
        Some(t) => Some(rt_normalize_semantic(t))
        None => None
      }
      List({ elems: norm_elems, tail: norm_tail, })
    }
    Disjunction(d) => {
      let keyed : Array[(String, @eval.Disjunct)] = []
      for item in d.items {
        let nv = rt_normalize_semantic(item.value)
        keyed.push(
          (rt_sem_key(nv), { value: nv, is_default: item.is_default, }),
        )
      }
      keyed.sort_by(fn(a, b) { a.0.compare(b.0) })
      let dedup : Array[@eval.Disjunct] = []
      let mut prev_key = ""
      for i, pair in keyed {
        if i > 0 && pair.0 == prev_key {
          let last = dedup.length() - 1
          if pair.1.is_default && !dedup[last].is_default {
            dedup[last] = { value: dedup[last].value, is_default: true, }
          }
        } else {
          dedup.push(pair.1)
          prev_key = pair.0
        }
      }
      Disjunction({ items: dedup, default_eliminated: d.default_eliminated, })
    }
    Constrained(inner, cs) => {
      let ni = rt_normalize_semantic(inner)
      let ncs : Array[@eval.ValidatorConstraint] = []
      for c in cs {
        match c {
          MatchN(cnt, pats) => {
            let npats : Array[@eval.Value] = []
            for p in pats {
              npats.push(rt_normalize_semantic(p))
            }
            ncs.push(MatchN(rt_normalize_semantic(cnt), npats))
          }
          Builtin(pkg, name, args) => {
            let nargs : Array[@eval.Value] = []
            for a in args {
              nargs.push(rt_normalize_semantic(a))
            }
            ncs.push(Builtin(pkg, name, nargs))
          }
        }
      }
      Constrained(ni, ncs)
    }
  }
}

///|
fn rt_write_sem_key(val : @eval.Value, buf : StringBuilder) -> Unit {
  match val {
    Top => buf.write_string("0:_")
    Bottom(_) => buf.write_string("1:_|_")
    Null => buf.write_string("2:null")
    BoolKind => buf.write_string("3:bool")
    Bool(b) => buf.write_string(if b { "4:true" } else { "4:false" })
    NumKind(nb) => {
      buf.write_string("5:")
      buf.write_string(nb.format())
    }
    Int(n) => {
      buf.write_string("6:")
      buf.write_string(n.to_string())
    }
    Float(d) => {
      buf.write_string("7:")
      buf.write_string(@eval.NumValue::Float(d).format())
    }
    StringKind(sb, rc) => {
      buf.write_string("8:")
      buf.write_string(sb.format())
      buf.write_char('|')
      buf.write_string(rc.format())
    }
    String(s) => {
      buf.write_string("9:")
      buf.write_string(s.length().to_string())
      buf.write_char(':')
      buf.write_string(s)
    }
    BytesKind(bb) => {
      buf.write_string("A:")
      buf.write_string(bb.format())
    }
    Bytes(bs) => {
      buf.write_string("B:")
      buf.write_string(bs.length().to_string())
      buf.write_char(':')
      for b in bs {
        buf.write_string(b.to_int().to_string())
        buf.write_char(',')
      }
    }
    Struct(s) => {
      buf.write_string("C:{")
      for i, f in s.fields {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(
          match f.kind {
            Regular => "0"
            Def => "1"
            Hidden => "2"
            HiddenDef => "3"
          },
        )
        buf.write_char(':')
        buf.write_string(f.name.length().to_string())
        buf.write_char(':')
        buf.write_string(f.name)
        buf.write_char(':')
        buf.write_string(
          match f.constraint {
            Normal => "n"
            Optional => "o"
            Required => "r"
          },
        )
        buf.write_char('=')
        rt_write_sem_key(f.value, buf)
      }
      buf.write_string(";p=[")
      for i, p in s.patterns {
        if i > 0 {
          buf.write_char(',')
        }
        rt_write_sem_key(p.key_constraint, buf)
        buf.write_char(':')
        rt_write_sem_key(p.value_constraint, buf)
      }
      buf.write_string("];c=[")
      for i, r in s.closed_rules {
        if i > 0 {
          buf.write_char(',')
        }
        buf.write_string(if r.allow_all { "*" } else { "f(" })
        for j, fname in r.fields {
          if j > 0 {
            buf.write_char(',')
          }
          buf.write_string(fname.length().to_string())
          buf.write_char(':')
          buf.write_string(fname)
        }
        buf.write_string(")/p(")
        for j, pat in r.patterns {
          if j > 0 {
            buf.write_char(',')
          }
          rt_write_sem_key(pat, buf)
        }
        buf.write_char(')')
      }
      buf.write_string("];e=")
      buf.write_string(if s.allow_ellipsis { "1" } else { "0" })
      buf.write_char('}')
    }
    List(l) => {
      buf.write_string("D:[")
      for i, e in l.elems {
        if i > 0 {
          buf.write_char(',')
        }
        rt_write_sem_key(e, buf)
      }
      match l.tail {
        Some(t) => {
          buf.write_string(";...")
          rt_write_sem_key(t, buf)
        }
        None => ()
      }
      buf.write_char(']')
    }
    Disjunction(d) => {
      buf.write_string(if d.default_eliminated { "E:1:(" } else { "E:0:(" })
      for i, item in d.items {
        if i > 0 {
          buf.write_char('|')
        }
        if item.is_default {
          buf.write_char('*')
        }
        rt_write_sem_key(item.value, buf)
      }
      buf.write_char(')')
    }
    Constrained(inner, cs) => {
      buf.write_string("F:(")
      rt_write_sem_key(inner, buf)
      buf.write_string(";v=[")
      for i, c in cs {
        if i > 0 {
          buf.write_char(',')
        }
        match c {
          MatchN(cnt, pats) => {
            buf.write_string("m(")
            rt_write_sem_key(cnt, buf)
            buf.write_char(',')
            for j, p in pats {
              if j > 0 {
                buf.write_char(',')
              }
              rt_write_sem_key(p, buf)
            }
            buf.write_char(')')
          }
          Builtin(pkg, name, args) => {
            buf.write_string("b(")
            buf.write_string(pkg)
            buf.write_char('.')
            buf.write_string(name)
            buf.write_char(',')
            for j, a in args {
              if j > 0 {
                buf.write_char(',')
              }
              rt_write_sem_key(a, buf)
            }
            buf.write_char(')')
          }
        }
      }
      buf.write_string("])")
    }
  }
}

///|
fn rt_sem_key(val : @eval.Value) -> String {
  let buf = StringBuilder()
  rt_write_sem_key(val, buf)
  buf.to_string()
}

///|
fn rt_sem_eq(a : @eval.Value, b : @eval.Value) -> Bool {
  rt_normalize_semantic(a) == rt_normalize_semantic(b)
}

// ============================================================================
// 1. Adversarial DoS & Fail-Closed Security Tests
// ============================================================================

///|
test "redteam (a): disjunction explosion hits DisjunctionBranchesExceeded" {
  // 12 distinct struct disjunction factors = 2^12 = 4096 Cartesian branches > default 256
  let sb = StringBuilder()
  for i in 0..<12 {
    if i > 0 {
      sb.write_string(" & ")
    }
    sb.write_string("({f\{i}: 1} | {f\{i}: 2})")
  }
  let exploded = rt_eval_expr(sb.to_string())
  assert_true(exploded.is_bottom())
  assert_eq(exploded.errors()[0].kind, ResourceLimit)
  assert_true(exploded.errors()[0].message.contains("disjunction branches"))

  // Wide disjunction (>256 distinct branches, grouped within parser AST depth cap)
  // fails closed with ResourceLimit
  let sb_wide = StringBuilder()
  for g in 0..<15 {
    if g > 0 {
      sb_wide.write_string(" | ")
    }
    sb_wide.write_char('(')
    for j in 0..<20 {
      if j > 0 {
        sb_wide.write_string(" | ")
      }
      sb_wide.write_string((g * 20 + j).to_string())
    }
    sb_wide.write_char(')')
  }
  let wide = rt_eval_expr(sb_wide.to_string())
  assert_true(wide.is_bottom())
  assert_eq(wide.errors()[0].kind, ResourceLimit)
  assert_true(wide.errors()[0].message.contains("disjunction branches"))

  // Identical scalar disjunction factors deduplicate cleanly without explosion
  let sb_same = StringBuilder()
  for i in 0..<12 {
    if i > 0 {
      sb_same.write_string(" & ")
    }
    sb_same.write_string("(1 | 2)")
  }
  let same = rt_eval_expr(sb_same.to_string())
  assert_false(same.is_bottom())
  let expected_1_or_2 = rt_eval_expr("1 | 2")
  assert_true(rt_sem_eq(same, expected_1_or_2))
}

///|
test "redteam (b): mutual, indirect, #Def, and comprehension/list cycles fail closed" {
  // 2-way mutual arithmetic cycle
  let c2 = @eval.eval_source(
    (
      #|a: b + 1
      #|b: a + 1
    ),
  )
  assert_true(c2.is_bottom() || !@eval.collect_errors(c2).is_empty())
  assert_true(rt_is_cycle_or_limit(c2))

  // 3-way indirect cycle a -> b -> c -> a
  let c3 = @eval.eval_source(
    (
      #|a: b + 1
      #|b: c + 1
      #|c: a + 1
    ),
  )
  assert_true(c3.is_bottom() || !@eval.collect_errors(c3).is_empty())
  assert_true(rt_is_cycle_or_limit(c3))

  // Cyclic #Def alias chain
  let c_def_alias = @eval.eval_source(
    (
      #|#A: #B
      #|#B: #A
      #|x: #A
    ),
  )
  assert_true(
    c_def_alias.is_bottom() || !@eval.collect_errors(c_def_alias).is_empty(),
  )
  assert_true(rt_is_cycle_or_limit(c_def_alias))

  // Self-recursive #Def instantiation
  let c_def_rec = @eval.eval_source(
    (
      #|#Node: {
      #|  val: 1
      #|  next: #Node
      #|}
      #|root: #Node
    ),
  )
  assert_true(
    c_def_rec.is_bottom() || !@eval.collect_errors(c_def_rec).is_empty(),
  )
  assert_true(rt_is_cycle_or_limit(c_def_rec))

  // Self-referential empty list/struct comprehensions converge cleanly (`cue v0.12.1`)
  let self_list_comp = @eval.eval_source(
    (
      #|xs: [for x in xs { x + 1 }]
    ),
  )
  assert_false(self_list_comp.is_bottom())
  let self_struct_comp = @eval.eval_source(
    (
      #|obj: {
      #|  for k, v in obj {
      #|    (k): v
      #|  }
      #|}
    ),
  )
  assert_false(self_struct_comp.is_bottom())

  // Mutual comprehension cycle and self-comprehension introducing new fields still fail closed
  let c_list_comp = @eval.eval_source(
    (
      #|a: { for k, v in b { (k): v } }
      #|b: { for k, v in a { (k): v } }
    ),
  )
  assert_true(
    c_list_comp.is_bottom() || !@eval.collect_errors(c_list_comp).is_empty(),
  )
  assert_true(rt_is_cycle_or_limit(c_list_comp))

  let c_struct_comp = @eval.eval_source(
    (
      #|obj: {
      #|  a: 1
      #|  for k, v in obj {
      #|    if k == "a" {
      #|      b: v + 1
      #|    }
      #|  }
      #|}
    ),
  )
  assert_true(
    c_struct_comp.is_bottom() || !@eval.collect_errors(c_struct_comp).is_empty(),
  )
  assert_true(rt_is_cycle_or_limit(c_struct_comp))
}

///|
test "redteam (c): deep nesting evaluation exceeds max_depth with ResourceLimit" {
  let shallow_limits : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_depth: 16,
  }
  let shallow_cfg = @eval.EvalConfig::new(limits=shallow_limits)

  // Deeply nested structs (40 levels parses cleanly, exceeds eval max_depth=16)
  let sb_struct = StringBuilder()
  for _ in 0..<40 {
    sb_struct.write_string("{ a: ")
  }
  sb_struct.write_char('1')
  for _ in 0..<40 {
    sb_struct.write_string(" }")
  }
  let res_struct = @eval.eval_source_with_config(
    sb_struct.to_string(),
    shallow_cfg,
  )
  assert_true(rt_has_error_kind(res_struct, ResourceLimit))

  // Also test default max_depth=128 with 95 nested structs (passes parser depth 128, exceeds eval depth 128)
  let sb_struct_def = StringBuilder()
  for _ in 0..<95 {
    sb_struct_def.write_string("{ a: ")
  }
  sb_struct_def.write_char('1')
  for _ in 0..<95 {
    sb_struct_def.write_string(" }")
  }
  let res_struct_def = @eval.eval_source(sb_struct_def.to_string())
  assert_true(rt_has_error_kind(res_struct_def, ResourceLimit))

  // Deeply nested lists
  let sb_list = StringBuilder()
  for _ in 0..<40 {
    sb_list.write_char('[')
  }
  sb_list.write_char('1')
  for _ in 0..<40 {
    sb_list.write_char(']')
  }
  let res_list = rt_eval_expr(sb_list.to_string(), limits=shallow_limits)
  assert_true(rt_has_error_kind(res_list, ResourceLimit))

  // Deeply nested disjunctions:
  // (1) Nested disjunctions interleaved with conjunction/structs exceed eval max_depth
  let sb_disj = StringBuilder()
  for i in 0..<25 {
    sb_disj.write_string("\{i} | { a: ")
  }
  sb_disj.write_string("999")
  for _ in 0..<25 {
    sb_disj.write_string(" }")
  }
  let res_disj = rt_eval_expr(sb_disj.to_string(), limits=shallow_limits)
  assert_true(rt_has_error_kind(res_disj, ResourceLimit))

  // (2) Programmatic nested Disjunction values exceed flatten_disjuncts max_depth
  let mut deep_disj : @eval.Value = Int(1N)
  for _ in 0..<25 {
    deep_disj = Disjunction({
      items: [{ value: deep_disj, is_default: false, }],
      default_eliminated: false,
    })
  }
  let res_flat_disj = @eval.make_disjunction(
    [{ value: deep_disj, is_default: false, }],
    @eval.EvalBudget::new(shallow_limits),
  )
  assert_true(res_flat_disj.is_bottom())
  assert_eq(res_flat_disj.errors()[0].kind, ResourceLimit)

  // Deeply nested comprehensions
  let sb_comp = StringBuilder()
  for _ in 0..<30 {
    sb_comp.write_string("if true { ")
  }
  sb_comp.write_string("a: 1")
  for _ in 0..<30 {
    sb_comp.write_string(" }")
  }
  let res_comp = @eval.eval_source_with_config(sb_comp.to_string(), shallow_cfg)
  assert_true(rt_has_error_kind(res_comp, ResourceLimit))

  // Deeply nested programmatic Value unification exceeding default max_depth=128
  let mut deep_a : @eval.Value = Int(1N)
  let mut deep_b : @eval.Value = Int(1N)
  for _ in 0..<140 {
    deep_a = List({ elems: [deep_a], tail: None, })
    deep_b = List({ elems: [deep_b], tail: None, })
  }
  let res_unify_deep = @eval.unify(deep_a, deep_b, rt_fresh_budget())
  assert_true(res_unify_deep.is_bottom())
  assert_eq(res_unify_deep.errors()[0].kind, ResourceLimit)
}

///|
test "redteam (d): pathological regex / ReDoS defense and malformed patterns" {
  // Classic catastrophic backtracking pattern `(a+)+b` against 80 'a's + 'c'
  // Linear-time Thompson NFA terminates immediately as RegexConflict.
  let evil_input = rt_repeat_str("a", 80) + "c"
  let redos_src = "x: =~\"(a+)+b\" & \"\{evil_input}\""
  let redos_v = @eval.eval_source(redos_src)
  assert_true(redos_v.is_bottom())
  assert_eq(redos_v.errors()[0].kind, RegexConflict)

  // Binary `=~` operator with same ReDoS payload returns Bool(false) fast
  let redos_bool = rt_eval_expr("\"\{evil_input}\" =~ \"(a+)+b\"")
  assert_eq(redos_bool, Bool(false))

  // Nested quantifier variant `((a+)+)+b` and `(a|aa)+b`
  let redos2 = @eval.eval_source("x: =~\"((a+)+)+b\" & \"\{evil_input}\"")
  assert_true(redos2.is_bottom())
  assert_eq(redos2.errors()[0].kind, RegexConflict)
  let redos3 = @eval.eval_source("x: =~\"(a|aa)+b\" & \"\{evil_input}\"")
  assert_true(redos3.is_bottom())
  assert_eq(redos3.errors()[0].kind, RegexConflict)

  // Huge repetition count `{100000}` rejected cleanly by compiler bounds
  let huge_rep = @eval.eval_source("x: =~\"a{100000}\" & \"a\"")
  assert_true(huge_rep.is_bottom())
  assert_true(
    rt_has_error_kind(huge_rep, RegexConflict) ||
    rt_has_error_kind(huge_rep, ResourceLimit) ||
    rt_has_error_kind(huge_rep, SyntaxError),
  )

  // Invalid regex syntax and escapes return structured bottom errors without panics
  let bad_patterns = [
    "[unclosed", "(abc", "*leading", "(?P<bad", "a{5,2}", "\\p{NoSuchScript}", "a\\xZZ",
  ]
  for pat in bad_patterns {
    let v = @eval.eval_source("x: =~#\"\{pat}\"# & \"abc\"")
    assert_true(v.is_bottom())
    assert_false(v.errors().is_empty())
  }
}

///|
test "redteam (e): numeric boundary extremes, BigInt, float overflow, -0.0, contradictory bounds" {
  // Int64 min/max exact handling (CUE ints are arbitrary-precision BigInt, no Int64 wraparound)
  let int64_src =
    #|min64: -9223372036854775808
    #|max64: 9223372036854775807
    #|neg_min64: -(-9223372036854775808)
    #|div_min64: (-9223372036854775808) div -1
    #|quo_min64: (-9223372036854775808) quo -1
    #|add_max64: 9223372036854775807 + 1
  let v64 = @eval.eval_source(int64_src)
  assert_false(v64.is_bottom())
  assert_eq(
    lookup_regular_field(v64, "min64"),
    Some(Int(try! @string.parse_bigint("-9223372036854775808"))),
  )
  assert_eq(
    lookup_regular_field(v64, "max64"),
    Some(Int(try! @string.parse_bigint("9223372036854775807"))),
  )
  assert_eq(
    lookup_regular_field(v64, "neg_min64"),
    Some(Int(try! @string.parse_bigint("9223372036854775808"))),
  )
  assert_eq(
    lookup_regular_field(v64, "div_min64"),
    Some(Int(try! @string.parse_bigint("9223372036854775808"))),
  )
  assert_eq(
    lookup_regular_field(v64, "quo_min64"),
    Some(Int(try! @string.parse_bigint("9223372036854775808"))),
  )
  assert_eq(
    lookup_regular_field(v64, "add_max64"),
    Some(Int(try! @string.parse_bigint("9223372036854775808"))),
  )

  // Huge BigInt (10^2000) in unification, bounds, and div-by-zero
  let huge_str = "1" + rt_repeat_str("0", 2000)
  let huge_bi = try! @string.parse_bigint(huge_str)
  let huge_ok = @eval.eval_source(
    "big: \{huge_str}\neq_self: big & \{huge_str}\nbounded: int & >(\{huge_str} - 1) & <(\{huge_str} + 1) & \{huge_str}",
  )
  assert_false(huge_ok.is_bottom())
  assert_eq(lookup_regular_field(huge_ok, "eq_self"), Some(Int(huge_bi)))
  assert_eq(lookup_regular_field(huge_ok, "bounded"), Some(Int(huge_bi)))

  let huge_conflict = rt_eval_expr("\{huge_str} & (\{huge_str} + 1)")
  assert_true(huge_conflict.is_bottom())
  assert_eq(huge_conflict.errors()[0].kind, ValueConflict)

  for op in ["div", "mod", "quo", "rem", "/"] {
    let div0 = rt_eval_expr("\{huge_str} \{op} 0")
    assert_true(div0.is_bottom())
    assert_eq(div0.errors()[0].kind, InvalidOp)
  }

  // Values exceeding IEEE-754 finite range compute cleanly in arbitrary-precision Decimal
  assert_eq(
    rt_eval_expr("1e308 * 10"),
    @eval.Value::decimal(@eval.Decimal::parse("1e309").unwrap()),
  )
  assert_eq(
    rt_eval_expr("1e100000 + 1e100000"),
    @eval.Value::decimal(@eval.Decimal::parse("2e100000").unwrap()),
  )

  // Decimal exponent overflow beyond DECIMAL_MAX_EXP (100_000) fails closed as InvalidOp
  for
    expr in [
      "1e100000 * 10", "1e60000 * 1e60000", "-1e100000 * 10", "1e90000 / 1e-20000",
    ] {
    let ovf = rt_eval_expr(expr)
    assert_true(ovf.is_bottom())
    assert_eq(ovf.errors()[0].kind, InvalidOp)
  }

  // -0.0 normalization across constructor, evaluator, and unification
  assert_eq(@eval.Value::float(-0.0), @eval.Value::float(0.0))
  assert_eq(rt_eval_expr("-0.0"), @eval.Value::float(0.0))
  assert_eq(rt_eval_expr("-0.0 & 0.0"), @eval.Value::float(0.0))
  assert_eq(rt_eval_expr("-0.0 == 0.0"), Bool(true))

  // Contradictory numeric bounds collapse to Bottom(BoundsConflict)
  for
    expr in [
      ">5 & <5", ">=5 & <5", ">5 & <=5", "int & >1.2 & <1.8", "int & >=1.2 & <=1.8",
      "int & >1 & <2",
    ] {
    let bad = rt_eval_expr(expr)
    assert_true(bad.is_bottom())
    assert_eq(bad.errors()[0].kind, BoundsConflict)
  }
}

///|
test "redteam (f): malformed inputs, NUL/control chars, invalid escapes, and source/AST limits" {
  // Raw NUL byte and control chars outside literals fail closed with SyntaxError
  let ctrl_inputs = [
    "a: \u{0}", "a: \u{01}", "a: \u{07}", "a: \u{1b}", "a: \u{7f}", "\u{0}a: 1",
  ]
  for bad in ctrl_inputs {
    let v = @eval.eval_source(bad)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, SyntaxError)
  }

  // Embedded NUL byte inside string literal or comment never truncates or panics
  let nul_str_v = @eval.eval_source("a: \"hello\u{0}world\"")
  assert_false(nul_str_v.is_bottom())
  assert_eq(
    lookup_regular_field(nul_str_v, "a"),
    Some(String("hello\u{0}world")),
  )
  let nul_cmt_v = @eval.eval_source("// comment\u{0}\na: 1")
  assert_false(nul_cmt_v.is_bottom())
  assert_eq(lookup_regular_field(nul_cmt_v, "a"), Some(Int(1N)))

  // Invalid escapes (including \x00 in string literal) & truncated strings/bytes/interpolations fail closed with SyntaxError
  let malformed_inputs = [
    "a: \"\\x00\"", "a: \"\\z\"", "a: \"\\u12\"", "a: \"\\U99999999\"", "a: \"\\uD800\"",
    "a: \"unterminated", "a: \"hello \\(x", "a: 'bytes \\(x", "a: \"\"\"\n  truncated",
    "a: '''\n  truncated", "a: \"\\(1 + )\"",
  ]
  for bad in malformed_inputs {
    let v = @eval.eval_source(bad)
    assert_true(v.is_bottom())
    assert_eq(v.errors()[0].kind, SyntaxError)
  }

  // Source exceeding max_source_bytes fails closed with ResourceLimit before parsing
  let small_src_cfg = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_source_bytes: 128,
  })
  let big_src = "a: \"" + rt_repeat_str("x", 256) + "\""
  let src_limit_v = @eval.eval_source_with_config(big_src, small_src_cfg)
  assert_true(src_limit_v.is_bottom())
  assert_eq(src_limit_v.errors()[0].kind, ResourceLimit)
  assert_true(src_limit_v.errors()[0].message.contains("source size"))

  // AST exceeding max_ast_nodes fails closed with ResourceLimit
  let small_ast_cfg = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_ast_nodes: 20,
  })
  let many_fields = StringBuilder()
  for i in 0..<30 {
    many_fields.write_string("f\{i}: \{i}\n")
  }
  let ast_limit_v = @eval.eval_source_with_config(
    many_fields.to_string(),
    small_ast_cfg,
  )
  assert_true(ast_limit_v.is_bottom())
  assert_eq(ast_limit_v.errors()[0].kind, ResourceLimit)
  assert_true(ast_limit_v.errors()[0].message.contains("AST node"))
}

///|
test "redteam (g): EvalBudget isolation across consecutive evaluations" {
  // Reusing the same EvalConfig after hitting max_eval_steps must not affect subsequent calls
  let tight_steps_cfg = @eval.EvalConfig::new(limits={
    ..@eval.EvalLimits::default(),
    max_eval_steps: 25,
  })
  let big_comp = "xs: [for x in [1,2,3,4,5,6,7,8,9,10] for y in [1,2,3,4,5] { x + y }]"
  let limited = @eval.eval_source_with_config(big_comp, tight_steps_cfg)
  assert_true(rt_has_error_kind(limited, ResourceLimit))

  // Immediate follow-up call with same EvalConfig succeeds cleanly
  let ok1 = @eval.eval_source_with_config("a: 1 + 2", tight_steps_cfg)
  assert_false(ok1.is_bottom())
  assert_eq(lookup_regular_field(ok1, "a"), Some(Int(3N)))

  // Reusing default eval_source after disjunction explosion succeeds cleanly
  let sb = StringBuilder()
  for i in 0..<10 {
    if i > 0 {
      sb.write_string(" & ")
    }
    sb.write_string("({k\{i}: 1} | {k\{i}: 2})")
  }
  let boom = @eval.eval_source("v: " + sb.to_string())
  assert_true(rt_has_error_kind(boom, ResourceLimit))
  let ok2 = @eval.eval_source("v: (*1 | int) & >0")
  assert_false(ok2.is_bottom())
  let v_field = lookup_regular_field(ok2, "v").unwrap()
  assert_eq(@eval.resolve_default(v_field, rt_fresh_budget()), Int(1N))

  // Direct EvalBudget isolation: exhausting b1 leaves b2 untouched
  let tight_lim : @eval.EvalLimits = {
    ..@eval.EvalLimits::default(),
    max_eval_steps: 1,
  }
  let b1 = @eval.EvalBudget::new(tight_lim)
  let b2 = @eval.EvalBudget::new(tight_lim)
  assert_true(b1.consume_step() is Ok(_))
  assert_true(b1.consume_step() is Err(_))
  assert_eq(b2.steps_used(), 0)
  assert_eq(b2.current_depth(), 0)
  assert_eq(@eval.unify(Int(5N), Int(5N), b2), Int(5N))
}

// ============================================================================
// 2. Lattice Algebra Axioms Property Suite
// ============================================================================

///|
fn rt_lattice_grid() -> Array[(String, @eval.Value)] {
  let int_kind : @eval.Value = NumKind(@eval.NumBounds::of_kind(Int))
  let str_kind : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::empty(),
  )
  let gt0 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Gt, @eval.NumValue::int(BigInt::from_int(0))).unwrap(),
  )
  let le10 : @eval.Value = NumKind(
    @eval.NumBounds::from_bound(Le, @eval.NumValue::int(BigInt::from_int(10))).unwrap(),
  )
  let re_a : @eval.Value = StringKind(
    @eval.StringBounds::any(),
    @eval.RegexConstraints::from_match("^a").unwrap(),
  )
  let s_a_int : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [{ name: "a", kind: Regular, constraint: Normal, value: int_kind, }],
      [],
      [],
      false,
    ),
  )
  let s_b_str : @eval.Value = Struct(
    @eval.StructValue::normalized(
      [{ name: "b", kind: Regular, constraint: Normal, value: str_kind, }],
      [],
      [],
      false,
    ),
  )
  let closed_a_int : @eval.Value = @eval.close_value(s_a_int, rt_fresh_budget())
  let disj_1_2 : @eval.Value = @eval.make_disjunction(
    [
      { value: Int(1N), is_default: false, },
      { value: Int(2N), is_default: false, },
    ],
    rt_fresh_budget(),
  )
  let disj_def1_int : @eval.Value = @eval.make_disjunction(
    [
      { value: Int(1N), is_default: true, },
      { value: int_kind, is_default: false, },
    ],
    rt_fresh_budget(),
  )
  let open_list_int : @eval.Value = List({ elems: [], tail: Some(int_kind), })
  let closed_list_12 : @eval.Value = List({
    elems: [Int(1N), Int(2N)],
    tail: None,
  })
  [
    ("_", Top),
    ("_|_", @eval.bottom_err(ValueConflict, "bottom")),
    ("null", Null),
    ("bool", BoolKind),
    ("true", Bool(true)),
    ("int", int_kind),
    (">0", gt0),
    ("<=10", le10),
    ("5", Int(5N)),
    ("string", str_kind),
    ("=~\"^a\"", re_a),
    ("\"abc\"", String("abc")),
    ("{a: int}", s_a_int),
    ("{b: string}", s_b_str),
    ("close({a: int})", closed_a_int),
    ("1 | 2", disj_1_2),
    ("*1 | int", disj_def1_int),
    ("[...int]", open_list_int),
    ("[1, 2]", closed_list_12),
  ]
}

///|
test "lattice axioms: idempotence, top identity, and bottom annihilation across full grid" {
  let grid = rt_lattice_grid()
  let bot = @eval.bottom_err(ValueConflict, "annihilate")
  for pair in grid {
    let (label, a) = pair
    // Idempotence: unify(a, a) == a
    let aa = @eval.unify(a, a, rt_fresh_budget())
    if !rt_sem_eq(aa, a) {
      fail("idempotence failed for \{label}")
    }
    // Top identity: unify(a, Top) == a and unify(Top, a) == a
    let a_top = @eval.unify(a, Top, rt_fresh_budget())
    let top_a = @eval.unify(Top, a, rt_fresh_budget())
    if !rt_sem_eq(a_top, a) {
      fail("right top identity failed for \{label}")
    }
    if !rt_sem_eq(top_a, a) {
      fail("left top identity failed for \{label}")
    }
    // Bottom annihilation: unify(a, Bottom).is_bottom() and unify(Bottom, a).is_bottom()
    let a_bot = @eval.unify(a, bot, rt_fresh_budget())
    let bot_a = @eval.unify(bot, a, rt_fresh_budget())
    if !a_bot.is_bottom() {
      fail("right bottom annihilation failed for \{label}")
    }
    if !bot_a.is_bottom() {
      fail("left bottom annihilation failed for \{label}")
    }
  }
}

///|
test "lattice axioms: commutativity across all 19x19 = 361 pairs" {
  let grid = rt_lattice_grid()
  for pa in grid {
    let (la, a) = pa
    for pb in grid {
      let (lb, b) = pb
      let ab = @eval.unify(a, b, rt_fresh_budget())
      let ba = @eval.unify(b, a, rt_fresh_budget())
      if !rt_sem_eq(ab, ba) {
        fail("commutativity failed for (\{la}, \{lb})")
      }
      let rab = @eval.resolve_default(ab, rt_fresh_budget())
      let rba = @eval.resolve_default(ba, rt_fresh_budget())
      if !rt_sem_eq(rab, rba) {
        fail("resolved-default commutativity failed for (\{la}, \{lb})")
      }
    }
  }
}

///|
test "lattice axioms: associativity across all 19x19x19 = 6859 triples" {
  let grid = rt_lattice_grid()
  for pa in grid {
    let (la, a) = pa
    for pb in grid {
      let (lb, b) = pb
      let ab = @eval.unify(a, b, rt_fresh_budget())
      for pc in grid {
        let (lc, c) = pc
        let lhs = @eval.unify(ab, c, rt_fresh_budget())
        let bc = @eval.unify(b, c, rt_fresh_budget())
        let rhs = @eval.unify(a, bc, rt_fresh_budget())
        if !rt_sem_eq(lhs, rhs) {
          fail("associativity failed for (\{la}, \{lb}, \{lc})")
        }
        let rlhs = @eval.resolve_default(lhs, rt_fresh_budget())
        let rrhs = @eval.resolve_default(rhs, rt_fresh_budget())
        if !rt_sem_eq(rlhs, rrhs) {
          fail(
            "resolved-default associativity failed for (\{la}, \{lb}, \{lc})",
          )
        }
      }
    }
  }
}
