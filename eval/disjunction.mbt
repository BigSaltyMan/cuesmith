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
  let key_to_idx : Map[String, Int] = Map([])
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
pub fn unify_disjunction(a : Value, b : Value, budget : EvalBudget) -> Value {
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
      let unified = unify(l.value, r.value, budget)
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
/// Resolves marked default branches in disjunctions recursively across structs and lists.
///
/// - Unique non-bottom marked default -> selects that branch (recursively resolved).
/// - Multiple distinct marked defaults -> `Bottom(AmbiguousDefault)`.
/// - No marked defaults -> keeps the disjunction with recursively resolved branches.
pub fn resolve_default(val : Value, budget : EvalBudget) -> Value {
  match budget.enter_depth() {
    Err(e) => return bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let res = match val {
    Disjunction(d) => {
      for item in d.items {
        match item.value {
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
      }
      if d.items.length() == 1 {
        resolve_default(d.items[0].value, budget)
      } else {
        let raw_defaults : Array[Value] = []
        for item in d.items {
          if item.is_default && !item.value.is_bottom() {
            raw_defaults.push(item.value)
          }
        }
        if raw_defaults.length() == 1 {
          resolve_default(raw_defaults[0], budget)
        } else if raw_defaults.length() > 1 {
          let defaults : Array[Value] = []
          let seen_default_keys : Map[String, Unit] = Map([])
          for v in raw_defaults {
            let key = match value_sort_key_checked(v, budget) {
              Ok(k) => k
              Err(limit_err) => {
                budget.leave_depth()
                return Bottom([limit_err])
              }
            }
            if !seen_default_keys.contains(key) {
              seen_default_keys.set(key, ())
              defaults.push(v)
            }
          }
          if defaults.length() == 1 {
            resolve_default(defaults[0], budget)
          } else {
            bottom_err(
              AmbiguousDefault,
              "ambiguous disjunction: \{defaults.length()} distinct default values",
            )
          }
        } else {
          let resolved : Array[Disjunct] = []
          for item in d.items {
            let rv = resolve_default(item.value, budget)
            match rv {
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
            resolved.push({ value: rv, is_default: false, })
          }
          let out = make_disjunction_with_flag(
            resolved,
            d.default_eliminated,
            budget,
          )
          match out {
            Disjunction(od) if od.items.length() == 1 => od.items[0].value
            _ => out
          }
        }
      }
    }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.fields {
        let resolved_v = match f.kind {
          Def | HiddenDef => f.value
          Regular | Hidden => {
            let rv = resolve_default(f.value, budget)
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
        let re = resolve_default(elem, budget)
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
          let rt = resolve_default(t, budget)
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
