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
priv enum PlanPathSeg {
  PlanPathField(FieldKey)
  PlanPathIndex(Int32)
  PlanPathDynamic(Int32)
}

///|
priv enum PlanNode {
  PStruct(StructPlanNode)
  PConjunction(Array[Int32])
  PClosed(Int32, Array[String])
  PList(Array[Int32])
  PExpr(Scope, @syntax.Expr)
  PExprClose(Scope, @syntax.Expr)
  PTop
  PConflict(Array[CueError])
  PBinding(Int32, String)
  PProjection(Int32, Array[PlanPathSeg])
}

///|
priv struct PlanSupportFrame {
  ctx_id : Int32
  root : Int32
  value : Array[Value]
}

///|
/// Private typed outcome for plan materialization. Pending never travels as a
/// public CueError/Value sentinel; it is consumed by the plan scheduler.
priv enum PlanOutcome {
  PlanReady(Value, Scope)
  PlanPending
}

///|
priv struct PlanConstraintUnit {
  plan : Int32
  deps : Array[Int32]
}

///|
fn Evaluator::plan_record_support(self : Evaluator, v : Value) -> Unit {
  let n = self.plan_support_stack.length()
  if n > 0 {
    let frame = self.plan_support_stack[n - 1]
    frame.value[0] = self.unify_with_deferred(frame.value[0], v)
  }
}

///|
fn Evaluator::plan_active_support(
  self : Evaluator,
  ctx_id : Int32,
  root : Int32,
) -> Value? {
  let mut i = self.plan_support_stack.length()
  while i > 0 {
    i -= 1
    let frame = self.plan_support_stack[i]
    if frame.ctx_id == ctx_id &&
      frame.root == root &&
      plan_provisional_support(frame.value[0]) {
      return Some(frame.value[0])
    }
  }
  None
}

///|
priv enum PlanDirectStep {
  PSlot(Int32)
  PNone
  PJump(Scope, @syntax.Expr)
}

///|
priv struct PlanInstanceCtx {
  groups : Array[FieldGroup]
  intercept_slots : Array[Bool]
  comp_root : Array[Int32]
  comp_members : Array[Array[Int32]]
  comp_units : Array[Array[PlanConstraintUnit]]
  comp_plan : Array[Int32]
  scc_of_root : Array[Int32]
  scc_roots : Array[Array[Int32]]
  scc_cyclic : Array[Bool]
  scc_status : Array[Int32]
  comp_status : Array[Int32]
  comp_val : Array[Value]
  comp_provisional : Array[Value]
  comp_provisional_ready : Array[Bool]
}

///|
fn plan_embed_expr_compatible(expr : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(expr) {
    Struct(decls, _) => plan_decls_compatible(decls)
    Ident(_, kind, _) => kind == Def || kind == HiddenDef
    _ => false
  }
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
      Embed(expr, _, _) => if !plan_embed_expr_compatible(expr) { return false }
      Ellipsis(_) => return false
      Comprehension(_, _, _) => return false
      Attribute(_) => ()
    }
  }
  true
}

///|
fn Evaluator::plan_embed_target_supported(
  self : Evaluator,
  scope : Scope?,
  expr : @syntax.Expr,
  visited : Array[String],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      if !plan_decls_compatible(decls) {
        Ok(false)
      } else {
        self.plan_decls_embeds_supported(scope, decls, visited)
      }
    Binary(And, left, right, _) => {
      let left_ok = match
        self.plan_embed_target_supported(scope, left, visited) {
        Err(v) => return Err(v)
        Ok(ok) => ok
      }
      if !left_ok {
        return Ok(false)
      }
      self.plan_embed_target_supported(scope, right, visited)
    }
    _ => Ok(false)
  }
}

///|
fn Evaluator::plan_embed_expr_supported(
  self : Evaluator,
  scope : Scope?,
  expr : @syntax.Expr,
  visited : Array[String],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      if !plan_decls_compatible(decls) {
        Ok(false)
      } else {
        self.plan_decls_embeds_supported(scope, decls, visited)
      }
    Ident(name, kind, _) =>
      if kind != Def && kind != HiddenDef {
        Ok(false)
      } else {
        match scope {
          None => Ok(false)
          Some(sc0) => {
            let key = field_active_key(kind, name)
            if visited.contains(key) {
              return Ok(false)
            }
            let next_visited = visited.copy()
            next_visited.push(key)
            let mut cur : Scope? = Some(sc0)
            while cur is Some(sc) {
              match find_field_group(sc, kind, name) {
                Some(fg) => {
                  if fg.entries.is_empty() {
                    return Ok(false)
                  }
                  for entry in fg.entries {
                    match
                      self.plan_embed_target_supported(
                        Some(entry.scope),
                        entry.expr,
                        next_visited,
                      ) {
                      Err(v) => return Err(v)
                      Ok(false) => return Ok(false)
                      Ok(true) => ()
                    }
                  }
                  return Ok(true)
                }
                None => ()
              }
              cur = sc.parent
            }
            Ok(false)
          }
        }
      }
    _ => Ok(false)
  }
}

///|
fn Evaluator::plan_decls_embeds_supported(
  self : Evaluator,
  scope_parent : Scope?,
  decls : Array[@syntax.Decl],
  visited : Array[String],
) -> Result[Bool, Value] {
  let mut has_embed = false
  for decl in decls {
    match decl {
      Embed(_, _, _) => has_embed = true
      _ => ()
    }
  }
  if !has_embed {
    return Ok(true)
  }
  let lookup = self.new_scope(scope_parent)
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(lookup, lookup, decls, scoped, true, cursor)
  for decl in decls {
    match decl {
      Embed(expr, _, _) =>
        match self.plan_embed_expr_supported(Some(lookup), expr, visited) {
          Err(v) => return Err(v)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
      _ => ()
    }
  }
  Ok(true)
}

///|
fn plan_add_regular_name(out : Array[String], name : String) -> Unit {
  if !out.contains(name) {
    out.push(name)
  }
}

///|
fn Evaluator::collect_plan_embed_target_names(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  out : Array[String],
  visited : Array[String],
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      self.collect_plan_regular_names(Some(scope), decls, out, visited)
    Binary(And, left, right, _) => {
      match self.collect_plan_embed_target_names(scope, left, out, visited) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      self.collect_plan_embed_target_names(scope, right, out, visited)
    }
    _ => Ok(())
  }
}

///|
fn Evaluator::collect_plan_embed_regular_names(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  out : Array[String],
  visited : Array[String],
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      self.collect_plan_regular_names(Some(scope), decls, out, visited)
    Ident(name, kind, _) =>
      if kind != Def && kind != HiddenDef {
        Ok(())
      } else {
        let key = field_active_key(kind, name)
        if visited.contains(key) {
          return Ok(())
        }
        let next_visited = visited.copy()
        next_visited.push(key)
        let mut cur : Scope? = Some(scope)
        while cur is Some(sc) {
          match find_field_group(sc, kind, name) {
            Some(fg) => {
              for entry in fg.entries {
                match
                  self.collect_plan_embed_target_names(
                    entry.scope,
                    entry.expr,
                    out,
                    next_visited,
                  ) {
                  Err(v) => return Err(v)
                  Ok(_) => ()
                }
              }
              return Ok(())
            }
            None => ()
          }
          cur = sc.parent
        }
        Ok(())
      }
    _ => Ok(())
  }
}

///|
fn Evaluator::collect_plan_regular_names(
  self : Evaluator,
  parent_scope : Scope?,
  decls : Array[@syntax.Decl],
  out : Array[String],
  visited : Array[String],
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let lookup = self.new_scope(parent_scope)
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(lookup, lookup, decls, scoped, true, cursor)
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(name, Regular, _) | StringLit(name, _) =>
              plan_add_regular_name(out, name)
            _ => ()
          }
        }
      Embed(expr, _, _) =>
        match
          self.collect_plan_embed_regular_names(lookup, expr, out, visited) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      _ => ()
    }
  }
  Ok(())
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
  while self.plan_node_class.length() < id {
    self.plan_node_class.push(0)
  }
  self.plan_nodes.push(node)
  self.plan_node_class.push(0)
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
  let regular_fields : Array[String] = []
  match
    self.collect_plan_regular_names(parent_scope, decls, regular_fields, []) {
    Err(v) => return Err(v)
    Ok(_) => ()
  }
  let node : StructPlanNode = {
    decls,
    parent_scope,
    owner_pkg_id,
    regular_fields,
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
    PList(_)
    | PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_)
    | PProjection(_, _) => Ok([])
    PBinding(inner, _) => self.plan_regular_names(inner)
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
          PList(_)
          | PExpr(_, _)
          | PExprClose(_, _)
          | PTop
          | PConflict(_)
          | PProjection(_, _) => ()
          PBinding(inner, _) => stack.push(inner)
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
fn Evaluator::plan_close_entry_expr(
  self : Evaluator,
  entry_scope : Scope,
  pid : Int32,
) -> Result[Int32, Value] {
  if !entry_scope.close_field_values {
    return Ok(pid)
  }
  match self.plan_nodes[pid] {
    PExpr(scope, expr) => self.alloc_plan(PExprClose(scope, expr))
    PExprClose(_, _) => Ok(pid)
    _ => self.close_plan(pid)
  }
}

///|
fn Evaluator::plan_field_group_in_scope(
  self : Evaluator,
  sc : Scope,
  kind : @syntax.IdentKind,
  name : String,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  match find_field_group(sc, kind, name) {
    None => Ok(None)
    Some(fg) => {
      if fg.constraint != Normal {
        return Ok(None)
      }
      let key = field_active_key(kind, name)
      let cache_key = "FG:" +
        plan_encoded_key([
          sc.id.to_string(),
          key,
          self.current_pkg_id.to_string(),
        ])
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
      let delayed : Array[FieldEntry] = []
      for entry in fg.entries {
        match
          self.plan_term_for_expr_inner(
            entry.scope,
            entry.expr,
            next_visited,
            cache,
          ) {
          Ok(Some(pid)) =>
            match self.plan_close_entry_expr(entry.scope, pid) {
              Err(v) => return Err(v)
              Ok(eff) => parts.push(eff)
            }
          Ok(None) => delayed.push(entry)
          Err(v) => return Err(v)
        }
      }
      if parts.is_empty() {
        // With no structured constraint at all, let the caller keep a live
        // reference (PExpr on the ident) instead of snapshotting a value.
        return Ok(None)
      }
      for entry in delayed {
        let planned = match self.plan_or_expr(entry.scope, entry.expr, cache) {
          Err(v) => return Err(v)
          Ok(pid) => pid
        }
        match self.plan_close_entry_expr(entry.scope, planned) {
          Err(v) => return Err(v)
          Ok(pid) => parts.push(pid)
        }
      }
      let combined = match self.combine_plan_ids(parts) {
        Err(v) => return Err(v)
        Ok(id) => id
      }
      let result = if kind == Def || kind == HiddenDef {
        match self.close_plan(combined) {
          Err(v) => return Err(v)
          Ok(id) => id
        }
      } else {
        combined
      }
      cache.set(cache_key, result)
      Ok(Some(result))
    }
  }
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
fn Evaluator::plan_bind_ref(
  self : Evaluator,
  scope_id : Int32,
  key : String,
  term : Int32,
  cache : Map[String, Int32],
) -> Result[Int32, Value] {
  let full_key = plan_encoded_key([
    "B",
    scope_id.to_string(),
    key,
    self.current_pkg_id.to_string(),
  ])
  let cache_key = "BND:" + full_key
  match cache.get(cache_key) {
    Some(pid) => Ok(pid)
    None =>
      match self.alloc_plan(PBinding(term, full_key)) {
        Err(v) => Err(v)
        Ok(pid) => {
          cache.set(cache_key, pid)
          Ok(pid)
        }
      }
  }
}

///|
fn plan_encoded_key(parts : Array[String]) -> String {
  let buf = StringBuilder()
  for part in parts {
    buf.write_string(part.length().to_string())
    buf.write_char(':')
    buf.write_string(part)
  }
  buf.to_string()
}

///|
fn plan_seg_key(seg : PlanPathSeg) -> String {
  match seg {
    PlanPathField(key) => "F:" + field_key_cache_key(key)
    PlanPathIndex(idx) => "I:\{idx}"
    PlanPathDynamic(key_plan) => "K:\{key_plan}"
  }
}

///|
fn plan_path_key(path : Array[PlanPathSeg]) -> String {
  let buf = StringBuilder()
  for seg in path {
    let encoded = plan_seg_key(seg)
    buf.write_string(encoded.length().to_string())
    buf.write_char(':')
    buf.write_string(encoded)
  }
  buf.to_string()
}

///|
fn Evaluator::plan_make_projection(
  self : Evaluator,
  target_plan : Int32,
  seg : PlanPathSeg,
  cache : Map[String, Int32],
) -> Result[Int32, Value] {
  let target_key = self.plan_unwrap_bindings(target_plan)
  match self.plan_nodes[target_key] {
    PProjection(base_target, base_path) => {
      let next_path : Array[PlanPathSeg] = base_path.copy()
      next_path.push(seg)
      let binding_id = match self.plan_nodes[base_target] {
        PBinding(_, key) => key
        _ => "\{base_target}"
      }
      let key = "PROJ:" +
        plan_encoded_key([
          self.plan_active_instance_id.to_string(),
          binding_id,
          plan_path_key(next_path),
          self.current_pkg_id.to_string(),
        ])
      match cache.get(key) {
        Some(pid) => Ok(pid)
        None =>
          match self.alloc_plan(PProjection(base_target, next_path)) {
            Err(v) => Err(v)
            Ok(pid) => {
              cache.set(key, pid)
              Ok(pid)
            }
          }
      }
    }
    _ => {
      let path : Array[PlanPathSeg] = [seg]
      let binding_id = match self.plan_nodes[target_plan] {
        PBinding(_, key) => key
        _ => "\{target_plan}"
      }
      let key = "PROJ:" +
        plan_encoded_key([
          self.plan_active_instance_id.to_string(),
          binding_id,
          plan_path_key(path),
          self.current_pkg_id.to_string(),
        ])
      match cache.get(key) {
        Some(pid) => Ok(pid)
        None =>
          match self.alloc_plan(PProjection(target_plan, path)) {
            Err(v) => Err(v)
            Ok(pid) => {
              cache.set(key, pid)
              Ok(pid)
            }
          }
      }
    }
  }
}

///|
fn Evaluator::plan_projection_from_target(
  self : Evaluator,
  scope : Scope,
  target : @syntax.Expr,
  seg : PlanPathSeg,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  match self.plan_term_for_expr_inner(scope, target, visited, cache) {
    Err(v) => Err(v)
    Ok(None) => Ok(None)
    Ok(Some(pid)) =>
      match self.plan_make_projection(pid, seg, cache) {
        Err(v) => Err(v)
        Ok(proj) => Ok(Some(proj))
      }
  }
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
        match self.plan_decls_embeds_supported(Some(scope), decls, []) {
          Err(v) => Err(v)
          Ok(false) => Ok(None)
          Ok(true) =>
            match
              self.plan_from_struct_decls(
                decls,
                Some(scope),
                self.current_pkg_id,
              ) {
              Ok(pid) => Ok(Some(pid))
              Err(v) => Err(v)
            }
        }
      } else {
        Ok(None)
      }
    List(elems, _, has_ellipsis, _) =>
      if has_ellipsis {
        Ok(None)
      } else {
        let elem_ids : Array[Int32] = []
        for elem in elems {
          match elem {
            Expr(e) =>
              match self.plan_or_expr(scope, e, cache) {
                Err(v) => return Err(v)
                Ok(id) => elem_ids.push(id)
              }
            Comprehension(_, _, _) => return Ok(None)
          }
        }
        match self.alloc_plan(PList(elem_ids)) {
          Ok(id) => Ok(Some(id))
          Err(v) => Err(v)
        }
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
        match self.plan_or_expr(scope, operand, cache) {
          Err(v) => return Err(v)
          Ok(id) => ids.push(id)
        }
      }
      match self.combine_plan_ids(ids) {
        Err(v) => Err(v)
        Ok(id) => Ok(Some(id))
      }
    }
    Selector(target, label, _) => {
      let import_result : Result[Int32?, Value] = match (target, label) {
        (Ident(alias_name, Regular, _), Ident(def_name, kind)) =>
          if kind == Hidden || kind == HiddenDef {
            Ok(None)
          } else {
            match self.resolve_plan_import_alias(scope, alias_name) {
              Some(full_path) => {
                let cache_key = "S:" +
                  plan_encoded_key([
                    scope.id.to_string(),
                    full_path,
                    field_active_key(kind, def_name),
                  ])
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
      match import_result {
        Err(v) => Err(v)
        Ok(Some(pid)) => Ok(Some(pid))
        Ok(None) =>
          match label {
            Ident(sel_name, sel_kind) =>
              self.plan_projection_from_target(
                scope,
                target,
                PlanPathField(
                  FieldKey::new(sel_kind, sel_name, self.current_pkg_id),
                ),
                visited,
                cache,
              )
            StringLit(sel_name) =>
              self.plan_projection_from_target(
                scope,
                target,
                PlanPathField(
                  FieldKey::new(Regular, sel_name, self.current_pkg_id),
                ),
                visited,
                cache,
              )
          }
      }
    }
    Index(target, index, _) =>
      match unwrap_plan_parens(index) {
        Int(raw, _) => {
          let idx : Int32 = @string.from_str(raw) catch { _ => return Ok(None) }
          if idx < 0 {
            Ok(None)
          } else {
            self.plan_projection_from_target(
              scope,
              target,
              PlanPathIndex(idx),
              visited,
              cache,
            )
          }
        }
        String(field_name, _) =>
          self.plan_projection_from_target(
            scope,
            target,
            PlanPathField(
              FieldKey::new(Regular, field_name, self.current_pkg_id),
            ),
            visited,
            cache,
          )
        _ =>
          match self.plan_term_for_expr_inner(scope, target, visited, cache) {
            Err(v) => Err(v)
            Ok(None) => Ok(None)
            Ok(Some(tpid)) => {
              let key_pid = match
                self.plan_term_for_expr_inner(scope, index, visited, cache) {
                Err(v) => return Err(v)
                Ok(Some(kpid)) => kpid
                Ok(None) =>
                  match self.alloc_plan(PExpr(scope, index)) {
                    Err(v) => return Err(v)
                    Ok(kpid) => kpid
                  }
              }
              match
                self.plan_make_projection(tpid, PlanPathDynamic(key_pid), cache) {
                Err(v) => Err(v)
                Ok(proj) => Ok(Some(proj))
              }
            }
          }
      }
    Ident(name, kind, _) => {
      if kind == Regular && name == "_" && !is_bound_in_scope(scope, name, kind) {
        return match self.alloc_plan(PTop) {
          Err(v) => Err(v)
          Ok(pid) => Ok(Some(pid))
        }
      }
      let mut cur : Scope? = Some(scope)
      let field_key = field_key_cache_key(
        FieldKey::new(kind, name, self.current_pkg_id),
      )
      while cur is Some(sc) {
        if kind == Regular {
          for ab in sc.aliases {
            if ab.name == name {
              let vkey = "A:\{sc.id}:\{name}"
              let visit_key = (sc.id, vkey)
              if visited.contains(visit_key) {
                return Ok(None)
              }
              let next_visited = visited.copy()
              next_visited.push(visit_key)
              match ab.target {
                FieldAlias(field_scope, tkind, tname) => {
                  if scope_embed_may_contribute(field_scope, tkind, tname) {
                    return Ok(None)
                  }
                  match
                    self.plan_field_group_in_scope(
                      field_scope, tkind, tname, next_visited, cache,
                    ) {
                    Err(v) => return Err(v)
                    Ok(None) => return Ok(None)
                    Ok(Some(pid)) => {
                      let bind_key = "A:\{sc.id}:\{name}:\{field_scope.id}:\{tname}"
                      return match
                        self.plan_bind_ref(sc.id, bind_key, pid, cache) {
                        Err(v) => Err(v)
                        Ok(bid) => Ok(Some(bid))
                      }
                    }
                  }
                }
                ExprAlias(target_scope, texpr) =>
                  match
                    self.plan_term_for_expr_inner(
                      target_scope, texpr, next_visited, cache,
                    ) {
                    Err(v) => return Err(v)
                    Ok(None) => return Ok(None)
                    Ok(Some(pid)) => {
                      let bind_key = "A:\{sc.id}:\{name}"
                      return match
                        self.plan_bind_ref(sc.id, bind_key, pid, cache) {
                        Err(v) => Err(v)
                        Ok(bid) => Ok(Some(bid))
                      }
                    }
                  }
                _ => return Ok(None)
              }
            }
          }
          for lb in sc.lets {
            if lb.name == name {
              let vkey = "L:\{sc.id}:\{name}"
              let visit_key = (sc.id, vkey)
              if visited.contains(visit_key) {
                return Ok(None)
              }
              let next_visited = visited.copy()
              next_visited.push(visit_key)
              match
                self.plan_term_for_expr_inner(
                  lb.decl_scope,
                  lb.expr,
                  next_visited,
                  cache,
                ) {
                Err(v) => return Err(v)
                Ok(None) => return Ok(None)
                Ok(Some(pid)) => {
                  let bind_key = "L:\{sc.id}:\{name}"
                  return match self.plan_bind_ref(sc.id, bind_key, pid, cache) {
                    Err(v) => Err(v)
                    Ok(bid) => Ok(Some(bid))
                  }
                }
              }
            }
          }
        }
        if scope_has_lexical_field(sc, kind, name) {
          if scope_embed_may_contribute(sc, kind, name) {
            return Ok(None)
          }
          match self.plan_field_group_in_scope(sc, kind, name, visited, cache) {
            Err(v) => return Err(v)
            Ok(None) => return Ok(None)
            Ok(Some(pid)) => {
              let bind_key = "F:\{sc.id}:\{field_key}"
              return match self.plan_bind_ref(sc.id, bind_key, pid, cache) {
                Err(v) => Err(v)
                Ok(bid) => Ok(Some(bid))
              }
            }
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
fn unwrap_plan_parens(expr : @syntax.Expr) -> @syntax.Expr {
  match expr {
    Paren(inner, _) => unwrap_plan_parens(inner)
    _ => expr
  }
}

///|
fn value_is_top(v : Value) -> Bool {
  match v {
    Top => true
    _ => false
  }
}

///|
fn plan_uf_find(parent : Array[Int32], x : Int32) -> Int32 {
  let mut root = x
  while parent[root] != root {
    root = parent[root]
  }
  let mut cur = x
  while parent[cur] != cur {
    let next = parent[cur]
    parent[cur] = root
    cur = next
  }
  root
}

///|
fn plan_uf_union(parent : Array[Int32], a : Int32, b : Int32) -> Unit {
  let ra = plan_uf_find(parent, a)
  let rb = plan_uf_find(parent, b)
  if ra != rb {
    if ra < rb {
      parent[rb] = ra
    } else {
      parent[ra] = rb
    }
  }
}

///|
fn Evaluator::conjoin_plan_ids(
  self : Evaluator,
  a : Int32,
  b : Int32,
) -> Result[Int32, Value] {
  let pair : Array[Int32] = [a, b]
  self.normalize_meet(pair)
}

///|
fn Evaluator::flatten_plan_conjunction_ids(
  self : Evaluator,
  ids : Array[Int32],
  out : Array[Int32],
) -> Result[Unit, Value] {
  let stack : Array[Int32] = []
  let n = ids.length()
  for i in 0..<n {
    stack.push(ids[n - 1 - i])
  }
  while stack.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let id = stack.pop().unwrap()
    match self.plan_nodes[id] {
      PConjunction(children) => {
        let m = children.length()
        for j in 0..<m {
          stack.push(children[m - 1 - j])
        }
      }
      PBinding(inner, _) => stack.push(inner)
      _ => out.push(id)
    }
  }
  Ok(())
}

///|
fn Evaluator::combine_plan_ids(
  self : Evaluator,
  ids : Array[Int32],
) -> Result[Int32, Value] {
  self.normalize_meet(ids)
}

///|
priv enum ProjectionResult {
  ProjectionTerms(Int32)
  ProjectionSlot(PreparedInstance, Int32)
  ProjectionAbsent
  ProjectionPending
  ProjectionFailed(Value)
  ProjectionUnsupported
}

///|
fn Evaluator::plan_unwrap_bindings(self : Evaluator, plan_id : Int32) -> Int32 {
  let mut cur = plan_id
  let mut steps = 0
  let max_depth = self.budget.limits().max_depth
  while steps < max_depth {
    match self.plan_nodes[cur] {
      PBinding(inner, _) => {
        cur = inner
        steps += 1
      }
      _ => return cur
    }
  }
  cur
}

///|
fn Evaluator::projection_slot_term(
  self : Evaluator,
  prep : PreparedInstance,
  si : Int32,
) -> ProjectionResult {
  let group = prep.slot_groups[si]
  let ids : Array[Int32] = []
  if prep.ctx_id > 0 {
    let ctx = self.plan_contexts[prep.ctx_id - 1]
    let root = ctx.comp_root[si]
    for unit in ctx.comp_units[root] {
      ids.push(unit.plan)
    }
  }
  if ids.is_empty() {
    // Simple struct instances skip dependency-graph construction for budget
    // parity; materialize the slot constraint terms lazily from the prepared
    // merged slot group (never from an evaluated snapshot).
    let cache : Map[String, Int32] = Map([])
    let saved_active = self.plan_active_instance_id
    self.plan_active_instance_id = prep.id
    let mut failure : Value? = None
    for entry in group.entries {
      match self.plan_term_for_expr_inner(entry.scope, entry.expr, [], cache) {
        Err(v) => {
          failure = Some(v)
          break
        }
        Ok(Some(pid)) => {
          let eff = if entry.scope.close_field_values {
            match self.close_plan(pid) {
              Err(v) => {
                failure = Some(v)
                break
              }
              Ok(id) => id
            }
          } else {
            pid
          }
          ids.push(eff)
        }
        Ok(None) => {
          let planned = if entry.scope.close_field_values {
            self.alloc_plan(PExprClose(entry.scope, entry.expr))
          } else {
            self.plan_or_expr(entry.scope, entry.expr, cache)
          }
          match planned {
            Err(v) => {
              failure = Some(v)
              break
            }
            Ok(pid) => ids.push(pid)
          }
        }
      }
    }
    self.plan_active_instance_id = saved_active
    match failure {
      Some(v) => return ProjectionFailed(v)
      None => ()
    }
  }
  if ids.is_empty() {
    return ProjectionFailed(
      bottom_err(Incomplete, "incomplete projection target"),
    )
  }
  match self.normalize_meet(ids) {
    Err(v) => ProjectionFailed(v)
    Ok(pid) => {
      let closed = if group.kind == Def || group.kind == HiddenDef {
        match self.close_plan(pid) {
          Err(v) => return ProjectionFailed(v)
          Ok(id) => id
        }
      } else {
        pid
      }
      ProjectionTerms(closed)
    }
  }
}

///|
fn Evaluator::projection_active_key(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
) -> String {
  let binding = match self.plan_nodes[target] {
    PBinding(_, key) => key
    _ => "T:\{target}"
  }
  "ACT:" + plan_encoded_key([binding, plan_path_key(path)])
}

///|
fn Evaluator::resolve_projection(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
) -> ProjectionResult {
  let key = self.projection_active_key(target, path)
  match self.plan_projection_active.get(key) {
    Some(true) => return ProjectionPending
    _ => ()
  }
  self.plan_projection_active.set(key, true)
  let res = self.resolve_projection_from(target, path, 0)
  self.plan_projection_active.set(key, false)
  res
}

///|
fn Evaluator::resolve_projection_from(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
  offset : Int32,
) -> ProjectionResult {
  match self.budget.consume_step() {
    Err(e) => return ProjectionFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return ProjectionFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = self.resolve_projection_at(target, path, offset)
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::resolve_projection_at(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
  offset : Int32,
) -> ProjectionResult {
  match self.budget.consume_step() {
    Err(e) => return ProjectionFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if offset >= path.length() {
    return ProjectionUnsupported
  }
  let seg = path[offset]
  let rest_empty = offset + 1 >= path.length()
  match seg {
    PlanPathField(key) => {
      let mut term = self.plan_unwrap_bindings(target)
      match self.plan_nodes[term] {
        PProjection(inner_target, inner_path) =>
          match self.resolve_projection(inner_target, inner_path) {
            ProjectionTerms(pid) => term = self.plan_unwrap_bindings(pid)
            ProjectionSlot(prep, si) =>
              match self.projection_slot_term(prep, si) {
                ProjectionTerms(pid) => term = self.plan_unwrap_bindings(pid)
                other => return other
              }
            other => return other
          }
        _ => ()
      }
      match self.plan_is_struct_like(term) {
        Err(v) => return ProjectionFailed(v)
        Ok(false) => return ProjectionUnsupported
        Ok(true) => ()
      }
      let prep = match self.prepare_plan_instance_roots([term]) {
        PreparedErr(v, _) => return ProjectionFailed(v)
        PreparedReady(p) => p
      }
      let key_text = field_key_cache_key(key)
      match prep.slot_index.get(key_text) {
        None => ProjectionAbsent
        Some(si) =>
          if rest_empty {
            ProjectionSlot(prep, si)
          } else {
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) =>
                self.resolve_projection_from(pid, path, offset + 1)
              other => other
            }
          }
      }
    }
    PlanPathIndex(idx) => {
      let mut term = self.plan_unwrap_bindings(target)
      match self.plan_nodes[term] {
        PProjection(inner_target, inner_path) =>
          match self.resolve_projection(inner_target, inner_path) {
            ProjectionTerms(pid) => term = self.plan_unwrap_bindings(pid)
            ProjectionSlot(prep, si) =>
              match self.projection_slot_term(prep, si) {
                ProjectionTerms(pid) => term = self.plan_unwrap_bindings(pid)
                other => return other
              }
            other => return other
          }
        _ => ()
      }
      let norm = match self.normalize_meet([term]) {
        Err(v) => return ProjectionFailed(v)
        Ok(pid) => self.plan_unwrap_bindings(pid)
      }
      match self.plan_nodes[norm] {
        PList(elems) =>
          if idx < 0 || idx >= elems.length() {
            ProjectionFailed(
              bottom_err(InvalidOp, "list index \{idx} out of bounds"),
            )
          } else {
            let elem = elems[idx]
            if rest_empty {
              ProjectionTerms(elem)
            } else {
              self.resolve_projection_from(elem, path, offset + 1)
            }
          }
        PConflict(errs) => ProjectionFailed(Bottom(errs))
        _ => ProjectionUnsupported
      }
    }
    PlanPathDynamic(key_plan) =>
      match self.materialize_plan_outcome(key_plan) {
        PlanPending => ProjectionPending
        PlanReady(key_value, _) =>
          match key_value {
            Bottom(errs) => ProjectionFailed(Bottom(errs))
            _ => {
              let resolved = self.resolve_for_op(key_value)
              match resolved {
                Bottom(errs) => ProjectionFailed(Bottom(errs))
                String(field_name) => {
                  let next_path = path.copy()
                  next_path[offset] = PlanPathField(
                    FieldKey::new(Regular, field_name, self.current_pkg_id),
                  )
                  self.resolve_projection_at(target, next_path, offset)
                }
                Int(big) =>
                  match bigint_to_nonneg_int(big, 2147483647) {
                    Some(idx) => {
                      let next_path = path.copy()
                      next_path[offset] = PlanPathIndex(idx)
                      self.resolve_projection_at(target, next_path, offset)
                    }
                    None =>
                      ProjectionFailed(
                        bottom_err(InvalidOp, "list index out of bounds"),
                      )
                  }
                _ =>
                  if is_concrete_value(resolved) {
                    ProjectionFailed(
                      bottom_err(InvalidOp, "index key must be string or int"),
                    )
                  } else {
                    ProjectionFailed(
                      bottom_err(
                        Incomplete,
                        "indexing requires concrete target and index",
                      ),
                    )
                  }
              }
            }
          }
      }
  }
}

///|
fn project_value_index_value(value : Value, idx : Int32) -> Value {
  match value {
    Bottom(_) => value
    List(l) =>
      if idx >= 0 && idx < l.elems.length() {
        l.elems[idx]
      } else {
        match l.tail {
          Some(t) => t
          None => bottom_err(InvalidOp, "list index \{idx} out of bounds")
        }
      }
    _ =>
      if !is_concrete_value(value) {
        bottom_err(Incomplete, "indexing requires concrete target and index")
      } else {
        bottom_err(InvalidOp, "cannot index \{value_kind_name(value)} with int")
      }
  }
}

///|
fn plan_zero_span() -> @syntax.Span {
  {
    start: @syntax.Position::{ offset: 0, line: 1, column: 1, },
    end: @syntax.Position::{ offset: 0, line: 1, column: 1, },
  }
}

///|
fn Evaluator::project_value_path(
  self : Evaluator,
  value : Value,
  path : Array[PlanPathSeg],
) -> Value {
  let mut cur = value
  let span = plan_zero_span()
  for seg in path {
    match cur {
      Bottom(_) => return cur
      _ => ()
    }
    cur = self.resolve_for_op(cur)
    match seg {
      PlanPathField(key) =>
        cur = self.select_from_value(
          cur,
          @syntax.SelectorLabel::Ident(key.name, key.kind),
          span,
        )
      PlanPathIndex(idx) => cur = project_value_index_value(cur, idx)
      PlanPathDynamic(key_plan) =>
        match self.materialize_plan_outcome(key_plan) {
          PlanPending =>
            return bottom_err(Incomplete, "index key is not resolved")
          PlanReady(key_value, _) =>
            match self.resolve_for_op(key_value) {
              Bottom(errs) => return Bottom(errs)
              String(field_name) =>
                cur = self.select_from_value(
                  cur,
                  @syntax.SelectorLabel::Ident(field_name, Regular),
                  span,
                )
              Int(big) =>
                match bigint_to_nonneg_int(big, 2147483647) {
                  Some(idx) => cur = project_value_index_value(cur, idx)
                  None =>
                    return bottom_err(InvalidOp, "list index out of bounds")
                }
              key_other =>
                if !is_concrete_value(key_other) {
                  return bottom_err(Incomplete, "index key is not concrete")
                } else {
                  return bottom_err(
                    InvalidOp,
                    "index key must be string or int",
                  )
                }
            }
        }
    }
  }
  cur
}

///|
fn Evaluator::plan_is_list_like(
  self : Evaluator,
  plan_id : Int32,
) -> Result[Bool, Value] {
  let max_depth = self.budget.limits().max_depth
  let work : Array[(Int32, Int32)] = [(plan_id, 0)]
  let seen : Map[Int32, Bool] = Map([])
  while work.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let (pid, depth) = work.pop().unwrap()
    if depth > max_depth {
      return Err(
        bottom_err(
          ResourceLimit,
          LimitError::MaxDepthExceeded(depth, max_depth).message(),
        ),
      )
    }
    if seen.contains(pid) {
      continue
    }
    seen.set(pid, true)
    let cur = self.plan_unwrap_bindings(pid)
    match self.plan_nodes[cur] {
      PList(_) | PConflict(_) => ()
      PClosed(inner, _) => work.push((inner, depth + 1))
      PConjunction(ids) =>
        if ids.is_empty() {
          return Ok(false)
        } else {
          for id in ids {
            work.push((id, depth + 1))
          }
        }
      _ => return Ok(false)
    }
  }
  Ok(true)
}

///|
fn Evaluator::plan_projection_supported(
  self : Evaluator,
  plan_id : Int32,
) -> Result[Bool, Value] {
  let cur = self.plan_unwrap_bindings(plan_id)
  match self.plan_nodes[cur] {
    PProjection(target, path) =>
      if path.is_empty() {
        Ok(false)
      } else {
        match path[0] {
          PlanPathField(_) => self.plan_is_struct_like(target)
          PlanPathIndex(_) => self.plan_is_list_like(target)
          PlanPathDynamic(_) =>
            match self.plan_is_struct_like(target) {
              Err(v) => Err(v)
              Ok(true) => Ok(true)
              Ok(false) => self.plan_is_list_like(target)
            }
        }
      }
    _ => Ok(false)
  }
}

///|
fn Evaluator::materialize_projection(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
) -> PlanOutcome {
  match self.resolve_projection(target, path) {
    ProjectionSlot(prep, si) => self.force_prepared_slot(prep, si)
    ProjectionTerms(pid) => self.materialize_plan_outcome(pid)
    ProjectionAbsent =>
      PlanReady(
        Bottom([CueError::new(UndefinedRef, "projected field not found")]),
        self.new_scope(None),
      )
    ProjectionPending => PlanPending
    ProjectionFailed(v) => PlanReady(v, self.new_scope(None))
    ProjectionUnsupported =>
      match self.materialize_plan_outcome(target) {
        PlanPending => PlanPending
        PlanReady(v, _) =>
          PlanReady(self.project_value_path(v, path), self.new_scope(None))
      }
  }
}

///|
fn Evaluator::normalize_meet_inner(
  self : Evaluator,
  terms : Array[Int32],
) -> Result[Int32, Value] {
  if terms.is_empty() {
    return Ok(-1)
  }
  let raw_flat : Array[Int32] = []
  match self.flatten_plan_conjunction_ids(terms, raw_flat) {
    Err(v) => return Err(v)
    Ok(_) => ()
  }
  if raw_flat.length() == 1 {
    return Ok(raw_flat[0])
  }
  // Only the language-neutral top value `_` (Ptop) is eliminated from a
  // conjunction; opaque expressions, conflicts, closures and limit failures
  // remain contributors.
  let flat : Array[Int32] = []
  let mut top_id = -1
  for id in raw_flat {
    match self.plan_nodes[id] {
      PTop => if top_id < 0 { top_id = id }
      _ => flat.push(id)
    }
  }
  if flat.is_empty() {
    return Ok(top_id)
  }
  if flat.length() == 1 {
    return Ok(flat[0])
  }
  let mut has_projection = false
  for id in flat {
    match self.plan_nodes[id] {
      PProjection(_, _) => has_projection = true
      _ => ()
    }
  }
  if has_projection {
    let expanded : Array[Int32] = []
    let mut changed = false
    for id in flat {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      match self.plan_nodes[id] {
        PProjection(target, path) =>
          match self.resolve_projection(target, path) {
            ProjectionTerms(pid) => {
              expanded.push(pid)
              changed = true
            }
            ProjectionSlot(prep, si) =>
              match self.projection_slot_term(prep, si) {
                ProjectionTerms(pid) => {
                  expanded.push(pid)
                  changed = true
                }
                ProjectionAbsent => {
                  match
                    self.alloc_plan(
                      PConflict([
                        CueError::new(UndefinedRef, "projected field not found"),
                      ]),
                    ) {
                    Err(v) => return Err(v)
                    Ok(cid) => expanded.push(cid)
                  }
                  changed = true
                }
                ProjectionFailed(v) => {
                  let errs = plan_failure_errors(v)
                  if has_resource_limit_error(errs) {
                    return Err(Bottom(errs))
                  }
                  match self.alloc_plan(PConflict(errs)) {
                    Err(e) => return Err(e)
                    Ok(cid) => expanded.push(cid)
                  }
                  changed = true
                }
                ProjectionPending | ProjectionUnsupported => expanded.push(id)
                ProjectionSlot(_, _) => expanded.push(id)
              }
            ProjectionAbsent => {
              match
                self.alloc_plan(
                  PConflict([
                    CueError::new(UndefinedRef, "projected field not found"),
                  ]),
                ) {
                Err(v) => return Err(v)
                Ok(cid) => expanded.push(cid)
              }
              changed = true
            }
            ProjectionFailed(v) => {
              let errs = plan_failure_errors(v)
              if has_resource_limit_error(errs) {
                return Err(Bottom(errs))
              }
              match self.alloc_plan(PConflict(errs)) {
                Err(e) => return Err(e)
                Ok(cid) => expanded.push(cid)
              }
              changed = true
            }
            ProjectionPending | ProjectionUnsupported => expanded.push(id)
          }
        _ => expanded.push(id)
      }
    }
    if changed {
      return self.normalize_meet(expanded)
    }
  }
  let conflicts : Array[CueError] = []
  let lists : Array[Int32] = []
  let others : Array[Int32] = []
  for id in flat {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match self.plan_nodes[id] {
      PConflict(errs) =>
        for err in errs {
          conflicts.push(err)
        }
      PList(_) => lists.push(id)
      _ => others.push(id)
    }
  }
  if !conflicts.is_empty() {
    return self.alloc_plan(PConflict(dedup_sorted_errors(conflicts)))
  }
  if lists.is_empty() {
    return self.alloc_conjunction(flat)
  }
  // Inspect all fixed-list contributors together before combining any position.
  let mut expected = -1
  let length_conflicts : Array[CueError] = []
  for lid in lists {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match self.plan_nodes[lid] {
      PList(xs) =>
        if expected < 0 {
          expected = xs.length()
        } else if xs.length() != expected {
          let lo = if expected < xs.length() { expected } else { xs.length() }
          let hi = if expected > xs.length() { expected } else { xs.length() }
          length_conflicts.push(
            CueError::new(
              ValueConflict,
              "incompatible list lengths: \{lo} and \{hi}",
            ),
          )
        }
      _ => ()
    }
  }
  if !length_conflicts.is_empty() {
    return self.alloc_plan(PConflict(dedup_sorted_errors(length_conflicts)))
  }
  let element_ids : Array[Int32] = []
  for pos in 0..<expected {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let pos_terms : Array[Int32] = []
    for lid in lists {
      match self.plan_nodes[lid] {
        PList(xs) => pos_terms.push(xs[pos])
        _ => ()
      }
    }
    let elem_id = match self.normalize_meet(pos_terms) {
      Err(v) => return Err(v)
      Ok(id) => id
    }
    element_ids.push(elem_id)
  }
  let list_pid = match self.alloc_plan(PList(element_ids)) {
    Err(v) => return Err(v)
    Ok(id) => id
  }
  if others.is_empty() {
    return Ok(list_pid)
  }
  let combined : Array[Int32] = [list_pid]
  for id in others {
    combined.push(id)
  }
  self.alloc_conjunction(combined)
}

///|
fn Evaluator::normalize_meet(
  self : Evaluator,
  terms : Array[Int32],
) -> Result[Int32, Value] {
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = self.normalize_meet_inner(terms)
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::plan_or_expr(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  cache : Map[String, Int32],
) -> Result[Int32, Value] {
  match self.plan_term_for_expr_inner(scope, expr, [], cache) {
    Err(v) => Err(v)
    Ok(Some(id)) => Ok(id)
    Ok(None) => self.alloc_plan(PExpr(scope, expr))
  }
}

///|
fn Evaluator::plan_is_struct_like(
  self : Evaluator,
  plan_id : Int32,
) -> Result[Bool, Value] {
  let total = self.plan_nodes.length()
  while self.plan_node_class.length() < total {
    self.plan_node_class.push(0)
  }
  let cached = self.plan_node_class[plan_id]
  if cached == 1 {
    return Ok(false)
  }
  if cached == 2 {
    return Ok(true)
  }
  if cached == 3 {
    return Err(bottom_err(ResourceLimit, "cyclic plan node graph"))
  }
  let max_depth = self.budget.limits().max_depth
  let stack_nodes : Array[Int32] = [plan_id]
  let stack_next : Array[Int32] = [0]
  let touched : Array[Int32] = [plan_id]
  self.plan_node_class[plan_id] = 3
  let mut failure : Value? = None
  while stack_nodes.length() > 0 && failure is None {
    match self.budget.consume_step() {
      Err(e) => {
        failure = Some(bottom_err(ResourceLimit, e.message()))
        break
      }
      Ok(_) => ()
    }
    if stack_nodes.length() > max_depth {
      failure = Some(
        bottom_err(
          ResourceLimit,
          LimitError::MaxDepthExceeded(stack_nodes.length(), max_depth).message(),
        ),
      )
      break
    }
    let top = stack_nodes.length() - 1
    let cur = stack_nodes[top]
    match self.plan_nodes[cur] {
      PStruct(_) => {
        self.plan_node_class[cur] = 2
        ignore(stack_nodes.pop())
        ignore(stack_next.pop())
      }
      PList(_)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_)
      | PProjection(_, _) => {
        self.plan_node_class[cur] = 1
        ignore(stack_nodes.pop())
        ignore(stack_next.pop())
      }
      PClosed(inner, _) | PBinding(inner, _) =>
        if stack_next[top] == 0 {
          stack_next[top] = 1
          let c = self.plan_node_class[inner]
          if c == 3 {
            failure = Some(bottom_err(ResourceLimit, "cyclic plan node graph"))
          } else if c == 0 {
            self.plan_node_class[inner] = 3
            touched.push(inner)
            stack_nodes.push(inner)
            stack_next.push(0)
          }
        } else {
          let c = self.plan_node_class[inner]
          if c == 3 {
            failure = Some(bottom_err(ResourceLimit, "cyclic plan node graph"))
          } else if c == 2 {
            self.plan_node_class[cur] = 2
            ignore(stack_nodes.pop())
            ignore(stack_next.pop())
          } else {
            self.plan_node_class[cur] = 1
            ignore(stack_nodes.pop())
            ignore(stack_next.pop())
          }
        }
      PConjunction(ids) => {
        let idx = stack_next[top]
        if idx < ids.length() {
          let child = ids[idx]
          let c = self.plan_node_class[child]
          if c == 3 {
            failure = Some(bottom_err(ResourceLimit, "cyclic plan node graph"))
          } else if c == 1 {
            self.plan_node_class[cur] = 1
            ignore(stack_nodes.pop())
            ignore(stack_next.pop())
          } else if c == 0 {
            self.plan_node_class[child] = 3
            touched.push(child)
            stack_nodes.push(child)
            stack_next.push(0)
          } else {
            stack_next[top] = idx + 1
          }
        } else {
          self.plan_node_class[cur] = 2
          ignore(stack_nodes.pop())
          ignore(stack_next.pop())
        }
      }
    }
  }
  match failure {
    Some(v) => {
      for id in touched {
        if self.plan_node_class[id] == 3 {
          self.plan_node_class[id] = 0
        }
      }
      Err(v)
    }
    None => Ok(self.plan_node_class[plan_id] == 2)
  }
}

///|
fn Evaluator::close_plan(
  self : Evaluator,
  plan_id : Int32,
) -> Result[Int32, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Int32, Value] = match self.plan_nodes[plan_id] {
    PList(elems) => {
      let next_elems : Array[Int32] = []
      let mut changed = false
      let mut err_opt : Value? = None
      for elem in elems {
        match self.close_plan(elem) {
          Err(v) => {
            err_opt = Some(v)
            break
          }
          Ok(id) => {
            if id != elem {
              changed = true
            }
            next_elems.push(id)
          }
        }
      }
      match err_opt {
        Some(v) => Err(v)
        None =>
          if changed {
            self.alloc_plan(PList(next_elems))
          } else {
            Ok(plan_id)
          }
      }
    }
    PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PClosed(_, _)
    | PConflict(_)
    | PProjection(_, _) => Ok(plan_id)
    PBinding(inner, _) => self.close_plan(inner)
    PConjunction(ids) =>
      match self.plan_is_struct_like(plan_id) {
        Err(v) => Err(v)
        Ok(true) =>
          match self.plan_regular_names(plan_id) {
            Ok(ns) => self.alloc_closed(plan_id, ns)
            Err(v) => Err(v)
          }
        Ok(false) => {
          let next_ids : Array[Int32] = []
          let mut changed = false
          let mut err_opt : Value? = None
          for id in ids {
            match self.close_plan(id) {
              Err(v) => {
                err_opt = Some(v)
                break
              }
              Ok(nid) => {
                if nid != id {
                  changed = true
                }
                next_ids.push(nid)
              }
            }
          }
          match err_opt {
            Some(v) => Err(v)
            None =>
              if changed {
                self.alloc_conjunction(next_ids)
              } else {
                Ok(plan_id)
              }
          }
        }
      }
    _ =>
      match self.plan_is_struct_like(plan_id) {
        Err(v) => Err(v)
        Ok(true) =>
          match self.plan_regular_names(plan_id) {
            Ok(ns) => self.alloc_closed(plan_id, ns)
            Err(v) => Err(v)
          }
        Ok(false) => Ok(plan_id)
      }
  }
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::plan_list_elem_ids(
  self : Evaluator,
  plan_id : Int32,
) -> Array[Int32]? {
  match self.plan_nodes[plan_id] {
    PList(ids) => Some(ids)
    PClosed(inner, _) | PBinding(inner, _) => self.plan_list_elem_ids(inner)
    _ => None
  }
}

///|
fn Evaluator::materialize_plan_list(
  self : Evaluator,
  elem_ids : Array[Int32],
) -> PlanOutcome {
  let values : Array[Value] = []
  let errs : Array[CueError] = []
  for i, eid in elem_ids {
    match self.budget.check_output_bytes(values.length() + 1) {
      Err(e) =>
        return PlanReady(
          bottom_err(ResourceLimit, e.message()),
          self.new_scope(None),
        )
      Ok(_) => ()
    }
    match self.materialize_plan_outcome(eid) {
      PlanPending => return PlanPending
      PlanReady(v, _) => {
        match v {
          Bottom(verrs) => {
            if has_resource_limit_error(verrs) {
              return PlanReady(Bottom(verrs), self.new_scope(None))
            }
            let seg = i.to_string()
            for err in verrs {
              errs.push(err.with_prefix(seg))
            }
          }
          _ => ()
        }
        values.push(v)
      }
    }
  }
  if !errs.is_empty() {
    return PlanReady(Bottom(dedup_sorted_errors(errs)), self.new_scope(None))
  }
  PlanReady(List({ elems: values, tail: None, }), self.new_scope(None))
}

///|
fn Evaluator::resolve_direct_ident_step(
  self : Evaluator,
  scope : Scope,
  name : String,
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  visited : Map[String, Bool],
) -> Result[PlanDirectStep, Value] {
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if !plan_scope_ids.contains(sc.id) {
      return Ok(PNone)
    }
    for ab in sc.aliases {
      if ab.name == name {
        let vkey = "A:\{sc.id}:\{name}"
        if visited.contains(vkey) {
          return Ok(PNone)
        }
        visited.set(vkey, true)
        match ab.target {
          FieldAlias(_field_scope, tkind, tname) =>
            if tkind == Regular {
              let field_key = field_key_cache_key(
                FieldKey::new(Regular, tname, 0),
              )
              match slot_index.get(field_key) {
                Some(si) => return Ok(PSlot(si))
                None => return Ok(PNone)
              }
            } else {
              return Ok(PNone)
            }
          ExprAlias(target_scope, texpr) =>
            return Ok(PJump(target_scope, texpr))
          _ => return Ok(PNone)
        }
      }
    }
    for lb in sc.lets {
      if lb.name == name {
        let vkey = "L:\{sc.id}:\{name}"
        if visited.contains(vkey) {
          return Ok(PNone)
        }
        visited.set(vkey, true)
        return Ok(PJump(lb.decl_scope, lb.expr))
      }
    }
    if scope_has_lexical_field(sc, Regular, name) {
      let key = field_key_cache_key(FieldKey::new(Regular, name, 0))
      match slot_index.get(key) {
        Some(si) => return Ok(PSlot(si))
        None => return Ok(PNone)
      }
    }
    if find_scope_import(sc, name) is Some(_) {
      return Ok(PNone)
    }
    cur = sc.parent
  }
  Ok(PNone)
}

///|
fn Evaluator::resolve_direct_ident_expr(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
) -> Result[Int32?, Value] {
  let visited : Map[String, Bool] = Map([])
  let max_depth = self.budget.limits().max_depth
  let mut depth = 0
  let mut cur_scope = scope
  let mut cur_expr = expr
  for ;; {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    depth += 1
    if depth > max_depth {
      return Err(
        bottom_err(
          ResourceLimit,
          LimitError::MaxDepthExceeded(depth, max_depth).message(),
        ),
      )
    }
    match unwrap_plan_parens(cur_expr) {
      Ident(name, kind, _) => {
        if kind != Regular {
          return Ok(None)
        }
        match
          self.resolve_direct_ident_step(
            cur_scope, name, slot_index, plan_scope_ids, visited,
          ) {
          Err(v) => return Err(v)
          Ok(PSlot(si)) => return Ok(Some(si))
          Ok(PNone) => return Ok(None)
          Ok(PJump(next_scope, next_expr)) => {
            cur_scope = next_scope
            cur_expr = next_expr
          }
        }
      }
      _ => return Ok(None)
    }
  }
}

///|
fn Evaluator::combine_constraint_plans(
  self : Evaluator,
  ids : Array[Int32],
) -> Result[Int32, Value] {
  if ids.is_empty() {
    return Ok(-1)
  }
  self.combine_plan_ids(ids)
}

///|
fn Evaluator::flatten_plan_and_operands(
  self : Evaluator,
  expr : @syntax.Expr,
  out : Array[@syntax.Expr],
) -> Result[Unit, Value] {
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
      _ => out.push(cur)
    }
  }
  Ok(())
}

///|
priv struct PlanDepWork {
  scope : Scope
  expr : @syntax.Expr
  shadow : Array[String]
}

///|
fn plan_shadow_has(shadow : Array[String], name : String) -> Bool {
  for candidate in shadow {
    if candidate == name {
      return true
    }
  }
  false
}

///|
/// Collects field-slot dependencies of an entry expression, following lexical
/// lets/aliases inside the current plan scopes. Every visited AST node and
/// scope step is charged to the evaluator budget.
fn Evaluator::collect_plan_dep_slots(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  out : Map[Int32, Bool],
) -> Result[Unit, Value] {
  let stack : Array[PlanDepWork] = [{ scope, expr, shadow: [], }]
  let visited : Map[String, Bool] = Map([])
  while stack.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let item = stack.pop().unwrap()
    match item.expr {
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
            Expr(e) =>
              stack.push({ scope: item.scope, expr: e, shadow: item.shadow, })
          }
        }
      BytesInterp(parts, _) =>
        for part in parts {
          match part {
            BytesChunk(_) => ()
            Expr(e) =>
              stack.push({ scope: item.scope, expr: e, shadow: item.shadow, })
          }
        }
      Ident(name, kind, _) =>
        if kind == Regular && !plan_shadow_has(item.shadow, name) {
          let mut cur : Scope? = Some(item.scope)
          let mut done = false
          while cur is Some(sc) && !done {
            match self.budget.consume_step() {
              Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
              Ok(_) => ()
            }
            if !plan_scope_ids.contains(sc.id) {
              done = true
            } else {
              let mut bound = false
              for ab in sc.aliases {
                if ab.name == name {
                  bound = true
                  match ab.target {
                    FieldAlias(field_scope, tkind, tname) =>
                      if tkind == Regular &&
                        plan_scope_ids.contains(field_scope.id) {
                        let key = field_key_cache_key(
                          FieldKey::new(Regular, tname, 0),
                        )
                        match slot_index.get(key) {
                          Some(si) => out.set(si, true)
                          None => ()
                        }
                      }
                    ExprAlias(target_scope, texpr) => {
                      let vkey = "EA:\{sc.id}:\{name}"
                      if !visited.contains(vkey) {
                        visited.set(vkey, true)
                        stack.push({
                          scope: target_scope,
                          expr: texpr,
                          shadow: item.shadow,
                        })
                      }
                    }
                    SelfStructAlias(_) => ()
                    ValueAlias(_) => ()
                  }
                }
              }
              if !bound {
                for lb in sc.lets {
                  if lb.name == name {
                    bound = true
                    let vkey = "EL:\{sc.id}:\{name}"
                    if !visited.contains(vkey) {
                      visited.set(vkey, true)
                      stack.push({
                        scope: lb.decl_scope,
                        expr: lb.expr,
                        shadow: item.shadow,
                      })
                    }
                  }
                }
              }
              if !bound {
                if scope_has_lexical_field(sc, Regular, name) {
                  bound = true
                  let key = field_key_cache_key(FieldKey::new(Regular, name, 0))
                  match slot_index.get(key) {
                    Some(si) => out.set(si, true)
                    None => ()
                  }
                } else if find_scope_import(sc, name) is Some(_) {
                  bound = true
                }
              }
              if bound {
                done = true
              } else {
                cur = sc.parent
              }
            }
          }
        }
      Unary(_, inner, _) =>
        stack.push({ scope: item.scope, expr: inner, shadow: item.shadow, })
      Binary(_, left, right, _) => {
        stack.push({ scope: item.scope, expr: left, shadow: item.shadow, })
        stack.push({ scope: item.scope, expr: right, shadow: item.shadow, })
      }
      Struct(decls, _) => {
        let local_shadow = item.shadow.copy()
        for decl in decls {
          match self.budget.consume_step() {
            Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          match decl {
            Field(labels, value, attrs, span) => {
              let (first, _rhs) = desugar_chained_field(
                labels, value, attrs, span,
              )
              match first.label {
                Ident(name, Regular, _) => local_shadow.push(name)
                _ => ()
              }
              match first.alias_name {
                Some(alias_name) => local_shadow.push(alias_name)
                None => ()
              }
            }
            Let(name, _, _) => local_shadow.push(name)
            Embed(e, _, _) =>
              stack.push({ scope: item.scope, expr: e, shadow: local_shadow, })
            Comprehension(clauses, body, _) => {
              for clause in clauses {
                match clause {
                  For(_, _, source, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: source,
                      shadow: local_shadow,
                    })
                  If(cond, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: cond,
                      shadow: local_shadow,
                    })
                  Let(_, value, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: value,
                      shadow: local_shadow,
                    })
                }
              }
              for body_decl in body {
                match body_decl {
                  Field(_, value, _, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: value,
                      shadow: local_shadow,
                    })
                  Let(_, value, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: value,
                      shadow: local_shadow,
                    })
                  Embed(e, _, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: e,
                      shadow: local_shadow,
                    })
                  Ellipsis(_) | Attribute(_) | Comprehension(_, _, _) => ()
                }
              }
            }
            Ellipsis(_) | Attribute(_) => ()
          }
        }
        for decl in decls {
          match decl {
            Field(_, value, _, _) =>
              stack.push({
                scope: item.scope,
                expr: value,
                shadow: local_shadow,
              })
            Let(_, e, _) =>
              stack.push({ scope: item.scope, expr: e, shadow: local_shadow, })
            _ => ()
          }
        }
      }
      List(elems, tail, _, _) => {
        for elem in elems {
          match elem {
            Expr(e) =>
              stack.push({ scope: item.scope, expr: e, shadow: item.shadow, })
            Comprehension(clauses, body, _) => {
              for clause in clauses {
                match clause {
                  For(_, _, source, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: source,
                      shadow: item.shadow,
                    })
                  If(cond, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: cond,
                      shadow: item.shadow,
                    })
                  Let(_, value, _) =>
                    stack.push({
                      scope: item.scope,
                      expr: value,
                      shadow: item.shadow,
                    })
                }
              }
              stack.push({ scope: item.scope, expr: body, shadow: item.shadow, })
            }
          }
        }
        match tail {
          Some(t) =>
            stack.push({ scope: item.scope, expr: t, shadow: item.shadow, })
          None => ()
        }
      }
      Selector(target, _, _) =>
        stack.push({ scope: item.scope, expr: target, shadow: item.shadow, })
      Index(target, index, _) => {
        stack.push({ scope: item.scope, expr: target, shadow: item.shadow, })
        stack.push({ scope: item.scope, expr: index, shadow: item.shadow, })
      }
      Slice(target, low, high, _) => {
        stack.push({ scope: item.scope, expr: target, shadow: item.shadow, })
        match low {
          Some(e) =>
            stack.push({ scope: item.scope, expr: e, shadow: item.shadow, })
          None => ()
        }
        match high {
          Some(e) =>
            stack.push({ scope: item.scope, expr: e, shadow: item.shadow, })
          None => ()
        }
      }
      Call(callee, args, _) => {
        stack.push({ scope: item.scope, expr: callee, shadow: item.shadow, })
        for arg in args {
          stack.push({ scope: item.scope, expr: arg, shadow: item.shadow, })
        }
      }
      Paren(inner, _) =>
        stack.push({ scope: item.scope, expr: inner, shadow: item.shadow, })
      Alias(_, inner, _) =>
        stack.push({ scope: item.scope, expr: inner, shadow: item.shadow, })
    }
  }
  Ok(())
}

///|
fn Evaluator::build_plan_context(
  self : Evaluator,
  slot_groups : Array[FieldGroup],
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
) -> Result[Int32, Value] {
  let n = slot_groups.length()
  if n == 0 {
    return Ok(0)
  }
  // Split every entry into conjunction operands. Direct reference operands
  // become directed equality edges; all other operands stay as plan units.
  let slot_direct_targets : Array[Array[Int32]] = []
  let slot_pieces : Array[Array[(Scope, @syntax.Expr)]] = []
  let cache : Map[String, Int32] = Map([])
  for si in 0..<n {
    let g = slot_groups[si]
    let targets : Array[Int32] = []
    let pieces : Array[(Scope, @syntax.Expr)] = []
    for entry in g.entries {
      let operands : Array[@syntax.Expr] = []
      match self.flatten_plan_and_operands(entry.expr, operands) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      for operand in operands {
        let target = match
          self.resolve_direct_ident_expr(
            entry.scope,
            operand,
            slot_index,
            plan_scope_ids,
          ) {
          Err(v) => return Err(v)
          Ok(t) => t
        }
        match target {
          Some(ti) => targets.push(ti)
          None => pieces.push((entry.scope, operand))
        }
      }
    }
    slot_direct_targets.push(targets)
    slot_pieces.push(pieces)
  }
  // Pure-value struct slots need neither a dependency graph nor SCC work; slots
  // are evaluated independently by the instance force loop. This keeps the
  // budget identical to the legacy direct evaluation for simple schemas.
  let mut any_direct = false
  for targets in slot_direct_targets {
    if !targets.is_empty() {
      any_direct = true
    }
  }
  let mut all_struct_pieces = true
  for pieces in slot_pieces {
    for piece in pieces {
      let (_scope, operand) = piece
      match unwrap_plan_parens(operand) {
        Struct(_, _) => ()
        _ => all_struct_pieces = false
      }
    }
  }
  if !any_direct && all_struct_pieces {
    return Ok(0)
  }
  // Directed direct-reference graph, deduplicated per edge.
  let adj : Array[Array[Int32]] = []
  let radj : Array[Array[Int32]] = []
  for _ in 0..<n {
    adj.push([])
    radj.push([])
  }
  let seen_direct : Map[String, Bool] = Map([])
  for s in 0..<n {
    for t in slot_direct_targets[s] {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let key = "\{s}:\{t}"
      if !seen_direct.contains(key) {
        seen_direct.set(key, true)
        adj[s].push(t)
        radj[t].push(s)
      }
    }
  }
  // Direct-reference SCCs (Kosaraju, iterative).
  let visited : Array[Bool] = []
  let uf_parent : Array[Int32] = []
  for i in 0..<n {
    visited.push(false)
    uf_parent.push(i)
  }
  let order : Array[Int32] = []
  for start in 0..<n {
    if visited[start] {
      continue
    }
    visited[start] = true
    let st_nodes : Array[Int32] = [start]
    let st_idx : Array[Int32] = [0]
    while st_nodes.length() > 0 {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let top = st_nodes.length() - 1
      let u = st_nodes[top]
      let idx = st_idx[top]
      if idx < adj[u].length() {
        st_idx[top] = idx + 1
        let v = adj[u][idx]
        if !visited[v] {
          visited[v] = true
          st_nodes.push(v)
          st_idx.push(0)
        }
      } else {
        ignore(st_nodes.pop())
        ignore(st_idx.pop())
        order.push(u)
      }
    }
  }
  let comp_assign : Array[Int32] = []
  for _ in 0..<n {
    comp_assign.push(-1)
  }
  let mut next_cid = 0
  let mut oi = order.length()
  while oi > 0 {
    oi -= 1
    let start = order[oi]
    if comp_assign[start] >= 0 {
      continue
    }
    let cid = next_cid
    next_cid += 1
    let stack : Array[Int32] = [start]
    comp_assign[start] = cid
    while stack.length() > 0 {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let u = stack.pop().unwrap()
      plan_uf_union(uf_parent, start, u)
      for v in radj[u] {
        if comp_assign[v] < 0 {
          comp_assign[v] = cid
          stack.push(v)
        }
      }
    }
  }
  let comp_root : Array[Int32] = []
  let comp_members : Array[Array[Int32]] = []
  for _ in 0..<n {
    comp_members.push([])
  }
  for si in 0..<n {
    let root = plan_uf_find(uf_parent, si)
    comp_root.push(root)
    comp_members[root].push(si)
  }
  // Direct dependency components (copying constraints into the referrer only).
  let direct_dep_roots : Array[Array[Int32]] = []
  for _ in 0..<n {
    direct_dep_roots.push([])
  }
  let seen_dep : Map[String, Bool] = Map([])
  for s in 0..<n {
    let root = comp_root[s]
    for t in slot_direct_targets[s] {
      let tr = comp_root[t]
      if tr != root {
        let key = "\{root}:\{tr}"
        if !seen_dep.contains(key) {
          seen_dep.set(key, true)
          direct_dep_roots[root].push(tr)
        }
      }
    }
  }
  // Complete expression dependency graph: direct edges plus every field slot
  // referenced by each non-direct unit's expression.
  let full_adj : Array[Array[Int32]] = []
  for _ in 0..<n {
    full_adj.push([])
  }
  let full_edge_seen : Map[String, Bool] = Map([])
  for root in 0..<n {
    if comp_members[root].is_empty() {
      continue
    }
    for dep in direct_dep_roots[root] {
      let key = "\{root}:\{dep}"
      if !full_edge_seen.contains(key) {
        full_edge_seen.set(key, true)
        full_adj[root].push(dep)
      }
    }
    if comp_members[root].length() > 1 {
      let key = "\{root}:\{root}"
      if !full_edge_seen.contains(key) {
        full_edge_seen.set(key, true)
        full_adj[root].push(root)
      }
    }
  }
  let own_units : Array[Array[PlanConstraintUnit]] = []
  for _ in 0..<n {
    own_units.push([])
  }
  for m in 0..<n {
    let root = comp_root[m]
    for piece in slot_pieces[m] {
      let (pscope, pexpr) = piece
      let raw_pid = match self.plan_or_expr(pscope, pexpr, cache) {
        Err(v) => return Err(v)
        Ok(id) => id
      }
      let pid = if pscope.close_field_values {
        match self.plan_nodes[raw_pid] {
          PExpr(scope, expr) =>
            match self.alloc_plan(PExprClose(scope, expr)) {
              Err(v) => return Err(v)
              Ok(id) => id
            }
          _ =>
            match self.close_plan(raw_pid) {
              Err(v) => return Err(v)
              Ok(id) => id
            }
        }
      } else {
        raw_pid
      }
      let skip_deps = match unwrap_plan_parens(pexpr) {
        Struct(_, _) | List(_, _, _, _) => true
        _ => false
      }
      let dep_slots : Map[Int32, Bool] = Map([])
      if !skip_deps {
        match
          self.collect_plan_dep_slots(
            pscope, pexpr, slot_index, plan_scope_ids, dep_slots,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
      let deps_roots_map : Map[Int32, Bool] = Map([])
      let deps_roots : Array[Int32] = []
      for sl in dep_slots.keys() {
        let dr = comp_root[sl]
        if !deps_roots_map.contains(dr) {
          deps_roots_map.set(dr, true)
          deps_roots.push(dr)
          let key = "\{root}:\{dr}"
          if !full_edge_seen.contains(key) {
            full_edge_seen.set(key, true)
            full_adj[root].push(dr)
            match self.budget.consume_step() {
              Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
              Ok(_) => ()
            }
          }
        }
      }
      own_units[root].push({ plan: pid, deps: deps_roots, })
    }
  }
  // SCCs and topological order of the complete dependency graph.
  let full_radj : Array[Array[Int32]] = []
  for _ in 0..<n {
    full_radj.push([])
  }
  for u in 0..<n {
    if comp_members[u].is_empty() {
      continue
    }
    for v in full_adj[u] {
      full_radj[v].push(u)
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
    }
  }
  let f_visited : Array[Bool] = []
  for _ in 0..<n {
    f_visited.push(false)
  }
  let f_order : Array[Int32] = []
  for start in 0..<n {
    if comp_members[start].is_empty() || f_visited[start] {
      continue
    }
    f_visited[start] = true
    let st_nodes : Array[Int32] = [start]
    let st_idx : Array[Int32] = [0]
    while st_nodes.length() > 0 {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let top = st_nodes.length() - 1
      let u = st_nodes[top]
      let idx = st_idx[top]
      if idx < full_adj[u].length() {
        st_idx[top] = idx + 1
        let v = full_adj[u][idx]
        if !f_visited[v] {
          f_visited[v] = true
          st_nodes.push(v)
          st_idx.push(0)
        }
      } else {
        ignore(st_nodes.pop())
        ignore(st_idx.pop())
        f_order.push(u)
      }
    }
  }
  let raw_assign : Array[Int32] = []
  for _ in 0..<n {
    raw_assign.push(-1)
  }
  let mut raw_count = 0
  let mut fi = f_order.length()
  while fi > 0 {
    fi -= 1
    let start = f_order[fi]
    if raw_assign[start] >= 0 {
      continue
    }
    let cid = raw_count
    raw_count += 1
    let stack : Array[Int32] = [start]
    raw_assign[start] = cid
    while stack.length() > 0 {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let u = stack.pop().unwrap()
      for v in full_radj[u] {
        if raw_assign[v] < 0 {
          raw_assign[v] = cid
          stack.push(v)
        }
      }
    }
  }
  let raw_members : Array[Array[Int32]] = []
  for _ in 0..<raw_count {
    raw_members.push([])
  }
  for root in 0..<n {
    if !comp_members[root].is_empty() {
      raw_members[raw_assign[root]].push(root)
    }
  }
  let raw_deps : Array[Array[Int32]] = []
  let raw_dependents : Array[Array[Int32]] = []
  let raw_pending : Array[Int32] = []
  for _ in 0..<raw_count {
    raw_deps.push([])
    raw_dependents.push([])
    raw_pending.push(0)
  }
  let seen_scc_edge : Map[String, Bool] = Map([])
  for u in 0..<n {
    if comp_members[u].is_empty() {
      continue
    }
    let cu = raw_assign[u]
    for v in full_adj[u] {
      let cv = raw_assign[v]
      if cu != cv {
        let key = "\{cu}:\{cv}"
        if !seen_scc_edge.contains(key) {
          seen_scc_edge.set(key, true)
          raw_deps[cu].push(cv)
          raw_dependents[cv].push(cu)
          raw_pending[cu] += 1
          match self.budget.consume_step() {
            Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
            Ok(_) => ()
          }
        }
      }
    }
  }
  let raw_queue : Array[Int32] = []
  for rid in 0..<raw_count {
    if raw_pending[rid] == 0 {
      raw_queue.push(rid)
    }
  }
  let raw_order : Array[Int32] = []
  let mut rqi = 0
  while rqi < raw_queue.length() {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let rid = raw_queue[rqi]
    rqi += 1
    raw_order.push(rid)
    for dep_node in raw_dependents[rid] {
      raw_pending[dep_node] -= 1
      if raw_pending[dep_node] == 0 {
        raw_queue.push(dep_node)
      }
    }
  }
  let raw_to_ord : Array[Int32] = []
  for _ in 0..<raw_count {
    raw_to_ord.push(-1)
  }
  let scc_roots : Array[Array[Int32]] = []
  let scc_cyclic : Array[Bool] = []
  for oi2, rid in raw_order {
    raw_to_ord[rid] = oi2
    let members = raw_members[rid]
    let mut cyclic = members.length() > 1
    if !cyclic && members.length() == 1 {
      let only = members[0]
      for v in full_adj[only] {
        if v == only {
          cyclic = true
        }
      }
    }
    scc_roots.push(members)
    scc_cyclic.push(cyclic)
  }
  let scc_of_root : Array[Int32] = []
  for _ in 0..<n {
    scc_of_root.push(-1)
  }
  for root in 0..<n {
    if !comp_members[root].is_empty() {
      let ord = raw_to_ord[raw_assign[root]]
      scc_of_root[root] = ord
    }
  }
  // Flatten copied direct-reference constraint units in direct-graph topo order.
  let d_pending : Array[Int32] = []
  let d_dependents : Array[Array[Int32]] = []
  for _ in 0..<n {
    d_pending.push(0)
    d_dependents.push([])
  }
  for root in 0..<n {
    if comp_members[root].is_empty() {
      continue
    }
    d_pending[root] = direct_dep_roots[root].length()
    for dep in direct_dep_roots[root] {
      d_dependents[dep].push(root)
    }
  }
  let d_queue : Array[Int32] = []
  for root in 0..<n {
    if !comp_members[root].is_empty() && d_pending[root] == 0 {
      d_queue.push(root)
    }
  }
  let comp_units : Array[Array[PlanConstraintUnit]] = []
  let comp_plan : Array[Int32] = []
  for _ in 0..<n {
    comp_units.push([])
    comp_plan.push(-1)
  }
  // Definitions close their slot value; compute this once per component root.
  let root_close : Array[Bool] = []
  for _ in 0..<n {
    root_close.push(false)
  }
  for si in 0..<n {
    let g = slot_groups[si]
    if g.kind == Def || g.kind == HiddenDef {
      root_close[comp_root[si]] = true
    }
  }
  let mut dqi = 0
  while dqi < d_queue.length() {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let root = d_queue[dqi]
    dqi += 1
    let units : Array[PlanConstraintUnit] = []
    for unit in own_units[root] {
      units.push(unit)
    }
    for dep in direct_dep_roots[root] {
      for unit in comp_units[dep] {
        units.push(unit)
      }
    }
    comp_units[root] = units
    let ids : Array[Int32] = []
    for unit in units {
      ids.push(unit.plan)
    }
    let pid = match self.combine_constraint_plans(ids) {
      Err(v) => return Err(v)
      Ok(id) => id
    }
    let pid = if pid >= 0 && root_close[root] {
      match self.close_plan(pid) {
        Err(v) => return Err(v)
        Ok(id) => id
      }
    } else {
      pid
    }
    comp_plan[root] = pid
    for dep_node in d_dependents[root] {
      d_pending[dep_node] -= 1
      if d_pending[dep_node] == 0 {
        d_queue.push(dep_node)
      }
    }
  }
  let root_has_direct : Array[Bool] = []
  for _ in 0..<n {
    root_has_direct.push(false)
  }
  for s in 0..<n {
    if !slot_direct_targets[s].is_empty() {
      root_has_direct[comp_root[s]] = true
    }
  }
  let intercept_slots : Array[Bool] = []
  let comp_status : Array[Int32] = []
  let comp_val : Array[Value] = []
  let comp_provisional : Array[Value] = []
  let comp_provisional_ready : Array[Bool] = []
  for si in 0..<n {
    let root = comp_root[si]
    let scc = scc_of_root[root]
    let needs_plan = root_has_direct[root] ||
      direct_dep_roots[root].length() > 0 ||
      (scc >= 0 && scc_cyclic[scc])
    intercept_slots.push(needs_plan)
    comp_status.push(0)
    comp_val.push(Top)
    comp_provisional.push(Top)
    comp_provisional_ready.push(false)
  }
  let scc_status : Array[Int32] = []
  for _ in 0..<scc_roots.length() {
    scc_status.push(0)
  }
  let ctx_id = self.plan_contexts.length() + 1
  self.plan_contexts.push({
    groups: slot_groups,
    intercept_slots,
    comp_root,
    comp_members,
    comp_units,
    comp_plan,
    scc_of_root,
    scc_roots,
    scc_cyclic,
    scc_status,
    comp_status,
    comp_val,
    comp_provisional,
    comp_provisional_ready,
  })
  for si in 0..<n {
    let g = slot_groups[si]
    g.plan_ctx_id = ctx_id
    g.plan_slot_idx = si
  }
  Ok(ctx_id)
}

///|
fn Evaluator::plan_finalize_component(
  self : Evaluator,
  ctx_id : Int32,
  root : Int32,
  v : Value,
) -> Unit {
  let ctx = self.plan_contexts[ctx_id - 1]
  ctx.comp_status[root] = 2
  ctx.comp_val[root] = v
  ctx.comp_provisional_ready[root] = false
  ctx.comp_provisional[root] = Top
  for m in ctx.comp_members[root] {
    ctx.groups[m].state = Evaluated(v, None)
  }
}

///|
fn Evaluator::plan_attempt_component(
  self : Evaluator,
  ctx_id : Int32,
  root : Int32,
  ref_span : @syntax.Span?,
) -> Bool {
  let _ = ref_span
  let ctx = self.plan_contexts[ctx_id - 1]
  if ctx.comp_status[root] == 2 {
    return true
  }
  let seeded = if ctx.comp_provisional_ready[root] {
    ctx.comp_provisional[root]
  } else {
    Top
  }
  ctx.comp_status[root] = 1
  let frame : PlanSupportFrame = { ctx_id, root, value: [seeded], }
  self.plan_support_stack.push(frame)
  let pid = ctx.comp_plan[root]
  let outcome = if pid >= 0 {
    self.materialize_plan_outcome(pid)
  } else {
    PlanReady(Top, self.new_scope(None))
  }
  ignore(self.plan_support_stack.pop())
  match outcome {
    PlanPending => {
      ctx.comp_status[root] = 0
      false
    }
    PlanReady(v, _) => {
      let resolved = if ctx.comp_provisional_ready[root] {
        self.unify_with_deferred(ctx.comp_provisional[root], v)
      } else {
        v
      }
      self.plan_finalize_component(ctx_id, root, resolved)
      true
    }
  }
}

///|
fn Evaluator::eval_plan_scc(
  self : Evaluator,
  ctx_id : Int32,
  scc_idx : Int32,
  ref_span : @syntax.Span?,
) -> Unit {
  let ctx = self.plan_contexts[ctx_id - 1]
  if ctx.scc_status[scc_idx] != 0 {
    return
  }
  ctx.scc_status[scc_idx] = 1
  let roots = ctx.scc_roots[scc_idx]
  if !ctx.scc_cyclic[scc_idx] {
    if roots.length() == 1 {
      let root = roots[0]
      if ctx.comp_status[root] != 2 &&
        !self.plan_attempt_component(ctx_id, root, ref_span) {
        let name = ctx.groups[ctx.comp_members[root][0]].name
        let err = bottom_err(
          CycleError,
          "cyclic reference involving `\{name}`",
          span?=ref_span,
        )
        self.plan_finalize_component(ctx_id, root, err)
      }
    }
    ctx.scc_status[scc_idx] = 2
    return
  }
  // Cyclic SCC: first evaluate each component's independent constraint units
  // (those that do not reference any component in this SCC) as provisional
  // support, then wake dependent units and check conflicts to a fixed point.
  for r in roots {
    ctx.comp_provisional_ready[r] = false
    ctx.comp_provisional[r] = Top
  }
  let in_scc : Map[Int32, Bool] = Map([])
  for r in roots {
    in_scc.set(r, true)
  }
  for r in roots {
    if ctx.comp_status[r] == 2 {
      continue
    }
    let ids : Array[Int32] = []
    for unit in ctx.comp_units[r] {
      let mut blocked = false
      for dep in unit.deps {
        if in_scc.contains(dep) {
          blocked = true
        }
      }
      if !blocked {
        ids.push(unit.plan)
      }
    }
    if !ids.is_empty() {
      let pid = match self.combine_constraint_plans(ids) {
        Err(v) => {
          for rr in roots {
            if ctx.comp_status[rr] != 2 {
              self.plan_finalize_component(ctx_id, rr, v)
            }
          }
          ctx.scc_status[scc_idx] = 2
          return
        }
        Ok(id) => id
      }
      if pid >= 0 {
        match self.materialize_plan_outcome(pid) {
          PlanPending => ()
          PlanReady(v, _) => {
            match v {
              Bottom(errs) if has_resource_limit_error(errs) => {
                for rr in roots {
                  if ctx.comp_status[rr] != 2 {
                    self.plan_finalize_component(ctx_id, rr, v)
                  }
                }
                ctx.scc_status[scc_idx] = 2
                return
              }
              _ => ()
            }
            if plan_provisional_support(v) {
              ctx.comp_provisional[r] = v
              ctx.comp_provisional_ready[r] = true
            }
          }
        }
      }
    }
  }
  let mut progress = true
  while progress {
    progress = false
    for r in roots {
      if ctx.comp_status[r] == 2 {
        continue
      }
      match self.budget.consume_step() {
        Err(e) => {
          let v = bottom_err(ResourceLimit, e.message())
          for rr in roots {
            if ctx.comp_status[rr] != 2 {
              self.plan_finalize_component(ctx_id, rr, v)
            }
          }
          ctx.scc_status[scc_idx] = 2
          return
        }
        Ok(_) => ()
      }
      if self.plan_attempt_component(ctx_id, r, ref_span) {
        progress = true
        match ctx.comp_val[r] {
          Bottom(errs) if has_resource_limit_error(errs) => {
            let v = ctx.comp_val[r]
            for rr in roots {
              if ctx.comp_status[rr] != 2 {
                self.plan_finalize_component(ctx_id, rr, v)
              }
            }
            ctx.scc_status[scc_idx] = 2
            return
          }
          _ => ()
        }
      }
    }
  }
  let mut first = -1
  for r in roots {
    if ctx.comp_status[r] != 2 && first < 0 {
      first = r
    }
  }
  if first >= 0 {
    let name = ctx.groups[ctx.comp_members[first][0]].name
    let err = bottom_err(
      CycleError,
      "cyclic reference involving `\{name}`",
      span?=ref_span,
    )
    for r in roots {
      if ctx.comp_status[r] != 2 {
        self.plan_finalize_component(ctx_id, r, err)
      }
    }
  }
  for r in roots {
    ctx.comp_provisional_ready[r] = false
    ctx.comp_provisional[r] = Top
  }
  ctx.scc_status[scc_idx] = 2
}

///|
fn Evaluator::resolve_plan_component_body(
  self : Evaluator,
  ctx_id : Int32,
  root : Int32,
  ref_span : @syntax.Span?,
) -> PlanOutcome {
  let ctx = self.plan_contexts[ctx_id - 1]
  if ctx.comp_status[root] == 2 {
    return PlanReady(ctx.comp_val[root], self.new_scope(None))
  }
  match self.plan_active_support(ctx_id, root) {
    Some(v) => return PlanReady(v, self.new_scope(None))
    None => ()
  }
  if ctx.comp_provisional_ready[root] {
    return PlanReady(ctx.comp_provisional[root], self.new_scope(None))
  }
  if ctx.comp_status[root] == 1 {
    return PlanPending
  }
  let scc = ctx.scc_of_root[root]
  if scc >= 0 {
    if ctx.scc_status[scc] == 0 {
      self.eval_plan_scc(ctx_id, scc, ref_span)
    }
    let ctx2 = self.plan_contexts[ctx_id - 1]
    if ctx2.comp_status[root] == 2 {
      return PlanReady(ctx2.comp_val[root], self.new_scope(None))
    }
    if ctx2.comp_provisional_ready[root] {
      return PlanReady(ctx2.comp_provisional[root], self.new_scope(None))
    }
    return PlanPending
  }
  if self.plan_attempt_component(ctx_id, root, ref_span) {
    let ctx2 = self.plan_contexts[ctx_id - 1]
    return PlanReady(ctx2.comp_val[root], self.new_scope(None))
  }
  PlanPending
}

///|
fn Evaluator::eval_plan_direct_slot(
  self : Evaluator,
  ctx_id : Int32,
  si : Int32,
  ref_span : @syntax.Span?,
) -> Value {
  let ctx = self.plan_contexts[ctx_id - 1]
  let root = ctx.comp_root[si]
  if ctx.comp_status[root] == 2 {
    return ctx.comp_val[root]
  }
  match self.plan_active_support(ctx_id, root) {
    Some(v) => return v
    None => ()
  }
  if ctx.comp_provisional_ready[root] {
    return ctx.comp_provisional[root]
  }
  if ctx.comp_status[root] == 1 {
    self.plan_pending = true
    return Top
  }
  let scc = ctx.scc_of_root[root]
  if scc >= 0 && ctx.scc_status[scc] == 1 {
    self.plan_pending = true
    return Top
  }
  match self.resolve_plan_component_body(ctx_id, root, ref_span) {
    PlanReady(v, _) => v
    PlanPending => {
      self.plan_pending = true
      Top
    }
  }
}

///|
fn plan_provisional_support(v : Value) -> Bool {
  !value_is_top(v) && is_concrete_value(v)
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
      PList(_)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_)
      | PProjection(_, _) => ()
      PBinding(inner, _) => stack.push((inner, uc))
    }
  }
  Ok(())
}

///|
fn Evaluator::expand_plan_embed_value(
  self : Evaluator,
  parent_scope : Scope,
  expr : @syntax.Expr,
  owner_pkg_id : Int32,
  slot_groups : Array[FieldGroup],
  slot_owner_scopes : Array[Scope],
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      self.expand_plan_struct_scope(
        Some(parent_scope),
        decls,
        owner_pkg_id,
        true,
        slot_groups,
        slot_owner_scopes,
        slot_index,
        plan_scope_ids,
      )
    Binary(And, left, right, _) => {
      match
        self.expand_plan_embed_value(
          parent_scope, left, owner_pkg_id, slot_groups, slot_owner_scopes, slot_index,
          plan_scope_ids,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      self.expand_plan_embed_value(
        parent_scope, right, owner_pkg_id, slot_groups, slot_owner_scopes, slot_index,
        plan_scope_ids,
      )
    }
    _ => Ok(false)
  }
}

///|
fn Evaluator::expand_plan_embed_expr(
  self : Evaluator,
  pscope : Scope,
  expr : @syntax.Expr,
  owner_pkg_id : Int32,
  under_closed : Bool,
  slot_groups : Array[FieldGroup],
  slot_owner_scopes : Array[Scope],
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      self.expand_plan_struct_scope(
        Some(pscope),
        decls,
        owner_pkg_id,
        under_closed,
        slot_groups,
        slot_owner_scopes,
        slot_index,
        plan_scope_ids,
      )
    Ident(name, kind, _) =>
      if kind != Def && kind != HiddenDef {
        Ok(false)
      } else {
        match find_lexical_field_group_owner(pscope, kind, name) {
          Some((_owner_scope, fg)) => {
            for entry in fg.entries {
              match
                self.expand_plan_embed_value(
                  entry.scope,
                  entry.expr,
                  owner_pkg_id,
                  slot_groups,
                  slot_owner_scopes,
                  slot_index,
                  plan_scope_ids,
                ) {
                Err(v) => return Err(v)
                Ok(_) => ()
              }
            }
            Ok(true)
          }
          None => Ok(false)
        }
      }
    _ => Ok(false)
  }
}

///|
fn Evaluator::expand_plan_struct_scope(
  self : Evaluator,
  parent_scope : Scope?,
  decls : Array[@syntax.Decl],
  owner_pkg_id : Int32,
  under_closed : Bool,
  slot_groups : Array[FieldGroup],
  slot_owner_scopes : Array[Scope],
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let pscope = self.new_scope(parent_scope)
  plan_scope_ids.set(pscope.id, true)
  if under_closed {
    pscope.close_field_values = true
  }
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(pscope, pscope, decls, scoped, true, cursor)
  while pscope.embeds.length() > 0 {
    ignore(pscope.embeds.pop())
  }
  for fi in 0..<pscope.fields.length() {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let fg = pscope.fields[fi]
    let key = FieldKey::new(fg.kind, fg.name, owner_pkg_id)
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
  let mut closed_any = false
  for decl in decls {
    match decl {
      Embed(expr, _, _) =>
        match
          self.expand_plan_embed_expr(
            pscope, expr, owner_pkg_id, under_closed, slot_groups, slot_owner_scopes,
            slot_index, plan_scope_ids,
          ) {
          Err(v) => return Err(v)
          Ok(flag) => if flag { closed_any = true }
        }
      _ => ()
    }
  }
  Ok(closed_any)
}

///|
fn Evaluator::materialize_plan_outcome(
  self : Evaluator,
  plan_id : Int32,
) -> PlanOutcome {
  match self.budget.consume_step() {
    Err(e) =>
      return PlanReady(
        bottom_err(ResourceLimit, e.message()),
        self.new_scope(None),
      )
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) =>
      return PlanReady(
        bottom_err(ResourceLimit, e.message()),
        self.new_scope(None),
      )
    Ok(_) => ()
  }
  self.plan_eval_depth += 1
  let res = self.materialize_plan_inner(plan_id)
  self.plan_eval_depth -= 1
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::materialize_plan(self : Evaluator, plan_id : Int32) -> Value {
  match self.materialize_plan_outcome(plan_id) {
    PlanReady(value, _) => value
    PlanPending => bottom_err(CycleError, "cyclic reference involving plan")
  }
}

///|
fn Evaluator::materialize_plan_with_scope(
  self : Evaluator,
  plan_id : Int32,
) -> (Value, Scope) {
  match self.materialize_plan_outcome(plan_id) {
    PlanReady(value, scope) => (value, scope)
    PlanPending =>
      (
        bottom_err(CycleError, "cyclic reference involving plan"),
        self.new_scope(None),
      )
  }
}

///|
fn Evaluator::materialize_plan_inner(
  self : Evaluator,
  plan_id : Int32,
) -> PlanOutcome {
  match self.plan_nodes[plan_id] {
    PTop => return PlanReady(Top, self.new_scope(None))
    PConflict(errs) => return PlanReady(Bottom(errs), self.new_scope(None))
    PBinding(inner, _) => return self.materialize_plan_outcome(inner)
    PProjection(target, path) =>
      return self.materialize_projection(target, path)
    PExpr(scope, expr) => {
      let prev_pending = self.plan_pending
      self.plan_pending = false
      let v = self.eval_expr_in_scope(scope, expr)
      let hit_pending = self.plan_pending
      self.plan_pending = prev_pending
      if hit_pending {
        return PlanPending
      }
      return PlanReady(v, self.new_scope(None))
    }
    PExprClose(scope, expr) => {
      let prev_pending = self.plan_pending
      self.plan_pending = false
      let v = self.eval_expr_in_scope(scope, expr)
      let hit_pending = self.plan_pending
      self.plan_pending = prev_pending
      if hit_pending {
        return PlanPending
      }
      let finalized = if !v.is_bottom() {
        self.close_value_with_deferred(v)
      } else {
        v
      }
      return PlanReady(finalized, self.new_scope(None))
    }
    PList(elem_ids) => return self.materialize_plan_list(elem_ids)
    PConjunction(ids) =>
      match self.plan_is_struct_like(plan_id) {
        Err(v) => return PlanReady(v, self.new_scope(None))
        Ok(true) => ()
        Ok(false) => return self.materialize_plan_mixed_conjunction(ids)
      }
    _ =>
      match self.plan_list_elem_ids(plan_id) {
        Some(elem_ids) => return self.materialize_plan_list(elem_ids)
        None => ()
      }
  }
  self.materialize_plan_struct_roots([plan_id])
}

///|
fn Evaluator::materialize_plan_mixed_conjunction(
  self : Evaluator,
  ids : Array[Int32],
) -> PlanOutcome {
  let flat_ids : Array[Int32] = []
  match self.flatten_plan_conjunction_ids(ids, flat_ids) {
    Err(v) => return PlanReady(v, self.new_scope(None))
    Ok(_) => ()
  }
  let struct_ids : Array[Int32] = []
  let mut work_items : Array[Int32] = []
  let mut inserted_struct = false
  for id in flat_ids {
    match self.plan_is_struct_like(id) {
      Err(v) => return PlanReady(v, self.new_scope(None))
      Ok(true) => {
        struct_ids.push(id)
        if !inserted_struct {
          inserted_struct = true
          work_items.push(-1)
        }
      }
      Ok(false) => work_items.push(id)
    }
  }
  let mut acc : Value = Top
  let mut out_scope = self.new_scope(None)
  let mut progress = true
  while work_items.length() > 0 && progress {
    progress = false
    let next_items : Array[Int32] = []
    for item in work_items {
      if item == -1 {
        match self.materialize_plan_struct_roots(struct_ids) {
          PlanPending => next_items.push(-1)
          PlanReady(sv, sscope) => {
            progress = true
            acc = self.unify_with_deferred(acc, sv)
            out_scope = sscope
            self.plan_record_support(sv)
            match acc {
              Bottom(errs) if !has_incomplete_error(errs) =>
                return PlanReady(acc, out_scope)
              _ => ()
            }
          }
        }
      } else {
        match self.materialize_plan_outcome(item) {
          PlanPending => next_items.push(item)
          PlanReady(v, _) => {
            progress = true
            acc = self.unify_with_deferred(acc, v)
            self.plan_record_support(v)
            match acc {
              Bottom(errs) if !has_incomplete_error(errs) =>
                return PlanReady(acc, out_scope)
              _ => ()
            }
          }
        }
      }
    }
    work_items = next_items
  }
  if work_items.length() > 0 {
    return PlanPending
  }
  PlanReady(acc, out_scope)
}

///|
priv struct PreparedInstance {
  id : Int32
  slot_groups : Array[FieldGroup]
  slot_owner_scopes : Array[Scope]
  slot_index : Map[String, Int32]
  result_scope : Scope
  closed_sets : Array[Array[String]]
  ctx_id : Int32
}

///|
priv enum PreparedOutcome {
  PreparedReady(PreparedInstance)
  PreparedErr(Value, Scope)
}

///|
fn Evaluator::prepare_plan_instance_roots(
  self : Evaluator,
  root_ids : Array[Int32],
) -> PreparedOutcome {
  let participants : Array[Int32] = []
  let closed_sets : Array[Array[String]] = []
  let closed_pids : Map[Int32, Bool] = Map([])
  for root_id in root_ids {
    match
      self.collect_plan_parts_flagged(
        root_id, participants, closed_sets, closed_pids, false,
      ) {
      Err(v) => return PreparedErr(v, self.new_scope(None))
      Ok(_) => ()
    }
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
    return PreparedErr(
      Bottom(dedup_sorted_errors(static_errs)),
      self.new_scope(None),
    )
  }
  let slot_groups : Array[FieldGroup] = []
  let slot_owner_scopes : Array[Scope] = []
  let slot_index : Map[String, Int32] = Map([])
  let plan_scope_ids : Map[Int32, Bool] = Map([])
  for pid in participants {
    match self.budget.consume_step() {
      Err(e) =>
        return PreparedErr(
          bottom_err(ResourceLimit, e.message()),
          self.new_scope(None),
        )
      Ok(_) => ()
    }
    let node = match self.plan_nodes[pid] {
      PStruct(n) => n
      _ => continue
    }
    let under_closed = closed_pids.contains(pid)
    let closed_embed = match
      self.expand_plan_struct_scope(
        node.parent_scope,
        node.decls,
        node.owner_pkg_id,
        under_closed,
        slot_groups,
        slot_owner_scopes,
        slot_index,
        plan_scope_ids,
      ) {
      Err(v) => return PreparedErr(v, self.new_scope(None))
      Ok(flag) => flag
    }
    if closed_embed {
      closed_sets.push(node.regular_fields.copy())
    }
  }
  let result_scope = self.new_scope(None)
  for group in slot_groups {
    result_scope.fields.push(group)
    add_lexical_field(result_scope, group.kind, group.name)
  }
  let id = self.next_plan_instance_id
  self.next_plan_instance_id += 1
  let prev_active = self.plan_active_instance_id
  self.plan_active_instance_id = id
  let ctx_result = self.build_plan_context(
    slot_groups, slot_index, plan_scope_ids,
  )
  self.plan_active_instance_id = prev_active
  let ctx_id = match ctx_result {
    Err(v) => return PreparedErr(v, result_scope)
    Ok(cid) => cid
  }
  PreparedReady({
    id,
    slot_groups,
    slot_owner_scopes,
    slot_index,
    result_scope,
    closed_sets,
    ctx_id,
  })
}

///|
fn Evaluator::force_prepared_slot(
  self : Evaluator,
  prep : PreparedInstance,
  si : Int32,
) -> PlanOutcome {
  match self.budget.consume_step() {
    Err(e) =>
      return PlanReady(
        bottom_err(ResourceLimit, e.message()),
        prep.result_scope,
      )
    Ok(_) => ()
  }
  let prev_pending = self.plan_pending
  self.plan_pending = false
  let value = self.eval_field_group(
    prep.slot_owner_scopes[si],
    prep.slot_groups[si],
    None,
  )
  let hit_pending = self.plan_pending
  self.plan_pending = prev_pending
  if hit_pending {
    PlanPending
  } else {
    PlanReady(value, prep.result_scope)
  }
}

///|
fn Evaluator::force_prepared_instance(
  self : Evaluator,
  prep : PreparedInstance,
) -> PlanOutcome {
  if prep.ctx_id > 0 {
    let scc_count = self.plan_contexts[prep.ctx_id - 1].scc_roots.length()
    for scc_idx in 0..<scc_count {
      let ctx0 = self.plan_contexts[prep.ctx_id - 1]
      let mut needed = false
      for r in ctx0.scc_roots[scc_idx] {
        for m in ctx0.comp_members[r] {
          if ctx0.intercept_slots[m] {
            needed = true
          }
        }
      }
      if needed {
        self.eval_plan_scc(prep.ctx_id, scc_idx, None)
      }
    }
  }
  let local_fields : Array[StructField] = []
  for si, group in prep.slot_groups {
    match self.budget.consume_step() {
      Err(e) =>
        return PlanReady(
          bottom_err(ResourceLimit, e.message()),
          prep.result_scope,
        )
      Ok(_) => ()
    }
    let prev_pending = self.plan_pending
    self.plan_pending = false
    let value = self.eval_field_group(prep.slot_owner_scopes[si], group, None)
    let hit_pending = self.plan_pending
    self.plan_pending = prev_pending
    if hit_pending {
      return PlanPending
    }
    match value {
      Bottom(errs) if has_resource_limit_error(errs) =>
        return PlanReady(Bottom(errs), prep.result_scope)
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
  if !prep.closed_sets.is_empty() {
    let mut allowed = prep.closed_sets[0].copy()
    for i in 1..<prep.closed_sets.length() {
      let membership : Map[String, Bool] = Map([])
      for name in prep.closed_sets[i] {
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
  PlanReady(merged, prep.result_scope)
}

///|
fn Evaluator::materialize_plan_struct_roots(
  self : Evaluator,
  root_ids : Array[Int32],
) -> PlanOutcome {
  match self.budget.enter_depth() {
    Err(e) =>
      return PlanReady(
        bottom_err(ResourceLimit, e.message()),
        self.new_scope(None),
      )
    Ok(_) => ()
  }
  let res = match self.prepare_plan_instance_roots(root_ids) {
    PreparedErr(v, scope) => PlanReady(v, scope)
    PreparedReady(prep) => self.force_prepared_instance(prep)
  }
  self.budget.leave_depth()
  res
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
  let delayed : Array[FieldEntry] = []
  for entry in fg.entries {
    match self.plan_term_for_expr_inner(entry.scope, entry.expr, [], cache) {
      Ok(Some(pid)) =>
        match self.plan_close_entry_expr(entry.scope, pid) {
          Err(v) => return Err(v)
          Ok(eff) => plans.push(eff)
        }
      Ok(None) => delayed.push(entry)
      Err(v) => return Err(v)
    }
  }
  if plans.is_empty() {
    return Ok(None)
  }
  for entry in delayed {
    let planned = match self.plan_or_expr(entry.scope, entry.expr, cache) {
      Err(v) => return Err(v)
      Ok(pid) => pid
    }
    match self.plan_close_entry_expr(entry.scope, planned) {
      Err(v) => return Err(v)
      Ok(pid) => plans.push(pid)
    }
  }
  let combined = match self.combine_plan_ids(plans) {
    Err(v) => return Err(v)
    Ok(id) => id
  }
  if fg.kind == Def || fg.kind == HiddenDef {
    match self.close_plan(combined) {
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
  match self.plan_list_elem_ids(plan_id) {
    Some(elem_ids) => {
      let errors : Array[CueError] = []
      for eid in elem_ids {
        for err in self.plan_static_errors(eid) {
          errors.push(err)
        }
      }
      return dedup_sorted_errors(errors)
    }
    None => ()
  }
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
fn plan_expr_is_pure_value(expr : @syntax.Expr) -> Bool {
  let stack : Array[@syntax.Expr] = [expr]
  let mut visited = 0
  while stack.length() > 0 {
    visited += 1
    if visited > 1024 {
      return false
    }
    let cur = stack.pop().unwrap()
    match unwrap_plan_parens(cur) {
      Null(_)
      | Bool(_, _)
      | Int(_, _)
      | Float(_, _)
      | String(_, _)
      | Bytes(_, _) => ()
      Binary(Or, left, right, _) => {
        stack.push(left)
        stack.push(right)
      }
      List(elems, tail, has_ellipsis, _) => {
        if has_ellipsis || tail is Some(_) {
          return false
        }
        for elem in elems {
          match elem {
            Expr(e) => stack.push(e)
            Comprehension(_, _, _) => return false
          }
        }
      }
      Struct(decls, _) =>
        for decl in decls {
          match decl {
            Field(labels, value, _, _) =>
              if labels.length() == 1 {
                let label = labels[0]
                match label.label {
                  Ident(_, Regular, _) | StringLit(_, _) => stack.push(value)
                  _ => return false
                }
              } else {
                return false
              }
            _ => return false
          }
        }
      _ => return false
    }
  }
  true
}

///|
fn Evaluator::try_plan_field_group(self : Evaluator, fg : FieldGroup) -> Value? {
  if fg.entries.is_empty() || fg.constraint != Normal {
    return None
  }
  if fg.entries.length() == 1 {
    match unwrap_plan_parens(fg.entries[0].expr) {
      Struct(decls, span) =>
        if plan_expr_is_pure_value(Struct(decls, span)) {
          return None
        }
      _ => return None
    }
  }
  let cache : Map[String, Int32] = Map([])
  let plans : Array[Int32] = []
  for entry in fg.entries {
    match self.plan_term_for_expr_inner(entry.scope, entry.expr, [], cache) {
      Err(v) => return Some(v)
      Ok(None) =>
        if fg.entries.length() == 1 {
          return None
        } else {
          let planned = match
            self.plan_or_expr(entry.scope, entry.expr, cache) {
            Err(v) => return Some(v)
            Ok(pid) => pid
          }
          match self.plan_close_entry_expr(entry.scope, planned) {
            Err(v) => return Some(v)
            Ok(pid) => plans.push(pid)
          }
        }
      Ok(Some(pid)) =>
        match self.plan_close_entry_expr(entry.scope, pid) {
          Err(v) => return Some(v)
          Ok(eff_pid) => plans.push(eff_pid)
        }
    }
  }
  if plans.is_empty() {
    return None
  }
  let combined = match self.combine_plan_ids(plans) {
    Err(v) => return Some(v)
    Ok(id) => id
  }
  let root = if fg.kind == Def || fg.kind == HiddenDef {
    match self.close_plan(combined) {
      Ok(id) => id
      Err(v) => return Some(v)
    }
  } else {
    combined
  }
  match self.materialize_plan_outcome(root) {
    PlanReady(value, _) => Some(value)
    PlanPending =>
      Some(bottom_err(CycleError, "cyclic reference involving `\{fg.name}`"))
  }
}
