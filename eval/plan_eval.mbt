///|
/// Private field identity. Hidden fields carry their source package identity so
/// equal hidden names from different packages never share a slot.
priv struct FieldKey {
  kind : @syntax.IdentKind
  name : String
  owner_pkg : Int32
}

///|
fn FieldKey::new(
  kind : @syntax.IdentKind,
  name : String,
  owner_pkg : Int32,
) -> FieldKey {
  let pkg = match kind {
    Hidden | HiddenDef => owner_pkg
    Regular | Def => 0
  }
  { kind, name, owner_pkg: pkg, }
}

///|
priv struct StructPlanNode {
  decls : Array[@syntax.Decl]
  parent_scope : Scope?
  owner_pkg_id : Int32
  regular_fields : Array[String]
  static_errors : Array[CueError]
}

///|
priv enum PlanNode {
  PStruct(StructPlanNode)
  PConjunction(Array[Int32])
  PClosed(Int32, Array[String])
}

///|
fn plan_decls_compatible(decls : Array[@syntax.Decl]) -> Bool {
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) => {
        if labels.is_empty() {
          continue
        }
        let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
        match first.label {
          Ident(_, _, _) | StringLit(_, _) => ()
          DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) =>
            return false
        }
        if first.constraint != Normal {
          return false
        }
      }
      Let(_, _, _) => ()
      Embed(_, _, _) => return false
      Ellipsis(_) => return false
      Comprehension(_, _, _) => return false
      Attribute(_) => ()
    }
  }
  true
}

///|
fn plan_regular_field_names(decls : Array[@syntax.Decl]) -> Array[String] {
  let out : Array[String] = []
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(name, Regular, _) | StringLit(name, _) =>
              if !out.contains(name) {
                out.push(name)
              }
            _ => ()
          }
        }
      _ => ()
    }
  }
  out
}

///|
fn Evaluator::alloc_plan(
  self : Evaluator,
  node : PlanNode,
) -> Result[Int32, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let id = self.plan_nodes.length()
  self.plan_nodes.push(node)
  Ok(id)
}

///|
fn Evaluator::alloc_conjunction(
  self : Evaluator,
  ids : Array[Int32],
) -> Result[Int32, Value] {
  self.alloc_plan(PConjunction(ids))
}

///|
fn Evaluator::alloc_closed(
  self : Evaluator,
  inner : Int32,
  names : Array[String],
) -> Result[Int32, Value] {
  self.alloc_plan(PClosed(inner, names))
}

///|
fn Evaluator::plan_from_struct_decls(
  self : Evaluator,
  decls : Array[@syntax.Decl],
  parent_scope : Scope?,
  owner_pkg_id : Int32,
) -> Result[Int32, Value] {
  let parent_env = match parent_scope {
    Some(ps) => static_env_from_scope(ps)
    None => StaticEnv::new()
  }
  let env = static_env_from_decls(parent_env, decls)
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let ctx = StaticCheckCtx::new(self.budget)
  static_check_decls(ctx, env, decls, [])
  let node : StructPlanNode = {
    decls,
    parent_scope,
    owner_pkg_id,
    regular_fields: plan_regular_field_names(decls),
    static_errors: dedup_sorted_errors(ctx.errors),
  }
  self.alloc_plan(PStruct(node))
}

///|
fn Evaluator::plan_regular_names(
  self : Evaluator,
  plan_id : Int32,
) -> Result[Array[String], Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.plan_nodes[plan_id] {
    PStruct(node) => Ok(node.regular_fields.copy())
    PClosed(_, names) => Ok(names.copy())
    PConjunction(ids) => {
      let out : Array[String] = []
      let seen_names : Map[String, Bool] = Map([])
      let seen_plans : Map[Int32, Bool] = Map([])
      let stack : Array[Int32] = []
      let count = ids.length()
      for idx in 0..<count {
        stack.push(ids[count - 1 - idx])
      }
      while stack.length() > 0 {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let pid = stack.pop().unwrap()
        if seen_plans.contains(pid) {
          continue
        }
        seen_plans.set(pid, true)
        match self.plan_nodes[pid] {
          PStruct(node) =>
            for name in node.regular_fields {
              match self.budget.consume_step() {
                Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
                Ok(_) => ()
              }
              if !seen_names.contains(name) {
                seen_names.set(name, true)
                out.push(name)
              }
            }
          PClosed(_, names) =>
            for name in names {
              match self.budget.consume_step() {
                Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
                Ok(_) => ()
              }
              if !seen_names.contains(name) {
                seen_names.set(name, true)
                out.push(name)
              }
            }
          PConjunction(child_ids) => {
            let n = child_ids.length()
            for idx in 0..<n {
              stack.push(child_ids[n - 1 - idx])
            }
          }
        }
      }
      Ok(out)
    }
  }
}

///|
fn scope_embed_may_contribute(
  sc : Scope,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  for emb in sc.embeds {
    if embed_expr_may_provide_field(emb.expr, kind, name) {
      return true
    }
  }
  false
}

///|
fn Evaluator::plan_term_for_expr(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[Int32?, Value] {
  let cache : Map[String, Int32] = Map([])
  self.plan_term_for_expr_inner(scope, expr, [], cache)
}

///|
fn Evaluator::plan_term_for_expr_inner(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = self.plan_term_for_expr_body(scope, expr, visited, cache)
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::plan_term_for_expr_body(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  match expr {
    Paren(inner, _) =>
      self.plan_term_for_expr_inner(scope, inner, visited, cache)
    Struct(decls, _) =>
      if plan_decls_compatible(decls) {
        match
          self.plan_from_struct_decls(decls, Some(scope), self.current_pkg_id) {
          Ok(pid) => Ok(Some(pid))
          Err(v) => Err(v)
        }
      } else {
        Ok(None)
      }
    Binary(And, _, _, _) => {
      let operands : Array[@syntax.Expr] = []
      let stack : Array[@syntax.Expr] = [expr]
      while stack.length() > 0 {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let cur = stack.pop().unwrap()
        match cur {
          Paren(inner, _) => stack.push(inner)
          Binary(And, left, right, _) => {
            stack.push(right)
            stack.push(left)
          }
          _ => operands.push(cur)
        }
      }
      let ids : Array[Int32] = []
      for operand in operands {
        match self.plan_term_for_expr_inner(scope, operand, visited, cache) {
          Err(v) => return Err(v)
          Ok(Some(id)) => ids.push(id)
          Ok(None) => return Ok(None)
        }
      }
      if ids.length() == 1 {
        Ok(Some(ids[0]))
      } else {
        match self.alloc_conjunction(ids) {
          Ok(id) => Ok(Some(id))
          Err(v) => Err(v)
        }
      }
    }
    Selector(target, label, _) =>
      match (target, label) {
        (Ident(alias_name, Regular, _), Ident(def_name, kind)) =>
          if kind == Hidden || kind == HiddenDef {
            Ok(None)
          } else {
            match self.resolve_plan_import_alias(scope, alias_name) {
              Some(full_path) => {
                let cache_key = "S:\{scope.id}:\{full_path}:\{field_active_key(kind, def_name)}"
                match cache.get(cache_key) {
                  Some(pid) => Ok(Some(pid))
                  None =>
                    match
                      (
                        self.imported_plan_scopes.get(full_path),
                        self.imported_plan_roots.get(full_path),
                      ) {
                      (Some(dep_scope), Some(root_pid)) =>
                        match self.plan_nodes[root_pid] {
                          PStruct(root_node) =>
                            match find_field_group(dep_scope, kind, def_name) {
                              Some(fg) => {
                                let saved_pkg = self.current_pkg_id
                                self.current_pkg_id = root_node.owner_pkg_id
                                let planned = self.plan_from_field_group_with_cache(
                                  fg, cache,
                                )
                                self.current_pkg_id = saved_pkg
                                match planned {
                                  Ok(Some(pid)) => {
                                    cache.set(cache_key, pid)
                                    Ok(Some(pid))
                                  }
                                  Ok(None) => Ok(None)
                                  Err(v) => Err(v)
                                }
                              }
                              None => Ok(None)
                            }
                          _ => Ok(None)
                        }
                      _ => Ok(None)
                    }
                }
              }
              None => Ok(None)
            }
          }
        _ => Ok(None)
      }
    Ident(name, kind, _) => {
      let mut cur : Scope? = Some(scope)
      while cur is Some(sc) {
        if kind == Regular {
          for ab in sc.aliases {
            if ab.name == name {
              return Ok(None)
            }
          }
          for lb in sc.lets {
            if lb.name == name {
              return Ok(None)
            }
          }
        }
        if scope_has_lexical_field(sc, kind, name) {
          if scope_embed_may_contribute(sc, kind, name) {
            return Ok(None)
          }
          match find_field_group(sc, kind, name) {
            Some(fg) => {
              if fg.constraint != Normal {
                return Ok(None)
              }
              let key = field_active_key(kind, name)
              let cache_key = "\{sc.id}:\{key}:\{self.current_pkg_id}"
              match cache.get(cache_key) {
                Some(pid) => return Ok(Some(pid))
                None => ()
              }
              let visit_key = (sc.id, key)
              if visited.contains(visit_key) {
                return Ok(None)
              }
              let next_visited = visited.copy()
              next_visited.push(visit_key)
              let parts : Array[Int32] = []
              for entry in fg.entries {
                match
                  self.plan_term_for_expr_inner(
                    entry.scope,
                    entry.expr,
                    next_visited,
                    cache,
                  ) {
                  Ok(Some(pid)) => parts.push(pid)
                  Ok(None) => return Ok(None)
                  Err(v) => return Err(v)
                }
              }
              if parts.is_empty() {
                return Ok(None)
              }
              let combined = if parts.length() == 1 {
                parts[0]
              } else {
                match self.alloc_conjunction(parts) {
                  Ok(id) => id
                  Err(v) => return Err(v)
                }
              }
              let result = if kind == Def || kind == HiddenDef {
                let names = match self.plan_regular_names(combined) {
                  Ok(ns) => ns
                  Err(v) => return Err(v)
                }
                match self.alloc_closed(combined, names) {
                  Ok(id) => id
                  Err(v) => return Err(v)
                }
              } else {
                combined
              }
              cache.set(cache_key, result)
              return Ok(Some(result))
            }
            None => return Ok(None)
          }
        }
        if kind == Regular && find_scope_import(sc, name) is Some(_) {
          return Ok(None)
        }
        cur = sc.parent
      }
      Ok(None)
    }
    _ => Ok(None)
  }
}

///|
fn field_key_cache_key(key : FieldKey) -> String {
  let prefix = match key.kind {
    Regular => "R:"
    Def => "D:"
    Hidden => "H:"
    HiddenDef => "HD:"
  }
  "\{prefix}\{key.name}:\{key.owner_pkg}"
}

///|
fn plan_failure_errors(v : Value) -> Array[CueError] {
  match v {
    Bottom(errs) => errs
    _ => [CueError::new(ResourceLimit, "plan evaluation failed")]
  }
}

///|
fn Evaluator::collect_plan_parts(
  self : Evaluator,
  plan_id : Int32,
  participants : Array[Int32],
  closed_sets : Array[Array[String]],
) -> Result[Unit, Value] {
  let closed_pids : Map[Int32, Bool] = Map([])
  self.collect_plan_parts_flagged(
    plan_id, participants, closed_sets, closed_pids, false,
  )
}

///|
fn Evaluator::collect_plan_parts_flagged(
  self : Evaluator,
  plan_id : Int32,
  participants : Array[Int32],
  closed_sets : Array[Array[String]],
  closed_pids : Map[Int32, Bool],
  under_closed : Bool,
) -> Result[Unit, Value] {
  let stack : Array[(Int32, Bool)] = [(plan_id, under_closed)]
  while stack.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let pair = stack.pop().unwrap()
    let (pid, uc) = pair
    match self.plan_nodes[pid] {
      PStruct(_) => {
        participants.push(pid)
        if uc {
          closed_pids.set(pid, true)
        }
      }
      PConjunction(ids) => {
        let count = ids.length()
        for idx in 0..<count {
          stack.push((ids[count - 1 - idx], uc))
        }
      }
      PClosed(inner, names) => {
        closed_sets.push(names)
        stack.push((inner, true))
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::materialize_plan(self : Evaluator, plan_id : Int32) -> Value {
  let (value, _scope) = self.materialize_plan_with_scope(plan_id)
  value
}

///|
fn Evaluator::materialize_plan_with_scope(
  self : Evaluator,
  plan_id : Int32,
) -> (Value, Scope) {
  match self.budget.consume_step() {
    Err(e) =>
      return (bottom_err(ResourceLimit, e.message()), self.new_scope(None))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) =>
      return (bottom_err(ResourceLimit, e.message()), self.new_scope(None))
    Ok(_) => ()
  }
  let res = self.materialize_plan_inner(plan_id)
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::materialize_plan_inner(
  self : Evaluator,
  plan_id : Int32,
) -> (Value, Scope) {
  let participants : Array[Int32] = []
  let closed_sets : Array[Array[String]] = []
  let closed_pids : Map[Int32, Bool] = Map([])
  match
    self.collect_plan_parts_flagged(
      plan_id, participants, closed_sets, closed_pids, false,
    ) {
    Err(v) => return (v, self.new_scope(None))
    Ok(_) => ()
  }
  let static_errs : Array[CueError] = []
  for pid in participants {
    match self.plan_nodes[pid] {
      PStruct(node) =>
        for err in node.static_errors {
          static_errs.push(err)
        }
      _ => ()
    }
  }
  if !static_errs.is_empty() {
    return (Bottom(dedup_sorted_errors(static_errs)), self.new_scope(None))
  }
  let slot_groups : Array[FieldGroup] = []
  let slot_owner_scopes : Array[Scope] = []
  let slot_index : Map[String, Int32] = Map([])
  for pid in participants {
    match self.budget.consume_step() {
      Err(e) =>
        return (bottom_err(ResourceLimit, e.message()), self.new_scope(None))
      Ok(_) => ()
    }
    let node = match self.plan_nodes[pid] {
      PStruct(n) => n
      _ => continue
    }
    let pscope = self.new_scope(node.parent_scope)
    if closed_pids.contains(pid) {
      pscope.close_field_values = true
    }
    let scoped : Array[ScopedDecl] = []
    let cursor : Ref[Int32] = { val: 0, }
    register_decls_scoped(pscope, pscope, node.decls, scoped, true, cursor)
    for fi in 0..<pscope.fields.length() {
      match self.budget.consume_step() {
        Err(e) =>
          return (bottom_err(ResourceLimit, e.message()), self.new_scope(None))
        Ok(_) => ()
      }
      let fg = pscope.fields[fi]
      let key = FieldKey::new(fg.kind, fg.name, node.owner_pkg_id)
      let key_text = field_key_cache_key(key)
      let found = match slot_index.get(key_text) {
        Some(si) => si
        None => -1
      }
      if found >= 0 {
        let shared = slot_groups[found]
        shared.constraint = merge_field_constraint(
          shared.constraint,
          fg.constraint,
        )
        for entry in fg.entries {
          shared.entries.push(entry)
        }
        shared.state = Unstarted
        pscope.fields[fi] = shared
      } else {
        slot_index.set(key_text, slot_groups.length())
        slot_groups.push(fg)
        slot_owner_scopes.push(pscope)
      }
    }
  }
  let result_scope = self.new_scope(None)
  for group in slot_groups {
    result_scope.fields.push(group)
    add_lexical_field(result_scope, group.kind, group.name)
  }
  let local_fields : Array[StructField] = []
  for si, group in slot_groups {
    match self.budget.consume_step() {
      Err(e) => return (bottom_err(ResourceLimit, e.message()), result_scope)
      Ok(_) => ()
    }
    let value = self.eval_field_group(slot_owner_scopes[si], group, None)
    match value {
      Bottom(errs) if has_resource_limit_error(errs) =>
        return (Bottom(errs), result_scope)
      _ => ()
    }
    local_fields.push({
      name: group.name,
      kind: group.kind,
      constraint: group.constraint,
      value,
    })
  }
  let closed_rules : Array[AllowedSet] = []
  if !closed_sets.is_empty() {
    let mut allowed = closed_sets[0].copy()
    for i in 1..<closed_sets.length() {
      let membership : Map[String, Bool] = Map([])
      for name in closed_sets[i] {
        membership.set(name, true)
      }
      let next : Array[String] = []
      for name in allowed {
        if membership.contains(name) {
          next.push(name)
        }
      }
      allowed = next
    }
    closed_rules.push(
      normalize_allowed_set({ fields: allowed, patterns: [], allow_all: false, }),
    )
  }
  let merged = merge_struct_fields_and_patterns(
    local_fields,
    [],
    [],
    self,
    closed_rules,
    false,
    [],
  )
  (merged, result_scope)
}

///|
fn Evaluator::resolve_plan_import_alias(
  self : Evaluator,
  scope : Scope,
  alias_name : String,
) -> String? {
  let _ = self
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    for ab in sc.aliases {
      if ab.name == alias_name {
        return None
      }
    }
    for lb in sc.lets {
      if lb.name == alias_name {
        return None
      }
    }
    if scope_has_lexical_field(sc, Regular, alias_name) {
      return None
    }
    match find_scope_import(sc, alias_name) {
      Some(full_path) => return Some(full_path)
      None => ()
    }
    cur = sc.parent
  }
  None
}

///|
fn Evaluator::plan_from_field_group(
  self : Evaluator,
  fg : FieldGroup,
) -> Result[Int32?, Value] {
  let cache : Map[String, Int32] = Map([])
  self.plan_from_field_group_with_cache(fg, cache)
}

///|
fn Evaluator::plan_from_field_group_with_cache(
  self : Evaluator,
  fg : FieldGroup,
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  if fg.constraint != Normal || fg.entries.is_empty() {
    return Ok(None)
  }
  let plans : Array[Int32] = []
  for entry in fg.entries {
    match self.plan_term_for_expr_inner(entry.scope, entry.expr, [], cache) {
      Ok(Some(pid)) => plans.push(pid)
      Ok(None) => return Ok(None)
      Err(v) => return Err(v)
    }
  }
  if plans.is_empty() {
    return Ok(None)
  }
  let combined = if plans.length() == 1 {
    plans[0]
  } else {
    match self.alloc_conjunction(plans) {
      Ok(id) => id
      Err(v) => return Err(v)
    }
  }
  if fg.kind == Def || fg.kind == HiddenDef {
    let names = match self.plan_regular_names(combined) {
      Ok(ns) => ns
      Err(v) => return Err(v)
    }
    match self.alloc_closed(combined, names) {
      Ok(id) => Ok(Some(id))
      Err(v) => Err(v)
    }
  } else {
    Ok(Some(combined))
  }
}

///|
fn Evaluator::plan_static_errors(
  self : Evaluator,
  plan_id : Int32,
) -> Array[CueError] {
  let participants : Array[Int32] = []
  let closed_sets : Array[Array[String]] = []
  match self.collect_plan_parts(plan_id, participants, closed_sets) {
    Err(v) => return plan_failure_errors(v)
    Ok(_) => ()
  }
  let errors : Array[CueError] = []
  for pid in participants {
    match self.plan_nodes[pid] {
      PStruct(node) =>
        for err in node.static_errors {
          errors.push(err)
        }
      _ => ()
    }
  }
  dedup_sorted_errors(errors)
}

///|
fn filter_determined_errors(errors : Array[CueError]) -> Array[CueError] {
  let out : Array[CueError] = []
  for err in errors {
    if err.kind != Incomplete {
      out.push(err)
    }
  }
  dedup_sorted_errors(out)
}

///|
fn Evaluator::try_plan_field_group(self : Evaluator, fg : FieldGroup) -> Value? {
  if fg.entries.length() <= 1 || fg.constraint != Normal {
    return None
  }
  let cache : Map[String, Int32] = Map([])
  let plans : Array[Int32] = []
  for entry in fg.entries {
    match self.plan_term_for_expr_inner(entry.scope, entry.expr, [], cache) {
      Err(v) => return Some(v)
      Ok(None) => return None
      Ok(Some(pid)) => {
        let eff_pid = if entry.scope.close_field_values {
          let names = match self.plan_regular_names(pid) {
            Ok(ns) => ns
            Err(v) => return Some(v)
          }
          match self.alloc_closed(pid, names) {
            Ok(id) => id
            Err(v) => return Some(v)
          }
        } else {
          pid
        }
        plans.push(eff_pid)
      }
    }
  }
  if plans.is_empty() {
    return None
  }
  let combined = if plans.length() == 1 {
    plans[0]
  } else {
    match self.alloc_conjunction(plans) {
      Ok(id) => id
      Err(v) => return Some(v)
    }
  }
  let root = if fg.kind == Def || fg.kind == HiddenDef {
    let names = match self.plan_regular_names(combined) {
      Ok(ns) => ns
      Err(v) => return Some(v)
    }
    match self.alloc_closed(combined, names) {
      Ok(id) => id
      Err(v) => return Some(v)
    }
  } else {
    combined
  }
  Some(self.materialize_plan(root))
}
