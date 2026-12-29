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
            let merged_pair = if item.is_default && !existing.is_default {
              // Equal values can still enumerate their fields differently.
              // Keep the marked arm's observation and merge the same evidence.
              merge_deferred_value_pair(item.value, existing.value, budget)
            } else {
              merge_deferred_value_pair(existing.value, item.value, budget)
            }
            let merged_val = match merged_pair {
              Ok(v) => v
              Err(limit_err) => return Bottom([limit_err])
            }
            live[idx] = (
              ek,
              {
                value: merged_val,
                is_default: existing.is_default || item.is_default,
              },
            )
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
    (Bottom(ea), Bottom(eb)) => {
      let merged = merge_errors(
        normalize_bottom_errors(ea),
        normalize_bottom_errors(eb),
      )
      budget.propagate_deferred_matcher_fatal_pair(ea, eb, merged)
      return Bottom(merged)
    }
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
      let (unified, trapped) = budget.with_matcher_fatal_trap(fn() {
        unify(l.value, r.value, budget, validator?)
      })
      if !trapped.is_empty() {
        let fatal = pick_trapped_fatal(trapped)
        budget.record_matcher_fatal(fatal)
        return Bottom(fatal)
      }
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
priv enum ResolveDefaultOut {
  Resolved(Value)
  Fatal(Array[CueError])
}

///|
fn resolve_default_prefix_fatal(
  errs : Array[CueError],
  seg : String,
) -> ResolveDefaultOut {
  match first_resource_limit_error(errs) {
    Some(rl) => Fatal([rl])
    None => {
      let out : Array[CueError] = []
      for e in errs {
        out.push(e.with_prefix(seg))
      }
      Fatal(dedup_sorted_errors(out))
    }
  }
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
  resolve_default_impl(val, budget, validator?)
}

///|
fn resolve_default_impl(
  val : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
  final_projection~ : Bool = false,
) -> Value {
  match
    resolve_default_rec(val, budget, validator?, unify_fn?, final_projection~) {
    Resolved(v) => v
    Fatal(errs) => {
      budget.record_matcher_fatal(errs)
      Bottom(errs)
    }
  }
}

///|
fn resolve_default_rec(
  val : Value,
  budget : EvalBudget,
  validator? : (String, String, Array[Value], Value, EvalBudget) -> BuiltinValidationResult,
  unify_fn? : (Value, Value) -> Value,
  final_projection~ : Bool = false,
) -> ResolveDefaultOut {
  match budget.enter_depth() {
    Err(e) => return Fatal([CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let scan_depth = resource_scan_depth(budget)
  let res : ResolveDefaultOut = match val {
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
            return Fatal([limit_err])
          }
          None => ()
        }
      }
      if d.items.length() == 1 {
        resolve_default_rec(
          d.items[0].value,
          budget,
          validator?,
          unify_fn?,
          final_projection~,
        )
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
            let rv = match
              resolve_default_rec(
                item.value,
                budget,
                validator?,
                unify_fn?,
                final_projection~,
              ) {
              Fatal(errs) => {
                budget.leave_depth()
                return Fatal(errs)
              }
              Resolved(v) => v
            }
            let rv_errs = collect_errors(rv)
            if !rv_errs.is_empty() {
              match first_resource_limit_error(rv_errs) {
                Some(limit_err) => {
                  budget.leave_depth()
                  return Fatal([limit_err])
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
          Resolved(surviving_defaults[0])
        } else if surviving_defaults.length() > 1 {
          let defaults : Array[Value] = []
          let seen_default_keys : Map[String, Int32] = Map([])
          for v in surviving_defaults {
            let sv = match strip_satisfied_singleton_constraints(v, budget) {
              Ok(stripped) => stripped
              Err(limit_err) => {
                budget.leave_depth()
                return Fatal([limit_err])
              }
            }
            let key = match value_sort_key_checked(sv, budget) {
              Ok(k) => k
              Err(limit_err) => {
                budget.leave_depth()
                return Fatal([limit_err])
              }
            }
            match seen_default_keys.get(key) {
              Some(idx) =>
                match merge_deferred_value_pair(defaults[idx], sv, budget) {
                  Ok(merged_v) => defaults[idx] = merged_v
                  Err(limit_err) => {
                    budget.leave_depth()
                    return Fatal([limit_err])
                  }
                }
              None => {
                seen_default_keys.set(key, defaults.length())
                defaults.push(sv)
              }
            }
          }
          if defaults.length() == 1 {
            Resolved(defaults[0])
          } else {
            Resolved(
              bottom_err(
                AmbiguousDefault,
                "ambiguous disjunction: \{defaults.length()} distinct default values",
              ),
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
            let rv = match
              resolve_default_rec(
                item.value,
                budget,
                validator?,
                unify_fn?,
                final_projection~,
              ) {
              Fatal(errs) => {
                budget.leave_depth()
                return Fatal(errs)
              }
              Resolved(v) => v
            }
            let rv_errs = collect_errors(rv)
            if !rv_errs.is_empty() {
              match first_resource_limit_error(rv_errs) {
                Some(limit_err) => {
                  budget.leave_depth()
                  return Fatal([limit_err])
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
                    return Fatal([limit_err])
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
          Resolved(
            match out {
              Disjunction(od) if od.items.length() == 1 => od.items[0].value
              _ => out
            },
          )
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
          return Fatal([limit_err])
        }
        None => ()
      }
      // Final output drops defaults, closedness, pattern arcs and list tails.
      // A structural uniqueness verdict on the refined CUE values must not
      // be recomputed on that lossy output. A pending verdict stays attached.
      let cs = match (final_projection, inner, validator) {
        (true, List(l), Some(check)) => {
          let rest : Array[ValidatorConstraint] = []
          for c in cs {
            match c {
              Builtin("list", "UniqueItems", args) => {
                // Only the outer list is projected to its known output prefix;
                // its elements still carry the original CUE comparison evidence.
                let prefix : Value = List({ ..l, tail: None, })
                match check("list", "UniqueItems", args, prefix, budget) {
                  Pass => ()
                  Pending | Unknown => rest.push(c)
                  Fail(errs) => {
                    budget.leave_depth()
                    return match extract_match_fatal_errors(errs) {
                      Some(fatal) => Fatal(fatal)
                      None => Resolved(Bottom(errs))
                    }
                  }
                }
              }
              _ => rest.push(c)
            }
          }
          rest
        }
        _ => cs
      }
      let inner_res = match
        resolve_default_rec(
          inner,
          budget,
          validator?,
          unify_fn?,
          final_projection~,
        ) {
        Fatal(errs) => {
          budget.leave_depth()
          return Fatal(errs)
        }
        Resolved(v) => v
      }
      match inner_res {
        Bottom(errs) => Resolved(Bottom(normalize_bottom_errors(errs)))
        _ =>
          match is_resolved_deeply_concrete(inner_res, budget) {
            Err(limit_err) => Fatal([limit_err])
            Ok(true) =>
              match
                validate_matchn_value_impl(
                  inner_res,
                  cs,
                  budget,
                  validator?,
                  unify_fn?,
                ) {
                Ok(_) => Resolved(make_constrained(inner_res, cs, budget))
                Err(errs) =>
                  match extract_match_fatal_errors(errs) {
                    Some(fatal) => Fatal(fatal)
                    None => Resolved(Bottom(errs))
                  }
              }
            Ok(false) => Resolved(make_constrained(inner_res, cs, budget))
          }
      }
    }
    Struct(s) => {
      let new_fields : Array[StructField] = []
      for f in s.fields {
        let resolved_v = match f.kind {
          Def | HiddenDef => f.value
          Regular | Hidden =>
            match f.constraint {
              Optional | Required =>
                match
                  check_resource_scan(
                    scan_resource_limit(
                      f.value,
                      RESOURCE_SCAN_MAX_VISITS,
                      scan_depth,
                    ),
                    "resource limit scan exhausted while inspecting optional or required field",
                  ) {
                  Some(limit_err) => {
                    budget.leave_depth()
                    return Fatal([limit_err])
                  }
                  None => f.value
                }
              Normal =>
                match
                  resolve_default_rec(
                    f.value,
                    budget,
                    validator?,
                    unify_fn?,
                    final_projection~,
                  ) {
                  Fatal(errs) => {
                    budget.leave_depth()
                    return resolve_default_prefix_fatal(errs, f.name)
                  }
                  Resolved(rv) =>
                    match rv {
                      Bottom(errs) =>
                        match first_resource_limit_error(errs) {
                          Some(limit_err) => {
                            budget.leave_depth()
                            return Fatal([limit_err])
                          }
                          None => rv
                        }
                      _ => rv
                    }
                }
            }
        }
        new_fields.push({ ..f, value: resolved_v, })
      }
      Resolved(Struct({ ..s, fields: new_fields, }))
    }
    List(l) => {
      let new_elems : Array[Value] = []
      for i, elem in l.elems {
        let re = match
          resolve_default_rec(
            elem,
            budget,
            validator?,
            unify_fn?,
            final_projection~,
          ) {
          Fatal(errs) => {
            budget.leave_depth()
            return resolve_default_prefix_fatal(errs, i.to_string())
          }
          Resolved(v) =>
            match v {
              Bottom(errs) =>
                match first_resource_limit_error(errs) {
                  Some(limit_err) => {
                    budget.leave_depth()
                    return Fatal([limit_err])
                  }
                  None => v
                }
              _ => v
            }
        }
        new_elems.push(re)
      }
      let new_tail = match l.tail {
        Some(t) => {
          match budget.enter_depth() {
            Err(e) => {
              budget.leave_depth()
              return Fatal([CueError::new(ResourceLimit, e.message())])
            }
            Ok(_) => ()
          }
          let tail_rl = check_resource_scan(
            scan_resource_limit(t, RESOURCE_SCAN_MAX_VISITS, scan_depth),
            "resource limit scan exhausted while inspecting open list tail",
          )
          budget.leave_depth()
          match tail_rl {
            Some(limit_err) => {
              budget.leave_depth()
              return Fatal([limit_err])
            }
            None => Some(t)
          }
        }
        None => None
      }
      Resolved(List({ elems: new_elems, tail: new_tail, }))
    }
    Bottom(errs) =>
      match first_resource_limit_error(errs) {
        Some(rl) => Fatal([rl])
        None => Resolved(val)
      }
    _ => Resolved(val)
  }
  budget.leave_depth()
  res
}
