///|
fn lst_unwrap_constrained(val : @eval.Value) -> @eval.Value {
  let mut cur = val
  while true {
    match cur {
      Constrained(inner, _) => cur = inner
      _ => return cur
    }
  }
  cur
}

///|
fn lst_resolve_arg(arg : @eval.Value, budget : @eval.EvalBudget) -> @eval.Value {
  let resolved = @eval.resolve_default(arg, budget, validator=validate_builtin)
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Bottom([rl])
        None => Bottom(errs)
      }
    _ => lst_unwrap_constrained(resolved)
  }
}

///|
fn lst_expect_arity(
  fn_name : String,
  args : Array[@eval.Value],
  expected : Int32,
) -> @eval.Value? {
  if args.length() != expected {
    Some(
      @eval.bottom_err(
        InvalidArg,
        "list.\{fn_name}: expected \{expected} argument(s), got \{args.length()}",
      ),
    )
  } else {
    None
  }
}

///|
fn lst_expect_closed_list(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
) -> Result[Array[@eval.Value], @eval.Value] {
  match val {
    List(l) =>
      match l.tail {
        Some(_) =>
          Err(
            @eval.bottom_err(
              Incomplete,
              "list.\{fn_name}: \{arg_label} must be a closed list",
            ),
          )
        None => Ok(l.elems)
      }
    Bottom(errs) => Err(Bottom(errs))
    Top | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "list.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "list.\{fn_name}: \{arg_label} must be a list",
        ),
      )
  }
}

///|
fn lst_expect_int(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
) -> Result[BigInt, @eval.Value] {
  match val {
    Int(n) => Ok(n)
    Bottom(errs) => Err(Bottom(errs))
    Top | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "list.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    NumKind(nb) =>
      match nb.kind {
        Float =>
          Err(
            @eval.bottom_err(
              InvalidArg,
              "list.\{fn_name}: \{arg_label} must be an integer",
            ),
          )
        Int | Number =>
          Err(
            @eval.bottom_err(
              Incomplete,
              "list.\{fn_name}: incomplete \{arg_label} argument",
            ),
          )
      }
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "list.\{fn_name}: \{arg_label} must be an integer",
        ),
      )
  }
}

///|
fn lst_order_struct(field_name : String) -> @eval.Value {
  let field : @eval.StructField = {
    name: field_name,
    kind: @syntax.IdentKind::Hidden,
    constraint: @syntax.FieldConstraint::Normal,
    value: @eval.Value::Null,
  }
  @eval.Value::Struct(@eval.StructValue::normalized([field], [], [], false))
}

///|
fn lst_parse_order(val : @eval.Value) -> Int32? {
  match val {
    Struct(s) =>
      if s.fields.length() == 1 && s.patterns.is_empty() && !s.allow_ellipsis {
        let f = s.fields[0]
        if f.kind == @syntax.IdentKind::Hidden &&
          f.constraint == @syntax.FieldConstraint::Normal &&
          lst_unwrap_constrained(f.value) == @eval.Value::Null {
          if f.name == "_list.Ascending" {
            Some(1)
          } else if f.name == "_list.Descending" {
            Some(-1)
          } else {
            None
          }
        } else {
          None
        }
      } else {
        None
      }
    _ => None
  }
}

///|
/// Comparison of the *evaluated CUE value* is not JSON instance equality.
/// Contains compares all member arcs while UniqueItems compares regular arcs
/// and also distinguishes open/closed containers. Never normalize number
/// kinds or resolve defaults recursively while observing a list item.
#derive(Eq)
priv enum LstEqualityPolicy {
  CmpMember
  CmpUnique
}

///|
priv enum LstEqResult {
  EqTrue
  EqFalse
  EqIncomplete
  EqBottom(Array[@eval.CueError])
}

///|
fn lst_bool_eq(x : Bool) -> LstEqResult {
  if x {
    EqTrue
  } else {
    EqFalse
  }
}

///|
/// Validate errors even outside the matching prefix (Contains([1, _|_],1)
/// is an error). Do not project concrete JSON, copy field arrays, or select
/// defaults here. Optional/required arcs are constraints, not member values.
fn lst_check_item(
  v : @eval.Value,
  budget : @eval.EvalBudget,
  limits_only~ : Bool = false,
) -> Result[Unit, Array[@eval.CueError]] {
  match budget.consume_step() {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let r = lst_check_item_inner(v, budget, limits_only~)
  budget.leave_depth()
  r
}

///|
fn lst_check_item_inner(
  v : @eval.Value,
  budget : @eval.EvalBudget,
  limits_only~ : Bool = false,
) -> Result[Unit, Array[@eval.CueError]] {
  match v {
    Bottom(errs) =>
      if limits_only {
        match @eval.first_resource_limit_error(errs) {
          Some(fatal) => return Err([fatal])
          None => ()
        }
      } else {
        return Err(errs)
      }
    Struct(s) => {
      for f in s.fields {
        match
          lst_check_item(
            f.value,
            budget,
            limits_only=limits_only || f.constraint != Normal,
          ) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
      }
      for pat in s.patterns {
        match lst_check_item(pat.key_constraint, budget, limits_only=true) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
        match lst_check_item(pat.value_constraint, budget, limits_only=true) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
      }
      for rule in s.closed_rules {
        for pat in rule.patterns {
          match lst_check_item(pat, budget, limits_only=true) {
            Err(errs) => return Err(errs)
            Ok(_) => ()
          }
        }
      }
    }
    List(l) => {
      for item in l.elems {
        match lst_check_item(item, budget, limits_only~) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
      }
      if l.tail is Some(t) {
        return lst_check_item(t, budget, limits_only=true)
      }
    }
    Disjunction(d) =>
      for item in d.items {
        match lst_check_item(item.value, budget, limits_only=true) {
          Err(errs) => return Err(errs)
          Ok(_) => ()
        }
      }
    Constrained(inner, cs) if limits_only => {
      for c in cs {
        match c {
          MatchN(n, pats) => {
            match lst_check_item(n, budget, limits_only=true) {
              Err(errs) => return Err(errs)
              Ok(_) => ()
            }
            for pat in pats {
              match lst_check_item(pat, budget, limits_only=true) {
                Err(errs) => return Err(errs)
                Ok(_) => ()
              }
            }
          }
          Builtin(_, _, args) =>
            for arg in args {
              match lst_check_item(arg, budget, limits_only=true) {
                Err(errs) => return Err(errs)
                Ok(_) => ()
              }
            }
        }
      }
      return lst_check_item(inner, budget, limits_only=true)
    }
    Constrained(inner, _) => {
      match
        @eval.validate_determined_constraints(
          v,
          budget,
          validator=validate_builtin,
        ) {
        Bottom(errs) => return Err(errs)
        _ => ()
      }
      return lst_check_item(inner, budget)
    }
    _ => ()
  }
  Ok(())
}

///|
/// A default belongs to the outer *argument*. Defaults inside lists or fields
/// are part of those values. In particular [*1|2] does not contain 1.
fn lst_arg_head(v : @eval.Value, budget : @eval.EvalBudget) -> @eval.Value {
  let mut current = v
  while true {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    match current {
      Constrained(inner, _) =>
        match
          @eval.validate_determined_constraints(
            current,
            budget,
            validator=validate_builtin,
          ) {
          Bottom(errs) => return Bottom(errs)
          _ => current = inner
        }
      Disjunction(d) => {
        // Selecting the default may prune ordinary branch conflicts, never a
        // resource failure already attached to one of those branches.
        match lst_check_item(current, budget, limits_only=true) {
          Err(errs) => return Bottom(errs)
          Ok(_) => ()
        }
        if d.items.length() == 1 {
          current = d.items[0].value
          continue
        }
        let mut single : @eval.Value? = None
        for item in d.items {
          match budget.consume_step() {
            Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
            Ok(_) => ()
          }
          if item.is_default {
            if single is Some(_) {
              return @eval.bottom_err(
                Incomplete,
                "ambiguous list builtin argument",
              )
            }
            single = Some(item.value)
          }
        }
        match single {
          Some(x) => current = x
          None => return current
        }
      }
      _ => return current
    }
  }
  current
}

///|
fn lst_members(
  v : @eval.Value,
  name : String,
  budget : @eval.EvalBudget,
) -> Result[@eval.ListValue, @eval.Value] {
  match lst_arg_head(v, budget) {
    List(l) => {
      if l.tail is Some(t) {
        match lst_check_item(t, budget, limits_only=true) {
          Err(errs) => return Err(Bottom(errs))
          Ok(_) => ()
        }
      }
      Ok(l)
    }
    Bottom(errs) => Err(Bottom(errs))
    Top | Disjunction(_) =>
      Err(
        @eval.bottom_err(Incomplete, "list.\{name}: unresolved list argument"),
      )
    _ => Err(@eval.bottom_err(InvalidArg, "list.\{name}: expected a list"))
  }
}

///|
fn lst_eq_visible(f : @eval.StructField, policy : LstEqualityPolicy) -> Bool {
  f.constraint == Normal && (policy == CmpMember || f.kind == Regular)
}

///|
/// StructValue.fields is canonical (field identity order), *not* observation
/// order. Walk that storage without sorting or materializing field values.
fn lst_struct_eq(
  sa : @eval.StructValue,
  sb : @eval.StructValue,
  policy : LstEqualityPolicy,
  budget : @eval.EvalBudget,
) -> LstEqResult {
  if policy == CmpUnique &&
    (
      sa.closed_rules.is_empty() != sb.closed_rules.is_empty() ||
      sa.patterns.length() != sb.patterns.length()
    ) {
    return EqFalse
  }
  let mut i = 0
  let mut j = 0
  let mut uncertain = false
  while i < sa.fields.length() || j < sb.fields.length() {
    match budget.consume_step() {
      Err(e) =>
        return EqBottom([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    if i < sa.fields.length() && !lst_eq_visible(sa.fields[i], policy) {
      i += 1
      continue
    }
    if j < sb.fields.length() && !lst_eq_visible(sb.fields[j], policy) {
      j += 1
      continue
    }
    if i == sa.fields.length() || j == sb.fields.length() {
      return EqFalse
    }
    let a = sa.fields[i]
    let b = sb.fields[j]
    if a.kind != b.kind || a.name != b.name {
      return EqFalse
    }
    match lst_value_eq(a.value, b.value, policy, budget) {
      EqTrue => ()
      EqIncomplete => uncertain = true
      r => return r
    }
    i += 1
    j += 1
  }
  if policy == CmpUnique {
    // Preserve existing structural behavior for shared patterned values. CUE
    // can additionally distinguish two independent equal-looking declarations;
    // that source provenance is not present in a normalized StructValue.
    for idx, lhs in sa.patterns {
      let rhs = sb.patterns[idx]
      match
        lst_value_eq(lhs.key_constraint, rhs.key_constraint, policy, budget) {
        EqTrue => ()
        EqIncomplete => uncertain = true
        r => return r
      }
      match
        lst_value_eq(lhs.value_constraint, rhs.value_constraint, policy, budget) {
        EqTrue => ()
        EqIncomplete => uncertain = true
        r => return r
      }
    }
  }
  if uncertain {
    EqIncomplete
  } else {
    EqTrue
  }
}

///|
fn lst_value_eq(
  a : @eval.Value,
  b : @eval.Value,
  policy : LstEqualityPolicy,
  budget : @eval.EvalBudget,
) -> LstEqResult {
  match budget.consume_step() {
    Err(e) => return EqBottom([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => return EqBottom([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let r = lst_value_eq_inner(a, b, policy, budget)
  budget.leave_depth()
  r
}

///|
fn lst_value_eq_inner(
  a : @eval.Value,
  b : @eval.Value,
  policy : LstEqualityPolicy,
  budget : @eval.EvalBudget,
) -> LstEqResult {
  match (a, b) {
    (Bottom(errs), _) | (_, Bottom(errs)) => EqBottom(errs)
    (Constrained(inner, cs), _) =>
      match
        @eval.validate_constraints_value(
          inner,
          cs,
          budget,
          validator=validate_builtin,
        ) {
        Err(errs) =>
          if errs.iter().all(fn(e) { e.kind == Incomplete }) {
            EqIncomplete
          } else {
            EqBottom(errs)
          }
        Ok(v) =>
          if v is Constrained(_, _) {
            EqIncomplete
          } else {
            lst_value_eq(v, b, policy, budget)
          }
      }
    (_, Constrained(_, _)) => lst_value_eq(b, a, policy, budget)
    (Null, Null) | (Top, Top) | (BoolKind, BoolKind) => EqTrue
    (Bool(x), Bool(y)) => lst_bool_eq(x == y)
    (Int(x), Int(y)) => lst_bool_eq(x == y)
    (Float(x), Float(y)) => lst_bool_eq(x.compare(y) == 0)
    (String(x), String(y)) => lst_bool_eq(x == y)
    (Bytes(x), Bytes(y)) => lst_bool_eq(x == y)
    (NumKind(x), NumKind(y)) => lst_bool_eq(x == y)
    (StringKind(x, r), StringKind(y, s)) => lst_bool_eq(x == y && r == s)
    (BytesKind(x), BytesKind(y)) => lst_bool_eq(x == y)
    (Struct(x), Struct(y)) => lst_struct_eq(x, y, policy, budget)
    (List(x), List(y)) => {
      if x.elems.length() != y.elems.length() {
        return EqFalse
      }
      let mut uncertain = false
      if policy == CmpUnique {
        match (x.tail, y.tail) {
          (None, None) | (Some(Top), Some(Top)) => ()
          (Some(u), Some(v)) =>
            match lst_value_eq(u, v, policy, budget) {
              EqTrue | EqIncomplete => uncertain = true // typed-tail origin was erased
              r => return r
            }
          _ => return EqFalse
        }
      }
      for i in 0..<x.elems.length() {
        match lst_value_eq(x.elems[i], y.elems[i], policy, budget) {
          EqTrue => ()
          EqIncomplete => uncertain = true
          r => return r
        }
      }
      if uncertain {
        EqIncomplete
      } else {
        EqTrue
      }
    }
    (Disjunction(x), Disjunction(y)) => {
      if x.items.length() != y.items.length() {
        return EqFalse
      }
      let mut marked = 0
      let mut other_marked = false
      let mut markings_differ = false
      let mut unique_default : @eval.Value? = None
      let mut uncertain = false
      for i in 0..<x.items.length() {
        if y.items[i].is_default {
          other_marked = true
        }
        if x.items[i].is_default != y.items[i].is_default {
          markings_differ = true
        }
        if x.items[i].is_default {
          marked += 1
          unique_default = Some(x.items[i].value)
        }
        match lst_value_eq(x.items[i].value, y.items[i].value, policy, budget) {
          EqTrue => ()
          EqIncomplete => uncertain = true
          r => return r
        }
      }
      if markings_differ {
        // When just one side has a default, official equality can turn on
        // the original order within the unmarked side, which is unavailable.
        return if marked == 0 || !other_marked { EqIncomplete } else { EqFalse }
      }
      // After the full alternatives and markings agree, preserve the
      // previously decidable identical concrete default. Without a unique
      // concrete default, alternative order is not recoverable here.
      match unique_default {
        Some(v) if marked == 1 && !uncertain =>
          match @eval.is_deeply_concrete(v, budget) {
            Err(e) => EqBottom([e])
            Ok(true) => EqTrue
            Ok(false) => EqIncomplete
          }
        _ => EqIncomplete
      }
    }
    _ => EqFalse
  }
}

///|
fn lst_contains(
  elems : Array[@eval.Value],
  raw_target : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let target = lst_arg_head(raw_target, budget)
  match lst_check_item(target, budget) {
    Err(errs) => return Bottom(errs)
    Ok(_) => ()
  }
  match target {
    Top
    | BoolKind
    | NumKind(_)
    | StringKind(_, _)
    | BytesKind(_)
    | Disjunction(_) =>
      return @eval.bottom_err(
        Incomplete,
        "list.Contains: incomplete target value",
      )
    _ => ()
  }
  let mut found = false
  let mut unresolved = false
  for elem in elems {
    match lst_check_item(elem, budget) {
      Err(errs) => return Bottom(errs)
      Ok(_) => ()
    }
    if !found {
      match lst_value_eq(elem, target, CmpMember, budget) {
        EqTrue => found = true
        EqFalse => ()
        EqIncomplete => unresolved = true
        EqBottom(errs) => return Bottom(errs)
      }
    }
  }
  if !found && unresolved {
    @eval.bottom_err(Incomplete, "list.Contains: unresolved comparison")
  } else {
    @eval.Value::Bool(found)
  }
}

///|
fn lst_concat(
  outer : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let out : Array[@eval.Value] = []
  for raw_sub in outer {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let sub = lst_resolve_arg(raw_sub, budget)
    let sub_elems = match lst_expect_closed_list(sub, "Concat", "element") {
      Ok(xs) => xs
      Err(b) => return b
    }
    for elem in sub_elems {
      match budget.consume_step() {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      out.push(elem)
      match budget.check_output_bytes(out.length()) {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
    }
  }
  @eval.Value::List({ elems: out, tail: None, })
}

///|
fn lst_flatten_rec(
  elems : Array[@eval.Value],
  depth_rem : Int32?,
  out : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.enter_depth() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let mut err_opt : @eval.Value? = None
  for raw in elems {
    match budget.consume_step() {
      Err(e) => {
        err_opt = Some(@eval.bottom_err(ResourceLimit, e.message()))
        break
      }
      Ok(_) => ()
    }
    let can_descend = match depth_rem {
      None => true
      Some(rem) => rem > 0
    }
    if can_descend {
      let resolved = lst_resolve_arg(raw, budget)
      match resolved {
        Bottom(errs) => {
          err_opt = Some(Bottom(errs))
          break
        }
        Top | Disjunction(_) => {
          err_opt = Some(
            @eval.bottom_err(
              Incomplete,
              "list.FlattenN: incomplete element while flattening",
            ),
          )
          break
        }
        List(sub) =>
          match sub.tail {
            Some(_) => {
              err_opt = Some(
                @eval.bottom_err(
                  Incomplete,
                  "list.FlattenN: cannot flatten open list",
                ),
              )
              break
            }
            None => {
              let next_rem = match depth_rem {
                None => None
                Some(rem) => Some(rem - 1)
              }
              match lst_flatten_rec(sub.elems, next_rem, out, budget) {
                Some(e) => {
                  err_opt = Some(e)
                  break
                }
                None => ()
              }
            }
          }
        _ => {
          out.push(raw)
          match budget.check_output_bytes(out.length()) {
            Err(e) => {
              err_opt = Some(@eval.bottom_err(ResourceLimit, e.message()))
              break
            }
            Ok(_) => ()
          }
        }
      }
    } else {
      out.push(raw)
      match budget.check_output_bytes(out.length()) {
        Err(e) => {
          err_opt = Some(@eval.bottom_err(ResourceLimit, e.message()))
          break
        }
        Ok(_) => ()
      }
    }
  }
  budget.leave_depth()
  err_opt
}

///|
fn lst_flatten_n(
  elems : Array[@eval.Value],
  depth : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  if depth == zero {
    match budget.check_output_bytes(elems.length()) {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => return @eval.Value::List({ elems: elems.copy(), tail: None, })
    }
  }
  let depth_rem : Int32? = if depth < zero {
    None
  } else {
    let max_i32 = 2147483647L
    let cap_i64 = budget.limits().max_depth.to_int64() + 2L
    let clamped_cap = if cap_i64 < 0L {
      0L
    } else if cap_i64 > max_i32 {
      max_i32
    } else {
      cap_i64
    }
    let cap = BigInt::from_int64(clamped_cap)
    if depth > cap {
      Some(clamped_cap.to_int())
    } else {
      Some(depth.to_int())
    }
  }
  let out : Array[@eval.Value] = []
  match lst_flatten_rec(elems, depth_rem, out, budget) {
    Some(err) => err
    None => @eval.Value::List({ elems: out, tail: None, })
  }
}

///|
#derive(Eq)
priv enum LstSortFamily {
  SortNum
  SortStr
  SortBytes
}

///|
fn lst_compare_scalar(
  a : @eval.Value,
  b : @eval.Value,
  family : LstSortFamily,
) -> Int32 {
  match family {
    SortNum => {
      let na = match a {
        Int(n) => @eval.NumValue::Int(n)
        Float(d) => @eval.NumValue::Float(d)
        _ => @eval.NumValue::Int(BigInt::from_int(0))
      }
      let nb = match b {
        Int(n) => @eval.NumValue::Int(n)
        Float(d) => @eval.NumValue::Float(d)
        _ => @eval.NumValue::Int(BigInt::from_int(0))
      }
      @eval.compare_num(na, nb)
    }
    SortStr =>
      match (a, b) {
        (String(sa), String(sb)) => @eval.compare_cue_string(sa, sb)
        _ => 0
      }
    SortBytes =>
      match (a, b) {
        (Bytes(ba), Bytes(bb)) => @eval.compare_cue_bytes(ba, bb)
        _ => 0
      }
  }
}

///|
fn lst_merge_sort_rec(
  items : Array[@eval.Value],
  lo : Int32,
  hi : Int32,
  family : LstSortFamily,
  dir : Int32,
  buf : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  if hi - lo <= 1 {
    return None
  }
  let mid = lo + (hi - lo) / 2
  match lst_merge_sort_rec(items, lo, mid, family, dir, buf, budget) {
    Some(e) => return Some(e)
    None => ()
  }
  match lst_merge_sort_rec(items, mid, hi, family, dir, buf, budget) {
    Some(e) => return Some(e)
    None => ()
  }
  let mut i = lo
  let mut j = mid
  let mut k = lo
  while i < mid && j < hi {
    match budget.consume_step() {
      Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let c = dir * lst_compare_scalar(items[i], items[j], family)
    if c <= 0 {
      buf[k] = items[i]
      i += 1
    } else {
      buf[k] = items[j]
      j += 1
    }
    k += 1
  }
  while i < mid {
    buf[k] = items[i]
    i += 1
    k += 1
  }
  while j < hi {
    buf[k] = items[j]
    j += 1
    k += 1
  }
  for idx in lo..<hi {
    items[idx] = buf[idx]
  }
  None
}

///|
fn lst_sort(
  elems : Array[@eval.Value],
  cmp_val : @eval.Value,
  budget : @eval.EvalBudget,
  fn_name~ : String = "Sort",
) -> @eval.Value {
  match cmp_val {
    Bottom(errs) => return Bottom(errs)
    Top | Disjunction(_) =>
      return @eval.bottom_err(
        Incomplete,
        "list.\{fn_name}: incomplete comparator argument",
      )
    _ => ()
  }
  let dir = match lst_parse_order(cmp_val) {
    Some(d) => d
    None =>
      return @eval.bottom_err(
        InvalidArg,
        "custom list.\{fn_name} comparator structs are not supported; use list.Ascending or list.Descending",
      )
  }
  let resolved : Array[@eval.Value] = []
  let mut family : LstSortFamily? = None
  for raw in elems {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let v = lst_resolve_arg(raw, budget)
    let elem_fam : LstSortFamily = match v {
      Bottom(errs) => return Bottom(errs)
      Int(_) | Float(_) => SortNum
      String(_) => SortStr
      Bytes(_) => SortBytes
      Top | NumKind(_) | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
        return @eval.bottom_err(
          Incomplete,
          "list.\{fn_name}: incomplete element in list",
        )
      _ =>
        return @eval.bottom_err(
          InvalidArg,
          "list.\{fn_name}: elements must be comparable scalars (number, string, or bytes)",
        )
    }
    match family {
      None => family = Some(elem_fam)
      Some(f) =>
        if f != elem_fam {
          return @eval.bottom_err(
            InvalidArg,
            "list.\{fn_name}: heterogeneous element types cannot be compared",
          )
        }
    }
    resolved.push(v)
  }
  match budget.check_output_bytes(resolved.length()) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  match family {
    None => @eval.Value::List({ elems: [], tail: None, })
    Some(f) => {
      let buf = resolved.copy()
      match
        lst_merge_sort_rec(resolved, 0, resolved.length(), f, dir, buf, budget) {
        Some(err) => err
        None => @eval.Value::List({ elems: resolved, tail: None, })
      }
    }
  }
}

///|
fn lst_is_sorted(
  elems : Array[@eval.Value],
  cmp_val : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  match cmp_val {
    Bottom(errs) => return Bottom(errs)
    Top | Disjunction(_) =>
      return @eval.bottom_err(
        Incomplete,
        "list.IsSorted: incomplete comparator argument",
      )
    _ => ()
  }
  let dir = match lst_parse_order(cmp_val) {
    Some(d) => d
    None =>
      return @eval.bottom_err(
        InvalidArg,
        "custom list.IsSorted comparator structs are not supported; use list.Ascending or list.Descending",
      )
  }
  let mut family : LstSortFamily? = None
  let mut prev : @eval.Value? = None
  for raw in elems {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let v = lst_resolve_arg(raw, budget)
    let elem_fam : LstSortFamily = match v {
      Bottom(errs) => return Bottom(errs)
      Int(_) | Float(_) => SortNum
      String(_) => SortStr
      Bytes(_) => SortBytes
      Top | NumKind(_) | StringKind(_, _) | BytesKind(_) | Disjunction(_) =>
        return @eval.bottom_err(
          Incomplete,
          "list.IsSorted: incomplete element in list",
        )
      _ =>
        return @eval.bottom_err(
          InvalidArg,
          "list.IsSorted: elements must be comparable scalars (number, string, or bytes)",
        )
    }
    match family {
      None => family = Some(elem_fam)
      Some(f) =>
        if f != elem_fam {
          return @eval.bottom_err(
            InvalidArg,
            "list.IsSorted: heterogeneous element types cannot be compared",
          )
        }
    }
    match (prev, family) {
      (Some(p), Some(f)) =>
        if dir * lst_compare_scalar(p, v, f) > 0 {
          return @eval.Value::Bool(false)
        }
      _ => ()
    }
    prev = Some(v)
  }
  @eval.Value::Bool(true)
}

///|
fn lst_is_sorted_strings(
  elems : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let mut prev : String? = None
  for raw in elems {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let v = lst_resolve_arg(raw, budget)
    let s = match v {
      String(s) => s
      Bottom(errs) => return Bottom(errs)
      Top | StringKind(_, _) | Disjunction(_) =>
        return @eval.bottom_err(
          Incomplete,
          "list.IsSortedStrings: incomplete element in list",
        )
      _ =>
        return @eval.bottom_err(
          InvalidArg,
          "list.IsSortedStrings: all elements must be strings",
        )
    }
    match prev {
      Some(p) =>
        if @eval.compare_cue_string(p, s) > 0 {
          return @eval.Value::Bool(false)
        }
      None => ()
    }
    prev = Some(s)
  }
  @eval.Value::Bool(true)
}

///|
fn lst_sort_strings(
  elems : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let resolved : Array[@eval.Value] = []
  for raw in elems {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let v = lst_resolve_arg(raw, budget)
    match v {
      String(_) => resolved.push(v)
      Bottom(errs) => return Bottom(errs)
      Top | StringKind(_, _) | Disjunction(_) =>
        return @eval.bottom_err(
          Incomplete,
          "list.SortStrings: incomplete element in list",
        )
      _ =>
        return @eval.bottom_err(
          InvalidArg,
          "list.SortStrings: all elements must be strings",
        )
    }
  }
  match budget.check_output_bytes(resolved.length()) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  if resolved.length() <= 1 {
    return @eval.Value::List({ elems: resolved, tail: None, })
  }
  let buf = resolved.copy()
  match
    lst_merge_sort_rec(resolved, 0, resolved.length(), SortStr, 1, buf, budget) {
    Some(err) => err
    None => @eval.Value::List({ elems: resolved, tail: None, })
  }
}

///|
fn lst_slice(
  elems : Array[@eval.Value],
  start_bi : BigInt,
  end_bi : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  let total_bi = BigInt::from_int(elems.length())
  if start_bi < zero || end_bi < start_bi || end_bi > total_bi {
    return @eval.bottom_err(
      InvalidArg,
      "list.Slice: bounds [\{start_bi}:\{end_bi}] out of range (length \{elems.length()})",
    )
  }
  let start = start_bi.to_int()
  let end = end_bi.to_int()
  let out_len = end - start
  match budget.check_output_bytes(out_len) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let out : Array[@eval.Value] = []
  for i in start..<end {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    out.push(elems[i])
  }
  @eval.Value::List({ elems: out, tail: None, })
}

///|
fn lst_repeat(
  elems : Array[@eval.Value],
  count_bi : BigInt,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  if count_bi < zero {
    return @eval.bottom_err(
      InvalidArg,
      "list.Repeat: negative repeat count \{count_bi}",
    )
  }
  if elems.is_empty() || count_bi == zero {
    return @eval.Value::List({ elems: [], tail: None, })
  }
  let limit = budget.limits().max_output_bytes
  let total_bi = BigInt::from_int(elems.length()) * count_bi
  if total_bi > BigInt::from_int(limit) {
    return @eval.bottom_err(
      ResourceLimit,
      "output size exceeds limit (\{limit} bytes)",
    )
  }
  let total = total_bi.to_int()
  match budget.check_output_bytes(total) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let count = count_bi.to_int()
  let out : Array[@eval.Value] = []
  for _ in 0..<count {
    for elem in elems {
      match budget.consume_step() {
        Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
        Ok(_) => ()
      }
      out.push(elem)
    }
  }
  @eval.Value::List({ elems: out, tail: None, })
}

///|
priv enum LstUniqueResult {
  UniqueYes
  UniqueNo(Int32, Int32)
  UniqueIncomplete
  UniqueBottom(Array[@eval.CueError])
}

///|
fn lst_check_unique(
  elems : Array[@eval.Value],
  budget : @eval.EvalBudget,
  validator~ : Bool,
) -> LstUniqueResult {
  // Check every argument before returning a duplicate, without resolving
  // defaults or duplicating the input. A later bottom must not disappear.
  for x in elems {
    match lst_check_item(x, budget) {
      Err(errs) => return UniqueBottom(errs)
      Ok(_) => ()
    }
  }
  let mut uncertain = false
  for i in 0..<elems.length() {
    for j in (i + 1)..<elems.length() {
      match lst_value_eq(elems[i], elems[j], CmpUnique, budget) {
        EqTrue =>
          if validator {
            // A duplicate pair of constraints is not a contradiction:
            // e.g. [int,int] can still refine to two distinct integers.
            match @eval.is_deeply_concrete(elems[i], budget) {
              Err(e) => return UniqueBottom([e])
              Ok(false) => uncertain = true
              Ok(true) => return UniqueNo(i, j)
            }
          } else {
            return UniqueNo(i, j)
          }
        EqFalse => ()
        EqBottom(errs) => return UniqueBottom(errs)
        EqIncomplete => uncertain = true
      }
    }
  }
  if uncertain {
    UniqueIncomplete
  } else {
    UniqueYes
  }
}

///|
fn lst_drop_take(
  elems : Array[@eval.Value],
  n_bi : BigInt,
  is_drop : Bool,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero = BigInt::from_int(0)
  if n_bi < zero {
    return @eval.bottom_err(InvalidArg, "list.\{fn_name}: negative index")
  }
  let len = elems.length()
  let clamped = if n_bi >= BigInt::from_int(len) { len } else { n_bi.to_int() }
  let (start, end) = if is_drop { (clamped, len) } else { (0, clamped) }
  match budget.check_output_bytes(end - start) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let out : Array[@eval.Value] = []
  for i in start..<end {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    out.push(elems[i])
  }
  @eval.Value::List({ elems: out, tail: None, })
}

///|
fn lst_reverse(
  elems : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  match budget.check_output_bytes(elems.length()) {
    Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
    Ok(_) => ()
  }
  let out : Array[@eval.Value] = []
  let mut i = elems.length() - 1
  while i >= 0 {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    out.push(elems[i])
    i -= 1
  }
  @eval.Value::List({ elems: out, tail: None, })
}

///|
fn lst_expect_num_value(
  val : @eval.Value,
  fn_name : String,
  arg_label : String,
) -> Result[@eval.NumValue, @eval.Value] {
  match val {
    Int(n) => Ok(@eval.NumValue::Int(n))
    Float(d) => Ok(@eval.NumValue::Float(d))
    Bottom(errs) => Err(Bottom(errs))
    Top | NumKind(_) | Disjunction(_) =>
      Err(
        @eval.bottom_err(
          Incomplete,
          "list.\{fn_name}: incomplete \{arg_label} argument",
        ),
      )
    _ =>
      Err(
        @eval.bottom_err(
          InvalidArg,
          "list.\{fn_name}: \{arg_label} must be a number",
        ),
      )
  }
}

///|
fn lst_num_to_decimal(
  nv : @eval.NumValue,
  fn_name : String,
) -> Result[@eval.Decimal, @eval.Value] {
  match nv {
    Int(n) =>
      match @eval.Decimal::from_bigint(n) {
        Ok(d) => Ok(d)
        Err(msg) => Err(@eval.bottom_err(InvalidArg, "list.\{fn_name}: \{msg}"))
      }
    Float(d) => Ok(d)
  }
}

///|
fn lst_decimal_to_cue_num(d : @eval.Decimal) -> @eval.Value {
  match d.trunc() {
    Ok(n) =>
      match @eval.Decimal::from_bigint(n) {
        Ok(nd) if d.compare(nd) == 0 => @eval.Value::Int(n)
        _ => @eval.Value::decimal(d)
      }
    Err(_) => @eval.Value::decimal(d)
  }
}

///|
fn lst_num_to_value(nv : @eval.NumValue) -> @eval.Value {
  match nv {
    Int(n) => @eval.Value::Int(n)
    Float(d) => lst_decimal_to_cue_num(d)
  }
}

///|
fn lst_sum_or_product(
  elems : Array[@eval.Value],
  is_product : Bool,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let mut acc : @eval.NumValue = @eval.NumValue::Int(
    BigInt::from_int(if is_product { 1 } else { 0 }),
  )
  for raw in elems {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let nv = match
      lst_expect_num_value(lst_resolve_arg(raw, budget), fn_name, "element") {
      Ok(v) => v
      Err(b) => return b
    }
    match (acc, nv) {
      (Int(a), Int(b)) =>
        acc = @eval.NumValue::Int(if is_product { a * b } else { a + b })
      _ => {
        let da = match lst_num_to_decimal(acc, fn_name) {
          Ok(d) => d
          Err(b) => return b
        }
        let db = match lst_num_to_decimal(nv, fn_name) {
          Ok(d) => d
          Err(b) => return b
        }
        let res = if is_product { da.mul(db) } else { da.add(db) }
        match res {
          Ok(d) => acc = @eval.NumValue::Float(d)
          Err(msg) =>
            return @eval.bottom_err(InvalidArg, "list.\{fn_name}: \{msg}")
        }
      }
    }
  }
  lst_num_to_value(acc)
}

///|
fn lst_avg(
  elems : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if elems.is_empty() {
    return @eval.bottom_err(InvalidArg, "list.Avg: empty list")
  }
  let sum_val = lst_sum_or_product(elems, false, "Avg", budget)
  let sum_dec = match sum_val {
    Bottom(errs) => return Bottom(errs)
    Int(n) =>
      match @eval.Decimal::from_bigint(n) {
        Ok(d) => d
        Err(msg) => return @eval.bottom_err(InvalidArg, "list.Avg: \{msg}")
      }
    Float(d) => d
    _ => return sum_val
  }
  let count_dec = match
    @eval.Decimal::from_bigint(BigInt::from_int(elems.length())) {
    Ok(d) => d
    Err(msg) => return @eval.bottom_err(InvalidArg, "list.Avg: \{msg}")
  }
  match sum_dec.div(count_dec, precision=@eval.DECIMAL_DIV_PRECISION) {
    Ok(d) => lst_decimal_to_cue_num(d)
    Err(msg) => @eval.bottom_err(InvalidArg, "list.Avg: \{msg}")
  }
}

///|
fn lst_min_or_max(
  elems : Array[@eval.Value],
  is_max : Bool,
  fn_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  if elems.is_empty() {
    return @eval.bottom_err(InvalidArg, "list.\{fn_name}: empty list")
  }
  let mut best : @eval.NumValue? = None
  for raw in elems {
    match budget.consume_step() {
      Err(e) => return @eval.bottom_err(ResourceLimit, e.message())
      Ok(_) => ()
    }
    let nv = match
      lst_expect_num_value(lst_resolve_arg(raw, budget), fn_name, "element") {
      Ok(v) => v
      Err(b) => return b
    }
    match best {
      None => best = Some(nv)
      Some(b) => {
        let cmp = @eval.compare_num(nv, b)
        if (is_max && cmp > 0) || (!is_max && cmp < 0) {
          best = Some(nv)
        }
      }
    }
  }
  match best {
    Some(b) => lst_num_to_value(b)
    None => @eval.bottom_err(InvalidArg, "list.\{fn_name}: empty list")
  }
}

///|
fn lst_range(
  start_nv : @eval.NumValue,
  end_nv : @eval.NumValue,
  step_nv : @eval.NumValue,
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let zero_bi = BigInt::from_int(0)
  let step_cmp = @eval.compare_num(step_nv, @eval.NumValue::Int(zero_bi))
  if step_cmp == 0 {
    return @eval.bottom_err(InvalidArg, "list.Range: step must be non zero")
  }
  let step_pos = step_cmp > 0
  let range_cmp = @eval.compare_num(end_nv, start_nv)
  if step_pos && range_cmp < 0 {
    return @eval.bottom_err(
      InvalidArg,
      "list.Range: end must be greater than start when step is positive",
    )
  }
  if !step_pos && range_cmp > 0 {
    return @eval.bottom_err(
      InvalidArg,
      "list.Range: end must be less than start when step is negative",
    )
  }
  if range_cmp == 0 {
    return @eval.Value::List({ elems: [], tail: None, })
  }
  let elems : Array[@eval.Value] = []
  let limit = budget.limits().max_output_bytes
  match (start_nv, end_nv, step_nv) {
    (Int(s), Int(e), Int(st)) => {
      let mut cur = s
      while (step_pos && cur < e) || (!step_pos && cur > e) {
        match budget.consume_step() {
          Err(err) => return @eval.bottom_err(ResourceLimit, err.message())
          Ok(_) => ()
        }
        if elems.length() >= limit {
          return @eval.bottom_err(
            ResourceLimit,
            "output size exceeds limit (\{limit} bytes)",
          )
        }
        elems.push(@eval.Value::Int(cur))
        match budget.check_output_bytes(elems.length()) {
          Err(err) => return @eval.bottom_err(ResourceLimit, err.message())
          Ok(_) => ()
        }
        cur = cur + st
      }
    }
    _ => {
      let start_d = match lst_num_to_decimal(start_nv, "Range") {
        Ok(d) => d
        Err(b) => return b
      }
      let end_d = match lst_num_to_decimal(end_nv, "Range") {
        Ok(d) => d
        Err(b) => return b
      }
      let step_d = match lst_num_to_decimal(step_nv, "Range") {
        Ok(d) => d
        Err(b) => return b
      }
      let mut cur = start_d
      while (step_pos && cur.compare(end_d) < 0) ||
            (!step_pos && cur.compare(end_d) > 0) {
        match budget.consume_step() {
          Err(err) => return @eval.bottom_err(ResourceLimit, err.message())
          Ok(_) => ()
        }
        if elems.length() >= limit {
          return @eval.bottom_err(
            ResourceLimit,
            "output size exceeds limit (\{limit} bytes)",
          )
        }
        elems.push(lst_decimal_to_cue_num(cur))
        match budget.check_output_bytes(elems.length()) {
          Err(err) => return @eval.bottom_err(ResourceLimit, err.message())
          Ok(_) => ()
        }
        cur = match cur.add(step_d) {
          Ok(next_d) => next_d
          Err(msg) => return @eval.bottom_err(InvalidArg, "list.Range: \{msg}")
        }
      }
    }
  }
  @eval.Value::List({ elems, tail: None, })
}

///|
fn lst_comparer_struct() -> @eval.Value {
  @eval.Value::Struct(
    @eval.StructValue::normalized(
      [
        {
          name: "T",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: @eval.Value::Top,
        },
        {
          name: "x",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: @eval.Value::Top,
        },
        {
          name: "y",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: @eval.Value::Top,
        },
        {
          name: "less",
          kind: @syntax.IdentKind::Regular,
          constraint: @syntax.FieldConstraint::Normal,
          value: @eval.Value::BoolKind,
        },
      ],
      [],
      [],
      false,
    ),
  )
}

///|
fn lst_is_sorted_strings_validator(budget : @eval.EvalBudget) -> @eval.Value {
  @eval.make_constrained(
    @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
    [@eval.ValidatorConstraint::Builtin("list", "IsSortedStrings", [])],
    budget,
  )
}

///|
fn lst_unique_validator(budget : @eval.EvalBudget) -> @eval.Value {
  @eval.make_constrained(
    @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
    [@eval.ValidatorConstraint::Builtin("list", "UniqueItems", [])],
    budget,
  )
}

///|
fn lst_validate_count_constraint(
  raw_count : @eval.Value,
  budget : @eval.EvalBudget,
) -> Result[@eval.Value, @eval.Value] {
  let resolved = @eval.resolve_default(
    raw_count,
    budget,
    validator=validate_builtin,
  )
  match resolved {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => return Err(Bottom([rl]))
        None => return Err(Bottom(errs))
      }
    _ => ()
  }
  let int_domain : @eval.Value = NumKind(@eval.NumBounds::of_kind(Int))
  let eff = @eval.unify(
    resolved,
    int_domain,
    budget,
    validator=validate_builtin,
  )
  match eff {
    Bottom(errs) =>
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => Err(Bottom([rl]))
        None =>
          Err(
            @eval.bottom_err(
              InvalidArg,
              "list.MatchN: count constraint must be compatible with int",
            ),
          )
      }
    _ => Ok(eff)
  }
}

///|
fn lst_schema_has_unexpected_bottom(
  schema : @eval.Value,
) -> Array[@eval.CueError]? {
  match schema {
    Bottom(errs) => {
      match @eval.first_resource_limit_error(errs) {
        Some(rl) => return Some([rl])
        None => ()
      }
      let unexpected : Array[@eval.CueError] = []
      for err in errs {
        match err.kind {
          ValueConflict
          | TypeConflict
          | BoundsConflict
          | RegexConflict
          | FieldNotAllowed
          | MissingRequired => ()
          _ => unexpected.push(err)
        }
      }
      if unexpected.is_empty() {
        None
      } else {
        Some(unexpected)
      }
    }
    _ => None
  }
}

///|
fn lst_matchn_validator(
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  let eff_count = match lst_validate_count_constraint(args[0], budget) {
    Ok(c) => c
    Err(b) => return b
  }
  match lst_schema_has_unexpected_bottom(args[1]) {
    Some(errs) => return Bottom(errs)
    None => ()
  }
  @eval.make_constrained(
    @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
    [@eval.ValidatorConstraint::Builtin("list", "MatchN", [eff_count, args[1]])],
    budget,
  )
}

///|
fn lst_items_validator(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value {
  match lst_expect_arity(fn_name, args, 1) {
    Some(err) => return err
    None => ()
  }
  let n = match
    lst_expect_int(lst_resolve_arg(args[0], budget), fn_name, "limit") {
    Ok(v) => v
    Err(b) => return b
  }
  if n < BigInt::from_int(0) {
    return @eval.bottom_err(
      InvalidArg,
      "list.\{fn_name}: negative item limit \{n}",
    )
  }
  @eval.make_constrained(
    @eval.Value::List({ elems: [], tail: Some(@eval.Value::Top), }),
    [@eval.ValidatorConstraint::Builtin("list", fn_name, [@eval.Value::Int(n)])],
    budget,
  )
}

///|
/// Evaluates a non-call member access on the CUE `list` standard library package.
pub fn eval_list_value(
  member_name : String,
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match member_name {
    "Ascending" => Some(lst_order_struct("_list.Ascending"))
    "Descending" => Some(lst_order_struct("_list.Descending"))
    "Comparer" => Some(lst_comparer_struct())
    "UniqueItems" => Some(lst_unique_validator(budget))
    "IsSortedStrings" => Some(lst_is_sorted_strings_validator(budget))
    _ => None
  }
}

///|
fn lst_scan_args_limit(args : Array[@eval.Value]) -> @eval.Value? {
  for arg in args {
    match arg {
      Bottom(errs) =>
        match @eval.first_resource_limit_error(errs) {
          Some(rl) => return Some(Bottom([rl]))
          None => ()
        }
      _ => ()
    }
  }
  None
}

///|
/// Evaluates a call to a CUE `list` standard library function.
pub fn eval_list_call(
  fn_name : String,
  args : Array[@eval.Value],
  budget : @eval.EvalBudget,
) -> @eval.Value? {
  match budget.consume_step() {
    Err(e) => return Some(@eval.bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match lst_scan_args_limit(args) {
    Some(rl) => return Some(rl)
    None => ()
  }
  match fn_name {
    "Contains" => {
      match lst_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      match lst_members(args[0], fn_name, budget) {
        Ok(l) => Some(lst_contains(l.elems, args[1], budget))
        Err(err) => Some(err)
      }
    }
    "Concat" => {
      match lst_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let outer = match
        lst_expect_closed_list(
          lst_resolve_arg(args[0], budget),
          fn_name,
          "lists",
        ) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_concat(outer, budget))
    }
    "FlattenN" => {
      match lst_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(
          lst_resolve_arg(args[0], budget),
          fn_name,
          "list",
        ) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let depth = match
        lst_expect_int(lst_resolve_arg(args[1], budget), fn_name, "depth") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_flatten_n(xs, depth, budget))
    }
    "Sort" | "SortStable" => {
      match lst_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(
          lst_resolve_arg(args[0], budget),
          fn_name,
          "list",
        ) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let cmp = lst_resolve_arg(args[1], budget)
      Some(lst_sort(xs, cmp, budget, fn_name~))
    }
    "IsSorted" => {
      match lst_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(
          lst_resolve_arg(args[0], budget),
          fn_name,
          "list",
        ) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let cmp = lst_resolve_arg(args[1], budget)
      Some(lst_is_sorted(xs, cmp, budget))
    }
    "SortStrings" => {
      match lst_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(
          lst_resolve_arg(args[0], budget),
          fn_name,
          "list",
        ) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_sort_strings(xs, budget))
    }
    "IsSortedStrings" =>
      if args.is_empty() {
        Some(lst_is_sorted_strings_validator(budget))
      } else if args.length() == 1 {
        let xs = match
          lst_expect_closed_list(
            lst_resolve_arg(args[0], budget),
            fn_name,
            "list",
          ) {
          Ok(v) => v
          Err(b) => return Some(b)
        }
        Some(lst_is_sorted_strings(xs, budget))
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "list.IsSortedStrings: expected 0 or 1 argument(s), got \{args.length()}",
          ),
        )
      }
    "Drop" | "Take" => {
      match lst_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(lst_resolve_arg(args[0], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let n = match
        lst_expect_int(lst_resolve_arg(args[1], budget), fn_name, "n") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_drop_take(xs, n, fn_name == "Drop", fn_name, budget))
    }
    "Reverse" => {
      match lst_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(lst_resolve_arg(args[0], budget), fn_name, "x") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_reverse(xs, budget))
    }
    "Sum" | "Product" => {
      match lst_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(lst_resolve_arg(args[0], budget), fn_name, "xs") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_sum_or_product(xs, fn_name == "Product", fn_name, budget))
    }
    "Avg" => {
      match lst_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(lst_resolve_arg(args[0], budget), fn_name, "xs") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_avg(xs, budget))
    }
    "Max" | "Min" => {
      match lst_expect_arity(fn_name, args, 1) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(lst_resolve_arg(args[0], budget), fn_name, "xs") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_min_or_max(xs, fn_name == "Max", fn_name, budget))
    }
    "Range" => {
      match lst_expect_arity(fn_name, args, 3) {
        Some(err) => return Some(err)
        None => ()
      }
      let start_nv = match
        lst_expect_num_value(lst_resolve_arg(args[0], budget), fn_name, "start") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let end_nv = match
        lst_expect_num_value(lst_resolve_arg(args[1], budget), fn_name, "end") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let step_nv = match
        lst_expect_num_value(lst_resolve_arg(args[2], budget), fn_name, "step") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_range(start_nv, end_nv, step_nv, budget))
    }
    "UniqueItems" =>
      if args.is_empty() {
        Some(lst_unique_validator(budget))
      } else if args.length() == 1 {
        let l = match lst_members(args[0], fn_name, budget) {
          Ok(l) => l
          Err(err) => return Some(err)
        }
        match lst_check_unique(l.elems, budget, validator=false) {
          UniqueYes => Some(@eval.Value::Bool(true))
          UniqueNo(_, _) => Some(@eval.Value::Bool(false))
          UniqueIncomplete =>
            Some(
              @eval.bottom_err(
                Incomplete,
                "list.UniqueItems: list contains non-concrete element",
              ),
            )
          UniqueBottom(errs) => Some(Bottom(errs))
        }
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "list.UniqueItems: expected 0 or 1 argument(s), got \{args.length()}",
          ),
        )
      }
    "MinItems" | "MaxItems" => Some(lst_items_validator(fn_name, args, budget))
    "MatchN" =>
      if args.length() == 2 {
        Some(lst_matchn_validator(args, budget))
      } else if args.length() == 3 {
        Some(
          @eval.eval_list_matchn_predicate(
            args[0],
            args[1],
            args[2],
            budget,
            validator=validate_builtin,
          ),
        )
      } else {
        Some(
          @eval.bottom_err(
            InvalidArg,
            "list.MatchN: expected 2 or 3 arguments, got \{args.length()}",
          ),
        )
      }
    "Slice" => {
      match lst_expect_arity(fn_name, args, 3) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(
          lst_resolve_arg(args[0], budget),
          fn_name,
          "list",
        ) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let start = match
        lst_expect_int(lst_resolve_arg(args[1], budget), fn_name, "start") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let end = match
        lst_expect_int(lst_resolve_arg(args[2], budget), fn_name, "end") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_slice(xs, start, end, budget))
    }
    "Repeat" => {
      match lst_expect_arity(fn_name, args, 2) {
        Some(err) => return Some(err)
        None => ()
      }
      let xs = match
        lst_expect_closed_list(
          lst_resolve_arg(args[0], budget),
          fn_name,
          "list",
        ) {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      let count = match
        lst_expect_int(lst_resolve_arg(args[1], budget), fn_name, "count") {
        Ok(v) => v
        Err(b) => return Some(b)
      }
      Some(lst_repeat(xs, count, budget))
    }
    _ => None
  }
}

///|
/// Validates a `list` standard library validator constraint against `candidate`.
pub fn validate_list_builtin(
  fn_name : String,
  args : Array[@eval.Value],
  candidate : @eval.Value,
  budget : @eval.EvalBudget,
) -> @eval.BuiltinValidationResult {
  match budget.consume_step() {
    Err(e) => return Fail([@eval.CueError::new(ResourceLimit, e.message())])
    Ok(_) => ()
  }
  let cand = lst_unwrap_constrained(candidate)
  match fn_name {
    "UniqueItems" => {
      if !args.is_empty() {
        return Fail([
          @eval.CueError::new(
            InvalidArg,
            "list.UniqueItems: validator takes 0 arguments, got \{args.length()}",
          ),
        ])
      }
      match cand {
        List(l) => {
          if l.tail is Some(t) {
            match lst_check_item(t, budget, limits_only=true) {
              Err(errs) => return Fail(errs)
              Ok(_) => ()
            }
          }
          match lst_check_unique(l.elems, budget, validator=true) {
            UniqueNo(i, j) =>
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "list.UniqueItems: duplicate element \{@codec.format_value(l.elems[i])} at indices \{i} and \{j}",
                ),
              ])
            UniqueBottom(errs) => Fail(errs)
            UniqueIncomplete => Pending
            UniqueYes => if l.tail is Some(_) { Pending } else { Pass }
          }
        }
        Top | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "list.UniqueItems: candidate must be a list",
            ),
          ])
      }
    }
    "MinItems" | "MaxItems" => {
      if args.length() != 1 {
        return Fail([
          @eval.CueError::new(
            InvalidArg,
            "list.\{fn_name}: expected 1 argument, got \{args.length()}",
          ),
        ])
      }
      let limit = match lst_unwrap_constrained(args[0]) {
        Int(n) =>
          if n < BigInt::from_int(0) {
            return Fail([
              @eval.CueError::new(
                InvalidArg,
                "list.\{fn_name}: negative item limit \{n}",
              ),
            ])
          } else {
            n
          }
        _ =>
          return Fail([
            @eval.CueError::new(
              InvalidArg,
              "list.\{fn_name}: limit must be a non-negative integer",
            ),
          ])
      }
      match cand {
        List(l) => {
          let count_bi = BigInt::from_int(l.elems.length())
          if fn_name == "MinItems" {
            if count_bi >= limit {
              Pass
            } else if l.tail is Some(_) {
              Pending
            } else {
              Fail([
                @eval.CueError::new(
                  ValueConflict,
                  "list.MinItems(\{limit}): list has \{l.elems.length()} item(s)",
                ),
              ])
            }
          } else if count_bi > limit {
            Fail([
              @eval.CueError::new(
                ValueConflict,
                "list.MaxItems(\{limit}): list has \{l.elems.length()} item(s)",
              ),
            ])
          } else if l.tail is None {
            Pass
          } else {
            Pending
          }
        }
        Top | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "list.\{fn_name}: candidate must be a list",
            ),
          ])
      }
    }
    "IsSortedStrings" => {
      if !args.is_empty() {
        return Fail([
          @eval.CueError::new(
            InvalidArg,
            "list.IsSortedStrings: validator takes 0 arguments, got \{args.length()}",
          ),
        ])
      }
      match cand {
        List(l) => {
          let mut prev : String? = None
          let mut saw_incomplete = l.tail is Some(_)
          for raw in l.elems {
            match budget.consume_step() {
              Err(e) =>
                return Fail([@eval.CueError::new(ResourceLimit, e.message())])
              Ok(_) => ()
            }
            match lst_resolve_arg(raw, budget) {
              String(s) => {
                match prev {
                  Some(p) =>
                    if @eval.compare_cue_string(p, s) > 0 {
                      return Fail([
                        @eval.CueError::new(
                          ValueConflict,
                          "list.IsSortedStrings: list is not sorted in ascending order",
                        ),
                      ])
                    }
                  None => ()
                }
                prev = Some(s)
              }
              Bottom(errs) => return Fail(errs)
              Top | StringKind(_, _) | Disjunction(_) => {
                saw_incomplete = true
                prev = None
              }
              _ =>
                return Fail([
                  @eval.CueError::new(
                    TypeConflict,
                    "list.IsSortedStrings: all elements must be strings",
                  ),
                ])
            }
          }
          if saw_incomplete {
            Pending
          } else {
            Pass
          }
        }
        Top | Disjunction(_) => Pending
        Bottom(errs) => Fail(errs)
        _ =>
          Fail([
            @eval.CueError::new(
              TypeConflict,
              "list.IsSortedStrings: candidate must be a list",
            ),
          ])
      }
    }
    "MatchN" =>
      @eval.eval_list_matchn_validator(
        cand,
        args,
        budget,
        validator=validate_builtin,
      )
    _ => Unknown
  }
}
