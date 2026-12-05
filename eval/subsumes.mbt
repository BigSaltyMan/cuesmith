///|
/// Options controlling CUE lattice subsumption (`subsumes_with_options`).
#derive(Eq, Debug)
pub(all) struct SubsumesOptions {
  final_mode : Bool
  ignore_closed : Bool
}

///|
/// Returns the default `SubsumesOptions` (`final_mode: false`, `ignore_closed: false`).
pub fn SubsumesOptions::default() -> SubsumesOptions {
  { final_mode: false, ignore_closed: false, }
}

///|
/// Checks CUE lattice subsumption `b ⊑ a` ("`a` subsumes `b`") with default options.
///
/// Enforces step and depth limits in `budget`, returning `Err(CueError)` with
/// `ResourceLimit` if exhausted.
pub fn subsumes(
  a : Value,
  b : Value,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  subsumes_with_options(a, b, budget)
}

///|
/// Checks CUE lattice subsumption `b ⊑ a` ("`a` subsumes `b`") with explicit
/// `options` and optional builtin `validator` resolver.
pub fn subsumes_with_options(
  a : Value,
  b : Value,
  budget : EvalBudget,
  options~ : SubsumesOptions = SubsumesOptions::default(),
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  if options.final_mode {
    let ra = resolve_default(a, budget, validator?)
    let ca = match collapse_bottoms_for_final(ra, budget) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let rb = resolve_default(b, budget, validator?)
    let cb = match collapse_bottoms_for_final(rb, budget) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    let next_opts : SubsumesOptions = { ..options, final_mode: false, }
    return subsumes_inner(ca, cb, next_opts, budget, validator?)
  }
  subsumes_inner(a, b, options, budget, validator?)
}

///|
fn check_bottom_resource_limit(val : Value) -> Result[Unit, CueError] {
  match val {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(())
      }
    _ => Ok(())
  }
}

///|
/// Normalizes any `Struct`, `List`, `Constrained`, or `Disjunction` containing a
/// non-optional `Bottom` (such as an `AmbiguousDefault` produced by
/// `resolve_default`) into top-level `Bottom`, propagating `ResourceLimit` first.
fn collapse_bottoms_for_final(
  val : Value,
  budget : EvalBudget,
) -> Result[Value, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Value, CueError] = match val {
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(Bottom(normalize_bottom_errors(errs)))
      }
    Constrained(inner, cs) =>
      match collapse_bottoms_for_final(inner, budget) {
        Err(e) => Err(e)
        Ok(Bottom(errs)) => Ok(Bottom(errs))
        Ok(clean) => Ok(Constrained(clean, cs))
      }
    Disjunction(d) =>
      if d.items.is_empty() {
        Ok(bottom_err(ValueConflict, "empty disjunction"))
      } else {
        let kept : Array[Disjunct] = []
        let raw_errs : Array[CueError] = []
        let mut saw_bottom = false
        let mut err_opt : CueError? = None
        for item in d.items {
          match collapse_bottoms_for_final(item.value, budget) {
            Err(e) => {
              err_opt = Some(e)
              break
            }
            Ok(Bottom(errs)) => {
              saw_bottom = true
              for err in normalize_bottom_errors(errs) {
                raw_errs.push(err)
              }
            }
            Ok(clean) => kept.push({ ..item, value: clean, })
          }
        }
        match err_opt {
          Some(e) => Err(e)
          None =>
            if kept.is_empty() {
              if saw_bottom {
                Ok(Bottom(dedup_sorted_errors(raw_errs)))
              } else {
                Ok(bottom_err(ValueConflict, "empty disjunction"))
              }
            } else if kept.length() == 1 {
              Ok(kept[0].value)
            } else {
              Ok(Disjunction({ ..d, items: kept, }))
            }
        }
      }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      let raw_errs : Array[CueError] = []
      let mut saw_bottom = false
      let mut err_opt : CueError? = None
      for f in s.fields {
        if f.kind != Regular || f.constraint == Optional {
          new_fields.push(f)
          continue
        }
        match collapse_bottoms_for_final(f.value, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(Bottom(ferrs)) => {
            saw_bottom = true
            for err in normalize_bottom_errors(ferrs) {
              raw_errs.push(err.with_prefix(f.name))
            }
          }
          Ok(clean) => new_fields.push({ ..f, value: clean, })
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None =>
          if saw_bottom {
            Ok(Bottom(dedup_sorted_errors(raw_errs)))
          } else {
            Ok(Struct({ ..s, fields: new_fields, }))
          }
      }
    }
    List(l) => {
      let new_elems : Array[Value] = []
      let raw_errs : Array[CueError] = []
      let mut saw_bottom = false
      let mut err_opt : CueError? = None
      for i, elem in l.elems {
        match collapse_bottoms_for_final(elem, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(Bottom(eerrs)) => {
            saw_bottom = true
            let seg = i.to_string()
            for err in normalize_bottom_errors(eerrs) {
              raw_errs.push(err.with_prefix(seg))
            }
          }
          Ok(clean) => new_elems.push(clean)
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None =>
          if saw_bottom {
            Ok(Bottom(dedup_sorted_errors(raw_errs)))
          } else {
            Ok(List({ elems: new_elems, tail: l.tail, }))
          }
      }
    }
    _ => Ok(val)
  }
  budget.leave_depth()
  res
}

///|
fn is_singleton_concrete_for_subsumes(
  val : Value,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Bool, CueError] = match val {
    Null | Bool(_) | Int(_) | Float(_) | String(_) | Bytes(_) => Ok(true)
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(false)
      }
    Top
    | BoolKind
    | NumKind(_)
    | StringKind(_, _)
    | BytesKind(_)
    | Disjunction(_)
    | Constrained(_, _) => Ok(false)
    List(l) =>
      if l.tail is Some(_) {
        Ok(false)
      } else {
        let mut out : Result[Bool, CueError] = Ok(true)
        for elem in l.elems {
          match is_singleton_concrete_for_subsumes(elem, budget) {
            Err(e) => {
              out = Err(e)
              break
            }
            Ok(false) => {
              out = Ok(false)
              break
            }
            Ok(true) => ()
          }
        }
        out
      }
    Struct(s) =>
      if s.allow_ellipsis ||
        !s.deferred_ids.is_empty() ||
        s.closed_rules.is_empty() {
        Ok(false)
      } else {
        let normal_names : Map[String, Bool] = Map([])
        let mut out : Result[Bool, CueError] = Ok(true)
        for f in s.fields {
          if f.kind != Regular {
            continue
          }
          match f.constraint {
            Optional | Required => {
              out = Ok(false)
              break
            }
            Normal =>
              match is_singleton_concrete_for_subsumes(f.value, budget) {
                Err(e) => {
                  out = Err(e)
                  break
                }
                Ok(false) => {
                  out = Ok(false)
                  break
                }
                Ok(true) => normal_names.set(f.name, true)
              }
          }
        }
        match out {
          Ok(true) => {
            let mut has_singleton_rule = false
            for rule in s.closed_rules {
              if !rule.allow_all && rule.patterns.is_empty() {
                let mut only_normal = true
                for rf in rule.fields {
                  if !normal_names.contains(rf) {
                    only_normal = false
                    break
                  }
                }
                if only_normal {
                  has_singleton_rule = true
                  break
                }
              }
            }
            Ok(has_singleton_rule)
          }
          _ => out
        }
      }
  }
  budget.leave_depth()
  res
}

///|
fn subsumes_inner(
  a : Value,
  b : Value,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = subsumes_dispatch(a, b, options, budget, validator?)
  budget.leave_depth()
  res
}

///|
fn subsumes_dispatch(
  a : Value,
  b : Value,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  match check_bottom_resource_limit(a) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  match check_bottom_resource_limit(b) {
    Err(e) => return Err(e)
    Ok(_) => ()
  }
  match (a, b) {
    (Top, _) => Ok(true)
    (_, Bottom(_)) => Ok(true)
    (Bottom(_), _) => Ok(false)
    (_, Disjunction(db)) => {
      if db.items.is_empty() {
        return Ok(true)
      }
      for item in db.items {
        match subsumes_inner(a, item.value, options, budget, validator?) {
          Err(e) => return Err(e)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      }
      Ok(true)
    }
    (Constrained(va, ca), Constrained(vb, cb)) => {
      match subsumes_inner(va, vb, options, budget, validator?) {
        Err(e) => return Err(e)
        Ok(false) => return Ok(false)
        Ok(true) => ()
      }
      let mut checked_concrete = false
      for c in ca {
        if cb.contains(c) {
          continue
        }
        if !checked_concrete {
          match is_singleton_concrete_for_subsumes(vb, budget) {
            Err(e) => return Err(e)
            Ok(false) => return Ok(false)
            Ok(true) => checked_concrete = true
          }
        }
        match validate_constraints_value(vb, [c], budget, validator?) {
          Ok(_) => ()
          Err(errs) =>
            match first_resource_limit_error(errs) {
              Some(rl) => return Err(rl)
              None => return Ok(false)
            }
        }
      }
      Ok(true)
    }
    (Constrained(va, ca), _) => {
      match subsumes_inner(va, b, options, budget, validator?) {
        Err(e) => return Err(e)
        Ok(false) => return Ok(false)
        Ok(true) => ()
      }
      if ca.is_empty() {
        return Ok(true)
      }
      match is_singleton_concrete_for_subsumes(b, budget) {
        Err(e) => return Err(e)
        Ok(false) => return Ok(false)
        Ok(true) => ()
      }
      match validate_constraints_value(b, ca, budget, validator?) {
        Ok(_) => Ok(true)
        Err(errs) =>
          match first_resource_limit_error(errs) {
            Some(rl) => Err(rl)
            None => Ok(false)
          }
      }
    }
    (Disjunction(da), _) =>
      subsumes_disjunction_left(da, b, options, budget, validator?)
    (_, Constrained(vb, _)) =>
      subsumes_inner(a, vb, options, budget, validator?)
    (_, Top) => Ok(false)
    (Null, Null) => Ok(true)
    (BoolKind, BoolKind) | (BoolKind, Bool(_)) => Ok(true)
    (Bool(x), Bool(y)) => Ok(x == y)
    (Int(x), Int(y)) => Ok(x == y)
    (Float(x), Float(y)) => Ok(x == y)
    (Int(x), NumKind(bb)) => Ok(int_subsumes_num_bounds(x, bb))
    (Float(x), NumKind(bb)) => Ok(float_subsumes_num_bounds(x, bb))
    (NumKind(ba), Int(y)) => Ok(ba.matches(Int(y)) is Ok(_))
    (NumKind(ba), Float(y)) => Ok(ba.matches(Float(y)) is Ok(_))
    (NumKind(ba), NumKind(bb)) => Ok(num_bounds_subsumes(ba, bb))
    (String(x), String(y)) => Ok(x == y)
    (String(x), StringKind(sb, rb)) =>
      Ok(rb.is_empty() && string_subsumes_bounds(x, sb))
    (StringKind(sa, ra), String(y)) =>
      match sa.matches(y) {
        Err(_) => Ok(false)
        Ok(_) => regex_constraints_match_with_budget(ra, y, budget)
      }
    (StringKind(sa, ra), StringKind(sb, rb)) =>
      string_kind_subsumes(sa, ra, sb, rb, budget)
    (Bytes(x), Bytes(y)) => Ok(x == y)
    (Bytes(x), BytesKind(bb)) => Ok(bytes_subsumes_bounds(x, bb))
    (BytesKind(ba), Bytes(y)) => Ok(ba.matches(y) is Ok(_))
    (BytesKind(ba), BytesKind(bb)) => Ok(bytes_bounds_subsumes(ba, bb))
    (List(la), List(lb)) => subsumes_lists(la, lb, options, budget, validator?)
    (Struct(sa), Struct(sb)) =>
      subsumes_structs(sa, sb, options, budget, validator?)
    _ => Ok(false)
  }
}

///|
fn subsumes_disjunction_left(
  da : DisjunctionValue,
  b : Value,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  if b == BoolKind {
    let mut saw_true = false
    let mut saw_false = false
    for item in da.items {
      match subsumes_inner(item.value, BoolKind, options, budget, validator?) {
        Err(e) => return Err(e)
        Ok(true) => return Ok(true)
        Ok(false) => ()
      }
      if !saw_true {
        match
          subsumes_inner(item.value, Bool(true), options, budget, validator?) {
          Err(e) => return Err(e)
          Ok(true) => saw_true = true
          Ok(false) => ()
        }
      }
      if !saw_false {
        match
          subsumes_inner(item.value, Bool(false), options, budget, validator?) {
          Err(e) => return Err(e)
          Ok(true) => saw_false = true
          Ok(false) => ()
        }
      }
      if saw_true && saw_false {
        return Ok(true)
      }
    }
    return Ok(false)
  }
  for item in da.items {
    match subsumes_inner(item.value, b, options, budget, validator?) {
      Err(e) => return Err(e)
      Ok(true) => return Ok(true)
      Ok(false) => ()
    }
  }
  match b {
    NumKind(bb) if bb.kind == Int => Ok(disjunction_covers_int_bounds(da, bb))
    _ => Ok(false)
  }
}

///|
fn int_subsumes_num_bounds(x : BigInt, bb : NumBounds) -> Bool {
  if bb.kind != Int {
    return false
  }
  match normalize_int_bounds(bb.lower, bb.upper, bb.excluded) {
    Err(_) => false
    Ok(norm) =>
      match (norm.lower, norm.upper) {
        (Some((Int(lo), true)), Some((Int(hi), true))) =>
          lo == x && hi == x && norm.matches(Int(x)) is Ok(_)
        _ => false
      }
  }
}

///|
fn float_subsumes_num_bounds(x : Decimal, bb : NumBounds) -> Bool {
  if bb.kind != Float {
    return false
  }
  match normalize_num_bounds(bb.kind, bb.lower, bb.upper, bb.excluded) {
    Err(_) => false
    Ok(norm) =>
      match (norm.lower, norm.upper) {
        (Some((lo, true)), Some((hi, true))) =>
          compare_num(lo, Float(x)) == 0 &&
          compare_num(hi, Float(x)) == 0 &&
          norm.matches(Float(x)) is Ok(_)
        _ => false
      }
  }
}

///|
fn num_bounds_subsumes(ba : NumBounds, bb : NumBounds) -> Bool {
  if !(ba.kind == Number || ba.kind == bb.kind) {
    return false
  }
  if bb.kind == Int {
    let norm_b = match normalize_int_bounds(bb.lower, bb.upper, bb.excluded) {
      Ok(nb) => nb
      Err(_) => return true
    }
    let norm_a = match normalize_int_bounds(ba.lower, ba.upper, ba.excluded) {
      Ok(na) => na
      Err(_) => return false
    }
    if !int_lower_subsumes(norm_a.lower, norm_b.lower) ||
      !int_upper_subsumes(norm_a.upper, norm_b.upper) {
      return false
    }
    for ex in norm_a.excluded {
      if norm_b.matches(ex) is Ok(_) {
        return false
      }
    }
    return true
  }
  let norm_b = match
    normalize_num_bounds(bb.kind, bb.lower, bb.upper, bb.excluded) {
    Ok(nb) => nb
    Err(_) => return true
  }
  let norm_a = match
    normalize_num_bounds(ba.kind, ba.lower, ba.upper, ba.excluded) {
    Ok(na) => na
    Err(_) => return false
  }
  if !ordered_lower_subsumes(norm_a.lower, norm_b.lower, compare_num) ||
    !ordered_upper_subsumes(norm_a.upper, norm_b.upper, compare_num) {
    return false
  }
  for ex in norm_a.excluded {
    let covered = if norm_b.kind == Float {
      match ex {
        Float(d) => norm_b.matches(Float(d)) is Err(_)
        Int(n) =>
          match Decimal::from_bigint(n) {
            Ok(d) => norm_b.matches(Float(d)) is Err(_)
            Err(_) => true
          }
      }
    } else {
      norm_b.matches(ex) is Err(_)
    }
    if !covered {
      return false
    }
  }
  true
}

///|
fn int_lower_subsumes(a : (NumValue, Bool)?, b : (NumValue, Bool)?) -> Bool {
  match (a, b) {
    (None, _) => true
    (Some(_), None) => false
    (Some((Int(va), true)), Some((Int(vb), true))) => va <= vb
    _ => ordered_lower_subsumes(a, b, compare_num)
  }
}

///|
fn int_upper_subsumes(a : (NumValue, Bool)?, b : (NumValue, Bool)?) -> Bool {
  match (a, b) {
    (None, _) => true
    (Some(_), None) => false
    (Some((Int(va), true)), Some((Int(vb), true))) => va >= vb
    _ => ordered_upper_subsumes(a, b, compare_num)
  }
}

///|
fn[T] ordered_lower_subsumes(
  a : (T, Bool)?,
  b : (T, Bool)?,
  cmp : (T, T) -> Int32,
) -> Bool {
  match (a, b) {
    (None, _) => true
    (Some(_), None) => false
    (Some((va, ia)), Some((vb, ib))) => {
      let c = cmp(va, vb)
      if c < 0 {
        true
      } else if c > 0 {
        false
      } else {
        ia || !ib
      }
    }
  }
}

///|
fn[T] ordered_upper_subsumes(
  a : (T, Bool)?,
  b : (T, Bool)?,
  cmp : (T, T) -> Int32,
) -> Bool {
  match (a, b) {
    (None, _) => true
    (Some(_), None) => false
    (Some((va, ia)), Some((vb, ib))) => {
      let c = cmp(va, vb)
      if c > 0 {
        true
      } else if c < 0 {
        false
      } else {
        ia || !ib
      }
    }
  }
}

///|
fn int_bounds_to_closed_intervals(nb : NumBounds) -> Array[(BigInt?, BigInt?)] {
  if nb.kind == Float {
    return []
  }
  let norm = match normalize_int_bounds(nb.lower, nb.upper, nb.excluded) {
    Ok(n) => n
    Err(_) => return []
  }
  let lo : BigInt? = match norm.lower {
    Some((Int(v), _)) => Some(v)
    _ => None
  }
  let hi : BigInt? = match norm.upper {
    Some((Int(v), _)) => Some(v)
    _ => None
  }
  let one = BigInt::from_int(1)
  let out : Array[(BigInt?, BigInt?)] = []
  let mut cur_lo = lo
  for ex in norm.excluded {
    match ex {
      Int(e) => {
        out.push((cur_lo, Some(e - one)))
        cur_lo = Some(e + one)
      }
      Float(_) => ()
    }
  }
  out.push((cur_lo, hi))
  out
}

///|
fn compare_opt_int_lo(a : BigInt?, b : BigInt?) -> Int32 {
  match (a, b) {
    (None, None) => 0
    (None, Some(_)) => -1
    (Some(_), None) => 1
    (Some(x), Some(y)) => normalize_cmp(x.compare(y))
  }
}

///|
fn max_opt_int_hi(a : BigInt?, b : BigInt?) -> BigInt? {
  match (a, b) {
    (None, _) | (_, None) => None
    (Some(x), Some(y)) => Some(if x >= y { x } else { y })
  }
}

///|
fn int_interval_covers(
  outer : (BigInt?, BigInt?),
  inner : (BigInt?, BigInt?),
) -> Bool {
  let lo_ok = match (outer.0, inner.0) {
    (None, _) => true
    (Some(_), None) => false
    (Some(oa), Some(ib)) => oa <= ib
  }
  let hi_ok = match (outer.1, inner.1) {
    (None, _) => true
    (Some(_), None) => false
    (Some(oa), Some(ib)) => oa >= ib
  }
  lo_ok && hi_ok
}

///|
fn disjunction_covers_int_bounds(da : DisjunctionValue, bb : NumBounds) -> Bool {
  let target = int_bounds_to_closed_intervals(bb)
  if target.is_empty() {
    return true
  }
  let raw : Array[(BigInt?, BigInt?)] = []
  for item in da.items {
    match item.value {
      Int(n) => raw.push((Some(n), Some(n)))
      NumKind(ba) =>
        for iv in int_bounds_to_closed_intervals(ba) {
          raw.push(iv)
        }
      _ => ()
    }
  }
  if raw.is_empty() {
    return false
  }
  raw.sort_by(fn(x, y) { compare_opt_int_lo(x.0, y.0) })
  let one = BigInt::from_int(1)
  let merged : Array[(BigInt?, BigInt?)] = [raw[0]]
  for i in 1..<raw.length() {
    let prev = merged[merged.length() - 1]
    let cur = raw[i]
    let adjacent_or_overlap = match (prev.1, cur.0) {
      (None, _) | (_, None) => true
      (Some(phi), Some(clo)) => clo <= phi + one
    }
    if adjacent_or_overlap {
      merged[merged.length() - 1] = (prev.0, max_opt_int_hi(prev.1, cur.1))
    } else {
      merged.push(cur)
    }
  }
  for t in target {
    let mut covered = false
    for m in merged {
      if int_interval_covers(m, t) {
        covered = true
        break
      }
    }
    if !covered {
      return false
    }
  }
  true
}

///|
fn string_subsumes_bounds(x : String, sb : StringBounds) -> Bool {
  match normalize_string_bounds(sb.lower, sb.upper, sb.excluded) {
    Err(_) => false
    Ok(norm) =>
      match (norm.lower, norm.upper) {
        (Some((lo, true)), Some((hi, true))) =>
          lo == x && hi == x && norm.matches(x) is Ok(_)
        _ => false
      }
  }
}

///|
fn regex_constraints_match_with_budget(
  rc : RegexConstraints,
  input : String,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  for pat in rc.positive {
    match compile_regex_with_budget(pat, budget) {
      Err(e) =>
        if e.kind == ResourceLimit {
          return Err(e)
        } else {
          return Ok(false)
        }
      Ok(re) =>
        match re.is_match_with_budget(input, budget) {
          Err(e) =>
            if e.kind == ResourceLimit {
              return Err(e)
            } else {
              return Ok(false)
            }
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
    }
  }
  for pat in rc.negative {
    match compile_regex_with_budget(pat, budget) {
      Err(e) =>
        if e.kind == ResourceLimit {
          return Err(e)
        } else {
          return Ok(false)
        }
      Ok(re) =>
        match re.is_match_with_budget(input, budget) {
          Err(e) =>
            if e.kind == ResourceLimit {
              return Err(e)
            } else {
              return Ok(false)
            }
          Ok(true) => return Ok(false)
          Ok(false) => ()
        }
    }
  }
  Ok(true)
}

///|
fn string_kind_subsumes(
  sa : StringBounds,
  ra : RegexConstraints,
  sb : StringBounds,
  rb : RegexConstraints,
  budget : EvalBudget,
) -> Result[Bool, CueError] {
  for pat in ra.positive {
    if !rb.positive.contains(pat) {
      return Ok(false)
    }
  }
  for pat in ra.negative {
    if !rb.negative.contains(pat) {
      return Ok(false)
    }
  }
  let norm_b = match normalize_string_bounds(sb.lower, sb.upper, sb.excluded) {
    Ok(nb) => nb
    Err(_) => return Ok(true)
  }
  let norm_a = match normalize_string_bounds(sa.lower, sa.upper, sa.excluded) {
    Ok(na) => na
    Err(_) => return Ok(false)
  }
  if !ordered_lower_subsumes(norm_a.lower, norm_b.lower, compare_cue_string) ||
    !ordered_upper_subsumes(norm_a.upper, norm_b.upper, compare_cue_string) {
    return Ok(false)
  }
  for ex in norm_a.excluded {
    if norm_b.matches(ex) is Ok(_) {
      if rb.is_empty() {
        return Ok(false)
      }
      match regex_constraints_match_with_budget(rb, ex, budget) {
        Err(e) => return Err(e)
        Ok(true) => return Ok(false)
        Ok(false) => ()
      }
    }
  }
  Ok(true)
}

///|
fn bytes_subsumes_bounds(x : Bytes, bb : BytesBounds) -> Bool {
  match normalize_bytes_bounds(bb.lower, bb.upper, bb.excluded) {
    Err(_) => false
    Ok(norm) =>
      match (norm.lower, norm.upper) {
        (Some((lo, true)), Some((hi, true))) =>
          lo == x && hi == x && norm.matches(x) is Ok(_)
        _ => false
      }
  }
}

///|
fn bytes_bounds_subsumes(ba : BytesBounds, bb : BytesBounds) -> Bool {
  let norm_b = match normalize_bytes_bounds(bb.lower, bb.upper, bb.excluded) {
    Ok(nb) => nb
    Err(_) => return true
  }
  let norm_a = match normalize_bytes_bounds(ba.lower, ba.upper, ba.excluded) {
    Ok(na) => na
    Err(_) => return false
  }
  if !ordered_lower_subsumes(norm_a.lower, norm_b.lower, compare_cue_bytes) ||
    !ordered_upper_subsumes(norm_a.upper, norm_b.upper, compare_cue_bytes) {
    return false
  }
  for ex in norm_a.excluded {
    if norm_b.matches(ex) is Ok(_) {
      return false
    }
  }
  true
}

///|
fn subsumes_lists(
  la : ListValue,
  lb : ListValue,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  for elem in la.elems {
    match check_bottom_resource_limit(elem) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
  }
  for elem in lb.elems {
    match check_bottom_resource_limit(elem) {
      Err(e) => return Err(e)
      Ok(_) => ()
    }
    if elem.is_bottom() {
      return Ok(true)
    }
  }
  match la.tail {
    None => {
      if !(lb.tail is None) || la.elems.length() != lb.elems.length() {
        return Ok(false)
      }
      for i in 0..<la.elems.length() {
        match
          subsumes_inner(la.elems[i], lb.elems[i], options, budget, validator?) {
          Err(e) => return Err(e)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      }
      Ok(true)
    }
    Some(ta) => {
      if lb.elems.length() < la.elems.length() {
        return Ok(false)
      }
      for i in 0..<la.elems.length() {
        match
          subsumes_inner(la.elems[i], lb.elems[i], options, budget, validator?) {
          Err(e) => return Err(e)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      }
      for i in la.elems.length()..<lb.elems.length() {
        match subsumes_inner(ta, lb.elems[i], options, budget, validator?) {
          Err(e) => return Err(e)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      }
      match lb.tail {
        None => Ok(true)
        Some(tb) => subsumes_inner(ta, tb, options, budget, validator?)
      }
    }
  }
}

///|
fn find_regular_field(
  fields : Array[StructField],
  name : String,
) -> StructField? {
  for f in fields {
    if f.kind == Regular && f.name == name {
      return Some(f)
    }
  }
  None
}

///|
fn is_field_allowed_by_rule_safe(
  name : String,
  rule : AllowedSet,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  if rule.allow_all {
    return Ok(true)
  }
  let in_fields = if is_sorted_strings(rule.fields) {
    sorted_strings_contain(rule.fields, name)
  } else {
    rule.fields.contains(name)
  }
  if in_fields {
    return Ok(true)
  }
  for pat_key in rule.patterns {
    match key_matches(pat_key, name, budget, validator?) {
      Err(e) => return Err(e)
      Ok(true) => return Ok(true)
      Ok(false) => ()
    }
  }
  Ok(false)
}

///|
fn has_effective_closed_rules(s : StructValue) -> Bool {
  if s.allow_ellipsis || s.closed_rules.is_empty() {
    return false
  }
  for r in s.closed_rules {
    if !r.allow_all {
      return true
    }
  }
  false
}

///|
fn struct_allows_regular_field(
  s : StructValue,
  name : String,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  if !has_effective_closed_rules(s) {
    return Ok(true)
  }
  for rule in s.closed_rules {
    match is_field_allowed_by_rule_safe(name, rule, budget, validator?) {
      Err(e) => return Err(e)
      Ok(false) => return Ok(false)
      Ok(true) => ()
    }
  }
  Ok(true)
}

///|
fn effective_pattern_value_for_key(
  patterns : Array[PatternConstraint],
  key_name : String,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Value, CueError] {
  let mut acc : Value = Top
  for pat in patterns {
    match key_matches(pat.key_constraint, key_name, budget, validator?) {
      Err(e) => return Err(e)
      Ok(true) => {
        acc = unify(acc, pat.value_constraint, budget, validator?)
        match check_bottom_resource_limit(acc) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
      }
      Ok(false) => ()
    }
  }
  Ok(acc)
}

///|
fn effective_pattern_value_covering_key_constraint(
  patterns : Array[PatternConstraint],
  target_key : Value,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Value, CueError] {
  let mut acc : Value = Top
  for pat in patterns {
    match
      subsumes_inner(
        pat.key_constraint,
        target_key,
        options,
        budget,
        validator?,
      ) {
      Err(e) => return Err(e)
      Ok(true) => {
        acc = unify(acc, pat.value_constraint, budget)
        match check_bottom_resource_limit(acc) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
      }
      Ok(false) => ()
    }
  }
  Ok(acc)
}

///|
fn extract_finite_string_keys(
  key_constraint : Value,
  budget : EvalBudget,
) -> Result[Array[String]?, CueError] {
  match budget.consume_step() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Array[String]?, CueError] = match key_constraint {
    String(s) => Ok(Some([s]))
    StringKind(sb, rb) =>
      if rb.is_empty() {
        match normalize_string_bounds(sb.lower, sb.upper, sb.excluded) {
          Ok(norm) =>
            match (norm.lower, norm.upper) {
              (Some((lo, true)), Some((hi, true))) =>
                if lo == hi && norm.matches(lo) is Ok(_) {
                  Ok(Some([lo]))
                } else {
                  Ok(None)
                }
              _ => Ok(None)
            }
          Err(_) => Ok(Some([]))
        }
      } else {
        Ok(None)
      }
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(Some([]))
      }
    Disjunction(d) => {
      let keys : Array[String] = []
      let mut all_finite = true
      let mut err_opt : CueError? = None
      for item in d.items {
        match extract_finite_string_keys(item.value, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(None) => {
            all_finite = false
            break
          }
          Ok(Some(sub_keys)) =>
            for sk in sub_keys {
              if !keys.contains(sk) {
                keys.push(sk)
              }
            }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => if all_finite { Ok(Some(keys)) } else { Ok(None) }
      }
    }
    _ => Ok(None)
  }
  budget.leave_depth()
  res
}

///|
fn struct_pattern_covers_closed_rule(
  pa : PatternConstraint,
  sb : StructValue,
  rb : AllowedSet,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  if rb.allow_all {
    let eff_pb = match
      effective_pattern_value_covering_key_constraint(
        sb.patterns,
        pa.key_constraint,
        options,
        budget,
        validator?,
      ) {
      Ok(v) => v
      Err(e) => return Err(e)
    }
    return subsumes_inner(
      pa.value_constraint,
      eff_pb,
      options,
      budget,
      validator?,
    )
  }
  for f_name in rb.fields {
    if find_regular_field(sb.fields, f_name) is Some(_) {
      continue
    }
    match key_matches(pa.key_constraint, f_name, budget, validator?) {
      Err(e) => return Err(e)
      Ok(false) => ()
      Ok(true) => {
        let eff_b = match
          effective_pattern_value_for_key(
            sb.patterns,
            f_name,
            budget,
            validator?,
          ) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        match
          subsumes_inner(
            pa.value_constraint,
            eff_b,
            options,
            budget,
            validator?,
          ) {
          Err(e) => return Err(e)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      }
    }
  }
  for pk in rb.patterns {
    let k_overlap = unify(pa.key_constraint, pk, budget)
    match k_overlap {
      Bottom(errs) =>
        match first_resource_limit_error(errs) {
          Some(rl) => return Err(rl)
          None => continue
        }
      _ => ()
    }
    match extract_finite_string_keys(k_overlap, budget) {
      Err(e) => return Err(e)
      Ok(Some(finite_keys)) =>
        for fk in finite_keys {
          if find_regular_field(sb.fields, fk) is Some(_) {
            continue
          }
          let eff_b = match
            effective_pattern_value_for_key(
              sb.patterns,
              fk,
              budget,
              validator?,
            ) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          match
            subsumes_inner(
              pa.value_constraint,
              eff_b,
              options,
              budget,
              validator?,
            ) {
            Err(e) => return Err(e)
            Ok(false) => return Ok(false)
            Ok(true) => ()
          }
        }
      Ok(None) => {
        let eff_pb = match
          effective_pattern_value_covering_key_constraint(
            sb.patterns,
            k_overlap,
            options,
            budget,
            validator?,
          ) {
          Ok(v) => v
          Err(e) => return Err(e)
        }
        match
          subsumes_inner(
            pa.value_constraint,
            eff_pb,
            options,
            budget,
            validator?,
          ) {
          Err(e) => return Err(e)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      }
    }
  }
  Ok(true)
}

///|
fn key_covered_by_allowed_set(
  key : Value,
  ra : AllowedSet,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  if ra.allow_all {
    return Ok(true)
  }
  match key {
    String(s) => is_field_allowed_by_rule_safe(s, ra, budget)
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Err(rl)
        None => Ok(true)
      }
    Disjunction(d) => {
      for item in d.items {
        match
          key_covered_by_allowed_set(
            item.value,
            ra,
            options,
            budget,
            validator?,
          ) {
          Err(e) => return Err(e)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      }
      Ok(true)
    }
    _ => {
      for pk_a in ra.patterns {
        match subsumes_inner(pk_a, key, options, budget, validator?) {
          Err(e) => return Err(e)
          Ok(true) => return Ok(true)
          Ok(false) => ()
        }
      }
      Ok(false)
    }
  }
}

///|
fn allowed_set_subsumes(
  ra : AllowedSet,
  rb : AllowedSet,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  if ra.allow_all {
    return Ok(true)
  }
  if rb.allow_all {
    return Ok(false)
  }
  for f in rb.fields {
    match is_field_allowed_by_rule_safe(f, ra, budget) {
      Err(e) => return Err(e)
      Ok(false) => return Ok(false)
      Ok(true) => ()
    }
  }
  for pk_b in rb.patterns {
    match key_covered_by_allowed_set(pk_b, ra, options, budget, validator?) {
      Err(e) => return Err(e)
      Ok(false) => return Ok(false)
      Ok(true) => ()
    }
  }
  Ok(true)
}

///|
fn subsumes_structs(
  sa : StructValue,
  sb : StructValue,
  options : SubsumesOptions,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Result[Bool, CueError] {
  for fa in sa.fields {
    if fa.kind == Regular && fa.constraint != Optional {
      match check_bottom_resource_limit(fa.value) {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
    }
  }
  for fb in sb.fields {
    if fb.kind == Regular && fb.constraint != Optional {
      match check_bottom_resource_limit(fb.value) {
        Err(e) => return Err(e)
        Ok(_) => ()
      }
      if fb.value.is_bottom() {
        return Ok(true)
      }
    }
  }
  let a_is_closed = has_effective_closed_rules(sa)
  let b_is_closed = has_effective_closed_rules(sb)
  // 1. Check sa's Regular fields.
  for fa in sa.fields {
    if fa.kind != Regular {
      continue
    }
    match fa.constraint {
      Normal | Required =>
        match find_regular_field(sb.fields, fa.name) {
          None => return Ok(false)
          Some(fb) => {
            if fb.constraint == Optional {
              return Ok(false)
            }
            match
              subsumes_inner(fa.value, fb.value, options, budget, validator?) {
              Err(e) => return Err(e)
              Ok(false) => return Ok(false)
              Ok(true) => ()
            }
          }
        }
      Optional =>
        match find_regular_field(sb.fields, fa.name) {
          Some(fb) =>
            match
              subsumes_inner(fa.value, fb.value, options, budget, validator?) {
              Err(e) => return Err(e)
              Ok(false) => return Ok(false)
              Ok(true) => ()
            }
          None => {
            let allowed_in_b = if b_is_closed {
              match struct_allows_regular_field(sb, fa.name, budget) {
                Err(e) => return Err(e)
                Ok(v) => v
              }
            } else {
              true
            }
            if allowed_in_b {
              let eff_b = match
                effective_pattern_value_for_key(sb.patterns, fa.name, budget) {
                Ok(v) => v
                Err(e) => return Err(e)
              }
              match
                subsumes_inner(fa.value, eff_b, options, budget, validator?) {
                Err(e) => return Err(e)
                Ok(false) => return Ok(false)
                Ok(true) => ()
              }
            }
          }
        }
    }
  }
  // 2. Check sa's pattern constraints.
  for pa in sa.patterns {
    for fb in sb.fields {
      if fb.kind != Regular {
        continue
      }
      match key_matches(pa.key_constraint, fb.name, budget, validator?) {
        Err(e) => return Err(e)
        Ok(false) => ()
        Ok(true) =>
          match
            subsumes_inner(
              pa.value_constraint,
              fb.value,
              options,
              budget,
              validator?,
            ) {
            Err(e) => return Err(e)
            Ok(false) => return Ok(false)
            Ok(true) => ()
          }
      }
    }
    match
      subsumes_inner(pa.value_constraint, Top, options, budget, validator?) {
      Err(e) => return Err(e)
      Ok(true) => continue
      Ok(false) => ()
    }
    match extract_finite_string_keys(pa.key_constraint, budget) {
      Err(e) => return Err(e)
      Ok(Some(finite_keys)) =>
        for fk in finite_keys {
          if find_regular_field(sb.fields, fk) is Some(_) {
            continue
          }
          let allowed_in_b = if b_is_closed {
            match struct_allows_regular_field(sb, fk, budget, validator?) {
              Err(e) => return Err(e)
              Ok(v) => v
            }
          } else {
            true
          }
          if allowed_in_b {
            let eff_b = match
              effective_pattern_value_for_key(
                sb.patterns,
                fk,
                budget,
                validator?,
              ) {
              Ok(v) => v
              Err(e) => return Err(e)
            }
            match
              subsumes_inner(
                pa.value_constraint,
                eff_b,
                options,
                budget,
                validator?,
              ) {
              Err(e) => return Err(e)
              Ok(false) => return Ok(false)
              Ok(true) => ()
            }
          }
        }
      Ok(None) =>
        if !b_is_closed {
          let eff_pb = match
            effective_pattern_value_covering_key_constraint(
              sb.patterns,
              pa.key_constraint,
              options,
              budget,
              validator?,
            ) {
            Ok(v) => v
            Err(e) => return Err(e)
          }
          match
            subsumes_inner(
              pa.value_constraint,
              eff_pb,
              options,
              budget,
              validator?,
            ) {
            Err(e) => return Err(e)
            Ok(false) => return Ok(false)
            Ok(true) => ()
          }
        } else {
          let mut any_rule_covers = false
          for rb in sb.closed_rules {
            match
              struct_pattern_covers_closed_rule(
                pa,
                sb,
                rb,
                options,
                budget,
                validator?,
              ) {
              Err(e) => return Err(e)
              Ok(true) => {
                any_rule_covers = true
                break
              }
              Ok(false) => ()
            }
          }
          if !any_rule_covers {
            return Ok(false)
          }
        }
    }
  }
  // 3. Check closedness.
  if a_is_closed {
    for fb in sb.fields {
      if fb.kind != Regular {
        continue
      }
      if fb.constraint == Optional && b_is_closed {
        match struct_allows_regular_field(sb, fb.name, budget) {
          Err(e) => return Err(e)
          Ok(false) => continue
          Ok(true) => ()
        }
      }
      match struct_allows_regular_field(sa, fb.name, budget) {
        Err(e) => return Err(e)
        Ok(false) => return Ok(false)
        Ok(true) => ()
      }
    }
    if !options.ignore_closed {
      if !b_is_closed {
        return Ok(false)
      }
      for ra in sa.closed_rules {
        let mut found_rb = false
        for rb in sb.closed_rules {
          match allowed_set_subsumes(ra, rb, options, budget, validator?) {
            Err(e) => return Err(e)
            Ok(true) => {
              found_rb = true
              break
            }
            Ok(false) => ()
          }
        }
        if !found_rb {
          return Ok(false)
        }
      }
    }
  }
  Ok(true)
}
