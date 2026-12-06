///|
fn has_resource_limit_error(errs : Array[CueError]) -> Bool {
  first_resource_limit_error(errs) is Some(_)
}

///|
fn flatten_disjuncts(
  items : Array[Disjunct],
  force_default : Bool,
  out : Array[Disjunct],
  had_default : Ref[Bool],
  budget : EvalBudget,
) -> Result[Unit, CueError] {
  match budget.enter_depth() {
    Err(e) => return Err(CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  for item in items {
    let is_def = force_default || item.is_default
    if is_def {
      had_default.val = true
    }
    match item.value {
      Disjunction(inner) => {
        let inner_has_def = inner.default_eliminated ||
          has_any_default(inner.items)
        if inner_has_def {
          had_default.val = true
        }
        let force_inner = is_def && !inner_has_def
        match
          flatten_disjuncts(inner.items, force_inner, out, had_default, budget) {
          Err(e) => {
            budget.leave_depth()
            return Err(e)
          }
          Ok(_) => ()
        }
      }
      _ => {
        out.push({ value: item.value, is_default: is_def, })
        match budget.check_branches(out.length()) {
          Err(e) => {
            budget.leave_depth()
            return Err(CueError::new(ResourceLimit, e.message()))
          }
          Ok(_) => ()
        }
      }
    }
  }
  budget.leave_depth()
  Ok(())
}

///|
/// Builds a canonical `Disjunction` value from `items`, tracking whether any
/// contributing disjunction had marked defaults (even if eliminated by conflict).
pub fn make_disjunction_with_flag(
  items : Array[Disjunct],
  input_had_default : Bool,
  budget : EvalBudget,
) -> Value {
  if items.is_empty() {
    return bottom_err(ValueConflict, "empty disjunction")
  }
  let flat : Array[Disjunct] = []
  let had_def : Ref[Bool] = { val: input_had_default, }
  match flatten_disjuncts(items, false, flat, had_def, budget) {
    Err(e) => return Bottom([e])
    Ok(_) => ()
  }
  let live : Array[(String, Disjunct)] = []
  let key_to_idx : Map[String, Int32] = Map([])
  let raw_errs : Array[CueError] = []
  let mut saw_bottom = false
  for item in flat {
    match item.value {
      Bottom(errs) => {
        match first_resource_limit_error(errs) {
          Some(limit_err) => return Bottom([limit_err])
          None => ()
        }
        saw_bottom = true
        for err in normalize_bottom_errors(errs) {
          raw_errs.push(err)
        }
      }
      _ => {
        let key = match value_sort_key_checked(item.value, budget) {
          Ok(k) => k
          Err(limit_err) => return Bottom([limit_err])
        }
        match key_to_idx.get(key) {
          Some(idx) => {
            let (ek, existing) = live[idx]
            if item.is_default && !existing.is_default {
              live[idx] = (ek, { value: existing.value, is_default: true, })
            }
          }
          None => {
            key_to_idx.set(key, live.length())
            live.push((key, item))
          }
        }
      }
    }
  }
  if live.is_empty() {
    if !saw_bottom {
      return bottom_err(ValueConflict, "empty disjunction")
    }
    return Bottom(dedup_sorted_errors(raw_errs))
  }
  match budget.check_branches(live.length()) {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  if live.length() == 1 {
    let only = live[0].1
    let default_eliminated = had_def.val && !only.is_default
    if default_eliminated {
      return Disjunction({ items: [only], default_eliminated: true, })
    }
    return only.value
  }
  live.sort_by(fn(a, b) { a.0.compare(b.0) })
  let sorted_items : Array[Disjunct] = []
  for pair in live {
    sorted_items.push(pair.1)
  }
  let default_eliminated = had_def.val && !has_any_default(sorted_items)
  Disjunction({ items: sorted_items, default_eliminated, })
}

///|
/// Builds a canonical `Disjunction` value from `items`.
///
/// Flattens nested disjunctions, discards `Bottom` branches (propagating
/// `ResourceLimit` errors immediately and merging all errors if every branch
/// fails), deduplicates equal branches (OR-ing `is_default`), canonically sorts
/// surviving branches, enforces `budget.check_branches`, and collapses a single
/// surviving branch to its inner value.
pub fn make_disjunction(items : Array[Disjunct], budget : EvalBudget) -> Value {
  make_disjunction_with_flag(items, false, budget)
}

///|
fn as_disjuncts(val : Value) -> Array[Disjunct] {
  match val {
    Disjunction(d) => d.items
    _ => [{ value: val, is_default: false, }]
  }
}

///|
fn has_any_default(items : Array[Disjunct]) -> Bool {
  for item in items {
    if item.is_default {
      return true
    }
  }
  false
}

///|
fn value_had_defaults(val : Value) -> Bool {
  match val {
    Disjunction(d) => d.default_eliminated || has_any_default(d.items)
    _ => false
  }
}

///|
/// Distributive meet for disjunctions: `(A | B) & C == (A & C) | (B & C)`,
/// preserving CUE's exact default propagation rule `default(D1 & D2) = default(D1) & default(D2)`.
pub fn unify_disjunction(
  a : Value,
  b : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Value {
  match (a, b) {
    (Bottom(ea), Bottom(eb)) =>
      return Bottom(
        merge_errors(normalize_bottom_errors(ea), normalize_bottom_errors(eb)),
      )
    (Bottom(e), _) | (_, Bottom(e)) => return Bottom(normalize_bottom_errors(e))
    (Top, x) | (x, Top) => return x
    _ => ()
  }
  let left = as_disjuncts(a)
  let right = as_disjuncts(b)
  let limit = budget.limits().max_disjunction_branches
  if left.length() > 0 && right.length() > limit / left.length() {
    let prod = left.length() * right.length()
    return bottom_err(
      ResourceLimit,
      LimitError::DisjunctionBranchesExceeded(prod, limit).message(),
    )
  }
  let left_has_def = value_had_defaults(a)
  let right_has_def = value_had_defaults(b)
  let any_def = left_has_def || right_has_def
  let results : Array[Disjunct] = []
  for l in left {
    for r in right {
      let unified = unify(l.value, r.value, budget, validator?)
      match unified {
        Bottom(errs) =>
          match first_resource_limit_error(errs) {
            Some(limit_err) => return Bottom([limit_err])
            None => ()
          }
        _ => ()
      }
      let is_def = any_def &&
        (!left_has_def || l.is_default) &&
        (!right_has_def || r.is_default)
      results.push({ value: unified, is_default: is_def, })
    }
  }
  make_disjunction_with_flag(results, any_def, budget)
}

///|
const RESOURCE_SCAN_MAX_VISITS : Int32 = 10_000

///|
const RESOURCE_SCAN_MIN_DEPTH : Int32 = 128

///|
fn resource_scan_depth(budget : EvalBudget) -> Int32 {
  let d = budget.limits().max_depth
  if d > RESOURCE_SCAN_MIN_DEPTH {
    d
  } else {
    RESOURCE_SCAN_MIN_DEPTH
  }
}

///|
fn check_resource_scan(
  scan : ResourceScanResult,
  exhausted_msg : String,
) -> CueError? {
  match scan {
    Clean => None
    Found(err) => Some(err)
    Exhausted => Some(CueError::new(ResourceLimit, exhausted_msg))
  }
}

///|
fn strip_satisfied_singleton_constraints(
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
    Constrained(inner, cs) =>
      match strip_satisfied_singleton_constraints(inner, budget) {
        Err(e) => Err(e)
        Ok(inner2) =>
          match is_singleton_concrete_for_subsumes(inner2, budget) {
            Err(e) => Err(e)
            Ok(true) => Ok(inner2)
            Ok(false) => Ok(Constrained(inner2, cs))
          }
      }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      let mut err_opt : CueError? = None
      for f in s.fields {
        match f.kind {
          Def | HiddenDef => new_fields.push(f)
          Regular | Hidden =>
            match strip_satisfied_singleton_constraints(f.value, budget) {
              Err(e) => {
                err_opt = Some(e)
                break
              }
              Ok(sv) => new_fields.push({ ..f, value: sv, })
            }
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None => Ok(Struct({ ..s, fields: new_fields, }))
      }
    }
    List(l) => {
      let new_elems : Array[Value] = []
      let mut err_opt : CueError? = None
      for elem in l.elems {
        match strip_satisfied_singleton_constraints(elem, budget) {
          Err(e) => {
            err_opt = Some(e)
            break
          }
          Ok(se) => new_elems.push(se)
        }
      }
      match err_opt {
        Some(e) => Err(e)
        None =>
          match l.tail {
            Some(t) =>
              match strip_satisfied_singleton_constraints(t, budget) {
                Err(e) => Err(e)
                Ok(st) => Ok(List({ elems: new_elems, tail: Some(st), }))
              }
            None => Ok(List({ elems: new_elems, tail: None, }))
          }
      }
    }
    _ => Ok(val)
  }
  budget.leave_depth()
  res
}

///|
/// Resolves marked default branches in disjunctions recursively across structs,
/// lists, and constrained values.
///
/// - Scans all branches for embedded `ResourceLimit` before discarding non-defaults.
/// - Prunes branches failing concrete validator constraints BEFORE selecting defaults.
/// - Unique surviving marked default -> selects that branch (recursively resolved).
/// - Multiple distinct surviving marked defaults -> `Bottom(AmbiguousDefault)`.
/// - No surviving marked defaults -> keeps the disjunction with resolved branches.
pub fn resolve_default(
  val : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
) -> Value {
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let scan_depth = resource_scan_depth(budget)
  let res = match val {
    Disjunction(d) => {
      for item in d.items {
        match
          check_resource_scan(
            scan_resource_limit(
              item.value,
              RESOURCE_SCAN_MAX_VISITS,
              scan_depth,
            ),
            "resource limit scan exhausted while inspecting disjunction branch",
          ) {
          Some(limit_err) => {
            budget.leave_depth()
            return Bottom([limit_err])
          }
          None => ()
        }
      }
      if d.items.length() == 1 {
        resolve_default(d.items[0].value, budget, validator?)
      } else {
        let surviving_defaults : Array[Value] = []
        let pruned_default_bottoms : Array[Value] = []
        let mut saw_default = false
        for item in d.items {
          if item.is_default {
            saw_default = true
            if item.value.is_bottom() {
              pruned_default_bottoms.push(item.value)
              continue
            }
            let rv = resolve_default(item.value, budget, validator?)
            let rv_errs = collect_errors(rv)
            if !rv_errs.is_empty() {
              match first_resource_limit_error(rv_errs) {
                Some(limit_err) => {
                  budget.leave_depth()
                  return Bottom([limit_err])
                }
                None => ()
              }
              pruned_default_bottoms.push(Bottom(rv_errs))
            } else {
              surviving_defaults.push(rv)
            }
          }
        }
        if surviving_defaults.length() == 1 {
          surviving_defaults[0]
        } else if surviving_defaults.length() > 1 {
          let defaults : Array[Value] = []
          let seen_default_keys : Map[String, Unit] = Map([])
          for v in surviving_defaults {
            let sv = match strip_satisfied_singleton_constraints(v, budget) {
              Ok(stripped) => stripped
              Err(limit_err) => {
                budget.leave_depth()
                return Bottom([limit_err])
              }
            }
            let key = match value_sort_key_checked(sv, budget) {
              Ok(k) => k
              Err(limit_err) => {
                budget.leave_depth()
                return Bottom([limit_err])
              }
            }
            if !seen_default_keys.contains(key) {
              seen_default_keys.set(key, ())
              defaults.push(sv)
            }
          }
          if defaults.length() == 1 {
            defaults[0]
          } else {
            bottom_err(
              AmbiguousDefault,
              "ambiguous disjunction: \{defaults.length()} distinct default values",
            )
          }
        } else {
          let resolved : Array[Disjunct] = []
          for bv in pruned_default_bottoms {
            resolved.push({ value: bv, is_default: false, })
          }
          let mut live_count = 0
          for item in d.items {
            if item.is_default {
              continue
            }
            let rv = resolve_default(item.value, budget, validator?)
            let rv_errs = collect_errors(rv)
            if !rv_errs.is_empty() {
              match first_resource_limit_error(rv_errs) {
                Some(limit_err) => {
                  budget.leave_depth()
                  return Bottom([limit_err])
                }
                None => ()
              }
              resolved.push({ value: Bottom(rv_errs), is_default: false, })
            } else {
              live_count += 1
              resolved.push({ value: rv, is_default: false, })
            }
          }
          let dedup_resolved : Array[Disjunct] = if live_count >= 2 {
            let mapped : Array[Disjunct] = []
            for entry in resolved {
              if entry.value.is_bottom() {
                mapped.push(entry)
              } else {
                match
                  strip_satisfied_singleton_constraints(entry.value, budget) {
                  Ok(sv) =>
                    mapped.push({ value: sv, is_default: entry.is_default, })
                  Err(limit_err) => {
                    budget.leave_depth()
                    return Bottom([limit_err])
                  }
                }
              }
            }
            mapped
          } else {
            resolved
          }
          let out = make_disjunction_with_flag(
            dedup_resolved,
            d.default_eliminated || saw_default,
            budget,
          )
          match out {
            Disjunction(od) if od.items.length() == 1 => od.items[0].value
            _ => out
          }
        }
      }
    }
    Constrained(inner, cs) => {
      match
        check_resource_scan(
          scan_constraints_resource_limit(
            cs,
            RESOURCE_SCAN_MAX_VISITS,
            scan_depth,
          ),
          "resource limit scan exhausted while inspecting validator constraints",
        ) {
        Some(limit_err) => {
          budget.leave_depth()
          return Bottom([limit_err])
        }
        None => ()
      }
      let inner_res = resolve_default(inner, budget, validator?)
      match inner_res {
        Bottom(errs) => Bottom(normalize_bottom_errors(errs))
        _ =>
          match is_resolved_deeply_concrete(inner_res, budget) {
            Err(limit_err) => Bottom([limit_err])
            Ok(true) =>
              match validate_matchn_value(inner_res, cs, budget, validator?) {
                Ok(_) => make_constrained(inner_res, cs, budget)
                Err(errs) => Bottom(errs)
              }
            Ok(false) => make_constrained(inner_res, cs, budget)
          }
      }
    }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.fields {
        let resolved_v = match f.kind {
          Def | HiddenDef => f.value
          Regular | Hidden => {
            let rv = resolve_default(f.value, budget, validator?)
            match rv {
              Bottom(errs) =>
                match first_resource_limit_error(errs) {
                  Some(limit_err) => {
                    budget.leave_depth()
                    return Bottom([limit_err])
                  }
                  None => rv
                }
              _ => rv
            }
          }
        }
        new_fields.push({ ..f, value: resolved_v, })
      }
      Struct({ ..s, fields: new_fields, })
    }
    List(l) => {
      let new_elems : Array[Value] = []
      for elem in l.elems {
        let re = resolve_default(elem, budget, validator?)
        match re {
          Bottom(errs) =>
            match first_resource_limit_error(errs) {
              Some(limit_err) => {
                budget.leave_depth()
                return Bottom([limit_err])
              }
              None => ()
            }
          _ => ()
        }
        new_elems.push(re)
      }
      let new_tail = match l.tail {
        Some(t) => {
          let rt = resolve_default(t, budget, validator?)
          match rt {
            Bottom(errs) =>
              match first_resource_limit_error(errs) {
                Some(limit_err) => {
                  budget.leave_depth()
                  return Bottom([limit_err])
                }
                None => Some(rt)
              }
            _ => Some(rt)
          }
        }
        None => None
      }
      List({ elems: new_elems, tail: new_tail, })
    }
    _ => val
  }
  budget.leave_depth()
  res
}
