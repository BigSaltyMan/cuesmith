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
priv struct PlanChoiceArm {
  plan : Int32
  is_default : Bool
}

///|
priv struct PlanChoiceGroupInfo {
  had_default : Bool
}

///|
priv struct PlanChoiceDecision {
  group : Int32
  selected_default : Bool
  selected_has_mark : Bool
}

///|
priv struct PlanChoiceMeta {
  groups : Array[PlanChoiceGroupInfo]
  arm_decisions : Array[Array[PlanChoiceDecision]]
}

///|
priv struct PlanChoiceRequest {
  key : String
  plan : Int32
}

///|
const PLAN_CHOICE_REQUEST_MARK : String = "__cuesmith_plan_choice_request__"

///|
#cfg(false)
priv struct PlanEmbedChoiceGroup {
  index : Int32
  branches : Array[(Bool, @syntax.Expr)]
  had_default : Bool
}

///|
priv enum PlanNode {
  PStruct(StructPlanNode)
  PConjunction(Array[Int32])
  PClosed(Int32, Array[String])
  PList(Array[Int32])
  PListTemplate(Scope, @syntax.Expr, Int32)
  PListSources(Array[Int32])
  PListClosed(Int32)
  PExpr(Scope, @syntax.Expr)
  PExprClose(Scope, @syntax.Expr)
  PTop
  PConflict(Array[CueError])
  PBinding(Int32, String)
  PProjection(Int32, Array[PlanPathSeg])
  PValue(Value, FieldValueOrigin, Int32)
  PChoice(Array[PlanChoiceArm], Bool)
  PCloseArg(Int32)
  PShallowClosed(Int32, Array[String])
  PSelectedHost(Array[Int32], Array[(String, Int32)])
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
priv struct PlanEvalResult {
  outcome : PlanOutcome
  own_fork_tree : PlanPreferenceTree?
}

///|
fn plan_eval_plain(outcome : PlanOutcome) -> PlanEvalResult {
  { outcome, own_fork_tree: None, }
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
priv enum PlanEmbedShape {
  PlanShapeStruct(Array[@syntax.Decl])
  PlanShapeDefRef(String, @syntax.IdentKind)
  PlanShapeAnd(@syntax.Expr, @syntax.Expr)
  PlanShapeOther
}

///|
fn plan_embed_expr_shape(expr : @syntax.Expr) -> PlanEmbedShape {
  match unwrap_plan_parens(expr) {
    Struct(decls, _) => PlanShapeStruct(decls)
    Ident(name, kind, _) =>
      if kind == Def || kind == HiddenDef {
        PlanShapeDefRef(name, kind)
      } else {
        PlanShapeOther
      }
    Binary(And, left, right, _) => PlanShapeAnd(left, right)
    _ => PlanShapeOther
  }
}

///|
fn plan_embed_expr_compatible(expr : @syntax.Expr) -> Bool {
  match plan_embed_expr_shape(expr) {
    PlanShapeStruct(decls) => plan_decls_compatible(decls)
    PlanShapeDefRef(_, _) => true
    PlanShapeAnd(left, right) =>
      plan_embed_expr_compatible(left) && plan_embed_expr_compatible(right)
    PlanShapeOther =>
      match unwrap_plan_parens(expr) {
        Selector(_, _, _) | Index(_, _, _) => true
        Call(callee, args, _) =>
          args.length() == 1 && plan_callee_is_close(callee)
        Ident(_, _, _) => true
        Binary(Or, left, right, _) =>
          plan_embed_expr_compatible(left) && plan_embed_expr_compatible(right)
        Unary(Default, inner, _) => plan_embed_expr_compatible(inner)
        _ => false
      }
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
        match first.constraint {
          Normal => ()
          Optional =>
            match first.label {
              Ident(_, _, _) | StringLit(_, _) => ()
              _ => return false
            }
          _ => return false
        }
      }
      Let(_, _, _) => ()
      Embed(expr, _, _) => if !plan_embed_expr_compatible(expr) { return false }
      Ellipsis(_) => return false
      Comprehension(_, _, _) => ()
      Attribute(_) => ()
    }
  }
  true
}

///|
fn plan_self_allows(self_allowed : Map[String, Bool]?, name : String) -> Bool {
  match self_allowed {
    Some(m) => m.contains(name)
    None => true
  }
}

///|
fn plan_label_has_hidden(label : @syntax.Label) -> Bool {
  match label {
    Ident(name, kind, _) =>
      kind == Hidden || kind == HiddenDef || name.has_prefix("_")
    StringLit(name, _) => name.has_prefix("_")
    DynamicExpr(expr, _) => plan_expr_has_hidden(expr)
    DynamicInterp(parts, _) => {
      for part in parts {
        match part {
          Text(_) => ()
          Expr(expr) => if plan_expr_has_hidden(expr) { return true }
        }
      }
      false
    }
    Pattern(_, key_expr, _) => plan_expr_has_hidden(key_expr)
  }
}

///|
fn plan_expr_has_hidden(expr : @syntax.Expr) -> Bool {
  match expr {
    Ident(name, kind, _) =>
      kind == Hidden || kind == HiddenDef || name.has_prefix("_")
    Unary(_, inner, _) | Paren(inner, _) | Alias(_, inner, _) =>
      plan_expr_has_hidden(inner)
    Binary(_, l, r, _) => plan_expr_has_hidden(l) || plan_expr_has_hidden(r)
    Selector(target, label, _) => {
      let label_hidden = match label {
        Ident(name, kind) =>
          kind == Hidden || kind == HiddenDef || name.has_prefix("_")
        StringLit(name) => name.has_prefix("_")
      }
      label_hidden || plan_expr_has_hidden(target)
    }
    Index(t, i, _) => plan_expr_has_hidden(t) || plan_expr_has_hidden(i)
    Slice(t, lo, hi, _) => {
      if plan_expr_has_hidden(t) {
        return true
      }
      match lo {
        Some(e) => if plan_expr_has_hidden(e) { return true }
        None => ()
      }
      match hi {
        Some(e) => plan_expr_has_hidden(e)
        None => false
      }
    }
    Call(c, args, _) => {
      if plan_expr_has_hidden(c) {
        return true
      }
      for a in args {
        if plan_expr_has_hidden(a) {
          return true
        }
      }
      false
    }
    StringInterp(parts, _) => {
      for part in parts {
        match part {
          Text(_) => ()
          Expr(e) => if plan_expr_has_hidden(e) { return true }
        }
      }
      false
    }
    BytesInterp(parts, _) => {
      for part in parts {
        match part {
          BytesChunk(_) => ()
          Expr(e) => if plan_expr_has_hidden(e) { return true }
        }
      }
      false
    }
    List(elems, tail, _, _) => {
      for elem in elems {
        match elem {
          Expr(e) => if plan_expr_has_hidden(e) { return true }
          Comprehension(clauses, body, _) => {
            if plan_expr_has_hidden(body) {
              return true
            }
            for cl in clauses {
              match cl {
                For(_, _, e, _) | If(e, _) | Let(_, e, _) =>
                  if plan_expr_has_hidden(e) {
                    return true
                  }
              }
            }
          }
        }
      }
      match tail {
        Some(t) => plan_expr_has_hidden(t)
        None => false
      }
    }
    Struct(decls, _) => plan_decls_have_hidden(decls)
    _ => false
  }
}

///|
fn plan_decls_have_hidden(decls : Array[@syntax.Decl]) -> Bool {
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) => {
        let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
        if plan_label_has_hidden(first.label) || plan_expr_has_hidden(rhs) {
          return true
        }
      }
      Let(_, expr, _) => if plan_expr_has_hidden(expr) { return true }
      Embed(expr, _, _) => if plan_expr_has_hidden(expr) { return true }
      Comprehension(clauses, body, _) => {
        if plan_decls_have_hidden(body) {
          return true
        }
        for cl in clauses {
          match cl {
            For(_, _, e, _) | If(e, _) | Let(_, e, _) =>
              if plan_expr_has_hidden(e) {
                return true
              }
          }
        }
      }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
  false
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
  match plan_embed_expr_shape(expr) {
    PlanShapeStruct(decls) =>
      if !plan_decls_compatible(decls) {
        Ok(false)
      } else {
        self.plan_decls_embeds_supported(scope, decls, visited)
      }
    PlanShapeAnd(left, right) => {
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
    PlanShapeDefRef(_, _) => Ok(false)
    PlanShapeOther => Ok(plan_embed_expr_compatible(expr))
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
  match plan_embed_expr_shape(expr) {
    PlanShapeStruct(decls) =>
      if !plan_decls_compatible(decls) {
        Ok(false)
      } else {
        self.plan_decls_embeds_supported(scope, decls, visited)
      }
    PlanShapeDefRef(name, kind) =>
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
                  match entry.payload {
                    FieldExpr(expr) =>
                      match
                        self.plan_embed_target_supported(
                          Some(entry.scope),
                          expr,
                          next_visited,
                        ) {
                        Err(v) => return Err(v)
                        Ok(false) => return Ok(false)
                        Ok(true) => ()
                      }
                    FieldValue(value, _, _) =>
                      if !plan_value_is_struct(value) {
                        return Ok(false)
                      }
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
    PlanShapeAnd(left, right) => {
      let left_ok = match self.plan_embed_expr_supported(scope, left, visited) {
        Err(v) => return Err(v)
        Ok(ok) => ok
      }
      if !left_ok {
        return Ok(false)
      }
      self.plan_embed_expr_supported(scope, right, visited)
    }
    PlanShapeOther => Ok(plan_embed_expr_compatible(expr))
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
    Binary(And, left, right, _) | Binary(Or, left, right, _) => {
      match self.collect_plan_embed_target_names(scope, left, out, visited) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      self.collect_plan_embed_target_names(scope, right, out, visited)
    }
    Unary(_, inner, _) =>
      self.collect_plan_embed_target_names(scope, inner, out, visited)
    Call(callee, args, _) =>
      if args.length() == 1 &&
        plan_callee_is_close(callee) &&
        !is_bound_in_scope(scope, "close", Regular) {
        self.collect_plan_embed_target_names(scope, args[0], out, visited)
      } else {
        Ok(())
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
    Binary(And, left, right, _) | Binary(Or, left, right, _) => {
      match self.collect_plan_embed_regular_names(scope, left, out, visited) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      self.collect_plan_embed_regular_names(scope, right, out, visited)
    }
    Unary(_, inner, _) =>
      self.collect_plan_embed_regular_names(scope, inner, out, visited)
    Call(callee, args, _) =>
      if args.length() == 1 &&
        plan_callee_is_close(callee) &&
        !is_bound_in_scope(scope, "close", Regular) {
        self.collect_plan_embed_target_names(scope, args[0], out, visited)
      } else {
        Ok(())
      }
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
                match entry.payload {
                  FieldExpr(expr) =>
                    match
                      self.collect_plan_embed_target_names(
                        entry.scope,
                        expr,
                        out,
                        next_visited,
                      ) {
                      Err(v) => return Err(v)
                      Ok(_) => ()
                    }
                  FieldValue(value, _, _) =>
                    if value is Struct(sv) {
                      for f in sv.fields {
                        if f.kind == Regular {
                          plan_add_regular_name(out, f.name)
                        }
                      }
                    }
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
fn plan_value_is_struct(value : Value) -> Bool {
  match value {
    Struct(_) => true
    _ => false
  }
}

///|
fn plan_value_has_hidden(value : Value) -> Bool {
  match value {
    Struct(sv) => {
      for f in sv.fields {
        if f.kind == Hidden || f.kind == HiddenDef {
          return true
        }
        if plan_value_has_hidden(f.value) {
          return true
        }
      }
      false
    }
    _ => false
  }
}

///|
fn Evaluator::plan_term_for_value(
  self : Evaluator,
  value : Value,
  origin : FieldValueOrigin,
  owner_pkg : Int32,
) -> Result[Int32, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match value {
    List(list) if list.tail is None => {
      let elems : Array[Int32] = []
      for elem in list.elems {
        match self.plan_term_for_value(elem, origin, owner_pkg) {
          Err(v) => return Err(v)
          Ok(id) => elems.push(id)
        }
      }
      self.alloc_plan(PList(elems))
    }
    _ => self.alloc_plan(PValue(value, origin, owner_pkg))
  }
}

///|
fn Evaluator::plan_entry_or_expr(
  self : Evaluator,
  entry : FieldEntry,
  cache : Map[String, Int32],
) -> Result[Int32, Value] {
  match entry.payload {
    FieldExpr(expr) => self.plan_or_expr(entry.scope, expr, cache)
    FieldValue(value, origin, owner_pkg) =>
      self.plan_term_for_value(value, origin, owner_pkg)
  }
}

///|
fn Evaluator::plan_entry_term_closed(
  self : Evaluator,
  entry : FieldEntry,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  match entry.payload {
    FieldExpr(expr) =>
      match self.plan_term_for_expr_inner(entry.scope, expr, visited, cache) {
        Err(v) => Err(v)
        Ok(None) => Ok(None)
        Ok(Some(pid)) =>
          match self.plan_close_entry_expr(entry.scope, pid) {
            Err(v) => Err(v)
            Ok(eff) => Ok(Some(eff))
          }
      }
    FieldValue(value, origin, owner_pkg) =>
      match self.plan_term_for_value(value, origin, owner_pkg) {
        Err(v) => Err(v)
        Ok(pid) => {
          let eff = if entry.scope.close_field_values {
            match self.close_plan(pid) {
              Err(v) => return Err(v)
              Ok(id) => id
            }
          } else {
            pid
          }
          Ok(Some(eff))
        }
      }
  }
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
#cfg(false)
fn Evaluator::plan_struct_disjunctive_embeds(
  self : Evaluator,
  scope : Scope,
  decls : Array[@syntax.Decl],
) -> Result[Int32?, Value] {
  let groups : Array[PlanEmbedChoiceGroup] = []
  for idx, decl in decls {
    match decl {
      Embed(expr, _, _) =>
        match unwrap_plan_parens(expr) {
          Binary(Or, _, _, _) => {
            let branches : Array[(Bool, @syntax.Expr)] = []
            match collect_or_branches(expr, branches, self.budget) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
            if branches.is_empty() {
              return Ok(None)
            }
            let mut had_default = false
            for pair in branches {
              let (is_default, _) = pair
              if is_default {
                had_default = true
              }
            }
            groups.push({ index: idx, branches, had_default, })
          }
          _ => ()
        }
      _ => ()
    }
  }
  if groups.is_empty() {
    return Ok(None)
  }
  let limit = self.budget.limits().max_disjunction_branches
  let limit64 = limit.to_int64()
  let mut total : Int64 = 1
  for group in groups {
    let n = group.branches.length()
    if n <= 0 {
      return Ok(None)
    }
    let n64 = n.to_int64()
    if total > limit64 / n64 {
      let prod = total * n64
      let actual : Int32 = if prod > 2147483647L {
        2147483647
      } else {
        prod.to_int()
      }
      return Err(
        bottom_err(
          ResourceLimit,
          LimitError::DisjunctionBranchesExceeded(actual, limit).message(),
        ),
      )
    }
    total = total * n64
  }
  let gcount = groups.length()
  let selected : Array[Int32] = Array::make(gcount, 0)
  let result_arms : Array[PlanChoiceArm] = []
  let mut result_had_default = false
  let mut done = false
  while !done {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let mut any_had = false
    let mut all_selected_default = true
    for gi in 0..<gcount {
      if groups[gi].had_default {
        any_had = true
        let (flag, _) = groups[gi].branches[selected[gi]]
        if !flag {
          all_selected_default = false
        }
      }
    }
    let combo_is_default = any_had && all_selected_default
    let variant : Array[@syntax.Decl] = []
    for idx, decl in decls {
      let mut replaced = false
      let mut gi = 0
      while gi < gcount {
        if groups[gi].index == idx {
          let (_, branch_expr) = groups[gi].branches[selected[gi]]
          match decl {
            Embed(_, attrs, span) =>
              variant.push(Embed(branch_expr, attrs, span))
            _ => variant.push(decl)
          }
          replaced = true
          break
        }
        gi += 1
      }
      if !replaced {
        variant.push(decl)
      }
    }
    if !plan_decls_compatible(variant) {
      return Ok(None)
    }
    match self.plan_decls_embeds_supported(Some(scope), variant, []) {
      Err(v) => return Err(v)
      Ok(false) => return Ok(None)
      Ok(true) => ()
    }
    let pid = match
      self.plan_from_struct_decls(variant, Some(scope), self.current_pkg_id) {
      Err(v) => return Err(v)
      Ok(pid) => pid
    }
    let new_len = result_arms.length().to_int64() + 1
    if new_len > limit64 {
      let actual : Int32 = if new_len > 2147483647L {
        2147483647
      } else {
        new_len.to_int()
      }
      return Err(
        bottom_err(
          ResourceLimit,
          LimitError::DisjunctionBranchesExceeded(actual, limit).message(),
        ),
      )
    }
    if any_had {
      result_had_default = true
    }
    result_arms.push({ plan: pid, is_default: combo_is_default, })
    let mut k = gcount
    let mut carry = true
    while k > 0 && carry {
      k -= 1
      selected[k] += 1
      if selected[k] < groups[k].branches.length() {
        carry = false
      } else {
        selected[k] = 0
      }
    }
    if carry {
      done = true
    }
  }
  if result_arms.is_empty() {
    return Err(bottom_err(ValueConflict, "empty disjunction"))
  }
  match self.alloc_plan(PChoice(result_arms, result_had_default)) {
    Err(v) => Err(v)
    Ok(pid) => Ok(Some(pid))
  }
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
    PClosed(_, names) | PShallowClosed(_, names) => Ok(names.copy())
    PValue(v, _, _) =>
      match v {
        Struct(sv) => {
          let names : Array[String] = []
          for f in sv.fields {
            if f.kind == Regular && !names.contains(f.name) {
              names.push(f.name)
            }
          }
          Ok(names)
        }
        _ => Ok([])
      }
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_)
    | PProjection(_, _)
    | PChoice(_, _)
    | PCloseArg(_) => Ok([])
    PSelectedHost(roots, _) => {
      let out : Array[String] = []
      for root in roots {
        match self.plan_regular_names(root) {
          Err(v) => return Err(v)
          Ok(names) =>
            for name in names {
              if !out.contains(name) {
                out.push(name)
              }
            }
        }
      }
      Ok(out)
    }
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
          PClosed(_, names) | PShallowClosed(_, names) =>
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
          PSelectedHost(roots, _) =>
            for root in roots {
              stack.push(root)
            }
          PValue(v, _, _) =>
            if v is Struct(sv) {
              for f in sv.fields {
                match self.budget.consume_step() {
                  Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
                  Ok(_) => ()
                }
                if f.kind == Regular && !seen_names.contains(f.name) {
                  seen_names.set(f.name, true)
                  out.push(f.name)
                }
              }
            }
          PList(_)
          | PListTemplate(_, _, _)
          | PListSources(_)
          | PListClosed(_)
          | PExpr(_, _)
          | PExprClose(_, _)
          | PTop
          | PConflict(_)
          | PProjection(_, _)
          | PChoice(_, _)
          | PCloseArg(_) => ()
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
    PChoice(arms, had_default) => {
      let next_arms : Array[PlanChoiceArm] = []
      let mut changed = false
      for arm in arms {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match self.plan_close_entry_expr(entry_scope, arm.plan) {
          Err(v) => return Err(v)
          Ok(id) => {
            if id != arm.plan {
              changed = true
            }
            next_arms.push({ plan: id, is_default: arm.is_default, })
          }
        }
      }
      if changed {
        self.alloc_plan(PChoice(next_arms, had_default))
      } else {
        Ok(pid)
      }
    }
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
      if fg.constraint != Normal ||
        fg.state is Evaluating ||
        (fg.state is Evaluated(_, _) && self.optional_cycle_depth > 0) {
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
        match entry.payload {
          FieldExpr(expr) =>
            match
              self.plan_term_for_expr_inner(
                entry.scope,
                expr,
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
          FieldValue(value, origin, owner_pkg) =>
            match self.plan_term_for_value(value, origin, owner_pkg) {
              Err(v) => return Err(v)
              Ok(pid) =>
                match self.plan_close_entry_expr(entry.scope, pid) {
                  Err(v) => return Err(v)
                  Ok(eff) => parts.push(eff)
                }
            }
        }
      }
      if parts.is_empty() {
        // With no structured constraint at all, let the caller keep a live
        // reference (PExpr on the ident) instead of snapshotting a value.
        return Ok(None)
      }
      for entry in delayed {
        let planned = match self.plan_entry_or_expr(entry, cache) {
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
  let saved_pkg = self.current_pkg_id
  self.current_pkg_id = scope.owner_pkg_id
  let res = self.plan_term_for_expr_body(scope, expr, visited, cache)
  self.current_pkg_id = saved_pkg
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
    Struct(decls, span) =>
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
        self.plan_struct_incompatible_embeds(scope, decls, span, cache)
      }
    List(elems, _, open_list, _) =>
      if open_list || elems.any(fn(e) { e is Comprehension(_, _, _) }) {
        match self.alloc_plan(PListTemplate(scope, expr, self.current_pkg_id)) {
          Ok(id) => Ok(Some(id))
          Err(v) => Err(v)
        }
      } else {
        let ids = []
        for elem in elems {
          if elem is Expr(e) {
            match self.plan_or_expr(scope, e, cache) {
              Err(v) => return Err(v)
              Ok(id) => ids.push(id)
            }
          }
        }
        match self.alloc_plan(PList(ids)) {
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
    Binary(Or, _, _, _) => {
      if plan_expr_provably_scalar_syntactic(scope, expr) {
        return Ok(None)
      }
      let branches : Array[(Bool, @syntax.Expr)] = []
      match collect_plan_or_branches(expr, branches, self.budget) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      let mut provably_scalar = true
      for pair in branches {
        let (_, branch_expr) = pair
        match self.plan_expr_provably_scalar(scope, branch_expr) {
          Err(v) => return Err(v)
          Ok(flag) => if !flag { provably_scalar = false }
        }
      }
      if provably_scalar {
        return Ok(None)
      }
      let arms : Array[PlanChoiceArm] = []
      let mut had_default = false
      for pair in branches {
        let (is_default, branch_expr) = pair
        if is_default {
          had_default = true
        }
        let pid = match
          self.plan_term_for_expr_inner(scope, branch_expr, visited, cache) {
          Err(v) => return Err(v)
          Ok(Some(id)) => id
          Ok(None) =>
            match self.alloc_plan(PExpr(scope, branch_expr)) {
              Err(v) => return Err(v)
              Ok(id) => id
            }
        }
        arms.push({ plan: pid, is_default, })
      }
      match self.alloc_plan(PChoice(arms, had_default)) {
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
                                let mut has_hidden = false
                                for entry in fg.entries {
                                  match entry.payload {
                                    FieldExpr(expr) =>
                                      if plan_expr_has_hidden(expr) {
                                        has_hidden = true
                                      }
                                    FieldValue(value, _, _) =>
                                      if plan_value_has_hidden(value) {
                                        has_hidden = true
                                      }
                                  }
                                }
                                if has_hidden && kind == Regular {
                                  Ok(None)
                                } else {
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
          if sc.element_terms.get(name) is Some(pid) {
            return Ok(Some(pid))
          }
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
    Call(callee, args, span) =>
      if args.length() == 1 &&
        plan_callee_is_close(callee) &&
        !is_bound_in_scope(scope, "close", Regular) {
        match self.plan_builtin_close(scope, args[0], span, visited, cache) {
          Err(v) => Err(v)
          Ok(pid) => Ok(Some(pid))
        }
      } else {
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
  if group.constraint == Optional {
    return ProjectionFailed(
      bottom_err(UndefinedRef, "optional field `\{group.name}` is not present"),
    )
  }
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
      match self.plan_entry_term_closed(entry, [], cache) {
        Err(v) => {
          failure = Some(v)
          break
        }
        Ok(Some(pid)) => ids.push(pid)
        Ok(None) => {
          let planned = match entry.payload {
            FieldExpr(expr) =>
              if entry.scope.close_field_values {
                self.alloc_plan(PExprClose(entry.scope, expr))
              } else {
                self.plan_or_expr(entry.scope, expr, cache)
              }
            FieldValue(value, origin, owner_pkg) =>
              self.plan_term_for_value(value, origin, owner_pkg)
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
  let mut term = self.plan_unwrap_bindings(target)
  let mut target_choice = false
  let max_steps = self.budget.limits().max_depth
  let mut resolution_steps = 0
  for ;; {
    resolution_steps += 1
    if resolution_steps > max_steps + 1 {
      return ProjectionFailed(
        bottom_err(ResourceLimit, "projection target resolution too deep"),
      )
    }
    term = self.plan_unwrap_bindings(term)
    match self.plan_nodes[term] {
      PProjection(inner_target, inner_path) =>
        match self.resolve_projection(inner_target, inner_path) {
          ProjectionTerms(pid) => {
            term = pid
            continue
          }
          ProjectionSlot(prep, si) =>
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) => {
                term = pid
                continue
              }
              other => return other
            }
          other => return other
        }
      PCloseArg(_) =>
        match self.demand_close_term(term) {
          DemandCloseReady(pid) => {
            term = pid
            continue
          }
          DemandCloseWaiting => return ProjectionPending
          DemandCloseFailed(v) => return ProjectionFailed(v)
        }
      PChoice(_, _) => {
        target_choice = true
        return self.project_structural_target_plan(term, path, offset)
      }
      PSelectedHost(_, _) => {
        target_choice = true
        return self.project_structural_target_plan(term, path, offset)
      }
      PStruct(_) | PConjunction(_) | PClosed(_, _) | PShallowClosed(_, _) => {
        let may_fork = match self.plan_term_may_fork(term, Map([]), 0) {
          Err(v) => return ProjectionFailed(v)
          Ok(f) => f
        }
        if !may_fork {
          break
        }
        target_choice = true
        return self.project_structural_target_plan(term, path, offset)
      }
      _ => break
    }
  }
  match seg {
    PlanPathField(key) => {
      match self.plan_is_struct_like(term) {
        Err(v) => return ProjectionFailed(v)
        Ok(false) =>
          if target_choice {
            return ProjectionFailed(
              bottom_err(InvalidOp, "cannot select field on non-struct target"),
            )
          } else {
            return ProjectionUnsupported
          }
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
          if prep.slot_groups[si].constraint == Optional {
            ProjectionFailed(
              bottom_err(
                UndefinedRef,
                "optional field `\{key.name}` is not present",
              ),
            )
          } else if rest_empty {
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
    PlanPathIndex(idx) =>
      match self.prepare_list(term) {
        ListShape(shape) => {
          let elems = shape.positions
          if idx >= elems.length() && shape.open_list {
            ProjectionUnsupported
          } else if idx < 0 || idx >= elems.length() {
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
        }
        ListFailure(v) => ProjectionFailed(v)
        ListWaiting => ProjectionPending
        NotAListPlan =>
          if target_choice {
            ProjectionFailed(
              bottom_err(InvalidOp, "cannot index non-list target"),
            )
          } else {
            ProjectionUnsupported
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
                  self.resolve_projection_at(term, next_path, offset)
                }
                Int(big) =>
                  match bigint_to_nonneg_int(big, 2147483647) {
                    Some(idx) => {
                      let next_path = path.copy()
                      next_path[offset] = PlanPathIndex(idx)
                      self.resolve_projection_at(term, next_path, offset)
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
fn Evaluator::project_value_index_value(
  self : Evaluator,
  value : Value,
  idx : Int32,
) -> Value {
  match value {
    Bottom(_) => value
    List(l) =>
      if idx >= 0 && idx < l.elems.length() {
        l.elems[idx]
      } else {
        self.open_index_result(l.tail, idx)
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
      PlanPathIndex(idx) => cur = self.project_value_index_value(cur, idx)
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
                  Some(idx) => cur = self.project_value_index_value(cur, idx)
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
      PList(_)
      | PListTemplate(_, _, _)
      | PListSources(_)
      | PListClosed(_)
      | PConflict(_) => ()
      PClosed(inner, _) => work.push((inner, depth + 1))
      PChoice(arms, _) =>
        if arms.is_empty() {
          return Ok(false)
        } else {
          for arm in arms {
            work.push((arm.plan, depth + 1))
          }
        }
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
  self.plan_projection_supported_depth(plan_id, 0)
}

///|
fn Evaluator::plan_projection_supported_depth(
  self : Evaluator,
  plan_id : Int32,
  depth : Int32,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  let cur = self.plan_unwrap_bindings(plan_id)
  match self.plan_nodes[cur] {
    PProjection(target, path) =>
      if path.is_empty() {
        Ok(false)
      } else {
        let target_u = self.plan_unwrap_bindings(target)
        match self.plan_nodes[target_u] {
          PChoice(_, _) => Ok(true)
          _ =>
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
      }
    PChoice(arms, _) =>
      if arms.is_empty() {
        Ok(false)
      } else {
        for arm in arms {
          match self.plan_projection_supported_depth(arm.plan, depth + 1) {
            Err(v) => return Err(v)
            Ok(false) => return Ok(false)
            Ok(true) => ()
          }
        }
        Ok(true)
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
  let reduced_flat : Array[Int32] = []
  let mut close_reduced = false
  for id in raw_flat {
    let cur = self.plan_unwrap_bindings(id)
    match self.plan_nodes[cur] {
      PCloseArg(_) =>
        match self.demand_close_term(cur) {
          DemandCloseWaiting => reduced_flat.push(id)
          DemandCloseFailed(v) => {
            let res = match v {
              Bottom(errs) =>
                if has_resource_limit_error(errs) {
                  Err(v)
                } else {
                  self.close_failure_plan(v)
                }
              _ => self.close_failure_plan(v)
            }
            match res {
              Err(e) => return Err(e)
              Ok(cid) => {
                reduced_flat.push(cid)
                close_reduced = true
              }
            }
          }
          DemandCloseReady(pid) => {
            if pid != id {
              close_reduced = true
            }
            reduced_flat.push(pid)
          }
        }
      _ => reduced_flat.push(id)
    }
  }
  let raw_flat = if close_reduced { reduced_flat } else { raw_flat }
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
              if pid != id {
                changed = true
              }
            }
            ProjectionSlot(prep, si) =>
              match self.projection_slot_term(prep, si) {
                ProjectionTerms(pid) => {
                  expanded.push(pid)
                  if pid != id {
                    changed = true
                  }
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
  // Disjunctive choices at this semantic layer distribute over the
  // conjunction.  Bindings and projections have already been flattened, and
  // closure or lexical boundaries are never crossed here.
  let choice_positions : Array[Int32] = []
  let choice_term_arms : Array[Array[PlanChoiceArm]] = []
  let choice_term_groups : Array[Array[PlanChoiceGroupInfo]] = []
  let choice_term_decisions : Array[Array[Array[PlanChoiceDecision]]] = []
  for idx, id in flat {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match self.plan_nodes[id] {
      PChoice(arms, had_default) => {
        let flat_arms : Array[PlanChoiceArm] = []
        let had_ref : Ref[Bool] = { val: false, }
        match self.flatten_plan_choice_arms(id, flat_arms, had_ref) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        if flat_arms.is_empty() {
          return Err(bottom_err(ValueConflict, "empty disjunction"))
        }
        let meta = self.ensure_choice_meta(id, arms, had_default)
        if meta.arm_decisions.length() != flat_arms.length() {
          return Err(bottom_err(InvalidOp, "choice metadata arm mismatch"))
        }
        choice_positions.push(idx)
        choice_term_arms.push(flat_arms)
        choice_term_groups.push(meta.groups)
        choice_term_decisions.push(meta.arm_decisions)
      }
      _ => ()
    }
  }
  if !choice_positions.is_empty() {
    let limit = self.budget.limits().max_disjunction_branches
    let limit64 = limit.to_int64()
    let mut total : Int64 = 1
    for arms in choice_term_arms {
      let n = arms.length()
      if n <= 0 {
        return Err(bottom_err(ValueConflict, "empty disjunction"))
      }
      let n64 = n.to_int64()
      if total > limit64 / n64 {
        let prod = total * n64
        let actual : Int32 = if prod > 2147483647L {
          2147483647
        } else {
          prod.to_int()
        }
        return Err(
          bottom_err(
            ResourceLimit,
            LimitError::DisjunctionBranchesExceeded(actual, limit).message(),
          ),
        )
      }
      total = total * n64
    }
    let term_count = choice_term_arms.length()
    let all_groups : Array[PlanChoiceGroupInfo] = []
    let term_offsets : Array[Int32] = []
    for groups in choice_term_groups {
      term_offsets.push(all_groups.length())
      for g in groups {
        all_groups.push(g)
      }
    }
    let mut node_had_default = false
    for g in all_groups {
      if g.had_default {
        node_had_default = true
      }
    }
    let selected : Array[Int32] = Array::make(term_count, 0)
    let result_arms : Array[PlanChoiceArm] = []
    let result_decisions : Array[Array[PlanChoiceDecision]] = []
    let mut done = false
    while !done {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let decisions : Array[PlanChoiceDecision] = []
      for ti in 0..<term_count {
        let arm_idx = selected[ti]
        let offset = term_offsets[ti]
        for d in choice_term_decisions[ti][arm_idx] {
          decisions.push({
            group: offset + d.group,
            selected_default: d.selected_default,
            selected_has_mark: d.selected_has_mark,
          })
        }
      }
      let mut any_had = false
      let mut all_selected_default = true
      for d in decisions {
        if d.group >= 0 &&
          d.group < all_groups.length() &&
          all_groups[d.group].had_default {
          any_had = true
          if !d.selected_default {
            all_selected_default = false
          }
        }
      }
      let combo_is_default = any_had && all_selected_default
      let combo : Array[Int32] = []
      let mut ci = 0
      for fi, id in flat {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        if ci < choice_positions.length() && choice_positions[ci] == fi {
          combo.push(choice_term_arms[ci][selected[ci]].plan)
          ci += 1
        } else {
          combo.push(id)
        }
      }
      let mut same_set = combo.length() == flat.length()
      if same_set {
        for i in 0..<combo.length() {
          if combo[i] != flat[i] {
            same_set = false
            break
          }
        }
      }
      if same_set {
        return Err(bottom_err(ResourceLimit, "cyclic plan choice distribution"))
      }
      let result_pid = match self.normalize_meet(combo) {
        Err(v) => return Err(v)
        Ok(id) => id
      }
      let new_len = result_arms.length().to_int64() + 1
      if new_len > limit64 {
        let actual : Int32 = if new_len > 2147483647L {
          2147483647
        } else {
          new_len.to_int()
        }
        return Err(
          bottom_err(
            ResourceLimit,
            LimitError::DisjunctionBranchesExceeded(actual, limit).message(),
          ),
        )
      }
      result_arms.push({ plan: result_pid, is_default: combo_is_default, })
      result_decisions.push(decisions)
      let mut k = term_count
      let mut carry = true
      while k > 0 && carry {
        k -= 1
        selected[k] += 1
        if selected[k] < choice_term_arms[k].length() {
          carry = false
        } else {
          selected[k] = 0
        }
      }
      if carry {
        done = true
      }
    }
    if result_arms.is_empty() {
      return Err(bottom_err(ValueConflict, "empty disjunction"))
    }
    let pid = match self.alloc_plan(PChoice(result_arms, node_had_default)) {
      Err(v) => return Err(v)
      Ok(id) => id
    }
    let meta : PlanChoiceMeta = {
      groups: all_groups,
      arm_decisions: result_decisions,
    }
    self.plan_choice_meta.set(pid, meta)
    return Ok(pid)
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
      PList(_)
      | PListTemplate(_, _, _)
      | PListSources(_)
      | PListClosed(_)
      | PValue(List(_), _, _) => lists.push(id)
      _ => others.push(id)
    }
  }
  if !conflicts.is_empty() {
    return self.alloc_plan(PConflict(dedup_sorted_errors(conflicts)))
  }
  if lists.is_empty() {
    return self.alloc_conjunction(flat)
  }
  let list_pid = if lists.length() == 1 {
    lists[0]
  } else {
    match self.alloc_plan(PListSources(lists)) {
      Err(v) => return Err(v)
      Ok(id) => id
    }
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
      PValue(v, _, _) => {
        self.plan_node_class[cur] = if plan_value_is_struct(v) { 2 } else { 1 }
        ignore(stack_nodes.pop())
        ignore(stack_next.pop())
      }
      PList(_)
      | PListTemplate(_, _, _)
      | PListSources(_)
      | PListClosed(_)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_)
      | PProjection(_, _)
      | PChoice(_, _)
      | PCloseArg(_) => {
        self.plan_node_class[cur] = 1
        ignore(stack_nodes.pop())
        ignore(stack_next.pop())
      }
      PSelectedHost(roots, _) => {
        let idx = stack_next[top]
        if idx < roots.length() {
          let child = roots[idx]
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
      PClosed(inner, _) | PBinding(inner, _) | PShallowClosed(inner, _) =>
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
    PListTemplate(_, _, _) | PListSources(_) =>
      self.alloc_plan(PListClosed(plan_id))
    PListClosed(_) => Ok(plan_id)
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
    PValue(v, origin, owner_pkg) =>
      match v {
        Struct(sv) => {
          let names : Array[String] = []
          for f in sv.fields {
            if f.kind == Regular && !names.contains(f.name) {
              names.push(f.name)
            }
          }
          let closed_val : Value = match self.close_value_with_deferred(v) {
            Bottom(errs) if has_resource_limit_error(errs) =>
              return Err(Bottom(errs))
            cv => cv
          }
          match self.alloc_plan(PValue(closed_val, origin, owner_pkg)) {
            Err(e) => Err(e)
            Ok(id) => self.alloc_closed(id, names)
          }
        }
        _ => Ok(plan_id)
      }
    PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PClosed(_, _)
    | PConflict(_)
    | PProjection(_, _) => Ok(plan_id)
    PChoice(arms, had_default) => {
      let next_arms : Array[PlanChoiceArm] = []
      let mut changed = false
      for arm in arms {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match self.close_plan(arm.plan) {
          Err(v) => return Err(v)
          Ok(id) => {
            if id != arm.plan {
              changed = true
            }
            next_arms.push({ plan: id, is_default: arm.is_default, })
          }
        }
      }
      if changed {
        self.alloc_plan(PChoice(next_arms, had_default))
      } else {
        Ok(plan_id)
      }
    }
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
// A prepared shape contains only actual positions. Tail plans are factories
// for additional positions supplied by other constraints, never elements.
priv struct PreparedList {
  positions : Array[Int32]
  tails : Array[Int32]
  open_list : Bool
}

///|
priv enum ListPreparation {
  ListShape(PreparedList)
  ListWaiting
  ListFailure(Value)
  NotAListPlan
}

///|
fn Evaluator::force_list_term(self : Evaluator, id : Int32) -> Value {
  match self.materialize_plan_outcome(id) {
    PlanReady(v, _) => v
    PlanPending => {
      self.plan_pending = true
      bottom_err(CycleError, "unresolved list dependency")
    }
  }
}

///|
fn Evaluator::prepare_list(self : Evaluator, pid : Int32) -> ListPreparation {
  let id = self.plan_unwrap_bindings(pid)
  match self.budget.consume_step() {
    Err(e) => return ListFailure(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if self.list_shapes.get(id) is Some(shape) {
    return ListShape(shape)
  }
  if self.list_building.contains(id) {
    return ListWaiting
  }
  match self.budget.enter_depth() {
    Err(e) => return ListFailure(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  self.list_building.set(id, true)
  let saved = self.plan_pending
  self.plan_pending = false
  let result = self.prepare_list_inner(id)
  let pending = self.plan_pending
  self.plan_pending = saved
  self.list_building.remove(id)
  self.budget.leave_depth()
  if result is ListFailure(v) && plan_embed_value_is_resource_error(v) {
    return result
  }
  if pending {
    return ListWaiting
  }
  if result is ListShape(shape) {
    self.list_shapes.set(id, shape)
  }
  result
}

///|
fn Evaluator::prepare_list_inner(
  self : Evaluator,
  id : Int32,
) -> ListPreparation {
  match self.plan_nodes[id] {
    PList(positions) => ListShape({ positions, tails: [], open_list: false, })
    PListTemplate(scope, expr, pkg) => {
      guard expr is List(elems, tail, open_list, _) else { return NotAListPlan }
      let saved = self.current_pkg_id
      self.current_pkg_id = pkg
      let res = self.expand_list_template(scope, elems, tail, open_list)
      self.current_pkg_id = saved
      match res {
        Ok(shape) => ListShape(shape)
        Err(v) => ListFailure(v)
      }
    }
    PListSources(ids) => self.meet_list_shapes(ids)
    PListClosed(inner) => {
      let result = self.prepare_list(inner)
      guard result is ListShape(shape) else { return result }
      let positions = []
      let tails = []
      for pair in [(shape.positions, positions), (shape.tails, tails)] {
        for term in pair.0 {
          match self.close_plan(term) {
            Ok(child) => pair.1.push(child)
            Err(v) => return ListFailure(v)
          }
        }
      }
      ListShape({ positions, tails, open_list: shape.open_list, })
    }
    PProjection(target, path) => {
      let res = self.resolve_projection(target, path)
      let resolved = match res {
        ProjectionSlot(prep, si) => self.projection_slot_term(prep, si)
        _ => res
      }
      match resolved {
        ProjectionTerms(pid) => self.prepare_list(pid)
        ProjectionPending => ListWaiting
        ProjectionFailed(v) => ListFailure(v)
        _ => NotAListPlan
      }
    }
    PValue(List(l), origin, pkg) => {
      let positions = []
      for v in l.elems {
        match self.plan_term_for_value(v, origin, pkg) {
          Err(v) => return ListFailure(v)
          Ok(i) => positions.push(i)
        }
      }
      let tails = []
      if l.tail is Some(v) {
        match self.plan_term_for_value(v, origin, pkg) {
          Err(v) => return ListFailure(v)
          Ok(i) => tails.push(i)
        }
      }
      ListShape({ positions, tails, open_list: l.tail is Some(_), })
    }
    PConflict(errs) => ListFailure(Bottom(errs))
    PChoice(_, _) =>
      match self.resolve_selector_target(id, PlanSelectForProjection) {
        SelectorTargetSelected(pid) => self.prepare_list(pid)
        SelectorTargetEquivalent(candidates, had_default) => {
          let _ = (candidates, had_default)
          NotAListPlan
        }
        SelectorTargetPending => ListWaiting
        SelectorTargetFailed(v) => ListFailure(v)
      }
    _ => NotAListPlan
  }
}

///|
fn Evaluator::meet_list_shapes(
  self : Evaluator,
  ids : Array[Int32],
) -> ListPreparation {
  let shapes = []
  let mut min_len = 0
  let mut exact = -1
  for id in ids {
    let result = self.prepare_list(id)
    guard result is ListShape(shape) else { return result }
    let n = shape.positions.length()
    if n > min_len {
      min_len = n
    }
    if !shape.open_list {
      if exact < 0 || n < exact {
        exact = n
      }
    }
    shapes.push(shape)
  }
  if exact >= 0 && exact < min_len {
    return ListFailure(
      bottom_err(
        ValueConflict,
        "incompatible list lengths: \{exact} and \{min_len}",
      ),
    )
  }
  let positions = []
  for i in 0..<min_len {
    let terms = []
    for shape in shapes {
      match self.budget.consume_step() {
        Err(e) => return ListFailure(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      if i < shape.positions.length() {
        terms.push(shape.positions[i])
      } else {
        for t in shape.tails {
          terms.push(t)
        }
      }
    }
    match self.combine_plan_ids(terms) {
      Err(v) => return ListFailure(v)
      Ok(id) => positions.push(id)
    }
  }
  let tails = []
  if exact < 0 {
    for shape in shapes {
      for t in shape.tails {
        tails.push(t)
      }
    }
  }
  ListShape({ positions, tails, open_list: exact < 0, })
}

///|
// Iteration needs the shape and bindings, not the values of unused elements.
fn Evaluator::list_control_source(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
) -> (Value, Array[Int32]?) {
  match self.plan_term_for_expr(scope, expr) {
    Err(v) => return (v, None)
    Ok(Some(id)) =>
      match self.prepare_list(id) {
        ListShape(shape) =>
          return (
            List({
              elems: Array::make(shape.positions.length(), Top),
              tail: None,
            }),
            Some(shape.positions),
          )
        ListFailure(v) => return (v, None)
        ListWaiting => {
          self.plan_pending = true
          return (bottom_err(CycleError, "list shape pending"), None)
        }
        NotAListPlan => ()
      }
    Ok(None) => ()
  }
  (self.resolve_for_op(self.eval_expr_in_scope(scope, expr)), None)
}

///|
fn Evaluator::materialize_plan_list(
  self : Evaluator,
  shape : PreparedList,
  owner~ : FieldGroup? = None,
) -> PlanOutcome {
  let frame : ListForceFrame = {
    owner,
    shape,
    active: Map([]),
    ready: Map([]),
  }
  self.list_frames.push(frame)
  let result = self.force_list_contents(frame)
  ignore(self.list_frames.pop())
  result
}

///|
priv struct ListForceFrame {
  owner : FieldGroup?
  shape : PreparedList
  active : Map[Int32, PlanSupportFrame]
  ready : Map[Int32, Value]
}

///|
fn Evaluator::force_list_position(
  self : Evaluator,
  frame : ListForceFrame,
  i : Int32,
) -> PlanOutcome {
  if frame.ready.get(i) is Some(v) {
    return PlanReady(v, self.new_scope(None))
  }
  if frame.active.get(i) is Some(support) {
    let v = support.value[0]
    if plan_provisional_support(v) {
      return PlanReady(v, self.new_scope(None))
    }
    return PlanPending
  }
  let support : PlanSupportFrame = { ctx_id: 0, root: i, value: [Top], }
  frame.active.set(i, support)
  self.plan_support_stack.push(support)
  let result = self.materialize_plan_outcome(frame.shape.positions[i])
  ignore(self.plan_support_stack.pop())
  frame.active.remove(i)
  if result is PlanReady(v, _) && !v.is_bottom() {
    frame.ready.set(i, v)
  }
  result
}

///|
fn Evaluator::force_list_contents(
  self : Evaluator,
  frame : ListForceFrame,
) -> PlanOutcome {
  let shape = frame.shape
  let elem_ids = shape.positions
  let values : Array[Value] = []
  let errs : Array[CueError] = []
  for i in 0..<elem_ids.length() {
    match self.budget.check_output_bytes(values.length() + 1) {
      Err(e) =>
        return PlanReady(
          bottom_err(ResourceLimit, e.message()),
          self.new_scope(None),
        )
      Ok(_) => ()
    }
    match self.force_list_position(frame, i) {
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
  let tail = if shape.open_list {
    let mut merged : Value = Top
    for t in shape.tails {
      let (v, trapped) = self.budget.with_matcher_fatal_trap(fn() {
        self.unify_with_deferred(merged, self.force_list_term(t))
      })
      merged = self.budget.mark_deferred_matcher_fatal(v, trapped)
      if plan_embed_value_is_resource_error(merged) {
        return PlanReady(merged, self.new_scope(None))
      }
    }
    Some(merged)
  } else {
    None
  }
  PlanReady(List({ elems: values, tail, }), self.new_scope(None))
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
          FieldAlias(field_scope, tkind, tname) =>
            if tkind == Regular &&
              plan_scope_ids.contains(field_scope.id) &&
              find_field_group(field_scope, tkind, tname) is Some(_) {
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
      match find_field_group(sc, Regular, name) {
        Some(_) => ()
        None => return Ok(PNone)
      }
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
  let slot_value_units : Array[Array[Int32]] = []
  let cache : Map[String, Int32] = Map([])
  for si in 0..<n {
    let g = slot_groups[si]
    let targets : Array[Int32] = []
    let pieces : Array[(Scope, @syntax.Expr)] = []
    let value_units : Array[Int32] = []
    for entry in g.entries {
      match entry.payload {
        FieldValue(value, origin, owner_pkg) => {
          let raw = match self.plan_term_for_value(value, origin, owner_pkg) {
            Err(v) => return Err(v)
            Ok(id) => id
          }
          let pid = if entry.scope.close_field_values {
            match self.close_plan(raw) {
              Err(v) => return Err(v)
              Ok(id) => id
            }
          } else {
            raw
          }
          value_units.push(pid)
        }
        FieldExpr(expr) => {
          let operands : Array[@syntax.Expr] = []
          match self.flatten_plan_and_operands(expr, operands) {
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
              Some(ti) if slot_groups[ti].constraint != Optional =>
                targets.push(ti)
              _ => pieces.push((entry.scope, operand))
            }
          }
        }
      }
    }
    slot_direct_targets.push(targets)
    slot_pieces.push(pieces)
    slot_value_units.push(value_units)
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
  for units in slot_value_units {
    if !units.is_empty() {
      all_struct_pieces = false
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
        match self.plan_close_entry_expr(pscope, raw_pid) {
          Err(v) => return Err(v)
          Ok(id) => id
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
    for vid in slot_value_units[m] {
      own_units[root].push({ plan: vid, deps: [], })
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
      PShallowClosed(inner, names) => {
        closed_sets.push(names)
        stack.push((inner, uc))
      }
      PSelectedHost(roots, _) => {
        let count = roots.length()
        for idx in 0..<count {
          stack.push((roots[count - 1 - idx], uc))
        }
      }
      PValue(v, _, _) => if plan_value_is_struct(v) { participants.push(pid) }
      PList(_)
      | PListTemplate(_, _, _)
      | PListSources(_)
      | PListClosed(_)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_)
      | PProjection(_, _)
      | PChoice(_, _)
      | PCloseArg(_) => ()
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
              match entry.payload {
                FieldExpr(expr) =>
                  match
                    self.expand_plan_embed_value(
                      entry.scope,
                      expr,
                      owner_pkg_id,
                      slot_groups,
                      slot_owner_scopes,
                      slot_index,
                      plan_scope_ids,
                    ) {
                    Err(v) => return Err(v)
                    Ok(_) => ()
                  }
                FieldValue(_, _, _) => ()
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
  pscope.owner_pkg_id = owner_pkg_id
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
  self.materialize_candidate_result(plan_id).outcome
}

///|
fn Evaluator::materialize_candidate_result(
  self : Evaluator,
  plan_id : Int32,
) -> PlanEvalResult {
  match self.budget.consume_step() {
    Err(e) =>
      return plan_eval_plain(
        PlanReady(bottom_err(ResourceLimit, e.message()), self.new_scope(None)),
      )
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) =>
      return plan_eval_plain(
        PlanReady(bottom_err(ResourceLimit, e.message()), self.new_scope(None)),
      )
    Ok(_) => ()
  }
  self.plan_eval_depth += 1
  let res = self.materialize_plan_inner_result(plan_id)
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
fn Evaluator::materialize_plan_inner_result(
  self : Evaluator,
  plan_id : Int32,
) -> PlanEvalResult {
  match self.plan_nodes[plan_id] {
    PTop => return plan_eval_plain(PlanReady(Top, self.new_scope(None)))
    PConflict(errs) =>
      return plan_eval_plain(PlanReady(Bottom(errs), self.new_scope(None)))
    PValue(v, _, _) =>
      return plan_eval_plain(PlanReady(v, self.new_scope(None)))
    PChoice(arms, had_default) =>
      return plan_eval_plain(
        self.materialize_plan_choice_node(plan_id, arms, had_default),
      )
    PCloseArg(arg_plan) =>
      return plan_eval_plain(self.materialize_close_argument_plan(arg_plan))
    PSelectedHost(roots, path) =>
      return self.materialize_selected_host_roots(roots, path)
    PBinding(inner, _) => return self.materialize_candidate_result(inner)
    PProjection(target, path) =>
      return plan_eval_plain(self.materialize_projection(target, path))
    PExpr(scope, expr) => {
      let prev_pending = self.plan_pending
      self.plan_pending = false
      let v = self.eval_expr_in_scope(scope, expr)
      let hit_pending = self.plan_pending
      self.plan_pending = prev_pending
      if hit_pending {
        return plan_eval_plain(PlanPending)
      }
      return plan_eval_plain(PlanReady(v, self.new_scope(None)))
    }
    PExprClose(scope, expr) => {
      let prev_pending = self.plan_pending
      self.plan_pending = false
      let v = self.eval_expr_in_scope(scope, expr)
      let hit_pending = self.plan_pending
      self.plan_pending = prev_pending
      if hit_pending {
        return plan_eval_plain(PlanPending)
      }
      let finalized = if !v.is_bottom() {
        self.close_value_with_deferred(v)
      } else {
        v
      }
      return plan_eval_plain(PlanReady(finalized, self.new_scope(None)))
    }
    PList(_) | PListTemplate(_, _, _) | PListSources(_) | PListClosed(_) =>
      return plan_eval_plain(
        match self.prepare_list(plan_id) {
          ListShape(shape) => self.materialize_plan_list(shape)
          ListWaiting => PlanPending
          ListFailure(v) => PlanReady(v, self.new_scope(None))
          NotAListPlan =>
            PlanReady(
              bottom_err(InvalidOp, "invalid list contributor"),
              self.new_scope(None),
            )
        },
      )
    PConjunction(ids) =>
      match self.plan_is_struct_like(plan_id) {
        Err(v) => return plan_eval_plain(PlanReady(v, self.new_scope(None)))
        Ok(true) => ()
        Ok(false) =>
          return plan_eval_plain(self.materialize_plan_mixed_conjunction(ids))
      }
    _ => ()
  }
  self.materialize_struct_result([plan_id])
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
  let mut has_close_arg = false
  for id in flat_ids {
    match self.plan_nodes[self.plan_unwrap_bindings(id)] {
      PCloseArg(_) => has_close_arg = true
      _ => ()
    }
  }
  if has_close_arg {
    let next_ids : Array[Int32] = []
    let mut close_changed = false
    for id in flat_ids {
      let cur = self.plan_unwrap_bindings(id)
      match self.plan_nodes[cur] {
        PCloseArg(_) =>
          match self.demand_close_term(cur) {
            DemandCloseWaiting => return PlanPending
            DemandCloseFailed(v) =>
              match v {
                Bottom(errs) if has_resource_limit_error(errs) =>
                  return PlanReady(v, self.new_scope(None))
                _ =>
                  match self.close_failure_plan(v) {
                    Err(e) => return PlanReady(e, self.new_scope(None))
                    Ok(cid) => {
                      next_ids.push(cid)
                      close_changed = true
                    }
                  }
              }
            DemandCloseReady(pid) => {
              next_ids.push(pid)
              close_changed = true
            }
          }
        _ => next_ids.push(id)
      }
    }
    if close_changed {
      match self.normalize_meet(next_ids) {
        Err(v) => return PlanReady(v, self.new_scope(None))
        Ok(npid) => return self.materialize_plan_outcome(npid)
      }
    }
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
  scope_pkgs : Map[Int32, Int32]
  closed_rules : Array[AllowedSet]
  patterns : Array[PatternConstraint]
  value_patterns : Array[PatternConstraint]
  raw_patterns : Array[RawPattern]
  value_deferred_ids : Array[Int32]
  embed_values : Array[Value]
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
  let parts = match self.collect_plan_instance_parts(root_ids) {
    Err(v) => return PreparedErr(v, self.new_scope(None))
    Ok(p) => p
  }
  let (participants, closed_pids, boundaries, participant_selections) = parts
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
  let solution = match
    self.solve_plan_sources(participants, closed_pids, participant_selections) {
    Err(v) => return PreparedErr(v, self.new_scope(None))
    Ok(s) => s
  }
  if !solution.errors.is_empty() {
    return PreparedErr(
      Bottom(dedup_sorted_errors(solution.errors)),
      self.new_scope(None),
    )
  }
  let closed_rules = match
    self.collect_closed_rules(
      participants,
      boundaries,
      solution.view,
      solution.results,
      participant_selections,
    ) {
    Err(v) => return PreparedErr(v, self.new_scope(None))
    Ok(r) => r
  }
  for rule in solution.view.value_closed_rules {
    if !closed_rules.contains(rule) {
      closed_rules.push(rule)
    }
  }
  let embed_values : Array[Value] = []
  for spec in solution.view.sources {
    match solution.results.get(spec.key) {
      Some(r) =>
        for v in r.embed_values {
          embed_values.push(v)
        }
      None => ()
    }
  }
  let view = solution.view
  let result_scope = self.new_scope(None)
  for group in view.slot_groups {
    result_scope.fields.push(group)
    add_lexical_field(result_scope, group.kind, group.name)
  }
  let id = self.next_plan_instance_id
  self.next_plan_instance_id += 1
  let prev_active = self.plan_active_instance_id
  self.plan_active_instance_id = id
  let ctx_result = self.build_plan_context(
    view.slot_groups,
    view.slot_index,
    view.plan_scope_ids,
  )
  self.plan_active_instance_id = prev_active
  let ctx_id = match ctx_result {
    Err(v) => return PreparedErr(v, result_scope)
    Ok(cid) => cid
  }
  PreparedReady({
    id,
    slot_groups: view.slot_groups,
    slot_owner_scopes: view.slot_owner_scopes,
    slot_index: view.slot_index,
    result_scope,
    scope_pkgs: view.scope_pkgs.copy(),
    closed_rules,
    patterns: solution.patterns,
    value_patterns: view.value_patterns.copy(),
    raw_patterns: solution.raw_patterns,
    value_deferred_ids: view.value_deferred_ids.copy(),
    embed_values,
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
  let group = prep.slot_groups[si]
  if group.constraint == Optional {
    return PlanReady(
      bottom_err(UndefinedRef, "optional field `\{group.name}` is not present"),
      prep.result_scope,
    )
  }
  let prev_pending = self.plan_pending
  self.plan_pending = false
  let value = self.eval_field_group(prep.slot_owner_scopes[si], group, None)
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
  let local_deferred : Array[DeferredOptField] = []
  for si, group in prep.slot_groups {
    match self.budget.consume_step() {
      Err(e) =>
        return PlanReady(
          bottom_err(ResourceLimit, e.message()),
          prep.result_scope,
        )
      Ok(_) => ()
    }
    let owner_scope = prep.slot_owner_scopes[si]
    let slot_pkg = match prep.scope_pkgs.get(owner_scope.id) {
      Some(pkg) => pkg
      None => owner_scope.owner_pkg_id
    }
    let foreign_hidden = (group.kind == Hidden || group.kind == HiddenDef) &&
      slot_pkg != self.current_pkg_id
    let prev_pending = self.plan_pending
    self.plan_pending = false
    let raw_value = if group.constraint == Optional {
      self.eval_field_rhs_for_constraint(Optional, group.name, fn() {
        self.eval_field_group(owner_scope, group, None)
      })
    } else {
      self.eval_field_group(owner_scope, group, None)
    }
    let hit_pending = self.plan_pending
    self.plan_pending = prev_pending
    if hit_pending {
      return PlanPending
    }
    match raw_value {
      Bottom(errs) if has_resource_limit_error(errs) =>
        return PlanReady(Bottom(errs), prep.result_scope)
      _ => ()
    }
    let mut value = raw_value
    if group.constraint == Optional && self.has_active_def() {
      match self.inspect_optional_cycle(value) {
        HasResourceLimit(errs) =>
          return PlanReady(Bottom(errs), prep.result_scope)
        DeferredCycle => {
          if !foreign_hidden {
            local_deferred.push({
              name: group.name,
              kind: group.kind,
              entries: group.entries.copy(),
              owner_pkg_id: slot_pkg,
            })
          }
          value = Top
        }
        NoCycle => ()
      }
    }
    if !foreign_hidden {
      local_fields.push({
        name: group.name,
        kind: group.kind,
        constraint: group.constraint,
        value,
      })
    }
  }
  let deferred_ids : Array[Int32] = prep.value_deferred_ids.copy()
  match self.register_deferred_opt_id(local_deferred) {
    Some(id) => deferred_ids.push(id)
    None => ()
  }
  match self.register_aliased_patterns_id(prep.raw_patterns) {
    Some(id) => deferred_ids.push(id)
    None => ()
  }
  let merged0 = merge_struct_fields_and_patterns(
    local_fields,
    prep.value_patterns,
    prep.raw_patterns,
    self,
    prep.closed_rules,
    false,
    deferred_ids,
  )
  let merged = match merged0 {
    Struct(s) => self.expand_deferred_on_struct(s)
    _ => merged0
  }
  let mut final_value = if !prep.patterns.is_empty() {
    match merged {
      Struct(s) => {
        let combined : Array[PatternConstraint] = prep.patterns.copy()
        for p in s.patterns {
          combined.push(p)
        }
        match dedup_patterns_preserving_deferred(combined, self.budget) {
          Ok(ps) => Struct({ ..s, patterns: ps, })
          Err(rl) => Bottom([rl])
        }
      }
      _ => merged
    }
  } else {
    merged
  }
  if !prep.embed_values.is_empty() {
    let has_local_shape = !local_fields.is_empty() ||
      !prep.patterns.is_empty() ||
      !prep.raw_patterns.is_empty() ||
      !prep.closed_rules.is_empty()
    let mut acc : Value = if has_local_shape { final_value } else { Top }
    for v in prep.embed_values {
      match self.budget.consume_step() {
        Err(e) =>
          return PlanReady(
            bottom_err(ResourceLimit, e.message()),
            prep.result_scope,
          )
        Ok(_) => ()
      }
      acc = if acc is Top { v } else { self.unify_with_deferred(acc, v) }
      match acc {
        Bottom(errs) if has_resource_limit_error(errs) =>
          return PlanReady(Bottom(errs), prep.result_scope)
        _ => ()
      }
    }
    final_value = acc
  }
  PlanReady(final_value, prep.result_scope)
}

///|
fn Evaluator::materialize_plan_struct_roots(
  self : Evaluator,
  root_ids : Array[Int32],
) -> PlanOutcome {
  self.materialize_struct_result(root_ids).outcome
}

///|
fn Evaluator::materialize_struct_result(
  self : Evaluator,
  root_ids : Array[Int32],
) -> PlanEvalResult {
  self.materialize_struct_result_impl(root_ids, None)
}

///|
fn Evaluator::materialize_struct_probe_result(
  self : Evaluator,
  root_ids : Array[Int32],
) -> (PlanEvalResult, Bool) {
  let fork_flag : Ref[Bool] = { val: false, }
  let res = self.materialize_struct_result_impl(root_ids, Some(fork_flag))
  (res, fork_flag.val)
}

///|
fn Evaluator::materialize_struct_result_impl(
  self : Evaluator,
  root_ids : Array[Int32],
  fork_flag : Ref[Bool]?,
) -> PlanEvalResult {
  match self.budget.enter_depth() {
    Err(e) =>
      return plan_eval_plain(
        PlanReady(bottom_err(ResourceLimit, e.message()), self.new_scope(None)),
      )
    Ok(_) => ()
  }
  let saved_selection = self.plan_choice_selection
  let saved_request = self.plan_choice_request
  self.plan_choice_request = None
  let outcome = match self.prepare_plan_instance_roots(root_ids) {
    PreparedErr(v, scope) => PlanReady(v, scope)
    PreparedReady(prep) => self.force_prepared_instance(prep)
  }
  let req = self.plan_choice_request
  self.plan_choice_request = None
  let result = match outcome {
    PlanReady(v, scope) =>
      match v {
        Bottom(errs) if has_resource_limit_error(errs) =>
          plan_eval_plain(PlanReady(Bottom(errs), scope))
        _ =>
          match req {
            Some(r) => {
              match fork_flag {
                Some(flag) => flag.val = true
                None => ()
              }
              self.materialize_plan_struct_choice_fork_result(root_ids, r)
            }
            None => plan_eval_plain(PlanReady(v, scope))
          }
      }
    PlanPending =>
      match req {
        Some(r) => {
          match fork_flag {
            Some(flag) => flag.val = true
            None => ()
          }
          self.materialize_plan_struct_choice_fork_result(root_ids, r)
        }
        None => plan_eval_plain(PlanPending)
      }
  }
  self.plan_choice_selection = saved_selection
  self.plan_choice_request = saved_request
  self.budget.leave_depth()
  result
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
    match entry.payload {
      FieldExpr(_) =>
        match self.plan_entry_term_closed(entry, [], cache) {
          Ok(Some(pid)) => plans.push(pid)
          Ok(None) => delayed.push(entry)
          Err(v) => return Err(v)
        }
      FieldValue(_, _, _) =>
        match self.plan_entry_term_closed(entry, [], cache) {
          Ok(Some(pid)) => plans.push(pid)
          Ok(None) => ()
          Err(v) => return Err(v)
        }
    }
  }
  if plans.is_empty() {
    return Ok(None)
  }
  for entry in delayed {
    let planned = match self.plan_entry_or_expr(entry, cache) {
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
    if fg.entries[0].payload is FieldExpr(expr) {
      match unwrap_plan_parens(expr) {
        Struct(decls, span) =>
          if plan_expr_is_pure_value(Struct(decls, span)) {
            return None
          }
        List(_, _, _, _) => ()
        Binary(And, _, _, _) if fg.kind == Regular &&
          !fg.entries[0].scope.close_field_values => ()
        Binary(Or, _, _, _) => ()
        Unary(Default, _, _) => ()
        Ident(_, Def, _) | Ident(_, HiddenDef, _) => ()
        Call(callee, args, _) if args.length() == 1 &&
          plan_callee_is_close(callee) &&
          !is_bound_in_scope(fg.entries[0].scope, "close", Regular) => ()
        _ => return None
      }
    }
  }
  let cache : Map[String, Int32] = Map([])
  let plans : Array[Int32] = []
  for entry in fg.entries {
    match self.plan_entry_term_closed(entry, [], cache) {
      Err(v) => return Some(v)
      Ok(None) =>
        if fg.entries.length() == 1 {
          return None
        } else {
          let planned = match self.plan_entry_or_expr(entry, cache) {
            Err(v) => return Some(v)
            Ok(pid) => pid
          }
          match self.plan_close_entry_expr(entry.scope, planned) {
            Err(v) => return Some(v)
            Ok(pid) => plans.push(pid)
          }
        }
      Ok(Some(pid)) => plans.push(pid)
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
  let outcome = match self.plan_nodes[self.plan_unwrap_bindings(root)] {
    PList(_) | PListTemplate(_, _, _) | PListSources(_) | PListClosed(_) =>
      match self.prepare_list(root) {
        ListShape(shape) => self.materialize_plan_list(shape, owner=Some(fg))
        ListFailure(v) => return Some(v)
        ListWaiting => PlanPending
        NotAListPlan => return None
      }
    _ => self.materialize_plan_outcome(root)
  }
  match outcome {
    PlanReady(value, _) => Some(value)
    PlanPending =>
      Some(bottom_err(CycleError, "cyclic reference involving `\{fg.name}`"))
  }
}

///|
priv enum PlanSourceKind {
  PlanSourceProjection(@syntax.Expr)
  PlanSourceComp(Array[@syntax.Clause], Array[@syntax.Decl], @syntax.Span)
  PlanSourceDynamic(
    @syntax.FieldLabel,
    @syntax.FieldConstraint,
    @syntax.Expr,
    @syntax.Span,
  )
  PlanSourcePattern(String?, @syntax.Expr, @syntax.Expr, @syntax.Span)
}

///|
priv enum PlanIterSelector {
  PlanIterWhole
  PlanIterField(FieldKey)
  PlanIterIndex(Int32)
}

///|
priv struct PlanScopeSourceStep {
  bindings : Array[(String, Value)]
  source_expr : @syntax.Expr
  selector : PlanIterSelector
  value_name : String
  owner_pkg : Int32
  under_closed : Bool
  identity : String
  source_parent_depth : Int32
  source_env_base_steps : Array[PlanScopeStep]
  source_env_extra_steps : Array[PlanScopeStep]
  source_env_absolute : Bool
  source_projection : PlanListProjectionRef?
}

///|
priv struct PlanAliasSource {
  steps : Array[PlanScopeStep]
  parent_depth : Int32
  expr : @syntax.Expr
  selector : PlanIterSelector
  owner_pkg : Int32
  under_closed : Bool
  identity : String
}

///|
priv enum PlanScopeStep {
  PlanScopeAliases(Array[(String, Value)])
  PlanScopeFieldAliases(Array[(String, @syntax.IdentKind, String)])
  PlanScopeBody(PlanBodyScope)
  PlanScopeSource(PlanScopeSourceStep)
}

///|
priv struct PlanListProjectionRef {
  root : @syntax.Expr
  steps : Array[PlanScopeStep]
  parent_depth : Int32
  path : Array[PlanEmbedPathSeg]
  elem_index : Int32
  owner_pkg : Int32
  under_closed : Bool
  identity : String
}

///|
priv struct PlanResolvedElemSource {
  expr : @syntax.Expr
  alias_steps : Array[PlanScopeStep]
  alias_parent_depth : Int32
  source_parent_depth : Int32
  source_base_steps : Array[PlanScopeStep]
  source_extra_steps : Array[PlanScopeStep]
  source_env_absolute : Bool
  owner_pkg : Int32
  under_closed : Bool
  identity : String
  projection : PlanListProjectionRef?
}

///|
priv enum PlanBodyParent {
  PlanParentCurrent
  PlanParentFieldOwner(FieldKey)
  PlanParentLetBinding(String)
  PlanParentAliasTarget(String)
}

///|
priv struct PlanBodyField {
  decl_idx : Int32
  kind : @syntax.IdentKind
  name : String
  constraint : @syntax.FieldConstraint
  expr : @syntax.Expr
  alias_name : String?
  lexical : Bool
}

///|
priv struct PlanBodyScope {
  key : String
  owner_pkg : Int32
  under_closed : Bool
  parent : PlanBodyParent
  static_fields : Array[PlanBodyField]
  lets : Array[(String, @syntax.Expr)]
}

///|
priv struct PlanYieldRule {
  fields : Array[String]
  patterns : Array[Value]
  boundary : String
}

///|
priv struct PlanYieldGroup {
  group_id : String
  parent_yield : String?
  yield_id : String
  fields : Array[String]
  rejected_fields : Array[String]
  rules : Array[PlanYieldRule]
}

///|
priv struct PlanActiveClosed {
  mut any : Bool
  mut pending : Bool
  rules : Array[Array[String]]
  rule_patterns : Array[Array[Value]]
  rule_owners : Array[String]
  rule_boundaries : Array[String]
  yield_groups : Array[PlanYieldGroup]
}

///|
priv struct SourceSpec {
  key : String
  participant : Int32
  owner_pkg : Int32
  under_closed : Bool
  scope : Scope
  kind : PlanSourceKind
}

///|
priv struct PlanContribution {
  source_key : String
  spec_key : String
  steps : Array[PlanScopeStep]
  kind : @syntax.IdentKind
  name : String
  constraint : @syntax.FieldConstraint
  expr : @syntax.Expr
  owner_pkg : Int32
  lexical : Bool
  dynamic_key : Bool
  pattern_generated : Bool
}

///|
priv struct PlanResolvedFieldMeta {
  key : FieldKey
  constraint : @syntax.FieldConstraint
  signature : String
}

///|
priv enum PlanEmbedPathSeg {
  PlanEmbedPathField(FieldKey)
  PlanEmbedPathIndex(Int32)
  PlanEmbedPathDynamic(@syntax.Expr, Array[PlanScopeStep], Int32)
  PlanEmbedPathListElem(Int32)
}

///|
priv struct PlanEmbedParsed {
  root : @syntax.Expr
  steps : Array[PlanScopeStep]
  steps_parent_depth : Int32
  path : Array[PlanEmbedPathSeg]
  closes : Array[Int32]
}

///|
priv struct PlanEmbedSourceDesc {
  source_key : String
  spec_key : String
  steps : Array[PlanScopeStep]
  steps_parent_depth : Int32
  expr : @syntax.Expr
  path : Array[PlanEmbedPathSeg]
  closes : Array[Int32]
  owner_pkg : Int32
  under_closed : Bool
  lexical : Bool
  identity : String
  fallback_value : Value?
  fallback_origin : FieldValueOrigin
  resolved_fields : Array[PlanResolvedFieldMeta]
  closed : Bool
}

///|
priv struct PlanValueContribution {
  source_key : String
  spec_key : String
  field_key : FieldKey
  constraint : @syntax.FieldConstraint
  value : Value
  origin : FieldValueOrigin
  steps : Array[PlanScopeStep]
  lexical : Bool
  dynamic_key : Bool
  identity : String
}

///|
priv struct SourceResult {
  contributions : Array[PlanContribution]
  value_contributions : Array[PlanValueContribution]
  embed_sources : Array[PlanEmbedSourceDesc]
  patterns : Array[PatternConstraint]
  raw_patterns : Array[RawPattern]
  embed_values : Array[Value]
  reads : Array[String]
  writes : Array[String]
  errors : Array[CueError]
  mut pending : Bool
  mut closed_any : Bool
  mut yield_groups : Array[PlanYieldGroup]
}

///|
priv struct PlanSourceView {
  slot_groups : Array[FieldGroup]
  slot_owner_scopes : Array[Scope]
  slot_index : Map[String, Int32]
  plan_scope_ids : Map[Int32, Bool]
  sources : Array[SourceSpec]
  closed_flags : Array[Bool]
  static_entry_counts : Array[Int32]
  injected_entries : Map[String, Array[(String, Scope, @syntax.Expr)]]
  body_scopes : Map[String, Scope]
  contribution_entries : Map[String, (Int32, Int32)]
  scope_pkgs : Map[Int32, Int32]
  value_patterns : Array[PatternConstraint]
  value_closed_rules : Array[AllowedSet]
  value_deferred_ids : Array[Int32]
  plan_source_aliases : Map[String, PlanAliasSource]
  plan_alias_projections : Map[String, PlanListProjectionRef]
  list_roots : Map[String, Int32]
  participant_selections : Array[Array[(String, Int32)]]
}

///|
fn plan_source_has_special(expr : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(expr) {
    Struct(decls, _) => plan_struct_has_special(decls)
    Binary(And, l, r, _) =>
      plan_source_has_special(l) || plan_source_has_special(r)
    _ => false
  }
}

///|
fn plan_struct_has_special(decls : Array[@syntax.Decl]) -> Bool {
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) =>
              return true
            _ => ()
          }
        }
      Comprehension(_, _, _) => return true
      Embed(expr, _, _) => if plan_source_has_special(expr) { return true }
      _ => ()
    }
  }
  false
}

///|
fn plan_collect_expr_idents(
  expr : @syntax.Expr,
  out : Map[String, Bool],
) -> Unit {
  let stack : Array[@syntax.Expr] = [expr]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    match cur {
      Ident(name, Regular, _) => if !out.contains(name) { out.set(name, true) }
      Unary(_, inner, _) => stack.push(inner)
      Binary(_, l, r, _) => {
        stack.push(l)
        stack.push(r)
      }
      Paren(inner, _) | Alias(_, inner, _) => stack.push(inner)
      Selector(t, _, _) => stack.push(t)
      Index(t, i, _) => {
        stack.push(t)
        stack.push(i)
      }
      Slice(t, lo, hi, _) => {
        stack.push(t)
        match lo {
          Some(e) => stack.push(e)
          None => ()
        }
        match hi {
          Some(e) => stack.push(e)
          None => ()
        }
      }
      Call(c, args, _) => {
        stack.push(c)
        for a in args {
          stack.push(a)
        }
      }
      StringInterp(parts, _) =>
        for p in parts {
          match p {
            Text(_) => ()
            Expr(e) => stack.push(e)
          }
        }
      BytesInterp(parts, _) =>
        for p in parts {
          match p {
            BytesChunk(_) => ()
            Expr(e) => stack.push(e)
          }
        }
      List(elems, tail, _, _) => {
        for elem in elems {
          match elem {
            Expr(e) => stack.push(e)
            Comprehension(clauses, body, _) => {
              stack.push(body)
              for cl in clauses {
                match cl {
                  For(_, _, e, _) | If(e, _) | Let(_, e, _) => stack.push(e)
                }
              }
            }
          }
        }
        match tail {
          Some(t) => stack.push(t)
          None => ()
        }
      }
      Struct(decls, _) =>
        for d in decls {
          match d {
            Field(_, v, _, _) | Let(_, v, _) | Embed(v, _, _) => stack.push(v)
            Comprehension(clauses, body, _) => {
              for cl in clauses {
                match cl {
                  For(_, _, e, _) | If(e, _) | Let(_, e, _) => stack.push(e)
                }
              }
              for bd in body {
                match bd {
                  Field(_, v, _, _) | Let(_, v, _) | Embed(v, _, _) =>
                    stack.push(v)
                  _ => ()
                }
              }
            }
            _ => ()
          }
        }
      _ => ()
    }
  }
}

///|
fn plan_comp_potential_writes(
  body : Array[@syntax.Decl],
  out : Array[String],
) -> Unit {
  for decl in body {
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
      Comprehension(_, body2, _) => plan_comp_potential_writes(body2, out)
      _ => ()
    }
  }
}

///|
fn plan_comp_clause_reads(
  clauses : Array[@syntax.Clause],
  out : Array[String],
) -> Unit {
  let ids : Map[String, Bool] = Map([])
  for cl in clauses {
    match cl {
      For(_, _, e, _) | If(e, _) | Let(_, e, _) =>
        plan_collect_expr_idents(e, ids)
    }
  }
  for name in ids.keys() {
    if !out.contains(name) {
      out.push(name)
    }
  }
}

///|
priv struct PlanEmbedViewState {
  view : PlanSourceView
  participant : Int32
}

///|
priv struct PlanEmbedActiveState {
  view : PlanSourceView
  spec : SourceSpec
  body_key : String
  self_allowed : Map[String, Bool]?
  steps_prefix : Array[PlanScopeStep]
  closed : PlanActiveClosed
  out_contribs : Array[PlanContribution]
  out_value_contribs : Array[PlanValueContribution]
  out_embed_sources : Array[PlanEmbedSourceDesc]
  out_patterns : Array[PatternConstraint]
  out_raw : Array[RawPattern]
  out_embed_values : Array[Value]
  out_errors : Array[CueError]
  out_writes : Array[String]
  binding_visited : Array[String]
  owner_yield_id : String
  yield_group_id : String
  parent_yield : String?
}

///|
priv enum PlanEmbedSink {
  PlanEmbedView(PlanEmbedViewState)
  PlanEmbedActive(PlanEmbedActiveState)
}

///|
fn plan_body_field_source_key(
  body_key : String,
  decl_idx : Int32,
  kind : @syntax.IdentKind,
  name : String,
) -> String {
  plan_encoded_key([
    body_key,
    "f",
    decl_idx.to_string(),
    plan_ident_kind_tag(kind),
    name,
  ])
}

///|
fn plan_contribution_entry_key(
  spec_key : String,
  source_key : String,
) -> String {
  plan_encoded_key([spec_key, source_key])
}

///|
fn plan_body_parent_tag(parent : PlanBodyParent) -> String {
  match parent {
    PlanParentCurrent => "current"
    PlanParentFieldOwner(key) => "field:" + field_key_cache_key(key)
    PlanParentLetBinding(name) => "let:" + name
    PlanParentAliasTarget(name) => "alias:" + name
  }
}

///|
fn plan_body_cache_identity(desc : PlanBodyScope) -> String {
  let parts : Array[String] = [
    desc.key,
    plan_body_parent_tag(desc.parent),
    desc.owner_pkg.to_string(),
    desc.under_closed.to_string(),
    desc.static_fields.length().to_string(),
  ]
  for f in desc.static_fields {
    parts.push(f.decl_idx.to_string())
    parts.push(plan_ident_kind_tag(f.kind))
    parts.push(f.name)
    parts.push(plan_constraint_tag(f.constraint))
    parts.push(f.lexical.to_string())
    match f.alias_name {
      Some(alias_name) => parts.push(alias_name)
      None => parts.push("")
    }
  }
  parts.push(desc.lets.length().to_string())
  for pair in desc.lets {
    parts.push(pair.0)
  }
  plan_encoded_key(parts)
}

///|
fn plan_body_scope_cache_key(desc : PlanBodyScope, lex_key : String) -> String {
  plan_encoded_key([plan_body_cache_identity(desc), lex_key])
}

///|
fn plan_body_signature(desc : PlanBodyScope) -> String {
  let buf = StringBuilder()
  plan_sig_push(buf, desc.key)
  plan_sig_push(buf, plan_body_parent_tag(desc.parent))
  plan_sig_push(buf, desc.owner_pkg.to_string())
  plan_sig_push(buf, desc.under_closed.to_string())
  plan_sig_push(buf, desc.static_fields.length().to_string())
  for f in desc.static_fields {
    plan_sig_push(buf, f.decl_idx.to_string())
    plan_sig_push(buf, plan_ident_kind_tag(f.kind))
    plan_sig_push(buf, f.name)
    plan_sig_push(buf, plan_constraint_tag(f.constraint))
    plan_sig_push(buf, f.lexical.to_string())
    match f.alias_name {
      Some(alias_name) => plan_sig_push(buf, alias_name)
      None => plan_sig_push(buf, "")
    }
    plan_sig_push(buf, @syntax.format_expr(f.expr))
  }
  plan_sig_push(buf, desc.lets.length().to_string())
  for pair in desc.lets {
    plan_sig_push(buf, pair.0)
    plan_sig_push(buf, @syntax.format_expr(pair.1))
  }
  buf.to_string()
}

///|
fn plan_scope_aliases_lex_key(
  lex_key : String,
  bindings : Array[(String, Value)],
) -> String {
  let parts : Array[String] = [lex_key, "A", bindings.length().to_string()]
  for pair in bindings {
    parts.push(pair.0)
    parts.push(value_sort_key(pair.1))
  }
  plan_encoded_key(parts)
}

///|
fn plan_scope_field_aliases_lex_key(
  lex_key : String,
  aliases : Array[(String, @syntax.IdentKind, String)],
) -> String {
  let parts : Array[String] = [lex_key, "FA", aliases.length().to_string()]
  for triple in aliases {
    parts.push(triple.0)
    parts.push(plan_ident_kind_tag(triple.1))
    parts.push(triple.2)
  }
  plan_encoded_key(parts)
}

///|
fn plan_iter_selector_key(selector : PlanIterSelector) -> String {
  match selector {
    PlanIterWhole => "W"
    PlanIterField(key) => "F:" + field_key_cache_key(key)
    PlanIterIndex(idx) => "I:" + idx.to_string()
  }
}

///|
fn plan_alias_source_key(scope_id : Int32, name : String) -> String {
  plan_encoded_key([scope_id.to_string(), "src", name])
}

///|
fn plan_scope_source_lex_key(
  lex_key : String,
  desc : PlanScopeSourceStep,
) -> String {
  let base = plan_scope_aliases_lex_key(lex_key, desc.bindings)
  plan_encoded_key([
    base,
    "src",
    @syntax.format_expr(desc.source_expr),
    plan_iter_selector_key(desc.selector),
    desc.value_name,
    desc.owner_pkg.to_string(),
    desc.under_closed.to_string(),
    desc.identity,
    desc.source_parent_depth.to_string(),
    desc.source_env_absolute.to_string(),
    plan_steps_lex_key(desc.source_env_base_steps),
    plan_steps_lex_key(desc.source_env_extra_steps),
    match desc.source_projection {
      Some(proj) => plan_list_projection_ref_key(proj)
      None => ""
    },
  ])
}

///|
fn plan_steps_lex_key(steps : Array[PlanScopeStep]) -> String {
  let mut lex_key = ""
  for step in steps {
    lex_key = match step {
      PlanScopeAliases(bindings) =>
        plan_scope_aliases_lex_key(lex_key, bindings)
      PlanScopeFieldAliases(aliases) =>
        plan_scope_field_aliases_lex_key(lex_key, aliases)
      PlanScopeBody(desc) => plan_body_scope_cache_key(desc, lex_key)
      PlanScopeSource(desc) => plan_scope_source_lex_key(lex_key, desc)
    }
  }
  lex_key
}

///|
fn Evaluator::ensure_plan_source_slot(
  self : Evaluator,
  view : PlanSourceView,
  field_key : FieldKey,
  constraint : @syntax.FieldConstraint,
  owner_scope : Scope,
) -> Result[(Int32, FieldGroup), Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let key_text = field_key_cache_key(field_key)
  match view.slot_index.get(key_text) {
    Some(si) => {
      let group = view.slot_groups[si]
      group.constraint = merge_field_constraint(group.constraint, constraint)
      group.state = Unstarted
      Ok((si, group))
    }
    None => {
      let group : FieldGroup = {
        name: field_key.name,
        kind: field_key.kind,
        constraint,
        entries: [],
        state: Unstarted,
        plan_ctx_id: 0,
        plan_slot_idx: -1,
      }
      let si = view.slot_groups.length()
      view.slot_groups.push(group)
      view.slot_owner_scopes.push(owner_scope)
      view.slot_index.set(key_text, si)
      view.static_entry_counts.push(0)
      Ok((si, group))
    }
  }
}

///|
fn Evaluator::resolve_plan_body_parent(
  self : Evaluator,
  view : PlanSourceView,
  parent : PlanBodyParent,
  cur : Scope,
) -> Scope {
  let _ = self
  match parent {
    PlanParentCurrent => cur
    PlanParentFieldOwner(key) => {
      let mut sc : Scope? = Some(cur)
      while sc is Some(s) {
        match find_field_group(s, key.kind, key.name) {
          Some(_) => return s
          None => ()
        }
        sc = s.parent
      }
      let _ = view
      cur
    }
    PlanParentLetBinding(name) => {
      let mut sc : Scope? = Some(cur)
      while sc is Some(s) {
        for lb in s.lets {
          if lb.name == name {
            return lb.decl_scope
          }
        }
        sc = s.parent
      }
      cur
    }
    PlanParentAliasTarget(name) => {
      let mut sc : Scope? = Some(cur)
      while sc is Some(s) {
        for ab in s.aliases {
          if ab.name == name {
            match ab.target {
              ExprAlias(tscope, _) => return tscope
              FieldAlias(fscope, _, _) => return fscope
              SelfStructAlias(tscope) => return tscope
              ValueAlias(_) => return s
            }
          }
        }
        sc = s.parent
      }
      cur
    }
  }
}

///|
fn Evaluator::get_or_create_plan_body_scope(
  self : Evaluator,
  view : PlanSourceView,
  desc : PlanBodyScope,
  parent_scope : Scope,
  cache_key : String,
) -> Result[Scope, Value] {
  match view.body_scopes.get(cache_key) {
    Some(sc) => return Ok(sc)
    None => ()
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let sc = self.new_scope(Some(parent_scope))
  sc.owner_pkg_id = desc.owner_pkg
  view.plan_scope_ids.set(sc.id, true)
  view.scope_pkgs.set(sc.id, desc.owner_pkg)
  if desc.under_closed {
    sc.close_field_values = true
  }
  for pair in desc.lets {
    let (name, expr) = pair
    sc.lets.push({ name, expr, decl_scope: sc, state: Unstarted, })
  }
  for f in desc.static_fields {
    let fkey = FieldKey::new(f.kind, f.name, desc.owner_pkg)
    let (_si, group) = match
      self.ensure_plan_source_slot(view, fkey, f.constraint, sc) {
      Err(v) => return Err(v)
      Ok(pair) => pair
    }
    match find_field_group(sc, f.kind, f.name) {
      Some(_) => ()
      None => sc.fields.push(group)
    }
    if f.lexical {
      add_lexical_field(sc, f.kind, f.name)
    }
    match f.alias_name {
      Some(alias_name) => {
        let mut exists = false
        for ab in sc.aliases {
          if ab.name == alias_name {
            exists = true
          }
        }
        if !exists {
          sc.aliases.push({
            name: alias_name,
            target: FieldAlias(sc, f.kind, f.name),
            state: Unstarted,
          })
        }
      }
      None => ()
    }
  }
  view.body_scopes.set(cache_key, sc)
  Ok(sc)
}

///|
fn Evaluator::attach_plan_source_entry(
  self : Evaluator,
  view : PlanSourceView,
  spec_key : String,
  contrib_key : String,
  si : Int32,
  group : FieldGroup,
  entry_scope : Scope,
  expr : @syntax.Expr,
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let map_key = plan_contribution_entry_key(spec_key, contrib_key)
  match view.contribution_entries.get(map_key) {
    Some((old_si, old_ei)) =>
      if old_si >= 0 && old_si < view.slot_groups.length() {
        let old_group = view.slot_groups[old_si]
        if old_ei >= 0 && old_ei < old_group.entries.length() {
          old_group.entries[old_ei] = {
            scope: entry_scope,
            payload: FieldExpr(expr),
          }
          old_group.state = Unstarted
          if old_group.kind == group.kind && old_group.name == group.name {
            return Ok(())
          }
        }
      }
    None => ()
  }
  let idx = group.entries.length()
  group.entries.push({ scope: entry_scope, payload: FieldExpr(expr), })
  group.state = Unstarted
  view.contribution_entries.set(map_key, (si, idx))
  Ok(())
}

///|
priv enum PlanEmbedResolution {
  PlanEmbedResTerm(Int32)
  PlanEmbedResScalar(Value)
  PlanEmbedResPending
  PlanEmbedResFailed(Value)
  PlanEmbedResUnsupported
}

///|
priv enum PlanEmbedAnalyze {
  PlanEmbedAnalyzeStruct(Bool)
  PlanEmbedAnalyzeNonStruct
  PlanEmbedAnalyzePending
  PlanEmbedAnalyzeFailed(Value)
  PlanEmbedAnalyzeUnsupported
}

///|
fn plan_embed_field_meta_signature(
  constraint : @syntax.FieldConstraint,
  expr : @syntax.Expr,
) -> String {
  plan_constraint_tag(constraint) + "|" + @syntax.format_expr(expr)
}

///|
fn plan_embed_value_meta_signature(
  constraint : @syntax.FieldConstraint,
  value : Value,
) -> String {
  plan_constraint_tag(constraint) + "|" + value_sort_key(value)
}

///|
fn plan_embed_value_is_resource_error(value : Value) -> Bool {
  match value {
    Bottom(errs) => has_resource_limit_error(errs)
    _ => false
  }
}

///|
fn Evaluator::find_plan_source_spec(
  self : Evaluator,
  view : PlanSourceView,
  key : String,
) -> SourceSpec? {
  let _ = self
  for spec in view.sources {
    if spec.key == key {
      return Some(spec)
    }
  }
  None
}

///|
fn register_plan_active_close_rule(
  act : PlanEmbedActiveState,
  allowed : Array[String],
  patterns : Array[Value],
  boundary : String,
) -> Unit {
  act.closed.rules.push(allowed)
  act.closed.rule_patterns.push(patterns)
  act.closed.rule_owners.push(act.owner_yield_id)
  act.closed.rule_boundaries.push(boundary)
  act.closed.any = true
}

///|
fn Evaluator::strip_plan_embed_final_close(
  self : Evaluator,
  term : Int32,
  desc : PlanEmbedSourceDesc,
) -> Int32 {
  let final_pos = desc.path.length()
  let mut has_final = false
  for pos in desc.closes {
    if pos == final_pos {
      has_final = true
    }
  }
  if !has_final {
    return term
  }
  match self.plan_nodes[self.plan_unwrap_bindings(term)] {
    PClosed(inner, _) | PShallowClosed(inner, _) => inner
    _ => term
  }
}

///|
fn plan_scope_step_creates_scope(step : PlanScopeStep) -> Bool {
  match step {
    PlanScopeFieldAliases(_) => false
    PlanScopeAliases(_) | PlanScopeBody(_) | PlanScopeSource(_) => true
  }
}

///|
fn plan_steps_parent_env(
  steps : Array[PlanScopeStep],
  parent_depth : Int32,
) -> (Array[PlanScopeStep], Int32) {
  let mut idx = steps.length() - 1
  let mut found = false
  while idx >= 0 {
    if plan_scope_step_creates_scope(steps[idx]) {
      found = true
      break
    }
    idx -= 1
  }
  if found {
    let out : Array[PlanScopeStep] = []
    for i in 0..<idx {
      out.push(steps[i])
    }
    (out, parent_depth)
  } else {
    let out : Array[PlanScopeStep] = []
    (out, parent_depth + 1)
  }
}

///|
fn plan_plain_list_elements(expr : @syntax.Expr) -> Array[@syntax.Expr]? {
  match unwrap_plan_parens(expr) {
    List(elems, _, has_ellipsis, _) =>
      if has_ellipsis {
        None
      } else {
        let out : Array[@syntax.Expr] = []
        let mut ok = true
        for elem in elems {
          match elem {
            Expr(e) => out.push(e)
            Comprehension(_, _, _) => {
              ok = false
              break
            }
          }
        }
        if ok {
          Some(out)
        } else {
          None
        }
      }
    _ => None
  }
}

///|
fn Evaluator::resolve_plan_env_scope(
  self : Evaluator,
  view : PlanSourceView,
  base_scope : Scope,
  steps : Array[PlanScopeStep],
  parent_depth : Int32,
) -> Result[Scope, Value] {
  let mut anchor = base_scope
  let mut depth = parent_depth
  while depth > 0 {
    match anchor.parent {
      Some(p) => {
        anchor = p
        depth -= 1
      }
      None =>
        return Err(
          bottom_err(InvalidOp, "missing plan declaration environment"),
        )
    }
  }
  if steps.is_empty() {
    return Ok(anchor)
  }
  self.rebuild_plan_contribution_scope(view, anchor, steps)
}

///|
fn plan_embed_project_value_field(value : Value, key : FieldKey) -> Value {
  match value {
    Bottom(_) => value
    Struct(sv) =>
      match find_field_index(sv.fields, key.kind, key.name) {
        Some(idx) => sv.fields[idx].value
        None => bottom_err(UndefinedRef, "projected field not found")
      }
    _ => bottom_err(TypeConflict, "projection target is not a struct")
  }
}

///|
fn plan_embed_path_seg_signature(seg : PlanEmbedPathSeg) -> String {
  match seg {
    PlanEmbedPathField(key) => "F:" + field_key_cache_key(key)
    PlanEmbedPathIndex(idx) => "I:\{idx}"
    PlanEmbedPathDynamic(expr, env_steps, env_depth) =>
      "K:" +
      @syntax.format_expr(expr) +
      "|" +
      plan_steps_lex_key(env_steps) +
      "|" +
      env_depth.to_string()
    PlanEmbedPathListElem(idx) => "L:\{idx}"
  }
}

///|
fn plan_list_projection_ref_key(proj : PlanListProjectionRef) -> String {
  let parts : Array[String] = [
    @syntax.format_expr(proj.root),
    plan_steps_lex_key(proj.steps),
    proj.parent_depth.to_string(),
    proj.path.length().to_string(),
  ]
  for seg in proj.path {
    parts.push(plan_embed_path_seg_signature(seg))
  }
  parts.push(proj.elem_index.to_string())
  parts.push(proj.owner_pkg.to_string())
  parts.push(proj.under_closed.to_string())
  parts.push(proj.identity)
  plan_encoded_key(parts)
}

///|
fn Evaluator::parse_plan_embed_expr(
  self : Evaluator,
  view : PlanSourceView,
  base_scope : Scope,
  scope : Scope,
  expr : @syntax.Expr,
  steps : Array[PlanScopeStep],
  parent_depth : Int32,
  owner_pkg : Int32,
  visited : Array[String],
) -> Result[PlanEmbedParsed?, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = self.parse_plan_embed_expr_inner(
    view, base_scope, scope, expr, steps, parent_depth, owner_pkg, visited,
  )
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::parse_plan_embed_expr_inner(
  self : Evaluator,
  view : PlanSourceView,
  base_scope : Scope,
  scope : Scope,
  expr : @syntax.Expr,
  steps : Array[PlanScopeStep],
  parent_depth : Int32,
  owner_pkg : Int32,
  visited : Array[String],
) -> Result[PlanEmbedParsed?, Value] {
  let core = unwrap_plan_parens(expr)
  match core {
    Selector(target, label, _) => {
      let parsed = match
        self.parse_plan_embed_expr(
          view, base_scope, scope, target, steps, parent_depth, owner_pkg, visited,
        ) {
        Err(v) => return Err(v)
        Ok(None) => return Ok(None)
        Ok(Some(p)) => p
      }
      match label {
        Ident(sel_name, sel_kind) =>
          parsed.path.push(
            PlanEmbedPathField(FieldKey::new(sel_kind, sel_name, owner_pkg)),
          )
        StringLit(sel_name) =>
          parsed.path.push(
            PlanEmbedPathField(FieldKey::new(Regular, sel_name, owner_pkg)),
          )
      }
      Ok(Some(parsed))
    }
    Index(target, index, _) => {
      let key_steps = steps.copy()
      let key_depth = parent_depth
      let parsed = match
        self.parse_plan_embed_expr(
          view, base_scope, scope, target, steps, parent_depth, owner_pkg, visited,
        ) {
        Err(v) => return Err(v)
        Ok(None) => return Ok(None)
        Ok(Some(p)) => p
      }
      match unwrap_plan_parens(index) {
        Int(raw, _) => {
          let idx : Int32 = @string.from_str(raw) catch { _ => return Ok(None) }
          if idx < 0 {
            return Ok(None)
          }
          parsed.path.push(PlanEmbedPathIndex(idx))
        }
        String(sel_name, _) =>
          parsed.path.push(
            PlanEmbedPathField(FieldKey::new(Regular, sel_name, owner_pkg)),
          )
        _ => parsed.path.push(PlanEmbedPathDynamic(index, key_steps, key_depth))
      }
      Ok(Some(parsed))
    }
    Call(callee, args, _) =>
      if args.length() == 1 &&
        plan_callee_is_close(callee) &&
        !is_bound_in_scope(scope, "close", Regular) {
        let parsed = match
          self.parse_plan_embed_expr(
            view,
            base_scope,
            scope,
            args[0],
            steps,
            parent_depth,
            owner_pkg,
            visited,
          ) {
          Err(v) => return Err(v)
          Ok(None) => return Ok(None)
          Ok(Some(p)) => p
        }
        parsed.closes.push(parsed.path.length())
        Ok(Some(parsed))
      } else {
        Ok(
          Some({
            root: core,
            steps,
            steps_parent_depth: parent_depth,
            path: [],
            closes: [],
          }),
        )
      }
    Ident(name, Regular, _) =>
      self.resolve_plan_embed_root_ident(
        view, base_scope, scope, core, name, steps, parent_depth, owner_pkg, visited,
      )
    _ =>
      Ok(
        Some({
          root: core,
          steps,
          steps_parent_depth: parent_depth,
          path: [],
          closes: [],
        }),
      )
  }
}

///|
fn Evaluator::resolve_plan_embed_root_ident(
  self : Evaluator,
  view : PlanSourceView,
  base_scope : Scope,
  scope : Scope,
  ident_expr : @syntax.Expr,
  name : String,
  steps : Array[PlanScopeStep],
  parent_depth : Int32,
  owner_pkg : Int32,
  visited : Array[String],
) -> Result[PlanEmbedParsed?, Value] {
  let orig_steps = steps.copy()
  let orig_depth = parent_depth
  let mut cur : Scope? = Some(scope)
  let mut cur_steps = steps.copy()
  let mut cur_depth = parent_depth
  while cur is Some(sc) {
    for ab in sc.aliases {
      if ab.name == name {
        match ab.target {
          ValueAlias(_) => {
            let key = plan_alias_source_key(sc.id, name)
            if visited.contains(key) {
              return Ok(None)
            }
            match view.plan_alias_projections.get(key) {
              Some(proj) => {
                let path = proj.path.copy()
                path.push(PlanEmbedPathListElem(proj.elem_index))
                return Ok(
                  Some({
                    root: proj.root,
                    steps: proj.steps.copy(),
                    steps_parent_depth: proj.parent_depth,
                    path,
                    closes: [],
                  }),
                )
              }
              None => ()
            }
            match view.plan_source_aliases.get(key) {
              Some(src) => {
                let next_visited = visited.copy()
                next_visited.push(key)
                let next_scope = match
                  self.resolve_plan_env_scope(
                    view,
                    base_scope,
                    src.steps,
                    src.parent_depth,
                  ) {
                  Err(v) => return Err(v)
                  Ok(sc) => sc
                }
                let direct_elem : @syntax.Expr? = match src.selector {
                  PlanIterIndex(i) =>
                    match plan_plain_list_elements(src.expr) {
                      Some(elems) =>
                        if i >= 0 && i < elems.length() {
                          Some(elems[i])
                        } else {
                          None
                        }
                      None => None
                    }
                  _ => None
                }
                match direct_elem {
                  Some(elem_expr) =>
                    return self.parse_plan_embed_expr(
                      view,
                      base_scope,
                      next_scope,
                      elem_expr,
                      src.steps,
                      src.parent_depth,
                      src.owner_pkg,
                      next_visited,
                    )
                  None => ()
                }
                match
                  self.parse_plan_embed_expr(
                    view,
                    base_scope,
                    next_scope,
                    src.expr,
                    src.steps,
                    src.parent_depth,
                    src.owner_pkg,
                    next_visited,
                  ) {
                  Err(v) => return Err(v)
                  Ok(None) => return Ok(None)
                  Ok(Some(p)) => {
                    match src.selector {
                      PlanIterWhole => ()
                      PlanIterField(k) => p.path.push(PlanEmbedPathField(k))
                      PlanIterIndex(i) => p.path.push(PlanEmbedPathIndex(i))
                    }
                    return Ok(Some(p))
                  }
                }
              }
              None => return Ok(None)
            }
          }
          _ =>
            return Ok(
              Some({
                root: ident_expr,
                steps: cur_steps,
                steps_parent_depth: cur_depth,
                path: [],
                closes: [],
              }),
            )
        }
      }
    }
    for lb in sc.lets {
      if lb.name == name {
        let key = plan_encoded_key([sc.id.to_string(), "PL", name])
        if visited.contains(key) {
          return Ok(None)
        }
        let next_visited = visited.copy()
        next_visited.push(key)
        let mut decl_steps = cur_steps.copy()
        let mut decl_depth = cur_depth
        if lb.decl_scope.id != sc.id {
          let mut ts : Scope? = Some(sc)
          let mut tsteps = cur_steps.copy()
          let mut tdepth = cur_depth
          let mut found = false
          while ts is Some(t) {
            if t.id == lb.decl_scope.id {
              decl_steps = tsteps.copy()
              decl_depth = tdepth
              found = true
              break
            }
            match t.parent {
              Some(p) => {
                let (ps, pd) = plan_steps_parent_env(tsteps, tdepth)
                tsteps = ps
                tdepth = pd
                ts = Some(p)
              }
              None => break
            }
          }
          if !found {
            decl_steps = cur_steps.copy()
            decl_depth = cur_depth
          }
        }
        return self.parse_plan_embed_expr(
          view,
          base_scope,
          lb.decl_scope,
          lb.expr,
          decl_steps,
          decl_depth,
          owner_pkg,
          next_visited,
        )
      }
    }
    if scope_has_lexical_field(sc, Regular, name) {
      return Ok(
        Some({
          root: ident_expr,
          steps: cur_steps,
          steps_parent_depth: cur_depth,
          path: [],
          closes: [],
        }),
      )
    }
    if find_scope_import(sc, name) is Some(_) {
      return Ok(None)
    }
    match sc.parent {
      None => break
      Some(p) => {
        let (ps, pd) = plan_steps_parent_env(cur_steps, cur_depth)
        cur_steps = ps
        cur_depth = pd
        cur = Some(p)
      }
    }
  }
  Ok(
    Some({
      root: ident_expr,
      steps: orig_steps,
      steps_parent_depth: orig_depth,
      path: [],
      closes: [],
    }),
  )
}

///|
fn Evaluator::build_plan_embed_descriptor(
  self : Evaluator,
  view : PlanSourceView,
  base_scope : Scope,
  scope : Scope,
  expr : @syntax.Expr,
  steps : Array[PlanScopeStep],
  parent_depth : Int32,
  owner_pkg : Int32,
  under_closed : Bool,
  lexical : Bool,
  source_key : String,
  spec_key : String,
  identity : String,
  fallback_value : Value?,
  fallback_origin : FieldValueOrigin,
  close_outer : Bool,
) -> Result[PlanEmbedSourceDesc, Value] {
  let parsed = match
    self.parse_plan_embed_expr(
      view,
      base_scope,
      scope,
      expr,
      steps.copy(),
      parent_depth,
      owner_pkg,
      [],
    ) {
    Err(v) => return Err(v)
    Ok(p) => p
  }
  match parsed {
    Some(p) => {
      if close_outer {
        p.closes.push(p.path.length())
      }
      p.closes.sort()
      Ok({
        source_key,
        spec_key,
        steps: p.steps.copy(),
        steps_parent_depth: p.steps_parent_depth,
        expr: p.root,
        path: p.path,
        closes: p.closes,
        owner_pkg,
        under_closed,
        lexical,
        identity,
        fallback_value,
        fallback_origin,
        resolved_fields: [],
        closed: false,
      })
    }
    None => {
      let closes : Array[Int32] = []
      if close_outer {
        closes.push(0)
      }
      Ok({
        source_key,
        spec_key,
        steps: steps.copy(),
        steps_parent_depth: parent_depth,
        expr,
        path: [],
        closes,
        owner_pkg,
        under_closed,
        lexical,
        identity,
        fallback_value,
        fallback_origin,
        resolved_fields: [],
        closed: false,
      })
    }
  }
}

///|
fn Evaluator::eval_embed_fallback_expr(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
) -> (Value, Bool) {
  let prev_pending = self.plan_pending
  self.plan_pending = false
  let v = self.eval_expr_in_scope(scope, expr)
  let hit_pending = self.plan_pending
  self.plan_pending = prev_pending
  (v, hit_pending)
}

///|
fn Evaluator::eval_embed_descriptor_fallback_value(
  self : Evaluator,
  view : PlanSourceView,
  base_scope : Scope,
  desc : PlanEmbedSourceDesc,
) -> Result[PlanEmbedResolution, Value] {
  let scope = match
    self.resolve_plan_env_scope(
      view,
      base_scope,
      desc.steps,
      desc.steps_parent_depth,
    ) {
    Err(v) => return Err(v)
    Ok(sc) => sc
  }
  let (raw, hit_pending) = self.eval_embed_fallback_expr(scope, desc.expr)
  if hit_pending {
    return Ok(PlanEmbedResPending)
  }
  if plan_embed_value_is_resource_error(raw) {
    return Err(raw)
  }
  match raw {
    Bottom(_) => Ok(PlanEmbedResFailed(raw))
    _ => {
      let mut cur = raw
      for seg in desc.path {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        if cur.is_bottom() {
          break
        }
        match seg {
          PlanEmbedPathField(key) =>
            cur = plan_embed_project_value_field(cur, key)
          PlanEmbedPathIndex(idx) =>
            cur = self.project_value_index_value(cur, idx)
          PlanEmbedPathListElem(idx) =>
            cur = match cur {
              List(l) =>
                if idx >= 0 && idx < l.elems.length() {
                  l.elems[idx]
                } else {
                  bottom_err(InvalidOp, "list index \{idx} out of bounds")
                }
              _ =>
                bottom_err(
                  TypeConflict,
                  "list element projection target is not a list",
                )
            }
          PlanEmbedPathDynamic(key_expr, env_steps, env_depth) => {
            let kscope = match
              self.resolve_plan_env_scope(
                view, base_scope, env_steps, env_depth,
              ) {
              Err(v) => return Err(v)
              Ok(sc) => sc
            }
            let (kv, kp) = self.eval_embed_fallback_expr(kscope, key_expr)
            if kp {
              return Ok(PlanEmbedResPending)
            }
            if plan_embed_value_is_resource_error(kv) {
              return Err(kv)
            }
            match kv {
              Bottom(_) => cur = kv
              _ => {
                let rv = self.resolve_for_op(kv)
                if plan_embed_value_is_resource_error(rv) {
                  return Err(rv)
                }
                match rv {
                  Bottom(_) => cur = rv
                  String(field_name) =>
                    cur = plan_embed_project_value_field(
                      cur,
                      FieldKey::new(Regular, field_name, 0),
                    )
                  Int(big) =>
                    match bigint_to_nonneg_int(big, 2147483647) {
                      Some(idx) =>
                        cur = self.project_value_index_value(cur, idx)
                      None =>
                        cur = bottom_err(InvalidOp, "list index out of bounds")
                    }
                  other =>
                    cur = if !is_concrete_value(other) {
                      bottom_err(
                        Incomplete,
                        "indexing requires concrete target and index",
                      )
                    } else {
                      bottom_err(InvalidOp, "index key must be string or int")
                    }
                }
              }
            }
          }
        }
      }
      let final_pos = desc.path.length()
      for cpos in desc.closes {
        if cpos == final_pos && !cur.is_bottom() {
          cur = self.close_argument_value(cur)
        }
      }
      if plan_embed_value_is_resource_error(cur) {
        return Err(cur)
      }
      match cur {
        Bottom(_) => Ok(PlanEmbedResFailed(cur))
        _ => Ok(PlanEmbedResScalar(cur))
      }
    }
  }
}

///|
// Per-view binding cache. Rebuilding a contribution view invalidates all
// bound terms, including those from an excluded SCC or a different parent.
fn Evaluator::list_binding_plan(
  self : Evaluator,
  view : PlanSourceView,
  base : Scope,
  scope : Scope,
  expr : @syntax.Expr,
  steps : Array[PlanScopeStep],
  depth : Int32,
) -> Result[Int32?, Value] {
  let key = plan_encoded_key([
    base.id.to_string(),
    depth.to_string(),
    plan_steps_lex_key(steps),
    @syntax.format_expr(expr),
    self.current_pkg_id.to_string(),
  ])
  if view.list_roots.get(key) is Some(id) {
    return Ok(Some(id))
  }
  let result = self.plan_term_for_expr(scope, expr)
  if result is Ok(Some(id)) && !self.plan_pending {
    view.list_roots.set(key, id)
  }
  result
}

///|
fn Evaluator::resolve_plan_embed_descriptor(
  self : Evaluator,
  view : PlanSourceView,
  base_scope : Scope,
  desc : PlanEmbedSourceDesc,
) -> Result[PlanEmbedResolution, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let scope = match
    self.resolve_plan_env_scope(
      view,
      base_scope,
      desc.steps,
      desc.steps_parent_depth,
    ) {
    Err(v) => return Err(v)
    Ok(sc) => sc
  }
  let cache : Map[String, Int32] = Map([])
  let planned = match
    self.list_binding_plan(
      view,
      base_scope,
      scope,
      desc.expr,
      desc.steps,
      desc.steps_parent_depth,
    ) {
    Err(v) => return Err(v)
    Ok(opt) => opt
  }
  match planned {
    None => self.eval_embed_descriptor_fallback_value(view, base_scope, desc)
    Some(pid) => {
      let mut cur = pid
      for seg in desc.path {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        if seg is PlanEmbedPathListElem(pos) {
          match self.prepare_list(cur) {
            ListShape(shape) => {
              if pos < 0 || pos >= shape.positions.length() {
                return Ok(
                  PlanEmbedResFailed(
                    bottom_err(InvalidOp, "list index out of bounds"),
                  ),
                )
              }
              cur = shape.positions[pos]
              continue
            }
            ListFailure(v) =>
              if plan_embed_value_is_resource_error(v) {
                return Err(v)
              } else {
                return Ok(PlanEmbedResFailed(v))
              }
            ListWaiting => return Ok(PlanEmbedResPending)
            NotAListPlan => return Ok(PlanEmbedResUnsupported)
          }
        }
        let pseg : PlanPathSeg = match seg {
          PlanEmbedPathField(key) => PlanPathField(key)
          PlanEmbedPathIndex(idx) => PlanPathIndex(idx)
          PlanEmbedPathListElem(_) => return Ok(PlanEmbedResUnsupported)
          PlanEmbedPathDynamic(key_expr, env_steps, env_depth) => {
            let kscope = match
              self.resolve_plan_env_scope(
                view, base_scope, env_steps, env_depth,
              ) {
              Err(v) => return Err(v)
              Ok(sc) => sc
            }
            let kpid = match
              self.plan_term_for_expr_inner(kscope, key_expr, [], cache) {
              Err(v) => return Err(v)
              Ok(Some(p)) => p
              Ok(None) =>
                match self.alloc_plan(PExpr(kscope, key_expr)) {
                  Err(v) => return Err(v)
                  Ok(p) => p
                }
            }
            PlanPathDynamic(kpid)
          }
        }
        let res = self.resolve_projection(cur, [pseg])
        match res {
          ProjectionTerms(pid) => cur = pid
          ProjectionSlot(prep, si) =>
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) => cur = pid
              ProjectionPending => return Ok(PlanEmbedResPending)
              ProjectionFailed(v) =>
                if plan_embed_value_is_resource_error(v) {
                  return Err(v)
                } else {
                  return Ok(PlanEmbedResFailed(v))
                }
              ProjectionAbsent =>
                return Ok(
                  PlanEmbedResFailed(
                    bottom_err(UndefinedRef, "projected field not found"),
                  ),
                )
              ProjectionUnsupported | ProjectionSlot(_, _) =>
                return Ok(PlanEmbedResUnsupported)
            }
          ProjectionPending => return Ok(PlanEmbedResPending)
          ProjectionFailed(v) =>
            if plan_embed_value_is_resource_error(v) {
              return Err(v)
            } else {
              return Ok(PlanEmbedResFailed(v))
            }
          ProjectionAbsent =>
            return Ok(
              PlanEmbedResFailed(
                bottom_err(UndefinedRef, "projected field not found"),
              ),
            )
          ProjectionUnsupported => return Ok(PlanEmbedResUnsupported)
        }
      }
      let final_pos = desc.path.length()
      for cpos in desc.closes {
        if cpos == final_pos {
          match self.demand_close_term(cur) {
            DemandCloseReady(pid) => cur = pid
            DemandCloseWaiting => return Ok(PlanEmbedResPending)
            DemandCloseFailed(v) =>
              if plan_embed_value_is_resource_error(v) {
                return Err(v)
              } else {
                return Ok(PlanEmbedResFailed(v))
              }
          }
        }
      }
      Ok(PlanEmbedResTerm(cur))
    }
  }
}

///|
fn Evaluator::analyze_plan_embed_term(
  self : Evaluator,
  term : Int32,
  fallback_pkg : Int32,
  visited : Map[String, Bool],
  out : Array[PlanResolvedFieldMeta],
  patterns : Array[Value],
) -> Result[PlanEmbedAnalyze, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let t = self.plan_unwrap_bindings(term)
  let visit_key = t.to_string()
  if visited.contains(visit_key) {
    return Ok(PlanEmbedAnalyzeUnsupported)
  }
  visited.set(visit_key, true)
  let result : Result[PlanEmbedAnalyze, Value] = match self.plan_nodes[t] {
    PStruct(node) => {
      for decl in node.decls {
        match self.budget.consume_step() {
          Err(e) => {
            visited.set(visit_key, false)
            return Err(bottom_err(ResourceLimit, e.message()))
          }
          Ok(_) => ()
        }
        match decl {
          Field(labels, value, attrs, span) =>
            if !labels.is_empty() {
              let (first, rhs) = desugar_chained_field(
                labels, value, attrs, span,
              )
              match first.label {
                Ident(name, kind, _) =>
                  out.push({
                    key: FieldKey::new(kind, name, node.owner_pkg_id),
                    constraint: first.constraint,
                    signature: plan_embed_field_meta_signature(
                      first.constraint,
                      rhs,
                    ),
                  })
                StringLit(name, _) =>
                  out.push({
                    key: FieldKey::new(Regular, name, node.owner_pkg_id),
                    constraint: first.constraint,
                    signature: plan_embed_field_meta_signature(
                      first.constraint,
                      rhs,
                    ),
                  })
                DynamicExpr(_, _) | DynamicInterp(_, _) => ()
                Pattern(_, key_expr, _) =>
                  match node.parent_scope {
                    Some(sc) => {
                      let kv = self.eval_expr_in_scope(sc, key_expr)
                      if plan_embed_value_is_resource_error(kv) {
                        visited.set(visit_key, false)
                        return Err(kv)
                      }
                      match kv {
                        Bottom(_) => ()
                        _ => patterns.push(kv)
                      }
                    }
                    None => ()
                  }
              }
            }
          _ => ()
        }
      }
      Ok(PlanEmbedAnalyzeStruct(false))
    }
    PValue(v, _, owner_pkg) =>
      match v {
        Struct(sv) => {
          for f in sv.fields {
            match self.budget.consume_step() {
              Err(e) => {
                visited.set(visit_key, false)
                return Err(bottom_err(ResourceLimit, e.message()))
              }
              Ok(_) => ()
            }
            out.push({
              key: FieldKey::new(f.kind, f.name, owner_pkg),
              constraint: f.constraint,
              signature: plan_embed_value_meta_signature(f.constraint, f.value),
            })
          }
          for p in sv.patterns {
            patterns.push(p.key_constraint)
          }
          Ok(PlanEmbedAnalyzeStruct(!sv.closed_rules.is_empty()))
        }
        _ => Ok(PlanEmbedAnalyzeNonStruct)
      }
    PConjunction(ids) => {
      let mut has_struct = false
      let mut closed = false
      for id in ids {
        match
          self.analyze_plan_embed_term(id, fallback_pkg, visited, out, patterns) {
          Err(v) => {
            visited.set(visit_key, false)
            return Err(v)
          }
          Ok(PlanEmbedAnalyzeStruct(c)) => {
            has_struct = true
            if c {
              closed = true
            }
          }
          Ok(PlanEmbedAnalyzePending) => {
            visited.set(visit_key, false)
            return Ok(PlanEmbedAnalyzePending)
          }
          Ok(PlanEmbedAnalyzeFailed(v)) => {
            visited.set(visit_key, false)
            return Ok(PlanEmbedAnalyzeFailed(v))
          }
          Ok(PlanEmbedAnalyzeUnsupported) => {
            visited.set(visit_key, false)
            return Ok(PlanEmbedAnalyzeUnsupported)
          }
          Ok(PlanEmbedAnalyzeNonStruct) => ()
        }
      }
      if has_struct {
        Ok(PlanEmbedAnalyzeStruct(closed))
      } else {
        Ok(PlanEmbedAnalyzeNonStruct)
      }
    }
    PSelectedHost(roots, _) => {
      let mut has_struct = false
      let mut closed = false
      for id in roots {
        match
          self.analyze_plan_embed_term(id, fallback_pkg, visited, out, patterns) {
          Err(v) => {
            visited.set(visit_key, false)
            return Err(v)
          }
          Ok(PlanEmbedAnalyzeStruct(c)) => {
            has_struct = true
            if c {
              closed = true
            }
          }
          Ok(PlanEmbedAnalyzePending) => {
            visited.set(visit_key, false)
            return Ok(PlanEmbedAnalyzePending)
          }
          Ok(PlanEmbedAnalyzeFailed(v)) => {
            visited.set(visit_key, false)
            return Ok(PlanEmbedAnalyzeFailed(v))
          }
          Ok(PlanEmbedAnalyzeUnsupported) => {
            visited.set(visit_key, false)
            return Ok(PlanEmbedAnalyzeUnsupported)
          }
          Ok(PlanEmbedAnalyzeNonStruct) => ()
        }
      }
      if has_struct {
        Ok(PlanEmbedAnalyzeStruct(closed))
      } else {
        Ok(PlanEmbedAnalyzeNonStruct)
      }
    }
    PClosed(inner, names) | PShallowClosed(inner, names) =>
      match
        self.analyze_plan_embed_term(
          inner, fallback_pkg, visited, out, patterns,
        ) {
        Err(v) => Err(v)
        Ok(PlanEmbedAnalyzeStruct(_)) => {
          for n in names {
            let mut found = false
            for m in out {
              if m.key.name == n && m.key.kind == Regular {
                found = true
              }
            }
            if !found {
              out.push({
                key: FieldKey::new(Regular, n, 0),
                constraint: Normal,
                signature: "closed",
              })
            }
          }
          Ok(PlanEmbedAnalyzeStruct(true))
        }
        Ok(PlanEmbedAnalyzeNonStruct) => Ok(PlanEmbedAnalyzeNonStruct)
        Ok(PlanEmbedAnalyzePending) => Ok(PlanEmbedAnalyzePending)
        Ok(PlanEmbedAnalyzeFailed(v)) => Ok(PlanEmbedAnalyzeFailed(v))
        Ok(PlanEmbedAnalyzeUnsupported) => Ok(PlanEmbedAnalyzeUnsupported)
      }
    PBinding(inner, _) =>
      self.analyze_plan_embed_term(inner, fallback_pkg, visited, out, patterns)
    PProjection(target, path) =>
      match self.resolve_projection(target, path) {
        ProjectionTerms(pid) =>
          self.analyze_plan_embed_term(
            pid, fallback_pkg, visited, out, patterns,
          )
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) =>
              self.analyze_plan_embed_term(
                pid, fallback_pkg, visited, out, patterns,
              )
            ProjectionPending => Ok(PlanEmbedAnalyzePending)
            ProjectionFailed(v) =>
              if plan_embed_value_is_resource_error(v) {
                Err(v)
              } else {
                Ok(PlanEmbedAnalyzeFailed(v))
              }
            ProjectionAbsent | ProjectionUnsupported =>
              Ok(PlanEmbedAnalyzeUnsupported)
            ProjectionSlot(_, _) => Ok(PlanEmbedAnalyzeUnsupported)
          }
        ProjectionPending => Ok(PlanEmbedAnalyzePending)
        ProjectionFailed(v) =>
          if plan_embed_value_is_resource_error(v) {
            Err(v)
          } else {
            Ok(PlanEmbedAnalyzeFailed(v))
          }
        ProjectionAbsent | ProjectionUnsupported =>
          Ok(PlanEmbedAnalyzeUnsupported)
      }
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_) => Ok(PlanEmbedAnalyzeNonStruct)
    PChoice(_, _) | PCloseArg(_) => Ok(PlanEmbedAnalyzeUnsupported)
  }
  visited.set(visit_key, false)
  result
}

///|
fn Evaluator::emit_plan_source_active_value_result(
  self : Evaluator,
  act : PlanEmbedActiveState,
  value : Value,
  origin : FieldValueOrigin,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
) -> Result[Bool, Value] {
  match value {
    Bottom(errs) =>
      if has_resource_limit_error(errs) {
        Err(Bottom(errs))
      } else {
        for e in errs {
          act.out_errors.push(e)
        }
        Ok(true)
      }
    Struct(_) =>
      self.expand_plan_source_active_value_embed(
        act,
        FieldKey::new(Regular, "", owner_pkg_id),
        value,
        origin,
        owner_pkg_id,
        under_closed,
        path_prefix,
      )
    _ => {
      act.out_embed_values.push(value)
      Ok(true)
    }
  }
}

///|
fn Evaluator::expand_plan_source_active_descriptor(
  self : Evaluator,
  act : PlanEmbedActiveState,
  desc : PlanEmbedSourceDesc,
) -> Result[Bool, Value] {
  let base_scope = match self.find_plan_source_spec(act.view, desc.spec_key) {
    Some(spec) => spec.scope
    None => act.spec.scope
  }
  let resolved = match
    self.resolve_plan_embed_descriptor(act.view, base_scope, desc) {
    Err(v) => return Err(v)
    Ok(r) => r
  }
  match resolved {
    PlanEmbedResTerm(term) => {
      let metas : Array[PlanResolvedFieldMeta] = []
      let pats : Array[Value] = []
      let visited : Map[String, Bool] = Map([])
      match
        self.analyze_plan_embed_term(term, desc.owner_pkg, visited, metas, pats) {
        Err(v) => Err(v)
        Ok(PlanEmbedAnalyzeStruct(closed)) => {
          let updated : PlanEmbedSourceDesc = {
            ..desc,
            resolved_fields: metas,
            closed,
          }
          act.out_embed_sources.push(updated)
          for m in metas {
            if m.key.kind == Regular && !act.out_writes.contains(m.key.name) {
              act.out_writes.push(m.key.name)
            }
          }
          if closed {
            let allowed : Array[String] = []
            for m in metas {
              if m.key.kind == Regular && !allowed.contains(m.key.name) {
                allowed.push(m.key.name)
              }
            }
            register_plan_active_close_rule(
              act,
              allowed,
              pats,
              plan_encoded_key([desc.spec_key, desc.identity, "desc"]),
            )
          }
          Ok(true)
        }
        Ok(PlanEmbedAnalyzeNonStruct) =>
          match
            self.eval_embed_descriptor_fallback_value(
              act.view,
              base_scope,
              desc,
            ) {
            Err(v) => Err(v)
            Ok(PlanEmbedResScalar(v)) =>
              self.emit_plan_source_active_value_result(
                act,
                v,
                desc.fallback_origin,
                desc.owner_pkg,
                desc.under_closed,
                desc.source_key,
              )
            Ok(PlanEmbedResPending) => {
              act.closed.pending = true
              Ok(true)
            }
            Ok(PlanEmbedResFailed(v)) =>
              self.emit_plan_source_active_value_result(
                act,
                v,
                FieldValueDerived,
                desc.owner_pkg,
                desc.under_closed,
                desc.source_key,
              )
            Ok(PlanEmbedResUnsupported) =>
              match desc.fallback_value {
                Some(v) =>
                  self.emit_plan_source_active_value_result(
                    act,
                    v,
                    desc.fallback_origin,
                    desc.owner_pkg,
                    desc.under_closed,
                    desc.source_key,
                  )
                None => Ok(false)
              }
            Ok(PlanEmbedResTerm(_)) => Ok(false)
          }
        Ok(PlanEmbedAnalyzePending) => {
          act.closed.pending = true
          Ok(true)
        }
        Ok(PlanEmbedAnalyzeFailed(v)) =>
          self.emit_plan_source_active_value_result(
            act,
            v,
            FieldValueDerived,
            desc.owner_pkg,
            desc.under_closed,
            desc.source_key,
          )
        Ok(PlanEmbedAnalyzeUnsupported) =>
          match desc.fallback_value {
            Some(v) =>
              self.emit_plan_source_active_value_result(
                act,
                v,
                desc.fallback_origin,
                desc.owner_pkg,
                desc.under_closed,
                desc.source_key,
              )
            None =>
              match
                self.eval_embed_descriptor_fallback_value(
                  act.view,
                  base_scope,
                  desc,
                ) {
                Err(v) => Err(v)
                Ok(PlanEmbedResScalar(v)) =>
                  self.emit_plan_source_active_value_result(
                    act,
                    v,
                    FieldValueDerived,
                    desc.owner_pkg,
                    desc.under_closed,
                    desc.source_key,
                  )
                Ok(PlanEmbedResPending) => {
                  act.closed.pending = true
                  Ok(true)
                }
                Ok(PlanEmbedResFailed(v)) =>
                  self.emit_plan_source_active_value_result(
                    act,
                    v,
                    FieldValueDerived,
                    desc.owner_pkg,
                    desc.under_closed,
                    desc.source_key,
                  )
                Ok(PlanEmbedResUnsupported) => Ok(false)
                Ok(PlanEmbedResTerm(_)) => Ok(false)
              }
          }
      }
    }
    PlanEmbedResScalar(v) =>
      self.emit_plan_source_active_value_result(
        act,
        v,
        desc.fallback_origin,
        desc.owner_pkg,
        desc.under_closed,
        desc.source_key,
      )
    PlanEmbedResPending => {
      act.closed.pending = true
      Ok(true)
    }
    PlanEmbedResFailed(v) =>
      self.emit_plan_source_active_value_result(
        act,
        v,
        FieldValueDerived,
        desc.owner_pkg,
        desc.under_closed,
        desc.source_key,
      )
    PlanEmbedResUnsupported =>
      match desc.fallback_value {
        Some(v) =>
          self.emit_plan_source_active_value_result(
            act,
            v,
            desc.fallback_origin,
            desc.owner_pkg,
            desc.under_closed,
            desc.source_key,
          )
        None =>
          match
            self.eval_embed_descriptor_fallback_value(
              act.view,
              base_scope,
              desc,
            ) {
            Err(v) => Err(v)
            Ok(PlanEmbedResScalar(v)) =>
              self.emit_plan_source_active_value_result(
                act,
                v,
                FieldValueDerived,
                desc.owner_pkg,
                desc.under_closed,
                desc.source_key,
              )
            Ok(PlanEmbedResPending) => {
              act.closed.pending = true
              Ok(true)
            }
            Ok(PlanEmbedResFailed(v)) =>
              self.emit_plan_source_active_value_result(
                act,
                v,
                FieldValueDerived,
                desc.owner_pkg,
                desc.under_closed,
                desc.source_key,
              )
            Ok(PlanEmbedResUnsupported) => Ok(false)
            Ok(PlanEmbedResTerm(_)) => Ok(false)
          }
      }
  }
}

///|
fn Evaluator::expand_plan_source_active_selector(
  self : Evaluator,
  act : PlanEmbedActiveState,
  scope : Scope,
  expr : @syntax.Expr,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
) -> Result[Bool, Value] {
  let desc = match
    self.build_plan_embed_descriptor(
      act.view,
      act.spec.scope,
      scope,
      expr,
      act.steps_prefix,
      0,
      owner_pkg_id,
      under_closed,
      true,
      plan_encoded_key([act.spec.key, path_prefix]),
      act.spec.key,
      path_prefix,
      None,
      FieldValueDerived,
      false,
    ) {
    Err(v) => return Err(v)
    Ok(d) => d
  }
  self.expand_plan_source_active_descriptor(act, desc)
}

///|
fn Evaluator::expand_plan_source_active_value_embed(
  self : Evaluator,
  act : PlanEmbedActiveState,
  field_key : FieldKey,
  value : Value,
  origin : FieldValueOrigin,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
) -> Result[Bool, Value] {
  let _ = (field_key, under_closed)
  match value {
    Struct(sv) => {
      if !sv.closed_rules.is_empty() {
        act.closed.any = true
        for ri, rule in sv.closed_rules {
          if !rule.allow_all {
            act.closed.rules.push(rule.fields.copy())
            act.closed.rule_patterns.push(rule.patterns.copy())
            act.closed.rule_owners.push(act.owner_yield_id)
            act.closed.rule_boundaries.push(
              plan_encoded_key([
                act.body_key,
                path_prefix,
                "stored",
                ri.to_string(),
              ]),
            )
          }
        }
      }
      for p in sv.patterns {
        act.out_patterns.push(p)
      }
      for fi, f in sv.fields {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let fkey = FieldKey::new(f.kind, f.name, owner_pkg_id)
        let sk = plan_encoded_key([
          path_prefix,
          "val",
          fi.to_string(),
          plan_ident_kind_tag(f.kind),
          f.name,
        ])
        act.out_value_contribs.push({
          source_key: sk,
          spec_key: act.spec.key,
          field_key: fkey,
          constraint: f.constraint,
          value: f.value,
          origin,
          steps: act.steps_prefix.copy(),
          lexical: f.kind == Regular,
          dynamic_key: false,
          identity: sk,
        })
        if !act.out_writes.contains(f.name) {
          act.out_writes.push(f.name)
        }
      }
      Ok(true)
    }
    _ => {
      act.out_embed_values.push(value)
      Ok(true)
    }
  }
}

///|
fn Evaluator::expand_plan_source_embed_value_value(
  self : Evaluator,
  sink : PlanEmbedSink,
  value : Value,
  owner_pkg_id : Int32,
  path_prefix : String,
  parent_mode : PlanBodyParent,
) -> Result[Bool, Value] {
  let _ = parent_mode
  match sink {
    PlanEmbedActive(act) =>
      self.expand_plan_source_active_value_embed(
        act,
        FieldKey::new(Regular, "", owner_pkg_id),
        value,
        FieldValueDerived,
        owner_pkg_id,
        false,
        path_prefix,
      )
    PlanEmbedView(vs) =>
      match value {
        Struct(_) =>
          self.expand_plan_value_struct_into_view(
            vs.view,
            value,
            FieldValueDerived,
            owner_pkg_id,
            path_prefix,
          )
        _ => Ok(false)
      }
  }
}

///|
fn Evaluator::expand_plan_source_embed_value(
  self : Evaluator,
  sink : PlanEmbedSink,
  parent_scope : Scope,
  expr : @syntax.Expr,
  owner_pkg_id : Int32,
  path_prefix : String,
  parent_mode : PlanBodyParent,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match plan_embed_expr_shape(expr) {
    PlanShapeOther =>
      match
        self.try_expand_embed_choice_source(
          sink, parent_scope, expr, owner_pkg_id, true, path_prefix, parent_mode,
        ) {
        Err(v) => return Err(v)
        Ok(PlanEmbedChoiceExpanded(flag)) => return Ok(flag)
        Ok(PlanEmbedChoiceNotSource) => ()
      }
    _ => ()
  }
  match plan_embed_expr_shape(expr) {
    PlanShapeStruct(decls) =>
      self.expand_plan_source_struct_scope(
        sink,
        Some(parent_scope),
        decls,
        owner_pkg_id,
        true,
        path_prefix,
        parent_mode,
      )
    PlanShapeAnd(l, r) => {
      let left_ok = match
        self.expand_plan_source_embed_value(
          sink,
          parent_scope,
          l,
          owner_pkg_id,
          plan_encoded_key([path_prefix, "L"]),
          parent_mode,
        ) {
        Err(v) => return Err(v)
        Ok(flag) => flag
      }
      let right_ok = match
        self.expand_plan_source_embed_value(
          sink,
          parent_scope,
          r,
          owner_pkg_id,
          plan_encoded_key([path_prefix, "R"]),
          parent_mode,
        ) {
        Err(v) => return Err(v)
        Ok(flag) => flag
      }
      Ok(left_ok || right_ok)
    }
    PlanShapeDefRef(_, _) =>
      match sink {
        PlanEmbedActive(_) =>
          self.expand_plan_source_embed_expr(
            sink,
            parent_scope,
            expr,
            owner_pkg_id,
            true,
            path_prefix,
            parent_mode~,
          )
        PlanEmbedView(_) => Ok(false)
      }
    PlanShapeOther =>
      match sink {
        PlanEmbedActive(act) =>
          match unwrap_plan_parens(expr) {
            Selector(_, _, _) | Index(_, _, _) =>
              self.expand_plan_source_active_selector(
                act, parent_scope, expr, owner_pkg_id, true, path_prefix,
              )
            Call(callee, args, _) =>
              if args.length() == 1 &&
                plan_callee_is_close(callee) &&
                !is_bound_in_scope(parent_scope, "close", Regular) {
                self.expand_plan_source_active_close(
                  act,
                  parent_scope,
                  args[0],
                  owner_pkg_id,
                  true,
                  path_prefix,
                  parent_mode,
                )
              } else {
                self.expand_plan_source_active_fallback(act, parent_scope, expr)
              }
            _ =>
              self.expand_plan_source_active_fallback(act, parent_scope, expr)
          }
        PlanEmbedView(_) =>
          match unwrap_plan_parens(expr) {
            Call(callee, args, _) =>
              if args.length() == 1 &&
                plan_callee_is_close(callee) &&
                !is_bound_in_scope(parent_scope, "close", Regular) {
                match plan_embed_expr_shape(args[0]) {
                  PlanShapeStruct(decls) =>
                    match
                      self.expand_plan_source_struct_scope(
                        sink,
                        Some(parent_scope),
                        decls,
                        owner_pkg_id,
                        true,
                        path_prefix,
                        parent_mode,
                      ) {
                      Err(v) => Err(v)
                      Ok(_) => Ok(true)
                    }
                  _ =>
                    self.expand_plan_source_embed_expr(
                      sink,
                      parent_scope,
                      expr,
                      owner_pkg_id,
                      true,
                      path_prefix,
                      parent_mode~,
                    )
                }
              } else {
                Ok(false)
              }
            _ => Ok(false)
          }
      }
  }
}

///|
fn plan_view_scope_field_key(
  view : PlanSourceView,
  scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
  fallback_pkg : Int32,
) -> FieldKey {
  let pkg = match view.scope_pkgs.get(scope.id) {
    Some(p) => p
    None => fallback_pkg
  }
  FieldKey::new(kind, name, pkg)
}

///|
fn plan_callee_is_close(callee : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(callee) {
    Ident("close", Regular, _) => true
    _ => false
  }
}

///|
fn Evaluator::expand_plan_source_active_field_entries(
  self : Evaluator,
  act : PlanEmbedActiveState,
  field_key : FieldKey,
  fg : FieldGroup,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
) -> Result[Bool, Value] {
  for j, entry in fg.entries {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let entry_path = plan_encoded_key([path_prefix, "fe", j.to_string()])
    match entry.payload {
      FieldExpr(expr) =>
        match
          self.expand_plan_source_embed_expr(
            PlanEmbedActive(act),
            entry.scope,
            expr,
            owner_pkg_id,
            under_closed,
            entry_path,
            parent_mode=PlanParentFieldOwner(field_key),
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      FieldValue(value, origin, owner_pkg) =>
        if plan_value_is_struct(value) {
          match
            self.expand_plan_source_active_value_embed(
              act, field_key, value, origin, owner_pkg, under_closed, entry_path,
            ) {
            Err(v) => return Err(v)
            Ok(_) => ()
          }
        } else {
          act.out_embed_values.push(value)
        }
    }
  }
  Ok(true)
}

///|
fn Evaluator::expand_plan_source_active_fallback(
  self : Evaluator,
  act : PlanEmbedActiveState,
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[Bool, Value] {
  let prev_pending = self.plan_pending
  self.plan_pending = false
  let v = self.eval_expr_in_scope(scope, expr)
  let hit_pending = self.plan_pending
  self.plan_pending = prev_pending
  if hit_pending {
    act.closed.pending = true
    return Ok(true)
  }
  match v {
    Bottom(errs) =>
      if has_resource_limit_error(errs) {
        Err(Bottom(errs))
      } else {
        for e in errs {
          act.out_errors.push(e)
        }
        Ok(true)
      }
    _ => {
      let fb_key = plan_encoded_key([
        act.spec.key,
        "fallback",
        (act.out_embed_values.length() + act.out_value_contribs.length()).to_string(),
      ])
      self.emit_plan_source_active_value_result(
        act,
        v,
        FieldValueDerived,
        self.current_pkg_id,
        false,
        fb_key,
      )
    }
  }
}

///|
fn Evaluator::expand_plan_source_active_close(
  self : Evaluator,
  act : PlanEmbedActiveState,
  scope : Scope,
  inner : @syntax.Expr,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
  parent_mode : PlanBodyParent,
) -> Result[Bool, Value] {
  let cache : Map[String, Int32] = Map([])
  let planned = match self.plan_term_for_expr_inner(scope, inner, [], cache) {
    Err(v) => return Err(v)
    Ok(opt) => opt
  }
  let pid = match planned {
    Some(id) => id
    None => {
      let desc = match
        self.build_plan_embed_descriptor(
          act.view,
          act.spec.scope,
          scope,
          inner,
          act.steps_prefix,
          0,
          owner_pkg_id,
          under_closed,
          true,
          plan_encoded_key([act.spec.key, path_prefix, "c"]),
          act.spec.key,
          path_prefix,
          None,
          FieldValueDerived,
          true,
        ) {
        Err(v) => return Err(v)
        Ok(d) => d
      }
      return self.expand_plan_source_active_descriptor(act, desc)
    }
  }
  match self.demand_close_term(pid) {
    DemandCloseWaiting => {
      act.closed.pending = true
      Ok(true)
    }
    DemandCloseFailed(v) =>
      if plan_embed_value_is_resource_error(v) {
        Err(v)
      } else {
        match v {
          Bottom(errs) =>
            for e in errs {
              act.out_errors.push(e)
            }
          _ =>
            act.out_errors.push(
              CueError::new(InvalidOp, "close argument failed"),
            )
        }
        Ok(true)
      }
    DemandCloseReady(closed) =>
      self.expand_plan_term_embed_active(
        act, closed, scope, owner_pkg_id, under_closed, path_prefix, parent_mode,
      )
  }
}

///|
fn Evaluator::expand_plan_source_active_regular_binding(
  self : Evaluator,
  act : PlanEmbedActiveState,
  scope : Scope,
  name : String,
  original_expr : @syntax.Expr,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
) -> Result[Bool, Value] {
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    for ab in sc.aliases {
      if ab.name == name {
        let vkey = plan_encoded_key([sc.id.to_string(), "A", name])
        if act.binding_visited.contains(vkey) {
          act.out_errors.push(
            CueError::new(
              CycleError,
              "cyclic embedded reference involving `\{name}`",
              span=original_expr.span(),
            ),
          )
          return Ok(true)
        }
        act.binding_visited.push(vkey)
        let result = match ab.target {
          FieldAlias(fscope, kind, fname) =>
            match find_lexical_field_group_owner(fscope, kind, fname) {
              Some((owner_scope, fg)) => {
                let fkey = plan_view_scope_field_key(
                  act.view,
                  owner_scope,
                  kind,
                  fname,
                  owner_pkg_id,
                )
                self.expand_plan_source_active_field_entries(
                  act,
                  fkey,
                  fg,
                  owner_pkg_id,
                  under_closed,
                  plan_encoded_key([path_prefix, "alias"]),
                )
              }
              None => Ok(true)
            }
          ExprAlias(tscope, expr) =>
            self.expand_plan_source_embed_expr(
              PlanEmbedActive(act),
              tscope,
              expr,
              owner_pkg_id,
              under_closed,
              plan_encoded_key([path_prefix, "alias"]),
              parent_mode=PlanParentAliasTarget(name),
            )
          SelfStructAlias(_) =>
            self.expand_plan_source_active_fallback(act, scope, original_expr)
          ValueAlias(v) =>
            match
              act.view.plan_source_aliases.get(
                plan_alias_source_key(sc.id, name),
              ) {
              Some(src) => {
                let desc = match
                  self.build_plan_embed_descriptor(
                    act.view,
                    act.spec.scope,
                    scope,
                    original_expr,
                    act.steps_prefix,
                    0,
                    src.owner_pkg,
                    src.under_closed,
                    true,
                    plan_encoded_key([src.identity, path_prefix, "src"]),
                    act.spec.key,
                    src.identity,
                    Some(v),
                    FieldValueDerived,
                    false,
                  ) {
                  Err(v) => return Err(v)
                  Ok(d) => d
                }
                self.expand_plan_source_active_descriptor(act, desc)
              }
              None =>
                self.expand_plan_source_active_value_embed(
                  act,
                  FieldKey::new(Regular, "", owner_pkg_id),
                  v,
                  FieldValueDerived,
                  owner_pkg_id,
                  under_closed,
                  plan_encoded_key([path_prefix, "val"]),
                )
            }
        }
        let _ = act.binding_visited.pop()
        return result
      }
    }
    for lb in sc.lets {
      if lb.name == name {
        let vkey = plan_encoded_key([sc.id.to_string(), "L", name])
        if act.binding_visited.contains(vkey) {
          act.out_errors.push(
            CueError::new(
              CycleError,
              "cyclic embedded reference involving `\{name}`",
              span=original_expr.span(),
            ),
          )
          return Ok(true)
        }
        act.binding_visited.push(vkey)
        let result = self.expand_plan_source_embed_expr(
          PlanEmbedActive(act),
          lb.decl_scope,
          lb.expr,
          owner_pkg_id,
          under_closed,
          plan_encoded_key([path_prefix, "let"]),
          parent_mode=PlanParentLetBinding(name),
        )
        let _ = act.binding_visited.pop()
        return result
      }
    }
    if scope_has_lexical_field(sc, Regular, name) {
      match find_lexical_field_group_owner(sc, Regular, name) {
        Some((owner_scope, fg)) => {
          let vkey = plan_encoded_key([
            owner_scope.id.to_string(),
            "F",
            "R",
            name,
          ])
          if act.binding_visited.contains(vkey) {
            act.out_errors.push(
              CueError::new(
                CycleError,
                "cyclic embedded reference involving `\{name}`",
                span=original_expr.span(),
              ),
            )
            return Ok(true)
          }
          act.binding_visited.push(vkey)
          let fkey = plan_view_scope_field_key(
            act.view,
            owner_scope,
            Regular,
            name,
            owner_pkg_id,
          )
          let result = self.expand_plan_source_active_field_entries(
            act,
            fkey,
            fg,
            owner_pkg_id,
            under_closed,
            plan_encoded_key([path_prefix, "field"]),
          )
          let _ = act.binding_visited.pop()
          return result
        }
        None => return Ok(true)
      }
    }
    cur = sc.parent
  }
  self.expand_plan_source_active_fallback(act, scope, original_expr)
}

///|
fn Evaluator::expand_plan_source_embed_expr(
  self : Evaluator,
  sink : PlanEmbedSink,
  pscope : Scope,
  expr : @syntax.Expr,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
  parent_mode~ : PlanBodyParent = PlanParentCurrent,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let expr_span = expr.span()
  match plan_embed_expr_shape(expr) {
    PlanShapeOther =>
      match
        self.try_expand_embed_choice_source(
          sink, pscope, expr, owner_pkg_id, under_closed, path_prefix, parent_mode,
        ) {
        Err(v) => return Err(v)
        Ok(PlanEmbedChoiceExpanded(flag)) => return Ok(flag)
        Ok(PlanEmbedChoiceNotSource) => ()
      }
    _ => ()
  }
  match plan_embed_expr_shape(expr) {
    PlanShapeStruct(decls) =>
      self.expand_plan_source_struct_scope(
        sink,
        Some(pscope),
        decls,
        owner_pkg_id,
        under_closed,
        path_prefix,
        parent_mode,
      )
    PlanShapeAnd(left, right) => {
      let rules_before = match sink {
        PlanEmbedActive(act) => act.closed.rules.length()
        PlanEmbedView(_) => 0
      }
      let contrib_start = match sink {
        PlanEmbedActive(act) => act.out_contribs.length()
        PlanEmbedView(_) => 0
      }
      let left_ok = match
        self.expand_plan_source_embed_expr(
          sink,
          pscope,
          left,
          owner_pkg_id,
          under_closed,
          plan_encoded_key([path_prefix, "L"]),
          parent_mode~,
        ) {
        Err(v) => return Err(v)
        Ok(flag) => flag
      }
      let right_ok = match
        self.expand_plan_source_embed_expr(
          sink,
          pscope,
          right,
          owner_pkg_id,
          under_closed,
          plan_encoded_key([path_prefix, "R"]),
          parent_mode~,
        ) {
        Err(v) => return Err(v)
        Ok(flag) => flag
      }
      match sink {
        PlanEmbedActive(act) =>
          if act.closed.rules.length() > rules_before {
            let rejected : Map[String, Bool] = Map([])
            for i in contrib_start..<act.out_contribs.length() {
              let c = act.out_contribs[i]
              if c.kind != Regular ||
                c.constraint == Optional ||
                c.pattern_generated {
                continue
              }
              let mut allowed = true
              for ri in rules_before..<act.closed.rules.length() {
                if !act.closed.rules[ri].contains(c.name) {
                  allowed = false
                }
              }
              if !allowed && !rejected.contains(c.name) {
                rejected.set(c.name, true)
                act.out_errors.push(
                  CueError::new(
                    FieldNotAllowed,
                    "field `\{c.name}` not allowed in closed struct",
                    span=c.expr.span(),
                  ).with_prefix(c.name),
                )
              }
            }
          }
        PlanEmbedView(_) => ()
      }
      Ok(left_ok || right_ok)
    }
    PlanShapeDefRef(name, kind) =>
      match find_lexical_field_group_owner(pscope, kind, name) {
        Some((owner_scope, fg)) => {
          let def_pkg = match sink {
            PlanEmbedView(vs) =>
              match vs.view.scope_pkgs.get(owner_scope.id) {
                Some(pkg) => pkg
                None => owner_pkg_id
              }
            PlanEmbedActive(act) =>
              match act.view.scope_pkgs.get(owner_scope.id) {
                Some(pkg) => pkg
                None => owner_pkg_id
              }
          }
          let mut is_active = false
          let active_allowed : Array[String] = []
          let active_start = match sink {
            PlanEmbedActive(act) => {
              is_active = true
              act.closed.any = true
              for entry in fg.entries {
                match entry.payload {
                  FieldExpr(expr) =>
                    match
                      self.collect_plan_embed_regular_names(
                        entry.scope,
                        expr,
                        active_allowed,
                        [],
                      ) {
                      Err(v) => return Err(v)
                      Ok(_) => ()
                    }
                  FieldValue(value, _, _) =>
                    if value is Struct(sv) {
                      for f in sv.fields {
                        if f.kind == Regular {
                          plan_add_regular_name(active_allowed, f.name)
                        }
                      }
                    }
                }
              }
              act.out_contribs.length()
            }
            PlanEmbedView(_) => 0
          }
          let mut child_closed = false
          for j, entry in fg.entries {
            match entry.payload {
              FieldExpr(expr) =>
                match
                  self.expand_plan_source_embed_value(
                    sink,
                    entry.scope,
                    expr,
                    def_pkg,
                    plan_encoded_key([path_prefix, "e", j.to_string()]),
                    PlanParentFieldOwner(FieldKey::new(kind, name, def_pkg)),
                  ) {
                  Err(v) => return Err(v)
                  Ok(flag) => if flag { child_closed = true }
                }
              FieldValue(value, _, _) =>
                if plan_value_is_struct(value) {
                  match
                    self.expand_plan_source_embed_value_value(
                      sink,
                      value,
                      def_pkg,
                      plan_encoded_key([path_prefix, "e", j.to_string()]),
                      PlanParentFieldOwner(FieldKey::new(kind, name, def_pkg)),
                    ) {
                    Err(v) => return Err(v)
                    Ok(flag) => if flag { child_closed = true }
                  }
                } else {
                  match sink {
                    PlanEmbedActive(act) => act.out_embed_values.push(value)
                    PlanEmbedView(_) => ()
                  }
                }
            }
          }
          if is_active {
            match sink {
              PlanEmbedActive(act) => {
                for i in active_start..<act.out_contribs.length() {
                  let c = act.out_contribs[i]
                  if c.kind == Regular &&
                    !c.pattern_generated &&
                    !active_allowed.contains(c.name) {
                    active_allowed.push(c.name)
                  }
                }
                act.closed.rules.push(active_allowed)
                act.closed.rule_patterns.push([])
                act.closed.rule_owners.push(act.owner_yield_id)
                act.closed.rule_boundaries.push(
                  plan_encoded_key([path_prefix, "def"]),
                )
                if child_closed {
                  act.closed.any = true
                }
              }
              PlanEmbedView(_) => ()
            }
          }
          Ok(true)
        }
        None =>
          match sink {
            PlanEmbedActive(act) => {
              act.out_errors.push(
                CueError::new(
                  UndefinedRef,
                  "undefined reference `\{name}`",
                  span=expr_span,
                ),
              )
              Ok(true)
            }
            PlanEmbedView(_) => Ok(false)
          }
      }
    PlanShapeOther =>
      match sink {
        PlanEmbedActive(act) =>
          match unwrap_plan_parens(expr) {
            Ident(name, Regular, _) =>
              self.expand_plan_source_active_regular_binding(
                act, pscope, name, expr, owner_pkg_id, under_closed, path_prefix,
              )
            Selector(_, _, _) | Index(_, _, _) =>
              self.expand_plan_source_active_selector(
                act, pscope, expr, owner_pkg_id, under_closed, path_prefix,
              )
            Call(callee, args, _) =>
              if args.length() == 1 &&
                plan_callee_is_close(callee) &&
                !is_bound_in_scope(pscope, "close", Regular) {
                self.expand_plan_source_active_close(
                  act,
                  pscope,
                  args[0],
                  owner_pkg_id,
                  under_closed,
                  plan_encoded_key([path_prefix, "closecall"]),
                  parent_mode,
                )
              } else {
                self.expand_plan_source_active_fallback(act, pscope, expr)
              }
            _ => self.expand_plan_source_active_fallback(act, pscope, expr)
          }
        PlanEmbedView(vs) => {
          let close_struct : Array[@syntax.Decl]? = match
            unwrap_plan_parens(expr) {
            Call(callee, args, _) =>
              if args.length() == 1 &&
                plan_callee_is_close(callee) &&
                !is_bound_in_scope(pscope, "close", Regular) {
                match plan_embed_expr_shape(args[0]) {
                  PlanShapeStruct(decls) => Some(decls)
                  _ => None
                }
              } else {
                None
              }
            _ => None
          }
          match close_struct {
            Some(decls) =>
              match
                self.expand_plan_source_struct_scope(
                  sink,
                  Some(pscope),
                  decls,
                  owner_pkg_id,
                  true,
                  path_prefix,
                  parent_mode,
                ) {
                Err(v) => Err(v)
                Ok(_) => Ok(true)
              }
            None => {
              // A projection contributes the same constraints whether written
              // directly inside a literal or emitted by a comprehension.
              vs.view.sources.push({
                key: path_prefix,
                participant: vs.participant,
                owner_pkg: owner_pkg_id,
                under_closed,
                scope: pscope,
                kind: PlanSourceProjection(expr),
              })
              Ok(false)
            }
          }
        }
      }
  }
}

///|
fn Evaluator::expand_plan_source_struct_scope(
  self : Evaluator,
  sink : PlanEmbedSink,
  parent_scope : Scope?,
  decls : Array[@syntax.Decl],
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
  parent_mode : PlanBodyParent,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match sink {
    PlanEmbedActive(act) =>
      self.eval_plan_source_active_body(
        act,
        match parent_scope {
          Some(sc) => sc
          None =>
            return Err(bottom_err(InvalidOp, "missing active parent scope"))
        },
        decls,
        plan_encoded_key([path_prefix, "body"]),
        owner_pkg_id,
        under_closed,
        parent_mode,
        false,
      )
    PlanEmbedView(vs) => {
      let view = vs.view
      let participant = vs.participant
      let pscope = self.new_scope(parent_scope)
      pscope.owner_pkg_id = owner_pkg_id
      view.plan_scope_ids.set(pscope.id, true)
      view.scope_pkgs.set(pscope.id, owner_pkg_id)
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
        let key_text = field_key_cache_key(
          FieldKey::new(fg.kind, fg.name, owner_pkg_id),
        )
        match view.slot_index.get(key_text) {
          Some(found) => {
            let shared = view.slot_groups[found]
            shared.constraint = merge_field_constraint(
              shared.constraint,
              fg.constraint,
            )
            for entry in fg.entries {
              shared.entries.push(entry)
            }
            shared.state = Unstarted
            pscope.fields[fi] = shared
          }
          None => {
            view.slot_index.set(key_text, view.slot_groups.length())
            view.slot_groups.push(fg)
            view.slot_owner_scopes.push(pscope)
          }
        }
      }
      let mut closed_any = false
      for di, decl in decls {
        match decl {
          Field(labels, value, attrs, span) =>
            if !labels.is_empty() {
              let (first, rhs) = desugar_chained_field(
                labels, value, attrs, span,
              )
              let key = path_prefix + "/d" + di.to_string()
              match first.label {
                DynamicExpr(_, _) | DynamicInterp(_, _) =>
                  view.sources.push({
                    key,
                    participant,
                    owner_pkg: owner_pkg_id,
                    under_closed,
                    scope: pscope,
                    kind: PlanSourceDynamic(first, first.constraint, rhs, span),
                  })
                Pattern(alias_opt, key_expr, _) =>
                  view.sources.push({
                    key,
                    participant,
                    owner_pkg: owner_pkg_id,
                    under_closed,
                    scope: pscope,
                    kind: PlanSourcePattern(alias_opt, key_expr, rhs, span),
                  })
                _ => ()
              }
            }
          Comprehension(clauses, body, span) =>
            view.sources.push({
              key: path_prefix + "/d" + di.to_string(),
              participant,
              owner_pkg: owner_pkg_id,
              under_closed,
              scope: pscope,
              kind: PlanSourceComp(clauses, body, span),
            })
          Embed(expr, _, _) =>
            match
              self.expand_plan_source_embed_expr(
                sink,
                pscope,
                expr,
                owner_pkg_id,
                under_closed,
                path_prefix + "/e" + di.to_string(),
              ) {
              Err(v) => return Err(v)
              Ok(flag) => if flag { closed_any = true }
            }
          _ => ()
        }
      }
      Ok(closed_any)
    }
  }
}

///|
fn plan_push_regular_field(out : Array[String], name : String) -> Unit {
  if !out.contains(name) {
    out.push(name)
  }
}

///|
fn plan_collect_active_decl_fields(
  out_contribs : Array[PlanContribution],
  c0 : Int32,
  out : Array[String],
) -> Unit {
  for i in c0..<out_contribs.length() {
    let c = out_contribs[i]
    if c.kind == Regular &&
      c.constraint != Optional &&
      !c.dynamic_key &&
      !c.pattern_generated {
      plan_push_regular_field(out, c.name)
    }
  }
}

///|
fn plan_collect_active_closed_embed_fields(
  out_embed_sources : Array[PlanEmbedSourceDesc],
  e0 : Int32,
  out : Array[String],
) -> Unit {
  for i in e0..<out_embed_sources.length() {
    let d = out_embed_sources[i]
    if d.closed {
      for m in d.resolved_fields {
        if m.key.kind == Regular && m.constraint != Optional {
          plan_push_regular_field(out, m.key.name)
        }
      }
    }
  }
}

///|
fn Evaluator::eval_plan_source_active_body(
  self : Evaluator,
  st : PlanEmbedActiveState,
  parent_scope : Scope,
  decls : Array[@syntax.Decl],
  body_key : String,
  owner_pkg_id : Int32,
  under_closed : Bool,
  parent_mode : PlanBodyParent,
  is_comprehension_body : Bool,
) -> Result[Bool, Value] {
  let view = st.view
  let self_allowed = st.self_allowed
  let static_fields : Array[PlanBodyField] = []
  let lets : Array[(String, @syntax.Expr)] = []
  let direct_fields : Array[String] = []
  for di, decl in decls {
    match decl {
      Let(name, expr, _) => lets.push((name, expr))
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(name, kind, _) =>
              if !(kind == Regular && !plan_self_allows(self_allowed, name)) {
                static_fields.push({
                  decl_idx: di,
                  kind,
                  name,
                  constraint: first.constraint,
                  expr: rhs,
                  alias_name: first.alias_name,
                  lexical: true,
                })
              }
            StringLit(name, _) =>
              if plan_self_allows(self_allowed, name) {
                static_fields.push({
                  decl_idx: di,
                  kind: Regular,
                  name,
                  constraint: first.constraint,
                  expr: rhs,
                  alias_name: first.alias_name,
                  lexical: false,
                })
              }
            DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) => ()
          }
        }
      _ => ()
    }
  }
  let desc : PlanBodyScope = {
    key: body_key,
    owner_pkg: owner_pkg_id,
    under_closed,
    parent: parent_mode,
    static_fields,
    lets,
  }
  let steps = st.steps_prefix.copy()
  steps.push(PlanScopeBody(desc))
  let prefix_lex_key = plan_steps_lex_key(st.steps_prefix)
  let cache_key = plan_body_scope_cache_key(desc, prefix_lex_key)
  let body_scope = match
    self.get_or_create_plan_body_scope(view, desc, parent_scope, cache_key) {
    Err(v) => return Err(v)
    Ok(sc) => sc
  }
  for f in static_fields {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let fkey = FieldKey::new(f.kind, f.name, owner_pkg_id)
    let key_text = field_key_cache_key(fkey)
    let (si, group) = match view.slot_index.get(key_text) {
      Some(si) => (si, view.slot_groups[si])
      None =>
        return Err(
          bottom_err(
            ResourceLimit,
            "missing pre-registered comprehension body slot",
          ),
        )
    }
    group.constraint = merge_field_constraint(group.constraint, f.constraint)
    group.state = Unstarted
    let sk = plan_body_field_source_key(body_key, f.decl_idx, f.kind, f.name)
    match
      self.attach_plan_source_entry(
        view,
        st.spec.key,
        sk,
        si,
        group,
        body_scope,
        f.expr,
      ) {
      Err(v) => return Err(v)
      Ok(_) => ()
    }
  }
  let rules_before = st.closed.rules.length()
  for di, decl in decls {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let direct_c0 = st.out_contribs.length()
    let direct_e0 = st.out_embed_sources.length()
    let direct_r0 = st.closed.rules.length()
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(name, kind, _) =>
              if kind == Regular && !plan_self_allows(self_allowed, name) {
                st.out_errors.push(
                  CueError::new(
                    CycleError,
                    "field `\{name}` not allowed by earlier comprehension or reference cycle",
                    span~,
                  ),
                )
              } else {
                let sk = plan_body_field_source_key(body_key, di, kind, name)
                st.out_contribs.push({
                  source_key: sk,
                  spec_key: st.spec.key,
                  steps,
                  kind,
                  name,
                  constraint: first.constraint,
                  expr: rhs,
                  owner_pkg: owner_pkg_id,
                  lexical: true,
                  dynamic_key: false,
                  pattern_generated: false,
                })
                if !st.out_writes.contains(name) {
                  st.out_writes.push(name)
                }
              }
            StringLit(name, _) =>
              if !plan_self_allows(self_allowed, name) {
                st.out_errors.push(
                  CueError::new(
                    CycleError,
                    "field `\{name}` not allowed by earlier comprehension or reference cycle",
                    span~,
                  ),
                )
              } else {
                let sk = plan_body_field_source_key(body_key, di, Regular, name)
                st.out_contribs.push({
                  source_key: sk,
                  spec_key: st.spec.key,
                  steps,
                  kind: Regular,
                  name,
                  constraint: first.constraint,
                  expr: rhs,
                  owner_pkg: owner_pkg_id,
                  lexical: false,
                  dynamic_key: false,
                  pattern_generated: false,
                })
                if !st.out_writes.contains(name) {
                  st.out_writes.push(name)
                }
              }
            DynamicExpr(label_expr, lspan) => {
              let kv = self.resolve_for_op(
                self.eval_expr_in_scope(body_scope, label_expr),
              )
              match kv {
                Bottom(errs) if has_resource_limit_error(errs) =>
                  return Err(Bottom(errs))
                Bottom(errs) =>
                  for e in errs {
                    st.out_errors.push(e)
                  }
                String(dyn_name) =>
                  if !plan_self_allows(self_allowed, dyn_name) {
                    st.out_errors.push(
                      CueError::new(
                        CycleError,
                        "field `\{dyn_name}` not allowed by earlier comprehension or reference cycle",
                        span~,
                      ),
                    )
                  } else {
                    let sk = plan_encoded_key([
                      body_key,
                      "dyn",
                      di.to_string(),
                      dyn_name,
                    ])
                    let dyn_steps = steps.copy()
                    match first.alias_name {
                      Some(alias_name) =>
                        dyn_steps.push(
                          PlanScopeFieldAliases([
                            (alias_name, Regular, dyn_name),
                          ]),
                        )
                      None => ()
                    }
                    st.out_contribs.push({
                      source_key: sk,
                      spec_key: st.spec.key,
                      steps: dyn_steps,
                      kind: Regular,
                      name: dyn_name,
                      constraint: first.constraint,
                      expr: rhs,
                      owner_pkg: owner_pkg_id,
                      lexical: false,
                      dynamic_key: true,
                      pattern_generated: false,
                    })
                    if !st.out_writes.contains(dyn_name) {
                      st.out_writes.push(dyn_name)
                    }
                    let fkey = FieldKey::new(Regular, dyn_name, owner_pkg_id)
                    let (si, group) = match
                      self.ensure_plan_source_slot(
                        view,
                        fkey,
                        first.constraint,
                        body_scope,
                      ) {
                      Err(v) => return Err(v)
                      Ok(pair) => pair
                    }
                    if find_field_group(body_scope, Regular, dyn_name) is None {
                      body_scope.fields.push(group)
                    }
                    match
                      self.attach_plan_source_entry(
                        view,
                        st.spec.key,
                        sk,
                        si,
                        group,
                        body_scope,
                        rhs,
                      ) {
                      Err(v) => return Err(v)
                      Ok(_) => ()
                    }
                    match first.alias_name {
                      Some(alias_name) => {
                        let mut exists = false
                        for ab in body_scope.aliases {
                          if ab.name == alias_name {
                            exists = true
                          }
                        }
                        if !exists {
                          body_scope.aliases.push({
                            name: alias_name,
                            target: FieldAlias(body_scope, Regular, dyn_name),
                            state: Unstarted,
                          })
                        }
                      }
                      None => ()
                    }
                  }
                other => {
                  let k = if is_concrete_value(other) {
                    TypeConflict
                  } else {
                    Incomplete
                  }
                  st.out_errors.push(
                    CueError::new(
                      k,
                      "dynamic field label must evaluate to a concrete string",
                      span=lspan,
                    ),
                  )
                }
              }
            }
            DynamicInterp(parts, lspan) => {
              let kv = self.eval_string_interp(body_scope, parts, lspan)
              match kv {
                Bottom(errs) if has_resource_limit_error(errs) =>
                  return Err(Bottom(errs))
                Bottom(errs) =>
                  for e in errs {
                    st.out_errors.push(e)
                  }
                String(dyn_name) =>
                  if !plan_self_allows(self_allowed, dyn_name) {
                    st.out_errors.push(
                      CueError::new(
                        CycleError,
                        "field `\{dyn_name}` not allowed by earlier comprehension or reference cycle",
                        span~,
                      ),
                    )
                  } else {
                    let sk = plan_encoded_key([
                      body_key,
                      "dyn",
                      di.to_string(),
                      dyn_name,
                    ])
                    let dyn_steps = steps.copy()
                    match first.alias_name {
                      Some(alias_name) =>
                        dyn_steps.push(
                          PlanScopeFieldAliases([
                            (alias_name, Regular, dyn_name),
                          ]),
                        )
                      None => ()
                    }
                    st.out_contribs.push({
                      source_key: sk,
                      spec_key: st.spec.key,
                      steps: dyn_steps,
                      kind: Regular,
                      name: dyn_name,
                      constraint: first.constraint,
                      expr: rhs,
                      owner_pkg: owner_pkg_id,
                      lexical: false,
                      dynamic_key: true,
                      pattern_generated: false,
                    })
                    if !st.out_writes.contains(dyn_name) {
                      st.out_writes.push(dyn_name)
                    }
                    let fkey = FieldKey::new(Regular, dyn_name, owner_pkg_id)
                    let (si, group) = match
                      self.ensure_plan_source_slot(
                        view,
                        fkey,
                        first.constraint,
                        body_scope,
                      ) {
                      Err(v) => return Err(v)
                      Ok(pair) => pair
                    }
                    if find_field_group(body_scope, Regular, dyn_name) is None {
                      body_scope.fields.push(group)
                    }
                    match
                      self.attach_plan_source_entry(
                        view,
                        st.spec.key,
                        sk,
                        si,
                        group,
                        body_scope,
                        rhs,
                      ) {
                      Err(v) => return Err(v)
                      Ok(_) => ()
                    }
                    match first.alias_name {
                      Some(alias_name) => {
                        let mut exists = false
                        for ab in body_scope.aliases {
                          if ab.name == alias_name {
                            exists = true
                          }
                        }
                        if !exists {
                          body_scope.aliases.push({
                            name: alias_name,
                            target: FieldAlias(body_scope, Regular, dyn_name),
                            state: Unstarted,
                          })
                        }
                      }
                      None => ()
                    }
                  }
                other => {
                  let k = if is_concrete_value(other) {
                    TypeConflict
                  } else {
                    Incomplete
                  }
                  st.out_errors.push(
                    CueError::new(
                      k,
                      "dynamic interpolated label must evaluate to a string",
                      span=lspan,
                    ),
                  )
                }
              }
            }
            Pattern(alias_opt, key_expr, _) =>
              match
                self.eval_plan_source_pattern_into(
                  view,
                  st.spec,
                  body_scope,
                  steps,
                  plan_encoded_key([body_key, "p", di.to_string()]),
                  alias_opt,
                  key_expr,
                  rhs,
                  st.out_contribs,
                  st.out_patterns,
                  st.out_raw,
                  st.out_writes,
                ) {
                Err(v) => return Err(v)
                Ok(_) => ()
              }
          }
        }
      Let(_, _, _) => ()
      Embed(expr, _, _) => {
        let sink = PlanEmbedActive({ ..st, body_key, steps_prefix: steps, })
        match
          self.expand_plan_source_embed_expr(
            sink,
            body_scope,
            expr,
            owner_pkg_id,
            under_closed,
            plan_encoded_key([body_key, "e", di.to_string()]),
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
      Comprehension(clauses2, body2, _span2) => {
        let nested_path = plan_encoded_key([body_key, "d", di.to_string()])
        let nested_group = plan_encoded_key([nested_path, "group"])
        let nested_parent = Some(st.owner_yield_id)
        match
          self.eval_plan_source_comp_clauses(
            view,
            st.spec,
            body_scope,
            clauses2,
            0,
            body2,
            nested_path,
            steps,
            st.out_contribs,
            st.out_value_contribs,
            st.out_embed_sources,
            st.out_patterns,
            st.out_raw,
            st.out_errors,
            st.out_writes,
            st.out_embed_values,
            st.closed,
            self_allowed~,
            group_id=nested_group,
            parent_yield=nested_parent,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
      Ellipsis(span) =>
        st.out_errors.push(
          CueError::new(
            InvalidOp,
            "ellipsis is not supported in comprehension body",
            span~,
          ),
        )
      Attribute(_) => ()
    }
    match decl {
      Field(_, _, _, _) =>
        plan_collect_active_decl_fields(
          st.out_contribs,
          direct_c0,
          direct_fields,
        )
      Embed(_, _, _) => {
        plan_collect_active_closed_embed_fields(
          st.out_embed_sources,
          direct_e0,
          direct_fields,
        )
        if st.closed.rules.length() > direct_r0 {
          plan_collect_active_decl_fields(
            st.out_contribs,
            direct_c0,
            direct_fields,
          )
        }
      }
      _ => ()
    }
  }
  let own_rule_indices : Array[Int32] = []
  for i, owner in st.closed.rule_owners {
    if owner == st.owner_yield_id {
      own_rule_indices.push(i)
    }
  }
  let rejected_fields : Array[String] = []
  if is_comprehension_body && !own_rule_indices.is_empty() {
    let rejected : Map[String, Bool] = Map([])
    for f in static_fields {
      if f.kind != Regular || f.constraint == Optional {
        continue
      }
      let mut allowed = false
      for ri in own_rule_indices {
        let mut rule_ok = st.closed.rules[ri].contains(f.name)
        if !rule_ok {
          for pat in st.closed.rule_patterns[ri] {
            match
              key_matches(
                pat,
                f.name,
                self.budget,
                validator?=self.validator_resolver,
              ) {
              Err(e) => return Err(Bottom([e]))
              Ok(true) => {
                rule_ok = true
                break
              }
              Ok(false) => ()
            }
          }
        }
        if rule_ok {
          allowed = true
          break
        }
      }
      if !allowed && !rejected.contains(f.name) {
        rejected.set(f.name, true)
        rejected_fields.push(f.name)
        st.out_errors.push(
          CueError::new(
            FieldNotAllowed,
            "field `\{f.name}` not allowed in closed struct",
            span=f.expr.span(),
          ).with_prefix(f.name),
        )
      }
    }
  }
  if is_comprehension_body {
    let own_rules : Array[PlanYieldRule] = []
    for ri in own_rule_indices {
      let boundary = if ri < st.closed.rule_boundaries.length() {
        st.closed.rule_boundaries[ri]
      } else {
        ""
      }
      own_rules.push({
        fields: st.closed.rules[ri].copy(),
        patterns: st.closed.rule_patterns[ri].copy(),
        boundary,
      })
    }
    st.closed.yield_groups.push({
      group_id: st.yield_group_id,
      parent_yield: st.parent_yield,
      yield_id: body_key,
      fields: direct_fields,
      rejected_fields,
      rules: own_rules,
    })
  }
  Ok(st.closed.rules.length() > rules_before)
}

///|
fn plan_apply_selection_pairs(
  base : Map[String, Int32],
  pairs : Array[(String, Int32)],
) -> Map[String, Int32] {
  let out = base.copy()
  for pair in pairs {
    let (key, ordinal) = pair
    out.set(key, ordinal)
  }
  out
}

///|
fn plan_merge_selection_pairs(
  base : Array[(String, Int32)],
  extra : Array[(String, Int32)],
) -> Array[(String, Int32)] {
  if extra.is_empty() {
    return base.copy()
  }
  let map : Map[String, Int32] = Map([])
  for pair in base {
    let (key, ordinal) = pair
    map.set(key, ordinal)
  }
  for pair in extra {
    let (key, ordinal) = pair
    map.set(key, ordinal)
  }
  plan_selection_pairs(map)
}

///|
fn plan_participant_prefix(pid : Int32, occurrence : Int32) -> String {
  if occurrence == 0 {
    plan_encoded_key(["p", pid.to_string()])
  } else {
    plan_encoded_key(["p", pid.to_string(), occurrence.to_string()])
  }
}

///|
fn plan_rebase_selection_pairs(
  pid : Int32,
  occurrence : Int32,
  pairs : Array[(String, Int32)],
) -> Array[(String, Int32)] {
  if occurrence == 0 || pairs.is_empty() {
    return pairs.copy()
  }
  let old_prefix = plan_participant_prefix(pid, 0)
  let new_prefix = plan_participant_prefix(pid, occurrence)
  let out : Array[(String, Int32)] = []
  for pair in pairs {
    let (key, ordinal) = pair
    if key.has_prefix(old_prefix) {
      let suffix = key[old_prefix.length():].to_owned()
      if suffix.is_empty() || suffix.has_prefix("/") {
        out.push(("\{new_prefix}\{suffix}", ordinal))
      } else {
        out.push((key, ordinal))
      }
    } else {
      out.push((key, ordinal))
    }
  }
  out
}

///|
fn Evaluator::build_plan_source_view(
  self : Evaluator,
  participants : Array[Int32],
  closed_pids : Map[Int32, Bool],
  participant_selections : Array[Array[(String, Int32)]],
) -> Result[PlanSourceView, Value] {
  self.plan_choice_selected_fields = Map([])
  let view : PlanSourceView = {
    slot_groups: [],
    slot_owner_scopes: [],
    slot_index: Map([]),
    plan_scope_ids: Map([]),
    sources: [],
    closed_flags: [],
    static_entry_counts: [],
    injected_entries: Map([]),
    body_scopes: Map([]),
    contribution_entries: Map([]),
    scope_pkgs: Map([]),
    value_patterns: [],
    value_closed_rules: [],
    value_deferred_ids: [],
    plan_source_aliases: Map([]),
    plan_alias_projections: Map([]),
    list_roots: Map([]),
    participant_selections: [],
  }
  for sel in participant_selections {
    view.participant_selections.push(sel.copy())
  }
  let pid_seen : Map[Int32, Int32] = Map([])
  for idx, pid in participants {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let occurrence = match pid_seen.get(pid) {
      Some(n) => n
      None => 0
    }
    pid_seen.set(pid, occurrence + 1)
    let prefix = plan_participant_prefix(pid, occurrence)
    let saved_sel = self.plan_choice_selection
    let raw_sel = if idx >= 0 && idx < participant_selections.length() {
      participant_selections[idx]
    } else {
      []
    }
    let extra_sel = plan_rebase_selection_pairs(pid, occurrence, raw_sel)
    if idx >= 0 && idx < view.participant_selections.length() {
      view.participant_selections[idx] = extra_sel.copy()
    }
    if !extra_sel.is_empty() {
      self.plan_choice_selection = plan_apply_selection_pairs(
        saved_sel, extra_sel,
      )
    }
    let step_res : Result[Bool, Value] = match self.plan_nodes[pid] {
      PStruct(node) => {
        let sink = PlanEmbedView({ view, participant: idx, })
        self.expand_plan_source_struct_scope(
          sink,
          node.parent_scope,
          node.decls,
          node.owner_pkg_id,
          closed_pids.contains(pid),
          prefix,
          PlanParentCurrent,
        )
      }
      PValue(v, origin, owner_pkg) =>
        self.expand_plan_value_struct_into_view(
          view, v, origin, owner_pkg, prefix,
        )
      _ => Ok(false)
    }
    self.plan_choice_selection = saved_sel
    match step_res {
      Err(v) => return Err(v)
      Ok(flag) => view.closed_flags.push(flag)
    }
  }
  for g in view.slot_groups {
    view.static_entry_counts.push(g.entries.length())
  }
  Ok(view)
}

///|
fn Evaluator::expand_plan_value_struct_into_view(
  self : Evaluator,
  view : PlanSourceView,
  value : Value,
  origin : FieldValueOrigin,
  owner_pkg_id : Int32,
  path_prefix : String,
) -> Result[Bool, Value] {
  match value {
    Struct(sv) => {
      let pscope = self.new_scope(None)
      pscope.owner_pkg_id = owner_pkg_id
      view.plan_scope_ids.set(pscope.id, true)
      view.scope_pkgs.set(pscope.id, owner_pkg_id)
      for rule in sv.closed_rules {
        if !view.value_closed_rules.contains(rule) {
          view.value_closed_rules.push(rule)
        }
      }
      for p in sv.patterns {
        view.value_patterns.push(p)
      }
      for id in sv.deferred_ids {
        if !view.value_deferred_ids.contains(id) {
          view.value_deferred_ids.push(id)
        }
      }
      for fi, f in sv.fields {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let fkey = FieldKey::new(f.kind, f.name, owner_pkg_id)
        let (si, group) = match
          self.ensure_plan_source_slot(view, fkey, f.constraint, pscope) {
          Err(v) => return Err(v)
          Ok(pair) => pair
        }
        if find_field_group(pscope, f.kind, f.name) is None {
          pscope.fields.push(group)
        }
        if f.kind == Regular {
          add_lexical_field(pscope, f.kind, f.name)
        }
        let entry_path = plan_encoded_key([
          path_prefix,
          "vf",
          fi.to_string(),
          plan_ident_kind_tag(f.kind),
          f.name,
        ])
        let map_key = plan_contribution_entry_key(
          "__value_participant__", entry_path,
        )
        let entry_idx = group.entries.length()
        group.entries.push({
          scope: pscope,
          payload: FieldValue(f.value, origin, owner_pkg_id),
        })
        group.state = Unstarted
        view.contribution_entries.set(map_key, (si, entry_idx))
      }
      Ok(true)
    }
    _ => Ok(false)
  }
}

///|
fn Evaluator::rebuild_plan_contribution_scope(
  self : Evaluator,
  view : PlanSourceView,
  base : Scope,
  steps : Array[PlanScopeStep],
) -> Result[Scope, Value] {
  let mut cur = base
  let mut lex_key = ""
  let prefix_steps : Array[PlanScopeStep] = []
  for step in steps {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match step {
      PlanScopeAliases(bindings) => {
        let child = self.new_scope(Some(cur))
        for pair in bindings {
          let (name, value) = pair
          child.aliases.push({
            name,
            target: ValueAlias(value),
            state: Evaluated(value, None),
          })
        }
        cur = child
        lex_key = plan_scope_aliases_lex_key(lex_key, bindings)
      }
      PlanScopeFieldAliases(aliases) => {
        for triple in aliases {
          let (alias_name, kind, fname) = triple
          let mut exists = false
          for ab in cur.aliases {
            if ab.name == alias_name {
              exists = true
            }
          }
          if !exists {
            cur.aliases.push({
              name: alias_name,
              target: FieldAlias(cur, kind, fname),
              state: Unstarted,
            })
          }
        }
        lex_key = plan_scope_field_aliases_lex_key(lex_key, aliases)
      }
      PlanScopeBody(desc) => {
        let parent = self.resolve_plan_body_parent(view, desc.parent, cur)
        let cache_key = plan_body_scope_cache_key(desc, lex_key)
        cur = match
          self.get_or_create_plan_body_scope(view, desc, parent, cache_key) {
          Err(v) => return Err(v)
          Ok(sc) => sc
        }
        lex_key = cache_key
      }
      PlanScopeSource(desc) => {
        let child = self.new_scope(Some(cur))
        for pair in desc.bindings {
          let (name, value) = pair
          child.aliases.push({
            name,
            target: ValueAlias(value),
            state: Evaluated(value, None),
          })
        }
        if desc.value_name != "" {
          let source_steps : Array[PlanScopeStep] = if desc.source_env_absolute {
            let arr = desc.source_env_base_steps.copy()
            for s in desc.source_env_extra_steps {
              arr.push(s)
            }
            arr
          } else {
            let arr = prefix_steps.copy()
            for s in desc.source_env_extra_steps {
              arr.push(s)
            }
            arr
          }
          let source_depth = if desc.source_env_absolute {
            desc.source_parent_depth
          } else {
            0
          }
          let alias_key = plan_alias_source_key(child.id, desc.value_name)
          view.plan_source_aliases.set(alias_key, {
            steps: source_steps,
            parent_depth: source_depth,
            expr: desc.source_expr,
            selector: desc.selector,
            owner_pkg: desc.owner_pkg,
            under_closed: desc.under_closed,
            identity: desc.identity,
          })
          match desc.source_projection {
            Some(proj) => {
              view.plan_alias_projections.set(alias_key, proj)
              match
                self.list_binding_plan(
                  view,
                  base,
                  cur,
                  proj.root,
                  proj.steps,
                  proj.parent_depth,
                ) {
                Err(v) => return Err(v)
                Ok(Some(pid)) =>
                  match self.prepare_list(pid) {
                    ListShape(shape) =>
                      if proj.elem_index < shape.positions.length() {
                        child.element_terms.set(
                          desc.value_name,
                          shape.positions[proj.elem_index],
                        )
                      }
                    ListFailure(v) =>
                      if plan_embed_value_is_resource_error(v) {
                        return Err(v)
                      }
                    ListWaiting => self.plan_pending = true
                    NotAListPlan => ()
                  }
                Ok(None) => ()
              }
            }
            None => ()
          }
        }
        cur = child
        lex_key = plan_scope_source_lex_key(lex_key, desc)
      }
    }
    prefix_steps.push(step)
  }
  Ok(cur)
}

///|
fn Evaluator::attach_plan_source_value_entry(
  self : Evaluator,
  view : PlanSourceView,
  spec_key : String,
  contrib_key : String,
  si : Int32,
  group : FieldGroup,
  entry_scope : Scope,
  value : Value,
  origin : FieldValueOrigin,
  owner_pkg_id : Int32,
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let map_key = plan_contribution_entry_key(spec_key, contrib_key)
  match view.contribution_entries.get(map_key) {
    Some((old_si, old_ei)) =>
      if old_si >= 0 && old_si < view.slot_groups.length() {
        let old_group = view.slot_groups[old_si]
        if old_ei >= 0 && old_ei < old_group.entries.length() {
          old_group.entries[old_ei] = {
            scope: entry_scope,
            payload: FieldValue(value, origin, owner_pkg_id),
          }
          old_group.state = Unstarted
          if old_group.kind == group.kind && old_group.name == group.name {
            return Ok(())
          }
        }
      }
    None => ()
  }
  let idx = group.entries.length()
  group.entries.push({
    scope: entry_scope,
    payload: FieldValue(value, origin, owner_pkg_id),
  })
  group.state = Unstarted
  view.contribution_entries.set(map_key, (si, idx))
  Ok(())
}

///|
fn Evaluator::expand_plan_embed_term_into_view(
  self : Evaluator,
  view : PlanSourceView,
  term : Int32,
  desc : PlanEmbedSourceDesc,
  participant : Int32,
  path_prefix : String,
  under_closed : Bool,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let t = self.plan_unwrap_bindings(term)
  match self.plan_nodes[t] {
    PStruct(node) => {
      let sink = PlanEmbedView({ view, participant, })
      self.expand_plan_source_struct_scope(
        sink,
        node.parent_scope,
        node.decls,
        node.owner_pkg_id,
        under_closed,
        path_prefix,
        PlanParentCurrent,
      )
    }
    PConjunction(ids) => {
      let mut closed_any = false
      for i, id in ids {
        match
          self.expand_plan_embed_term_into_view(
            view,
            id,
            desc,
            participant,
            plan_encoded_key([path_prefix, "c", i.to_string()]),
            under_closed,
          ) {
          Err(v) => return Err(v)
          Ok(flag) => if flag { closed_any = true }
        }
      }
      Ok(closed_any)
    }
    PClosed(inner, names) => {
      let rule : AllowedSet = {
        fields: names.copy(),
        patterns: [],
        allow_all: false,
      }
      if !view.value_closed_rules.contains(rule) {
        view.value_closed_rules.push(rule)
      }
      match
        self.expand_plan_embed_term_into_view(
          view,
          inner,
          desc,
          participant,
          plan_encoded_key([path_prefix, "cl"]),
          true,
        ) {
        Err(v) => Err(v)
        Ok(_) => Ok(true)
      }
    }
    PShallowClosed(inner, names) => {
      let rule : AllowedSet = {
        fields: names.copy(),
        patterns: [],
        allow_all: false,
      }
      if !view.value_closed_rules.contains(rule) {
        view.value_closed_rules.push(rule)
      }
      match
        self.expand_plan_embed_term_into_view(
          view,
          inner,
          desc,
          participant,
          plan_encoded_key([path_prefix, "scl"]),
          under_closed,
        ) {
        Err(v) => Err(v)
        Ok(_) => Ok(true)
      }
    }
    PValue(v, origin, owner_pkg) =>
      match v {
        Struct(_) =>
          self.expand_plan_value_struct_into_view(
            view,
            v,
            origin,
            owner_pkg,
            plan_encoded_key([path_prefix, "pv"]),
          )
        _ => Ok(false)
      }
    PBinding(inner, _) =>
      self.expand_plan_embed_term_into_view(
        view, inner, desc, participant, path_prefix, under_closed,
      )
    PProjection(target, path) =>
      match self.resolve_projection(target, path) {
        ProjectionTerms(pid) =>
          self.expand_plan_embed_term_into_view(
            view, pid, desc, participant, path_prefix, under_closed,
          )
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) =>
              self.expand_plan_embed_term_into_view(
                view, pid, desc, participant, path_prefix, under_closed,
              )
            ProjectionPending =>
              Err(bottom_err(CycleError, "projected value is pending"))
            ProjectionFailed(v) => Err(v)
            ProjectionAbsent =>
              Err(bottom_err(UndefinedRef, "projected field not found"))
            ProjectionUnsupported | ProjectionSlot(_, _) => Ok(false)
          }
        ProjectionPending =>
          Err(bottom_err(CycleError, "projected value is pending"))
        ProjectionFailed(v) => Err(v)
        ProjectionAbsent =>
          Err(bottom_err(UndefinedRef, "projected field not found"))
        ProjectionUnsupported => Ok(false)
      }
    PCloseArg(_) =>
      match self.demand_close_term(t) {
        DemandCloseReady(pid) =>
          self.expand_plan_embed_term_into_view(
            view, pid, desc, participant, path_prefix, under_closed,
          )
        DemandCloseWaiting =>
          Err(bottom_err(CycleError, "close argument is pending"))
        DemandCloseFailed(v) => Err(v)
      }
    PSelectedHost(roots, path_sel) => {
      let saved_sel = self.plan_choice_selection
      if !path_sel.is_empty() {
        self.plan_choice_selection = plan_apply_selection_pairs(
          saved_sel, path_sel,
        )
      }
      let mut failure : Value? = None
      let mut closed_any = false
      for i, id in roots {
        match
          self.expand_plan_embed_term_into_view(
            view,
            id,
            desc,
            participant,
            plan_encoded_key([path_prefix, "h", i.to_string()]),
            under_closed,
          ) {
          Err(v) => {
            failure = Some(v)
            break
          }
          Ok(flag) => if flag { closed_any = true }
        }
      }
      self.plan_choice_selection = saved_sel
      match failure {
        Some(v) => Err(v)
        None => Ok(closed_any)
      }
    }
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_) => Ok(false)
    PChoice(_, _) => Ok(false)
  }
}

///|
fn Evaluator::inject_plan_embed_fallback_value(
  self : Evaluator,
  view : PlanSourceView,
  desc : PlanEmbedSourceDesc,
  value : Value,
  path_prefix : String,
) -> Result[Bool, Value] {
  match value {
    Struct(_) =>
      self.expand_plan_value_struct_into_view(
        view,
        value,
        desc.fallback_origin,
        desc.owner_pkg,
        path_prefix,
      )
    _ => Ok(false)
  }
}

///|
fn Evaluator::inject_plan_embed_descriptor(
  self : Evaluator,
  view : PlanSourceView,
  spec : SourceSpec,
  desc : PlanEmbedSourceDesc,
  scope_by_key : Map[String, Scope],
) -> Result[Bool, Value] {
  let base_scope = match scope_by_key.get(desc.spec_key) {
    Some(sc) => sc
    None => spec.scope
  }
  let path_prefix = plan_encoded_key([desc.source_key, "inj"])
  let resolved = match
    self.resolve_plan_embed_descriptor(view, base_scope, desc) {
    Err(v) => return Err(v)
    Ok(r) => r
  }
  match resolved {
    PlanEmbedResTerm(term) => {
      let metas : Array[PlanResolvedFieldMeta] = []
      let pats : Array[Value] = []
      let visited : Map[String, Bool] = Map([])
      match
        self.analyze_plan_embed_term(term, desc.owner_pkg, visited, metas, pats) {
        Err(v) => Err(v)
        Ok(PlanEmbedAnalyzeStruct(_)) => {
          let expand_term = self.strip_plan_embed_final_close(term, desc)
          self.expand_plan_embed_term_into_view(
            view,
            expand_term,
            desc,
            spec.participant,
            path_prefix,
            desc.under_closed,
          )
        }
        Ok(_) =>
          match desc.fallback_value {
            Some(v) =>
              self.inject_plan_embed_fallback_value(view, desc, v, path_prefix)
            None => Ok(false)
          }
      }
    }
    PlanEmbedResScalar(v) =>
      self.inject_plan_embed_fallback_value(view, desc, v, path_prefix)
    PlanEmbedResPending =>
      match desc.fallback_value {
        Some(v) =>
          self.inject_plan_embed_fallback_value(view, desc, v, path_prefix)
        None => Err(bottom_err(CycleError, "projected value is pending"))
      }
    PlanEmbedResFailed(v) =>
      if plan_embed_value_is_resource_error(v) {
        Err(v)
      } else {
        Err(v)
      }
    PlanEmbedResUnsupported =>
      match desc.fallback_value {
        Some(v) =>
          self.inject_plan_embed_fallback_value(view, desc, v, path_prefix)
        None =>
          match
            self.eval_embed_descriptor_fallback_value(view, base_scope, desc) {
            Err(v) => Err(v)
            Ok(PlanEmbedResScalar(v)) =>
              self.inject_plan_embed_fallback_value(view, desc, v, path_prefix)
            Ok(PlanEmbedResFailed(v)) => Err(v)
            Ok(PlanEmbedResPending) =>
              Err(bottom_err(CycleError, "projected value is pending"))
            Ok(PlanEmbedResUnsupported) => Ok(false)
            Ok(PlanEmbedResTerm(_)) => Ok(false)
          }
      }
  }
}

///|
fn Evaluator::inject_plan_previous_results(
  self : Evaluator,
  view : PlanSourceView,
  prev : Map[String, SourceResult],
  excluded : Map[String, Bool],
) -> Result[Unit, Value] {
  if prev.is_empty() {
    return Ok(())
  }
  let scope_by_key : Map[String, Scope] = Map([])
  for spec in view.sources {
    scope_by_key.set(spec.key, spec.scope)
  }
  let processed : Map[String, Bool] = Map([])
  for ;; {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let batch : Array[SourceSpec] = []
    for spec in view.sources {
      if excluded.contains(spec.key) || processed.contains(spec.key) {
        continue
      }
      processed.set(spec.key, true)
      batch.push(spec)
      scope_by_key.set(spec.key, spec.scope)
    }
    if batch.is_empty() {
      break
    }
    // Phase 1: register all effective contributions' slots, bindings and
    // read-only values before resolving any projection descriptors.
    for spec in batch {
      match prev.get(spec.key) {
        Some(res) => {
          for c in res.contributions {
            match self.budget.consume_step() {
              Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
              Ok(_) => ()
            }
            let base_scope = match scope_by_key.get(c.spec_key) {
              Some(sc) => sc
              None => spec.scope
            }
            let entry_scope = match
              self.rebuild_plan_contribution_scope(view, base_scope, c.steps) {
              Err(v) => return Err(v)
              Ok(sc) => sc
            }
            let field_key = FieldKey::new(c.kind, c.name, c.owner_pkg)
            let key_text = field_key_cache_key(field_key)
            let (si, group) = match view.slot_index.get(key_text) {
              Some(si) => {
                let group = view.slot_groups[si]
                group.constraint = merge_field_constraint(
                  group.constraint,
                  c.constraint,
                )
                group.state = Unstarted
                (si, group)
              }
              None =>
                match
                  self.ensure_plan_source_slot(
                    view,
                    field_key,
                    c.constraint,
                    entry_scope,
                  ) {
                  Err(v) => return Err(v)
                  Ok(pair) => pair
                }
            }
            match
              self.attach_plan_source_entry(
                view,
                c.spec_key,
                c.source_key,
                si,
                group,
                entry_scope,
                c.expr,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
            let record : Array[(String, Scope, @syntax.Expr)] = match
              view.injected_entries.get(c.name) {
              Some(arr) => arr
              None => {
                let arr : Array[(String, Scope, @syntax.Expr)] = []
                view.injected_entries.set(c.name, arr)
                arr
              }
            }
            record.push((c.spec_key, entry_scope, c.expr))
          }
          for vc in res.value_contributions {
            match self.budget.consume_step() {
              Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
              Ok(_) => ()
            }
            let base_scope = match scope_by_key.get(vc.spec_key) {
              Some(sc) => sc
              None => spec.scope
            }
            let entry_scope = match
              self.rebuild_plan_contribution_scope(view, base_scope, vc.steps) {
              Err(v) => return Err(v)
              Ok(sc) => sc
            }
            let field_key = vc.field_key
            let key_text = field_key_cache_key(field_key)
            let (si, group) = match view.slot_index.get(key_text) {
              Some(si) => {
                let group = view.slot_groups[si]
                group.constraint = merge_field_constraint(
                  group.constraint,
                  vc.constraint,
                )
                group.state = Unstarted
                (si, group)
              }
              None =>
                match
                  self.ensure_plan_source_slot(
                    view,
                    field_key,
                    vc.constraint,
                    entry_scope,
                  ) {
                  Err(v) => return Err(v)
                  Ok(pair) => pair
                }
            }
            match
              self.attach_plan_source_value_entry(
                view,
                vc.spec_key,
                vc.source_key,
                si,
                group,
                entry_scope,
                vc.value,
                vc.origin,
                field_key.owner_pkg,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
            if vc.lexical {
              if find_field_group(entry_scope, field_key.kind, field_key.name)
                is None {
                entry_scope.fields.push(group)
              }
              if field_key.kind == Regular {
                add_lexical_field(entry_scope, Regular, field_key.name)
              }
            }
          }
        }
        None => ()
      }
    }
    // Phase 2: once the complete view is built, resolve projection/source
    // descriptors into slots without holding stale scopes across fresh views.
    for spec in batch {
      match prev.get(spec.key) {
        Some(res) =>
          for desc in res.embed_sources {
            match
              self.inject_plan_embed_descriptor(view, spec, desc, scope_by_key) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
          }
        None => ()
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::eval_plan_source_pattern_into(
  self : Evaluator,
  view : PlanSourceView,
  spec : SourceSpec,
  key_scope : Scope,
  steps : Array[PlanScopeStep],
  path_key : String,
  alias_opt : String?,
  key_expr : @syntax.Expr,
  rhs : @syntax.Expr,
  out_contribs : Array[PlanContribution],
  out_patterns : Array[PatternConstraint],
  out_raw : Array[RawPattern],
  out_writes : Array[String],
) -> Result[Unit, Value] {
  let key_constraint = self.eval_expr_in_scope(key_scope, key_expr)
  match key_constraint {
    Bottom(errs) if has_resource_limit_error(errs) => return Err(Bottom(errs))
    _ => ()
  }
  for group in view.slot_groups {
    if group.kind != Regular {
      continue
    }
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match
      key_matches(
        key_constraint,
        group.name,
        self.budget,
        validator?=self.validator_resolver,
      ) {
      Err(e) => return Err(Bottom([e]))
      Ok(false) => ()
      Ok(true) => {
        let contrib_steps = steps.copy()
        match alias_opt {
          Some(aname) =>
            contrib_steps.push(PlanScopeAliases([(aname, String(group.name))]))
          None => ()
        }
        out_contribs.push({
          source_key: path_key + "/" + group.name,
          spec_key: spec.key,
          steps: contrib_steps,
          kind: Regular,
          name: group.name,
          constraint: if group.constraint == Optional {
            Optional
          } else {
            Normal
          },
          expr: rhs,
          owner_pkg: spec.owner_pkg,
          lexical: false,
          dynamic_key: false,
          pattern_generated: true,
        })
        if !out_writes.contains(group.name) {
          out_writes.push(group.name)
        }
      }
    }
  }
  let raw_val = match alias_opt {
    Some(aname) => {
      let child = self.new_scope(Some(key_scope))
      child.aliases.push({
        name: aname,
        target: ValueAlias(key_constraint),
        state: Evaluated(key_constraint, None),
      })
      self.eval_expr_in_scope(child, rhs)
    }
    None => self.eval_expr_in_scope(key_scope, rhs)
  }
  let val_constraint = match raw_val {
    Bottom(errs) if has_resource_limit_error(errs) => return Err(Bottom(errs))
    Bottom(errs) if alias_opt is Some(_) && has_incomplete_error(errs) => Top
    _ => raw_val
  }
  out_patterns.push({
    key_constraint,
    value_constraint: val_constraint,
    alias_name: alias_opt,
  })
  out_raw.push({
    alias_name: alias_opt,
    key_constraint,
    value_expr: rhs,
    decl_scope: key_scope,
    is_closed: spec.under_closed,
    owner_pkg_id: spec.owner_pkg,
  })
  Ok(())
}

///|
fn Evaluator::eval_plan_source_spec(
  self : Evaluator,
  view : PlanSourceView,
  spec : SourceSpec,
) -> Result[SourceResult, Value] {
  let saved_sel = self.plan_choice_selection
  let extra_sel = if spec.participant >= 0 &&
    spec.participant < view.participant_selections.length() {
    view.participant_selections[spec.participant]
  } else {
    []
  }
  if !extra_sel.is_empty() {
    self.plan_choice_selection = plan_apply_selection_pairs(
      saved_sel, extra_sel,
    )
  }
  let res = self.eval_plan_source_spec_inner(view, spec)
  self.plan_choice_selection = saved_sel
  res
}

///|
fn Evaluator::eval_plan_source_spec_inner(
  self : Evaluator,
  view : PlanSourceView,
  spec : SourceSpec,
) -> Result[SourceResult, Value] {
  let res : SourceResult = {
    contributions: [],
    value_contributions: [],
    embed_sources: [],
    patterns: [],
    raw_patterns: [],
    embed_values: [],
    reads: [],
    writes: [],
    errors: [],
    pending: false,
    closed_any: false,
    yield_groups: [],
  }
  match spec.kind {
    PlanSourceDynamic(first, constraint, rhs, span) => {
      let key_val = match first.label {
        DynamicExpr(label_expr, _) =>
          self.resolve_for_op(self.eval_expr_in_scope(spec.scope, label_expr))
        DynamicInterp(parts, lspan) =>
          self.eval_string_interp(spec.scope, parts, lspan)
        _ => Top
      }
      match key_val {
        Bottom(errs) if has_resource_limit_error(errs) =>
          return Err(Bottom(errs))
        Bottom(errs) => {
          for e in errs {
            res.errors.push(e)
          }
          Ok(res)
        }
        String(dyn_name) => {
          let steps : Array[PlanScopeStep] = []
          match first.alias_name {
            Some(aname) =>
              steps.push(PlanScopeAliases([(aname, String(dyn_name))]))
            None => ()
          }
          res.contributions.push({
            source_key: spec.key,
            spec_key: spec.key,
            steps,
            kind: Regular,
            name: dyn_name,
            constraint,
            expr: rhs,
            owner_pkg: spec.owner_pkg,
            lexical: false,
            dynamic_key: true,
            pattern_generated: false,
          })
          res.writes.push(dyn_name)
          Ok(res)
        }
        other => {
          let kind = if is_concrete_value(other) {
            TypeConflict
          } else {
            Incomplete
          }
          res.errors.push(
            CueError::new(
              kind,
              "dynamic field label must evaluate to a concrete string",
              span~,
            ),
          )
          Ok(res)
        }
      }
    }
    PlanSourcePattern(alias_opt, key_expr, rhs, _span) => {
      let ids : Map[String, Bool] = Map([])
      plan_collect_expr_idents(key_expr, ids)
      for name in ids.keys() {
        res.reads.push(name)
      }
      match
        self.eval_plan_source_pattern_into(
          view,
          spec,
          spec.scope,
          [],
          spec.key,
          alias_opt,
          key_expr,
          rhs,
          res.contributions,
          res.patterns,
          res.raw_patterns,
          res.writes,
        ) {
        Err(v) => Err(v)
        Ok(_) => Ok(res)
      }
    }
    PlanSourceProjection(expr) => {
      let closed : PlanActiveClosed = {
        any: false,
        pending: false,
        rules: [],
        rule_patterns: [],
        rule_owners: [],
        rule_boundaries: [],
        yield_groups: [],
      }
      let active : PlanEmbedActiveState = {
        view,
        spec,
        body_key: spec.key,
        self_allowed: None,
        steps_prefix: [],
        closed,
        out_contribs: res.contributions,
        out_value_contribs: res.value_contributions,
        out_embed_sources: res.embed_sources,
        out_patterns: res.patterns,
        out_raw: res.raw_patterns,
        out_embed_values: res.embed_values,
        out_errors: res.errors,
        out_writes: res.writes,
        binding_visited: [],
        owner_yield_id: spec.key,
        yield_group_id: spec.key,
        parent_yield: None,
      }
      match
        self.expand_plan_source_active_selector(
          active,
          spec.scope,
          expr,
          spec.owner_pkg,
          spec.under_closed,
          spec.key,
        ) {
        Err(v) => Err(v)
        Ok(_) => {
          res.closed_any = closed.any
          res.pending = closed.pending
          Ok(res)
        }
      }
    }
    PlanSourceComp(clauses, body, span) => {
      let _ = span
      let _ = spec.under_closed
      plan_comp_clause_reads(clauses, res.reads)
      plan_comp_potential_writes(body, res.writes)
      let closed : PlanActiveClosed = {
        any: false,
        pending: false,
        rules: [],
        rule_patterns: [],
        rule_owners: [],
        rule_boundaries: [],
        yield_groups: [],
      }
      match
        self.eval_plan_source_comp_clauses(
          view,
          spec,
          spec.scope,
          clauses,
          0,
          body,
          plan_encoded_key([spec.key]),
          [],
          res.contributions,
          res.value_contributions,
          res.embed_sources,
          res.patterns,
          res.raw_patterns,
          res.errors,
          res.writes,
          res.embed_values,
          closed,
          group_id=plan_encoded_key([spec.key, "group"]),
          parent_yield=None,
        ) {
        Err(v) => Err(v)
        Ok(_) => {
          res.closed_any = closed.any
          res.pending = closed.pending
          res.yield_groups = closed.yield_groups
          Ok(res)
        }
      }
    }
  }
}

///|
fn Evaluator::eval_plan_source_comp_clauses(
  self : Evaluator,
  view : PlanSourceView,
  spec : SourceSpec,
  cur_scope : Scope,
  clauses : Array[@syntax.Clause],
  idx : Int32,
  body : Array[@syntax.Decl],
  path_key : String,
  steps : Array[PlanScopeStep],
  out_contribs : Array[PlanContribution],
  out_value_contribs : Array[PlanValueContribution],
  out_embed_sources : Array[PlanEmbedSourceDesc],
  out_patterns : Array[PatternConstraint],
  out_raw : Array[RawPattern],
  out_errors : Array[CueError],
  out_writes : Array[String],
  out_embed_values : Array[Value],
  closed : PlanActiveClosed,
  self_allowed~ : Map[String, Bool]? = None,
  group_id~ : String = "",
  parent_yield~ : String? = None,
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if idx < clauses.length() {
    match clauses[idx] {
      If(cond, span) => {
        let cv = self.resolve_for_op(
          self.eval_expr_in_scope_with_use(cur_scope, cond, ConditionOperand),
        )
        match cv {
          Bottom(errs) if has_resource_limit_error(errs) =>
            return Err(Bottom(errs))
          Bottom(errs) => {
            for e in errs {
              out_errors.push(e)
            }
            Ok(())
          }
          Bool(true) =>
            self.eval_plan_source_comp_clauses(
              view,
              spec,
              cur_scope,
              clauses,
              idx + 1,
              body,
              path_key,
              steps,
              out_contribs,
              out_value_contribs,
              out_embed_sources,
              out_patterns,
              out_raw,
              out_errors,
              out_writes,
              out_embed_values,
              closed,
              self_allowed~,
              group_id~,
              parent_yield~,
            )
          Bool(false) => Ok(())
          other =>
            if !is_concrete_value(other) {
              out_errors.push(
                CueError::new(
                  Incomplete,
                  "comprehension condition is not concrete",
                  span~,
                ),
              )
              Ok(())
            } else {
              out_errors.push(
                CueError::new(
                  TypeConflict,
                  "comprehension condition must be boolean",
                  span~,
                ),
              )
              Ok(())
            }
        }
      }
      Let(name, expr, _) => {
        let v = self.resolve_for_op(self.eval_expr_in_scope(cur_scope, expr))
        match v {
          Bottom(errs) if has_resource_limit_error(errs) => Err(Bottom(errs))
          Bottom(errs) => {
            for e in errs {
              out_errors.push(e)
            }
            Ok(())
          }
          _ => {
            let child = self.new_scope(Some(cur_scope))
            child.aliases.push({
              name,
              target: ValueAlias(v),
              state: Evaluated(v, None),
            })
            let identity = plan_encoded_key([path_key, "let", idx.to_string()])
            let bindings : Array[(String, Value)] = [(name, v)]
            view.plan_source_aliases.set(
              plan_alias_source_key(child.id, name),
              {
                steps: steps.copy(),
                parent_depth: 0,
                expr,
                selector: PlanIterWhole,
                owner_pkg: spec.owner_pkg,
                under_closed: spec.under_closed,
                identity,
              },
            )
            let next_steps = steps.copy()
            next_steps.push(
              PlanScopeSource({
                bindings,
                source_expr: expr,
                selector: PlanIterWhole,
                value_name: name,
                owner_pkg: spec.owner_pkg,
                under_closed: spec.under_closed,
                identity,
                source_parent_depth: 0,
                source_env_base_steps: [],
                source_env_extra_steps: [],
                source_env_absolute: false,
                source_projection: None,
              }),
            )
            self.eval_plan_source_comp_clauses(
              view,
              spec,
              child,
              clauses,
              idx + 1,
              body,
              path_key,
              next_steps,
              out_contribs,
              out_value_contribs,
              out_embed_sources,
              out_patterns,
              out_raw,
              out_errors,
              out_writes,
              out_embed_values,
              closed,
              self_allowed~,
              group_id~,
              parent_yield~,
            )
          }
        }
      }
      For(key_opt, val_name, source_expr, cspan) => {
        let mut self_ref = false
        match unwrap_plan_parens(source_expr) {
          Ident(name, Regular, _) =>
            if !self.active_keys.is_empty() {
              let top = self.active_keys[self.active_keys.length() - 1]
              if top.1 == field_active_key(Regular, name) {
                self_ref = true
              }
            }
          _ => ()
        }
        let mut next_self_allowed = self_allowed
        let mut bound_positions : Array[Int32]? = None
        let mut read_projection : PlanListProjectionRef? = None
        let elem_identity_prefix = plan_encoded_key([
          path_key,
          "for",
          idx.to_string(),
          "l",
          @syntax.format_expr(source_expr),
        ])
        let src_val = if self_ref {
          let fields : Array[StructField] = []
          let seen : Map[String, Bool] = Map([])
          for si, g in view.slot_groups {
            if g.kind == Regular && !seen.contains(g.name) {
              seen.set(g.name, true)
              g.state = Unstarted
              let fv = self.eval_field_group(
                view.slot_owner_scopes[si],
                g,
                None,
              )
              match fv {
                Bottom(errs) if has_resource_limit_error(errs) =>
                  return Err(Bottom(errs))
                Bottom(errs) =>
                  for e in errs {
                    out_errors.push(e)
                  }
                _ => ()
              }
              fields.push({
                name: g.name,
                kind: Regular,
                constraint: Normal,
                value: fv,
              })
            }
          }
          let allowed : Map[String, Bool] = Map([])
          for f in fields {
            allowed.set(f.name, true)
          }
          next_self_allowed = Some(allowed)
          Struct(StructValue::normalized(fields, [], [], false))
        } else {
          let planned = match
            self.list_binding_plan(
              view,
              spec.scope,
              cur_scope,
              source_expr,
              steps,
              0,
            ) {
            Err(v) => return Err(v)
            Ok(Some(id)) => self.prepare_list(id)
            Ok(None) => NotAListPlan
          }
          match planned {
            ListShape(shape) => {
              bound_positions = Some(shape.positions)
              read_projection = Some({
                root: source_expr,
                steps: steps.copy(),
                parent_depth: 0,
                path: [],
                elem_index: -1,
                owner_pkg: spec.owner_pkg,
                under_closed: spec.under_closed,
                identity: elem_identity_prefix,
              })
              List({
                elems: Array::make(shape.positions.length(), Top),
                tail: None,
              })
            }
            ListWaiting => {
              closed.pending = true
              return Ok(())
            }
            ListFailure(v) => v
            NotAListPlan =>
              self.resolve_for_op(
                self.eval_expr_in_scope(cur_scope, source_expr),
              )
          }
        }
        match src_val {
          Bottom(errs) if has_resource_limit_error(errs) =>
            return Err(Bottom(errs))
          Bottom(errs) => {
            for e in errs {
              out_errors.push(e)
            }
            Ok(())
          }
          Struct(s) => {
            for fi, f in s.fields {
              if f.kind != Regular || f.constraint != Normal {
                continue
              }
              match self.budget.consume_step() {
                Err(e) =>
                  return Err(bottom_err(ResourceLimit, e.message(), span=cspan))
                Ok(_) => ()
              }
              let bindings : Array[(String, Value)] = []
              match key_opt {
                Some(kname) if kname != "_" =>
                  bindings.push((kname, String(f.name)))
                _ => ()
              }
              if val_name != "_" {
                bindings.push((val_name, f.value))
              }
              let child = self.new_scope(Some(cur_scope))
              for pair in bindings {
                let (bname, bval) = pair
                child.aliases.push({
                  name: bname,
                  target: ValueAlias(bval),
                  state: Evaluated(bval, None),
                })
              }
              let child_path = plan_encoded_key([
                path_key,
                "for",
                idx.to_string(),
                "s",
                fi.to_string(),
                f.name,
              ])
              let next_steps = steps.copy()
              if !bindings.is_empty() {
                let selector = PlanIterField(FieldKey::new(Regular, f.name, 0))
                let value_name = if val_name != "_" { val_name } else { "" }
                if value_name != "" {
                  view.plan_source_aliases.set(
                    plan_alias_source_key(child.id, value_name),
                    {
                      steps: steps.copy(),
                      parent_depth: 0,
                      expr: source_expr,
                      selector,
                      owner_pkg: spec.owner_pkg,
                      under_closed: spec.under_closed,
                      identity: child_path,
                    },
                  )
                }
                next_steps.push(
                  PlanScopeSource({
                    bindings,
                    source_expr,
                    selector,
                    value_name,
                    owner_pkg: spec.owner_pkg,
                    under_closed: spec.under_closed,
                    identity: child_path,
                    source_parent_depth: 0,
                    source_env_base_steps: [],
                    source_env_extra_steps: [],
                    source_env_absolute: false,
                    source_projection: None,
                  }),
                )
              }
              match
                self.eval_plan_source_comp_clauses(
                  view,
                  spec,
                  child,
                  clauses,
                  idx + 1,
                  body,
                  child_path,
                  next_steps,
                  out_contribs,
                  out_value_contribs,
                  out_embed_sources,
                  out_patterns,
                  out_raw,
                  out_errors,
                  out_writes,
                  out_embed_values,
                  closed,
                  self_allowed=next_self_allowed,
                  group_id~,
                  parent_yield~,
                ) {
                Err(v) => return Err(v)
                Ok(_) => ()
              }
            }
            Ok(())
          }
          List(l) => {
            for i, elem in l.elems {
              match self.budget.consume_step() {
                Err(e) =>
                  return Err(bottom_err(ResourceLimit, e.message(), span=cspan))
                Ok(_) => ()
              }
              let bindings : Array[(String, Value)] = []
              match key_opt {
                Some(kname) if kname != "_" => {
                  let kv = Value::Int(BigInt::from_int(i))
                  bindings.push((kname, kv))
                }
                _ => ()
              }
              if val_name != "_" {
                bindings.push((val_name, elem))
              }
              let child = self.new_scope(Some(cur_scope))
              for pair in bindings {
                let (bname, bval) = pair
                child.aliases.push({
                  name: bname,
                  target: ValueAlias(bval),
                  state: Evaluated(bval, None),
                })
              }
              if val_name != "_" && bound_positions is Some(ids) {
                child.element_terms.set(val_name, ids[i])
              }
              let child_path = plan_encoded_key([
                path_key,
                "for",
                idx.to_string(),
                "l",
                i.to_string(),
              ])
              let mut resolved : PlanResolvedElemSource = {
                expr: source_expr,
                alias_steps: steps.copy(),
                alias_parent_depth: 0,
                source_parent_depth: 0,
                source_base_steps: [],
                source_extra_steps: [],
                source_env_absolute: false,
                owner_pkg: spec.owner_pkg,
                under_closed: spec.under_closed,
                identity: child_path,
                projection: None,
              }
              let mut elem_selector : PlanIterSelector = PlanIterIndex(i)
              match read_projection {
                Some(proj) => {
                  let per : PlanListProjectionRef = {
                    root: proj.root,
                    steps: proj.steps.copy(),
                    parent_depth: proj.parent_depth,
                    path: proj.path.copy(),
                    elem_index: i,
                    owner_pkg: proj.owner_pkg,
                    under_closed: proj.under_closed,
                    identity: plan_encoded_key([
                      child_path,
                      "elem",
                      i.to_string(),
                    ]),
                  }
                  resolved = {
                    expr: per.root,
                    alias_steps: per.steps.copy(),
                    alias_parent_depth: per.parent_depth,
                    source_parent_depth: 0,
                    source_base_steps: [],
                    source_extra_steps: [],
                    source_env_absolute: false,
                    owner_pkg: per.owner_pkg,
                    under_closed: per.under_closed,
                    identity: child_path,
                    projection: Some(per),
                  }
                  elem_selector = PlanIterWhole
                }
                None => ()
              }
              let next_steps = steps.copy()
              if !bindings.is_empty() {
                let value_name = if val_name != "_" { val_name } else { "" }
                if value_name != "" {
                  let alias_key = plan_alias_source_key(child.id, value_name)
                  view.plan_source_aliases.set(alias_key, {
                    steps: resolved.alias_steps,
                    parent_depth: resolved.alias_parent_depth,
                    expr: resolved.expr,
                    selector: elem_selector,
                    owner_pkg: resolved.owner_pkg,
                    under_closed: resolved.under_closed,
                    identity: resolved.identity,
                  })
                  match resolved.projection {
                    Some(proj) =>
                      view.plan_alias_projections.set(alias_key, proj)
                    None => ()
                  }
                }
                next_steps.push(
                  PlanScopeSource({
                    bindings,
                    source_expr: resolved.expr,
                    selector: elem_selector,
                    value_name,
                    owner_pkg: resolved.owner_pkg,
                    under_closed: resolved.under_closed,
                    identity: resolved.identity,
                    source_parent_depth: resolved.source_parent_depth,
                    source_env_base_steps: resolved.source_base_steps,
                    source_env_extra_steps: resolved.source_extra_steps,
                    source_env_absolute: resolved.source_env_absolute,
                    source_projection: resolved.projection,
                  }),
                )
              }
              match
                self.eval_plan_source_comp_clauses(
                  view,
                  spec,
                  child,
                  clauses,
                  idx + 1,
                  body,
                  child_path,
                  next_steps,
                  out_contribs,
                  out_value_contribs,
                  out_embed_sources,
                  out_patterns,
                  out_raw,
                  out_errors,
                  out_writes,
                  out_embed_values,
                  closed,
                  self_allowed=next_self_allowed,
                  group_id~,
                  parent_yield~,
                ) {
                Err(v) => return Err(v)
                Ok(_) => ()
              }
            }
            Ok(())
          }
          other => {
            let kind = if is_concrete_value(other) {
              TypeConflict
            } else {
              Incomplete
            }
            out_errors.push(
              CueError::new(
                kind,
                "cannot iterate over \{value_kind_name(other)} in `for` clause",
                span=cspan,
              ),
            )
            Ok(())
          }
        }
      }
    }
  } else {
    let body_key = plan_encoded_key([path_key, "body"])
    let active_state : PlanEmbedActiveState = {
      view,
      spec,
      body_key,
      self_allowed,
      steps_prefix: steps,
      closed,
      out_contribs,
      out_value_contribs,
      out_embed_sources,
      out_patterns,
      out_raw,
      out_embed_values,
      out_errors,
      out_writes,
      binding_visited: [],
      owner_yield_id: body_key,
      yield_group_id: group_id,
      parent_yield,
    }
    match
      self.eval_plan_source_active_body(
        active_state,
        cur_scope,
        body,
        body_key,
        spec.owner_pkg,
        spec.under_closed,
        PlanParentCurrent,
        true,
      ) {
      Err(v) => Err(v)
      Ok(_) => Ok(())
    }
  }
}

///|
priv struct ClosedBoundary {
  names : Array[String]
  pids : Array[Int32]
  dynamic_choice : Bool
}

///|
priv struct PlanSourceSolution {
  view : PlanSourceView
  results : Map[String, SourceResult]
  patterns : Array[PatternConstraint]
  raw_patterns : Array[RawPattern]
  errors : Array[CueError]
}

///|
priv struct PlanSourceGraph {
  field_names : Array[String]
  field_map : Map[String, Int32]
  adj : Array[Array[Int32]]
  radj : Array[Array[Int32]]
  reads : Array[Array[String]]
}

///|
fn plan_sig_push(buf : StringBuilder, text : String) -> Unit {
  buf.write_string(text.length().to_string())
  buf.write_char(':')
  buf.write_string(text)
  buf.write_char(';')
}

///|
fn plan_ident_kind_tag(kind : @syntax.IdentKind) -> String {
  match kind {
    Regular => "R"
    Def => "D"
    Hidden => "H"
    HiddenDef => "HD"
  }
}

///|
fn plan_constraint_tag(c : @syntax.FieldConstraint) -> String {
  match c {
    Normal => "N"
    Required => "R"
    Optional => "O"
  }
}

///|
fn plan_error_kind_tag(kind : CueErrorKind) -> String {
  match kind {
    SyntaxError => "SyntaxError"
    TypeConflict => "TypeConflict"
    ValueConflict => "ValueConflict"
    BoundsConflict => "BoundsConflict"
    RegexConflict => "RegexConflict"
    FieldNotAllowed => "FieldNotAllowed"
    MissingRequired => "MissingRequired"
    Incomplete => "Incomplete"
    AmbiguousDefault => "AmbiguousDefault"
    CycleError => "CycleError"
    UndefinedRef => "UndefinedRef"
    InvalidOp => "InvalidOp"
    ResourceLimit => "ResourceLimit"
    InvalidArg => "InvalidArg"
  }
}

///|
fn plan_contribution_signature_line(c : PlanContribution) -> String {
  let buf = StringBuilder()
  plan_sig_push(buf, c.source_key)
  plan_sig_push(buf, c.spec_key)
  plan_sig_push(buf, plan_ident_kind_tag(c.kind))
  plan_sig_push(buf, c.name)
  plan_sig_push(buf, plan_constraint_tag(c.constraint))
  plan_sig_push(buf, c.owner_pkg.to_string())
  plan_sig_push(buf, c.lexical.to_string())
  plan_sig_push(buf, c.dynamic_key.to_string())
  plan_sig_push(buf, @syntax.format_expr(c.expr))
  plan_sig_push(buf, c.steps.length().to_string())
  for step in c.steps {
    match step {
      PlanScopeAliases(bindings) => {
        plan_sig_push(buf, "A")
        plan_sig_push(buf, bindings.length().to_string())
        for pair in bindings {
          plan_sig_push(buf, pair.0)
          plan_sig_push(buf, value_sort_key(pair.1))
        }
      }
      PlanScopeFieldAliases(aliases) => {
        plan_sig_push(buf, "FA")
        plan_sig_push(buf, aliases.length().to_string())
        for triple in aliases {
          plan_sig_push(buf, triple.0)
          plan_sig_push(buf, plan_ident_kind_tag(triple.1))
          plan_sig_push(buf, triple.2)
        }
      }
      PlanScopeBody(desc) => {
        plan_sig_push(buf, "B")
        plan_sig_push(buf, plan_body_signature(desc))
      }
      PlanScopeSource(desc) => {
        plan_sig_push(buf, "S")
        plan_sig_push(buf, desc.bindings.length().to_string())
        for pair in desc.bindings {
          plan_sig_push(buf, pair.0)
          plan_sig_push(buf, value_sort_key(pair.1))
        }
        plan_sig_push(buf, @syntax.format_expr(desc.source_expr))
        plan_sig_push(buf, plan_iter_selector_key(desc.selector))
        plan_sig_push(buf, desc.value_name)
        plan_sig_push(buf, desc.owner_pkg.to_string())
        plan_sig_push(buf, desc.under_closed.to_string())
        plan_sig_push(buf, desc.identity)
        plan_sig_push(buf, desc.source_parent_depth.to_string())
        plan_sig_push(buf, desc.source_env_absolute.to_string())
        plan_sig_push(buf, plan_steps_lex_key(desc.source_env_base_steps))
        plan_sig_push(buf, plan_steps_lex_key(desc.source_env_extra_steps))
        plan_sig_push(
          buf,
          match desc.source_projection {
            Some(proj) => plan_list_projection_ref_key(proj)
            None => ""
          },
        )
      }
    }
  }
  buf.to_string()
}

///|
fn plan_value_contribution_signature_line(c : PlanValueContribution) -> String {
  let buf = StringBuilder()
  plan_sig_push(buf, c.source_key)
  plan_sig_push(buf, c.spec_key)
  plan_sig_push(buf, plan_ident_kind_tag(c.field_key.kind))
  plan_sig_push(buf, c.field_key.name)
  plan_sig_push(buf, c.field_key.owner_pkg.to_string())
  plan_sig_push(buf, plan_constraint_tag(c.constraint))
  plan_sig_push(buf, value_sort_key(c.value))
  plan_sig_push(
    buf,
    match c.origin {
      FieldValueIndependent => "I"
      FieldValueDerived => "D"
    },
  )
  plan_sig_push(buf, c.lexical.to_string())
  plan_sig_push(buf, c.dynamic_key.to_string())
  plan_sig_push(buf, c.identity)
  plan_sig_push(buf, plan_steps_lex_key(c.steps))
  buf.to_string()
}

///|
fn plan_embed_source_signature_line(d : PlanEmbedSourceDesc) -> String {
  let buf = StringBuilder()
  plan_sig_push(buf, d.source_key)
  plan_sig_push(buf, d.spec_key)
  plan_sig_push(buf, @syntax.format_expr(d.expr))
  let path_lines : Array[String] = []
  for seg in d.path {
    path_lines.push(plan_embed_path_seg_signature(seg))
  }
  plan_sig_push(buf, path_lines.length().to_string())
  for line in path_lines {
    plan_sig_push(buf, line)
  }
  plan_sig_push(buf, d.closes.length().to_string())
  for pos in d.closes {
    plan_sig_push(buf, pos.to_string())
  }
  plan_sig_push(buf, d.owner_pkg.to_string())
  plan_sig_push(buf, d.under_closed.to_string())
  plan_sig_push(buf, d.lexical.to_string())
  plan_sig_push(buf, d.identity)
  plan_sig_push(
    buf,
    match d.fallback_value {
      Some(v) => value_sort_key(v)
      None => ""
    },
  )
  plan_sig_push(
    buf,
    match d.fallback_origin {
      FieldValueIndependent => "I"
      FieldValueDerived => "D"
    },
  )
  plan_sig_push(buf, d.closed.to_string())
  plan_sig_push(buf, d.steps_parent_depth.to_string())
  plan_sig_push(buf, plan_steps_lex_key(d.steps))
  let field_lines : Array[String] = []
  for m in d.resolved_fields {
    let fb = StringBuilder()
    plan_sig_push(fb, plan_ident_kind_tag(m.key.kind))
    plan_sig_push(fb, m.key.name)
    plan_sig_push(fb, m.key.owner_pkg.to_string())
    plan_sig_push(fb, plan_constraint_tag(m.constraint))
    plan_sig_push(fb, m.signature)
    field_lines.push(fb.to_string())
  }
  field_lines.sort()
  plan_sig_push(buf, field_lines.length().to_string())
  for line in field_lines {
    plan_sig_push(buf, line)
  }
  buf.to_string()
}

///|
fn plan_yield_group_signature_line(g : PlanYieldGroup) -> String {
  let buf = StringBuilder()
  plan_sig_push(buf, g.group_id)
  plan_sig_push(
    buf,
    match g.parent_yield {
      Some(s) => s
      None => ""
    },
  )
  plan_sig_push(buf, g.yield_id)
  let fields = g.fields.copy()
  fields.sort()
  plan_sig_push(buf, fields.length().to_string())
  for f in fields {
    plan_sig_push(buf, f)
  }
  let rejected = g.rejected_fields.copy()
  rejected.sort()
  plan_sig_push(buf, rejected.length().to_string())
  for f in rejected {
    plan_sig_push(buf, f)
  }
  let rule_lines : Array[String] = []
  for rule in g.rules {
    let rb = StringBuilder()
    plan_sig_push(rb, rule.boundary)
    let rf = rule.fields.copy()
    rf.sort()
    plan_sig_push(rb, rf.length().to_string())
    for f in rf {
      plan_sig_push(rb, f)
    }
    let rp : Array[String] = []
    for pat in rule.patterns {
      rp.push(value_sort_key(pat))
    }
    rp.sort()
    plan_sig_push(rb, rp.length().to_string())
    for p in rp {
      plan_sig_push(rb, p)
    }
    rule_lines.push(rb.to_string())
  }
  rule_lines.sort()
  plan_sig_push(buf, rule_lines.length().to_string())
  for line in rule_lines {
    plan_sig_push(buf, line)
  }
  buf.to_string()
}

///|
fn plan_yield_child_group_ids(
  groups : Array[PlanYieldGroup],
  children : Map[String, Array[Int32]],
  yield_id : String,
) -> Array[String] {
  let out : Array[String] = []
  match children.get(yield_id) {
    Some(kids) =>
      for ci in kids {
        let gid = groups[ci].group_id
        if !out.contains(gid) {
          out.push(gid)
        }
      }
    None => ()
  }
  out
}

///|
fn Evaluator::plan_yield_node_has_closed(
  self : Evaluator,
  groups : Array[PlanYieldGroup],
  children : Map[String, Array[Int32]],
  idx : Int32,
  cache : Map[String, Bool],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let g = groups[idx]
  let key = g.yield_id
  match cache.get(key) {
    Some(b) => return Ok(b)
    None => ()
  }
  let mut found = !g.rules.is_empty()
  if !found {
    match children.get(g.yield_id) {
      Some(kids) =>
        for ci in kids {
          let closed = match
            self.plan_yield_node_has_closed(groups, children, ci, cache) {
            Err(e) => return Err(e)
            Ok(v) => v
          }
          if closed {
            found = true
            break
          }
        }
      None => ()
    }
  }
  cache.set(key, found)
  Ok(found)
}

///|
fn Evaluator::plan_yield_group_has_closed(
  self : Evaluator,
  groups : Array[PlanYieldGroup],
  group_yields : Map[String, Array[Int32]],
  children : Map[String, Array[Int32]],
  gid : String,
  node_cache : Map[String, Bool],
  group_cache : Map[String, Bool],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match group_cache.get(gid) {
    Some(b) => return Ok(b)
    None => ()
  }
  let mut found = false
  match group_yields.get(gid) {
    Some(ys) =>
      for yi in ys {
        let closed = match
          self.plan_yield_node_has_closed(groups, children, yi, node_cache) {
          Err(e) => return Err(e)
          Ok(v) => v
        }
        if closed {
          found = true
          break
        }
      }
    None => ()
  }
  group_cache.set(gid, found)
  Ok(found)
}

///|
fn Evaluator::plan_yield_rule_allows(
  self : Evaluator,
  rule : PlanYieldRule,
  field : String,
) -> Result[Bool, Value] {
  if rule.fields.contains(field) {
    return Ok(true)
  }
  for pat in rule.patterns {
    match
      key_matches(pat, field, self.budget, validator?=self.validator_resolver) {
      Err(e) => return Err(Bottom([e]))
      Ok(true) => return Ok(true)
      Ok(false) => ()
    }
  }
  Ok(false)
}

///|
fn Evaluator::plan_yield_node_allows_field(
  self : Evaluator,
  groups : Array[PlanYieldGroup],
  group_yields : Map[String, Array[Int32]],
  children : Map[String, Array[Int32]],
  idx : Int32,
  field : String,
  node_cache : Map[String, Bool],
  group_cache : Map[String, Bool],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  for rule in groups[idx].rules {
    let ok = match self.plan_yield_rule_allows(rule, field) {
      Err(e) => return Err(e)
      Ok(v) => v
    }
    if ok {
      return Ok(true)
    }
  }
  let child_gids = plan_yield_child_group_ids(
    groups,
    children,
    groups[idx].yield_id,
  )
  for cg in child_gids {
    let ok = match
      self.plan_yield_group_allows_field(
        groups, group_yields, children, cg, field, node_cache, group_cache,
      ) {
      Err(e) => return Err(e)
      Ok(v) => v
    }
    if ok {
      return Ok(true)
    }
  }
  Ok(false)
}

///|
fn Evaluator::plan_yield_group_allows_field(
  self : Evaluator,
  groups : Array[PlanYieldGroup],
  group_yields : Map[String, Array[Int32]],
  children : Map[String, Array[Int32]],
  gid : String,
  field : String,
  node_cache : Map[String, Bool],
  group_cache : Map[String, Bool],
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let mut any_closed = false
  match group_yields.get(gid) {
    Some(ys) =>
      for yi in ys {
        let closed = match
          self.plan_yield_node_has_closed(groups, children, yi, node_cache) {
          Err(e) => return Err(e)
          Ok(v) => v
        }
        if closed {
          any_closed = true
          let allowed = match
            self.plan_yield_node_allows_field(
              groups, group_yields, children, yi, field, node_cache, group_cache,
            ) {
            Err(e) => return Err(e)
            Ok(v) => v
          }
          if !allowed {
            return Ok(false)
          }
        }
      }
    None => ()
  }
  Ok(any_closed)
}

///|
fn Evaluator::plan_yield_node_report_fields(
  self : Evaluator,
  groups : Array[PlanYieldGroup],
  group_yields : Map[String, Array[Int32]],
  children : Map[String, Array[Int32]],
  idx : Int32,
  out : Array[String],
  node_cache : Map[String, Bool],
  group_cache : Map[String, Bool],
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let g = groups[idx]
  for f in g.fields {
    plan_push_regular_field(out, f)
  }
  let child_gids = plan_yield_child_group_ids(groups, children, g.yield_id)
  for cg in child_gids {
    let closed = match
      self.plan_yield_group_has_closed(
        groups, group_yields, children, cg, node_cache, group_cache,
      ) {
      Err(e) => return Err(e)
      Ok(v) => v
    }
    if closed {
      match group_yields.get(cg) {
        Some(ys) =>
          for yi in ys {
            match
              self.plan_yield_node_report_fields(
                groups, group_yields, children, yi, out, node_cache, group_cache,
              ) {
              Err(e) => return Err(e)
              Ok(_) => ()
            }
          }
        None => ()
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::plan_yield_group_report_fields(
  self : Evaluator,
  groups : Array[PlanYieldGroup],
  group_yields : Map[String, Array[Int32]],
  children : Map[String, Array[Int32]],
  gid : String,
  node_cache : Map[String, Bool],
  group_cache : Map[String, Bool],
) -> Result[Array[String], Value] {
  let out : Array[String] = []
  match group_yields.get(gid) {
    Some(ys) =>
      for yi in ys {
        match
          self.plan_yield_node_report_fields(
            groups, group_yields, children, yi, out, node_cache, group_cache,
          ) {
          Err(e) => return Err(e)
          Ok(_) => ()
        }
      }
    None => ()
  }
  Ok(out)
}

///|
fn Evaluator::validate_plan_yield_groups(
  self : Evaluator,
  groups : Array[PlanYieldGroup],
) -> Result[Array[CueError], Value] {
  let mut any_rule = false
  for g in groups {
    if !g.rules.is_empty() {
      any_rule = true
      break
    }
  }
  if !any_rule {
    return Ok([])
  }
  let group_ids : Array[String] = []
  let group_yields : Map[String, Array[Int32]] = Map([])
  let children : Map[String, Array[Int32]] = Map([])
  for idx, g in groups {
    if !group_ids.contains(g.group_id) {
      group_ids.push(g.group_id)
    }
    let ys = match group_yields.get(g.group_id) {
      Some(a) => a
      None => {
        let a : Array[Int32] = []
        group_yields.set(g.group_id, a)
        a
      }
    }
    ys.push(idx)
    match g.parent_yield {
      Some(pid) => {
        let cs = match children.get(pid) {
          Some(a) => a
          None => {
            let a : Array[Int32] = []
            children.set(pid, a)
            a
          }
        }
        cs.push(idx)
      }
      None => ()
    }
  }
  let node_cache : Map[String, Bool] = Map([])
  let group_cache : Map[String, Bool] = Map([])
  let errors : Array[CueError] = []
  for gid in group_ids {
    let group_closed = match
      self.plan_yield_group_has_closed(
        groups, group_yields, children, gid, node_cache, group_cache,
      ) {
      Err(e) => return Err(e)
      Ok(v) => v
    }
    if group_closed {
      let fields = match
        self.plan_yield_group_report_fields(
          groups, group_yields, children, gid, node_cache, group_cache,
        ) {
        Err(e) => return Err(e)
        Ok(v) => v
      }
      match group_yields.get(gid) {
        Some(ys) =>
          for yi in ys {
            match self.budget.consume_step() {
              Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
              Ok(_) => ()
            }
            let node_closed = match
              self.plan_yield_node_has_closed(groups, children, yi, node_cache) {
              Err(e) => return Err(e)
              Ok(v) => v
            }
            if node_closed {
              let g = groups[yi]
              for f in fields {
                if g.rejected_fields.contains(f) {
                  continue
                }
                let allowed = match
                  self.plan_yield_node_allows_field(
                    groups, group_yields, children, yi, f, node_cache, group_cache,
                  ) {
                  Err(e) => return Err(e)
                  Ok(v) => v
                }
                if !allowed {
                  errors.push(
                    CueError::new(
                      FieldNotAllowed,
                      "field `\{f}` not allowed in closed struct",
                    ).with_prefix(f),
                  )
                }
              }
            }
          }
        None => ()
      }
    }
  }
  Ok(dedup_sorted_errors(errors))
}

///|
fn Evaluator::plan_source_results_signature(
  self : Evaluator,
  view : PlanSourceView,
  results : Map[String, SourceResult],
) -> Result[String, Value] {
  let keys : Array[String] = []
  for spec in view.sources {
    keys.push(spec.key)
  }
  keys.sort()
  let buf = StringBuilder()
  for key in keys {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    plan_sig_push(buf, key)
    match results.get(key) {
      Some(r) => {
        let contrib_lines : Array[String] = []
        for c in r.contributions {
          contrib_lines.push(plan_contribution_signature_line(c))
        }
        contrib_lines.sort()
        plan_sig_push(buf, contrib_lines.length().to_string())
        for line in contrib_lines {
          plan_sig_push(buf, line)
        }
        let value_lines : Array[String] = []
        for vc in r.value_contributions {
          value_lines.push(plan_value_contribution_signature_line(vc))
        }
        value_lines.sort()
        plan_sig_push(buf, value_lines.length().to_string())
        for line in value_lines {
          plan_sig_push(buf, line)
        }
        let embed_source_lines : Array[String] = []
        for d in r.embed_sources {
          embed_source_lines.push(plan_embed_source_signature_line(d))
        }
        embed_source_lines.sort()
        plan_sig_push(buf, embed_source_lines.length().to_string())
        for line in embed_source_lines {
          plan_sig_push(buf, line)
        }
        let pat_lines : Array[String] = []
        for p in r.patterns {
          let pb = StringBuilder()
          plan_sig_push(pb, value_sort_key(p.key_constraint))
          plan_sig_push(pb, value_sort_key(p.value_constraint))
          match p.alias_name {
            Some(a) => plan_sig_push(pb, a)
            None => plan_sig_push(pb, "")
          }
          pat_lines.push(pb.to_string())
        }
        pat_lines.sort()
        plan_sig_push(buf, pat_lines.length().to_string())
        for line in pat_lines {
          plan_sig_push(buf, line)
        }
        let raw_lines : Array[String] = []
        for rp in r.raw_patterns {
          let rb = StringBuilder()
          match rp.alias_name {
            Some(a) => plan_sig_push(rb, a)
            None => plan_sig_push(rb, "")
          }
          plan_sig_push(rb, value_sort_key(rp.key_constraint))
          plan_sig_push(rb, @syntax.format_expr(rp.value_expr))
          raw_lines.push(rb.to_string())
        }
        raw_lines.sort()
        plan_sig_push(buf, raw_lines.length().to_string())
        for line in raw_lines {
          plan_sig_push(buf, line)
        }
        let embed_lines : Array[String] = []
        for v in r.embed_values {
          embed_lines.push(value_sort_key(v))
        }
        embed_lines.sort()
        plan_sig_push(buf, embed_lines.length().to_string())
        for line in embed_lines {
          plan_sig_push(buf, line)
        }
        let yield_lines : Array[String] = []
        for g in r.yield_groups {
          yield_lines.push(plan_yield_group_signature_line(g))
        }
        yield_lines.sort()
        plan_sig_push(buf, yield_lines.length().to_string())
        for line in yield_lines {
          plan_sig_push(buf, line)
        }
        let err_lines : Array[String] = []
        for e in r.errors {
          let eb = StringBuilder()
          plan_sig_push(eb, plan_error_kind_tag(e.kind))
          plan_sig_push(eb, e.format())
          err_lines.push(eb.to_string())
        }
        err_lines.sort()
        plan_sig_push(buf, err_lines.length().to_string())
        for line in err_lines {
          plan_sig_push(buf, line)
        }
        plan_sig_push(buf, r.pending.to_string())
      }
      None => plan_sig_push(buf, "missing")
    }
  }
  Ok(buf.to_string())
}

///|
fn Evaluator::plan_resolve_ident_field_refs(
  self : Evaluator,
  field_map : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  scope : Scope,
  name : String,
  visited : Map[String, Bool],
  out : Array[String],
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let vkey = plan_encoded_key([scope.id.to_string(), name])
  if visited.contains(vkey) {
    return Ok(())
  }
  visited.set(vkey, true)
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    if !plan_scope_ids.contains(sc.id) {
      return Ok(())
    }
    let mut handled = false
    for ab in sc.aliases {
      if ab.name == name {
        match ab.target {
          FieldAlias(fscope, kind, fname) =>
            if kind == Regular &&
              plan_scope_ids.contains(fscope.id) &&
              field_map.contains(fname) &&
              !out.contains(fname) {
              out.push(fname)
            }
          ExprAlias(tscope, expr) =>
            match
              self.plan_collect_expr_field_refs(
                field_map, plan_scope_ids, tscope, expr, visited, out,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
          SelfStructAlias(_) | ValueAlias(_) => ()
        }
        handled = true
        break
      }
    }
    if handled {
      return Ok(())
    }
    for lb in sc.lets {
      if lb.name == name {
        match
          self.plan_collect_expr_field_refs(
            field_map,
            plan_scope_ids,
            lb.decl_scope,
            lb.expr,
            visited,
            out,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        return Ok(())
      }
    }
    if scope_has_lexical_field(sc, Regular, name) {
      if field_map.contains(name) && !out.contains(name) {
        out.push(name)
      }
      return Ok(())
    }
    cur = sc.parent
  }
  Ok(())
}

///|
fn Evaluator::plan_collect_expr_field_refs(
  self : Evaluator,
  field_map : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  scope : Scope,
  expr : @syntax.Expr,
  visited : Map[String, Bool],
  out : Array[String],
) -> Result[Unit, Value] {
  let ids : Map[String, Bool] = Map([])
  plan_collect_expr_idents(expr, ids)
  let names : Array[String] = []
  for n in ids.keys() {
    names.push(n)
  }
  names.sort()
  for n in names {
    match
      self.plan_resolve_ident_field_refs(
        field_map, plan_scope_ids, scope, n, visited, out,
      ) {
      Err(v) => return Err(v)
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn Evaluator::plan_expr_field_reads(
  self : Evaluator,
  field_map : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  scope : Scope,
  expr : @syntax.Expr,
  bound : Map[String, Bool],
  out : Array[String],
) -> Result[Unit, Value] {
  let ids : Map[String, Bool] = Map([])
  plan_collect_expr_idents(expr, ids)
  let names : Array[String] = []
  for n in ids.keys() {
    if !bound.contains(n) {
      names.push(n)
    }
  }
  names.sort()
  let visited : Map[String, Bool] = Map([])
  for n in names {
    match
      self.plan_resolve_ident_field_refs(
        field_map, plan_scope_ids, scope, n, visited, out,
      ) {
      Err(v) => return Err(v)
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn Evaluator::plan_comp_body_field_reads(
  self : Evaluator,
  field_map : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  scope : Scope,
  bound : Map[String, Bool],
  body : Array[@syntax.Decl],
  out : Array[String],
) -> Result[Unit, Value] {
  let local_bound : Map[String, Bool] = bound.copy()
  for decl in body {
    match decl {
      Let(name, _, _) => local_bound.set(name, true)
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(name, Regular, _) => local_bound.set(name, true)
            Ident(name, kind, _) =>
              if kind != Regular {
                local_bound.set(name, true)
              }
            StringLit(_, _) => ()
            DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) => ()
          }
          match first.alias_name {
            Some(aname) => local_bound.set(aname, true)
            None => ()
          }
        }
      _ => ()
    }
  }
  for decl in body {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match decl {
      Field(labels, _value, _attrs, _span) =>
        for label in labels {
          match label.label {
            DynamicExpr(e, _) =>
              match
                self.plan_expr_field_reads(
                  field_map, plan_scope_ids, scope, e, local_bound, out,
                ) {
                Err(v) => return Err(v)
                Ok(_) => ()
              }
            DynamicInterp(parts, _) =>
              for part in parts {
                match part {
                  Text(_) => ()
                  Expr(e) =>
                    match
                      self.plan_expr_field_reads(
                        field_map, plan_scope_ids, scope, e, local_bound, out,
                      ) {
                      Err(v) => return Err(v)
                      Ok(_) => ()
                    }
                }
              }
            Pattern(_, key_expr, _) =>
              match
                self.plan_expr_field_reads(
                  field_map, plan_scope_ids, scope, key_expr, local_bound, out,
                ) {
                Err(v) => return Err(v)
                Ok(_) => ()
              }
            Ident(_, _, _) | StringLit(_, _) => ()
          }
        }
      Comprehension(clauses2, body2, _) => {
        let nested_bound = local_bound.copy()
        match
          self.plan_comp_clause_field_reads(
            field_map, plan_scope_ids, scope, nested_bound, clauses2, body2, out,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
      _ => ()
    }
  }
  Ok(())
}

///|
fn Evaluator::plan_comp_clause_field_reads(
  self : Evaluator,
  field_map : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  scope : Scope,
  bound : Map[String, Bool],
  clauses : Array[@syntax.Clause],
  body : Array[@syntax.Decl],
  out : Array[String],
) -> Result[Unit, Value] {
  let local_bound : Map[String, Bool] = bound.copy()
  for clause in clauses {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match clause {
      If(cond, _) =>
        match
          self.plan_expr_field_reads(
            field_map, plan_scope_ids, scope, cond, local_bound, out,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      Let(name, expr, _) => {
        match
          self.plan_expr_field_reads(
            field_map, plan_scope_ids, scope, expr, local_bound, out,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        local_bound.set(name, true)
      }
      For(key_opt, val_name, expr, _) => {
        match
          self.plan_expr_field_reads(
            field_map, plan_scope_ids, scope, expr, local_bound, out,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        match key_opt {
          Some(name) if name != "_" => local_bound.set(name, true)
          _ => ()
        }
        if val_name != "_" {
          local_bound.set(val_name, true)
        }
      }
    }
  }
  self.plan_comp_body_field_reads(
    field_map, plan_scope_ids, scope, local_bound, body, out,
  )
}

///|
fn plan_graph_add_edge(
  adj : Array[Array[Int32]],
  from : Int32,
  to : Int32,
) -> Unit {
  let list = adj[from]
  if !list.contains(to) {
    list.push(to)
  }
}

///|
fn Evaluator::build_plan_source_graph(
  self : Evaluator,
  view : PlanSourceView,
  results : Map[String, SourceResult],
) -> Result[PlanSourceGraph, Value] {
  let field_names : Array[String] = []
  for g in view.slot_groups {
    if g.kind == Regular && !field_names.contains(g.name) {
      field_names.push(g.name)
    }
  }
  let writes_by_spec : Array[Array[String]] = []
  for spec in view.sources {
    let ws : Array[String] = []
    match spec.kind {
      PlanSourceComp(_, body, _) => plan_comp_potential_writes(body, ws)
      _ => ()
    }
    match results.get(spec.key) {
      Some(r) =>
        for w in r.writes {
          if !ws.contains(w) {
            ws.push(w)
          }
        }
      None => ()
    }
    for w in ws {
      if !field_names.contains(w) {
        field_names.push(w)
      }
    }
    writes_by_spec.push(ws)
  }
  let field_map : Map[String, Int32] = Map([])
  for i, name in field_names {
    field_map.set(name, i)
  }
  let fcount = field_names.length()
  let scount = view.sources.length()
  let n = fcount + scount
  let adj : Array[Array[Int32]] = []
  let radj : Array[Array[Int32]] = []
  for _ in 0..<n {
    adj.push([])
    radj.push([])
  }
  // Field dependency edges: referenced slot -> dependent slot.
  for g in view.slot_groups {
    if g.kind != Regular {
      continue
    }
    let target_idx = match field_map.get(g.name) {
      Some(i) => i
      None => continue
    }
    for entry in g.entries {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let expr = match entry.payload {
        FieldExpr(expr) => expr
        FieldValue(_, _, _) => continue
      }
      let refs = match
        self.plan_resolve_expr_field_refs(
          field_map,
          view.plan_scope_ids,
          entry.scope,
          expr,
        ) {
        Err(v) => return Err(v)
        Ok(r) => r
      }
      for r in refs {
        match field_map.get(r) {
          Some(ri) => {
            plan_graph_add_edge(adj, ri, target_idx)
            plan_graph_add_edge(radj, target_idx, ri)
          }
          None => ()
        }
      }
    }
  }
  let reads_by_source : Array[Array[String]] = []
  for si, spec in view.sources {
    let reads : Array[String] = []
    match spec.kind {
      PlanSourceComp(clauses, body, _) => {
        let bound : Map[String, Bool] = Map([])
        match
          self.plan_comp_clause_field_reads(
            field_map,
            view.plan_scope_ids,
            spec.scope,
            bound,
            clauses,
            body,
            reads,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
      PlanSourceProjection(expr) =>
        match
          self.plan_expr_field_reads(
            field_map,
            view.plan_scope_ids,
            spec.scope,
            expr,
            Map([]),
            reads,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      PlanSourceDynamic(first, _, _, _) => {
        let bound : Map[String, Bool] = Map([])
        match first.label {
          DynamicExpr(e, _) =>
            match
              self.plan_expr_field_reads(
                field_map,
                view.plan_scope_ids,
                spec.scope,
                e,
                bound,
                reads,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
          DynamicInterp(parts, _) =>
            for part in parts {
              match part {
                Text(_) => ()
                Expr(e) =>
                  match
                    self.plan_expr_field_reads(
                      field_map,
                      view.plan_scope_ids,
                      spec.scope,
                      e,
                      bound,
                      reads,
                    ) {
                    Err(v) => return Err(v)
                    Ok(_) => ()
                  }
              }
            }
          _ => ()
        }
      }
      PlanSourcePattern(_, key_expr, _, _) => {
        let bound : Map[String, Bool] = Map([])
        match
          self.plan_expr_field_reads(
            field_map,
            view.plan_scope_ids,
            spec.scope,
            key_expr,
            bound,
            reads,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
    }
    reads_by_source.push(reads)
    let sn = fcount + si
    for r in reads {
      match field_map.get(r) {
        Some(ri) => {
          plan_graph_add_edge(adj, ri, sn)
          plan_graph_add_edge(radj, sn, ri)
        }
        None => ()
      }
    }
    for w in writes_by_spec[si] {
      match field_map.get(w) {
        Some(wi) => {
          plan_graph_add_edge(adj, sn, wi)
          plan_graph_add_edge(radj, wi, sn)
        }
        None => ()
      }
    }
  }
  Ok({ field_names, field_map, adj, radj, reads: reads_by_source, })
}

///|
fn Evaluator::plan_resolve_expr_field_refs(
  self : Evaluator,
  field_map : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[Array[String], Value] {
  let visited : Map[String, Bool] = Map([])
  let out : Array[String] = []
  match
    self.plan_collect_expr_field_refs(
      field_map, plan_scope_ids, scope, expr, visited, out,
    ) {
    Err(v) => Err(v)
    Ok(_) => Ok(out)
  }
}

///|
fn Evaluator::plan_graph_sccs(
  self : Evaluator,
  adj : Array[Array[Int32]],
  radj : Array[Array[Int32]],
) -> Result[Array[Array[Int32]], Value] {
  let n = adj.length()
  let visited : Array[Bool] = []
  for _ in 0..<n {
    visited.push(false)
  }
  let order : Array[Int32] = []
  for start in 0..<n {
    if visited[start] {
      continue
    }
    visited[start] = true
    let node_stack : Array[Int32] = [start]
    let edge_stack : Array[Int32] = [0]
    while node_stack.length() > 0 {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let top = node_stack.length() - 1
      let v = node_stack[top]
      let ei = edge_stack[top]
      if ei < adj[v].length() {
        edge_stack[top] = ei + 1
        let nxt = adj[v][ei]
        if !visited[nxt] {
          visited[nxt] = true
          node_stack.push(nxt)
          edge_stack.push(0)
        }
      } else {
        ignore(node_stack.pop())
        ignore(edge_stack.pop())
        order.push(v)
      }
    }
  }
  let comp : Array[Int32] = []
  for _ in 0..<n {
    comp.push(-1)
  }
  let components : Array[Array[Int32]] = []
  for oi in 0..<order.length() {
    let start = order[order.length() - 1 - oi]
    if comp[start] >= 0 {
      continue
    }
    let cid = components.length()
    let members : Array[Int32] = [start]
    comp[start] = cid
    let stack : Array[Int32] = [start]
    while stack.length() > 0 {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let cur = stack.pop().unwrap()
      for nxt in radj[cur] {
        if comp[nxt] < 0 {
          comp[nxt] = cid
          members.push(nxt)
          stack.push(nxt)
        }
      }
    }
    components.push(members)
  }
  Ok(components)
}

///|
fn plan_view_name_slots(view : PlanSourceView) -> Map[String, Array[Int32]] {
  let map : Map[String, Array[Int32]] = Map([])
  for i, g in view.slot_groups {
    if g.kind != Regular {
      continue
    }
    let arr : Array[Int32] = match map.get(g.name) {
      Some(a) => a
      None => {
        let a : Array[Int32] = []
        map.set(g.name, a)
        a
      }
    }
    arr.push(i)
  }
  map
}

///|
#derive(Eq)
priv enum PlanEvidenceAtomKind {
  PlanEvidenceChoice
  PlanEvidenceDirectRef
  PlanEvidenceDirectProjection
  PlanEvidenceIndependentConstraint
  PlanEvidenceDerivedValue
  PlanEvidenceComputed
}

///|
priv enum PlanEvidenceAtomSource {
  PlanEvidenceExpr(@syntax.Expr)
  PlanEvidenceValue(Value, FieldValueOrigin)
}

///|
priv struct PlanEvidenceAtom {
  scope : Scope
  source : PlanEvidenceAtomSource
  kind : PlanEvidenceAtomKind
}

///|
priv struct PlanEvidenceState {
  view : PlanSourceView
  slots : Map[Int32, Array[PlanEvidenceAtom]]
  slot_index : Map[String, Int32]
  scope_pkgs : Map[Int32, Int32]
  cache_prefix : String
  scc_dep_fields : Map[String, Bool]
  slot_cache : Map[String, Value]
  slot_visiting : Map[String, Bool]
  binding_cache : Map[String, Value]
  binding_visiting : Map[String, Bool]
  projection_cache : Map[String, Value]
  pending_flag : Array[Bool]
}

///|
fn plan_evidence_classify_expr(expr : @syntax.Expr) -> PlanEvidenceAtomKind {
  match unwrap_plan_parens(expr) {
    Unary(Default, _, _) | Binary(Or, _, _, _) => PlanEvidenceChoice
    Ident(_, Regular, _) => PlanEvidenceDirectRef
    Selector(_, _, _) | Index(_, _, _) => PlanEvidenceDirectProjection
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _) => PlanEvidenceIndependentConstraint
    _ => PlanEvidenceComputed
  }
}

///|
fn Evaluator::plan_evidence_flatten_atoms(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  out : Array[PlanEvidenceAtom],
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
      _ => {
        let kind = plan_evidence_classify_expr(cur)
        out.push({ scope, source: PlanEvidenceExpr(cur), kind, })
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::append_plan_evidence_entry_atoms(
  self : Evaluator,
  entry : FieldEntry,
  atoms : Array[PlanEvidenceAtom],
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match entry.payload {
    FieldExpr(expr) =>
      self.plan_evidence_flatten_atoms(entry.scope, expr, atoms)
    FieldValue(value, origin, _) => {
      let kind = match origin {
        FieldValueIndependent => PlanEvidenceIndependentConstraint
        FieldValueDerived => PlanEvidenceDerivedValue
      }
      atoms.push({
        scope: entry.scope,
        source: PlanEvidenceValue(value, origin),
        kind,
      })
      Ok(())
    }
  }
}

///|
fn Evaluator::build_plan_evidence_state_from_groups(
  self : Evaluator,
  view : PlanSourceView,
  groups : Array[FieldGroup],
  slot_index : Map[String, Int32],
  scope_pkgs : Map[Int32, Int32],
  cache_prefix : String,
  scc_dep_fields : Map[String, Bool],
) -> Result[PlanEvidenceState, Value] {
  let slots : Map[Int32, Array[PlanEvidenceAtom]] = Map([])
  for si, group in groups {
    if group.kind != Regular {
      continue
    }
    let atoms : Array[PlanEvidenceAtom] = []
    for entry in group.entries {
      match self.append_plan_evidence_entry_atoms(entry, atoms) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
    }
    slots.set(si, atoms)
  }
  Ok({
    view,
    slots,
    slot_index,
    scope_pkgs,
    cache_prefix,
    scc_dep_fields,
    slot_cache: Map([]),
    slot_visiting: Map([]),
    binding_cache: Map([]),
    binding_visiting: Map([]),
    projection_cache: Map([]),
    pending_flag: [false],
  })
}

///|
fn Evaluator::build_plan_evidence_state(
  self : Evaluator,
  view : PlanSourceView,
  cache_prefix : String,
  scc_dep_fields : Map[String, Bool],
) -> Result[PlanEvidenceState, Value] {
  self.build_plan_evidence_state_from_groups(
    view,
    view.slot_groups,
    view.slot_index,
    view.scope_pkgs,
    cache_prefix,
    scc_dep_fields,
  )
}

///|
fn Evaluator::build_plan_evidence_state_from_prep(
  self : Evaluator,
  view : PlanSourceView,
  prep : PreparedInstance,
  cache_prefix : String,
  scc_dep_fields : Map[String, Bool],
) -> Result[PlanEvidenceState, Value] {
  self.build_plan_evidence_state_from_groups(
    view,
    prep.slot_groups,
    prep.slot_index,
    prep.scope_pkgs,
    cache_prefix,
    scc_dep_fields,
  )
}

///|
fn plan_evidence_field_slot_index(
  state : PlanEvidenceState,
  scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
) -> Int32? {
  let pkg = match kind {
    Hidden | HiddenDef =>
      match state.scope_pkgs.get(scope.id) {
        Some(p) => p
        None => 0
      }
    Regular | Def => 0
  }
  let key_text = field_key_cache_key(FieldKey::new(kind, name, pkg))
  state.slot_index.get(key_text)
}

///|
fn Evaluator::plan_evidence_failure_value(
  self : Evaluator,
  v : Value,
) -> Result[Value, Value] {
  let _ = self
  match v {
    Bottom(errs) =>
      if has_resource_limit_error(errs) {
        Err(Bottom(errs))
      } else if !has_incomplete_error(errs) && !has_cycle_error(errs) {
        Err(Bottom(errs))
      } else {
        Ok(Top)
      }
    _ => Ok(Top)
  }
}

///|
fn Evaluator::plan_eval_evidence_atoms(
  self : Evaluator,
  state : PlanEvidenceState,
  atoms : Array[PlanEvidenceAtom],
) -> Result[Value, Value] {
  let mut acc : Value = Top
  for atom in atoms {
    if atom.kind == PlanEvidenceChoice || atom.kind == PlanEvidenceDerivedValue {
      continue
    }
    let v = match self.plan_eval_evidence_atom(state, atom) {
      Err(v) => return Err(v)
      Ok(v) => v
    }
    let met = if acc is Top { v } else { self.unify_with_deferred(acc, v) }
    match met {
      Bottom(errs) => {
        if has_resource_limit_error(errs) {
          return Err(Bottom(errs))
        }
        if !has_incomplete_error(errs) && !has_cycle_error(errs) {
          return Err(Bottom(errs))
        }
      }
      _ => acc = met
    }
  }
  Ok(acc)
}

///|
fn Evaluator::plan_eval_evidence_slot(
  self : Evaluator,
  state : PlanEvidenceState,
  si : Int32,
) -> Result[Value, Value] {
  let cache_key = plan_encoded_key([state.cache_prefix, "slot", si.to_string()])
  match state.slot_cache.get(cache_key) {
    Some(v) => return Ok(v)
    None => ()
  }
  if state.slot_visiting.contains(cache_key) {
    return Ok(Top)
  }
  state.slot_visiting.set(cache_key, true)
  let atoms = match state.slots.get(si) {
    Some(a) => a
    None => []
  }
  match self.plan_eval_evidence_atoms(state, atoms) {
    Err(v) => {
      state.slot_visiting.set(cache_key, false)
      Err(v)
    }
    Ok(v) => {
      state.slot_visiting.set(cache_key, false)
      if !state.pending_flag[0] {
        state.slot_cache.set(cache_key, v)
      }
      Ok(v)
    }
  }
}

///|
fn Evaluator::plan_evidence_projection_keys_independent(
  self : Evaluator,
  state : PlanEvidenceState,
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[Bool, Value] {
  let stack : Array[@syntax.Expr] = [expr]
  while stack.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let cur = stack.pop().unwrap()
    match cur {
      Paren(inner, _) => stack.push(inner)
      Selector(target, _, _) => stack.push(target)
      Index(target, index, _) => {
        match
          self.plan_evidence_expr_inputs_independent(state, scope, index, []) {
          Err(v) => return Err(v)
          Ok(false) => return Ok(false)
          Ok(true) => ()
        }
        stack.push(target)
      }
      _ => ()
    }
  }
  Ok(true)
}

///|
fn Evaluator::collect_plan_term_evidence_atoms(
  self : Evaluator,
  state : PlanEvidenceState,
  term : Int32,
  fallback_scope : Scope,
  out : Array[PlanEvidenceAtom],
  depth : Int32,
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if depth > 128 {
    return Err(bottom_err(ResourceLimit, "evidence plan term nesting too deep"))
  }
  let t = self.plan_unwrap_bindings(term)
  match self.plan_nodes[t] {
    PConjunction(ids) =>
      for id in ids {
        match
          self.collect_plan_term_evidence_atoms(
            state,
            id,
            fallback_scope,
            out,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
    PSelectedHost(roots, _) =>
      for id in roots {
        match
          self.collect_plan_term_evidence_atoms(
            state,
            id,
            fallback_scope,
            out,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
    PClosed(inner, _) | PBinding(inner, _) | PShallowClosed(inner, _) =>
      match
        self.collect_plan_term_evidence_atoms(
          state,
          inner,
          fallback_scope,
          out,
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
    PExpr(scope, expr) | PExprClose(scope, expr) =>
      match self.plan_evidence_flatten_atoms(scope, expr, out) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
    PValue(v, origin, _) => {
      let kind = match origin {
        FieldValueIndependent => PlanEvidenceIndependentConstraint
        FieldValueDerived => PlanEvidenceDerivedValue
      }
      out.push({
        scope: fallback_scope,
        source: PlanEvidenceValue(v, origin),
        kind,
      })
    }
    PProjection(target, path) =>
      match self.resolve_projection(target, path) {
        ProjectionTerms(pid) =>
          match
            self.collect_plan_term_evidence_atoms(
              state,
              pid,
              fallback_scope,
              out,
              depth + 1,
            ) {
            Err(v) => return Err(v)
            Ok(_) => ()
          }
        ProjectionSlot(prep, si) => {
          let prep_key = plan_encoded_key([
            state.cache_prefix,
            "termprep",
            prep.id.to_string(),
            t.to_string(),
          ])
          let sub = match
            self.build_plan_evidence_state_from_prep(
              state.view,
              prep,
              prep_key,
              state.scc_dep_fields,
            ) {
            Err(v) => return Err(v)
            Ok(s) => s
          }
          match self.plan_eval_evidence_slot(sub, si) {
            Err(v) => return Err(v)
            Ok(v) => {
              if sub.pending_flag[0] {
                state.pending_flag[0] = true
              }
              if !value_is_top(v) && is_concrete_value(v) {
                out.push({
                  scope: fallback_scope,
                  source: PlanEvidenceValue(v, FieldValueIndependent),
                  kind: PlanEvidenceIndependentConstraint,
                })
              }
            }
          }
        }
        ProjectionPending => state.pending_flag[0] = true
        ProjectionFailed(v) =>
          match self.plan_evidence_failure_value(v) {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
        ProjectionAbsent | ProjectionUnsupported => ()
      }
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PStruct(_)
    | PTop
    | PConflict(_)
    | PChoice(_, _)
    | PCloseArg(_) => ()
  }
  Ok(())
}

///|
fn Evaluator::plan_eval_evidence_projection(
  self : Evaluator,
  state : PlanEvidenceState,
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[Value, Value] {
  let cache_key = plan_encoded_key([
    state.cache_prefix,
    "proj",
    scope.id.to_string(),
    @syntax.format_expr(expr),
  ])
  match state.projection_cache.get(cache_key) {
    Some(v) => return Ok(v)
    None => ()
  }
  match self.plan_evidence_projection_keys_independent(state, scope, expr) {
    Err(v) => return Err(v)
    Ok(false) => {
      state.projection_cache.set(cache_key, Top)
      return Ok(Top)
    }
    Ok(true) => ()
  }
  let cache : Map[String, Int32] = Map([])
  let planned = match self.plan_term_for_expr_inner(scope, expr, [], cache) {
    Err(v) =>
      if has_resource_limit_error(plan_failure_errors(v)) {
        return Err(v)
      } else {
        state.projection_cache.set(cache_key, Top)
        return Ok(Top)
      }
    Ok(opt) => opt
  }
  let result : Result[Value, Value] = match planned {
    None => Ok(Top)
    Some(pid) =>
      match self.plan_nodes[self.plan_unwrap_bindings(pid)] {
        PProjection(target, path) =>
          match self.resolve_projection(target, path) {
            ProjectionTerms(tid) => {
              let atoms : Array[PlanEvidenceAtom] = []
              match
                self.collect_plan_term_evidence_atoms(
                  state, tid, scope, atoms, 0,
                ) {
                Err(v) => Err(v)
                Ok(_) => self.plan_eval_evidence_atoms(state, atoms)
              }
            }
            ProjectionSlot(prep, si) => {
              let prep_key = plan_encoded_key([
                state.cache_prefix,
                "prep",
                prep.id.to_string(),
                scope.id.to_string(),
                @syntax.format_expr(expr),
              ])
              let sub = match
                self.build_plan_evidence_state_from_prep(
                  state.view,
                  prep,
                  prep_key,
                  state.scc_dep_fields,
                ) {
                Err(v) => return Err(v)
                Ok(s) => s
              }
              match self.plan_eval_evidence_slot(sub, si) {
                Err(v) => Err(v)
                Ok(v) => {
                  if sub.pending_flag[0] {
                    state.pending_flag[0] = true
                  }
                  Ok(v)
                }
              }
            }
            ProjectionAbsent => Ok(Top)
            ProjectionPending => {
              state.pending_flag[0] = true
              Ok(Top)
            }
            ProjectionFailed(v) => self.plan_evidence_failure_value(v)
            ProjectionUnsupported => Ok(Top)
          }
        PValue(v, origin, _) =>
          if origin == FieldValueIndependent && is_concrete_value(v) {
            Ok(v)
          } else {
            Ok(Top)
          }
        PExpr(scope2, expr2) => {
          let atoms : Array[PlanEvidenceAtom] = []
          match self.plan_evidence_flatten_atoms(scope2, expr2, atoms) {
            Err(v) => Err(v)
            Ok(_) => self.plan_eval_evidence_atoms(state, atoms)
          }
        }
        _ => Ok(Top)
      }
  }
  match result {
    Err(v) => Err(v)
    Ok(v) => {
      if !state.pending_flag[0] {
        state.projection_cache.set(cache_key, v)
      }
      Ok(v)
    }
  }
}

///|
fn Evaluator::plan_eval_evidence_atom(
  self : Evaluator,
  state : PlanEvidenceState,
  atom : PlanEvidenceAtom,
) -> Result[Value, Value] {
  match atom.kind {
    PlanEvidenceChoice | PlanEvidenceDerivedValue => Ok(Top)
    PlanEvidenceDirectRef =>
      match atom.source {
        PlanEvidenceExpr(expr) =>
          match unwrap_plan_parens(expr) {
            Ident(name, Regular, _) =>
              self.plan_eval_evidence_ident(state, atom.scope, name, expr)
            _ => Ok(Top)
          }
        PlanEvidenceValue(_, _) => Ok(Top)
      }
    PlanEvidenceDirectProjection =>
      match atom.source {
        PlanEvidenceExpr(expr) =>
          self.plan_eval_evidence_projection(state, atom.scope, expr)
        PlanEvidenceValue(_, _) => Ok(Top)
      }
    PlanEvidenceIndependentConstraint | PlanEvidenceComputed =>
      match atom.source {
        PlanEvidenceValue(v, origin) =>
          if origin == FieldValueIndependent {
            match v {
              Bottom(errs) =>
                if has_resource_limit_error(errs) {
                  Err(Bottom(errs))
                } else if !has_incomplete_error(errs) && !has_cycle_error(errs) {
                  Err(Bottom(errs))
                } else {
                  Ok(Top)
                }
              _ => Ok(v)
            }
          } else {
            Ok(Top)
          }
        PlanEvidenceExpr(expr) => {
          let independent = match
            self.plan_evidence_expr_inputs_independent(
              state,
              atom.scope,
              expr,
              [],
            ) {
            Err(v) => return Err(v)
            Ok(flag) => flag
          }
          if !independent {
            return Ok(Top)
          }
          let prev_pending = self.plan_pending
          self.plan_pending = false
          let v = self.eval_expr_in_scope(atom.scope, expr)
          let hit_pending = self.plan_pending
          self.plan_pending = prev_pending
          if hit_pending {
            state.pending_flag[0] = true
            return Ok(Top)
          }
          match v {
            Bottom(errs) =>
              if has_resource_limit_error(errs) {
                Err(Bottom(errs))
              } else if !has_incomplete_error(errs) && !has_cycle_error(errs) {
                Err(Bottom(errs))
              } else {
                Ok(Top)
              }
            _ => Ok(v)
          }
        }
      }
  }
}

///|
fn Evaluator::plan_eval_evidence_expr(
  self : Evaluator,
  state : PlanEvidenceState,
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[Value, Value] {
  let atoms : Array[PlanEvidenceAtom] = []
  match self.plan_evidence_flatten_atoms(scope, expr, atoms) {
    Err(v) => return Err(v)
    Ok(_) => ()
  }
  self.plan_eval_evidence_atoms(state, atoms)
}

///|
fn Evaluator::plan_eval_evidence_alias(
  self : Evaluator,
  state : PlanEvidenceState,
  scope : Scope,
  ab : AliasBinding,
) -> Result[Value, Value] {
  let cache_key = plan_encoded_key([
    state.cache_prefix,
    "alias",
    scope.id.to_string(),
    ab.name,
  ])
  match state.binding_cache.get(cache_key) {
    Some(v) => return Ok(v)
    None => ()
  }
  if state.binding_visiting.contains(cache_key) {
    return Ok(Top)
  }
  state.binding_visiting.set(cache_key, true)
  let result = match ab.target {
    FieldAlias(fscope, kind, fname) =>
      match find_lexical_field_group_owner(fscope, kind, fname) {
        Some((owner_scope, _fg)) =>
          match
            plan_evidence_field_slot_index(state, owner_scope, kind, fname) {
            Some(si) => self.plan_eval_evidence_slot(state, si)
            None => Ok(Top)
          }
        None => Ok(Top)
      }
    ExprAlias(tscope, expr) => self.plan_eval_evidence_expr(state, tscope, expr)
    SelfStructAlias(_) | ValueAlias(_) => Ok(Top)
  }
  state.binding_visiting.set(cache_key, false)
  match result {
    Err(v) => Err(v)
    Ok(v) => {
      if !state.pending_flag[0] {
        state.binding_cache.set(cache_key, v)
      }
      Ok(v)
    }
  }
}

///|
fn Evaluator::plan_eval_evidence_ident(
  self : Evaluator,
  state : PlanEvidenceState,
  scope : Scope,
  name : String,
  original_expr : @syntax.Expr,
) -> Result[Value, Value] {
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    for ab in sc.aliases {
      if ab.name == name {
        return self.plan_eval_evidence_alias(state, sc, ab)
      }
    }
    for lb in sc.lets {
      if lb.name == name {
        let cache_key = plan_encoded_key([
          state.cache_prefix,
          "let",
          sc.id.to_string(),
          name,
        ])
        match state.binding_cache.get(cache_key) {
          Some(v) => return Ok(v)
          None => ()
        }
        if state.binding_visiting.contains(cache_key) {
          return Ok(Top)
        }
        state.binding_visiting.set(cache_key, true)
        let result = self.plan_eval_evidence_expr(state, lb.decl_scope, lb.expr)
        state.binding_visiting.set(cache_key, false)
        match result {
          Err(v) => return Err(v)
          Ok(v) => {
            if !state.pending_flag[0] {
              state.binding_cache.set(cache_key, v)
            }
            return Ok(v)
          }
        }
      }
    }
    if scope_has_lexical_field(sc, Regular, name) {
      match find_lexical_field_group_owner(sc, Regular, name) {
        Some((owner_scope, _fg)) =>
          match
            plan_evidence_field_slot_index(state, owner_scope, Regular, name) {
            Some(si) => return self.plan_eval_evidence_slot(state, si)
            None => return Ok(Top)
          }
        None => return Ok(Top)
      }
    }
    cur = sc.parent
  }
  match lookup_predeclared(name) {
    Some(v) => Ok(v)
    None => {
      let _ = original_expr
      Ok(Top)
    }
  }
}

///|
fn Evaluator::plan_evidence_expr_inputs_independent(
  self : Evaluator,
  state : PlanEvidenceState,
  scope : Scope,
  expr : @syntax.Expr,
  visited : Array[String],
) -> Result[Bool, Value] {
  let ids : Map[String, Bool] = Map([])
  plan_collect_expr_idents(expr, ids)
  let names : Array[String] = []
  for name in ids.keys() {
    names.push(name)
  }
  names.sort()
  for name in names {
    match self.plan_evidence_ident_independent(state, scope, name, visited) {
      Err(v) => return Err(v)
      Ok(false) => return Ok(false)
      Ok(true) => ()
    }
  }
  Ok(true)
}

///|
fn Evaluator::plan_evidence_ident_independent(
  self : Evaluator,
  state : PlanEvidenceState,
  scope : Scope,
  name : String,
  visited : Array[String],
) -> Result[Bool, Value] {
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    for ab in sc.aliases {
      if ab.name == name {
        let key = plan_encoded_key([
          state.cache_prefix,
          "ia",
          sc.id.to_string(),
          name,
        ])
        if visited.contains(key) {
          return Ok(false)
        }
        visited.push(key)
        let result = match ab.target {
          FieldAlias(_fscope, kind, fname) =>
            if kind == Regular {
              Ok(!state.scc_dep_fields.contains(fname))
            } else {
              Ok(false)
            }
          ExprAlias(tscope, expr) =>
            self.plan_evidence_expr_inputs_independent(
              state, tscope, expr, visited,
            )
          SelfStructAlias(_) | ValueAlias(_) => Ok(false)
        }
        let _ = visited.pop()
        return result
      }
    }
    for lb in sc.lets {
      if lb.name == name {
        let key = plan_encoded_key([
          state.cache_prefix,
          "il",
          sc.id.to_string(),
          name,
        ])
        if visited.contains(key) {
          return Ok(false)
        }
        visited.push(key)
        let result = self.plan_evidence_expr_inputs_independent(
          state,
          lb.decl_scope,
          lb.expr,
          visited,
        )
        let _ = visited.pop()
        return result
      }
    }
    if scope_has_lexical_field(sc, Regular, name) {
      return Ok(!state.scc_dep_fields.contains(name))
    }
    cur = sc.parent
  }
  match lookup_predeclared(name) {
    Some(_) => Ok(true)
    None => Ok(true)
  }
}

///|
fn Evaluator::plan_evidence_field_concrete(
  self : Evaluator,
  state : PlanEvidenceState,
  name_slots : Map[String, Array[Int32]],
  name : String,
) -> Result[Bool, Value] {
  match name_slots.get(name) {
    Some(slots) => {
      for si in slots {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let group = state.view.slot_groups[si]
        if group.kind != Regular || group.constraint == Optional {
          continue
        }
        match self.plan_eval_evidence_slot(state, si) {
          Err(v) => return Err(v)
          Ok(v) => if is_concrete_value(v) { return Ok(true) }
        }
      }
      Ok(false)
    }
    None => Ok(false)
  }
}

///|
fn Evaluator::check_plan_source_cycles(
  self : Evaluator,
  participants : Array[Int32],
  closed_pids : Map[Int32, Bool],
  view : PlanSourceView,
  results : Map[String, SourceResult],
) -> Result[Unit, Value] {
  let graph = match self.build_plan_source_graph(view, results) {
    Err(v) => return Err(v)
    Ok(g) => g
  }
  let components = match self.plan_graph_sccs(graph.adj, graph.radj) {
    Err(v) => return Err(v)
    Ok(c) => c
  }
  let fcount = graph.field_names.length()
  let comp_of : Array[Int32] = []
  for _ in 0..<graph.adj.length() {
    comp_of.push(-1)
  }
  for ci, members in components {
    for node in members {
      comp_of[node] = ci
    }
  }
  for ci, members in components {
    if members.length() <= 1 {
      continue
    }
    let mut has_comp = false
    let comp_keys : Array[String] = []
    for node in members {
      if node >= fcount {
        let spec = view.sources[node - fcount]
        comp_keys.push(spec.key)
        match spec.kind {
          PlanSourceComp(_, _, _) => has_comp = true
          _ => ()
        }
      }
    }
    if !has_comp {
      continue
    }
    let excluded : Map[String, Bool] = Map([])
    for key in comp_keys {
      excluded.set(key, true)
    }
    let ev_view = match
      self.build_plan_source_view(
        participants,
        closed_pids,
        view.participant_selections,
      ) {
      Err(v) => return Err(v)
      Ok(v) => v
    }
    match self.inject_plan_previous_results(ev_view, results, excluded) {
      Err(v) => return Err(v)
      Ok(_) => ()
    }
    let scc_dep_fields : Map[String, Bool] = Map([])
    let reach_seen : Map[Int32, Bool] = Map([])
    let reach_stack : Array[Int32] = []
    for node in members {
      if !reach_seen.contains(node) {
        reach_seen.set(node, true)
        reach_stack.push(node)
      }
    }
    while reach_stack.length() > 0 {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let cur = reach_stack.pop().unwrap()
      if cur < fcount {
        scc_dep_fields.set(graph.field_names[cur], true)
      }
      for nxt in graph.adj[cur] {
        if !reach_seen.contains(nxt) {
          reach_seen.set(nxt, true)
          reach_stack.push(nxt)
        }
      }
    }
    let cache_prefix = plan_encoded_key([
      self.plan_active_instance_id.to_string(),
      ci.to_string(),
      "evidence",
    ])
    let evidence = match
      self.build_plan_evidence_state(ev_view, cache_prefix, scc_dep_fields) {
      Err(v) => return Err(v)
      Ok(state) => state
    }
    let ev_slots = plan_view_name_slots(ev_view)
    for node in members {
      if node < fcount {
        continue
      }
      let si = node - fcount
      let spec = view.sources[si]
      match spec.kind {
        PlanSourceComp(_, _, _) =>
          for r in graph.reads[si] {
            match graph.field_map.get(r) {
              Some(ri) =>
                if comp_of[ri] == ci {
                  match
                    self.plan_evidence_field_concrete(evidence, ev_slots, r) {
                    Err(v) => return Err(v)
                    Ok(true) => ()
                    Ok(false) =>
                      return Err(
                        bottom_err(
                          CycleError,
                          "cyclic reference involving `\{r}`",
                        ),
                      )
                  }
                }
              None => ()
            }
          }
        _ => ()
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::plan_source_order_and_cycles(
  self : Evaluator,
  view : PlanSourceView,
  results : Map[String, SourceResult],
) -> Result[(Array[String], Map[String, Array[String]]), Value] {
  let graph = match self.build_plan_source_graph(view, results) {
    Err(v) => return Err(v)
    Ok(g) => g
  }
  let components = match self.plan_graph_sccs(graph.adj, graph.radj) {
    Err(v) => return Err(v)
    Ok(c) => c
  }
  let n = graph.adj.length()
  let fcount = graph.field_names.length()
  let comp_of : Array[Int32] = []
  for _ in 0..<n {
    comp_of.push(-1)
  }
  for ci, members in components {
    for node in members {
      comp_of[node] = ci
    }
  }
  let ccount = components.length()
  let cadj : Array[Array[Int32]] = []
  let indeg : Array[Int32] = []
  for _ in 0..<ccount {
    cadj.push([])
    indeg.push(0)
  }
  let seen_edges : Map[String, Bool] = Map([])
  for u in 0..<n {
    let cu = comp_of[u]
    for v in graph.adj[u] {
      let cv = comp_of[v]
      if cu != cv {
        let ek = plan_encoded_key([cu.to_string(), cv.to_string()])
        if !seen_edges.contains(ek) {
          seen_edges.set(ek, true)
          cadj[cu].push(cv)
          indeg[cv] = indeg[cv] + 1
        }
      }
    }
  }
  let queue : Array[Int32] = []
  for ci in 0..<ccount {
    if indeg[ci] == 0 {
      queue.push(ci)
    }
  }
  let order : Array[String] = []
  let cyclic_groups : Map[String, Array[String]] = Map([])
  let mut qi = 0
  while qi < queue.length() {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let ci = queue[qi]
    qi += 1
    let source_nodes : Array[Int32] = []
    for node in components[ci] {
      if node >= fcount {
        source_nodes.push(node - fcount)
      }
    }
    source_nodes.sort()
    let comp_source_keys : Array[String] = []
    for si in source_nodes {
      let spec = view.sources[si]
      order.push(spec.key)
      comp_source_keys.push(spec.key)
    }
    let cyclic = components[ci].length() > 1
    if cyclic && !comp_source_keys.is_empty() {
      for si in source_nodes {
        let spec = view.sources[si]
        match spec.kind {
          PlanSourceComp(_, _, _) =>
            cyclic_groups.set(spec.key, comp_source_keys)
          _ => ()
        }
      }
    }
    for nxt in cadj[ci] {
      match self.budget.consume_step() {
        Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      indeg[nxt] = indeg[nxt] - 1
      if indeg[nxt] == 0 {
        queue.push(nxt)
      }
    }
  }
  Ok((order, cyclic_groups))
}

///|
fn Evaluator::solve_plan_sources(
  self : Evaluator,
  participants : Array[Int32],
  closed_pids : Map[Int32, Bool],
  participant_selections : Array[Array[(String, Int32)]],
) -> Result[PlanSourceSolution, Value] {
  let mut prev_results : Map[String, SourceResult] = Map([])
  let mut prev_sig : String? = None
  let seen : Map[String, Bool] = Map([])
  for ;; {
    let order_view = match
      self.build_plan_source_view(
        participants, closed_pids, participant_selections,
      ) {
      Err(v) => return Err(v)
      Ok(v) => v
    }
    if order_view.sources.is_empty() {
      return Ok({
        view: order_view,
        results: Map([]),
        patterns: [],
        raw_patterns: [],
        errors: [],
      })
    }
    let empty_excluded : Map[String, Bool] = Map([])
    match
      self.inject_plan_previous_results(
        order_view, prev_results, empty_excluded,
      ) {
      Err(v) => return Err(v)
      Ok(_) => ()
    }
    let ordered = match
      self.plan_source_order_and_cycles(order_view, prev_results) {
      Err(v) => return Err(v)
      Ok(t) => t
    }
    let (order, cyclic_groups) = ordered
    let state_results : Map[String, SourceResult] = prev_results.copy()
    for key in order {
      let excluded : Map[String, Bool] = Map([])
      match cyclic_groups.get(key) {
        Some(keys) =>
          for k in keys {
            excluded.set(k, true)
          }
        None => ()
      }
      let fresh_view = match
        self.build_plan_source_view(
          participants, closed_pids, participant_selections,
        ) {
        Err(v) => return Err(v)
        Ok(v) => v
      }
      match
        self.inject_plan_previous_results(fresh_view, state_results, excluded) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      let mut fresh_spec : SourceSpec? = None
      for fs in fresh_view.sources {
        if fs.key == key {
          fresh_spec = Some(fs)
          break
        }
      }
      let r = match fresh_spec {
        Some(fs) =>
          match self.eval_plan_source_spec(fresh_view, fs) {
            Err(v) => return Err(v)
            Ok(r) => r
          }
        None =>
          return Err(
            bottom_err(CycleError, "conditional source `\{key}` missing"),
          )
      }
      state_results.set(key, r)
    }
    let sig = match
      self.plan_source_results_signature(order_view, state_results) {
      Err(v) => return Err(v)
      Ok(s) => s
    }
    let same = match prev_sig {
      Some(ps) => ps == sig
      None => false
    }
    if same {
      let mut has_pending = false
      for spec in order_view.sources {
        match state_results.get(spec.key) {
          Some(r) => if r.pending { has_pending = true }
          None => ()
        }
      }
      if has_pending {
        return Err(
          bottom_err(
            CycleError,
            "cyclic reference: conditional embeds remained pending",
          ),
        )
      }
      let final_view = match
        self.build_plan_source_view(
          participants, closed_pids, participant_selections,
        ) {
        Err(v) => return Err(v)
        Ok(v) => v
      }
      match
        self.inject_plan_previous_results(
          final_view, state_results, empty_excluded,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      match
        self.check_plan_source_cycles(
          participants, closed_pids, final_view, state_results,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      let pats : Array[PatternConstraint] = []
      let raws : Array[RawPattern] = []
      let errs : Array[CueError] = []
      for spec in final_view.sources {
        match state_results.get(spec.key) {
          Some(r) => {
            for p in r.patterns {
              pats.push(p)
            }
            for p in r.raw_patterns {
              raws.push(p)
            }
            for e in r.errors {
              errs.push(e)
            }
            match self.validate_plan_yield_groups(r.yield_groups) {
              Err(v) => return Err(v)
              Ok(ves) =>
                for e in ves {
                  errs.push(e)
                }
            }
          }
          None => ()
        }
      }
      return Ok({
        view: final_view,
        results: state_results,
        patterns: pats,
        raw_patterns: raws,
        errors: errs,
      })
    }
    if seen.contains(sig) {
      return Err(
        bottom_err(
          CycleError,
          "cyclic reference: conditional sources did not stabilize",
        ),
      )
    }
    seen.set(sig, true)
    prev_sig = Some(sig)
    prev_results = state_results
  }
}

///|
fn Evaluator::collect_plan_instance_parts(
  self : Evaluator,
  root_ids : Array[Int32],
) -> Result[
  (
    Array[Int32],
    Map[Int32, Bool],
    Array[ClosedBoundary],
    Array[Array[(String, Int32)]],
  ),
  Value,
] {
  let participants : Array[Int32] = []
  let closed_pids : Map[Int32, Bool] = Map([])
  let boundaries : Array[ClosedBoundary] = []
  let participant_selections : Array[Array[(String, Int32)]] = []
  let stack : Array[(Int32, Array[Int32], Bool, Array[(String, Int32)])] = []
  let rcount = root_ids.length()
  for idx in 0..<rcount {
    let root = root_ids[rcount - 1 - idx]
    stack.push((root, [], false, []))
  }
  while stack.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let item = stack.pop().unwrap()
    let (pid, bnds, uc, sel) = item
    match self.plan_nodes[pid] {
      PStruct(_) => {
        participants.push(pid)
        participant_selections.push(sel.copy())
        if uc {
          closed_pids.set(pid, true)
        }
        for bid in bnds {
          let b = boundaries[bid]
          if !b.pids.contains(pid) {
            b.pids.push(pid)
          }
        }
      }
      PConjunction(ids) => {
        let count = ids.length()
        for idx in 0..<count {
          stack.push((ids[count - 1 - idx], bnds.copy(), uc, sel.copy()))
        }
      }
      PClosed(inner, names) => {
        let bid = boundaries.length()
        let info = match self.plan_closed_boundary_names(inner, names) {
          Err(v) => return Err(v)
          Ok(info) => info
        }
        let (bn, dynamic_flag) = info
        boundaries.push({ names: bn, pids: [], dynamic_choice: dynamic_flag, })
        let next_bnds = bnds.copy()
        next_bnds.push(bid)
        stack.push((inner, next_bnds, true, sel.copy()))
      }
      PShallowClosed(inner, names) => {
        let bid = boundaries.length()
        let info = match self.plan_closed_boundary_names(inner, names) {
          Err(v) => return Err(v)
          Ok(info) => info
        }
        let (bn, dynamic_flag) = info
        boundaries.push({ names: bn, pids: [], dynamic_choice: dynamic_flag, })
        let next_bnds = bnds.copy()
        next_bnds.push(bid)
        stack.push((inner, next_bnds, uc, sel.copy()))
      }
      PBinding(inner, _) => stack.push((inner, bnds.copy(), uc, sel.copy()))
      PSelectedHost(roots, path) => {
        let merged = plan_merge_selection_pairs(sel, path)
        let count = roots.length()
        for idx in 0..<count {
          stack.push((roots[count - 1 - idx], bnds.copy(), uc, merged.copy()))
        }
      }
      PValue(v, _, _) =>
        if plan_value_is_struct(v) {
          participants.push(pid)
          participant_selections.push(sel.copy())
          if uc {
            closed_pids.set(pid, true)
          }
          for bid in bnds {
            let b = boundaries[bid]
            if !b.pids.contains(pid) {
              b.pids.push(pid)
            }
          }
        }
      PProjection(_, _) | PCloseArg(_) =>
        return Err(
          bottom_err(
            InvalidOp,
            "unresolved structural projection before plan instance preparation",
          ),
        )
      PList(_)
      | PListTemplate(_, _, _)
      | PListSources(_)
      | PListClosed(_)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_) => ()
      PChoice(_, _) =>
        return Err(
          bottom_err(
            InvalidOp,
            "choice must be resolved before plan instance preparation",
          ),
        )
    }
  }
  Ok((participants, closed_pids, boundaries, participant_selections))
}

///|
fn Evaluator::collect_closed_rules(
  self : Evaluator,
  participants : Array[Int32],
  boundaries : Array[ClosedBoundary],
  final_view : PlanSourceView,
  final_results : Map[String, SourceResult],
  participant_selections : Array[Array[(String, Int32)]],
) -> Result[Array[AllowedSet], Value] {
  let all_boundaries : Array[ClosedBoundary] = []
  for b in boundaries {
    all_boundaries.push(b)
  }
  let covered : Map[Int32, Bool] = Map([])
  for b in boundaries {
    for pid in b.pids {
      covered.set(pid, true)
    }
  }
  for i, pid in participants {
    if i < final_view.closed_flags.length() &&
      final_view.closed_flags[i] &&
      !covered.contains(pid) {
      match self.plan_nodes[pid] {
        PStruct(node) => {
          all_boundaries.push({
            names: node.regular_fields.copy(),
            pids: [pid],
            dynamic_choice: false,
          })
          covered.set(pid, true)
        }
        _ => ()
      }
    }
  }
  let extra_closed : Map[Int32, Bool] = Map([])
  for spec in final_view.sources {
    match final_results.get(spec.key) {
      Some(r) =>
        if r.closed_any {
          let idx = spec.participant
          if idx >= 0 && idx < participants.length() {
            let pid = participants[idx]
            if !covered.contains(pid) && !extra_closed.contains(pid) {
              match self.plan_nodes[pid] {
                PStruct(node) => {
                  all_boundaries.push({
                    names: node.regular_fields.copy(),
                    pids: [pid],
                    dynamic_choice: false,
                  })
                  covered.set(pid, true)
                  extra_closed.set(pid, true)
                }
                _ => ()
              }
            }
          }
        }
      None => ()
    }
  }
  let rules : Array[AllowedSet] = []
  for boundary in all_boundaries {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let fields : Array[String] = []
    for name in boundary.names {
      if !fields.contains(name) {
        fields.push(name)
      }
    }
    let pats : Array[Value] = []
    let part_indices : Array[Int32] = []
    for i, pid in participants {
      if boundary.pids.contains(pid) && !part_indices.contains(i) {
        part_indices.push(i)
      }
    }
    if boundary.dynamic_choice {
      for idx in part_indices {
        match self.plan_choice_selected_fields.get(idx) {
          Some(names) =>
            for name in names {
              if !fields.contains(name) {
                fields.push(name)
              }
            }
          None => ()
        }
      }
    }
    if !boundary.pids.is_empty() {
      let boundary_sels : Array[Array[(String, Int32)]] = []
      for bpid in boundary.pids {
        let mut found = false
        for i, pid in participants {
          if !found && pid == bpid && i < participant_selections.length() {
            boundary_sels.push(participant_selections[i])
            found = true
          }
        }
        if !found {
          boundary_sels.push([])
        }
      }
      let iso = match
        self.solve_plan_sources(boundary.pids, Map([]), boundary_sels) {
        Err(v) => return Err(v)
        Ok(s) => s
      }
      for spec in iso.view.sources {
        match iso.results.get(spec.key) {
          Some(r) => {
            match spec.kind {
              PlanSourceComp(_, _, _) =>
                for c in r.contributions {
                  if !c.dynamic_key && !fields.contains(c.name) {
                    fields.push(c.name)
                  }
                }
              _ => ()
            }
            for p in r.patterns {
              if !pats.contains(p.key_constraint) {
                pats.push(p.key_constraint)
              }
            }
            for vc in r.value_contributions {
              if vc.field_key.kind == Regular &&
                !fields.contains(vc.field_key.name) {
                fields.push(vc.field_key.name)
              }
            }
            for d in r.embed_sources {
              for m in d.resolved_fields {
                if m.key.kind == Regular && !fields.contains(m.key.name) {
                  fields.push(m.key.name)
                }
              }
            }
          }
          None => ()
        }
      }
    }
    for spec in final_view.sources {
      if part_indices.contains(spec.participant) {
        match final_results.get(spec.key) {
          Some(r) => {
            for c in r.contributions {
              if !fields.contains(c.name) {
                fields.push(c.name)
              }
            }
            for vc in r.value_contributions {
              if vc.field_key.kind == Regular &&
                !fields.contains(vc.field_key.name) {
                fields.push(vc.field_key.name)
              }
            }
            for d in r.embed_sources {
              for m in d.resolved_fields {
                if m.key.kind == Regular && !fields.contains(m.key.name) {
                  fields.push(m.key.name)
                }
              }
            }
          }
          None => ()
        }
      }
    }
    let rule = normalize_allowed_set({
      fields,
      patterns: pats,
      allow_all: false,
    })
    if !rules.contains(rule) {
      rules.push(rule)
    }
  }
  Ok(rules)
}

///|
fn collect_plan_or_branches(
  expr : @syntax.Expr,
  out : Array[(Bool, @syntax.Expr)],
  budget : EvalBudget,
) -> Result[Unit, Value] {
  let stack : Array[@syntax.Expr] = [expr]
  while !stack.is_empty() {
    match budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let cur = stack.pop().unwrap()
    match cur {
      Binary(Or, left, right, _) => {
        stack.push(right)
        stack.push(left)
      }
      Unary(Default, inner, _) => {
        out.push((true, inner))
        match budget.check_branches(out.length()) {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
      }
      _ => {
        // Parenthesized Or is an independent choice layer and must remain a
        // branch expression rather than being flattened into this node.
        out.push((false, cur))
        match budget.check_branches(out.length()) {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::plan_choice_has_explicit_mark(
  self : Evaluator,
  pid : Int32,
) -> Bool {
  let stack : Array[(Int32, Int32)] = [(pid, 0)]
  let seen : Map[Int32, Bool] = Map([])
  let max_depth = self.budget.limits().max_depth
  while !stack.is_empty() {
    let pair = stack.pop().unwrap()
    let (id, depth) = pair
    if depth > max_depth {
      return true
    }
    let cur = self.plan_unwrap_bindings(id)
    if seen.contains(cur) {
      continue
    }
    seen.set(cur, true)
    match self.plan_nodes[cur] {
      PChoice(arms, had) =>
        if had {
          return true
        } else {
          for arm in arms {
            if arm.is_default {
              return true
            }
            stack.push((arm.plan, depth + 1))
          }
        }
      PConjunction(ids) =>
        for cid in ids {
          stack.push((cid, depth + 1))
        }
      PClosed(inner, _) => stack.push((inner, depth + 1))
      _ => ()
    }
  }
  false
}

///|
fn Evaluator::ensure_choice_meta(
  self : Evaluator,
  pid : Int32,
  arms : Array[PlanChoiceArm],
  had_default : Bool,
) -> PlanChoiceMeta {
  match self.plan_choice_meta.get(pid) {
    Some(meta) => meta
    None => {
      let mut any_default = had_default
      for arm in arms {
        if arm.is_default {
          any_default = true
        }
      }
      let decisions : Array[Array[PlanChoiceDecision]] = []
      for arm in arms {
        decisions.push([
          {
            group: 0,
            selected_default: arm.is_default,
            selected_has_mark: self.plan_choice_has_explicit_mark(arm.plan),
          },
        ])
      }
      let meta : PlanChoiceMeta = {
        groups: [{ had_default: any_default, }],
        arm_decisions: decisions,
      }
      self.plan_choice_meta.set(pid, meta)
      meta
    }
  }
}

///|
fn plan_expr_provably_scalar_syntactic(
  scope : Scope,
  expr : @syntax.Expr,
) -> Bool {
  let stack : Array[@syntax.Expr] = [expr]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    match cur {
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
            Expr(e) => stack.push(e)
          }
        }
      BytesInterp(parts, _) =>
        for part in parts {
          match part {
            BytesChunk(_) => ()
            Expr(e) => stack.push(e)
          }
        }
      Ident(name, kind, _) =>
        if kind != Regular || is_bound_in_scope(scope, name, kind) {
          return false
        } else if find_scope_import(scope, name) is Some(_) {
          return false
        } else {
          match lookup_predeclared(name) {
            Some(Top) | None => return false
            Some(_) => ()
          }
        }
      Paren(inner, _) | Unary(_, inner, _) => stack.push(inner)
      Binary(_, left, right, _) => {
        stack.push(left)
        stack.push(right)
      }
      _ => return false
    }
  }
  true
}

///|
fn Evaluator::plan_expr_provably_scalar(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[Bool, Value] {
  let stack : Array[@syntax.Expr] = [expr]
  while stack.length() > 0 {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let cur = stack.pop().unwrap()
    match cur {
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
            Expr(e) => stack.push(e)
          }
        }
      BytesInterp(parts, _) =>
        for part in parts {
          match part {
            BytesChunk(_) => ()
            Expr(e) => stack.push(e)
          }
        }
      Ident(name, kind, _) =>
        if kind != Regular || is_bound_in_scope(scope, name, kind) {
          return Ok(false)
        } else if find_scope_import(scope, name) is Some(_) {
          return Ok(false)
        } else {
          match lookup_predeclared(name) {
            Some(Top) | None => return Ok(false)
            Some(_) => ()
          }
        }
      Paren(inner, _) | Unary(_, inner, _) => stack.push(inner)
      Binary(_, left, right, _) => {
        stack.push(left)
        stack.push(right)
      }
      _ => return Ok(false)
    }
  }
  Ok(true)
}

///|
priv enum PlanSelectorPurpose {
  PlanSelectForProjection
}

///|
#cfg(false)
priv struct PlanChoiceArmOutcome {
  plan : Int32
  is_default : Bool
  outcome : PlanOutcome
}

///|
priv enum SelectorTargetOutcome {
  SelectorTargetSelected(Int32)
  SelectorTargetEquivalent(Array[EffectiveCandidate], Bool)
  SelectorTargetPending
  SelectorTargetFailed(Value)
}

///|
fn Evaluator::flatten_plan_choice_arms(
  self : Evaluator,
  choice_id : Int32,
  out : Array[PlanChoiceArm],
  had_ref : Ref[Bool],
) -> Result[Unit, Value] {
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Unit, Value] = match self.plan_nodes[choice_id] {
    PChoice(arms, node_had) => {
      if node_had {
        had_ref.val = true
      }
      let limit = self.budget.limits().max_disjunction_branches
      let limit64 = limit.to_int64()
      let mut failure : Value? = None
      for arm in arms {
        match self.budget.consume_step() {
          Err(e) => {
            failure = Some(bottom_err(ResourceLimit, e.message()))
            break
          }
          Ok(_) => ()
        }
        let new_len = out.length().to_int64() + 1
        if new_len > limit64 {
          failure = Some(
            bottom_err(
              ResourceLimit,
              LimitError::DisjunctionBranchesExceeded(out.length() + 1, limit).message(),
            ),
          )
          break
        }
        out.push(arm)
      }
      match failure {
        Some(v) => Err(v)
        None => Ok(())
      }
    }
    _ => Ok(())
  }
  self.budget.leave_depth()
  res
}

///|
#cfg(false)
fn Evaluator::eval_choice_arms(
  self : Evaluator,
  arms : Array[PlanChoiceArm],
) -> Result[Array[PlanChoiceArmOutcome], Value] {
  let results : Array[PlanChoiceArmOutcome] = []
  let mut cycle_errs : Array[CueError] = []
  for arm in arms {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let prev_pending = self.plan_pending
    let prev_active = self.plan_active_instance_id
    self.plan_pending = false
    let (outcome, trapped) = self.budget.with_matcher_fatal_trap(fn() {
      self.materialize_plan_outcome(arm.plan)
    })
    let hit_pending = self.plan_pending
    self.plan_pending = prev_pending
    self.plan_active_instance_id = prev_active
    if !trapped.is_empty() {
      let fatal = pick_trapped_fatal(trapped)
      self.budget.record_matcher_fatal(fatal)
      return Err(Bottom(fatal))
    }
    match outcome {
      PlanPending =>
        results.push({
          plan: arm.plan,
          is_default: arm.is_default,
          outcome: PlanPending,
        })
      PlanReady(v, scope) => {
        match v {
          Bottom(errs) if has_resource_limit_error(errs) => return Err(v)
          _ => ()
        }
        if hit_pending {
          results.push({
            plan: arm.plan,
            is_default: arm.is_default,
            outcome: PlanPending,
          })
        } else {
          match v {
            Bottom(errs) =>
              if self.optional_cycle_depth > 0 &&
                self.has_active_def() &&
                has_cycle_error(errs) {
                cycle_errs = merge_errors(cycle_errs, errs)
              }
            _ => ()
          }
          results.push({
            plan: arm.plan,
            is_default: arm.is_default,
            outcome: PlanReady(v, scope),
          })
        }
      }
    }
  }
  if !cycle_errs.is_empty() {
    return Err(Bottom(cycle_errs))
  }
  Ok(results)
}

///|
priv enum PlanPreferenceStatus {
  PlanPrefNeutral
  PlanPrefPreferred
  PlanPrefBlocked
}

///|
priv enum CandidateOrigin {
  CandidateTerm(Int32)
  CandidateHostSelection(Array[Int32], Array[(String, Int32)])
  CandidateOpaque
}

///|
priv struct PlanPreferenceLeaf {
  origin : CandidateOrigin
  value : Value
}

///|
priv enum PlanPreferenceTree {
  PlanPrefLeaf(PlanPreferenceLeaf)
  PlanPrefNode(PlanPreferenceNode)
}

///|
priv struct EffectiveCandidate {
  origin : CandidateOrigin
  value : Value
  status : PlanPreferenceStatus
  decision_path : Array[Int32]
}

///|
priv struct ChoiceTargetGroup {
  indices : Array[Int32]
}

///|
priv struct ChoiceTargetClassification {
  all : Array[ChoiceTargetGroup]
  preferred : Array[ChoiceTargetGroup]
}

///|
priv struct EffectiveChoiceReadyData {
  tree : PlanPreferenceTree
  leaves : Array[EffectiveCandidate]
  had_default : Bool
}

///|
priv enum EffectiveChoiceResult {
  EffectiveChoiceReady(EffectiveChoiceReadyData)
  EffectiveChoiceWaiting
  EffectiveChoiceFailed(Value)
}

///|
priv struct PlanPreferenceArm {
  tree : PlanPreferenceTree
  decisions : Array[PlanChoiceDecision]
}

///|
priv struct PlanPreferenceNode {
  arms : Array[PlanPreferenceArm]
  groups : Array[PlanChoiceGroupInfo]
}

///|
priv enum PlanPreferenceBuild {
  PlanPrefBuildPending
  PlanPrefBuildFailed(Value)
  PlanPrefBuildReady(PlanPreferenceTree)
}

///|
fn combine_plan_preference_status(
  a : PlanPreferenceStatus,
  b : PlanPreferenceStatus,
) -> PlanPreferenceStatus {
  match (a, b) {
    (PlanPrefBlocked, _) | (_, PlanPrefBlocked) => PlanPrefBlocked
    (PlanPrefPreferred, _) | (_, PlanPrefPreferred) => PlanPrefPreferred
    _ => PlanPrefNeutral
  }
}

///|
fn Evaluator::build_plan_preference_tree(
  self : Evaluator,
  pid : Int32,
) -> Result[PlanPreferenceBuild, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = self.build_plan_preference_tree_inner(pid)
  self.budget.leave_depth()
  res
}

///|
fn plan_selection_pairs(
  selection : Map[String, Int32],
) -> Array[(String, Int32)] {
  let keys : Array[String] = []
  for key in selection.keys() {
    keys.push(key)
  }
  keys.sort()
  let out : Array[(String, Int32)] = []
  for key in keys {
    match selection.get(key) {
      Some(ordinal) => out.push((key, ordinal))
      None => ()
    }
  }
  out
}

///|
fn plan_preference_tree_had_default(tree : PlanPreferenceTree) -> Bool {
  match tree {
    PlanPrefLeaf(_) => false
    PlanPrefNode(node) => {
      for g in node.groups {
        if g.had_default {
          return true
        }
      }
      for arm in node.arms {
        if plan_preference_tree_had_default(arm.tree) {
          return true
        }
      }
      false
    }
  }
}

///|
/// Rewrites the unique leaf of a single-leaf preference tree with the complete
/// host value produced by finalization (which may carry default-elimination
/// history), preserving the leaf origin and all decision nodes.
fn plan_preference_tree_rewrite_single_leaf(
  tree : PlanPreferenceTree,
  value : Value,
) -> PlanPreferenceTree? {
  match tree {
    PlanPrefLeaf(leaf) => Some(PlanPrefLeaf({ origin: leaf.origin, value, }))
    PlanPrefNode(node) =>
      if node.arms.length() == 1 {
        let arm = node.arms[0]
        match plan_preference_tree_rewrite_single_leaf(arm.tree, value) {
          Some(child) =>
            Some(
              PlanPrefNode({
                arms: [{ tree: child, decisions: arm.decisions.copy(), }],
                groups: node.groups.copy(),
              }),
            )
          None => None
        }
      } else {
        None
      }
  }
}

///|
fn Evaluator::build_plan_preference_tree_inner(
  self : Evaluator,
  pid : Int32,
) -> Result[PlanPreferenceBuild, Value] {
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PChoice(arms, had_default) => {
      let meta = self.ensure_choice_meta(cur, arms, had_default)
      let pref_arms : Array[PlanPreferenceArm] = []
      let dead_errs : Array[CueError] = []
      let mut cycle_errs : Array[CueError] = []
      let mut pending = false
      for i, arm in arms {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let decisions = if i < meta.arm_decisions.length() {
          meta.arm_decisions[i]
        } else {
          []
        }
        let arm_unwrapped = self.plan_unwrap_bindings(arm.plan)
        let is_choice = match self.plan_nodes[arm_unwrapped] {
          PChoice(_, _) => true
          _ => false
        }
        if is_choice {
          let prev_pending = self.plan_pending
          let prev_active = self.plan_active_instance_id
          self.plan_pending = false
          let (res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
            self.build_plan_preference_tree(arm_unwrapped)
          })
          let hit_pending = self.plan_pending
          self.plan_pending = prev_pending
          self.plan_active_instance_id = prev_active
          if !trapped.is_empty() {
            let fatal = pick_trapped_fatal(trapped)
            self.budget.record_matcher_fatal(fatal)
            return Err(Bottom(fatal))
          }
          match res {
            Err(v) => return Err(v)
            Ok(build) =>
              match build {
                PlanPrefBuildPending => pending = true
                PlanPrefBuildFailed(v) =>
                  match v {
                    Bottom(errs) =>
                      if has_resource_limit_error(errs) {
                        return Err(v)
                      } else if self.optional_cycle_depth > 0 &&
                        self.has_active_def() &&
                        has_cycle_error(errs) {
                        cycle_errs = merge_errors(cycle_errs, errs)
                      } else {
                        for err in normalize_bottom_errors(errs) {
                          dead_errs.push(err)
                        }
                      }
                    _ =>
                      dead_errs.push(
                        CueError::new(InvalidOp, "failed choice arm"),
                      )
                  }
                PlanPrefBuildReady(tree) =>
                  if hit_pending {
                    pending = true
                  } else {
                    pref_arms.push({ tree, decisions, })
                  }
              }
          }
        } else {
          let prev_pending = self.plan_pending
          let prev_active = self.plan_active_instance_id
          self.plan_pending = false
          let (eval_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
            self.materialize_candidate_result(arm.plan)
          })
          let hit_pending = self.plan_pending
          self.plan_pending = prev_pending
          self.plan_active_instance_id = prev_active
          if !trapped.is_empty() {
            let fatal = pick_trapped_fatal(trapped)
            self.budget.record_matcher_fatal(fatal)
            return Err(Bottom(fatal))
          }
          match eval_res.outcome {
            PlanPending => pending = true
            PlanReady(v, _) =>
              match v {
                Bottom(errs) =>
                  if has_resource_limit_error(errs) {
                    return Err(v)
                  } else if hit_pending {
                    pending = true
                  } else if self.optional_cycle_depth > 0 &&
                    self.has_active_def() &&
                    has_cycle_error(errs) {
                    cycle_errs = merge_errors(cycle_errs, errs)
                  } else {
                    for err in normalize_bottom_errors(errs) {
                      dead_errs.push(err)
                    }
                  }
                _ =>
                  if hit_pending {
                    pending = true
                  } else {
                    let tree = match eval_res.own_fork_tree {
                      Some(child_tree) => child_tree
                      None =>
                        PlanPrefLeaf({
                          origin: CandidateTerm(arm.plan),
                          value: v,
                        })
                    }
                    pref_arms.push({ tree, decisions, })
                  }
              }
          }
        }
      }
      if !cycle_errs.is_empty() {
        return Err(Bottom(cycle_errs))
      }
      if pending {
        return Ok(PlanPrefBuildPending)
      }
      if pref_arms.is_empty() {
        if dead_errs.is_empty() {
          return Ok(
            PlanPrefBuildFailed(bottom_err(ValueConflict, "empty disjunction")),
          )
        }
        return Ok(PlanPrefBuildFailed(Bottom(dedup_sorted_errors(dead_errs))))
      }
      let mut had = had_default
      for g in meta.groups {
        if g.had_default {
          had = true
        }
      }
      let _ = had
      Ok(
        PlanPrefBuildReady(
          PlanPrefNode({ arms: pref_arms, groups: meta.groups, }),
        ),
      )
    }
    _ => {
      let prev_pending = self.plan_pending
      let prev_active = self.plan_active_instance_id
      self.plan_pending = false
      let (eval_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
        self.materialize_candidate_result(pid)
      })
      let hit_pending = self.plan_pending
      self.plan_pending = prev_pending
      self.plan_active_instance_id = prev_active
      if !trapped.is_empty() {
        let fatal = pick_trapped_fatal(trapped)
        self.budget.record_matcher_fatal(fatal)
        return Err(Bottom(fatal))
      }
      match eval_res.outcome {
        PlanPending => Ok(PlanPrefBuildPending)
        PlanReady(v, _) =>
          match v {
            Bottom(_) => Ok(PlanPrefBuildFailed(v))
            _ =>
              if hit_pending {
                Ok(PlanPrefBuildPending)
              } else {
                let tree = match eval_res.own_fork_tree {
                  Some(child_tree) => child_tree
                  None =>
                    PlanPrefLeaf({ origin: CandidateTerm(pid), value: v, })
                }
                Ok(PlanPrefBuildReady(tree))
              }
          }
      }
    }
  }
}

///|
fn Evaluator::resolve_plan_preference_leaves(
  self : Evaluator,
  tree : PlanPreferenceTree,
  depth : Int32,
  path : Array[Int32],
) -> Result[Array[EffectiveCandidate], Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match tree {
    PlanPrefLeaf(leaf) =>
      Ok([
        {
          origin: leaf.origin,
          value: leaf.value,
          status: PlanPrefNeutral,
          decision_path: path.copy(),
        },
      ])
    PlanPrefNode(node) => {
      let groups = node.groups
      let alive : Array[Bool] = Array::make(groups.length(), false)
      for arm in node.arms {
        for d in arm.decisions {
          if d.group >= 0 &&
            d.group < groups.length() &&
            groups[d.group].had_default &&
            d.selected_default {
            alive[d.group] = true
          }
        }
      }
      let out : Array[EffectiveCandidate] = []
      for i, arm in node.arms {
        let mut status = PlanPrefNeutral
        for d in arm.decisions {
          if d.group >= 0 && d.group < groups.length() {
            let g = groups[d.group]
            let st = if !g.had_default {
              PlanPrefNeutral
            } else if d.selected_default {
              PlanPrefPreferred
            } else if !alive[d.group] {
              if d.selected_has_mark {
                PlanPrefBlocked
              } else {
                PlanPrefNeutral
              }
            } else {
              PlanPrefBlocked
            }
            status = combine_plan_preference_status(status, st)
          }
        }
        let child_path = path.copy()
        child_path.push(i)
        let child = match
          self.resolve_plan_preference_leaves(arm.tree, depth + 1, child_path) {
          Err(v) => return Err(v)
          Ok(ls) => ls
        }
        for candidate in child {
          out.push({
            origin: candidate.origin,
            value: candidate.value,
            status: combine_plan_preference_status(status, candidate.status),
            decision_path: candidate.decision_path,
          })
        }
      }
      Ok(out)
    }
  }
}

///|
fn Evaluator::classify_choice_target(
  self : Evaluator,
  ready : EffectiveChoiceReadyData,
) -> Result[ChoiceTargetClassification, Value] {
  let all : Array[ChoiceTargetGroup] = []
  let all_map : Map[String, Int32] = Map([])
  let preferred : Array[ChoiceTargetGroup] = []
  let pref_map : Map[String, Int32] = Map([])
  for i, candidate in ready.leaves {
    let key = match value_sort_key_checked(candidate.value, self.budget) {
      Ok(k) => k
      Err(e) => return Err(Bottom([e]))
    }
    match all_map.get(key) {
      Some(gi) => all[gi].indices.push(i)
      None => {
        all_map.set(key, all.length())
        all.push({ indices: [i], })
      }
    }
    if candidate.status is PlanPrefPreferred {
      match pref_map.get(key) {
        Some(gi) => preferred[gi].indices.push(i)
        None => {
          pref_map.set(key, preferred.length())
          preferred.push({ indices: [i], })
        }
      }
    }
  }
  Ok({ all, preferred, })
}

///|
fn Evaluator::resolve_effective_candidates(
  self : Evaluator,
  pid : Int32,
) -> EffectiveChoiceResult {
  match self.build_plan_preference_tree(pid) {
    Err(v) => EffectiveChoiceFailed(v)
    Ok(build) =>
      match build {
        PlanPrefBuildPending => EffectiveChoiceWaiting
        PlanPrefBuildFailed(v) => EffectiveChoiceFailed(v)
        PlanPrefBuildReady(tree) => {
          let leaves = match self.resolve_plan_preference_leaves(tree, 0, []) {
            Err(v) => return EffectiveChoiceFailed(v)
            Ok(ls) => ls
          }
          let mut had_default = plan_preference_tree_had_default(tree)
          match self.plan_nodes[self.plan_unwrap_bindings(pid)] {
            PChoice(_, had) => if had { had_default = true }
            _ => ()
          }
          EffectiveChoiceReady({ tree, leaves, had_default, })
        }
      }
  }
}

///|
fn clear_disjunction_defaults_in_value(v : Value) -> Value {
  match v {
    Disjunction(d) => {
      let items : Array[Disjunct] = []
      for item in d.items {
        items.push({
          value: clear_disjunction_defaults_in_value(item.value),
          is_default: false,
        })
      }
      Disjunction(DisjunctionValue::new(items, default_eliminated=true))
    }
    _ => v
  }
}

///|
fn Evaluator::materialize_plan_choice_node(
  self : Evaluator,
  pid : Int32,
  arms : Array[PlanChoiceArm],
  had_default : Bool,
) -> PlanOutcome {
  let _ = (arms, had_default)
  match self.resolve_effective_candidates(pid) {
    EffectiveChoiceWaiting => PlanPending
    EffectiveChoiceFailed(v) => PlanReady(v, self.new_scope(None))
    EffectiveChoiceReady(ready) =>
      PlanReady(
        self.finalize_plan_preference_leaves(ready.leaves, ready.had_default),
        self.new_scope(None),
      )
  }
}

///|
fn Evaluator::plan_from_preference_tree(
  self : Evaluator,
  tree : PlanPreferenceTree,
) -> Result[Int32, Value] {
  match tree {
    PlanPrefLeaf(leaf) => self.candidate_origin_plan(leaf.origin)
    PlanPrefNode(node) => {
      let arms : Array[PlanChoiceArm] = []
      let arm_decisions : Array[Array[PlanChoiceDecision]] = []
      let mut node_had_default = false
      for g in node.groups {
        if g.had_default {
          node_had_default = true
        }
      }
      for arm in node.arms {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let arm_pid = match self.plan_from_preference_tree(arm.tree) {
          Err(v) => return Err(v)
          Ok(pid) => pid
        }
        let mut any_had = false
        let mut all_selected_default = true
        for d in arm.decisions {
          if d.group >= 0 &&
            d.group < node.groups.length() &&
            node.groups[d.group].had_default {
            any_had = true
            if !d.selected_default {
              all_selected_default = false
            }
          }
        }
        arms.push({
          plan: arm_pid,
          is_default: any_had && all_selected_default,
        })
        arm_decisions.push(arm.decisions.copy())
      }
      if arms.is_empty() {
        return Err(bottom_err(ValueConflict, "empty disjunction"))
      }
      let pid = match self.alloc_plan(PChoice(arms, node_had_default)) {
        Err(v) => return Err(v)
        Ok(id) => id
      }
      self.plan_choice_meta.set(pid, {
        groups: node.groups.copy(),
        arm_decisions,
      })
      Ok(pid)
    }
  }
}

///|
fn Evaluator::candidate_origin_plan(
  self : Evaluator,
  origin : CandidateOrigin,
) -> Result[Int32, Value] {
  match origin {
    CandidateTerm(pid) => Ok(pid)
    CandidateHostSelection(root_ids, selected_path) =>
      self.selected_host_plan(root_ids, selected_path)
    CandidateOpaque =>
      Err(bottom_err(InvalidOp, "choice candidate has no plan source"))
  }
}

///|
fn Evaluator::resolve_selector_target(
  self : Evaluator,
  pid : Int32,
  purpose : PlanSelectorPurpose,
) -> SelectorTargetOutcome {
  match purpose {
    PlanSelectForProjection => ()
  }
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PChoice(_, _) =>
      match self.resolve_effective_candidates(cur) {
        EffectiveChoiceWaiting => SelectorTargetPending
        EffectiveChoiceFailed(v) => SelectorTargetFailed(v)
        EffectiveChoiceReady(ready) => {
          let classification = match self.classify_choice_target(ready) {
            Err(v) => return SelectorTargetFailed(v)
            Ok(c) => c
          }
          let groups = if !classification.preferred.is_empty() {
            classification.preferred
          } else {
            classification.all
          }
          if groups.length() != 1 {
            return SelectorTargetFailed(
              bottom_err(Incomplete, "unresolved disjunction"),
            )
          }
          let indices = groups[0].indices
          if indices.length() == 0 {
            return SelectorTargetFailed(
              bottom_err(ValueConflict, "empty disjunction"),
            )
          }
          if indices.length() == 1 {
            let candidate = ready.leaves[indices[0]]
            return match candidate.origin {
              CandidateTerm(origin_pid) => SelectorTargetSelected(origin_pid)
              _ =>
                match self.candidate_origin_plan(candidate.origin) {
                  Ok(origin_pid) => SelectorTargetSelected(origin_pid)
                  Err(v) => SelectorTargetFailed(v)
                }
            }
          }
          let candidates : Array[EffectiveCandidate] = []
          for idx in indices {
            candidates.push(ready.leaves[idx])
          }
          SelectorTargetEquivalent(candidates, ready.had_default)
        }
      }
    _ => SelectorTargetSelected(pid)
  }
}

///|
priv enum DemandCloseOutcome {
  DemandCloseReady(Int32)
  DemandCloseWaiting
  DemandCloseFailed(Value)
}

///|
fn Evaluator::validate_close_selected(self : Evaluator, val : Value) -> Value {
  let _ = self
  match val {
    Bottom(_) => val
    Struct(_) => val
    Top => bottom_err(Incomplete, "struct argument must be concrete")
    Disjunction(_) => bottom_err(Incomplete, "unresolved disjunction")
    _ =>
      bottom_err(
        InvalidArg,
        "cannot use value (type \{value_kind_name(val)}) as struct in argument 1 to close",
      )
  }
}

///|
fn Evaluator::close_value_shallow(self : Evaluator, val : Value) -> Value {
  match val {
    Struct(s) => {
      let fields : Array[StructField] = []
      for f in s.fields {
        fields.push(f)
      }
      let patterns : Array[PatternConstraint] = []
      for p in s.patterns {
        patterns.push(p)
      }
      let rules = s.closed_rules.copy()
      if !s.allow_ellipsis {
        rules.push(s.allowed_set_from_literal())
      }
      let dedup_pats = match
        dedup_patterns_preserving_deferred(patterns, self.budget) {
        Ok(ps) => ps
        Err(rl) => return Bottom([rl])
      }
      Struct(
        StructValue::normalized(
          fields,
          dedup_pats,
          rules,
          s.allow_ellipsis,
          deferred_ids=s.deferred_ids,
        ),
      )
    }
    _ => val
  }
}

///|
fn Evaluator::close_argument_value(self : Evaluator, val : Value) -> Value {
  match val {
    Bottom(_) => val
    Struct(_) => self.close_value_shallow(val)
    Disjunction(_) => self.close_disjunction_argument_value(val)
    _ => self.validate_close_selected(val)
  }
}

///|
fn Evaluator::close_disjunction_argument_value(
  self : Evaluator,
  val : Value,
) -> Value {
  match val {
    Disjunction(d) => {
      let defaults : Array[Disjunct] = []
      let live : Array[Disjunct] = []
      for item in d.items {
        if !item.value.is_bottom() {
          if item.is_default {
            defaults.push(item)
          } else {
            live.push(item)
          }
        }
      }
      let candidates = if !defaults.is_empty() { defaults } else { live }
      if candidates.is_empty() {
        return bottom_err(ValueConflict, "empty disjunction")
      }
      let key_to_idx : Map[String, Int32] = Map([])
      let chosen : Array[Value] = []
      for item in candidates {
        let key = match value_sort_key_checked(item.value, self.budget) {
          Ok(k) => k
          Err(lim) => return Bottom([lim])
        }
        match key_to_idx.get(key) {
          Some(idx) =>
            match
              merge_deferred_value_pair(chosen[idx], item.value, self.budget) {
              Ok(merged) => chosen[idx] = merged
              Err(e) => return Bottom([e])
            }
          None => {
            key_to_idx.set(key, chosen.length())
            chosen.push(item.value)
          }
        }
      }
      if chosen.length() != 1 {
        return bottom_err(Incomplete, "unresolved disjunction")
      }
      let selected = chosen[0]
      let valid = self.validate_close_selected(selected)
      match valid {
        Bottom(_) => valid
        Struct(_) =>
          if !defaults.is_empty() {
            valid
          } else {
            self.close_value_shallow(valid)
          }
        _ => valid
      }
    }
    _ => val
  }
}

///|
fn plan_value_regular_field_names(v : Value) -> Array[String] {
  let names : Array[String] = []
  match v {
    Struct(sv) =>
      for f in sv.fields {
        if f.kind == Regular && !names.contains(f.name) {
          names.push(f.name)
        }
      }
    _ => ()
  }
  names
}

///|
priv enum CloseOriginOutcome {
  CloseOriginWaiting
  CloseOriginFailed(Value)
  CloseOriginReady(Int32)
}

///|
priv enum CloseTreeOutcome {
  CloseTreeWaiting
  CloseTreeFailed(Value)
  CloseTreeReady(PlanPreferenceTree)
}

///|
fn Evaluator::close_resolved_plan_shallow(
  self : Evaluator,
  plan_pid : Int32,
  leaf_value : Value,
) -> CloseOriginOutcome {
  let cur = self.plan_unwrap_bindings(plan_pid)
  match self.plan_nodes[cur] {
    PChoice(_, _) =>
      match self.resolve_effective_candidates(cur) {
        EffectiveChoiceWaiting => CloseOriginWaiting
        EffectiveChoiceFailed(v) => CloseOriginFailed(v)
        EffectiveChoiceReady(ready) =>
          match self.close_preference_tree(ready.tree, 0) {
            CloseTreeWaiting => CloseOriginWaiting
            CloseTreeFailed(v) => CloseOriginFailed(v)
            CloseTreeReady(closed_tree) =>
              match self.plan_from_preference_tree(closed_tree) {
                Err(v) => CloseOriginFailed(v)
                Ok(pid) => CloseOriginReady(pid)
              }
          }
      }
    PSelectedHost(_, _)
    | PStruct(_)
    | PConjunction(_)
    | PClosed(_, _)
    | PShallowClosed(_, _)
    | PValue(Struct(_), _, _) => {
      let names = match self.plan_regular_names(cur) {
        Err(v) => return CloseOriginFailed(v)
        Ok(ns) => ns
      }
      for name in plan_value_regular_field_names(leaf_value) {
        if !names.contains(name) {
          names.push(name)
        }
      }
      match self.alloc_plan(PShallowClosed(cur, names)) {
        Err(v) => CloseOriginFailed(v)
        Ok(pid) => CloseOriginReady(pid)
      }
    }
    PProjection(_, _) | PCloseArg(_) =>
      CloseOriginFailed(
        bottom_err(InvalidOp, "unresolved structural origin before close"),
      )
    _ =>
      CloseOriginFailed(
        bottom_err(Incomplete, "struct argument must be concrete"),
      )
  }
}

///|
fn Evaluator::close_origin_plan(
  self : Evaluator,
  origin : CandidateOrigin,
  leaf_value : Value,
) -> CloseOriginOutcome {
  match self.resolve_structural_origin(origin) {
    StructuralOriginWaiting => CloseOriginWaiting
    StructuralOriginFailed(v) => CloseOriginFailed(v)
    StructuralOriginReady(pid) =>
      self.close_resolved_plan_shallow(pid, leaf_value)
  }
}

///|
fn Evaluator::close_preference_tree(
  self : Evaluator,
  tree : PlanPreferenceTree,
  depth : Int32,
) -> CloseTreeOutcome {
  match self.budget.consume_step() {
    Err(e) => return CloseTreeFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return CloseTreeFailed(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match tree {
    PlanPrefLeaf(leaf) =>
      match self.close_origin_plan(leaf.origin, leaf.value) {
        CloseOriginWaiting => CloseTreeWaiting
        CloseOriginFailed(v) => CloseTreeFailed(v)
        CloseOriginReady(closed) =>
          CloseTreeReady(
            PlanPrefLeaf({ origin: CandidateTerm(closed), value: leaf.value, }),
          )
      }
    PlanPrefNode(node) => {
      let arms : Array[PlanPreferenceArm] = []
      for arm in node.arms {
        match self.close_preference_tree(arm.tree, depth + 1) {
          CloseTreeWaiting => return CloseTreeWaiting
          CloseTreeFailed(v) => return CloseTreeFailed(v)
          CloseTreeReady(child) =>
            arms.push({ tree: child, decisions: arm.decisions.copy(), })
        }
      }
      CloseTreeReady(PlanPrefNode({ arms, groups: node.groups.copy(), }))
    }
  }
}

///|
fn Evaluator::demand_close_value_plan(
  self : Evaluator,
  arg_plan : Int32,
) -> DemandCloseOutcome {
  match self.materialize_plan_outcome(arg_plan) {
    PlanPending => DemandCloseWaiting
    PlanReady(v, _) =>
      match v {
        Bottom(_) => DemandCloseFailed(v)
        _ => {
          let closed = self.close_argument_value(v)
          match closed {
            Bottom(_) => DemandCloseFailed(closed)
            _ =>
              match
                self.alloc_plan(
                  PValue(closed, FieldValueDerived, self.current_pkg_id),
                ) {
                Err(v) => DemandCloseFailed(v)
                Ok(pid) => DemandCloseReady(pid)
              }
          }
        }
      }
  }
}

///|
fn Evaluator::demand_close_term(
  self : Evaluator,
  arg_plan : Int32,
) -> DemandCloseOutcome {
  match self.budget.consume_step() {
    Err(e) => return DemandCloseFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let cur = self.plan_unwrap_bindings(arg_plan)
  match self.plan_nodes[cur] {
    PCloseArg(inner) =>
      if inner == arg_plan || inner == cur {
        DemandCloseFailed(
          bottom_err(InvalidOp, "cyclic close argument boundary"),
        )
      } else {
        self.demand_close_term(inner)
      }
    PProjection(_, _)
    | PChoice(_, _)
    | PSelectedHost(_, _)
    | PStruct(_)
    | PConjunction(_)
    | PClosed(_, _)
    | PShallowClosed(_, _)
    | PValue(Struct(_), _, _) =>
      match self.resolve_structural_target(arg_plan, StructuralTargetForClose) {
        StructuralTargetWaiting => DemandCloseWaiting
        StructuralTargetFailed(v) => DemandCloseFailed(v)
        StructuralTargetReady(data) => {
          let classification = data.classification
          if classification.all.length() == 0 || data.leaves.is_empty() {
            return DemandCloseFailed(
              bottom_err(ValueConflict, "empty disjunction"),
            )
          }
          if classification.all.length() == 1 {
            if !data.structural_single {
              match data.leaves[0].value {
                Struct(_) => ()
                _ =>
                  return DemandCloseFailed(
                    self.validate_close_selected(data.leaves[0].value),
                  )
              }
            }
            match self.close_preference_tree(data.tree, 0) {
              CloseTreeWaiting => DemandCloseWaiting
              CloseTreeFailed(v) => DemandCloseFailed(v)
              CloseTreeReady(closed_tree) =>
                match self.plan_from_preference_tree(closed_tree) {
                  Err(v) => DemandCloseFailed(v)
                  Ok(pid) => DemandCloseReady(pid)
                }
            }
          } else if classification.preferred.length() == 1 {
            let group = classification.preferred[0]
            let mut selected : Value? = None
            for idx in group.indices {
              let value = data.leaves[idx].value
              match selected {
                None => selected = Some(value)
                Some(prev) =>
                  match merge_deferred_value_pair(prev, value, self.budget) {
                    Ok(merged) => selected = Some(merged)
                    Err(e) => return DemandCloseFailed(Bottom([e]))
                  }
              }
            }
            match selected {
              None =>
                DemandCloseFailed(
                  bottom_err(Incomplete, "unresolved disjunction"),
                )
              Some(value) => {
                let valid = self.validate_close_selected(value)
                match valid {
                  Bottom(_) => DemandCloseFailed(valid)
                  Struct(_) =>
                    match
                      self.alloc_plan(
                        PValue(valid, FieldValueDerived, self.current_pkg_id),
                      ) {
                      Err(v) => DemandCloseFailed(v)
                      Ok(pid) => DemandCloseReady(pid)
                    }
                  _ => DemandCloseFailed(valid)
                }
              }
            }
          } else {
            DemandCloseFailed(bottom_err(Incomplete, "unresolved disjunction"))
          }
        }
      }
    _ => self.demand_close_value_plan(arg_plan)
  }
}

///|
fn Evaluator::close_failure_plan(
  self : Evaluator,
  failure : Value,
) -> Result[Int32, Value] {
  match failure {
    Bottom(errs) =>
      if has_resource_limit_error(errs) {
        Err(failure)
      } else {
        self.alloc_plan(PConflict(dedup_sorted_errors(errs)))
      }
    _ =>
      self.alloc_plan(
        PConflict([CueError::new(InvalidOp, "close argument failed")]),
      )
  }
}

///|
fn Evaluator::close_planned_argument(
  self : Evaluator,
  pid : Int32,
) -> Result[Int32, Value] {
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PCloseArg(_) => Ok(pid)
    _ => self.alloc_plan(PCloseArg(pid))
  }
}

///|
fn Evaluator::plan_builtin_close(
  self : Evaluator,
  scope : Scope,
  arg : @syntax.Expr,
  span : @syntax.Span,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[Int32, Value] {
  let _ = span
  let pid = match self.plan_term_for_expr_inner(scope, arg, visited, cache) {
    Err(v) => return Err(v)
    Ok(Some(id)) => id
    Ok(None) =>
      match self.alloc_plan(PExpr(scope, arg)) {
        Err(v) => return Err(v)
        Ok(id) => id
      }
  }
  self.close_planned_argument(pid)
}

///|
fn Evaluator::materialize_close_argument_plan(
  self : Evaluator,
  arg_plan : Int32,
) -> PlanOutcome {
  match self.demand_close_term(arg_plan) {
    DemandCloseWaiting => PlanPending
    DemandCloseFailed(v) => PlanReady(v, self.new_scope(None))
    DemandCloseReady(pid) => self.materialize_plan_outcome(pid)
  }
}

///|
fn Evaluator::finalize_plan_preference_leaves(
  self : Evaluator,
  leaves : Array[EffectiveCandidate],
  had_default : Bool,
) -> Value {
  let preferred_keys : Map[String, Bool] = Map([])
  let pref_indices : Array[Int32] = []
  for i, candidate in leaves {
    if candidate.status is PlanPrefPreferred {
      let key = match value_sort_key_checked(candidate.value, self.budget) {
        Ok(k) => k
        Err(lim) => return Bottom([lim])
      }
      if !preferred_keys.contains(key) {
        preferred_keys.set(key, true)
      }
      pref_indices.push(i)
    }
  }
  let prefer_count = preferred_keys.length()
  let items : Array[Disjunct] = []
  if prefer_count == 1 {
    for candidate in leaves {
      let value = if candidate.status is PlanPrefBlocked {
        clear_disjunction_defaults_in_value(candidate.value)
      } else {
        candidate.value
      }
      items.push({ value, is_default: candidate.status is PlanPrefPreferred, })
    }
    make_disjunction_with_flag(items, true, self.budget)
  } else if prefer_count > 1 {
    for idx in pref_indices {
      let candidate = leaves[idx]
      items.push({ value: candidate.value, is_default: false, })
    }
    make_disjunction_with_flag(items, true, self.budget)
  } else {
    for candidate in leaves {
      items.push({ value: candidate.value, is_default: false, })
    }
    make_disjunction_with_flag(items, had_default, self.budget)
  }
}

///|
fn Evaluator::resolve_choice_source_plan(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  let planned = match self.plan_term_for_expr_inner(scope, expr, [], cache) {
    Err(v) => return Err(v)
    Ok(opt) => opt
  }
  match planned {
    None => Ok(None)
    Some(pid) => {
      let cur = self.plan_unwrap_bindings(pid)
      match self.plan_nodes[cur] {
        PChoice(_, _) => Ok(Some(cur))
        PProjection(target, path) =>
          match self.resolve_projection(target, path) {
            ProjectionTerms(pid2) => {
              let cur2 = self.plan_unwrap_bindings(pid2)
              match self.plan_nodes[cur2] {
                PChoice(_, _) => Ok(Some(cur2))
                _ => Ok(None)
              }
            }
            ProjectionSlot(prep, si) =>
              match self.projection_slot_term(prep, si) {
                ProjectionTerms(pid2) => {
                  let cur2 = self.plan_unwrap_bindings(pid2)
                  match self.plan_nodes[cur2] {
                    PChoice(_, _) => Ok(Some(cur2))
                    _ => Ok(None)
                  }
                }
                _ => Ok(None)
              }
            _ => Ok(None)
          }
        _ => Ok(None)
      }
    }
  }
}

///|
fn Evaluator::select_or_request_embed_choice(
  self : Evaluator,
  key : String,
  choice_pid : Int32,
) -> Result[Int32?, Value] {
  let cur = self.plan_unwrap_bindings(choice_pid)
  match self.plan_nodes[cur] {
    PChoice(arms, _) => {
      if arms.is_empty() {
        return Err(bottom_err(ValueConflict, "empty disjunction"))
      }
      match self.plan_choice_selection.get(key) {
        Some(ordinal) =>
          if ordinal < 0 || ordinal >= arms.length() {
            Err(bottom_err(InvalidOp, "choice selection ordinal out of range"))
          } else {
            let arm = arms[ordinal].plan
            let arm_u = self.plan_unwrap_bindings(arm)
            match self.plan_nodes[arm_u] {
              PChoice(_, _) =>
                self.select_or_request_embed_choice(key + "/c", arm_u)
              _ => Ok(Some(arm))
            }
          }
        None => {
          if self.plan_choice_request is None {
            self.plan_choice_request = Some({ key, plan: cur, })
          }
          Err(bottom_err(InvalidOp, PLAN_CHOICE_REQUEST_MARK))
        }
      }
    }
    _ => Ok(Some(choice_pid))
  }
}

///|
fn Evaluator::expand_plan_term_embed_active(
  self : Evaluator,
  act : PlanEmbedActiveState,
  term : Int32,
  scope : Scope,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
  parent_mode : PlanBodyParent,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let t = self.plan_unwrap_bindings(term)
  match self.plan_nodes[t] {
    PStruct(node) => {
      let parent = match node.parent_scope {
        Some(sc) => sc
        None => scope
      }
      self.expand_plan_source_struct_scope(
        PlanEmbedActive(act),
        Some(parent),
        node.decls,
        node.owner_pkg_id,
        under_closed,
        plan_encoded_key([path_prefix, "s"]),
        parent_mode,
      )
    }
    PConjunction(ids) => {
      let mut closed_any = false
      for i, id in ids {
        match
          self.expand_plan_term_embed_active(
            act,
            id,
            scope,
            owner_pkg_id,
            under_closed,
            plan_encoded_key([path_prefix, "c", i.to_string()]),
            parent_mode,
          ) {
          Err(v) => return Err(v)
          Ok(flag) => if flag { closed_any = true }
        }
      }
      Ok(closed_any)
    }
    PClosed(inner, names) => {
      register_plan_active_close_rule(
        act,
        names.copy(),
        [],
        plan_encoded_key([path_prefix, "cl"]),
      )
      self.expand_plan_term_embed_active(
        act,
        inner,
        scope,
        owner_pkg_id,
        true,
        plan_encoded_key([path_prefix, "in"]),
        parent_mode,
      )
    }
    PShallowClosed(inner, names) => {
      let pat_start = act.out_patterns.length()
      match
        self.expand_plan_term_embed_active(
          act,
          inner,
          scope,
          owner_pkg_id,
          under_closed,
          plan_encoded_key([path_prefix, "in"]),
          parent_mode,
        ) {
        Err(v) => Err(v)
        Ok(flag) => {
          let pats : Array[Value] = []
          for i in pat_start..<act.out_patterns.length() {
            pats.push(act.out_patterns[i].key_constraint)
          }
          register_plan_active_close_rule(
            act,
            names.copy(),
            pats,
            plan_encoded_key([path_prefix, "scl"]),
          )
          Ok(flag)
        }
      }
    }
    PProjection(target, path) =>
      match self.resolve_projection(target, path) {
        ProjectionTerms(pid) =>
          self.expand_plan_term_embed_active(
            act,
            pid,
            scope,
            owner_pkg_id,
            under_closed,
            plan_encoded_key([path_prefix, "p"]),
            parent_mode,
          )
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) =>
              self.expand_plan_term_embed_active(
                act,
                pid,
                scope,
                owner_pkg_id,
                under_closed,
                plan_encoded_key([path_prefix, "ps"]),
                parent_mode,
              )
            ProjectionPending => {
              act.closed.pending = true
              Ok(true)
            }
            ProjectionFailed(v) =>
              if plan_embed_value_is_resource_error(v) {
                Err(v)
              } else {
                match v {
                  Bottom(errs) => {
                    for e in errs {
                      act.out_errors.push(e)
                    }
                    Ok(true)
                  }
                  _ => {
                    act.out_errors.push(
                      CueError::new(InvalidOp, "projection failed"),
                    )
                    Ok(true)
                  }
                }
              }
            ProjectionAbsent => {
              act.out_errors.push(
                CueError::new(UndefinedRef, "projected field not found"),
              )
              Ok(true)
            }
            ProjectionUnsupported | ProjectionSlot(_, _) => Ok(false)
          }
        ProjectionPending => {
          act.closed.pending = true
          Ok(true)
        }
        ProjectionFailed(v) =>
          if plan_embed_value_is_resource_error(v) {
            Err(v)
          } else {
            match v {
              Bottom(errs) => {
                for e in errs {
                  act.out_errors.push(e)
                }
                Ok(true)
              }
              _ => {
                act.out_errors.push(
                  CueError::new(InvalidOp, "projection failed"),
                )
                Ok(true)
              }
            }
          }
        ProjectionAbsent => {
          act.out_errors.push(
            CueError::new(UndefinedRef, "projected field not found"),
          )
          Ok(true)
        }
        ProjectionUnsupported => Ok(false)
      }
    PValue(v, origin, owner_pkg) =>
      match v {
        Struct(_) =>
          self.expand_plan_source_active_value_embed(
            act,
            FieldKey::new(Regular, "", owner_pkg_id),
            v,
            origin,
            owner_pkg,
            under_closed,
            path_prefix,
          )
        _ =>
          match
            self.emit_plan_source_active_value_result(
              act, v, origin, owner_pkg, under_closed, path_prefix,
            ) {
            Err(v) => Err(v)
            Ok(_) => Ok(true)
          }
      }
    PExpr(expr_scope, expr) =>
      self.expand_plan_source_embed_expr(
        PlanEmbedActive(act),
        expr_scope,
        expr,
        owner_pkg_id,
        under_closed,
        plan_encoded_key([path_prefix, "e"]),
        parent_mode~,
      )
    PExprClose(expr_scope, expr) =>
      self.expand_plan_source_embed_expr(
        PlanEmbedActive(act),
        expr_scope,
        expr,
        owner_pkg_id,
        true,
        plan_encoded_key([path_prefix, "ec"]),
        parent_mode~,
      )
    PChoice(_, _) =>
      match self.select_or_request_embed_choice(path_prefix, t) {
        Err(v) => Err(v)
        Ok(Some(pid)) =>
          self.expand_plan_term_embed_active(
            act,
            pid,
            scope,
            owner_pkg_id,
            under_closed,
            plan_encoded_key([path_prefix, "a"]),
            parent_mode,
          )
        Ok(None) => Ok(false)
      }
    PSelectedHost(roots, path_sel) => {
      let saved_sel = self.plan_choice_selection
      if !path_sel.is_empty() {
        self.plan_choice_selection = plan_apply_selection_pairs(
          saved_sel, path_sel,
        )
      }
      let mut failure : Value? = None
      let mut closed_any = false
      for i, id in roots {
        match
          self.expand_plan_term_embed_active(
            act,
            id,
            scope,
            owner_pkg_id,
            under_closed,
            plan_encoded_key([path_prefix, "h", i.to_string()]),
            parent_mode,
          ) {
          Err(v) => {
            failure = Some(v)
            break
          }
          Ok(flag) => if flag { closed_any = true }
        }
      }
      self.plan_choice_selection = saved_sel
      match failure {
        Some(v) => Err(v)
        None => Ok(closed_any)
      }
    }
    PBinding(inner, _) =>
      self.expand_plan_term_embed_active(
        act, inner, scope, owner_pkg_id, under_closed, path_prefix, parent_mode,
      )
    PCloseArg(_) =>
      match self.demand_close_term(t) {
        DemandCloseWaiting => {
          act.closed.pending = true
          Ok(true)
        }
        DemandCloseFailed(v) =>
          if plan_embed_value_is_resource_error(v) {
            Err(v)
          } else {
            match v {
              Bottom(errs) =>
                for e in errs {
                  act.out_errors.push(e)
                }
              _ =>
                act.out_errors.push(
                  CueError::new(InvalidOp, "close argument failed"),
                )
            }
            Ok(true)
          }
        DemandCloseReady(pid) =>
          self.expand_plan_term_embed_active(
            act, pid, scope, owner_pkg_id, under_closed, path_prefix, parent_mode,
          )
      }
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PTop
    | PConflict(_) => Ok(false)
  }
}

///|
fn Evaluator::expand_plan_selected_term_into_view(
  self : Evaluator,
  view : PlanSourceView,
  term : Int32,
  participant : Int32,
  path_prefix : String,
  under_closed : Bool,
  scope_hint : Scope?,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let t = self.plan_unwrap_bindings(term)
  match self.plan_nodes[t] {
    PStruct(node) => {
      let sink = PlanEmbedView({ view, participant, })
      let parent = match node.parent_scope {
        Some(sc) => Some(sc)
        None => scope_hint
      }
      if under_closed {
        match self.plan_choice_selected_fields.get(participant) {
          Some(names) =>
            for name in node.regular_fields {
              if !names.contains(name) {
                names.push(name)
              }
            }
          None =>
            self.plan_choice_selected_fields.set(
              participant,
              node.regular_fields.copy(),
            )
        }
      }
      self.expand_plan_source_struct_scope(
        sink,
        parent,
        node.decls,
        node.owner_pkg_id,
        under_closed,
        path_prefix,
        PlanParentCurrent,
      )
    }
    PConjunction(ids) => {
      let mut closed_any = false
      for i, id in ids {
        match
          self.expand_plan_selected_term_into_view(
            view,
            id,
            participant,
            plan_encoded_key([path_prefix, "c", i.to_string()]),
            under_closed,
            scope_hint,
          ) {
          Err(v) => return Err(v)
          Ok(flag) => if flag { closed_any = true }
        }
      }
      Ok(closed_any)
    }
    PClosed(inner, names) => {
      match self.plan_choice_selected_fields.get(participant) {
        Some(fields) =>
          for name in names {
            if !fields.contains(name) {
              fields.push(name)
            }
          }
        None => self.plan_choice_selected_fields.set(participant, names.copy())
      }
      self.expand_plan_selected_term_into_view(
        view,
        inner,
        participant,
        plan_encoded_key([path_prefix, "cl"]),
        true,
        scope_hint,
      )
    }
    PShallowClosed(inner, names) => {
      match self.plan_choice_selected_fields.get(participant) {
        Some(fields) =>
          for name in names {
            if !fields.contains(name) {
              fields.push(name)
            }
          }
        None => self.plan_choice_selected_fields.set(participant, names.copy())
      }
      self.expand_plan_selected_term_into_view(
        view,
        inner,
        participant,
        plan_encoded_key([path_prefix, "scl"]),
        under_closed,
        scope_hint,
      )
    }
    PValue(v, origin, owner_pkg) =>
      match v {
        Struct(_) =>
          self.expand_plan_value_struct_into_view(
            view,
            v,
            origin,
            owner_pkg,
            plan_encoded_key([path_prefix, "pv"]),
          )
        _ => Ok(false)
      }
    PProjection(target, path) =>
      match self.resolve_projection(target, path) {
        ProjectionTerms(pid) =>
          self.expand_plan_selected_term_into_view(
            view,
            pid,
            participant,
            plan_encoded_key([path_prefix, "p"]),
            under_closed,
            scope_hint,
          )
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) =>
              self.expand_plan_selected_term_into_view(
                view,
                pid,
                participant,
                plan_encoded_key([path_prefix, "ps"]),
                under_closed,
                scope_hint,
              )
            ProjectionPending =>
              Err(bottom_err(CycleError, "projected value is pending"))
            ProjectionFailed(v) => Err(v)
            ProjectionAbsent =>
              Err(bottom_err(UndefinedRef, "projected field not found"))
            ProjectionUnsupported | ProjectionSlot(_, _) => Ok(false)
          }
        ProjectionPending =>
          Err(bottom_err(CycleError, "projected value is pending"))
        ProjectionFailed(v) => Err(v)
        ProjectionAbsent =>
          Err(bottom_err(UndefinedRef, "projected field not found"))
        ProjectionUnsupported => Ok(false)
      }
    PExpr(expr_scope, expr) =>
      self.expand_plan_source_embed_expr(
        PlanEmbedView({ view, participant, }),
        expr_scope,
        expr,
        self.current_pkg_id,
        under_closed,
        plan_encoded_key([path_prefix, "e"]),
      )
    PChoice(_, _) =>
      match self.select_or_request_embed_choice(path_prefix, t) {
        Err(v) => Err(v)
        Ok(Some(pid)) =>
          self.expand_plan_selected_term_into_view(
            view,
            pid,
            participant,
            plan_encoded_key([path_prefix, "a"]),
            under_closed,
            scope_hint,
          )
        Ok(None) => Ok(false)
      }
    PBinding(inner, _) =>
      self.expand_plan_selected_term_into_view(
        view, inner, participant, path_prefix, under_closed, scope_hint,
      )
    PCloseArg(_) =>
      match self.demand_close_term(t) {
        DemandCloseReady(pid) =>
          self.expand_plan_selected_term_into_view(
            view, pid, participant, path_prefix, under_closed, scope_hint,
          )
        DemandCloseWaiting =>
          Err(bottom_err(CycleError, "close argument is pending"))
        DemandCloseFailed(v) => Err(v)
      }
    PSelectedHost(roots, path_sel) => {
      let saved_sel = self.plan_choice_selection
      if !path_sel.is_empty() {
        self.plan_choice_selection = plan_apply_selection_pairs(
          saved_sel, path_sel,
        )
      }
      let mut failure : Value? = None
      let mut closed_any = false
      for i, id in roots {
        match
          self.expand_plan_selected_term_into_view(
            view,
            id,
            participant,
            plan_encoded_key([path_prefix, "h", i.to_string()]),
            under_closed,
            scope_hint,
          ) {
          Err(v) => {
            failure = Some(v)
            break
          }
          Ok(flag) => if flag { closed_any = true }
        }
      }
      self.plan_choice_selection = saved_sel
      match failure {
        Some(v) => Err(v)
        None => Ok(closed_any)
      }
    }
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PExprClose(_, _)
    | PTop
    | PConflict(_) => Ok(false)
  }
}

///|
priv enum PlanEmbedChoiceResult {
  PlanEmbedChoiceNotSource
  PlanEmbedChoiceExpanded(Bool)
}

///|
fn Evaluator::try_expand_embed_choice_source(
  self : Evaluator,
  sink : PlanEmbedSink,
  scope : Scope,
  expr : @syntax.Expr,
  owner_pkg_id : Int32,
  under_closed : Bool,
  path_prefix : String,
  parent_mode : PlanBodyParent,
) -> Result[PlanEmbedChoiceResult, Value] {
  match unwrap_plan_parens(expr) {
    Call(callee, args, _) =>
      if args.length() == 1 && plan_callee_is_close(callee) {
        return Ok(PlanEmbedChoiceNotSource)
      }
    _ => ()
  }
  let cache : Map[String, Int32] = Map([])
  let choice_pid = match self.resolve_choice_source_plan(scope, expr, cache) {
    Err(v) => return Err(v)
    Ok(None) => return Ok(PlanEmbedChoiceNotSource)
    Ok(Some(pid)) => pid
  }
  let arm_pid = match
    self.select_or_request_embed_choice(path_prefix, choice_pid) {
    Err(v) => return Err(v)
    Ok(None) => return Ok(PlanEmbedChoiceNotSource)
    Ok(Some(pid)) => pid
  }
  let expanded = match sink {
    PlanEmbedActive(act) =>
      self.expand_plan_term_embed_active(
        act,
        arm_pid,
        scope,
        owner_pkg_id,
        under_closed,
        plan_encoded_key([path_prefix, "sel"]),
        parent_mode,
      )
    PlanEmbedView(vs) =>
      self.expand_plan_selected_term_into_view(
        vs.view,
        arm_pid,
        vs.participant,
        plan_encoded_key([path_prefix, "sel"]),
        under_closed,
        Some(scope),
      )
  }
  match expanded {
    Err(v) => Err(v)
    Ok(flag) => Ok(PlanEmbedChoiceExpanded(flag))
  }
}

///|
fn Evaluator::materialize_plan_struct_choice_fork_result(
  self : Evaluator,
  root_ids : Array[Int32],
  req : PlanChoiceRequest,
) -> PlanEvalResult {
  let plan = self.plan_unwrap_bindings(req.plan)
  match self.plan_nodes[plan] {
    PChoice(arms, had_default) => {
      let meta = self.ensure_choice_meta(plan, arms, had_default)
      let limit = self.budget.limits().max_disjunction_branches
      if arms.length().to_int64() > limit.to_int64() {
        return plan_eval_plain(
          PlanReady(
            bottom_err(
              ResourceLimit,
              LimitError::DisjunctionBranchesExceeded(arms.length(), limit).message(),
            ),
            self.new_scope(None),
          ),
        )
      }
      if self.plan_choice_selection.contains(req.key) {
        return plan_eval_plain(
          PlanReady(
            bottom_err(ResourceLimit, "cyclic plan choice selection"),
            self.new_scope(None),
          ),
        )
      }
      let pref_arms : Array[PlanPreferenceArm] = []
      let dead_errs : Array[CueError] = []
      let mut cycle_errs : Array[CueError] = []
      let mut pending = false
      let mut fatal_val : Value? = None
      let mut ready_scope : Scope? = None
      for i, arm in arms {
        match self.budget.consume_step() {
          Err(e) =>
            return plan_eval_plain(
              PlanReady(
                bottom_err(ResourceLimit, e.message()),
                self.new_scope(None),
              ),
            )
          Ok(_) => ()
        }
        let _ = arm
        let prev_sel = self.plan_choice_selection
        let prev_active = self.plan_active_instance_id
        let prev_pending = self.plan_pending
        let prev_request = self.plan_choice_request
        let next_sel = prev_sel.copy()
        next_sel.set(req.key, i)
        self.plan_choice_selection = next_sel
        self.plan_pending = false
        let (arm_result, trapped) = self.budget.with_matcher_fatal_trap(fn() {
          self.materialize_struct_result(root_ids)
        })
        let selection_path = plan_selection_pairs(next_sel)
        let hit_pending = self.plan_pending
        self.plan_choice_selection = prev_sel
        self.plan_active_instance_id = prev_active
        self.plan_pending = prev_pending
        self.plan_choice_request = prev_request
        if !trapped.is_empty() {
          let fatal = pick_trapped_fatal(trapped)
          self.budget.record_matcher_fatal(fatal)
          fatal_val = Some(Bottom(fatal))
          break
        }
        match arm_result.outcome {
          PlanPending => pending = true
          PlanReady(v, scope) =>
            match v {
              Bottom(errs) =>
                if has_resource_limit_error(errs) {
                  fatal_val = Some(v)
                } else if self.optional_cycle_depth > 0 &&
                  self.has_active_def() &&
                  has_cycle_error(errs) {
                  cycle_errs = merge_errors(cycle_errs, errs)
                } else {
                  for err in normalize_bottom_errors(errs) {
                    dead_errs.push(err)
                  }
                }
              _ =>
                if hit_pending {
                  pending = true
                } else {
                  if ready_scope is None {
                    ready_scope = Some(scope)
                  }
                  let decisions = if i < meta.arm_decisions.length() {
                    meta.arm_decisions[i]
                  } else {
                    []
                  }
                  let tree = match arm_result.own_fork_tree {
                    Some(child_tree) => child_tree
                    None => {
                      let origin : CandidateOrigin = if plan_value_is_struct(v) {
                        CandidateHostSelection(
                          root_ids.copy(),
                          selection_path.copy(),
                        )
                      } else {
                        CandidateOpaque
                      }
                      PlanPrefLeaf({ origin, value: v, })
                    }
                  }
                  pref_arms.push({ tree, decisions, })
                }
            }
        }
        if fatal_val is Some(_) {
          break
        }
      }
      match fatal_val {
        Some(v) => {
          let scope = match ready_scope {
            Some(s) => s
            None => self.new_scope(None)
          }
          return plan_eval_plain(PlanReady(v, scope))
        }
        None => ()
      }
      if !cycle_errs.is_empty() {
        return plan_eval_plain(
          PlanReady(Bottom(cycle_errs), self.new_scope(None)),
        )
      }
      if pending {
        return plan_eval_plain(PlanPending)
      }
      if pref_arms.is_empty() {
        if dead_errs.is_empty() {
          return plan_eval_plain(
            PlanReady(
              bottom_err(ValueConflict, "empty disjunction"),
              self.new_scope(None),
            ),
          )
        }
        return plan_eval_plain(
          PlanReady(
            Bottom(dedup_sorted_errors(dead_errs)),
            self.new_scope(None),
          ),
        )
      }
      let tree = PlanPrefNode({ arms: pref_arms, groups: meta.groups, })
      let leaves = match self.resolve_plan_preference_leaves(tree, 0, []) {
        Err(v) => return plan_eval_plain(PlanReady(v, self.new_scope(None)))
        Ok(ls) => ls
      }
      let mut had = had_default
      for g in meta.groups {
        if g.had_default {
          had = true
        }
      }
      let value = self.finalize_plan_preference_leaves(leaves, had)
      let scope = match ready_scope {
        Some(s) => s
        None => self.new_scope(None)
      }
      if value.is_bottom() {
        plan_eval_plain(PlanReady(value, scope))
      } else {
        let own_tree = match
          plan_preference_tree_rewrite_single_leaf(tree, value) {
          Some(rewritten) => rewritten
          None => tree
        }
        { outcome: PlanReady(value, scope), own_fork_tree: Some(own_tree), }
      }
    }
    _ =>
      plan_eval_plain(
        PlanReady(
          bottom_err(InvalidOp, "choice request target is not a choice"),
          self.new_scope(None),
        ),
      )
  }
}

///|
#cfg(false)
fn plan_expr_static_regular_names(
  expr : @syntax.Expr,
  out : Array[String],
) -> Unit {
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      for decl in decls {
        match decl {
          Field(labels, value, attrs, span) =>
            if !labels.is_empty() {
              let (first, _) = desugar_chained_field(labels, value, attrs, span)
              match first.label {
                Ident(name, Regular, _) | StringLit(name, _) =>
                  if !out.contains(name) {
                    out.push(name)
                  }
                _ => ()
              }
            }
          Embed(inner, _, _) => plan_expr_static_regular_names(inner, out)
          Comprehension(_, body, _) =>
            for inner in body {
              match inner {
                Field(labels, value, attrs, span) =>
                  if !labels.is_empty() {
                    let (first, _) = desugar_chained_field(
                      labels, value, attrs, span,
                    )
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
          _ => ()
        }
      }
    Binary(And, left, right, _) | Binary(Or, left, right, _) => {
      plan_expr_static_regular_names(left, out)
      plan_expr_static_regular_names(right, out)
    }
    Unary(_, inner, _) => plan_expr_static_regular_names(inner, out)
    _ => ()
  }
}

///|
fn Evaluator::plan_decls_may_choice_source(
  self : Evaluator,
  scope : Scope?,
  decls : Array[@syntax.Decl],
  depth : Int32,
) -> Bool {
  if depth > self.budget.limits().max_depth {
    return true
  }
  for decl in decls {
    match decl {
      Embed(expr, _, _) =>
        match scope {
          Some(sc) => {
            let cache : Map[String, Int32] = Map([])
            match self.resolve_choice_source_plan(sc, expr, cache) {
              Ok(Some(_)) => return true
              _ => ()
            }
          }
          None => ()
        }
      Comprehension(_, body, _) =>
        if self.plan_decls_may_choice_source(scope, body, depth + 1) {
          return true
        }
      _ => ()
    }
  }
  false
}

///|
fn Evaluator::plan_closed_boundary_names(
  self : Evaluator,
  inner : Int32,
  fallback : Array[String],
) -> Result[(Array[String], Bool), Value] {
  let cur = self.plan_unwrap_bindings(inner)
  match self.plan_nodes[cur] {
    PStruct(node) => {
      let has_choice_source = self.plan_decls_may_choice_source(
        node.parent_scope,
        node.decls,
        0,
      )
      if !has_choice_source {
        return Ok((fallback.copy(), false))
      }
      let local_names : Array[String] = []
      let choice_names : Array[String] = []
      for decl in node.decls {
        match decl {
          Field(labels, value, attrs, span) =>
            if !labels.is_empty() {
              let (first, _) = desugar_chained_field(labels, value, attrs, span)
              match first.label {
                Ident(name, Regular, _) | StringLit(name, _) =>
                  if !local_names.contains(name) {
                    local_names.push(name)
                  }
                _ => ()
              }
            }
          Embed(expr, _, _) =>
            match node.parent_scope {
              Some(sc) => {
                let cache : Map[String, Int32] = Map([])
                match self.resolve_choice_source_plan(sc, expr, cache) {
                  Err(v) => return Err(v)
                  Ok(Some(_)) =>
                    match
                      self.collect_plan_embed_regular_names(
                        sc,
                        expr,
                        choice_names,
                        [],
                      ) {
                      Err(v) => return Err(v)
                      Ok(_) => ()
                    }
                  Ok(None) => ()
                }
              }
              None => ()
            }
          _ => ()
        }
      }
      for name in node.regular_fields {
        if !choice_names.contains(name) && !local_names.contains(name) {
          local_names.push(name)
        }
      }
      Ok((local_names, true))
    }
    _ => Ok((fallback.copy(), false))
  }
}

///|
fn plan_decl_has_embed_deep(decl : @syntax.Decl) -> Bool {
  match decl {
    Embed(_, _, _) => true
    Comprehension(_, body, _) =>
      body.any(fn(inner) { plan_decl_has_embed_deep(inner) })
    _ => false
  }
}

///|
fn Evaluator::plan_struct_incompatible_embeds(
  self : Evaluator,
  scope : Scope,
  decls : Array[@syntax.Decl],
  span : @syntax.Span,
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  let _ = cache
  let _ = span
  let mut has_planner_source = false
  for decl in decls {
    if plan_decl_has_embed_deep(decl) {
      has_planner_source = true
    }
  }
  if !has_planner_source {
    return Ok(None)
  }
  let main_decls : Array[@syntax.Decl] = []
  for decl in decls {
    match decl {
      Field(labels, _, _, _) =>
        if !labels.is_empty() {
          main_decls.push(decl)
        } else {
          main_decls.push(decl)
        }
      Ellipsis(_) => ()
      _ => main_decls.push(decl)
    }
  }
  if main_decls.length() == decls.length() {
    // No incompatible metadata that can be split away.
    return Ok(None)
  }
  if main_decls.is_empty() {
    return Ok(None)
  }
  if !plan_decls_compatible(main_decls) {
    return Ok(None)
  }
  match self.plan_decls_embeds_supported(Some(scope), main_decls, []) {
    Err(v) => return Err(v)
    Ok(false) => return Ok(None)
    Ok(true) => ()
  }
  match
    self.plan_from_struct_decls(main_decls, Some(scope), self.current_pkg_id) {
    Err(v) => Err(v)
    Ok(pid) => Ok(Some(pid))
  }
}

///|
fn plan_selection_key(selection : Array[(String, Int32)]) -> String {
  let buf = StringBuilder()
  for pair in selection {
    let (key, ordinal) = pair
    buf.write_string(plan_encoded_key([key, ordinal.to_string()]))
  }
  buf.to_string()
}

///|
fn plan_selected_host_key(
  roots : Array[Int32],
  selection : Array[(String, Int32)],
) -> String {
  let parts : Array[String] = []
  for root in roots {
    parts.push(root.to_string())
  }
  parts.push("|")
  parts.push(plan_selection_key(selection))
  plan_encoded_key(parts)
}

///|
fn Evaluator::selected_host_plan(
  self : Evaluator,
  roots : Array[Int32],
  selection : Array[(String, Int32)],
) -> Result[Int32, Value] {
  let key = plan_selected_host_key(roots, selection)
  match self.plan_selected_hosts.get(key) {
    Some(pid) => Ok(pid)
    None => {
      let pid = match
        self.alloc_plan(PSelectedHost(roots.copy(), selection.copy())) {
        Err(v) => return Err(v)
        Ok(id) => id
      }
      self.plan_selected_hosts.set(key, pid)
      Ok(pid)
    }
  }
}

///|
fn Evaluator::materialize_selected_host_roots(
  self : Evaluator,
  roots : Array[Int32],
  selection : Array[(String, Int32)],
) -> PlanEvalResult {
  let saved_sel = self.plan_choice_selection
  let saved_req = self.plan_choice_request
  let saved_pending = self.plan_pending
  let saved_active = self.plan_active_instance_id
  if !selection.is_empty() {
    self.plan_choice_selection = plan_apply_selection_pairs(
      saved_sel, selection,
    )
  }
  let result = self.materialize_struct_result(roots)
  self.plan_choice_selection = saved_sel
  self.plan_choice_request = saved_req
  self.plan_pending = saved_pending
  self.plan_active_instance_id = saved_active
  result
}

///|
priv enum StructuralTargetPurpose {
  StructuralTargetForProjection
  StructuralTargetForClose
  StructuralTargetForOrigin
}

///|
fn structural_target_purpose_tag(purpose : StructuralTargetPurpose) -> String {
  match purpose {
    StructuralTargetForProjection => "p"
    StructuralTargetForClose => "c"
    StructuralTargetForOrigin => "o"
  }
}

///|
priv struct StructuralTargetReadyData {
  tree : PlanPreferenceTree
  leaves : Array[EffectiveCandidate]
  classification : ChoiceTargetClassification
  had_default : Bool
  had_fork : Bool
  structural_single : Bool
  source_term : Int32
}

///|
priv enum StructuralTargetOutcome {
  StructuralTargetWaiting
  StructuralTargetFailed(Value)
  StructuralTargetReady(StructuralTargetReadyData)
}

///|
priv struct StructuralProbeData {
  had_fork : Bool
  outcome : PlanOutcome
  tree : PlanPreferenceTree?
  hit_pending : Bool
}

///|
fn Evaluator::probe_structural_fork(
  self : Evaluator,
  root_id : Int32,
) -> Result[StructuralProbeData, Value] {
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let saved_sel = self.plan_choice_selection
  let saved_req = self.plan_choice_request
  let saved_pending = self.plan_pending
  let saved_active = self.plan_active_instance_id
  self.plan_choice_request = None
  self.plan_pending = false
  let ((eval_res, had_fork), trapped) = self.budget.with_matcher_fatal_trap(fn() {
    self.materialize_struct_probe_result([root_id])
  })
  let hit_pending = self.plan_pending
  self.plan_choice_selection = saved_sel
  self.plan_choice_request = saved_req
  self.plan_pending = saved_pending
  self.plan_active_instance_id = saved_active
  self.budget.leave_depth()
  if !trapped.is_empty() {
    let fatal = pick_trapped_fatal(trapped)
    self.budget.record_matcher_fatal(fatal)
    return Err(Bottom(fatal))
  }
  Ok({
    had_fork,
    outcome: eval_res.outcome,
    tree: eval_res.own_fork_tree,
    hit_pending,
  })
}

///|
fn Evaluator::plan_embed_expr_may_fork(
  self : Evaluator,
  scope : Scope?,
  expr : @syntax.Expr,
  visited : Map[Int32, Bool],
  depth : Int32,
) -> Result[Bool, Value] {
  match scope {
    Some(sc) => {
      let cache : Map[String, Int32] = Map([])
      match self.plan_term_for_expr_inner(sc, expr, [], cache) {
        Err(v) =>
          if plan_embed_value_is_resource_error(v) {
            Err(v)
          } else {
            Ok(true)
          }
        Ok(Some(pid)) => self.plan_term_may_fork(pid, visited, depth)
        Ok(None) => Ok(true)
      }
    }
    None => Ok(true)
  }
}

///|
fn Evaluator::plan_decls_may_fork(
  self : Evaluator,
  scope : Scope?,
  decls : Array[@syntax.Decl],
  visited : Map[Int32, Bool],
  depth : Int32,
) -> Result[Bool, Value] {
  for decl in decls {
    match decl {
      Embed(expr, _, _) =>
        match self.plan_embed_expr_may_fork(scope, expr, visited, depth + 1) {
          Err(v) => return Err(v)
          Ok(true) => return Ok(true)
          Ok(false) => ()
        }
      Comprehension(_, body, _) =>
        match self.plan_decls_may_fork(scope, body, visited, depth + 1) {
          Err(v) => return Err(v)
          Ok(true) => return Ok(true)
          Ok(false) => ()
        }
      _ => ()
    }
  }
  Ok(false)
}

///|
fn Evaluator::plan_term_may_fork(
  self : Evaluator,
  term : Int32,
  visited : Map[Int32, Bool],
  depth : Int32,
) -> Result[Bool, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  let cur = self.plan_unwrap_bindings(term)
  if visited.contains(cur) {
    return Ok(false)
  }
  visited.set(cur, true)
  let result : Result[Bool, Value] = match self.plan_nodes[cur] {
    PChoice(_, _) => Ok(true)
    PSelectedHost(_, _) => Ok(true)
    PProjection(_, _) => Ok(true)
    PCloseArg(_) => Ok(true)
    PConjunction(ids) => {
      let mut may = false
      let mut failure : Value? = None
      for id in ids {
        match self.plan_term_may_fork(id, visited, depth + 1) {
          Err(v) => {
            failure = Some(v)
            break
          }
          Ok(true) => {
            may = true
            break
          }
          Ok(false) => ()
        }
      }
      match failure {
        Some(v) => Err(v)
        None => Ok(may)
      }
    }
    PClosed(inner, _) | PShallowClosed(inner, _) =>
      self.plan_term_may_fork(inner, visited, depth + 1)
    PBinding(inner, _) => self.plan_term_may_fork(inner, visited, depth + 1)
    PStruct(node) =>
      self.plan_decls_may_fork(
        node.parent_scope,
        node.decls,
        visited,
        depth + 1,
      )
    _ => Ok(false)
  }
  visited.remove(cur)
  result
}

///|
fn plan_structural_single_ready(source_term : Int32) -> StructuralTargetOutcome {
  let origin = CandidateTerm(source_term)
  let leaf : EffectiveCandidate = {
    origin,
    value: Top,
    status: PlanPrefNeutral,
    decision_path: [],
  }
  let tree = PlanPrefLeaf({ origin, value: Top, })
  let classification : ChoiceTargetClassification = {
    all: [{ indices: [0], }],
    preferred: [],
  }
  StructuralTargetReady({
    tree,
    leaves: [leaf],
    classification,
    had_default: false,
    had_fork: false,
    structural_single: true,
    source_term,
  })
}

///|
fn Evaluator::structural_ready_from_tree(
  self : Evaluator,
  tree : PlanPreferenceTree,
  source_term : Int32,
) -> StructuralTargetOutcome {
  let leaves = match self.resolve_plan_preference_leaves(tree, 0, []) {
    Err(v) => return StructuralTargetFailed(v)
    Ok(ls) => ls
  }
  let had_default = plan_preference_tree_had_default(tree)
  let classification = match
    self.classify_choice_target({ tree, leaves, had_default, }) {
    Err(v) => return StructuralTargetFailed(v)
    Ok(c) => c
  }
  StructuralTargetReady({
    tree,
    leaves,
    classification,
    had_default,
    had_fork: true,
    structural_single: false,
    source_term,
  })
}

///|
fn Evaluator::resolve_structural_target(
  self : Evaluator,
  term : Int32,
  purpose : StructuralTargetPurpose,
) -> StructuralTargetOutcome {
  match self.budget.consume_step() {
    Err(e) =>
      return StructuralTargetFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let key = plan_encoded_key([
    "st",
    self.plan_active_instance_id.to_string(),
    self.current_pkg_id.to_string(),
    term.to_string(),
    plan_selection_key(plan_selection_pairs(self.plan_choice_selection)),
    structural_target_purpose_tag(purpose),
  ])
  if self.plan_structural_active.contains(key) {
    return StructuralTargetWaiting
  }
  self.plan_structural_active.set(key, true)
  let res = self.resolve_structural_target_inner(term, purpose)
  self.plan_structural_active.remove(key)
  res
}

///|
fn Evaluator::resolve_structural_target_inner(
  self : Evaluator,
  term : Int32,
  purpose : StructuralTargetPurpose,
) -> StructuralTargetOutcome {
  let max_steps = self.budget.limits().max_depth
  let mut steps = 0
  let mut cur_term = term
  for ;; {
    steps += 1
    if steps > max_steps + 1 {
      return StructuralTargetFailed(
        bottom_err(ResourceLimit, "structural target resolution too deep"),
      )
    }
    let cur = self.plan_unwrap_bindings(cur_term)
    match self.plan_nodes[cur] {
      PProjection(target, path) =>
        match self.resolve_projection(target, path) {
          ProjectionTerms(pid) => {
            cur_term = pid
            continue
          }
          ProjectionSlot(prep, si) =>
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) => {
                cur_term = pid
                continue
              }
              ProjectionPending => return StructuralTargetWaiting
              ProjectionFailed(v) => return StructuralTargetFailed(v)
              ProjectionAbsent =>
                return StructuralTargetFailed(
                  bottom_err(UndefinedRef, "projected field not found"),
                )
              ProjectionUnsupported | ProjectionSlot(_, _) =>
                return StructuralTargetFailed(
                  bottom_err(Incomplete, "projected target is not structural"),
                )
            }
          ProjectionPending => return StructuralTargetWaiting
          ProjectionFailed(v) => return StructuralTargetFailed(v)
          ProjectionAbsent =>
            return StructuralTargetFailed(
              bottom_err(UndefinedRef, "projected field not found"),
            )
          ProjectionUnsupported =>
            return StructuralTargetFailed(
              bottom_err(Incomplete, "projected target is not structural"),
            )
        }
      PCloseArg(inner) =>
        if inner == cur {
          return StructuralTargetFailed(
            bottom_err(InvalidOp, "cyclic close argument boundary"),
          )
        } else {
          match self.demand_close_term(inner) {
            DemandCloseWaiting => return StructuralTargetWaiting
            DemandCloseFailed(v) => return StructuralTargetFailed(v)
            DemandCloseReady(pid) => {
              if pid == cur {
                return StructuralTargetFailed(
                  bottom_err(InvalidOp, "cyclic close argument boundary"),
                )
              }
              cur_term = pid
              continue
            }
          }
        }
      PChoice(_, _) =>
        match self.resolve_effective_candidates(cur) {
          EffectiveChoiceWaiting => return StructuralTargetWaiting
          EffectiveChoiceFailed(v) => return StructuralTargetFailed(v)
          EffectiveChoiceReady(ready) => {
            let classification = match self.classify_choice_target(ready) {
              Err(v) => return StructuralTargetFailed(v)
              Ok(c) => c
            }
            return StructuralTargetReady({
              tree: ready.tree,
              leaves: ready.leaves,
              classification,
              had_default: ready.had_default,
              had_fork: false,
              structural_single: false,
              source_term: cur,
            })
          }
        }
      PSelectedHost(_, _)
      | PStruct(_)
      | PConjunction(_)
      | PClosed(_, _)
      | PShallowClosed(_, _) => {
        let may_fork = match self.plan_term_may_fork(cur, Map([]), 0) {
          Err(v) => return StructuralTargetFailed(v)
          Ok(f) => f
        }
        if !may_fork {
          return plan_structural_single_ready(cur)
        }
        let probe = match self.probe_structural_fork(cur) {
          Err(v) => return StructuralTargetFailed(v)
          Ok(p) => p
        }
        if probe.had_fork {
          match probe.outcome {
            PlanPending => return StructuralTargetWaiting
            PlanReady(v, _) =>
              match v {
                Bottom(errs) if has_resource_limit_error(errs) =>
                  return StructuralTargetFailed(v)
                Bottom(errs) =>
                  if probe.hit_pending {
                    return StructuralTargetWaiting
                  } else {
                    return StructuralTargetFailed(Bottom(errs))
                  }
                _ =>
                  match probe.tree {
                    Some(tree) =>
                      return self.structural_ready_from_tree(tree, cur)
                    None =>
                      return StructuralTargetFailed(
                        bottom_err(InvalidOp, "missing structural fork tree"),
                      )
                  }
              }
          }
        } else {
          match probe.outcome {
            PlanPending => return StructuralTargetWaiting
            PlanReady(v, _) =>
              if probe.hit_pending {
                return StructuralTargetWaiting
              } else {
                match v {
                  Bottom(errs) if has_resource_limit_error(errs) =>
                    return StructuralTargetFailed(v)
                  _ => return plan_structural_single_ready(cur)
                }
              }
          }
        }
      }
      PValue(v, _, _) =>
        if plan_value_is_struct(v) {
          return plan_structural_single_ready(cur)
        } else {
          return StructuralTargetFailed(self.validate_close_selected(v))
        }
      PConflict(errs) => return StructuralTargetFailed(Bottom(errs))
      PTop => return StructuralTargetFailed(self.validate_close_selected(Top))
      _ => {
        let _ = (purpose, cur)
        return StructuralTargetFailed(
          bottom_err(Incomplete, "struct argument must be concrete"),
        )
      }
    }
  }
}

///|
priv enum StructuralOriginOutcome {
  StructuralOriginWaiting
  StructuralOriginFailed(Value)
  StructuralOriginReady(Int32)
}

///|
priv enum OriginTreeOutcome {
  OriginTreeWaiting
  OriginTreeFailed(Value)
  OriginTreeReady(PlanPreferenceTree)
}

///|
fn Evaluator::map_origin_tree(
  self : Evaluator,
  tree : PlanPreferenceTree,
  depth : Int32,
) -> OriginTreeOutcome {
  match self.budget.consume_step() {
    Err(e) => return OriginTreeFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return OriginTreeFailed(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match tree {
    PlanPrefLeaf(leaf) =>
      match self.resolve_structural_origin(leaf.origin) {
        StructuralOriginWaiting => OriginTreeWaiting
        StructuralOriginFailed(v) => OriginTreeFailed(v)
        StructuralOriginReady(pid) =>
          OriginTreeReady(
            PlanPrefLeaf({ origin: CandidateTerm(pid), value: leaf.value, }),
          )
      }
    PlanPrefNode(node) => {
      let arms : Array[PlanPreferenceArm] = []
      for arm in node.arms {
        match self.map_origin_tree(arm.tree, depth + 1) {
          OriginTreeWaiting => return OriginTreeWaiting
          OriginTreeFailed(v) => return OriginTreeFailed(v)
          OriginTreeReady(child) =>
            arms.push({ tree: child, decisions: arm.decisions.copy(), })
        }
      }
      OriginTreeReady(PlanPrefNode({ arms, groups: node.groups.copy(), }))
    }
  }
}

///|
fn Evaluator::resolve_structural_plan_origin_inner(
  self : Evaluator,
  pid : Int32,
) -> StructuralOriginOutcome {
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PProjection(target, path) =>
      match self.resolve_projection(target, path) {
        ProjectionTerms(pid2) =>
          if pid2 == cur {
            StructuralOriginWaiting
          } else {
            self.resolve_structural_plan_origin(pid2)
          }
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid2) =>
              if pid2 == cur {
                StructuralOriginWaiting
              } else {
                self.resolve_structural_plan_origin(pid2)
              }
            ProjectionPending => StructuralOriginWaiting
            ProjectionFailed(v) => StructuralOriginFailed(v)
            ProjectionAbsent =>
              StructuralOriginFailed(
                bottom_err(UndefinedRef, "projected field not found"),
              )
            ProjectionUnsupported | ProjectionSlot(_, _) =>
              StructuralOriginFailed(
                bottom_err(Incomplete, "projected target is not structural"),
              )
          }
        ProjectionPending => StructuralOriginWaiting
        ProjectionFailed(v) => StructuralOriginFailed(v)
        ProjectionAbsent =>
          StructuralOriginFailed(
            bottom_err(UndefinedRef, "projected field not found"),
          )
        ProjectionUnsupported =>
          StructuralOriginFailed(
            bottom_err(Incomplete, "projected target is not structural"),
          )
      }
    PCloseArg(inner) =>
      if inner == cur {
        StructuralOriginFailed(
          bottom_err(InvalidOp, "cyclic close argument boundary"),
        )
      } else {
        match self.demand_close_term(inner) {
          DemandCloseWaiting => StructuralOriginWaiting
          DemandCloseFailed(v) => StructuralOriginFailed(v)
          DemandCloseReady(pid2) =>
            if pid2 == cur {
              StructuralOriginWaiting
            } else {
              self.resolve_structural_plan_origin(pid2)
            }
        }
      }
    PChoice(_, _) =>
      match self.resolve_effective_candidates(cur) {
        EffectiveChoiceWaiting => StructuralOriginWaiting
        EffectiveChoiceFailed(v) => StructuralOriginFailed(v)
        EffectiveChoiceReady(ready) =>
          match self.map_origin_tree(ready.tree, 0) {
            OriginTreeWaiting => StructuralOriginWaiting
            OriginTreeFailed(v) => StructuralOriginFailed(v)
            OriginTreeReady(mapped) =>
              match self.plan_from_preference_tree(mapped) {
                Err(v) => StructuralOriginFailed(v)
                Ok(pid2) => StructuralOriginReady(pid2)
              }
          }
      }
    PSelectedHost(_, _) => StructuralOriginReady(cur)
    PStruct(_) | PConjunction(_) | PClosed(_, _) | PShallowClosed(_, _) => {
      let may_fork = match self.plan_term_may_fork(cur, Map([]), 0) {
        Err(v) => return StructuralOriginFailed(v)
        Ok(f) => f
      }
      if !may_fork {
        return StructuralOriginReady(cur)
      }
      match self.resolve_structural_target(cur, StructuralTargetForOrigin) {
        StructuralTargetWaiting => StructuralOriginWaiting
        StructuralTargetFailed(v) => StructuralOriginFailed(v)
        StructuralTargetReady(data) =>
          if data.structural_single {
            StructuralOriginReady(cur)
          } else {
            match self.map_origin_tree(data.tree, 0) {
              OriginTreeWaiting => StructuralOriginWaiting
              OriginTreeFailed(v) => StructuralOriginFailed(v)
              OriginTreeReady(mapped) =>
                match self.plan_from_preference_tree(mapped) {
                  Err(v) => StructuralOriginFailed(v)
                  Ok(pid2) => StructuralOriginReady(pid2)
                }
            }
          }
      }
    }
    PValue(v, _, _) =>
      if plan_value_is_struct(v) {
        StructuralOriginReady(cur)
      } else {
        StructuralOriginFailed(self.validate_close_selected(v))
      }
    PConflict(errs) => StructuralOriginFailed(Bottom(errs))
    _ => StructuralOriginReady(cur)
  }
}

///|
fn Evaluator::resolve_structural_plan_origin(
  self : Evaluator,
  pid : Int32,
) -> StructuralOriginOutcome {
  match self.budget.consume_step() {
    Err(e) =>
      return StructuralOriginFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let key = plan_encoded_key([
    "so",
    self.plan_active_instance_id.to_string(),
    pid.to_string(),
    plan_selection_key(plan_selection_pairs(self.plan_choice_selection)),
  ])
  if self.plan_structural_active.contains(key) {
    return StructuralOriginWaiting
  }
  self.plan_structural_active.set(key, true)
  let res = self.resolve_structural_plan_origin_inner(pid)
  self.plan_structural_active.remove(key)
  res
}

///|
fn Evaluator::resolve_structural_origin(
  self : Evaluator,
  origin : CandidateOrigin,
) -> StructuralOriginOutcome {
  match origin {
    CandidateTerm(pid) => self.resolve_structural_plan_origin(pid)
    CandidateHostSelection(roots, selection) =>
      match self.selected_host_plan(roots, selection) {
        Err(v) => StructuralOriginFailed(v)
        Ok(pid) => self.resolve_structural_plan_origin(pid)
      }
    CandidateOpaque =>
      StructuralOriginFailed(
        bottom_err(InvalidOp, "choice candidate has no plan source"),
      )
  }
}

///|
priv enum StructuralProjectionOutcome {
  StructuralProjWaiting
  StructuralProjAbsent
  StructuralProjFailed(Value)
  StructuralProjReady(Int32)
}

///|
priv enum ProjectionTargetStage {
  TargetUnchecked
  TargetResolved(Int32)
}

///|
fn to_projection_result(
  outcome : StructuralProjectionOutcome,
) -> ProjectionResult {
  match outcome {
    StructuralProjReady(pid) => ProjectionTerms(pid)
    StructuralProjWaiting => ProjectionPending
    StructuralProjAbsent => ProjectionAbsent
    StructuralProjFailed(v) => ProjectionFailed(v)
  }
}

///|
fn to_structural_projection_result(
  res : ProjectionResult,
) -> StructuralProjectionOutcome {
  match res {
    ProjectionTerms(pid) => StructuralProjReady(pid)
    ProjectionPending => StructuralProjWaiting
    ProjectionAbsent => StructuralProjAbsent
    ProjectionFailed(v) => StructuralProjFailed(v)
    ProjectionUnsupported | ProjectionSlot(_, _) =>
      StructuralProjFailed(
        bottom_err(Incomplete, "projected target is not structural"),
      )
  }
}

///|
priv enum ProjectionTreeOutcome {
  ProjTreeWaiting
  ProjTreeAbsent
  ProjTreeFailed(Value)
  ProjTreeSkipped
  ProjTreeReady(PlanPreferenceTree)
}

///|
fn Evaluator::map_projection_tree(
  self : Evaluator,
  tree : PlanPreferenceTree,
  selected : Array[Bool]?,
  path : Array[PlanPathSeg],
  offset : Int32,
  cursor : Ref[Int32],
  depth : Int32,
  proj_depth : Int32,
) -> ProjectionTreeOutcome {
  match self.budget.consume_step() {
    Err(e) => return ProjTreeFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return ProjTreeFailed(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match tree {
    PlanPrefLeaf(leaf) => {
      let idx = cursor.val
      cursor.val += 1
      let take = match selected {
        Some(mask) => idx >= 0 && idx < mask.length() && mask[idx]
        None => true
      }
      if !take {
        return ProjTreeSkipped
      }
      match
        self.project_selected_origin(leaf.origin, path, offset, proj_depth) {
        StructuralProjWaiting => ProjTreeWaiting
        StructuralProjAbsent => ProjTreeAbsent
        StructuralProjFailed(v) => ProjTreeFailed(v)
        StructuralProjReady(pid) =>
          ProjTreeReady(
            PlanPrefLeaf({ origin: CandidateTerm(pid), value: leaf.value, }),
          )
      }
    }
    PlanPrefNode(node) => {
      let arms : Array[PlanPreferenceArm] = []
      for arm in node.arms {
        match
          self.map_projection_tree(
            arm.tree,
            selected,
            path,
            offset,
            cursor,
            depth + 1,
            proj_depth,
          ) {
          ProjTreeWaiting => return ProjTreeWaiting
          ProjTreeAbsent => return ProjTreeAbsent
          ProjTreeFailed(v) => return ProjTreeFailed(v)
          ProjTreeSkipped => ()
          ProjTreeReady(child) =>
            arms.push({ tree: child, decisions: arm.decisions.copy(), })
        }
      }
      if arms.is_empty() {
        ProjTreeSkipped
      } else {
        ProjTreeReady(PlanPrefNode({ arms, groups: node.groups.copy(), }))
      }
    }
  }
}

///|
fn Evaluator::project_selected_origin(
  self : Evaluator,
  origin : CandidateOrigin,
  path : Array[PlanPathSeg],
  offset : Int32,
  proj_depth : Int32,
) -> StructuralProjectionOutcome {
  match self.resolve_structural_origin(origin) {
    StructuralOriginWaiting => StructuralProjWaiting
    StructuralOriginFailed(v) => StructuralProjFailed(v)
    StructuralOriginReady(pid) =>
      self.project_resolved_plan_path_depth(
        pid,
        path,
        offset,
        proj_depth,
        TargetUnchecked,
      )
  }
}

///|
fn Evaluator::project_resolved_plan_path_depth(
  self : Evaluator,
  plan : Int32,
  path : Array[PlanPathSeg],
  offset : Int32,
  depth : Int32,
  stage : ProjectionTargetStage,
) -> StructuralProjectionOutcome {
  match self.budget.consume_step() {
    Err(e) =>
      return StructuralProjFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return StructuralProjFailed(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  if offset >= path.length() {
    return StructuralProjReady(plan)
  }
  let cur = self.plan_unwrap_bindings(plan)
  let seg0 = path[offset]
  if seg0 is PlanPathDynamic(key_plan) {
    match self.materialize_plan_outcome(key_plan) {
      PlanPending => return StructuralProjWaiting
      PlanReady(key_value, _) =>
        match key_value {
          Bottom(errs) => return StructuralProjFailed(Bottom(errs))
          _ => {
            let resolved = self.resolve_for_op(key_value)
            match resolved {
              Bottom(errs) => return StructuralProjFailed(Bottom(errs))
              String(field_name) => {
                let next_path = path.copy()
                next_path[offset] = PlanPathField(
                  FieldKey::new(Regular, field_name, self.current_pkg_id),
                )
                return self.project_resolved_plan_path_depth(
                  cur,
                  next_path,
                  offset,
                  depth + 1,
                  stage,
                )
              }
              Int(big) =>
                match bigint_to_nonneg_int(big, 2147483647) {
                  Some(idx) => {
                    let next_path = path.copy()
                    next_path[offset] = PlanPathIndex(idx)
                    return self.project_resolved_plan_path_depth(
                      cur,
                      next_path,
                      offset,
                      depth + 1,
                      stage,
                    )
                  }
                  None =>
                    return StructuralProjFailed(
                      bottom_err(InvalidOp, "list index out of bounds"),
                    )
                }
              _ =>
                return if is_concrete_value(resolved) {
                  StructuralProjFailed(
                    bottom_err(InvalidOp, "index key must be string or int"),
                  )
                } else {
                  StructuralProjFailed(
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
  match self.plan_nodes[cur] {
    PProjection(target, inner_path) =>
      match self.resolve_projection(target, inner_path) {
        ProjectionTerms(pid) =>
          if pid == cur {
            StructuralProjFailed(
              bottom_err(CycleError, "cyclic projected structural source"),
            )
          } else {
            self.project_resolved_plan_path_depth(
              pid,
              path,
              offset,
              depth + 1,
              TargetUnchecked,
            )
          }
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) =>
              if pid == cur {
                StructuralProjFailed(
                  bottom_err(CycleError, "cyclic projected structural source"),
                )
              } else {
                self.project_resolved_plan_path_depth(
                  pid,
                  path,
                  offset,
                  depth + 1,
                  TargetUnchecked,
                )
              }
            ProjectionPending => StructuralProjWaiting
            ProjectionFailed(v) => StructuralProjFailed(v)
            ProjectionAbsent => StructuralProjAbsent
            ProjectionUnsupported | ProjectionSlot(_, _) =>
              StructuralProjFailed(
                bottom_err(Incomplete, "projected target is not structural"),
              )
          }
        ProjectionPending => StructuralProjWaiting
        ProjectionFailed(v) => StructuralProjFailed(v)
        ProjectionAbsent => StructuralProjAbsent
        ProjectionUnsupported =>
          StructuralProjFailed(
            bottom_err(Incomplete, "projected target is not structural"),
          )
      }
    PCloseArg(inner) =>
      if inner == cur {
        StructuralProjFailed(
          bottom_err(InvalidOp, "cyclic close argument boundary"),
        )
      } else {
        match self.demand_close_term(inner) {
          DemandCloseWaiting => StructuralProjWaiting
          DemandCloseFailed(v) => StructuralProjFailed(v)
          DemandCloseReady(pid) =>
            if pid == cur {
              StructuralProjFailed(
                bottom_err(CycleError, "cyclic projected structural source"),
              )
            } else {
              self.project_resolved_plan_path_depth(
                pid,
                path,
                offset,
                depth + 1,
                TargetUnchecked,
              )
            }
        }
      }
    PChoice(_, _) =>
      match self.resolve_effective_candidates(cur) {
        EffectiveChoiceWaiting => StructuralProjWaiting
        EffectiveChoiceFailed(v) => StructuralProjFailed(v)
        EffectiveChoiceReady(ready) => {
          let cursor : Ref[Int32] = { val: 0, }
          match
            self.map_projection_tree(
              ready.tree,
              None,
              path,
              offset,
              cursor,
              0,
              depth + 1,
            ) {
            ProjTreeWaiting => StructuralProjWaiting
            ProjTreeAbsent => StructuralProjAbsent
            ProjTreeFailed(v) => StructuralProjFailed(v)
            ProjTreeSkipped =>
              StructuralProjFailed(
                bottom_err(ValueConflict, "empty disjunction"),
              )
            ProjTreeReady(mapped) =>
              match self.plan_from_preference_tree(mapped) {
                Err(v) => StructuralProjFailed(v)
                Ok(pid) => StructuralProjReady(pid)
              }
          }
        }
      }
    PSelectedHost(_, _)
    | PStruct(_)
    | PConjunction(_)
    | PClosed(_, _)
    | PShallowClosed(_, _)
    | PValue(Struct(_), _, _) => {
      let seg = path[offset]
      match seg {
        PlanPathField(key) => {
          let is_selected_host = match self.plan_nodes[cur] {
            PSelectedHost(_, _) => true
            _ => false
          }
          let stage_decided = match stage {
            TargetResolved(id) => id == cur
            TargetUnchecked => false
          }
          let decided = stage_decided || is_selected_host
          if !decided {
            let may_fork = match self.plan_term_may_fork(cur, Map([]), 0) {
              Err(v) => return StructuralProjFailed(v)
              Ok(f) => f
            }
            if may_fork {
              return to_structural_projection_result(
                self.project_structural_target_plan_depth(
                  cur,
                  path,
                  offset,
                  depth + 1,
                ),
              )
            }
          }
          let saved_req = self.plan_choice_request
          self.plan_choice_request = None
          let prep_res = self.prepare_plan_instance_roots([cur])
          let request = self.plan_choice_request
          self.plan_choice_request = saved_req
          match request {
            Some(_) => {
              match prep_res {
                PreparedErr(v, _) =>
                  match v {
                    Bottom(errs) if has_resource_limit_error(errs) =>
                      return StructuralProjFailed(v)
                    _ => ()
                  }
                _ => ()
              }
              return StructuralProjFailed(
                bottom_err(Incomplete, "unresolved structural fork"),
              )
            }
            None => ()
          }
          let prep = match prep_res {
            PreparedErr(v, _) => return StructuralProjFailed(v)
            PreparedReady(p) => p
          }
          let key_text = field_key_cache_key(key)
          match prep.slot_index.get(key_text) {
            None => StructuralProjAbsent
            Some(si) =>
              match self.projection_slot_term(prep, si) {
                ProjectionTerms(pid) =>
                  if offset + 1 >= path.length() {
                    StructuralProjReady(pid)
                  } else {
                    self.project_resolved_plan_path_depth(
                      pid,
                      path,
                      offset + 1,
                      depth + 1,
                      TargetUnchecked,
                    )
                  }
                ProjectionPending => StructuralProjWaiting
                ProjectionFailed(v) => StructuralProjFailed(v)
                ProjectionAbsent => StructuralProjAbsent
                ProjectionUnsupported | ProjectionSlot(_, _) =>
                  StructuralProjFailed(
                    bottom_err(Incomplete, "projected slot is not resolvable"),
                  )
              }
          }
        }
        PlanPathIndex(idx) =>
          match self.prepare_list(cur) {
            ListShape(shape) => {
              let elems = shape.positions
              if idx >= elems.length() && shape.open_list {
                StructuralProjAbsent
              } else if idx < 0 || idx >= elems.length() {
                StructuralProjFailed(
                  bottom_err(InvalidOp, "list index \{idx} out of bounds"),
                )
              } else {
                let elem = elems[idx]
                if offset + 1 >= path.length() {
                  StructuralProjReady(elem)
                } else {
                  self.project_resolved_plan_path_depth(
                    elem,
                    path,
                    offset + 1,
                    depth + 1,
                    TargetUnchecked,
                  )
                }
              }
            }
            ListFailure(v) => StructuralProjFailed(v)
            ListWaiting => StructuralProjWaiting
            NotAListPlan =>
              StructuralProjFailed(
                bottom_err(InvalidOp, "cannot index non-list target"),
              )
          }
        PlanPathDynamic(key_plan) =>
          match self.materialize_plan_outcome(key_plan) {
            PlanPending => StructuralProjWaiting
            PlanReady(key_value, _) =>
              match key_value {
                Bottom(errs) => StructuralProjFailed(Bottom(errs))
                _ => {
                  let resolved = self.resolve_for_op(key_value)
                  match resolved {
                    Bottom(errs) => StructuralProjFailed(Bottom(errs))
                    String(field_name) => {
                      let next_path = path.copy()
                      next_path[offset] = PlanPathField(
                        FieldKey::new(Regular, field_name, self.current_pkg_id),
                      )
                      self.project_resolved_plan_path_depth(
                        cur,
                        next_path,
                        offset,
                        depth + 1,
                        stage,
                      )
                    }
                    Int(big) =>
                      match bigint_to_nonneg_int(big, 2147483647) {
                        Some(idx) => {
                          let next_path = path.copy()
                          next_path[offset] = PlanPathIndex(idx)
                          self.project_resolved_plan_path_depth(
                            cur,
                            next_path,
                            offset,
                            depth + 1,
                            stage,
                          )
                        }
                        None =>
                          StructuralProjFailed(
                            bottom_err(InvalidOp, "list index out of bounds"),
                          )
                      }
                    _ =>
                      if is_concrete_value(resolved) {
                        StructuralProjFailed(
                          bottom_err(
                            InvalidOp,
                            "index key must be string or int",
                          ),
                        )
                      } else {
                        StructuralProjFailed(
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
    PList(_) | PListTemplate(_, _, _) | PListSources(_) | PListClosed(_) =>
      match path[offset] {
        PlanPathIndex(idx) =>
          match self.prepare_list(cur) {
            ListShape(shape) => {
              let elems = shape.positions
              if idx >= elems.length() && shape.open_list {
                StructuralProjAbsent
              } else if idx < 0 || idx >= elems.length() {
                StructuralProjFailed(
                  bottom_err(InvalidOp, "list index \{idx} out of bounds"),
                )
              } else {
                let elem = elems[idx]
                if offset + 1 >= path.length() {
                  StructuralProjReady(elem)
                } else {
                  self.project_resolved_plan_path_depth(
                    elem,
                    path,
                    offset + 1,
                    depth + 1,
                    TargetUnchecked,
                  )
                }
              }
            }
            ListFailure(v) => StructuralProjFailed(v)
            ListWaiting => StructuralProjWaiting
            NotAListPlan =>
              StructuralProjFailed(
                bottom_err(InvalidOp, "cannot index non-list target"),
              )
          }
        PlanPathField(_) =>
          StructuralProjFailed(
            bottom_err(InvalidOp, "cannot select field on non-struct target"),
          )
        _ =>
          StructuralProjFailed(
            bottom_err(InvalidOp, "cannot project list target"),
          )
      }
    _ =>
      StructuralProjFailed(
        bottom_err(Incomplete, "projected target is not structural"),
      )
  }
}

///|
fn Evaluator::project_structural_target_plan(
  self : Evaluator,
  term : Int32,
  path : Array[PlanPathSeg],
  offset : Int32,
) -> ProjectionResult {
  self.project_structural_target_plan_depth(term, path, offset, 0)
}

///|
fn Evaluator::project_structural_target_plan_depth(
  self : Evaluator,
  term : Int32,
  path : Array[PlanPathSeg],
  offset : Int32,
  depth : Int32,
) -> ProjectionResult {
  match self.resolve_structural_target(term, StructuralTargetForProjection) {
    StructuralTargetWaiting => ProjectionPending
    StructuralTargetFailed(v) => ProjectionFailed(v)
    StructuralTargetReady(data) => {
      if data.structural_single {
        let pid = self.plan_unwrap_bindings(data.source_term)
        return to_projection_result(
          self.project_resolved_plan_path_depth(
            pid,
            path,
            offset,
            depth + 1,
            TargetResolved(pid),
          ),
        )
      }
      let _ = (data.had_default, data.had_fork)
      let classification = data.classification
      let groups = if !classification.preferred.is_empty() {
        classification.preferred
      } else {
        classification.all
      }
      if groups.length() != 1 {
        return if groups.is_empty() {
          ProjectionFailed(bottom_err(ValueConflict, "empty disjunction"))
        } else {
          ProjectionFailed(bottom_err(Incomplete, "unresolved disjunction"))
        }
      }
      let indices = groups[0].indices
      if indices.is_empty() {
        return ProjectionFailed(bottom_err(ValueConflict, "empty disjunction"))
      }
      let limit = self.budget.limits().max_disjunction_branches
      if indices.length().to_int64() > limit.to_int64() {
        return ProjectionFailed(
          bottom_err(
            ResourceLimit,
            LimitError::DisjunctionBranchesExceeded(indices.length(), limit).message(),
          ),
        )
      }
      let mask : Array[Bool] = Array::make(data.leaves.length(), false)
      for idx in indices {
        if idx >= 0 && idx < mask.length() {
          mask[idx] = true
        }
      }
      let remaining : Array[PlanPathSeg] = []
      for i in offset..<path.length() {
        remaining.push(path[i])
      }
      let cursor : Ref[Int32] = { val: 0, }
      match
        self.map_projection_tree(
          data.tree,
          Some(mask),
          remaining,
          0,
          cursor,
          0,
          depth + 1,
        ) {
        ProjTreeWaiting => ProjectionPending
        ProjTreeAbsent => ProjectionAbsent
        ProjTreeFailed(v) => ProjectionFailed(v)
        ProjTreeSkipped =>
          ProjectionFailed(bottom_err(ValueConflict, "empty disjunction"))
        ProjTreeReady(mapped) =>
          match self.plan_from_preference_tree(mapped) {
            Err(v) => ProjectionFailed(v)
            Ok(pid) => ProjectionTerms(pid)
          }
      }
    }
  }
}
