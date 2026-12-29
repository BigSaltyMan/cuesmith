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
priv enum HostSlotSegment {
  HostSlotField(FieldKey)
  HostSlotDynamicKey(Int32)
}

///|
priv struct HostSlotRef {
  host_binding : HostBinding
  segment : HostSlotSegment
  access_span : @syntax.Span?
  view_generation : Int32
  selection_identity : String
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
  PListSlice(Int32, Int32?, Int32?)
  PExpr(Scope, @syntax.Expr)
  PExprClose(Scope, @syntax.Expr)
  PTop
  PConflict(Array[CueError])
  PBinding(Int32, String)
  PProjection(Int32, Array[PlanPathSeg])
  PHostSlot(HostSlotRef)
  PValue(Value, FieldValueOrigin, Int32)
  PChoice(Array[PlanChoiceArm], Bool)
  PCloseArg(Int32)
  PShallowClosed(Int32, Array[String])
  PSelectedHost(Array[Int32], Array[(String, Int32)])
  PListAndOr(Bool, Int32)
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
        List(_, _, _, _) => true
        Call(callee, args, _) =>
          args.length() == 1 &&
          (
            plan_callee_is_close(callee) ||
            plan_callee_is_and(callee) ||
            plan_callee_is_or(callee)
          )
        Slice(_, _, _, _) => true
        Ident(_, _, _) => true
        Null(_)
        | Bool(_, _)
        | Int(_, _)
        | Float(_, _)
        | String(_, _)
        | Bytes(_, _)
        | StringInterp(_, _)
        | BytesInterp(_, _) => true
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
          Normal | Required | Optional =>
            match first.label {
              Ident(_, _, _)
              | StringLit(_, _)
              | Pattern(_, _, _)
              | DynamicExpr(_, _)
              | DynamicInterp(_, _) => ()
            }
        }
      }
      Let(_, _, _) => ()
      Embed(expr, _, _) => if !plan_embed_expr_compatible(expr) { return false }
      Ellipsis(_) => ()
      Comprehension(_, _, _) => ()
      Attribute(_) => ()
    }
  }
  true
}

///|
fn plan_struct_decls_have_ellipsis(decls : Array[@syntax.Decl]) -> Bool {
  for decl in decls {
    match decl {
      Ellipsis(_) => return true
      _ => ()
    }
  }
  false
}

///|
fn plan_value_allows_ellipsis(v : Value) -> Bool {
  match v {
    Struct(s) => s.allow_ellipsis
    Constrained(inner, _) => plan_value_allows_ellipsis(inner)
    _ => false
  }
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
  register_decls_scoped(
    ev=Some(self),
    lookup,
    lookup,
    decls,
    scoped,
    true,
    cursor,
  )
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
      if args.length() == 1 && plan_prelude_call(scope, callee, "close") {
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
      if args.length() == 1 && plan_prelude_call(scope, callee, "close") {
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
  register_decls_scoped(
    ev=Some(self),
    lookup,
    lookup,
    decls,
    scoped,
    true,
    cursor,
  )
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
            Ok(eff) =>
              match self.list_link_rhs_term(eff, entry.scope) {
                Err(v) => Err(v)
                Ok(id) => Ok(Some(id))
              }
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
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let outcome = run_static_declaration_check(
    parent_scope,
    [],
    decls,
    [],
    self.budget,
  )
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
    static_errors: dedup_sorted_errors(outcome.errors),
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
  match self.plan_nodes[self.plan_unwrap_bindings(plan_id)] {
    PHostSlot(_) =>
      match self.resolve_constraint_head(plan_id) {
        ConstraintHeadReady(pid) =>
          if pid != plan_id {
            return self.plan_regular_names(pid)
          } else {
            return Ok([])
          }
        ConstraintHeadWaiting =>
          return Err(bottom_err(Incomplete, "incomplete host projection head"))
        ConstraintHeadFailed(v) => return Err(v)
      }
    PProjection(target, path) =>
      match self.resolve_projection(target, path) {
        ProjectionTerms(pid) => return self.plan_regular_names(pid)
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) => return self.plan_regular_names(pid)
            ProjectionPending =>
              return Err(
                bottom_err(Incomplete, "incomplete host projection head"),
              )
            ProjectionFailed(v) => return Err(v)
            ProjectionAbsent | ProjectionUnsupported | ProjectionSlot(_, _) =>
              return Ok([])
          }
        ProjectionPending =>
          return Err(bottom_err(Incomplete, "incomplete host projection head"))
        ProjectionFailed(v) => return Err(v)
        ProjectionAbsent | ProjectionUnsupported => return Ok([])
      }
    PCloseArg(_) =>
      match self.demand_close_term(plan_id) {
        DemandCloseReady(pid) => return self.plan_regular_names(pid)
        DemandCloseWaiting =>
          return Err(bottom_err(Incomplete, "incomplete close head"))
        DemandCloseFailed(v) => return Err(v)
      }
    _ => ()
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
    | PListSlice(_, _, _)
    | PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_)
    | PProjection(_, _)
    | PHostSlot(_)
    | PChoice(_, _)
    | PCloseArg(_)
    | PListAndOr(_, _) => Ok([])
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
          | PListSlice(_, _, _)
          | PExpr(_, _)
          | PExprClose(_, _)
          | PTop
          | PConflict(_)
          | PChoice(_, _)
          | PListAndOr(_, _) => ()
          PHostSlot(_) =>
            match self.resolve_constraint_head(pid) {
              ConstraintHeadReady(pid2) => if pid2 != pid { stack.push(pid2) }
              ConstraintHeadWaiting =>
                return Err(
                  bottom_err(Incomplete, "incomplete host projection head"),
                )
              ConstraintHeadFailed(v) => return Err(v)
            }
          PProjection(target, path) =>
            match self.resolve_projection(target, path) {
              ProjectionTerms(pid2) => stack.push(pid2)
              ProjectionSlot(prep, si) =>
                match self.projection_slot_term(prep, si) {
                  ProjectionTerms(pid2) => stack.push(pid2)
                  ProjectionPending =>
                    return Err(
                      bottom_err(Incomplete, "incomplete host projection head"),
                    )
                  ProjectionFailed(v) => return Err(v)
                  ProjectionAbsent
                  | ProjectionUnsupported
                  | ProjectionSlot(_, _) => ()
                }
              ProjectionPending =>
                return Err(
                  bottom_err(Incomplete, "incomplete host projection head"),
                )
              ProjectionFailed(v) => return Err(v)
              ProjectionAbsent | ProjectionUnsupported => ()
            }
          PCloseArg(_) =>
            match self.demand_close_term(pid) {
              DemandCloseReady(pid2) => stack.push(pid2)
              DemandCloseWaiting =>
                return Err(bottom_err(Incomplete, "incomplete close head"))
              DemandCloseFailed(v) => return Err(v)
            }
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
  self.plan_operand_for_demand(scope, expr, [], cache, OperandFinalValue)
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
              self.plan_operand_for_demand(
                entry.scope,
                expr,
                next_visited,
                cache,
                OperandFieldBinding,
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
fn plan_projection_position_key(
  path : Array[PlanPathSeg],
  offset : Int32,
) -> String {
  plan_encoded_key([offset.to_string(), plan_path_key(path)])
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
fn host_field_key_eq(a : FieldKey, b : FieldKey) -> Bool {
  a.kind == b.kind && a.name == b.name && a.owner_pkg == b.owner_pkg
}

///|
fn host_binding_eq(a : HostBinding, b : HostBinding) -> Bool {
  a.host_id == b.host_id &&
  a.owner_scope_id == b.owner_scope_id &&
  a.owner_pkg == b.owner_pkg &&
  a.parent_host_id == b.parent_host_id &&
  host_field_key_eq(a.key, b.key)
}

///|
priv enum PureBinding {
  PureFieldBinding(Scope, FieldGroup)
  PureOtherBinding
  PureMissingBinding
}

///|
fn Evaluator::resolve_binding_identity_inner(
  self : Evaluator,
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
  visited : Map[String, Bool],
  depth : Int32,
) -> Result[PureBinding, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    if kind == Regular &&
      (
        sc.element_terms.contains(name) ||
        sc.list_consumed_bindings.contains(name)
      ) {
      return Ok(PureOtherBinding)
    }
    if kind == Regular {
      let mut alias_found = false
      for ab in sc.aliases {
        if !alias_found && ab.name == name {
          alias_found = true
          let vkey = "A:\{sc.id}:\{name}"
          if visited.contains(vkey) {
            return Ok(PureOtherBinding)
          }
          visited.set(vkey, true)
          match ab.target {
            FieldAlias(field_scope, tkind, tname) =>
              match find_field_group(field_scope, tkind, tname) {
                Some(fg) => return Ok(PureFieldBinding(field_scope, fg))
                None => return Ok(PureOtherBinding)
              }
            ExprAlias(target_scope, texpr) =>
              match unwrap_plan_parens(texpr) {
                Ident(next_name, next_kind, _) => {
                  match self.budget.consume_step() {
                    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
                    Ok(_) => ()
                  }
                  match
                    self.resolve_binding_identity_inner(
                      target_scope,
                      next_name,
                      next_kind,
                      visited,
                      depth + 1,
                    ) {
                    Err(v) => return Err(v)
                    Ok(PureFieldBinding(os, fg)) =>
                      return Ok(PureFieldBinding(os, fg))
                    Ok(PureOtherBinding) | Ok(PureMissingBinding) =>
                      return Ok(PureOtherBinding)
                  }
                }
                _ => return Ok(PureOtherBinding)
              }
            SelfStructAlias(_) | ValueAlias(_) => return Ok(PureOtherBinding)
          }
        }
      }
      let mut let_found = false
      for lb in sc.lets {
        if !let_found && lb.name == name {
          let_found = true
          let vkey = "L:\{sc.id}:\{name}"
          if visited.contains(vkey) {
            return Ok(PureOtherBinding)
          }
          visited.set(vkey, true)
          match unwrap_plan_parens(lb.expr) {
            Ident(next_name, next_kind, _) => {
              match self.budget.consume_step() {
                Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
                Ok(_) => ()
              }
              match
                self.resolve_binding_identity_inner(
                  lb.decl_scope,
                  next_name,
                  next_kind,
                  visited,
                  depth + 1,
                ) {
                Err(v) => return Err(v)
                Ok(PureFieldBinding(os, fg)) =>
                  return Ok(PureFieldBinding(os, fg))
                Ok(PureOtherBinding) | Ok(PureMissingBinding) =>
                  return Ok(PureOtherBinding)
              }
            }
            _ => return Ok(PureOtherBinding)
          }
        }
      }
    }
    if scope_has_lexical_field(sc, kind, name) {
      match find_lexical_field_group_owner(sc, kind, name) {
        Some((owner, fg)) =>
          if !(sc.skip_optional_local && fg.constraint == Optional) {
            return Ok(PureFieldBinding(owner, fg))
          }
        None => return Ok(PureOtherBinding)
      }
    }
    if kind == Regular && find_scope_import(sc, name) is Some(_) {
      return Ok(PureOtherBinding)
    }
    cur = sc.parent
  }
  Ok(PureMissingBinding)
}

///|
fn Evaluator::resolve_binding_identity(
  self : Evaluator,
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
) -> Result[PureBinding, Value] {
  let visited : Map[String, Bool] = Map([])
  self.resolve_binding_identity_inner(scope, name, kind, visited, 0)
}

///|
priv struct ActiveHostTarget {
  binding : HostBinding
  view_generation : Int32
  selection_identity : String
}

///|
fn Evaluator::host_selection_identity(self : Evaluator) -> String {
  plan_selection_key(plan_selection_pairs(self.plan_choice_selection))
}

///|
fn Evaluator::find_host_frame_by_binding(
  self : Evaluator,
  binding : HostBinding,
) -> HostFrame? {
  let mut i = self.host_frames.length()
  while i > 0 {
    i -= 1
    let fr = self.host_frames[i]
    if fr.binding.host_id == binding.host_id &&
      fr.binding.owner_scope_id == binding.owner_scope_id &&
      fr.binding.owner_pkg == binding.owner_pkg &&
      fr.binding.parent_host_id == binding.parent_host_id &&
      host_field_key_eq(fr.binding.key, binding.key) {
      return Some(fr)
    }
  }
  None
}

///|
fn Evaluator::active_host_target(
  self : Evaluator,
  scope : Scope,
  target_expr : @syntax.Expr,
) -> Result[ActiveHostTarget?, Value] {
  if self.host_frames.is_empty() {
    return Ok(None)
  }
  let mut has_env = false
  for fr in self.host_frames {
    match fr.env {
      Some(_) => {
        has_env = true
        break
      }
      None => ()
    }
  }
  if !has_env {
    return Ok(None)
  }
  match unwrap_plan_parens(target_expr) {
    Ident(name, kind, _) =>
      match self.resolve_binding_identity(scope, name, kind) {
        Err(v) => Err(v)
        Ok(PureFieldBinding(owner, fg)) => {
          let key = FieldKey::new(fg.kind, fg.name, owner.owner_pkg_id)
          let mut i = self.host_frames.length()
          while i > 0 {
            i -= 1
            let fr = self.host_frames[i]
            if fr.binding.owner_scope_id == owner.id &&
              fr.binding.owner_pkg == owner.owner_pkg_id &&
              host_field_key_eq(fr.binding.key, key) {
              match fr.env {
                Some(env) => {
                  let binding = fr.binding
                  return Ok(
                    Some({
                      binding,
                      view_generation: env.view_generation,
                      selection_identity: env.selection_identity,
                    }),
                  )
                }
                None => ()
              }
            }
          }
          Ok(None)
        }
        Ok(PureOtherBinding) | Ok(PureMissingBinding) => Ok(None)
      }
    _ => Ok(None)
  }
}

///|
fn Evaluator::make_host_slot_ref(
  self : Evaluator,
  scope : Scope,
  target : @syntax.Expr,
  segment : HostSlotSegment,
  access_span : @syntax.Span?,
) -> Result[HostSlotRef?, Value] {
  match self.active_host_target(scope, target) {
    Err(v) => Err(v)
    Ok(Some(active)) =>
      Ok(
        Some({
          host_binding: active.binding,
          segment,
          access_span,
          view_generation: active.view_generation,
          selection_identity: active.selection_identity,
        }),
      )
    Ok(None) => Ok(None)
  }
}

///|
priv enum HostSlotLookup {
  HostSlotResolved(HostFrame, HostSlotEnv, Int32, String)
  HostSlotPending
  HostSlotError(Value)
}

///|
fn plan_view_potential_field_info(
  view : PlanSourceView,
) -> (Array[String], Bool) {
  let names : Array[String] = []
  let mut dynamic = false
  for spec in view.sources {
    match spec.kind {
      PlanSourceComp(_, body, _) => plan_comp_potential_writes(body, names)
      PlanSourceDynamic(_, _, _, _) => dynamic = true
      PlanSourcePattern(_, _, _, _) => dynamic = true
      PlanSourceProjection(_) => ()
    }
  }
  (names, dynamic)
}

///|
fn Evaluator::resolve_host_slot_lookup(
  self : Evaluator,
  slot_ref : HostSlotRef,
) -> HostSlotLookup {
  let frame = match self.find_host_frame_by_binding(slot_ref.host_binding) {
    Some(f) => f
    None =>
      return HostSlotError(
        bottom_err(UndefinedRef, "host projection binding is not active"),
      )
  }
  let env = match frame.env {
    Some(e) => e
    None =>
      return HostSlotError(
        bottom_err(UndefinedRef, "host projection environment is not ready"),
      )
  }
  if env.binding.host_id != slot_ref.host_binding.host_id ||
    env.binding.owner_scope_id != slot_ref.host_binding.owner_scope_id ||
    env.binding.owner_pkg != slot_ref.host_binding.owner_pkg ||
    !host_field_key_eq(env.binding.key, slot_ref.host_binding.key) ||
    env.view_generation != slot_ref.view_generation ||
    env.selection_identity != slot_ref.selection_identity {
    return HostSlotError(
      bottom_err(InvalidOp, "stale host projection reference"),
    )
  }
  let key : FieldKey = match slot_ref.segment {
    HostSlotField(k) => k
    HostSlotDynamicKey(key_plan) =>
      match env.dynamic_keys.get(key_plan) {
        Some(k) => k
        None => {
          let key_head = match self.resolve_constraint_head(key_plan) {
            ConstraintHeadWaiting => return HostSlotPending
            ConstraintHeadFailed(v) => return HostSlotError(v)
            ConstraintHeadReady(pid) => pid
          }
          match self.materialize_plan_outcome(key_head) {
            PlanPending => return HostSlotPending
            PlanReady(key_value, _) =>
              match key_value {
                Bottom(errs) => return HostSlotError(Bottom(errs))
                _ => {
                  let resolved = self.resolve_for_op(key_value)
                  match resolved {
                    Bottom(errs) => return HostSlotError(Bottom(errs))
                    String(field_name) => {
                      let k = FieldKey::new(
                        Regular,
                        field_name,
                        self.current_pkg_id,
                      )
                      env.dynamic_keys.set(key_plan, k)
                      k
                    }
                    Int(_) =>
                      return HostSlotError(
                        bottom_err(
                          InvalidOp,
                          "cannot index host struct instance with integer key",
                        ),
                      )
                    _ =>
                      if is_concrete_value(resolved) {
                        return HostSlotError(
                          bottom_err(
                            InvalidOp,
                            "index key must be string or int",
                          ),
                        )
                      } else {
                        return HostSlotError(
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
  }
  let field_name = key.name
  let key_text = field_key_cache_key(key)
  match env.slot_index.get(key_text) {
    None =>
      if env.phase == HostCollecting {
        HostSlotPending
      } else if env.potential_fields.contains(field_name) || env.dynamic_sources {
        HostSlotError(bottom_err(Incomplete, "incomplete value _"))
      } else {
        let err = match slot_ref.access_span {
          Some(sp) =>
            bottom_err(UndefinedRef, "undefined field: \{field_name}", span=sp)
          None => bottom_err(UndefinedRef, "undefined field: \{field_name}")
        }
        HostSlotError(err)
      }
    Some(si) => {
      let group = env.slot_groups[si]
      if group.constraint == Optional {
        let err = match slot_ref.access_span {
          Some(sp) =>
            bottom_err(
              UndefinedRef,
              "cannot reference optional field: \{field_name}",
              span=sp,
            )
          None =>
            bottom_err(
              UndefinedRef,
              "cannot reference optional field: \{field_name}",
            )
        }
        HostSlotError(err)
      } else {
        HostSlotResolved(frame, env, si, field_name)
      }
    }
  }
}

///|
fn Evaluator::materialize_host_slot(
  self : Evaluator,
  slot_ref : HostSlotRef,
) -> PlanOutcome {
  match self.resolve_host_slot_lookup(slot_ref) {
    HostSlotPending => PlanPending
    HostSlotError(v) => PlanReady(v, self.new_scope(None))
    HostSlotResolved(frame, env, si, _field_name) =>
      match env.phase {
        HostCollecting => {
          let v = self.eval_field_group(
            env.slot_owner_scopes[si],
            env.slot_groups[si],
            None,
          )
          if self.plan_pending {
            PlanPending
          } else {
            PlanReady(v, self.new_scope(None))
          }
        }
        HostReady =>
          match frame.prep {
            Some(prep) =>
              if prep.ctx_id != env.ctx_id {
                PlanReady(
                  bottom_err(InvalidOp, "stale host projection context"),
                  self.new_scope(None),
                )
              } else {
                self.force_prepared_slot(prep, si)
              }
            None =>
              PlanReady(
                bottom_err(UndefinedRef, "host projection slot is not ready"),
                self.new_scope(None),
              )
          }
        HostBuildingContext => PlanPending
      }
  }
}

///|
fn Evaluator::resolve_host_slot_term(
  self : Evaluator,
  slot_ref : HostSlotRef,
) -> ProjectionResult {
  match self.resolve_host_slot_lookup(slot_ref) {
    HostSlotPending => ProjectionPending
    HostSlotError(v) => ProjectionFailed(v)
    HostSlotResolved(frame, env, si, _field_name) =>
      match env.phase {
        HostReady =>
          match frame.prep {
            Some(prep) =>
              if prep.ctx_id != env.ctx_id {
                ProjectionFailed(
                  bottom_err(InvalidOp, "stale host projection context"),
                )
              } else {
                self.projection_slot_term(prep, si)
              }
            None =>
              ProjectionFailed(
                bottom_err(UndefinedRef, "host projection slot is not ready"),
              )
          }
        HostCollecting | HostBuildingContext =>
          self.plan_slot_group_entries_terms(env.slot_groups[si], None, true)
      }
  }
}

///|
fn Evaluator::env_for_active_host(
  self : Evaluator,
  active : ActiveHostTarget,
) -> HostSlotEnv? {
  match self.find_host_frame_by_binding(active.binding) {
    Some(frame) =>
      match frame.env {
        Some(env) =>
          if env.view_generation == active.view_generation &&
            env.selection_identity == active.selection_identity {
            Some(env)
          } else {
            None
          }
        None => None
      }
    None => None
  }
}

///|
fn Evaluator::host_slot_for_direct_projection(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  shadow : Array[String],
  host~ : HostBinding? = None,
) -> Result[Int32?, Value] {
  match unwrap_plan_parens(expr) {
    Selector(target, label, _) => {
      let target_name = match unwrap_plan_parens(target) {
        Ident(name, _, _) => Some(name)
        _ => None
      }
      match target_name {
        Some(name) if plan_shadow_has(shadow, name) => Ok(None)
        None => Ok(None)
        Some(_) => {
          let key : FieldKey = match label {
            Ident(sel_name, sel_kind) =>
              FieldKey::new(sel_kind, sel_name, self.current_pkg_id)
            StringLit(sel_name) =>
              FieldKey::new(Regular, sel_name, self.current_pkg_id)
          }
          match self.active_host_target(scope, target) {
            Err(v) => Err(v)
            Ok(Some(active)) =>
              if !host_matches(host, active.binding) {
                Ok(None)
              } else {
                match self.env_for_active_host(active) {
                  Some(env) =>
                    match env.slot_index.get(field_key_cache_key(key)) {
                      Some(si) =>
                        if env.slot_groups[si].constraint != Optional {
                          Ok(Some(si))
                        } else {
                          Ok(None)
                        }
                      None => Ok(None)
                    }
                  None => Ok(None)
                }
              }
            Ok(None) => Ok(None)
          }
        }
      }
    }
    Index(target, index, _) =>
      match unwrap_plan_parens(index) {
        String(field_name, _) => {
          let target_name = match unwrap_plan_parens(target) {
            Ident(name, _, _) => Some(name)
            _ => None
          }
          match target_name {
            Some(name) if plan_shadow_has(shadow, name) => Ok(None)
            None => Ok(None)
            Some(_) => {
              let key = FieldKey::new(Regular, field_name, self.current_pkg_id)
              match self.active_host_target(scope, target) {
                Err(v) => Err(v)
                Ok(Some(active)) =>
                  if !host_matches(host, active.binding) {
                    Ok(None)
                  } else {
                    match self.env_for_active_host(active) {
                      Some(env) =>
                        match env.slot_index.get(field_key_cache_key(key)) {
                          Some(si) =>
                            if env.slot_groups[si].constraint != Optional {
                              Ok(Some(si))
                            } else {
                              Ok(None)
                            }
                          None => Ok(None)
                        }
                      None => Ok(None)
                    }
                  }
                Ok(None) => Ok(None)
              }
            }
          }
        }
        _ => Ok(None)
      }
    _ => Ok(None)
  }
}

///|
fn host_matches(host : HostBinding?, binding : HostBinding) -> Bool {
  match host {
    Some(h) => host_binding_eq(h, binding)
    None => false
  }
}

///|
fn Evaluator::add_host_projection_dep(
  self : Evaluator,
  scope : Scope,
  target : @syntax.Expr,
  key : FieldKey,
  shadow : Array[String],
  out : Map[Int32, Bool],
  host~ : HostBinding? = None,
) -> Result[Unit, Value] {
  match unwrap_plan_parens(target) {
    Ident(name, _, _) if plan_shadow_has(shadow, name) => Ok(())
    _ =>
      match self.active_host_target(scope, target) {
        Err(v) => Err(v)
        Ok(Some(active)) =>
          if !host_matches(host, active.binding) {
            Ok(())
          } else {
            match self.env_for_active_host(active) {
              Some(env) =>
                match env.slot_index.get(field_key_cache_key(key)) {
                  Some(si) => {
                    out.set(si, true)
                    Ok(())
                  }
                  None => Ok(())
                }
              None => Ok(())
            }
          }
        Ok(None) => Ok(())
      }
  }
}

///|
fn selector_label_span(
  span : @syntax.Span,
  label : @syntax.SelectorLabel,
) -> @syntax.Span {
  let width : Int32 = match label {
    Ident(name, _) => name.length()
    StringLit(name) => name.length() + 2
  }
  let start : @syntax.Position = {
    offset: span.end.offset - width,
    line: span.end.line,
    column: span.end.column - width,
  }
  { start, end: span.end, }
}

///|
priv enum PlanResultBoundary {
  BoundaryOrdinary
  BoundaryBuiltinAnd
}

///|
priv struct PlannedOperand {
  term : Int32
  boundary : PlanResultBoundary
  span : @syntax.Span?
}

///|
priv enum OperandDemand {
  OperandConstraint
  OperandFinalValue
  OperandEmbed
  OperandFieldBinding
  OperandLetBinding
  OperandSelector
  OperandIndex
  OperandSlice
  OperandIteration
  OperandBuiltinListArgument
}

///|
priv enum OperandAdmission {
  OperandReady(Int32)
  OperandWaiting
  OperandFailed(Value)
}

///|
fn plan_expr_result_boundary(
  scope : Scope,
  expr : @syntax.Expr,
) -> PlanResultBoundary {
  match expr {
    Paren(inner, _) => plan_expr_result_boundary(scope, inner)
    Call(callee, args, _) =>
      if args.length() == 1 && plan_prelude_call(scope, callee, "and") {
        BoundaryBuiltinAnd
      } else {
        BoundaryOrdinary
      }
    _ => BoundaryOrdinary
  }
}

///|
fn Evaluator::plan_operand_with_boundary(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[PlannedOperand?, Value] {
  let boundary = plan_expr_result_boundary(scope, expr)
  match self.plan_term_for_expr_inner(scope, expr, visited, cache) {
    Err(v) => Err(v)
    Ok(None) => Ok(None)
    Ok(Some(term)) => Ok(Some({ term, boundary, span: Some(expr.span()), }))
  }
}

///|
fn plan_operand_boundary_error(
  boundary : PlanResultBoundary,
  demand : OperandDemand,
  span : @syntax.Span?,
) -> Value? {
  match boundary {
    BoundaryOrdinary => None
    BoundaryBuiltinAnd =>
      match demand {
        OperandConstraint
        | OperandFinalValue
        | OperandEmbed
        | OperandFieldBinding
        | OperandLetBinding => None
        OperandSelector | OperandIndex =>
          Some(bottom_err(Incomplete, "incomplete projection target", span?))
        OperandSlice =>
          Some(bottom_err(Incomplete, "non-concrete slice subject", span?))
        OperandIteration =>
          Some(bottom_err(Incomplete, "incomplete iteration source", span?))
        OperandBuiltinListArgument =>
          Some(bottom_err(Incomplete, "incomplete list argument", span?))
      }
  }
}

///|
fn Evaluator::admit_planned_operand(
  self : Evaluator,
  operand : PlannedOperand,
  demand : OperandDemand,
) -> OperandAdmission {
  match plan_operand_boundary_error(operand.boundary, demand, operand.span) {
    None => OperandReady(operand.term)
    Some(err) =>
      if self.plan_pending {
        OperandWaiting
      } else {
        OperandFailed(err)
      }
  }
}

///|
fn Evaluator::plan_operand_for_demand(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
  demand : OperandDemand,
) -> Result[Int32?, Value] {
  match self.plan_operand_with_boundary(scope, expr, visited, cache) {
    Err(v) => Err(v)
    Ok(None) => Ok(None)
    Ok(Some(op)) =>
      match self.admit_planned_operand(op, demand) {
        OperandReady(id) => Ok(Some(id))
        OperandWaiting => {
          self.plan_pending = true
          Ok(None)
        }
        OperandFailed(v) => Err(v)
      }
  }
}

///|
fn Evaluator::plan_operand_failure(
  self : Evaluator,
  v : Value,
) -> Result[Int32, Value] {
  let errs = plan_failure_errors(v)
  if has_resource_limit_error(errs) {
    Err(v)
  } else {
    self.alloc_plan(PConflict(dedup_sorted_errors(errs)))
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
  access_span? : @syntax.Span,
  demand~ : OperandDemand = OperandSelector,
) -> Result[Int32?, Value] {
  let host_segment : HostSlotSegment? = match seg {
    PlanPathField(k) => Some(HostSlotField(k))
    PlanPathIndex(_) => None
    PlanPathDynamic(kpid) => Some(HostSlotDynamicKey(kpid))
  }
  match host_segment {
    Some(segment) =>
      match self.make_host_slot_ref(scope, target, segment, access_span) {
        Err(v) => return Err(v)
        Ok(Some(slot_ref)) =>
          return match self.alloc_plan(PHostSlot(slot_ref)) {
            Err(v) => Err(v)
            Ok(pid) => Ok(Some(pid))
          }
        Ok(None) => ()
      }
    None => ()
  }
  let operand = match
    self.plan_operand_with_boundary(scope, target, visited, cache) {
    Err(v) => return Err(v)
    Ok(None) => return Ok(None)
    Ok(Some(op)) => op
  }
  match self.admit_planned_operand(operand, demand) {
    OperandReady(pid) =>
      match self.plan_make_projection(pid, seg, cache) {
        Err(v) => Err(v)
        Ok(proj) => Ok(Some(proj))
      }
    OperandWaiting => {
      self.plan_pending = true
      Ok(None)
    }
    OperandFailed(v) =>
      match self.plan_operand_failure(v) {
        Err(v) => Err(v)
        Ok(pid) => Ok(Some(pid))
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
    List(elems, _, open_list, _) => {
      for elem in elems {
        match elem {
          Expr(e_raw) =>
            match unwrap_plan_parens(e_raw) {
              Unary(Default, _, esp) =>
                return Err(
                  bottom_err(
                    InvalidOp,
                    "preference mark not allowed at this position",
                    span=esp,
                  ),
                )
              _ => ()
            }
          _ => ()
        }
      }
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
    Selector(target, label, sel_span) => {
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
                    match self.imported_field_scope(full_path) {
                      Some((dep_scope, dep_owner)) =>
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
                              self.current_pkg_id = dep_owner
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
                      None => Ok(None)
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
                access_span=selector_label_span(sel_span, label),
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
                access_span=selector_label_span(sel_span, label),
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
              access_span=index.span(),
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
            access_span=index.span(),
            demand=OperandIndex,
          )
        _ =>
          match self.active_host_target(scope, target) {
            Err(v) => Err(v)
            Ok(Some(active)) => {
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
              let slot_ref : HostSlotRef = {
                host_binding: active.binding,
                segment: HostSlotDynamicKey(key_pid),
                access_span: Some(index.span()),
                view_generation: active.view_generation,
                selection_identity: active.selection_identity,
              }
              match self.alloc_plan(PHostSlot(slot_ref)) {
                Err(v) => Err(v)
                Ok(pid) => Ok(Some(pid))
              }
            }
            Ok(None) =>
              match
                self.plan_operand_with_boundary(scope, target, visited, cache) {
                Err(v) => Err(v)
                Ok(None) => Ok(None)
                Ok(Some(op)) =>
                  match self.admit_planned_operand(op, OperandIndex) {
                    OperandWaiting => {
                      self.plan_pending = true
                      Ok(None)
                    }
                    OperandFailed(v) =>
                      match self.plan_operand_failure(v) {
                        Err(v) => Err(v)
                        Ok(pid) => Ok(Some(pid))
                      }
                    OperandReady(tpid) => {
                      let key_pid = match
                        self.plan_term_for_expr_inner(
                          scope, index, visited, cache,
                        ) {
                        Err(v) => return Err(v)
                        Ok(Some(kpid)) => kpid
                        Ok(None) =>
                          match self.alloc_plan(PExpr(scope, index)) {
                            Err(v) => return Err(v)
                            Ok(kpid) => kpid
                          }
                      }
                      match
                        self.plan_make_projection(
                          tpid,
                          PlanPathDynamic(key_pid),
                          cache,
                        ) {
                        Err(v) => Err(v)
                        Ok(proj) => Ok(Some(proj))
                      }
                    }
                  }
              }
          }
      }
    Slice(target, low, high, _) => {
      let target_pid = match
        self.plan_operand_with_boundary(scope, target, visited, cache) {
        Err(v) => return Err(v)
        Ok(None) => return Ok(None)
        Ok(Some(op)) =>
          match self.admit_planned_operand(op, OperandSlice) {
            OperandReady(pid) => pid
            OperandWaiting => {
              self.plan_pending = true
              return Ok(None)
            }
            OperandFailed(v) =>
              return match self.plan_operand_failure(v) {
                Err(v) => Err(v)
                Ok(pid) => Ok(Some(pid))
              }
          }
      }
      let low_pid : Int32? = match low {
        None => None
        Some(e) =>
          match self.plan_or_expr(scope, e, cache) {
            Err(v) => return Err(v)
            Ok(pid) => Some(pid)
          }
      }
      let high_pid : Int32? = match high {
        None => None
        Some(e) =>
          match self.plan_or_expr(scope, e, cache) {
            Err(v) => return Err(v)
            Ok(pid) => Some(pid)
          }
      }
      match self.alloc_plan(PListSlice(target_pid, low_pid, high_pid)) {
        Err(v) => Err(v)
        Ok(id) => Ok(Some(id))
      }
    }
    Ident(name, kind, _) => {
      if kind == Regular && name.has_prefix("__") {
        return Ok(None)
      }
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
          if sc.list_consumed_bindings.get(name) is Some(path) {
            return match self.list_consumed_plan(sc, path) {
              Ok(pid) => Ok(Some(pid))
              Err(v) => Err(v)
            }
          }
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
                        Ok(bid) => {
                          if find_field_group(field_scope, tkind, tname)
                            is Some(group) {
                            self.plan_list_bindings.set(
                              bid,
                              (field_scope, group),
                            )
                          }
                          Ok(Some(bid))
                        }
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
                self.plan_operand_for_demand(
                  lb.decl_scope,
                  lb.expr,
                  next_visited,
                  cache,
                  OperandLetBinding,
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
                Ok(bid) => {
                  if find_field_group(sc, kind, name) is Some(group) {
                    self.plan_list_bindings.set(bid, (sc, group))
                  }
                  Ok(Some(bid))
                }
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
      if args.length() == 1 && plan_prelude_call(scope, callee, "close") {
        match self.plan_builtin_close(scope, args[0], span, visited, cache) {
          Err(v) => Err(v)
          Ok(pid) => Ok(Some(pid))
        }
      } else if args.length() == 1 && plan_prelude_call(scope, callee, "and") {
        self.plan_builtin_and_or(scope, true, args[0], visited, cache)
      } else if args.length() == 1 && plan_prelude_call(scope, callee, "or") {
        self.plan_builtin_and_or(scope, false, args[0], visited, cache)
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
  preserve_elements~ : Bool = false,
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
      PBinding(inner, _) =>
        if preserve_elements &&
          (
            self.list_origin_projection_ids.contains(id) ||
            self.list_read_frames.any(fn(f) { f.origin_parts.contains(id) })
          ) {
          match self.plan_nodes[self.plan_unwrap_bindings(inner)] {
            PStruct(_)
            | PClosed(_, _)
            | PShallowClosed(_, _)
            | PConjunction(_) => out.push(id)
            _ => stack.push(inner)
          }
        } else {
          stack.push(inner)
        }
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
fn Evaluator::plan_slot_group_entries_terms(
  self : Evaluator,
  group : FieldGroup,
  active_override : Int32?,
  empty_waiting : Bool,
) -> ProjectionResult {
  let ids : Array[Int32] = []
  let cache : Map[String, Int32] = Map([])
  let saved_active = self.plan_active_instance_id
  match active_override {
    Some(id) => self.plan_active_instance_id = id
    None => ()
  }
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
  match active_override {
    Some(_) => self.plan_active_instance_id = saved_active
    None => ()
  }
  match failure {
    Some(v) => return ProjectionFailed(v)
    None => ()
  }
  if ids.is_empty() {
    if empty_waiting {
      return ProjectionPending
    }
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
fn Evaluator::projection_slot_term(
  self : Evaluator,
  prep : PreparedInstance,
  si : Int32,
) -> ProjectionResult {
  let group = prep.slot_groups[si]
  if group.constraint == Optional {
    return ProjectionFailed(
      self.eval_bottom_failure(
        AbsentOptionalRead,
        UndefinedRef,
        "optional field `\{group.name}` is not present",
        origin_slot=group.name,
      ),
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
    return self.plan_slot_group_entries_terms(group, Some(prep.id), false)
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
priv enum ConstraintHeadOutcome {
  ConstraintHeadReady(Int32)
  ConstraintHeadWaiting
  ConstraintHeadFailed(Value)
}

///|
fn host_slot_segment_key(segment : HostSlotSegment) -> String {
  match segment {
    HostSlotField(key) => "F:" + field_key_cache_key(key)
    HostSlotDynamicKey(key_plan) => "K:" + key_plan.to_string()
  }
}

///|
fn constraint_head_guard_key(
  slot_ref : HostSlotRef,
  position : String,
) -> String {
  let binding = slot_ref.host_binding
  plan_encoded_key([
    "constraint_head",
    binding.host_id.to_string(),
    binding.owner_scope_id.to_string(),
    binding.owner_pkg.to_string(),
    binding.parent_host_id.to_string(),
    plan_ident_kind_tag(binding.key.kind),
    binding.key.name,
    binding.key.owner_pkg.to_string(),
    slot_ref.view_generation.to_string(),
    slot_ref.selection_identity,
    host_slot_segment_key(slot_ref.segment),
    position,
  ])
}

///|
fn host_slot_absent_error(slot_ref : HostSlotRef) -> Value {
  let field_name = match slot_ref.segment {
    HostSlotField(key) => key.name
    HostSlotDynamicKey(_) => ""
  }
  let message = if field_name.is_empty() {
    "projected field not found"
  } else {
    "undefined field: \{field_name}"
  }
  match slot_ref.access_span {
    Some(span) => bottom_err(UndefinedRef, message, span~)
    None => bottom_err(UndefinedRef, message)
  }
}

///|
fn Evaluator::resolve_constraint_head(
  self : Evaluator,
  plan_id : Int32,
) -> ConstraintHeadOutcome {
  self.resolve_constraint_head_at(plan_id, "")
}

///|
fn Evaluator::resolve_constraint_head_at(
  self : Evaluator,
  plan_id : Int32,
  position : String,
) -> ConstraintHeadOutcome {
  match self.budget.consume_step() {
    Err(e) =>
      return ConstraintHeadFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) =>
      return ConstraintHeadFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let saved_sel = self.plan_choice_selection
  let saved_req = self.plan_choice_request
  let saved_active = self.plan_active_instance_id
  let saved_pending = self.plan_pending
  let saved_pkg = self.current_pkg_id
  let saved_frames = self.host_frames.length()
  let entered : Array[String] = []
  let result = self.resolve_constraint_head_inner(plan_id, position, entered)
  for key in entered {
    self.plan_constraint_head_active.remove(key)
  }
  self.plan_choice_selection = saved_sel
  // Do not swallow a fresh choice request raised while resolving the head.
  match saved_req {
    Some(_) => self.plan_choice_request = saved_req
    None => ()
  }
  self.plan_active_instance_id = saved_active
  self.plan_pending = saved_pending
  self.current_pkg_id = saved_pkg
  while self.host_frames.length() > saved_frames {
    ignore(self.host_frames.pop())
  }
  self.budget.leave_depth()
  result
}

///|
fn Evaluator::resolve_constraint_head_inner(
  self : Evaluator,
  plan_id : Int32,
  position : String,
  entered : Array[String],
) -> ConstraintHeadOutcome {
  let max_steps = self.budget.limits().max_depth
  let mut steps = 0
  let mut cur = plan_id
  for ;; {
    steps += 1
    if steps > max_steps + 1 {
      return ConstraintHeadFailed(
        bottom_err(ResourceLimit, "constraint head resolution too deep"),
      )
    }
    match self.budget.consume_step() {
      Err(e) =>
        return ConstraintHeadFailed(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let mut head = cur
    for ;; {
      match self.plan_nodes[head] {
        PBinding(inner, _) => head = inner
        _ => break
      }
    }
    match self.plan_nodes[head] {
      PHostSlot(slot_ref) => {
        let key = constraint_head_guard_key(slot_ref, position)
        if self.plan_constraint_head_active.contains(key) {
          return ConstraintHeadWaiting
        }
        self.plan_constraint_head_active.set(key, true)
        entered.push(key)
        match self.resolve_host_slot_term(slot_ref) {
          ProjectionTerms(pid) => {
            cur = pid
            continue
          }
          ProjectionSlot(prep, si) =>
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) => {
                cur = pid
                continue
              }
              ProjectionPending => return ConstraintHeadWaiting
              ProjectionFailed(v) => return ConstraintHeadFailed(v)
              ProjectionAbsent =>
                return ConstraintHeadFailed(host_slot_absent_error(slot_ref))
              ProjectionUnsupported =>
                return ConstraintHeadFailed(
                  bottom_err(Incomplete, "incomplete host projection head"),
                )
              ProjectionSlot(_, _) => return ConstraintHeadWaiting
            }
          ProjectionPending => return ConstraintHeadWaiting
          ProjectionFailed(v) => return ConstraintHeadFailed(v)
          ProjectionAbsent =>
            return ConstraintHeadFailed(host_slot_absent_error(slot_ref))
          ProjectionUnsupported =>
            return ConstraintHeadFailed(
              bottom_err(Incomplete, "incomplete host projection head"),
            )
        }
      }
      _ => return ConstraintHeadReady(cur)
    }
  }
  ConstraintHeadWaiting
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
  read_frame~ : ListReadFrame? = None,
  read_prefix~ : Array[String] = [],
  capture~ : Array[String]? = None,
) -> ProjectionResult {
  let key = self.projection_active_key(target, path)
  match self.plan_projection_active.get(key) {
    Some(true) => return ProjectionPending
    _ => ()
  }
  self.plan_projection_active.set(key, true)
  let res = self.resolve_projection_from(
    target,
    path,
    0,
    read_frame~,
    read_prefix~,
    capture~,
  )
  self.plan_projection_active.set(key, false)
  res
}

///|
fn Evaluator::resolve_projection_from(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
  offset : Int32,
  source~ : ListOwnerContext? = None,
  read_frame~ : ListReadFrame? = None,
  read_prefix~ : Array[String] = [],
  capture~ : Array[String]? = None,
) -> ProjectionResult {
  match self.budget.consume_step() {
    Err(e) => return ProjectionFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return ProjectionFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = self.resolve_projection_at(
    target,
    path,
    offset,
    source~,
    read_frame~,
    read_prefix~,
    capture~,
  )
  self.budget.leave_depth()
  res
}

///|
fn Evaluator::resolve_projection_at(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
  offset : Int32,
  source~ : ListOwnerContext? = None,
  read_frame~ : ListReadFrame? = None,
  read_prefix~ : Array[String] = [],
  capture~ : Array[String]? = None,
) -> ProjectionResult {
  match self.budget.consume_step() {
    Err(e) => return ProjectionFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if offset >= path.length() {
    return ProjectionUnsupported
  }
  let seg = path[offset]
  let mut read_frame = read_frame
  let read_prefix = read_prefix
  if read_frame is None {
    read_frame = self.list_find_origin_frame(target)
  }
  let rest_empty = offset + 1 >= path.length()
  // Unwrap lexical bindings without losing the field that owns a list
  // comprehension. A let may forward a binding but does not own its basis.
  let mut owner = source
  let mut term = self.plan_unwrap_bindings(target)
  let mut binding = target
  while binding != term && self.plan_nodes[binding] is PBinding(inner, _) {
    if self.plan_list_bindings.get(binding) is Some((scope, group)) {
      owner = Some(self.make_list_owner_context(scope, group, None))
    }
    binding = inner
  }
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
        match
          self.resolve_projection(
            inner_target,
            inner_path,
            read_frame~,
            read_prefix~,
          ) {
          ProjectionTerms(pid) => {
            term = pid
            continue
          }
          ProjectionSlot(prep, si) => {
            owner = Some(
              self.make_list_owner_context(
                prep.slot_owner_scopes[si],
                prep.slot_groups[si],
                prep.host_binding,
              ),
            )
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) => {
                term = pid
                continue
              }
              other => return other
            }
          }
          other => return other
        }
      PHostSlot(_) =>
        match
          self.resolve_constraint_head_at(
            term,
            plan_projection_position_key(path, offset),
          ) {
          ConstraintHeadReady(pid) => {
            if pid == term {
              return ProjectionPending
            }
            term = pid
            continue
          }
          ConstraintHeadWaiting => return ProjectionPending
          ConstraintHeadFailed(v) => return ProjectionFailed(v)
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
      if capture is Some(xs) {
        xs.push(key.name)
      }
      match self.plan_struct_like_typed(term) {
        PlanStructLikeWaiting => return ProjectionPending
        PlanStructLikeFailed(v) => return ProjectionFailed(v)
        PlanStructLikeReady(false) =>
          if target_choice {
            return ProjectionFailed(
              bottom_err(InvalidOp, "cannot select field on non-struct target"),
            )
          } else {
            return ProjectionUnsupported
          }
        PlanStructLikeReady(true) => ()
      }
      let prep = match self.prepare_plan_instance_roots_typed([term]) {
        PreparedCheckPending => return ProjectionPending
        PreparedCheckErr(v, _) => return ProjectionFailed(v)
        PreparedCheckReady(p) => p
      }
      let key_text = field_key_cache_key(key)
      match prep.slot_index.get(key_text) {
        None => ProjectionAbsent
        Some(si) =>
          if prep.slot_groups[si].constraint == Optional {
            ProjectionFailed(
              self.eval_bottom_failure(
                AbsentOptionalRead,
                UndefinedRef,
                "optional field `\{key.name}` is not present",
                origin_slot=key.name,
              ),
            )
          } else if rest_empty {
            match read_frame {
              Some(frame) => {
                let path_names = list_path_add(read_prefix, key.name)
                self.list_read_record(frame, path_names)
                let skey = list_slot_key(prep.id, si)
                frame.slot_prefixes.set(skey, read_prefix.copy())
              }
              None => ()
            }
            ProjectionSlot(prep, si)
          } else {
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) =>
                self.resolve_projection_from(
                  pid,
                  path,
                  offset + 1,
                  source=Some(
                    self.make_list_owner_context(
                      prep.slot_owner_scopes[si],
                      prep.slot_groups[si],
                      prep.host_binding,
                    ),
                  ),
                  read_frame~,
                  read_prefix=list_path_add(read_prefix, key.name),
                  capture~,
                )
              other => other
            }
          }
      }
    }
    PlanPathIndex(idx) => {
      if capture is Some(xs) {
        xs.push(idx.to_string())
      }
      match
        self.resolve_effective_list(
          term,
          demand=EffectiveListDemandProjectionTarget,
          owner~,
        ) {
        EffectiveListReady(shape) => {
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
              self.resolve_projection_from(
                elem,
                path,
                offset + 1,
                read_frame~,
                read_prefix~,
                capture~,
              )
            }
          }
        }
        EffectiveListChoice(choice_pid) | EffectiveListEquivalent(choice_pid) =>
          self.project_structural_target_plan(choice_pid, path, offset)
        EffectiveListNeedChoice(v) => ProjectionFailed(v)
        EffectiveListWaiting => ProjectionPending
        EffectiveListFailed(v) => ProjectionFailed(v)
        EffectiveListNotList =>
          if target_choice {
            ProjectionFailed(
              bottom_err(InvalidOp, "cannot index non-list target"),
            )
          } else {
            ProjectionUnsupported
          }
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
                  self.resolve_projection_at(
                    term,
                    next_path,
                    offset,
                    read_frame~,
                    read_prefix~,
                    capture~,
                  )
                }
                Int(big) =>
                  match bigint_to_nonneg_int(big, 2147483647) {
                    Some(idx) => {
                      let next_path = path.copy()
                      next_path[offset] = PlanPathIndex(idx)
                      self.resolve_projection_at(
                        term,
                        next_path,
                        offset,
                        read_frame~,
                        read_prefix~,
                        capture~,
                      )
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
      | PListSlice(_, _, _)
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
      PHostSlot(_) =>
        match self.resolve_constraint_head(cur) {
          ConstraintHeadReady(pid2) =>
            if pid2 == cur {
              return Err(
                bottom_err(Incomplete, "incomplete host projection head"),
              )
            } else {
              work.push((pid2, depth + 1))
            }
          ConstraintHeadWaiting =>
            return Err(
              bottom_err(Incomplete, "incomplete host projection head"),
            )
          ConstraintHeadFailed(v) => return Err(v)
        }
      PProjection(target, path) =>
        match self.resolve_projection(target, path) {
          ProjectionTerms(pid2) => work.push((pid2, depth + 1))
          ProjectionSlot(prep, si) =>
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid2) => work.push((pid2, depth + 1))
              ProjectionPending =>
                return Err(
                  bottom_err(Incomplete, "incomplete host projection head"),
                )
              ProjectionFailed(v) => return Err(v)
              ProjectionAbsent | ProjectionUnsupported => return Ok(false)
              ProjectionSlot(_, _) =>
                return Err(
                  bottom_err(Incomplete, "incomplete host projection head"),
                )
            }
          ProjectionPending =>
            return Err(
              bottom_err(Incomplete, "incomplete host projection head"),
            )
          ProjectionFailed(v) => return Err(v)
          ProjectionAbsent | ProjectionUnsupported => return Ok(false)
        }
      PCloseArg(_) =>
        match self.demand_close_term(cur) {
          DemandCloseReady(pid2) => work.push((pid2, depth + 1))
          DemandCloseWaiting =>
            return Err(bottom_err(Incomplete, "incomplete close head"))
          DemandCloseFailed(v) => return Err(v)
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
          PConflict(_) => Ok(true)
          PHostSlot(_) =>
            match path[0] {
              PlanPathField(_) | PlanPathIndex(_) | PlanPathDynamic(_) =>
                Ok(true)
            }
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
    PHostSlot(_) => Ok(true)
    PConflict(_) => Ok(true)
    _ => Ok(false)
  }
}

///|
fn Evaluator::materialize_projection(
  self : Evaluator,
  target : Int32,
  path : Array[PlanPathSeg],
  host~ : HostBinding? = None,
) -> PlanOutcome {
  let original_target = target
  let captured = []
  let capture = if self.list_projection_origin(target) is Some(_) {
    Some(captured)
  } else {
    None
  }
  let target = match self.resolve_constraint_head(target) {
    ConstraintHeadWaiting => return PlanPending
    ConstraintHeadFailed(v) => return PlanReady(v, self.new_scope(None))
    ConstraintHeadReady(pid) => pid
  }
  let outcome = match self.resolve_projection(target, path, capture~) {
    ProjectionSlot(prep, si) => self.force_prepared_slot(prep, si)
    ProjectionTerms(pid) =>
      match
        self.list_resolved_projection_contrib(original_target, pid, captured) {
        Err(v) => PlanReady(v, self.new_scope(None))
        Ok(id) => self.materialize_plan_outcome(id, host~)
      }
    ProjectionAbsent =>
      PlanReady(
        self.eval_bottom_failure(
          MissingProjection,
          UndefinedRef,
          "projected field not found",
        ),
        self.new_scope(None),
      )
    ProjectionPending => PlanPending
    ProjectionFailed(v) => PlanReady(v, self.new_scope(None))
    ProjectionUnsupported =>
      match self.materialize_plan_outcome(target, host~) {
        PlanPending => PlanPending
        PlanReady(v, _) =>
          PlanReady(self.project_value_path(v, path), self.new_scope(None))
      }
  }
  self.list_check_materialized_projection(original_target, captured, outcome)
}

///|
// Map a distributed choice's already-compiled operand to contributing struct
// plans, without forcing an arm or reading any field value. This provenance is
// immutable for the allocated conjunction node. It never crosses evaluator
// sessions and does not identify evaluated Value instances.
fn Evaluator::collect_arc_participants(
  self : Evaluator,
  root : Int32,
  into : Map[Int32, Bool],
) -> Unit {
  let work = [root]
  let seen : Map[Int32, Bool] = Map([])
  while work.pop() is Some(pid) {
    if seen.contains(pid) {
      continue
    }
    seen.set(pid, true)
    match self.plan_nodes[pid] {
      PStruct(_) | PValue(Struct(_), _, _) => into.set(pid, true)
      PConjunction(children) =>
        for id in children {
          work.push(id)
        }
      PBinding(id, _) | PClosed(id, _) | PShallowClosed(id, _) => work.push(id)
      PSelectedHost(roots, _) =>
        for id in roots {
          work.push(id)
        }
      _ => ()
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
  match
    self.flatten_plan_conjunction_ids(terms, raw_flat, preserve_elements=true) {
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
  let mut flat : Array[Int32] = []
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
  let resolved_flat : Array[Int32] = []
  let mut head_changed = false
  for id in flat {
    match self.resolve_constraint_head(id) {
      ConstraintHeadReady(pid) => {
        if pid != id {
          head_changed = true
        }
        resolved_flat.push(pid)
      }
      ConstraintHeadWaiting => resolved_flat.push(id)
      ConstraintHeadFailed(v) =>
        match self.constraint_head_failure_plan(v) {
          Err(e) => return Err(e)
          Ok(pid) => {
            head_changed = true
            resolved_flat.push(pid)
          }
        }
    }
  }
  if head_changed {
    return self.normalize_meet(resolved_flat)
  }
  flat = resolved_flat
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
        PProjection(target, path) => {
          let captured = []
          let capture = if self.list_projection_origin(target) is Some(_) {
            Some(captured)
          } else {
            None
          }
          match self.resolve_projection(target, path, capture~) {
            ProjectionTerms(pid) => {
              let pid = match
                self.list_resolved_projection_contrib(target, pid, captured) {
                Ok(id) => id
                Err(v) => return Err(v)
              }
              let pid = match
                self.list_wrap_origin_projection(target, pid, captured) {
                Ok(p) => p
                Err(v) => return Err(v)
              }
              expanded.push(pid)
              if pid != id {
                changed = true
              }
            }
            ProjectionSlot(prep, si) =>
              match self.projection_slot_term(prep, si) {
                ProjectionTerms(pid) => {
                  let pid = match
                    self.list_resolved_projection_contrib(target, pid, captured) {
                    Ok(id) => id
                    Err(v) => return Err(v)
                  }
                  let pid = match
                    self.list_wrap_origin_projection(target, pid, captured) {
                    Ok(p) => p
                    Err(v) => return Err(v)
                  }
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
      if self.plan_nodes[result_pid] is PConjunction(_) {
        let early : Map[Int32, Bool] = Map([])
        let late : Map[Int32, Bool] = Map([])
        let mut cursor = 0
        for fi, pid in combo {
          if cursor < choice_positions.length() &&
            choice_positions[cursor] == fi {
            self.collect_arc_participants(pid, late)
            cursor += 1
          } else {
            self.collect_arc_participants(pid, early)
          }
        }
        for id in early.keys() {
          late.remove(id)
        }
        if !late.is_empty() && !early.is_empty() {
          self.plan_arc_choice_delay.set(result_pid, late)
        }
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
      | PListSlice(_, _, _)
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
fn Evaluator::constraint_head_failure_plan(
  self : Evaluator,
  failure : Value,
) -> Result[Int32, Value] {
  let errs = plan_failure_errors(failure)
  if has_resource_limit_error(errs) {
    return Err(Bottom(errs))
  }
  self.alloc_plan(PConflict(dedup_sorted_errors(errs)))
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
  match
    self.plan_operand_for_demand(scope, expr, [], cache, OperandConstraint) {
    Err(v) => Err(v)
    Ok(Some(id)) => Ok(id)
    Ok(None) => self.alloc_plan(PExpr(scope, expr))
  }
}

///|
priv enum PlanStructLikeOutcome {
  PlanStructLikeReady(Bool)
  PlanStructLikeWaiting
  PlanStructLikeFailed(Value)
}

///|
fn Evaluator::plan_struct_like_typed(
  self : Evaluator,
  plan_id : Int32,
) -> PlanStructLikeOutcome {
  let total = self.plan_nodes.length()
  while self.plan_node_class.length() < total {
    self.plan_node_class.push(0)
  }
  let cached = self.plan_node_class[plan_id]
  if cached == 1 {
    return PlanStructLikeReady(false)
  }
  if cached == 2 {
    return PlanStructLikeReady(true)
  }
  if cached == 3 {
    return PlanStructLikeFailed(
      bottom_err(ResourceLimit, "cyclic plan node graph"),
    )
  }
  let max_depth = self.budget.limits().max_depth
  let stack_nodes : Array[Int32] = [plan_id]
  let stack_next : Array[Int32] = [0]
  let touched : Array[Int32] = [plan_id]
  self.plan_node_class[plan_id] = 3
  let mut failure : Value? = None
  let mut waiting = false
  while stack_nodes.length() > 0 && failure is None && !waiting {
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
      | PListSlice(_, _, _)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_)
      | PChoice(_, _)
      | PListAndOr(_, _) => {
        self.plan_node_class[cur] = 1
        ignore(stack_nodes.pop())
        ignore(stack_next.pop())
      }
      PHostSlot(_) =>
        match self.resolve_constraint_head(cur) {
          ConstraintHeadReady(pid2) =>
            if pid2 == cur {
              waiting = true
            } else {
              match self.plan_struct_like_typed(pid2) {
                PlanStructLikeFailed(v) => failure = Some(v)
                PlanStructLikeWaiting => waiting = true
                PlanStructLikeReady(flag) => {
                  self.plan_node_class[cur] = if flag { 2 } else { 1 }
                  ignore(stack_nodes.pop())
                  ignore(stack_next.pop())
                }
              }
            }
          ConstraintHeadWaiting => waiting = true
          ConstraintHeadFailed(v) => failure = Some(v)
        }
      PProjection(_, _) | PCloseArg(_) => {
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
  if waiting || failure is Some(_) {
    for id in touched {
      if self.plan_node_class[id] == 3 {
        self.plan_node_class[id] = 0
      }
    }
  }
  match failure {
    Some(v) => PlanStructLikeFailed(v)
    None =>
      if waiting {
        PlanStructLikeWaiting
      } else {
        PlanStructLikeReady(self.plan_node_class[plan_id] == 2)
      }
  }
}

///|
fn Evaluator::plan_is_struct_like(
  self : Evaluator,
  plan_id : Int32,
) -> Result[Bool, Value] {
  match self.plan_struct_like_typed(plan_id) {
    PlanStructLikeReady(flag) => Ok(flag)
    PlanStructLikeWaiting =>
      Err(bottom_err(Incomplete, "incomplete host projection head"))
    PlanStructLikeFailed(v) => Err(v)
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
    PListSlice(_, _, _) => self.alloc_plan(PListClosed(plan_id))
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
    PHostSlot(_) =>
      match self.resolve_constraint_head(plan_id) {
        ConstraintHeadReady(pid) =>
          if pid == plan_id {
            Ok(plan_id)
          } else {
            self.close_plan(pid)
          }
        ConstraintHeadWaiting => Ok(plan_id)
        ConstraintHeadFailed(v) => Err(v)
      }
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
#cfg(false)
priv enum ListPreparation {
  ListShape(PreparedList)
  ListWaiting
  ListFailure(Value)
  NotAListPlan
}

///|

///|
/// Why the consumer needs the effective list. Structural resolution keeps the
/// original arms; the demand decides when a disjunctive list source may be
/// adjudicated (projection, iteration/slice operand, or final value).
priv enum EffectiveListDemand {
  EffectiveListDemandConstraint
  EffectiveListDemandEmbed
  EffectiveListDemandProjectionTarget
  EffectiveListDemandIteration
  EffectiveListDemandSliceOperand
  EffectiveListDemandFinalValue
}

///|
fn effective_list_demand_tag(demand : EffectiveListDemand) -> String {
  match demand {
    EffectiveListDemandConstraint => "constraint"
    EffectiveListDemandEmbed => "embed"
    EffectiveListDemandProjectionTarget => "projection"
    EffectiveListDemandIteration => "iteration"
    EffectiveListDemandSliceOperand => "slice"
    EffectiveListDemandFinalValue => "final"
  }
}

///|
fn effective_list_demand_preserves_arms(demand : EffectiveListDemand) -> Bool {
  match demand {
    EffectiveListDemandConstraint
    | EffectiveListDemandEmbed
    | EffectiveListDemandProjectionTarget
    | EffectiveListDemandFinalValue => true
    EffectiveListDemandIteration | EffectiveListDemandSliceOperand => false
  }
}

///|
priv enum EffectiveListOutcome {
  EffectiveListReady(PreparedList)
  EffectiveListChoice(Int32)
  EffectiveListEquivalent(Int32)
  EffectiveListNeedChoice(Value)
  EffectiveListWaiting
  EffectiveListFailed(Value)
  EffectiveListNotList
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
#cfg(false)
fn Evaluator::prepare_list(self : Evaluator, pid : Int32) -> ListPreparation {
  match self.resolve_effective_list(pid, demand=EffectiveListDemandFinalValue) {
    EffectiveListReady(shape) => ListShape(shape)
    EffectiveListChoice(_) | EffectiveListEquivalent(_) => NotAListPlan
    EffectiveListNeedChoice(_) => NotAListPlan
    EffectiveListWaiting => ListWaiting
    EffectiveListFailed(v) => ListFailure(v)
    EffectiveListNotList => NotAListPlan
  }
}

///|
fn Evaluator::current_host_view_generation(self : Evaluator) -> Int32 {
  let mut i = self.host_frames.length()
  while i > 0 {
    i -= 1
    match self.host_frames[i].env {
      Some(env) => return env.view_generation
      None => ()
    }
  }
  0
}

///|
fn Evaluator::effective_list_cache_key(
  self : Evaluator,
  id : Int32,
  demand : EffectiveListDemand,
) -> String {
  plan_encoded_key([
    id.to_string(),
    self.plan_active_instance_id.to_string(),
    self.current_pkg_id.to_string(),
    plan_selection_key(plan_selection_pairs(self.plan_choice_selection)),
    self.current_host_view_generation().to_string(),
    effective_list_demand_tag(demand),
  ])
}

///|
fn Evaluator::resolve_effective_list(
  self : Evaluator,
  pid : Int32,
  demand~ : EffectiveListDemand = EffectiveListDemandFinalValue,
  owner~ : ListOwnerContext? = None,
  preparation~ : ListPreparationContext? = None,
) -> EffectiveListOutcome {
  let id = self.plan_unwrap_bindings(pid)
  match self.budget.consume_step() {
    Err(e) => return EffectiveListFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let base_key = self.effective_list_cache_key(id, demand)
  let guard_key = match preparation {
    Some(prep) => "LP:" + prep.preparation_id.to_string() + ":" + base_key
    None =>
      match owner {
        Some(ow) => "LO:" + list_owner_cache_tag(ow) + ":" + base_key
        None => base_key
      }
  }
  match preparation {
    Some(prep) =>
      match prep.cache.get(base_key) {
        Some(outcome) => return outcome
        None => ()
      }
    None =>
      if owner is None {
        match self.effective_list_cache.get(base_key) {
          Some(outcome) => return outcome
          None => ()
        }
      } else {
        ()
      }
  }
  match preparation {
    Some(prep) =>
      if prep.building.contains(base_key) {
        return EffectiveListWaiting
      }
    None =>
      if self.effective_list_building.contains(guard_key) {
        return EffectiveListWaiting
      }
  }
  match self.budget.enter_depth() {
    Err(e) => return EffectiveListFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match preparation {
    Some(prep) => prep.building.set(base_key, true)
    None => self.effective_list_building.set(guard_key, true)
  }
  let saved_pending = self.plan_pending
  self.plan_pending = false
  let raw = self.resolve_effective_list_inner(id, demand, owner, preparation)
  let hit_pending = self.plan_pending
  self.plan_pending = saved_pending
  match preparation {
    Some(prep) => prep.building.remove(base_key)
    None => self.effective_list_building.remove(guard_key)
  }
  self.budget.leave_depth()
  let outcome = match raw {
    EffectiveListFailed(v) =>
      if plan_embed_value_is_resource_error(v) {
        raw
      } else if hit_pending {
        EffectiveListWaiting
      } else {
        raw
      }
    _ => if hit_pending { EffectiveListWaiting } else { raw }
  }
  match outcome {
    EffectiveListReady(_)
    | EffectiveListChoice(_)
    | EffectiveListEquivalent(_) =>
      match preparation {
        Some(prep) => prep.cache.set(base_key, outcome)
        None =>
          if owner is None {
            self.effective_list_cache.set(base_key, outcome)
          }
      }
    _ => ()
  }
  outcome
}

///|
priv enum PlanChoiceMapLeaf {
  ChoiceMapLeafReady(Int32)
  ChoiceMapLeafWaiting
  ChoiceMapLeafFailed(Value)
}

///|
priv enum PlanChoiceMapOutcome {
  ChoiceMapWaiting
  ChoiceMapFailed(Value)
  ChoiceMapReady(Int32)
}

///|
fn Evaluator::map_choice_tree_plans(
  self : Evaluator,
  pid : Int32,
  f : (Int32) -> PlanChoiceMapLeaf,
  depth : Int32,
) -> PlanChoiceMapOutcome {
  match self.budget.consume_step() {
    Err(e) => return ChoiceMapFailed(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return ChoiceMapFailed(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PChoice(arms, had_default) => {
      let meta = self.ensure_choice_meta(cur, arms, had_default)
      let new_arms : Array[PlanChoiceArm] = []
      for arm in arms {
        let arm_unwrapped = self.plan_unwrap_bindings(arm.plan)
        let arm_is_choice = match self.plan_nodes[arm_unwrapped] {
          PChoice(_, _) => true
          _ => false
        }
        let leaf = if arm_is_choice {
          match self.map_choice_tree_plans(arm.plan, f, depth + 1) {
            ChoiceMapWaiting => return ChoiceMapWaiting
            ChoiceMapFailed(v) => return ChoiceMapFailed(v)
            ChoiceMapReady(id) => ChoiceMapLeafReady(id)
          }
        } else {
          f(arm.plan)
        }
        match leaf {
          ChoiceMapLeafWaiting => return ChoiceMapWaiting
          ChoiceMapLeafFailed(v) =>
            if plan_embed_value_is_resource_error(v) {
              return ChoiceMapFailed(v)
            } else {
              match self.alloc_plan(PConflict(plan_failure_errors(v))) {
                Err(e) => return ChoiceMapFailed(e)
                Ok(cid) =>
                  new_arms.push({ plan: cid, is_default: arm.is_default, })
              }
            }
          ChoiceMapLeafReady(id) =>
            new_arms.push({ plan: id, is_default: arm.is_default, })
        }
      }
      match self.alloc_plan(PChoice(new_arms, had_default)) {
        Err(v) => ChoiceMapFailed(v)
        Ok(npid) => {
          self.plan_choice_meta.set(npid, {
            groups: meta.groups.copy(),
            arm_decisions: meta.arm_decisions.copy(),
          })
          ChoiceMapReady(npid)
        }
      }
    }
    _ =>
      match f(cur) {
        ChoiceMapLeafWaiting => ChoiceMapWaiting
        ChoiceMapLeafFailed(v) => ChoiceMapFailed(v)
        ChoiceMapLeafReady(id) => ChoiceMapReady(id)
      }
  }
}

///|
fn effective_list_mapped_choice_outcome(
  pid : Int32,
  demand : EffectiveListDemand,
) -> EffectiveListOutcome {
  match demand {
    EffectiveListDemandIteration | EffectiveListDemandSliceOperand =>
      EffectiveListEquivalent(pid)
    _ => EffectiveListChoice(pid)
  }
}

///|
fn Evaluator::map_choice_list_slice_plan(
  self : Evaluator,
  choice_pid : Int32,
  low_opt : Int32?,
  high_opt : Int32?,
) -> EffectiveListOutcome {
  match
    self.map_choice_tree_plans(
      choice_pid,
      fn(arm) {
        match self.alloc_plan(PListSlice(arm, low_opt, high_opt)) {
          Err(v) => ChoiceMapLeafFailed(v)
          Ok(id) => ChoiceMapLeafReady(id)
        }
      },
      0,
    ) {
    ChoiceMapWaiting => EffectiveListWaiting
    ChoiceMapFailed(v) => EffectiveListFailed(v)
    ChoiceMapReady(id) => EffectiveListChoice(id)
  }
}

///|
fn Evaluator::map_choice_list_closed_plan(
  self : Evaluator,
  choice_pid : Int32,
) -> EffectiveListOutcome {
  match
    self.map_choice_tree_plans(
      choice_pid,
      fn(arm) {
        match self.alloc_plan(PListClosed(arm)) {
          Err(v) => ChoiceMapLeafFailed(v)
          Ok(id) => ChoiceMapLeafReady(id)
        }
      },
      0,
    ) {
    ChoiceMapWaiting => EffectiveListWaiting
    ChoiceMapFailed(v) => EffectiveListFailed(v)
    ChoiceMapReady(id) => EffectiveListChoice(id)
  }
}

///|
fn plan_value_is_unresolved_disjunction(v : Value) -> Bool {
  match v {
    Bottom(errs) => {
      let mut found = false
      for e in errs {
        if e.kind == Incomplete && e.message.contains("unresolved disjunction") {
          found = true
        }
      }
      found
    }
    _ => false
  }
}

///|
fn Evaluator::rebuild_equivalent_choice(
  self : Evaluator,
  choice_id : Int32,
  candidates : Array[EffectiveCandidate],
  had_default : Bool,
) -> Result[Int32, Value] {
  let cur = self.plan_unwrap_bindings(choice_id)
  let (arms, node_had) = match self.plan_nodes[cur] {
    PChoice(arms, had) => (arms, had)
    _ => return Ok(choice_id)
  }
  let meta = self.ensure_choice_meta(cur, arms, node_had)
  let winning : Array[Int32] = []
  for cand in candidates {
    match self.candidate_origin_plan(cand.origin) {
      Ok(pid) => winning.push(pid)
      Err(v) => return Err(v)
    }
  }
  let kept : Array[Int32] = []
  for i, arm in arms {
    let au = self.plan_unwrap_bindings(arm.plan)
    let mut hit = false
    for w in winning {
      if au == self.plan_unwrap_bindings(w) {
        hit = true
      }
    }
    if hit {
      kept.push(i)
    }
  }
  let new_arms : Array[PlanChoiceArm] = []
  let new_decisions : Array[Array[PlanChoiceDecision]] = []
  if kept.is_empty() {
    let mut any_def = node_had || had_default
    for i, cand in candidates {
      let pid = winning[i]
      let is_default = cand.status is PlanPrefPreferred
      if is_default {
        any_def = true
      }
      new_arms.push({ plan: pid, is_default, })
      new_decisions.push([
        {
          group: 0,
          selected_default: is_default,
          selected_has_mark: self.plan_choice_has_explicit_mark(pid),
        },
      ])
    }
    match self.alloc_plan(PChoice(new_arms, any_def)) {
      Err(v) => Err(v)
      Ok(pid) => {
        let new_meta : PlanChoiceMeta = {
          groups: [{ had_default: any_def, }],
          arm_decisions: new_decisions,
        }
        self.plan_choice_meta.set(pid, new_meta)
        Ok(pid)
      }
    }
  } else {
    let mut any_def = node_had || had_default
    for idx in kept {
      let arm = arms[idx]
      if arm.is_default {
        any_def = true
      }
      new_arms.push(arm)
      if idx < meta.arm_decisions.length() {
        new_decisions.push(meta.arm_decisions[idx].copy())
      } else {
        new_decisions.push([
          {
            group: 0,
            selected_default: arm.is_default,
            selected_has_mark: self.plan_choice_has_explicit_mark(arm.plan),
          },
        ])
      }
    }
    match self.alloc_plan(PChoice(new_arms, any_def)) {
      Err(v) => Err(v)
      Ok(pid) => {
        let groups = if meta.groups.is_empty() {
          [{ had_default: any_def, }]
        } else {
          meta.groups.copy()
        }
        self.plan_choice_meta.set(pid, { groups, arm_decisions: new_decisions, })
        Ok(pid)
      }
    }
  }
}

///|
fn Evaluator::adjudicate_effective_list_choice(
  self : Evaluator,
  choice_id : Int32,
  demand : EffectiveListDemand,
  owner~ : ListOwnerContext? = None,
  preparation~ : ListPreparationContext? = None,
) -> EffectiveListOutcome {
  let cur = self.plan_unwrap_bindings(choice_id)
  match self.plan_nodes[cur] {
    PChoice(_, _) => ()
    _ => return self.resolve_effective_list(cur, demand~, owner~, preparation~)
  }
  let list_like = match self.plan_is_list_like(cur) {
    Err(v) => return EffectiveListFailed(v)
    Ok(flag) => flag
  }
  if !list_like {
    return EffectiveListNotList
  }
  if effective_list_demand_preserves_arms(demand) {
    return EffectiveListChoice(cur)
  }
  match self.resolve_selector_target(cur, PlanSelectForListOperand, owner~) {
    SelectorTargetSelected(pid) =>
      if self.plan_unwrap_bindings(pid) == cur {
        EffectiveListWaiting
      } else {
        self.resolve_effective_list(pid, demand~, owner~, preparation~)
      }
    SelectorTargetEquivalent(candidates, had_default) =>
      match self.rebuild_equivalent_choice(cur, candidates, had_default) {
        Err(v) => EffectiveListFailed(v)
        Ok(pid) => EffectiveListEquivalent(pid)
      }
    SelectorTargetPending => EffectiveListWaiting
    SelectorTargetFailed(v) =>
      if plan_value_is_unresolved_disjunction(v) {
        EffectiveListNeedChoice(v)
      } else {
        EffectiveListFailed(v)
      }
  }
}

///|
fn Evaluator::slice_effective_list_shape(
  self : Evaluator,
  shape : PreparedList,
  low_opt : Int32?,
  high_opt : Int32?,
) -> EffectiveListOutcome {
  let len = shape.positions.length()
  let lo = match low_opt {
    None => 0
    Some(pid) =>
      match self.materialize_plan_outcome(pid) {
        PlanPending => return EffectiveListWaiting
        PlanReady(v, _) =>
          match v {
            Bottom(errs) => return EffectiveListFailed(Bottom(errs))
            Int(n) =>
              match bigint_to_nonneg_int(n, len) {
                Some(x) => x
                None =>
                  return EffectiveListFailed(
                    bottom_err(
                      InvalidOp,
                      "slice lower bound \{n} out of range [0:\{len}]",
                    ),
                  )
              }
            _ =>
              return EffectiveListFailed(
                bottom_err(
                  if is_concrete_value(v) {
                    InvalidOp
                  } else {
                    Incomplete
                  },
                  "slice lower bound must be an integer",
                ),
              )
          }
      }
  }
  let hi = match high_opt {
    None => len
    Some(pid) =>
      match self.materialize_plan_outcome(pid) {
        PlanPending => return EffectiveListWaiting
        PlanReady(v, _) =>
          match v {
            Bottom(errs) => return EffectiveListFailed(Bottom(errs))
            Int(n) =>
              match bigint_to_nonneg_int(n, len) {
                Some(x) => x
                None =>
                  return EffectiveListFailed(
                    bottom_err(
                      InvalidOp,
                      "slice upper bound \{n} out of range [0:\{len}]",
                    ),
                  )
              }
            _ =>
              return EffectiveListFailed(
                bottom_err(
                  if is_concrete_value(v) {
                    InvalidOp
                  } else {
                    Incomplete
                  },
                  "slice upper bound must be an integer",
                ),
              )
          }
      }
  }
  if lo > hi {
    return EffectiveListFailed(
      bottom_err(InvalidOp, "invalid slice bounds [\{lo}:\{hi}]"),
    )
  }
  let positions : Array[Int32] = []
  for i in lo..<hi {
    positions.push(shape.positions[i])
  }
  EffectiveListReady({ positions, tails: [], open_list: false, })
}

///|
fn Evaluator::meet_prepared_list_shapes(
  self : Evaluator,
  shapes : Array[PreparedList],
) -> EffectiveListOutcome {
  let mut min_len = 0
  let mut exact = -1
  for shape in shapes {
    let n = shape.positions.length()
    if n > min_len {
      min_len = n
    }
    if !shape.open_list {
      if exact < 0 || n < exact {
        exact = n
      }
    }
  }
  if exact >= 0 && exact < min_len {
    return EffectiveListFailed(
      bottom_err(
        ValueConflict,
        "incompatible list lengths: \{exact} and \{min_len}",
      ),
    )
  }
  let positions : Array[Int32] = []
  for i in 0..<min_len {
    let terms : Array[Int32] = []
    for shape in shapes {
      match self.budget.consume_step() {
        Err(e) =>
          return EffectiveListFailed(bottom_err(ResourceLimit, e.message()))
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
      Err(v) => return EffectiveListFailed(v)
      Ok(id) => positions.push(id)
    }
  }
  let tails : Array[Int32] = []
  if exact < 0 {
    for shape in shapes {
      for t in shape.tails {
        tails.push(t)
      }
    }
  }
  EffectiveListReady({ positions, tails, open_list: exact < 0, })
}

///|
fn Evaluator::meet_effective_list_ids(
  self : Evaluator,
  ids : Array[Int32],
  demand : EffectiveListDemand,
) -> EffectiveListOutcome {
  if ids.is_empty() {
    return EffectiveListReady({ positions: [], tails: [], open_list: true, })
  }
  let shapes : Array[PreparedList] = []
  let meet_terms : Array[Int32] = []
  let mut has_choice = false
  for pid in ids {
    match self.budget.consume_step() {
      Err(e) =>
        return EffectiveListFailed(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match
      self.resolve_effective_list(pid, demand=EffectiveListDemandConstraint) {
      EffectiveListReady(shape) => {
        shapes.push(shape)
        meet_terms.push(pid)
      }
      EffectiveListChoice(choice_pid) => {
        has_choice = true
        meet_terms.push(choice_pid)
      }
      EffectiveListEquivalent(eq_pid) => {
        has_choice = true
        meet_terms.push(eq_pid)
      }
      EffectiveListNeedChoice(v) => return EffectiveListNeedChoice(v)
      EffectiveListWaiting => return EffectiveListWaiting
      EffectiveListFailed(v) => return EffectiveListFailed(v)
      EffectiveListNotList => return EffectiveListNotList
    }
  }
  if !has_choice {
    return self.meet_prepared_list_shapes(shapes)
  }
  match self.normalize_meet(meet_terms) {
    Err(v) => EffectiveListFailed(v)
    Ok(npid) => {
      let cur = self.plan_unwrap_bindings(npid)
      match self.plan_nodes[cur] {
        PChoice(_, _) => self.adjudicate_effective_list_choice(cur, demand)
        PConflict(errs) => EffectiveListFailed(Bottom(errs))
        _ => self.resolve_effective_list(cur, demand~)
      }
    }
  }
}

///|
fn Evaluator::resolve_conjunction_effective_list(
  self : Evaluator,
  ids : Array[Int32],
  demand : EffectiveListDemand,
  owner : ListOwnerContext?,
  preparation : ListPreparationContext?,
) -> EffectiveListOutcome {
  let flat : Array[Int32] = []
  match self.flatten_plan_conjunction_ids(ids, flat) {
    Err(v) => return EffectiveListFailed(v)
    Ok(_) => ()
  }
  let mut shape : ContributionShape = ContributionNoContribution
  let struct_roots : Array[Int32] = []
  let list_ids : Array[Int32] = []
  let transparent_ids : Array[Int32] = []
  for raw_id in flat {
    match self.budget.consume_step() {
      Err(e) =>
        return EffectiveListFailed(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let cur = match self.resolve_constraint_head_at(raw_id, "effective_conj") {
      ConstraintHeadWaiting => return EffectiveListWaiting
      ConstraintHeadFailed(v) => return EffectiveListFailed(v)
      ConstraintHeadReady(pid) => self.plan_unwrap_bindings(pid)
    }
    match self.plan_nodes[cur] {
      PTop => ()
      PConjunction(_) => ()
      PConflict(errs) => return EffectiveListFailed(Bottom(errs))
      PStruct(_)
      | PValue(Struct(_), _, _)
      | PClosed(_, _)
      | PShallowClosed(_, _) => struct_roots.push(cur)
      PList(_)
      | PListTemplate(_, _, _)
      | PListSources(_)
      | PListClosed(_)
      | PListSlice(_, _, _)
      | PValue(List(_), _, _) => list_ids.push(cur)
      PChoice(_, _) =>
        match
          self.resolve_effective_list(
            cur,
            demand=EffectiveListDemandConstraint,
            owner~,
            preparation~,
          ) {
          EffectiveListReady(_)
          | EffectiveListChoice(_)
          | EffectiveListEquivalent(_) => list_ids.push(cur)
          EffectiveListNeedChoice(_) => list_ids.push(cur)
          EffectiveListWaiting => return EffectiveListWaiting
          EffectiveListFailed(v) => return EffectiveListFailed(v)
          EffectiveListNotList =>
            shape = combine_contribution_shape(
              shape,
              ContributionOtherConstraint,
            )
        }
      PProjection(_, _) | PHostSlot(_) | PCloseArg(_) | PListAndOr(_, _) =>
        match
          self.resolve_effective_list(cur, demand=EffectiveListDemandConstraint) {
          EffectiveListReady(_)
          | EffectiveListChoice(_)
          | EffectiveListEquivalent(_) => list_ids.push(cur)
          EffectiveListNeedChoice(_) => list_ids.push(cur)
          EffectiveListWaiting => return EffectiveListWaiting
          EffectiveListFailed(v) => return EffectiveListFailed(v)
          EffectiveListNotList =>
            shape = combine_contribution_shape(
              shape,
              ContributionOtherConstraint,
            )
        }
      PValue(_, _, _) =>
        shape = combine_contribution_shape(
          shape,
          ContributionScalarContribution,
        )
      PExpr(_, _) | PExprClose(_, _) | PSelectedHost(_, _) | PBinding(_, _) =>
        transparent_ids.push(cur)
    }
  }
  if !list_ids.is_empty() && !transparent_ids.is_empty() {
    for tid in transparent_ids {
      match self.materialize_plan_outcome(tid) {
        PlanPending => return EffectiveListWaiting
        PlanReady(v, _) =>
          match v {
            Top => ()
            Bottom(errs) => return EffectiveListFailed(Bottom(errs))
            _ => return EffectiveListNotList
          }
      }
    }
  }
  if !struct_roots.is_empty() {
    match self.prepare_plan_instance_roots_typed(struct_roots) {
      PreparedCheckPending => return EffectiveListWaiting
      PreparedCheckErr(v, _) => return EffectiveListFailed(v)
      PreparedCheckReady(prep) =>
        if prep.effective_lists_only {
          for term in prep.embed_lists {
            list_ids.push(term)
          }
        } else if prep.inert_conditional_struct {
          ()
        } else {
          shape = combine_contribution_shape(shape, ContributionExplicitStruct)
        }
    }
  }
  match shape {
    ContributionFailed(v) => return EffectiveListFailed(v)
    ContributionPending => return EffectiveListWaiting
    _ => ()
  }
  if !list_ids.is_empty() {
    let with_list = combine_contribution_shape(
      shape,
      ContributionTransparentList,
    )
    match with_list {
      ContributionFailed(v) => EffectiveListFailed(v)
      ContributionPending => EffectiveListWaiting
      ContributionTransparentList =>
        match owner {
          Some(ow) =>
            self.resolve_owned_list_sources(list_ids, demand, ow, preparation)
          None => self.meet_effective_list_ids(list_ids, demand)
        }
      _ => EffectiveListNotList
    }
  } else {
    EffectiveListNotList
  }
}

///|
fn effective_list_map_choice_result(
  outcome : EffectiveListOutcome,
  demand : EffectiveListDemand,
) -> EffectiveListOutcome {
  match outcome {
    EffectiveListChoice(pid) | EffectiveListEquivalent(pid) =>
      effective_list_mapped_choice_outcome(pid, demand)
    other => other
  }
}

///|
fn Evaluator::resolve_effective_list_inner(
  self : Evaluator,
  id : Int32,
  demand : EffectiveListDemand,
  owner : ListOwnerContext?,
  preparation : ListPreparationContext?,
) -> EffectiveListOutcome {
  let head = match self.resolve_constraint_head_at(id, "effective_list") {
    ConstraintHeadWaiting => return EffectiveListWaiting
    ConstraintHeadFailed(v) => return EffectiveListFailed(v)
    ConstraintHeadReady(pid) => pid
  }
  if self.plan_unwrap_bindings(head) != id {
    return self.resolve_effective_list(head, demand~, owner~, preparation~)
  }
  match self.plan_nodes[id] {
    PList(positions) =>
      EffectiveListReady({ positions, tails: [], open_list: false, })
    PListTemplate(scope, expr, pkg) => {
      guard expr is List(elems, tail, open_list, _) else {
        return EffectiveListNotList
      }
      let owned_self = match owner {
        Some(ow) =>
          match preparation {
            Some(_) => false
            None =>
              match self.classify_template_list_role(scope, expr, ow) {
                Err(v) => return EffectiveListFailed(v)
                Ok(role) => role is DirectSelfTemplate
              }
          }
        None => false
      }
      if owned_self {
        match owner {
          Some(ow) =>
            return self.resolve_owned_list_sources([id], demand, ow, None)
          None => ()
        }
      }
      let saved = self.current_pkg_id
      self.current_pkg_id = pkg
      let res = self.expand_list_template(
        scope,
        elems,
        tail,
        open_list,
        preparation~,
      )
      self.current_pkg_id = saved
      match res {
        Ok(outcome) =>
          match outcome {
            EffectiveListChoice(choice_pid) =>
              if effective_list_demand_preserves_arms(demand) {
                outcome
              } else {
                self.adjudicate_effective_list_choice(
                  choice_pid,
                  demand,
                  owner~,
                  preparation~,
                )
              }
            EffectiveListEquivalent(choice_pid) =>
              if effective_list_demand_preserves_arms(demand) {
                EffectiveListChoice(choice_pid)
              } else {
                outcome
              }
            _ => outcome
          }
        Err(v) => EffectiveListFailed(v)
      }
    }
    PListSources(ids) =>
      match owner {
        Some(ow) =>
          self.resolve_owned_list_sources(ids, demand, ow, preparation)
        None => self.meet_effective_list_ids(ids, demand)
      }
    PListSlice(target, low_opt, high_opt) =>
      match
        self.resolve_effective_list(
          target,
          demand=EffectiveListDemandSliceOperand,
          owner~,
          preparation~,
        ) {
        EffectiveListReady(shape) =>
          self.slice_effective_list_shape(shape, low_opt, high_opt)
        EffectiveListChoice(choice_pid) | EffectiveListEquivalent(choice_pid) =>
          effective_list_map_choice_result(
            self.map_choice_list_slice_plan(choice_pid, low_opt, high_opt),
            demand,
          )
        EffectiveListNeedChoice(_) =>
          EffectiveListFailed(
            bottom_err(Incomplete, "non-concrete slice subject"),
          )
        EffectiveListWaiting => EffectiveListWaiting
        EffectiveListFailed(v) => EffectiveListFailed(v)
        EffectiveListNotList => EffectiveListNotList
      }
    PListClosed(inner) =>
      match
        self.resolve_effective_list(
          inner,
          demand=EffectiveListDemandSliceOperand,
          owner~,
          preparation~,
        ) {
        EffectiveListReady(shape) => {
          let positions : Array[Int32] = []
          let tails : Array[Int32] = []
          for pair in [(shape.positions, positions), (shape.tails, tails)] {
            for term in pair.0 {
              match self.close_plan(term) {
                Ok(child) => pair.1.push(child)
                Err(v) => return EffectiveListFailed(v)
              }
            }
          }
          EffectiveListReady({ positions, tails, open_list: shape.open_list, })
        }
        EffectiveListChoice(choice_pid) | EffectiveListEquivalent(choice_pid) =>
          effective_list_map_choice_result(
            self.map_choice_list_closed_plan(choice_pid),
            demand,
          )
        EffectiveListNeedChoice(v) => EffectiveListNeedChoice(v)
        EffectiveListWaiting => EffectiveListWaiting
        EffectiveListFailed(v) => EffectiveListFailed(v)
        EffectiveListNotList => EffectiveListNotList
      }
    PProjection(target, path) => {
      let res = self.resolve_projection(target, path)
      let resolved = match res {
        ProjectionSlot(prep, si) => self.projection_slot_term(prep, si)
        _ => res
      }
      match resolved {
        ProjectionTerms(pid) =>
          if self.plan_unwrap_bindings(pid) == id {
            EffectiveListWaiting
          } else {
            self.resolve_effective_list(pid, demand~)
          }
        ProjectionPending => EffectiveListWaiting
        ProjectionFailed(v) => EffectiveListFailed(v)
        ProjectionAbsent | ProjectionUnsupported | ProjectionSlot(_, _) =>
          EffectiveListNotList
      }
    }
    PValue(List(l), origin, pkg) => {
      let positions : Array[Int32] = []
      for v in l.elems {
        match self.plan_term_for_value(v, origin, pkg) {
          Err(v) => return EffectiveListFailed(v)
          Ok(i) => positions.push(i)
        }
      }
      let tails : Array[Int32] = []
      if l.tail is Some(v) {
        match self.plan_term_for_value(v, origin, pkg) {
          Err(v) => return EffectiveListFailed(v)
          Ok(i) => tails.push(i)
        }
      }
      EffectiveListReady({ positions, tails, open_list: l.tail is Some(_), })
    }
    PConflict(errs) => EffectiveListFailed(Bottom(errs))
    PChoice(_, _) =>
      self.adjudicate_effective_list_choice(id, demand, owner~, preparation~)
    PHostSlot(_) =>
      match self.resolve_constraint_head_at(id, "prepare_list") {
        ConstraintHeadReady(pid) =>
          if pid == id {
            EffectiveListWaiting
          } else {
            self.resolve_effective_list(pid, demand~)
          }
        ConstraintHeadWaiting => EffectiveListWaiting
        ConstraintHeadFailed(v) => EffectiveListFailed(v)
      }
    PCloseArg(_) =>
      match self.demand_close_term(id) {
        DemandCloseReady(pid) =>
          if pid == id {
            EffectiveListWaiting
          } else {
            self.resolve_effective_list(pid, demand~)
          }
        DemandCloseWaiting => EffectiveListWaiting
        DemandCloseFailed(v) => EffectiveListFailed(v)
      }
    PStruct(_) =>
      match self.prepare_plan_instance_roots_typed([id]) {
        PreparedCheckPending => EffectiveListWaiting
        PreparedCheckErr(v, _) => EffectiveListFailed(v)
        PreparedCheckReady(prep) =>
          if prep.effective_lists_only {
            match prep.embed_lists.length() {
              0 => EffectiveListNotList
              1 => self.resolve_effective_list(prep.embed_lists[0], demand~)
              _ => self.meet_effective_list_ids(prep.embed_lists, demand)
            }
          } else {
            EffectiveListNotList
          }
      }
    PConjunction(ids) =>
      self.resolve_conjunction_effective_list(ids, demand, owner, preparation)
    PListAndOr(is_and, arg_pid) =>
      match self.plan_and_or_list_term(is_and, arg_pid) {
        PlanListOpReady(pid) =>
          if self.plan_unwrap_bindings(pid) == id {
            EffectiveListWaiting
          } else {
            self.resolve_effective_list(pid, demand~)
          }
        PlanListOpEmptyOr =>
          EffectiveListFailed(
            bottom_err(ValueConflict, "empty list in call to or"),
          )
        PlanListOpWaiting => EffectiveListWaiting
        PlanListOpNotList =>
          EffectiveListFailed(
            bottom_err(InvalidArg, "and() expects a list argument"),
          )
        PlanListOpFailed(v) => EffectiveListFailed(v)
      }
    _ => EffectiveListNotList
  }
}

///|
#cfg(false)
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
    PListSlice(target, low_opt, high_opt) => {
      let result = self.prepare_list(target)
      guard result is ListShape(shape) else { return result }
      let len = shape.positions.length()
      let lo = match low_opt {
        None => 0
        Some(pid) =>
          match self.materialize_plan_outcome(pid) {
            PlanPending => return ListWaiting
            PlanReady(v, _) =>
              match v {
                Bottom(errs) => return ListFailure(Bottom(errs))
                Int(n) =>
                  match bigint_to_nonneg_int(n, len) {
                    Some(x) => x
                    None =>
                      return ListFailure(
                        bottom_err(
                          InvalidOp,
                          "slice lower bound \{n} out of range [0:\{len}]",
                        ),
                      )
                  }
                _ =>
                  return ListFailure(
                    bottom_err(
                      if is_concrete_value(v) {
                        InvalidOp
                      } else {
                        Incomplete
                      },
                      "slice lower bound must be an integer",
                    ),
                  )
              }
          }
      }
      let hi = match high_opt {
        None => len
        Some(pid) =>
          match self.materialize_plan_outcome(pid) {
            PlanPending => return ListWaiting
            PlanReady(v, _) =>
              match v {
                Bottom(errs) => return ListFailure(Bottom(errs))
                Int(n) =>
                  match bigint_to_nonneg_int(n, len) {
                    Some(x) => x
                    None =>
                      return ListFailure(
                        bottom_err(
                          InvalidOp,
                          "slice upper bound \{n} out of range [0:\{len}]",
                        ),
                      )
                  }
                _ =>
                  return ListFailure(
                    bottom_err(
                      if is_concrete_value(v) {
                        InvalidOp
                      } else {
                        Incomplete
                      },
                      "slice upper bound must be an integer",
                    ),
                  )
              }
          }
      }
      if lo > hi {
        return ListFailure(
          bottom_err(InvalidOp, "invalid slice bounds [\{lo}:\{hi}]"),
        )
      }
      let positions = []
      for i in lo..<hi {
        positions.push(shape.positions[i])
      }
      ListShape({ positions, tails: [], open_list: false, })
    }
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
    PHostSlot(_) =>
      match self.resolve_constraint_head_at(id, "prepare_list") {
        ConstraintHeadReady(pid) =>
          if pid == id {
            ListFailure(
              bottom_err(Incomplete, "incomplete host projection head"),
            )
          } else {
            self.prepare_list(pid)
          }
        ConstraintHeadWaiting => ListWaiting
        ConstraintHeadFailed(v) => ListFailure(v)
      }
    PCloseArg(_) =>
      match self.demand_close_term(id) {
        DemandCloseReady(pid) =>
          if pid == id {
            ListFailure(
              bottom_err(Incomplete, "incomplete close argument head"),
            )
          } else {
            self.prepare_list(pid)
          }
        DemandCloseWaiting => ListWaiting
        DemandCloseFailed(v) => ListFailure(v)
      }
    PStruct(_) =>
      match self.prepare_plan_instance_roots_typed([id]) {
        PreparedCheckPending => ListWaiting
        PreparedCheckErr(v, _) => ListFailure(v)
        PreparedCheckReady(prep) =>
          if prep.effective_lists_only {
            match prep.embed_lists.length() {
              0 => NotAListPlan
              1 => self.prepare_list(prep.embed_lists[0])
              _ => self.meet_list_shapes(prep.embed_lists)
            }
          } else {
            NotAListPlan
          }
      }
    _ => NotAListPlan
  }
}

///|
#cfg(false)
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
  preparation~ : ListPreparationContext? = None,
) -> (Value, Array[Int32]?) {
  match preparation {
    Some(prep) =>
      match self.classify_list_source_binding(scope, expr, prep.owner) {
        Err(v) => return (v, None)
        Ok(ListIterationOwner) =>
          match prep.basis {
            ReadyBasis(shape) =>
              return (
                List({
                  elems: Array::make(shape.positions.length(), Top),
                  tail: None,
                }),
                Some(shape.positions),
              )
            NoIndependentBasis =>
              return (List({ elems: [], tail: None, }), Some([]))
            WaitingBasis => {
              self.plan_pending = true
              return (bottom_err(CycleError, "list shape pending"), None)
            }
            FailedBasis(v) => return (v, None)
            ChoiceBasis(_) =>
              return (bottom_err(Incomplete, "unresolved disjunction"), None)
          }
        Ok(_) => ()
      }
    None => ()
  }
  match self.plan_operand_with_boundary(scope, expr, [], Map([])) {
    Err(v) => return (v, None)
    Ok(Some(op)) =>
      match self.admit_planned_operand(op, OperandIteration) {
        OperandWaiting => {
          self.plan_pending = true
          return (bottom_err(CycleError, "list shape pending"), None)
        }
        OperandFailed(v) => return (v, None)
        OperandReady(id) =>
          match
            self.resolve_effective_list(id, demand=EffectiveListDemandIteration) {
            EffectiveListReady(shape) =>
              return (
                List({
                  elems: Array::make(shape.positions.length(), Top),
                  tail: None,
                }),
                Some(shape.positions),
              )
            EffectiveListNeedChoice(v) => return (v, None)
            EffectiveListChoice(_) | EffectiveListEquivalent(_) =>
              return (bottom_err(Incomplete, "unresolved disjunction"), None)
            EffectiveListWaiting => {
              self.plan_pending = true
              return (bottom_err(CycleError, "list shape pending"), None)
            }
            EffectiveListFailed(v) => return (v, None)
            EffectiveListNotList => ()
          }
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
  host~ : HostBinding? = None,
) -> PlanOutcome {
  let frame : ListForceFrame = {
    owner,
    host,
    shape,
    active: Map([]),
    ready: Map([]),
    owner_diagnostics: Map([]),
  }
  self.list_frames.push(frame)
  let result = self.force_list_contents(frame)
  ignore(self.list_frames.pop())
  result
}

///|
priv struct ListForceFrame {
  owner : FieldGroup?
  host : HostBinding?
  shape : PreparedList
  active : Map[Int32, PlanSupportFrame]
  ready : Map[Int32, Value]
  owner_diagnostics : Map[Int32, Array[String]]
}

///|
fn list_grounded_path(
  paths : Array[(Int32, Array[String])],
  occurrence : Int32,
  path : Array[String],
) -> Bool {
  paths.any(fn(p) { p.0 == occurrence && list_path_eq(p.1, path) })
}

///|
fn list_ungrounded_use(
  groups : Array[Array[ListSourceUse]],
  supports : Array[ListSourceUse],
) -> ListSourceUse? {
  let obligations : Array[ListSourceUse] = []
  for group in groups {
    for p in group {
      if p.blocked {
        obligations.push(p)
      }
    }
  }
  if obligations.is_empty() {
    return None
  }
  // Every actually contributed leaf that is read by a proof is a graph node,
  // even if its own source did not read that leaf. Otherwise x <- y <- x
  // becomes spuriously grounded when only x initially records a blocked use.
  let active = []
  for group in groups {
    for p in group {
      active.push(p)
    }
  }
  for p in supports {
    if p.source.has_prefix("ordinary:") ||
      active.any(fn(a) {
        a.occurrence == p.occurrence &&
        a.source == p.source &&
        a.contribution == p.contribution
      }) {
      active.push(p)
    }
  }
  let candidates = supports.filter(fn(p) {
    !p.blocked &&
    p.concrete &&
    (
      p.source.has_prefix("ordinary:") ||
      groups.any(fn(g) {
        g.any(fn(a) {
          a.occurrence == p.occurrence &&
          a.source == p.source &&
          a.contribution == p.contribution
        })
      })
    ) &&
    !obligations.any(fn(a) {
      a.occurrence == p.occurrence &&
      a.source == p.source &&
      list_path_eq(a.path, p.path)
    })
  })
  let grounded : Array[(Int32, Array[String])] = []
  let mut changed = true
  while changed {
    changed = false
    for other in candidates {
      if list_grounded_path(grounded, other.occurrence, other.path) {
        continue
      }
      if other.source_reads.all(fn(dep) {
          !active.any(fn(p) {
            p.occurrence == other.occurrence && list_path_eq(p.path, dep)
          }) ||
          list_grounded_path(grounded, other.occurrence, dep)
        }) {
        grounded.push((other.occurrence, other.path))
        changed = true
      }
    }
  }
  for need in obligations {
    if !list_grounded_path(grounded, need.occurrence, need.path) {
      return Some(need)
    }
  }
  None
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
  let term_id = frame.shape.positions[i]
  let uses = []
  let supports = []
  self.list_actual_supports.push(supports)
  self.list_use_checks.push(uses)
  let direct = []
  self.list_direct_dynamic_checks.push(direct)
  let mut result = self.materialize_plan_outcome(term_id, host=frame.host)
  ignore(self.list_use_checks.pop())
  ignore(self.list_actual_supports.pop())
  ignore(self.list_direct_dynamic_checks.pop())
  frame.owner_diagnostics.set(i, direct)
  if result is PlanReady(v, scope) && !v.is_bottom() {
    if list_ungrounded_use(uses, supports) is Some(need) {
      if list_check_field_use([need.path], [need.path], span=need.rhs.span())
        is Some(e) {
        result = PlanReady(Bottom([e]), scope)
      }
    }
  }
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
              if frame.owner_diagnostics.get(i) is Some(keys) &&
                keys.contains(eval_error_key(err)) {
                errs.push(err)
              } else {
                errs.push(self.prefix_eval_failure_error(err, seg))
              }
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
fn Evaluator::collect_target_is_owner_slot(
  self : Evaluator,
  scope : Scope,
  target : @syntax.Expr,
  shadow : Array[String],
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  owner_slot : Int32,
) -> Result[Bool, Value] {
  match unwrap_plan_parens(target) {
    Ident(name, Regular, _) if !plan_shadow_has(shadow, name) =>
      match self.resolve_binding_identity(scope, name, Regular) {
        Err(v) => Err(v)
        Ok(PureFieldBinding(owner, _)) =>
          if !plan_scope_ids.contains(owner.id) {
            Ok(false)
          } else {
            match
              slot_index.get(
                field_key_cache_key(FieldKey::new(Regular, name, 0)),
              ) {
              Some(si) => Ok(si == owner_slot)
              None => Ok(false)
            }
          }
        Ok(PureOtherBinding) | Ok(PureMissingBinding) => Ok(false)
      }
    _ => Ok(false)
  }
}

///|
fn Evaluator::collect_plan_dep_slots(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  out : Map[Int32, Bool],
  host~ : HostBinding? = None,
  owner_slot~ : Int32 = -1,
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
      Selector(target, label, _) => {
        let key : FieldKey = match label {
          Ident(sel_name, sel_kind) =>
            FieldKey::new(sel_kind, sel_name, self.current_pkg_id)
          StringLit(sel_name) =>
            FieldKey::new(Regular, sel_name, self.current_pkg_id)
        }
        match
          self.add_host_projection_dep(
            item.scope,
            target,
            key,
            item.shadow,
            out,
            host~,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        let target_self = match
          self.collect_target_is_owner_slot(
            item.scope,
            target,
            item.shadow,
            slot_index,
            plan_scope_ids,
            owner_slot,
          ) {
          Err(v) => return Err(v)
          Ok(flag) => flag
        }
        if !target_self {
          stack.push({ scope: item.scope, expr: target, shadow: item.shadow, })
        }
      }
      Index(target, index, _) => {
        match unwrap_plan_parens(index) {
          String(field_name, _) => {
            let key = FieldKey::new(Regular, field_name, self.current_pkg_id)
            match
              self.add_host_projection_dep(
                item.scope,
                target,
                key,
                item.shadow,
                out,
                host~,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
          }
          _ => ()
        }
        let target_self = match
          self.collect_target_is_owner_slot(
            item.scope,
            target,
            item.shadow,
            slot_index,
            plan_scope_ids,
            owner_slot,
          ) {
          Err(v) => return Err(v)
          Ok(flag) => flag
        }
        if !target_self {
          stack.push({ scope: item.scope, expr: target, shadow: item.shadow, })
        }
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
// Solving direct-reference SCCs groups equality constraints by owner. Preserve
// operand occurrences separately: the topological work queue is not a source
// order. The integers refer to already compiled slots/pieces, not syntax spans.
priv enum ArcOperand {
  ArcDependency(Int32)
  ArcPiece(Int32)
  ArcValue(Int32)
}

///|
fn Evaluator::build_plan_context(
  self : Evaluator,
  slot_groups : Array[FieldGroup],
  slot_index : Map[String, Int32],
  plan_scope_ids : Map[Int32, Bool],
  host~ : HostBinding? = None,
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
  let slot_occurrences : Array[Array[ArcOperand]] = []
  let cache : Map[String, Int32] = Map([])
  for si in 0..<n {
    let g = slot_groups[si]
    let targets : Array[Int32] = []
    let pieces : Array[(Scope, @syntax.Expr)] = []
    let value_units : Array[Int32] = []
    let occurrences = []
    slot_occurrences.push(occurrences)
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
          occurrences.push(ArcValue(value_units.length()))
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
            let target = match target {
              Some(_) => target
              None =>
                match
                  self.host_slot_for_direct_projection(
                    entry.scope,
                    operand,
                    [],
                    host~,
                  ) {
                  Err(v) => return Err(v)
                  Ok(t) => t
                }
            }
            match target {
              Some(ti) if slot_groups[ti].constraint != Optional => {
                occurrences.push(ArcDependency(ti))
                targets.push(ti)
              }
              _ => {
                occurrences.push(ArcPiece(pieces.length()))
                pieces.push((entry.scope, operand))
              }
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
  let compiled_pieces : Array[Array[Int32]] = []
  let own_units : Array[Array[PlanConstraintUnit]] = []
  for _ in 0..<n {
    own_units.push([])
  }
  for m in 0..<n {
    let root = comp_root[m]
    let compiled = []
    compiled_pieces.push(compiled)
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
            pscope,
            pexpr,
            slot_index,
            plan_scope_ids,
            dep_slots,
            host~,
            owner_slot=m,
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
      compiled.push(pid)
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
  let occurrence_plans : Array[Array[Int32]] = []
  for _ in 0..<n {
    occurrence_plans.push([])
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
    let expanded_deps : Map[Int32, Bool] = Map([])
    for owner_index in comp_members[root] {
      for occurrence in slot_occurrences[owner_index] {
        match occurrence {
          ArcPiece(index) => ids.push(compiled_pieces[owner_index][index])
          ArcValue(index) => ids.push(slot_value_units[owner_index][index])
          ArcDependency(slot) => {
            let dep = comp_root[slot]
            if dep != root && !expanded_deps.contains(dep) {
              expanded_deps.set(dep, true)
              for pid in occurrence_plans[dep] {
                ids.push(pid)
              }
            }
          }
        }
      }
    }
    occurrence_plans[root] = ids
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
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
    self.materialize_plan_outcome(pid, host~, owner~)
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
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
        !self.plan_attempt_component(ctx_id, root, ref_span, host~, owner~) {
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
        match self.materialize_plan_outcome(pid, host~, owner~) {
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
      if self.plan_attempt_component(ctx_id, r, ref_span, host~, owner~) {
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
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
      self.eval_plan_scc(ctx_id, scc, ref_span, host~, owner~)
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
  if self.plan_attempt_component(ctx_id, root, ref_span, host~, owner~) {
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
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
  match
    self.resolve_plan_component_body(ctx_id, root, ref_span, host~, owner~) {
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
      | PListSlice(_, _, _)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_)
      | PProjection(_, _)
      | PChoice(_, _)
      | PCloseArg(_)
      | PListAndOr(_, _) => ()
      PHostSlot(_) =>
        match self.resolve_constraint_head(pid) {
          ConstraintHeadReady(pid2) =>
            if pid2 != pid {
              stack.push((pid2, uc))
            } else {
              return Err(
                bottom_err(Incomplete, "incomplete host projection head"),
              )
            }
          ConstraintHeadWaiting =>
            return Err(
              bottom_err(Incomplete, "incomplete host projection head"),
            )
          ConstraintHeadFailed(v) => return Err(v)
        }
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
  register_decls_scoped(
    ev=Some(self),
    grounding=true,
    pscope,
    pscope,
    decls,
    scoped,
    true,
    cursor,
  )
  while pscope.embeds.length() > 0 {
    ignore(pscope.embeds.pop())
  }
  for fi in 0..<pscope.fields.length() {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let fg = pscope.fields[fi]
    if list_explicit_slot_error(pscope, fg) is Some(e) {
      return Err(Bottom([e]))
    }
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
) -> PlanOutcome {
  self.materialize_candidate_result(plan_id, host~, owner~).outcome
}

///|
fn Evaluator::materialize_candidate_result(
  self : Evaluator,
  plan_id : Int32,
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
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
  let res = self.materialize_plan_inner_result(plan_id, host~, owner~)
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
) -> PlanEvalResult {
  match self.plan_nodes[plan_id] {
    PTop => return plan_eval_plain(PlanReady(Top, self.new_scope(None)))
    PConflict(errs) => {
      for err in errs {
        if self.lookup_eval_failure(err) is None {
          let (cause, origin_operand) = eval_fallback_cause(err)
          ignore(self.record_error_failure(err, cause, origin_operand?))
        }
      }
      return plan_eval_plain(PlanReady(Bottom(errs), self.new_scope(None)))
    }
    PValue(v, _, _) =>
      return plan_eval_plain(PlanReady(v, self.new_scope(None)))
    PChoice(arms, had_default) =>
      return plan_eval_plain(
        self.materialize_plan_choice_node(
          plan_id,
          arms,
          had_default,
          host~,
          owner~,
        ),
      )
    PCloseArg(arg_plan) =>
      return plan_eval_plain(
        self.materialize_close_argument_plan(arg_plan, host~),
      )
    PListAndOr(is_and, arg_pid) =>
      return plan_eval_plain(
        match self.plan_and_or_list_term(is_and, arg_pid) {
          PlanListOpReady(pid) => self.materialize_plan_outcome(pid, host~)
          PlanListOpWaiting => PlanPending
          PlanListOpEmptyOr =>
            PlanReady(
              bottom_err(ValueConflict, "empty list in call to or"),
              self.new_scope(None),
            )
          PlanListOpNotList =>
            PlanReady(
              bottom_err(InvalidArg, "and() expects a list argument"),
              self.new_scope(None),
            )
          PlanListOpFailed(v) => PlanReady(v, self.new_scope(None))
        },
      )
    PSelectedHost(roots, path) =>
      return self.materialize_selected_host_roots(roots, path, host~)
    PBinding(inner, _) =>
      return self.materialize_candidate_result(inner, host~, owner~)
    PProjection(target, path) =>
      return plan_eval_plain(self.materialize_projection(target, path, host~))
    PHostSlot(slot_ref) =>
      return match self.materialize_host_slot(slot_ref) {
        PlanReady(v, scope) => plan_eval_plain(PlanReady(v, scope))
        PlanPending => plan_eval_plain(PlanPending)
      }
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
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PListSlice(_, _, _) =>
      return plan_eval_plain(
        match
          self.resolve_effective_list(
            plan_id,
            demand=EffectiveListDemandFinalValue,
            owner~,
          ) {
          EffectiveListReady(shape) => self.materialize_plan_list(shape, host~)
          EffectiveListChoice(choice_pid)
          | EffectiveListEquivalent(choice_pid) =>
            self.materialize_plan_outcome(choice_pid, host~, owner~)
          EffectiveListNeedChoice(v) => PlanReady(v, self.new_scope(None))
          EffectiveListWaiting => PlanPending
          EffectiveListFailed(v) => PlanReady(v, self.new_scope(None))
          EffectiveListNotList =>
            PlanReady(
              bottom_err(InvalidOp, "invalid list contributor"),
              self.new_scope(None),
            )
        },
      )
    PConjunction(ids) =>
      return self.materialize_plan_mixed_conjunction_result(
        ids,
        host~,
        owner~,
        late_arcs=self.plan_arc_choice_delay.get(plan_id),
      )
    _ => ()
  }
  self.materialize_struct_result([plan_id], host~)
}

///|
fn plan_value_brief(v : Value) -> String {
  match v {
    Null => "null"
    Bool(b) => if b { "true" } else { "false" }
    Int(n) => n.to_string()
    Float(d) => d.format_cue()
    String(s) => format_cue_string_lit(s)
    Bytes(bs) => format_cue_bytes_lit(bs)
    List(l) => {
      let buf = StringBuilder()
      buf.write_char('[')
      for i, elem in l.elems {
        if i > 0 {
          buf.write_string(", ")
        }
        buf.write_string(plan_value_brief(elem))
      }
      buf.write_char(']')
      buf.to_string()
    }
    Struct(sv) =>
      if sv.fields.is_empty() {
        if sv.allow_ellipsis {
          "{...}"
        } else {
          "{}"
        }
      } else {
        "{...}"
      }
    _ => value_kind_name(v)
  }
}

///|
fn plan_value_nonstruct_mismatch_atom(v : Value) -> Bool {
  match v {
    List(_)
    | Int(_)
    | Float(_)
    | String(_)
    | Bytes(_)
    | Bool(_)
    | Null
    | NumKind(_)
    | BoolKind
    | StringKind(_, _)
    | BytesKind(_)
    | Disjunction(_) => true
    _ => false
  }
}

///|
fn Evaluator::combine_mixed_conjunction_values(
  self : Evaluator,
  a : Value,
  a_explicit_struct : Bool,
  b : Value,
  b_explicit_struct : Bool,
) -> Value {
  match (a, b) {
    (Struct(_), _) if a_explicit_struct && plan_value_nonstruct_mismatch_atom(b) =>
      bottom_err(
        ValueConflict,
        "conflicting values \{plan_value_brief(b)} and \{plan_value_brief(a)} (mismatched types \{value_kind_name(b)} and struct)",
      )
    (_, Struct(_)) if b_explicit_struct && plan_value_nonstruct_mismatch_atom(a) =>
      bottom_err(
        ValueConflict,
        "conflicting values \{plan_value_brief(a)} and \{plan_value_brief(b)} (mismatched types \{value_kind_name(a)} and struct)",
      )
    _ => self.unify_with_deferred(a, b)
  }
}

///|
fn Evaluator::materialize_plan_mixed_conjunction_result(
  self : Evaluator,
  ids : Array[Int32],
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
  late_arcs~ : Map[Int32, Bool]? = None,
) -> PlanEvalResult {
  let mut flat_ids : Array[Int32] = []
  match self.flatten_plan_conjunction_ids(ids, flat_ids) {
    Err(v) => return plan_eval_plain(PlanReady(v, self.new_scope(None)))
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
            DemandCloseWaiting => return plan_eval_plain(PlanPending)
            DemandCloseFailed(v) =>
              match v {
                Bottom(errs) if has_resource_limit_error(errs) =>
                  return plan_eval_plain(PlanReady(v, self.new_scope(None)))
                _ =>
                  match self.close_failure_plan(v) {
                    Err(e) =>
                      return plan_eval_plain(PlanReady(e, self.new_scope(None)))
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
        Err(v) => return plan_eval_plain(PlanReady(v, self.new_scope(None)))
        Ok(npid) =>
          return plan_eval_plain(
            self.materialize_plan_outcome(npid, host~, owner~),
          )
      }
    }
  }
  let resolved_flat : Array[Int32] = []
  let mut head_replaced = false
  for id in flat_ids {
    match self.resolve_constraint_head(id) {
      ConstraintHeadReady(pid) => {
        if pid != id {
          head_replaced = true
        }
        resolved_flat.push(pid)
      }
      ConstraintHeadWaiting => return plan_eval_plain(PlanPending)
      ConstraintHeadFailed(v) =>
        return plan_eval_plain(PlanReady(v, self.new_scope(None)))
    }
  }
  if head_replaced {
    match self.normalize_meet(resolved_flat) {
      Err(v) => return plan_eval_plain(PlanReady(v, self.new_scope(None)))
      Ok(npid) =>
        return plan_eval_plain(
          self.materialize_plan_outcome(npid, host~, owner~),
        )
    }
  }
  flat_ids = resolved_flat
  let projection_flat : Array[Int32] = []
  let mut projection_replaced = false
  for id in flat_ids {
    let cur_id = self.plan_unwrap_bindings(id)
    match self.plan_nodes[cur_id] {
      PProjection(target, path) =>
        match self.resolve_projection(target, path) {
          ProjectionTerms(pid) => {
            if pid != id {
              projection_replaced = true
            }
            projection_flat.push(pid)
          }
          ProjectionSlot(prep, si) =>
            match self.projection_slot_term(prep, si) {
              ProjectionTerms(pid) => {
                projection_replaced = true
                projection_flat.push(pid)
              }
              ProjectionPending => return plan_eval_plain(PlanPending)
              ProjectionFailed(v) =>
                return plan_eval_plain(PlanReady(v, self.new_scope(None)))
              ProjectionAbsent =>
                return plan_eval_plain(
                  PlanReady(
                    bottom_err(UndefinedRef, "projected field not found"),
                    self.new_scope(None),
                  ),
                )
              ProjectionUnsupported | ProjectionSlot(_, _) =>
                projection_flat.push(id)
            }
          ProjectionPending => return plan_eval_plain(PlanPending)
          ProjectionFailed(v) =>
            return plan_eval_plain(PlanReady(v, self.new_scope(None)))
          ProjectionAbsent =>
            return plan_eval_plain(
              PlanReady(
                bottom_err(UndefinedRef, "projected field not found"),
                self.new_scope(None),
              ),
            )
          ProjectionUnsupported => projection_flat.push(id)
        }
      _ => projection_flat.push(id)
    }
  }
  if projection_replaced {
    match self.normalize_meet(projection_flat) {
      Err(v) => return plan_eval_plain(PlanReady(v, self.new_scope(None)))
      Ok(npid) =>
        return plan_eval_plain(
          self.materialize_plan_outcome(npid, host~, owner~),
        )
    }
  }
  flat_ids = projection_flat
  let replay_ids = flat_ids.copy()
  let mut has_choice = false
  for id in flat_ids {
    let cur = self.plan_unwrap_bindings(id)
    match self.plan_nodes[cur] {
      PChoice(_, _) => has_choice = true
      _ => ()
    }
  }
  if has_choice {
    match self.normalize_meet(flat_ids) {
      Err(v) => return plan_eval_plain(PlanReady(v, self.new_scope(None)))
      Ok(npid) =>
        return plan_eval_plain(
          self.materialize_plan_outcome(npid, host~, owner~),
        )
    }
  }
  let structural_ids : Array[Int32] = []
  let mut explicit_struct_roots = false
  for id in flat_ids {
    let cur = self.plan_unwrap_bindings(id)
    match self.plan_nodes[cur] {
      PStruct(_) | PValue(Struct(_), _, _) => {
        structural_ids.push(cur)
        explicit_struct_roots = true
      }
      PClosed(_, _) | PShallowClosed(_, _) => structural_ids.push(cur)
      _ => ()
    }
  }
  let fork_roots = if structural_ids.is_empty() {
    replay_ids.copy()
  } else {
    structural_ids
  }
  let saved_sel = self.plan_choice_selection
  let saved_req = self.plan_choice_request
  self.plan_choice_request = None
  let prep_res = self.prepare_plan_instance_roots_typed(
    flat_ids,
    host~,
    late_arcs~,
  )
  let req = self.plan_choice_request
  self.plan_choice_request = None
  match req {
    Some(r) => {
      let resource_failure = match prep_res {
        PreparedCheckErr(v, _) =>
          match v {
            Bottom(errs) => has_resource_limit_error(errs)
            _ => false
          }
        _ => false
      }
      if !resource_failure {
        let fork_res = self.materialize_plan_struct_choice_fork_result(
          fork_roots,
          r,
          host~,
          replay_ids=Some(replay_ids),
        )
        self.plan_choice_selection = saved_sel
        self.plan_choice_request = saved_req
        return fork_res
      }
    }
    None => ()
  }
  let prep = match prep_res {
    PreparedCheckPending => {
      self.plan_choice_selection = saved_sel
      self.plan_choice_request = saved_req
      return plan_eval_plain(PlanPending)
    }
    PreparedCheckErr(v, scope) => {
      self.plan_choice_selection = saved_sel
      self.plan_choice_request = saved_req
      return plan_eval_plain(PlanReady(v, scope))
    }
    PreparedCheckReady(prep) => prep
  }
  let struct_present = !prep.effective_lists_only &&
    !prep.inert_conditional_struct
  let list_terms : Array[Int32] = []
  if prep.effective_lists_only {
    for term in prep.embed_lists {
      if !list_terms.contains(term) {
        list_terms.push(term)
      }
    }
  }
  let other_terms : Array[Int32] = []
  for id in flat_ids {
    let cur = self.plan_unwrap_bindings(id)
    match self.plan_nodes[cur] {
      PList(_)
      | PListTemplate(_, _, _)
      | PListSources(_)
      | PListClosed(_)
      | PListSlice(_, _, _)
      | PValue(List(_), _, _) =>
        if !list_terms.contains(cur) {
          list_terms.push(cur)
        }
      PStruct(_)
      | PValue(Struct(_), _, _)
      | PClosed(_, _)
      | PShallowClosed(_, _)
      | PConjunction(_)
      | PTop
      | PChoice(_, _) => ()
      PConflict(errs) =>
        return plan_eval_plain(PlanReady(Bottom(errs), self.new_scope(None)))
      _ => other_terms.push(cur)
    }
  }
  if struct_present && !list_terms.is_empty() {
    self.plan_choice_selection = saved_sel
    self.plan_choice_request = saved_req
    return plan_eval_plain(
      PlanReady(
        bottom_err(
          ValueConflict,
          "conflicting values (mismatched types list and struct)",
        ),
        self.new_scope(None),
      ),
    )
  }
  let list_plan : Int32? = if list_terms.is_empty() {
    None
  } else if list_terms.length() == 1 {
    Some(list_terms[0])
  } else {
    match self.alloc_plan(PListSources(list_terms)) {
      Err(v) => {
        self.plan_choice_selection = saved_sel
        self.plan_choice_request = saved_req
        return plan_eval_plain(PlanReady(v, self.new_scope(None)))
      }
      Ok(id) => Some(id)
    }
  }
  let mut out_scope = self.new_scope(None)
  let mut acc : Value = Top
  let mut acc_explicit = false
  let mut have_acc = false
  // Other terms (notably fields of a value-only import) become available later
  // than the struct solver. Preserve their already materialized registration
  // position separately; do not turn frozen imports into live expressions.
  let captured_other : Map[Int32, FrozenArcs] = Map([])
  let mut pending_struct = struct_present
  let mut pending_list = match list_plan {
    Some(_) => true
    None => false
  }
  let other_pending : Array[Bool] = Array::make(other_terms.length(), true)
  let mut loop_changed = true
  while loop_changed {
    loop_changed = false
    if pending_struct {
      let outcome = self.force_prepared_instance(prep)
      match self.plan_choice_request {
        Some(r) => {
          self.plan_choice_request = None
          let fork_res = self.materialize_plan_struct_choice_fork_result(
            fork_roots,
            r,
            host~,
            replay_ids=Some(replay_ids),
          )
          self.plan_choice_selection = saved_sel
          self.plan_choice_request = saved_req
          return fork_res
        }
        None => ()
      }
      match outcome {
        PlanPending => ()
        PlanReady(v, scope) => {
          pending_struct = false
          loop_changed = true
          out_scope = scope
          if !have_acc {
            have_acc = true
            acc = v
            acc_explicit = explicit_struct_roots
          } else {
            let next = self.combine_mixed_conjunction_values(
              acc, acc_explicit, v, explicit_struct_roots,
            )
            acc_explicit = match next {
              Struct(_) => acc_explicit || explicit_struct_roots
              _ => false
            }
            acc = next
          }
          if !v.is_bottom() {
            self.plan_record_support(v)
          }
          match acc {
            Bottom(errs) if !has_incomplete_error(errs) => {
              self.plan_choice_selection = saved_sel
              self.plan_choice_request = saved_req
              return plan_eval_plain(PlanReady(acc, out_scope))
            }
            _ => ()
          }
        }
      }
    }
    if pending_list {
      match list_plan {
        Some(lp) => {
          let list_outcome = if prep.effective_lists_only {
            self.with_prep_host_env(prep, fn() {
              self.materialize_plan_outcome(lp, host~, owner~)
            })
          } else {
            self.materialize_plan_outcome(lp, host~, owner~)
          }
          match self.plan_choice_request {
            Some(r) => {
              self.plan_choice_request = None
              let fork_res = self.materialize_plan_struct_choice_fork_result(
                fork_roots,
                r,
                host~,
                replay_ids=Some(replay_ids),
              )
              self.plan_choice_selection = saved_sel
              self.plan_choice_request = saved_req
              return fork_res
            }
            None => ()
          }
          match list_outcome {
            PlanPending => ()
            PlanReady(v, scope) => {
              pending_list = false
              loop_changed = true
              out_scope = scope
              if !have_acc {
                have_acc = true
                acc = v
                acc_explicit = false
              } else {
                let next = self.combine_mixed_conjunction_values(
                  acc, acc_explicit, v, false,
                )
                acc_explicit = match next {
                  Struct(_) => acc_explicit
                  _ => false
                }
                acc = next
              }
              if !v.is_bottom() {
                self.plan_record_support(v)
              }
              match acc {
                Bottom(errs) if !has_incomplete_error(errs) => {
                  self.plan_choice_selection = saved_sel
                  self.plan_choice_request = saved_req
                  return plan_eval_plain(PlanReady(acc, out_scope))
                }
                _ => ()
              }
            }
          }
        }
        None => pending_list = false
      }
    }
    for i in 0..<other_terms.length() {
      if other_pending[i] {
        let outcome = self.materialize_plan_outcome(
          other_terms[i],
          host~,
          owner~,
        )
        match self.plan_choice_request {
          Some(r) => {
            self.plan_choice_request = None
            let fork_res = self.materialize_plan_struct_choice_fork_result(
              fork_roots,
              r,
              host~,
              replay_ids=Some(replay_ids),
            )
            self.plan_choice_selection = saved_sel
            self.plan_choice_request = saved_req
            return fork_res
          }
          None => ()
        }
        match outcome {
          PlanPending => ()
          PlanReady(v, scope) => {
            if v is Struct(vs) {
              let arcs = match vs.iteration_order.registration {
                Some(existing) => existing
                None => {
                  let events = []
                  for f in vs.iteration_fields() {
                    events.push(FrozenLabel(f.kind, f.name))
                  }
                  { events, has_deferred: false, }
                }
              }
              captured_other.set(other_terms[i], arcs)
            }
            other_pending[i] = false
            loop_changed = true
            out_scope = scope
            if !have_acc {
              have_acc = true
              acc = v
              acc_explicit = false
            } else {
              let next = self.combine_mixed_conjunction_values(
                acc, acc_explicit, v, false,
              )
              acc_explicit = match next {
                Struct(_) => acc_explicit
                _ => false
              }
              acc = next
            }
            if !v.is_bottom() {
              self.plan_record_support(v)
            }
            match acc {
              Bottom(errs) if !has_incomplete_error(errs) => {
                self.plan_choice_selection = saved_sel
                self.plan_choice_request = saved_req
                return plan_eval_plain(PlanReady(acc, out_scope))
              }
              _ => ()
            }
          }
        }
      }
    }
  }
  self.plan_choice_selection = saved_sel
  self.plan_choice_request = saved_req
  let mut any_pending = pending_struct || pending_list
  for flag in other_pending {
    if flag {
      any_pending = true
    }
  }
  if any_pending {
    return plan_eval_plain(PlanPending)
  }
  if !have_acc {
    return plan_eval_plain(PlanReady(Top, out_scope))
  }
  if acc is Struct(result) && !captured_other.is_empty() {
    let ordered : Array[FrozenArc] = []
    let late : Array[FrozenArc] = []
    let mut has_deferred = false
    let seen_plans : Map[Int32, Bool] = Map([])
    for id in flat_ids {
      let bare = self.plan_unwrap_bindings(id)
      let target = if late_arcs is Some(m) &&
        (m.contains(bare) || m.contains(id)) {
        late
      } else {
        ordered
      }
      let work = [bare]
      while work.pop() is Some(pid) {
        if seen_plans.contains(pid) {
          continue
        }
        seen_plans.set(pid, true)
        let found = match captured_other.get(pid) {
          Some(v) => Some(v)
          None => prep.observed_arcs.by_plan.get(pid)
        }
        if found is Some(v) {
          for e in v.events {
            target.push(e)
          }
          has_deferred = has_deferred || v.has_deferred
          continue
        }
        match self.plan_nodes[pid] {
          PBinding(child, _) | PClosed(child, _) | PShallowClosed(child, _) =>
            work.push(child)
          PConjunction(children) =>
            for i = children.length() - 1; i >= 0; i = i - 1 {
              work.push(children[i])
            }
          _ => ()
        }
      }
    }
    if !late.is_empty() {
      ordered.push(FrozenLate(late))
      has_deferred = true
    }
    let observed = result.observe_as(flatten_frozen_arcs([ordered]))
    acc = Struct(observed.with_registration({ events: ordered, has_deferred, }))
  }
  plan_eval_plain(PlanReady(acc, out_scope))
}

///|
priv struct PreparedInstance {
  observed_arcs : MaterializedOrder
  id : Int32
  slot_groups : Array[FieldGroup]
  slot_owner_scopes : Array[Scope]
  slot_index : Map[String, Int32]
  slot_evidence : Array[SlotEvidence]
  plan_scope_ids : Map[Int32, Bool]
  result_scope : Scope
  scope_pkgs : Map[Int32, Int32]
  closed_rules : Array[AllowedSet]
  patterns : Array[PatternConstraint]
  value_patterns : Array[PatternConstraint]
  raw_patterns : Array[RawPattern]
  value_deferred_ids : Array[Int32]
  embed_values : Array[Value]
  embed_lists : Array[Int32]
  effective_lists_only : Bool
  scalar_only : Bool
  inert_conditional_struct : Bool
  allow_ellipsis : Bool
  ctx_id : Int32
  host_binding : HostBinding?
  host_view_generation : Int32
  host_selection_identity : String
  host_potential_fields : Array[String]
  host_dynamic_sources : Bool
}

///|
priv enum PreparedOutcome {
  PreparedReady(PreparedInstance)
  PreparedErr(Value, Scope)
}

///|
priv enum PreparedCheckOutcome {
  PreparedCheckReady(PreparedInstance)
  PreparedCheckPending
  PreparedCheckErr(Value, Scope)
}

///|
priv enum ListEmbedResolution {
  ListEmbedPending
  ListEmbedTerm(Int32)
  ListEmbedValue
}

///|
fn Evaluator::resolve_prepared_embed_list_desc(
  self : Evaluator,
  view : PlanSourceView,
  spec : SourceSpec,
  ld : PlanEmbedListDesc,
  embed_values : Array[Value],
) -> Result[ListEmbedResolution, Value] {
  let target_spec = match self.find_plan_source_spec(view, ld.desc.spec_key) {
    Some(sp) => sp
    None => spec
  }
  let saved_sel = self.plan_choice_selection
  let extra_sel = if target_spec.participant >= 0 &&
    target_spec.participant < view.participant_selections.length() {
    view.participant_selections[target_spec.participant]
  } else {
    []
  }
  if !extra_sel.is_empty() {
    self.plan_choice_selection = plan_apply_selection_pairs(
      saved_sel, extra_sel,
    )
  }
  let base_scope = match self.find_plan_source_spec(view, ld.desc.spec_key) {
    Some(sp) => sp.scope
    None => spec.scope
  }
  let res : Result[ListEmbedResolution, Value] = match
    self.resolve_plan_embed_descriptor(view, base_scope, ld.desc) {
    Err(v) => Err(v)
    Ok(resolved) =>
      match resolved {
        PlanEmbedResTerm(term) =>
          match
            self.resolve_effective_list(term, demand=EffectiveListDemandEmbed) {
            EffectiveListReady(_)
            | EffectiveListChoice(_)
            | EffectiveListEquivalent(_) => Ok(ListEmbedTerm(term))
            EffectiveListNeedChoice(v) => Err(v)
            EffectiveListWaiting => Ok(ListEmbedPending)
            EffectiveListFailed(v) => Err(v)
            EffectiveListNotList =>
              match
                self.select_plan_embed_term_choices(
                  term,
                  plan_embed_choice_key(ld.desc),
                  0,
                ) {
                Err(v) => Err(v)
                Ok(picked) =>
                  match self.materialize_plan_outcome(picked) {
                    PlanPending => Ok(ListEmbedPending)
                    PlanReady(v, _) =>
                      match v {
                        Bottom(_) => Err(v)
                        _ => {
                          embed_values.push(v)
                          Ok(ListEmbedValue)
                        }
                      }
                  }
              }
          }
        PlanEmbedResScalar(v) =>
          match v {
            Bottom(_) => Err(v)
            _ => {
              embed_values.push(v)
              Ok(ListEmbedValue)
            }
          }
        PlanEmbedResPending => Ok(ListEmbedPending)
        PlanEmbedResFailed(v) => Err(v)
        PlanEmbedResUnsupported =>
          Err(bottom_err(Incomplete, "incomplete host projection head"))
      }
  }
  self.plan_choice_selection = saved_sel
  res
}

///|
fn Evaluator::prepare_plan_instance_roots_typed(
  self : Evaluator,
  root_ids : Array[Int32],
  view_out? : Ref[PlanSourceView?],
  host~ : HostBinding? = None,
  late_arcs~ : Map[Int32, Bool]? = None,
) -> PreparedCheckOutcome {
  let parts = match self.collect_plan_instance_parts(root_ids) {
    Err(v) => return PreparedCheckErr(v, self.new_scope(None))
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
    self.tag_static_errors(static_errs)
    return PreparedCheckErr(
      Bottom(dedup_sorted_errors(static_errs)),
      self.new_scope(None),
    )
  }
  let solution = match
    self.solve_plan_sources(
      participants,
      closed_pids,
      participant_selections,
      host~,
    ) {
    Err(v) => return PreparedCheckErr(v, self.new_scope(None))
    Ok(s) => s
  }
  match view_out {
    Some(dest) => dest.val = Some(solution.view)
    None => ()
  }
  if !solution.errors.is_empty() {
    return PreparedCheckErr(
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
    Err(v) => return PreparedCheckErr(v, self.new_scope(None))
    Ok(r) => r
  }
  for rule in solution.view.value_closed_rules {
    if !closed_rules.contains(rule) {
      closed_rules.push(rule)
    }
  }
  let view = solution.view
  let participant_count = participants.length()
  let shapes : Array[ContributionShape] = view.participant_shapes.copy()
  while shapes.length() < participant_count {
    shapes.push(ContributionNoContribution)
  }
  let boundary_count = view.struct_boundaries.length()
  let boundary_produced : Array[ContributionShape] = Array::make(
    boundary_count,
    ContributionNoContribution,
  )
  for bi, rec in view.struct_boundaries {
    boundary_produced[bi] = rec.produced
  }
  let mut any_pending = false
  for spec in view.sources {
    let pidx = spec.participant
    match solution.results.get(spec.key) {
      Some(r) => {
        if r.pending {
          any_pending = true
        }
        let rshape = if r.pending { ContributionPending } else { r.shape }
        if spec.boundary >= 0 && spec.boundary < boundary_count {
          boundary_produced[spec.boundary] = combine_contribution_shape(
            boundary_produced[spec.boundary],
            rshape,
          )
        } else if pidx >= 0 && pidx < participant_count {
          shapes[pidx] = combine_contribution_shape(shapes[pidx], rshape)
        }
      }
      None => any_pending = true
    }
  }
  if boundary_count > 0 {
    let mut bi = boundary_count
    while bi > 0 {
      bi -= 1
      let rec = view.struct_boundaries[bi]
      let fin = finalize_struct_boundary(rec.facts, boundary_produced[bi])
      if rec.parent >= 0 && rec.parent < boundary_count {
        boundary_produced[rec.parent] = combine_contribution_shape(
          boundary_produced[rec.parent],
          fin,
        )
      } else if rec.participant >= 0 && rec.participant < participant_count {
        shapes[rec.participant] = combine_contribution_shape(
          shapes[rec.participant],
          fin,
        )
      }
    }
  }
  for pi in 0..<participant_count {
    if pi < view.participant_list_terms.length() &&
      !view.participant_list_terms[pi].is_empty() {
      shapes[pi] = combine_contribution_shape(
        shapes[pi],
        ContributionTransparentList,
      )
    }
  }
  let embed_values : Array[Value] = []
  for spec in view.sources {
    match solution.results.get(spec.key) {
      Some(r) =>
        for v in r.embed_values {
          embed_values.push(v)
        }
      None => ()
    }
  }
  let embed_lists_resolved : Array[Int32] = []
  for pi in 0..<participant_count {
    if pi < view.participant_list_terms.length() {
      for term in view.participant_list_terms[pi] {
        if !embed_lists_resolved.contains(term) {
          embed_lists_resolved.push(term)
        }
      }
    }
  }
  let participant_lists_resolved : Array[Array[Int32]] = []
  for _ in 0..<participant_count {
    participant_lists_resolved.push([])
  }
  let list_collect = self.with_host_view_env(host, view, HostCollecting, fn() {
    for spec in view.sources {
      match solution.results.get(spec.key) {
        Some(r) =>
          for ld in r.embed_lists {
            match
              self.resolve_prepared_embed_list_desc(
                view, spec, ld, embed_values,
              ) {
              Err(v) => return Err(v)
              Ok(ListEmbedPending) => return Ok(true)
              Ok(ListEmbedTerm(term)) => {
                embed_lists_resolved.push(term)
                if spec.participant >= 0 && spec.participant < participant_count {
                  participant_lists_resolved[spec.participant].push(term)
                }
              }
              Ok(ListEmbedValue) => ()
            }
          }
        None => ()
      }
    }
    Ok(false)
  })
  match list_collect {
    Err(v) => return PreparedCheckErr(v, self.new_scope(None))
    Ok(true) => return PreparedCheckPending
    Ok(false) => ()
  }
  for pi in 0..<participant_count {
    if !participant_lists_resolved[pi].is_empty() {
      shapes[pi] = combine_contribution_shape(
        shapes[pi],
        ContributionTransparentList,
      )
    }
  }
  let mut allow_ellipsis = false
  for flag in view.ellipsis_flags {
    if flag {
      allow_ellipsis = true
    }
  }
  for pid in participants {
    match self.plan_nodes[pid] {
      PStruct(node) =>
        if plan_struct_decls_have_ellipsis(node.decls) {
          allow_ellipsis = true
        }
      PValue(v, _, _) =>
        if plan_value_allows_ellipsis(v) {
          allow_ellipsis = true
        }
      _ => ()
    }
  }
  for v in embed_values {
    if plan_value_allows_ellipsis(v) {
      allow_ellipsis = true
    }
  }
  let eff_allow_ellipsis = allow_ellipsis && closed_rules.is_empty()
  let mut combined : ContributionShape = ContributionNoContribution
  for pi in 0..<participant_count {
    combined = combine_contribution_shape(combined, shapes[pi])
  }
  if !closed_rules.is_empty() {
    combined = combine_contribution_shape(combined, ContributionExplicitStruct)
  }
  if !embed_lists_resolved.is_empty() && participant_count == 0 {
    combined = combine_contribution_shape(combined, ContributionTransparentList)
  }
  if any_pending {
    return PreparedCheckPending
  }
  match combined {
    ContributionPending => return PreparedCheckPending
    ContributionFailed(v) => return PreparedCheckErr(v, self.new_scope(None))
    _ => ()
  }
  let effective_lists_only = match combined {
    ContributionTransparentList => !embed_lists_resolved.is_empty()
    _ => false
  }
  let inert_conditional_struct = match combined {
    ContributionNoContribution => true
    _ => false
  }
  let scalar_only = match combined {
    ContributionScalarContribution => true
    _ => false
  }
  let (host_potential_fields, host_dynamic_sources) = plan_view_potential_field_info(
    view,
  )
  let result_scope = self.new_scope(None)
  for group in view.slot_groups {
    result_scope.fields.push(group)
    add_lexical_field(result_scope, group.kind, group.name)
  }
  let mut bound_host_frame : HostFrame? = None
  let mut saved_host_env : HostSlotEnv? = None
  let mut saved_host_prep : PreparedInstance? = None
  let mut final_env : HostSlotEnv? = None
  match host {
    Some(binding) =>
      match self.find_host_frame_by_binding(binding) {
        Some(fr) => {
          bound_host_frame = Some(fr)
          saved_host_env = fr.env
          saved_host_prep = fr.prep
          let gen = self.next_host_view_generation
          self.next_host_view_generation += 1
          let env : HostSlotEnv = {
            binding,
            view_generation: gen,
            slot_groups: view.slot_groups,
            slot_owner_scopes: view.slot_owner_scopes,
            slot_index: view.slot_index,
            phase: HostBuildingContext,
            selection_identity: self.host_selection_identity(),
            ctx_id: 0,
            potential_fields: host_potential_fields,
            dynamic_sources: host_dynamic_sources,
            dynamic_keys: Map([]),
          }
          fr.env = Some(env)
          fr.prep = None
          final_env = Some(env)
        }
        None => ()
      }
    None => ()
  }
  let id = self.next_plan_instance_id
  self.next_plan_instance_id += 1
  let prev_active = self.plan_active_instance_id
  self.plan_active_instance_id = id
  let ctx_result = self.build_plan_context(
    view.slot_groups,
    view.slot_index,
    view.plan_scope_ids,
    host~,
  )
  self.plan_active_instance_id = prev_active
  let ctx_id = match ctx_result {
    Err(v) => {
      match bound_host_frame {
        Some(fr) => {
          fr.env = saved_host_env
          fr.prep = saved_host_prep
        }
        None => ()
      }
      return PreparedCheckErr(v, result_scope)
    }
    Ok(cid) => cid
  }
  let mut host_generation = 0
  let mut host_selection = ""
  match final_env {
    Some(env) => {
      let ready_env : HostSlotEnv = {
        binding: env.binding,
        view_generation: env.view_generation,
        slot_groups: env.slot_groups,
        slot_owner_scopes: env.slot_owner_scopes,
        slot_index: env.slot_index,
        phase: HostReady,
        selection_identity: env.selection_identity,
        ctx_id,
        potential_fields: env.potential_fields,
        dynamic_sources: env.dynamic_sources,
        dynamic_keys: env.dynamic_keys,
      }
      final_env = Some(ready_env)
      host_generation = ready_env.view_generation
      host_selection = ready_env.selection_identity
    }
    None => ()
  }
  // The source solver may retry yields and create temporary slots. Commit only
  // the converged contributions in registration order, not its worklist order.
  let observed_arcs = plan_observed_arcs(
    view,
    solution.results,
    participants,
    late_arcs,
  )
  let prep : PreparedInstance = {
    observed_arcs,
    id,
    slot_groups: view.slot_groups,
    slot_owner_scopes: view.slot_owner_scopes,
    slot_index: view.slot_index,
    slot_evidence: view.slot_evidence,
    plan_scope_ids: view.plan_scope_ids.copy(),
    result_scope,
    scope_pkgs: view.scope_pkgs.copy(),
    closed_rules,
    patterns: solution.patterns,
    value_patterns: view.value_patterns.copy(),
    raw_patterns: solution.raw_patterns,
    value_deferred_ids: view.value_deferred_ids.copy(),
    embed_values,
    embed_lists: if effective_lists_only {
      embed_lists_resolved
    } else {
      []
    },
    effective_lists_only,
    scalar_only,
    inert_conditional_struct,
    allow_ellipsis: eff_allow_ellipsis,
    ctx_id,
    host_binding: host,
    host_view_generation: host_generation,
    host_selection_identity: host_selection,
    host_potential_fields,
    host_dynamic_sources,
  }
  match bound_host_frame {
    Some(fr) => {
      match final_env {
        Some(env) => fr.env = Some(env)
        None => ()
      }
      fr.prep = Some(prep)
    }
    None => ()
  }
  PreparedCheckReady(prep)
}

///|
#warnings("-unused_value")
fn Evaluator::prepare_plan_instance_roots(
  self : Evaluator,
  root_ids : Array[Int32],
  host~ : HostBinding? = None,
) -> PreparedOutcome {
  let outcome = match self.prepare_plan_instance_roots_typed(root_ids, host~) {
    PreparedCheckReady(prep) => PreparedReady(prep)
    PreparedCheckErr(v, scope) => PreparedErr(v, scope)
    PreparedCheckPending =>
      PreparedErr(
        bottom_err(Incomplete, "incomplete host projection head"),
        self.new_scope(None),
      )
  }
  match outcome {
    PreparedReady(prep) => {
      let _ = prep.id
      outcome
    }
    PreparedErr(v, scope) => {
      let _ = scope.id
      PreparedErr(v, scope)
    }
  }
}

///|
fn Evaluator::with_prep_host_env(
  self : Evaluator,
  prep : PreparedInstance,
  f : () -> PlanOutcome,
) -> PlanOutcome {
  match prep.host_binding {
    Some(binding) => {
      let mut active = false
      match self.find_host_frame_by_binding(binding) {
        Some(frame) =>
          match frame.env {
            Some(env) =>
              if env.view_generation == prep.host_view_generation &&
                env.selection_identity == prep.host_selection_identity &&
                env.ctx_id == prep.ctx_id {
                match frame.prep {
                  Some(active_prep) if active_prep.id == prep.id =>
                    active = true
                  _ => ()
                }
              }
            None => ()
          }
        None => ()
      }
      if active {
        f()
      } else {
        let temp_env : HostSlotEnv = {
          binding,
          view_generation: prep.host_view_generation,
          slot_groups: prep.slot_groups,
          slot_owner_scopes: prep.slot_owner_scopes,
          slot_index: prep.slot_index,
          phase: HostReady,
          selection_identity: prep.host_selection_identity,
          ctx_id: prep.ctx_id,
          potential_fields: prep.host_potential_fields,
          dynamic_sources: prep.host_dynamic_sources,
          dynamic_keys: Map([]),
        }
        self.host_frames.push({
          binding,
          env: Some(temp_env),
          prep: Some(prep),
        })
        let res = f()
        ignore(self.host_frames.pop())
        res
      }
    }
    None => f()
  }
}

///|
fn Evaluator::force_prepared_slot(
  self : Evaluator,
  prep : PreparedInstance,
  si : Int32,
) -> PlanOutcome {
  self.with_prep_host_env(prep, fn() {
    self.force_prepared_slot_inner(prep, si)
  })
}

///|
fn Evaluator::force_prepared_slot_inner(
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
      self.eval_bottom_failure(
        AbsentOptionalRead,
        UndefinedRef,
        "optional field `\{group.name}` is not present",
        origin_slot=group.name,
      ),
      prep.result_scope,
    )
  }
  let slot_key = list_slot_key(prep.id, si)
  let dep_target = self.list_find_slot_context(slot_key)
  match dep_target {
    Some((frame, prefix)) => {
      let scopes : Map[Int32, Bool] = Map([])
      for owner_scope in prep.slot_owner_scopes {
        scopes.set(owner_scope.id, true)
      }
      frame.dep_stack.push({ prefix, scopes, })
    }
    None => ()
  }
  let prev_pending = self.plan_pending
  self.plan_pending = false
  let value = self.eval_field_group(prep.slot_owner_scopes[si], group, None)
  match dep_target {
    Some((frame, _)) => ignore(frame.dep_stack.pop())
    None => ()
  }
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
  self.with_prep_host_env(prep, fn() {
    self.force_prepared_instance_inner(prep)
  })
}

///|
fn Evaluator::force_prepared_instance_inner(
  self : Evaluator,
  prep : PreparedInstance,
) -> PlanOutcome {
  if prep.ctx_id > 0 {
    let scc_count = self.plan_contexts[prep.ctx_id - 1].scc_roots.length()
    for scc_idx in 0..<scc_count {
      let ctx0 = self.plan_contexts[prep.ctx_id - 1]
      let mut needed = false
      let mut owner_si = -1
      let mut owner_ok = true
      for r in ctx0.scc_roots[scc_idx] {
        for m in ctx0.comp_members[r] {
          if ctx0.intercept_slots[m] {
            needed = true
            if owner_si < 0 {
              owner_si = m
            } else if prep.slot_groups[m].kind !=
              prep.slot_groups[owner_si].kind ||
              prep.slot_groups[m].name != prep.slot_groups[owner_si].name {
              owner_ok = false
            }
          }
        }
      }
      if needed {
        let owner_opt = if owner_ok &&
          owner_si >= 0 &&
          prep.slot_groups[owner_si].constraint == Normal {
          Some(
            self.make_list_owner_context(
              prep.slot_owner_scopes[owner_si],
              prep.slot_groups[owner_si],
              prep.host_binding,
            ),
          )
        } else {
          None
        }
        self.eval_plan_scc(prep.ctx_id, scc_idx, None, owner=owner_opt)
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
    self.list_register_actual_group(group)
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
    prep.allow_ellipsis,
    deferred_ids,
  )
  let merged = match merged0 {
    Struct(s) => self.expand_deferred_on_struct(s)
    _ => merged0
  }
  let mut final_value = if prep.scalar_only {
    Top
  } else if !prep.patterns.is_empty() {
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
    let has_local_shape = !prep.scalar_only &&
      (
        !local_fields.is_empty() ||
        !prep.patterns.is_empty() ||
        !prep.raw_patterns.is_empty() ||
        !prep.closed_rules.is_empty()
      )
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
  if final_value is Struct(s) {
    let observed = s.observe_as(prep.observed_arcs.names)
    final_value = Struct(observed.with_registration(prep.observed_arcs.frozen))
  }
  PlanReady(final_value, prep.result_scope)
}

///|
priv enum StructRootsRaw {
  StructRootsRawEval(PlanOutcome)
  StructRootsRawLists(PreparedInstance, Array[Int32])
  StructRootsRawTop(PlanOutcome)
}

///|
fn Evaluator::prepare_force_struct_roots_raw(
  self : Evaluator,
  root_ids : Array[Int32],
  host~ : HostBinding? = None,
) -> StructRootsRaw {
  match self.prepare_plan_instance_roots_typed(root_ids, host~) {
    PreparedCheckPending => StructRootsRawEval(PlanPending)
    PreparedCheckErr(v, scope) => StructRootsRawEval(PlanReady(v, scope))
    PreparedCheckReady(prep) =>
      if prep.effective_lists_only {
        StructRootsRawLists(prep, prep.embed_lists)
      } else {
        let outcome = self.force_prepared_instance(prep)
        if prep.inert_conditional_struct {
          StructRootsRawTop(outcome)
        } else {
          StructRootsRawEval(outcome)
        }
      }
  }
}

///|
fn Evaluator::materialize_effective_list_roots(
  self : Evaluator,
  list_ids : Array[Int32],
  host~ : HostBinding? = None,
) -> PlanOutcome {
  let combined = match self.normalize_meet(list_ids) {
    Err(v) => return PlanReady(v, self.new_scope(None))
    Ok(id) => id
  }
  match
    self.resolve_effective_list(combined, demand=EffectiveListDemandFinalValue) {
    EffectiveListReady(shape) => self.materialize_plan_list(shape, host~)
    EffectiveListChoice(choice_pid) | EffectiveListEquivalent(choice_pid) =>
      self.materialize_plan_outcome(choice_pid, host~)
    EffectiveListNeedChoice(v) => PlanReady(v, self.new_scope(None))
    EffectiveListWaiting => PlanPending
    EffectiveListFailed(v) => PlanReady(v, self.new_scope(None))
    EffectiveListNotList =>
      PlanReady(
        bottom_err(InvalidOp, "invalid effective list embed"),
        self.new_scope(None),
      )
  }
}

///|
fn Evaluator::materialize_struct_result(
  self : Evaluator,
  root_ids : Array[Int32],
  host~ : HostBinding? = None,
) -> PlanEvalResult {
  self.materialize_struct_result_impl(root_ids, None, host~)
}

///|
fn Evaluator::materialize_struct_probe_result(
  self : Evaluator,
  root_ids : Array[Int32],
  host~ : HostBinding? = None,
) -> (PlanEvalResult, Bool) {
  let fork_flag : Ref[Bool] = { val: false, }
  let res = self.materialize_struct_result_impl(
    root_ids,
    Some(fork_flag),
    host~,
  )
  (res, fork_flag.val)
}

///|
fn Evaluator::materialize_struct_result_impl(
  self : Evaluator,
  root_ids : Array[Int32],
  fork_flag : Ref[Bool]?,
  host~ : HostBinding? = None,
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
  let raw = self.prepare_force_struct_roots_raw(root_ids, host~)
  let req = self.plan_choice_request
  self.plan_choice_request = None
  let resource_failure = match raw {
    StructRootsRawEval(PlanReady(v, _)) | StructRootsRawTop(PlanReady(v, _)) =>
      match v {
        Bottom(errs) => has_resource_limit_error(errs)
        _ => false
      }
    _ => false
  }
  let result = match (req, raw) {
    (Some(r), _) if !resource_failure => {
      match fork_flag {
        Some(flag) => flag.val = true
        None => ()
      }
      self.materialize_plan_struct_choice_fork_result(root_ids, r, host~)
    }
    (_, StructRootsRawEval(PlanReady(v, scope)))
    | (_, StructRootsRawTop(PlanReady(v, scope))) =>
      plan_eval_plain(PlanReady(v, scope))
    (_, StructRootsRawEval(PlanPending))
    | (_, StructRootsRawTop(PlanPending)) => plan_eval_plain(PlanPending)
    (_, StructRootsRawLists(prep, lists)) =>
      plan_eval_plain(
        self.with_prep_host_env(prep, fn() {
          self.materialize_effective_list_roots(lists, host~)
        }),
      )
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
fn Evaluator::try_plan_field_group(
  self : Evaluator,
  owner_scope : Scope,
  fg : FieldGroup,
  host~ : HostBinding? = None,
) -> Value? {
  if fg.entries.is_empty() || fg.constraint != Normal {
    return None
  }
  let list_owner = self.make_list_owner_context(owner_scope, fg, host)
  if fg.entries.length() == 1 {
    if fg.entries[0].payload is FieldExpr(expr) {
      match unwrap_plan_parens(expr) {
        Struct(decls, span) =>
          if plan_expr_is_pure_value(Struct(decls, span)) {
            return None
          }
        List(_, _, _, _) => ()
        Slice(_, _, _, _) => ()
        Index(_, _, _) => ()
        Call(callee, args, _) if args.length() == 1 &&
          plan_prelude_call(fg.entries[0].scope, callee, "and") => ()
        Call(callee, args, _) if args.length() == 1 &&
          plan_prelude_call(fg.entries[0].scope, callee, "or") => ()
        Binary(And, _, _, _) if fg.kind == Regular &&
          !fg.entries[0].scope.close_field_values => ()
        Binary(Or, _, _, _) => ()
        Unary(Default, _, _) => ()
        Ident(_, Def, _) | Ident(_, HiddenDef, _) => ()
        Call(callee, args, _) if args.length() == 1 &&
          plan_prelude_call(fg.entries[0].scope, callee, "close") => ()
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
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PListSlice(_, _, _) =>
      match
        self.resolve_effective_list(
          root,
          demand=EffectiveListDemandFinalValue,
          owner=Some(list_owner),
        ) {
        EffectiveListReady(shape) =>
          self.materialize_plan_list(shape, owner=Some(fg), host~)
        EffectiveListChoice(choice_pid) | EffectiveListEquivalent(choice_pid) =>
          self.materialize_plan_outcome(
            choice_pid,
            host~,
            owner=Some(list_owner),
          )
        EffectiveListNeedChoice(v) => return Some(v)
        EffectiveListFailed(v) => return Some(v)
        EffectiveListWaiting => PlanPending
        EffectiveListNotList => return None
      }
    _ => self.materialize_plan_outcome(root, host~, owner=Some(list_owner))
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
  iteration_bindings : Array[(String, String)]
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
  recipes : Array[EmbedOperandRecipe?]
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
  binding_context : BodyBindingContext?
  list_link : ListOccurrence?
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
  list_uses : Array[ListSourceUse]
  mut any : Bool
  mut pending : Bool
  mut yielded : Bool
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
  boundary : Int32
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
priv struct EmbedOperandRecipe {
  original_operand : @syntax.Expr
  boundary : PlanResultBoundary
  demand : OperandDemand
  span : @syntax.Span?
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
  recipes : Array[EmbedOperandRecipe?]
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
  recipes : Array[EmbedOperandRecipe?]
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
priv struct PlanEmbedListDesc {
  desc : PlanEmbedSourceDesc
  selection_identity : String
  yield_owner_id : String
  yield_group_id : String
  parent_yield : String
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
/// Expanding a previously materialized struct into a source produces two
/// distinct results. Slot contributions carry values for unification, while
/// the label-only registration forest retains their original admission phases.
/// A zero-field struct may still reserve a later-concretized label.
priv struct StoredContributions {
  fields : Array[PlanValueContribution]
  registration : Array[FrozenArc]
  mut has_deferred : Bool
}

///|
fn StoredContributions::new() -> StoredContributions {
  { fields: [], registration: [], has_deferred: false, }
}

///|
priv enum SlotContributionOrigin {
  StaticDeclaration
  ActiveYield
  DynamicLabel
  PatternContribution
  EmbeddedContribution
  ExternalContribution
}

///|
priv struct SlotContributionEvidence {
  field_key : FieldKey
  source_key : String
  spec_key : String
  entry_index : Int32
  origin : SlotContributionOrigin
  declared_constraint : @syntax.FieldConstraint
  effective_constraint : @syntax.FieldConstraint
  dynamic_key : Bool
  pattern_generated : Bool
}

///|
priv struct SlotEvidence {
  contributions : Array[SlotContributionEvidence]
}

///|
priv enum ContributionShape {
  ContributionNoContribution
  ContributionExplicitStruct
  ContributionTransparentList
  ContributionScalarContribution
  ContributionOtherConstraint
  ContributionPending
  ContributionFailed(Value)
}

///|
fn contribution_shape_tag(shape : ContributionShape) -> String {
  match shape {
    ContributionNoContribution => "none"
    ContributionExplicitStruct => "struct"
    ContributionTransparentList => "list"
    ContributionScalarContribution => "scalar"
    ContributionOtherConstraint => "other"
    ContributionPending => "pending"
    ContributionFailed(_) => "failed"
  }
}

///|
priv enum StructBoundaryRole {
  StructExpression
  ComprehensionYield
}

///|
priv struct StructBoundaryFacts {
  role : StructBoundaryRole
  has_regular_field : Bool
  has_required_field : Bool
  has_optional_field : Bool
  has_ellipsis : Bool
  has_pattern : Bool
  has_embed_source : Bool
  has_comprehension_source : Bool
  syntactically_empty : Bool
}

///|
fn collect_struct_boundary_facts(
  decls : Array[@syntax.Decl],
  role : StructBoundaryRole,
) -> StructBoundaryFacts {
  let mut has_regular_field = false
  let mut has_required_field = false
  let mut has_optional_field = false
  let mut has_ellipsis = false
  let mut has_pattern = false
  let mut has_embed_source = false
  let mut has_comprehension_source = false
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(_, kind, _) =>
              match first.constraint {
                Optional => has_optional_field = true
                Required => if kind == Regular { has_required_field = true }
                Normal => if kind == Regular { has_regular_field = true }
              }
            StringLit(_, _) =>
              match first.constraint {
                Optional => has_optional_field = true
                Required => has_required_field = true
                Normal => has_regular_field = true
              }
            DynamicExpr(_, _) | DynamicInterp(_, _) => ()
            Pattern(_, _, _) => has_pattern = true
          }
        }
      Embed(_, _, _) => has_embed_source = true
      Comprehension(_, _, _) => has_comprehension_source = true
      Ellipsis(_) => has_ellipsis = true
      Let(_, _, _) | Attribute(_) => ()
    }
  }
  {
    role,
    has_regular_field,
    has_required_field,
    has_optional_field,
    has_ellipsis,
    has_pattern,
    has_embed_source,
    has_comprehension_source,
    syntactically_empty: decls.is_empty(),
  }
}

///|
fn finalize_struct_boundary(
  facts : StructBoundaryFacts,
  produced : ContributionShape,
) -> ContributionShape {
  let _ = facts.has_optional_field
  match produced {
    ContributionFailed(_) | ContributionPending => produced
    _ => {
      let structural_evidence = facts.has_embed_source ||
        facts.has_comprehension_source
      let barrier_explicit = (facts.has_ellipsis || facts.has_pattern) &&
        !structural_evidence
      let explicit = facts.has_regular_field ||
        facts.has_required_field ||
        barrier_explicit
      if explicit {
        combine_contribution_shape(ContributionExplicitStruct, produced)
      } else {
        match facts.role {
          ComprehensionYield =>
            if facts.syntactically_empty {
              combine_contribution_shape(ContributionExplicitStruct, produced)
            } else {
              produced
            }
          StructExpression =>
            if facts.syntactically_empty {
              combine_contribution_shape(ContributionExplicitStruct, produced)
            } else if facts.has_embed_source || facts.has_comprehension_source {
              produced
            } else {
              combine_contribution_shape(ContributionExplicitStruct, produced)
            }
        }
      }
    }
  }
}

///|
fn combine_contribution_shape(
  a : ContributionShape,
  b : ContributionShape,
) -> ContributionShape {
  match (a, b) {
    (ContributionFailed(v), _) | (_, ContributionFailed(v)) =>
      ContributionFailed(v)
    (ContributionPending, _) | (_, ContributionPending) => ContributionPending
    (ContributionNoContribution, x) | (x, ContributionNoContribution) => x
    (ContributionTransparentList, ContributionTransparentList) =>
      ContributionTransparentList
    (ContributionExplicitStruct, ContributionTransparentList)
    | (ContributionTransparentList, ContributionExplicitStruct)
    | (ContributionTransparentList, ContributionScalarContribution)
    | (ContributionScalarContribution, ContributionTransparentList)
    | (ContributionTransparentList, ContributionOtherConstraint)
    | (ContributionOtherConstraint, ContributionTransparentList) =>
      ContributionFailed(
        Bottom([
          CueError::new(
            ValueConflict,
            "conflicting values (mismatched types list and struct)",
          ),
        ]),
      )
    (ContributionExplicitStruct, ContributionExplicitStruct)
    | (ContributionExplicitStruct, ContributionOtherConstraint)
    | (ContributionOtherConstraint, ContributionExplicitStruct) =>
      ContributionExplicitStruct
    (ContributionExplicitStruct, ContributionScalarContribution)
    | (ContributionScalarContribution, ContributionExplicitStruct) =>
      ContributionFailed(
        Bottom([
          CueError::new(
            ValueConflict,
            "conflicting values (mismatched types int and struct)",
          ),
        ]),
      )
    (ContributionScalarContribution, ContributionScalarContribution) =>
      ContributionScalarContribution
    (ContributionScalarContribution, ContributionOtherConstraint)
    | (ContributionOtherConstraint, ContributionScalarContribution)
    | (ContributionOtherConstraint, ContributionOtherConstraint) =>
      ContributionOtherConstraint
  }
}

///|
priv struct SourceResult {
  list_uses : Array[ListSourceUse]
  contributions : Array[PlanContribution]
  value_contributions : StoredContributions
  embed_sources : Array[PlanEmbedSourceDesc]
  embed_lists : Array[PlanEmbedListDesc]
  patterns : Array[PatternConstraint]
  raw_patterns : Array[RawPattern]
  embed_values : Array[Value]
  reads : Array[String]
  writes : Array[String]
  errors : Array[CueError]
  mut pending : Bool
  mut closed_any : Bool
  mut zero_yield : Bool
  mut yield_groups : Array[PlanYieldGroup]
  mut shape : ContributionShape
}

///|
fn pending_source_result() -> SourceResult {
  {
    list_uses: [],
    contributions: [],
    value_contributions: StoredContributions::new(),
    embed_sources: [],
    embed_lists: [],
    patterns: [],
    raw_patterns: [],
    embed_values: [],
    reads: [],
    writes: [],
    errors: [],
    pending: true,
    closed_any: false,
    zero_yield: false,
    yield_groups: [],
    shape: ContributionPending,
  }
}

///|
priv struct MaterializedOrder {
  names : Array[(@syntax.IdentKind, String)]
  frozen : FrozenArcs
  by_plan : Map[Int32, FrozenArcs]
}

///|
priv enum StructArcEvent {
  FixedArc(@syntax.IdentKind, String)
  RetainedArcs(Array[FrozenArc])
  StaticEmbed(String)
  DynamicArc(String)
  YieldArcs(String)
}

///|
priv struct PlanSourceView {
  root_arcs : Array[StructArcEvent]
  participant_arc_starts : Array[Int32]
  mut arc_cursor : Array[StructArcEvent]
  embed_arcs : Map[String, Array[StructArcEvent]]
  slot_groups : Array[FieldGroup]
  slot_owner_scopes : Array[Scope]
  slot_index : Map[String, Int32]
  slot_evidence : Array[SlotEvidence]
  plan_scope_ids : Map[Int32, Bool]
  sources : Array[SourceSpec]
  closed_flags : Array[Bool]
  ellipsis_flags : Array[Bool]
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
  struct_boundaries : Array[PlanStructBoundary]
  participant_shapes : Array[ContributionShape]
  participant_has_ellipsis : Array[Bool]
  participant_list_terms : Array[Array[Int32]]
  mut current_allow_ellipsis : Bool
  mut pending : Bool
}

///|
// Traverse the converged view's registration graph. Embeddings splice their
// fixed arcs in place; computed names are scheduled after fixed arcs. A later
// comprehension wave may itself embed a source with more computed names.
// The explicit stacks avoid allocating recursive host frames for long inputs.
fn plan_observed_arcs(
  view : PlanSourceView,
  results : Map[String, SourceResult],
  participants : Array[Int32],
  late : Map[Int32, Bool]?,
) -> MaterializedOrder {
  // Build a detached label-only registration tree from final solver outputs,
  // then run it by waves. Frozen values contribute at their original wave;
  // semantic evaluation continues to use their unchanged captured Value.
  let roots : Array[Array[FrozenArc]] = []
  let by_plan : Map[Int32, FrozenArcs] = Map([])
  let mut any_deferred = false
  let seen : Map[String, Bool] = Map([])
  for delayed in [false, true] {
    if delayed && late is None {
      break
    }
    let root : Array[FrozenArc] = []
    roots.push(root)
    let jobs : Array[(StructArcEvent, Array[FrozenArc])] = []
    fn feed(xs : Array[StructArcEvent], target : Array[FrozenArc]) {
      for j = xs.length() - 1; j >= 0; j = j - 1 {
        jobs.push((xs[j], target))
      }
    }
    for i, participant in participants {
      if late is Some(choice) && choice.contains(participant) != delayed {
        continue
      }
      let part : Array[FrozenArc] = []
      let mut part_deferred = false
      let end = if i + 1 < participants.length() {
        view.participant_arc_starts[i + 1]
      } else {
        view.root_arcs.length()
      }
      for j = end - 1; j >= view.participant_arc_starts[i]; j = j - 1 {
        jobs.push((view.root_arcs[j], part))
      }
      while jobs.pop() is Some((job, target)) {
        match job {
          FixedArc(kind, name) => target.push(FrozenLabel(kind, name))
          RetainedArcs(events) =>
            for e in events {
              target.push(e)
              if !(e is FrozenLabel(_, _)) {
                part_deferred = true
              }
            }
          StaticEmbed(key) | DynamicArc(key) | YieldArcs(key) => {
            if seen.contains(key) {
              continue
            }
            seen.set(key, true)
            guard results.get(key) is Some(res) else { continue }
            let branch = match job {
              DynamicArc(_) => {
                let q = []
                target.push(FrozenDynamic(q))
                part_deferred = true
                q
              }
              YieldArcs(_) => {
                let q = []
                target.push(FrozenYield(q))
                part_deferred = true
                q
              }
              _ => target
            }
            if view.embed_arcs.get(key) is Some(segment) && !segment.is_empty() {
              feed(segment, branch)
            } else {
              for late_key in [false, true] {
                for c in res.contributions {
                  if c.dynamic_key == late_key {
                    branch.push(FrozenLabel(c.kind, c.name))
                  }
                }
                if !late_key {
                  for ev in res.value_contributions.registration {
                    branch.push(ev)
                  }
                  if res.value_contributions.has_deferred {
                    part_deferred = true
                  }
                }
              }
              for value in res.embed_values {
                if value is Struct(s) {
                  if s.iteration_order.registration is Some(saved) {
                    for e in saved.events {
                      branch.push(e)
                    }
                    if saved.has_deferred {
                      part_deferred = true
                    }
                  } else {
                    for f in s.iteration_fields() {
                      branch.push(FrozenLabel(f.kind, f.name))
                    }
                  }
                }
              }
            }
          }
        }
      }
      if part_deferred {
        any_deferred = true
      }
      for e in part {
        root.push(e)
      }
      by_plan.set(participant, { events: part, has_deferred: part_deferred, })
    }
  }
  let frozen = roots[0]
  if roots.length() > 1 && !roots[1].is_empty() {
    frozen.push(FrozenLate(roots[1]))
    any_deferred = true
  }
  {
    names: flatten_frozen_arcs([frozen]),
    frozen: { events: frozen, has_deferred: any_deferred, },
    by_plan,
  }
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
  boundary : Int32
}

///|
priv struct PlanStructBoundary {
  facts : StructBoundaryFacts
  participant : Int32
  parent : Int32
  mut produced : ContributionShape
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
  out_value_contribs : StoredContributions
  out_embed_sources : Array[PlanEmbedSourceDesc]
  out_embed_lists : Array[PlanEmbedListDesc]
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
priv enum EmbedExpansion {
  EmbedExpanded(Bool, ContributionShape)
  EmbedNoContribution
  EmbedWaiting
  EmbedNeedChoice
  EmbedFailed(Value)
}

///|
fn embed_expansion_flag(exp : EmbedExpansion) -> Bool {
  match exp {
    EmbedExpanded(flag, _) => flag
    _ => false
  }
}

///|
fn embed_value_contribution_shape(value : Value) -> ContributionShape {
  match value {
    Top => ContributionNoContribution
    Struct(_) => ContributionExplicitStruct
    List(_) => ContributionTransparentList
    _ => ContributionScalarContribution
  }
}

///|
fn combine_embed_expansion(
  a : EmbedExpansion,
  b : EmbedExpansion,
) -> EmbedExpansion {
  match (a, b) {
    (EmbedFailed(v), _) | (_, EmbedFailed(v)) => EmbedFailed(v)
    (EmbedWaiting, _) | (_, EmbedWaiting) => EmbedWaiting
    (EmbedNeedChoice, _) | (_, EmbedNeedChoice) => EmbedNeedChoice
    (EmbedNoContribution, x) | (x, EmbedNoContribution) => x
    (EmbedExpanded(f1, s1), EmbedExpanded(f2, s2)) =>
      EmbedExpanded(f1 || f2, combine_contribution_shape(s1, s2))
  }
}

///|
fn merge_embed_expansion(
  parent : ContributionShape,
  exp : EmbedExpansion,
) -> ContributionShape {
  match exp {
    EmbedExpanded(_, shape) => combine_contribution_shape(parent, shape)
    EmbedNoContribution => parent
    EmbedWaiting | EmbedNeedChoice =>
      match parent {
        ContributionFailed(_) => parent
        _ => ContributionPending
      }
    EmbedFailed(v) =>
      match parent {
        ContributionFailed(_) => parent
        _ => ContributionFailed(v)
      }
  }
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
    match desc.binding_context {
      Some(c) => if c.is_yield_body { "y" } else { "n" }
      None => "?"
    },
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
  if desc.list_link is Some(l) {
    parts.push(list_body_route_key(l))
  }
  parts.push(desc.lets.length().to_string())
  for pair in desc.lets {
    parts.push(pair.0)
  }
  plan_encoded_key(parts)
}

///|
fn list_body_route_key(link : ListOccurrence) -> String {
  let paths = link.reads.map(fn(path) { plan_encoded_key(path) })
  paths.sort()
  let route = match link.route {
    Some(r) => {
      let deps = r.reads.map(fn(path) { plan_encoded_key(path) })
      deps.sort()
      plan_encoded_key([
        r.source,
        r.contribution,
        r.mask_inherited.to_string(),
        plan_encoded_key(deps),
      ])
    }
    None => ""
  }
  plan_encoded_key([
    "list-body",
    link.occurrence.to_string(),
    link.origin.to_string(),
    plan_encoded_key(link.prefix),
    link.track_ordinary.to_string(),
    plan_encoded_key(paths),
    route,
  ])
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
  plan_sig_push(
    buf,
    match desc.binding_context {
      Some(c) => if c.is_yield_body { "y" } else { "n" }
      None => "?"
    },
  )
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
  if desc.list_link is Some(l) {
    plan_sig_push(buf, list_body_route_key(l))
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
fn plan_iteration_bindings_key(bindings : Array[(String, String)]) -> String {
  let parts : Array[String] = ["I", bindings.length().to_string()]
  for pair in bindings {
    parts.push(pair.0)
    parts.push(pair.1)
  }
  plan_encoded_key(parts)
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
    plan_iteration_bindings_key(desc.iteration_bindings),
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
fn slot_evidence_ensure(view : PlanSourceView, si : Int32) -> Unit {
  while view.slot_evidence.length() <= si {
    view.slot_evidence.push({ contributions: [], })
  }
}

///|
fn slot_evidence_record(
  view : PlanSourceView,
  si : Int32,
  entry_index : Int32,
  field_key : FieldKey,
  spec_key : String,
  source_key : String,
  origin : SlotContributionOrigin,
  declared_constraint : @syntax.FieldConstraint,
  effective_constraint : @syntax.FieldConstraint,
  dynamic_key : Bool,
  pattern_generated : Bool,
) -> Unit {
  slot_evidence_ensure(view, si)
  let slot = view.slot_evidence[si]
  let rec : SlotContributionEvidence = {
    field_key,
    source_key,
    spec_key,
    entry_index,
    origin,
    declared_constraint,
    effective_constraint,
    dynamic_key,
    pattern_generated,
  }
  for i, existing in slot.contributions {
    if existing.entry_index == entry_index &&
      existing.spec_key == spec_key &&
      existing.source_key == source_key {
      slot.contributions[i] = rec
      return
    }
  }
  for i, existing in slot.contributions {
    if existing.entry_index == entry_index {
      slot.contributions[i] = rec
      return
    }
  }
  slot.contributions.push(rec)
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
      slot_evidence_ensure(view, si)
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
    Some(sc) => {
      match desc.binding_context {
        Some(ctx) => sc.body_binding_context = Some(ctx)
        None => ()
      }
      return Ok(sc)
    }
    None => ()
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let sc = match desc.list_link {
    Some(link) =>
      { ..self.new_scope(Some(parent_scope)), list_occurrence: Some(link), }
    None => self.new_scope(Some(parent_scope))
  }
  sc.owner_pkg_id = desc.owner_pkg
  sc.body_binding_context = desc.binding_context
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
    if desc.binding_context is Some(ctx) &&
      ctx.is_yield_body &&
      list_owner_consumed_field(sc, f.kind, f.name) {
      list_bind_consumed_reference(sc, f.name, f.alias_name, f.lexical)
      continue
    }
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
  field_key : FieldKey,
  origin : SlotContributionOrigin,
  declared_constraint : @syntax.FieldConstraint,
  effective_constraint : @syntax.FieldConstraint,
  dynamic_key : Bool,
  pattern_generated : Bool,
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let entry_scope = self.list_rhs_scope(entry_scope, field_key.name, expr)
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
            slot_evidence_record(
              view, old_si, old_ei, field_key, spec_key, contrib_key, origin, declared_constraint,
              effective_constraint, dynamic_key, pattern_generated,
            )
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
  slot_evidence_record(
    view, si, idx, field_key, spec_key, contrib_key, origin, declared_constraint,
    effective_constraint, dynamic_key, pattern_generated,
  )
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
  parts.push(plan_embed_recipes_signature(proj.recipes))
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
      let recipe = embed_make_recipe(scope, target, OperandSelector)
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
          embed_parsed_push_seg(
            parsed,
            PlanEmbedPathField(FieldKey::new(sel_kind, sel_name, owner_pkg)),
            Some(recipe),
          )
        StringLit(sel_name) =>
          embed_parsed_push_seg(
            parsed,
            PlanEmbedPathField(FieldKey::new(Regular, sel_name, owner_pkg)),
            Some(recipe),
          )
      }
      Ok(Some(parsed))
    }
    Index(target, index, _) => {
      let key_steps = steps.copy()
      let key_depth = parent_depth
      let recipe = embed_make_recipe(scope, target, OperandIndex)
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
          embed_parsed_push_seg(parsed, PlanEmbedPathIndex(idx), Some(recipe))
        }
        String(sel_name, _) =>
          embed_parsed_push_seg(
            parsed,
            PlanEmbedPathField(FieldKey::new(Regular, sel_name, owner_pkg)),
            Some(recipe),
          )
        _ =>
          embed_parsed_push_seg(
            parsed,
            PlanEmbedPathDynamic(index, key_steps, key_depth),
            Some(recipe),
          )
      }
      Ok(Some(parsed))
    }
    Call(callee, args, _) =>
      if args.length() == 1 && plan_prelude_call(scope, callee, "close") {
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
            recipes: [],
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
          recipes: [],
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
                let parsed : PlanEmbedParsed = {
                  root: proj.root,
                  steps: proj.steps.copy(),
                  steps_parent_depth: proj.parent_depth,
                  path: proj.path.copy(),
                  recipes: proj.recipes.copy(),
                  closes: [],
                }
                embed_parsed_push_seg(
                  parsed,
                  PlanEmbedPathListElem(proj.elem_index),
                  None,
                )
                return Ok(Some(parsed))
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
                      PlanIterField(k) =>
                        embed_parsed_push_seg(p, PlanEmbedPathField(k), None)
                      PlanIterIndex(i) =>
                        embed_parsed_push_seg(p, PlanEmbedPathIndex(i), None)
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
                recipes: [],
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
          recipes: [],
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
      recipes: [],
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
        recipes: p.recipes,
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
        recipes: [],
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
      for path_idx, seg in desc.path {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        if cur.is_bottom() {
          break
        }
        match embed_desc_recipe_at(desc, path_idx) {
          Some(recipe) =>
            match
              plan_operand_boundary_error(
                recipe.boundary,
                recipe.demand,
                recipe.span,
              ) {
              Some(err) =>
                if self.plan_pending {
                  return Ok(PlanEmbedResPending)
                } else {
                  return Ok(PlanEmbedResFailed(err))
                }
              None => ()
            }
          None => ()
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
  match self.list_binding_operand_plan(view, base, scope, expr, steps, depth) {
    Err(v) => Err(v)
    Ok(None) => Ok(None)
    Ok(Some(op)) => Ok(Some(op.term))
  }
}

///|
fn Evaluator::list_binding_operand_plan(
  self : Evaluator,
  view : PlanSourceView,
  base : Scope,
  scope : Scope,
  expr : @syntax.Expr,
  steps : Array[PlanScopeStep],
  depth : Int32,
) -> Result[PlannedOperand?, Value] {
  let key = plan_encoded_key([
    base.id.to_string(),
    depth.to_string(),
    plan_steps_lex_key(steps),
    @syntax.format_expr(expr),
    self.current_pkg_id.to_string(),
  ])
  if view.list_roots.get(key) is Some(id) {
    return Ok(
      Some({
        term: id,
        boundary: plan_expr_result_boundary(scope, expr),
        span: Some(expr.span()),
      }),
    )
  }
  let result = self.plan_operand_with_boundary(scope, expr, [], Map([]))
  match result {
    Ok(Some(op)) => {
      if !self.plan_pending {
        view.list_roots.set(key, op.term)
      }
      Ok(Some(op))
    }
    Ok(None) => Ok(None)
    Err(v) => Err(v)
  }
}

///|
fn plan_embed_choice_key(desc : PlanEmbedSourceDesc) -> String {
  let parts : Array[String] = [
    desc.identity,
    "recipes",
    plan_embed_recipes_signature(desc.recipes),
  ]
  if !desc.closes.is_empty() {
    parts.push("embed-choice")
    for pos in desc.closes {
      parts.push("close:\{pos}")
    }
  }
  plan_encoded_key(parts)
}

///|
fn Evaluator::select_plan_embed_term_choices(
  self : Evaluator,
  term : Int32,
  key : String,
  depth : Int32,
) -> Result[Int32, Value] {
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
  match self.plan_nodes[cur] {
    PChoice(_, _) =>
      match self.select_or_request_embed_choice(key, cur) {
        Err(v) => Err(v)
        Ok(Some(arm)) =>
          self.select_plan_embed_term_choices(arm, key + "/a", depth + 1)
        Ok(None) => Ok(cur)
      }
    PConjunction(ids) => {
      let next : Array[Int32] = []
      let mut changed = false
      for i, id in ids {
        let child_key = plan_encoded_key([key, "c", i.to_string()])
        let picked = match
          self.select_plan_embed_term_choices(id, child_key, depth + 1) {
          Err(v) => return Err(v)
          Ok(pid) => pid
        }
        if picked != id {
          changed = true
        }
        next.push(picked)
      }
      if changed {
        self.alloc_plan(PConjunction(next))
      } else {
        Ok(term)
      }
    }
    PClosed(inner, names) => {
      let picked = match
        self.select_plan_embed_term_choices(
          inner,
          plan_encoded_key([key, "cl"]),
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(pid) => pid
      }
      if picked == inner {
        Ok(term)
      } else {
        self.alloc_plan(PClosed(picked, names))
      }
    }
    PShallowClosed(inner, names) => {
      let picked = match
        self.select_plan_embed_term_choices(
          inner,
          plan_encoded_key([key, "scl"]),
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(pid) => pid
      }
      if picked == inner {
        Ok(term)
      } else {
        self.alloc_plan(PShallowClosed(picked, names))
      }
    }
    PSelectedHost(roots, path_sel) => {
      let next : Array[Int32] = []
      let mut changed = false
      let path_key = plan_selection_key(path_sel)
      let saved_sel = self.plan_choice_selection
      if !path_sel.is_empty() {
        self.plan_choice_selection = plan_apply_selection_pairs(
          saved_sel, path_sel,
        )
      }
      let mut failure : Value? = None
      for i, id in roots {
        let child_key = plan_encoded_key([key, "h", i.to_string(), path_key])
        match self.select_plan_embed_term_choices(id, child_key, depth + 1) {
          Err(v) => {
            failure = Some(v)
            break
          }
          Ok(picked) => {
            if picked != id {
              changed = true
            }
            next.push(picked)
          }
        }
      }
      self.plan_choice_selection = saved_sel
      match failure {
        Some(v) => Err(v)
        None =>
          if changed {
            self.alloc_plan(PSelectedHost(next, path_sel.copy()))
          } else {
            Ok(term)
          }
      }
    }
    PProjection(target, path) => {
      let captured = []
      let capture = if self.list_projection_origin(target) is Some(_) {
        Some(captured)
      } else {
        None
      }
      match self.resolve_projection(target, path, capture~) {
        ProjectionTerms(pid) => {
          let picked = match
            self.select_plan_embed_term_choices(
              pid,
              plan_encoded_key([key, "p"]),
              depth + 1,
            ) {
            Err(v) => return Err(v)
            Ok(id) => id
          }
          if picked == cur {
            Ok(cur)
          } else {
            self.list_wrap_origin_projection(target, picked, captured)
          }
        }
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) => {
              let picked = match
                self.select_plan_embed_term_choices(
                  pid,
                  plan_encoded_key([key, "ps"]),
                  depth + 1,
                ) {
                Err(v) => return Err(v)
                Ok(id) => id
              }
              if picked == cur {
                Ok(cur)
              } else {
                self.list_wrap_origin_projection(target, picked, captured)
              }
            }
            ProjectionPending =>
              Err(bottom_err(Incomplete, "incomplete host projection head"))
            ProjectionFailed(v) => Err(v)
            ProjectionAbsent =>
              Err(bottom_err(UndefinedRef, "projected field not found"))
            ProjectionUnsupported | ProjectionSlot(_, _) => Ok(term)
          }
        ProjectionPending =>
          Err(bottom_err(Incomplete, "incomplete host projection head"))
        ProjectionFailed(v) => Err(v)
        ProjectionAbsent =>
          Err(bottom_err(UndefinedRef, "projected field not found"))
        ProjectionUnsupported => Ok(term)
      }
    }
    PCloseArg(_) =>
      match self.demand_close_term(cur) {
        DemandCloseReady(pid) =>
          if pid == cur {
            Ok(term)
          } else {
            self.select_plan_embed_term_choices(
              pid,
              plan_encoded_key([key, "ac"]),
              depth + 1,
            )
          }
        DemandCloseWaiting =>
          Err(bottom_err(Incomplete, "incomplete close head"))
        DemandCloseFailed(v) => Err(v)
      }
    _ => Ok(term)
  }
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
  let planned_op = match
    self.list_binding_operand_plan(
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
  let mut planned_root : Int32? = match planned_op {
    Some(op) => Some(op.term)
    None => None
  }
  let mut path_start : Int32 = 0
  if planned_root is None && !desc.path.is_empty() {
    match embed_desc_recipe_at(desc, 0) {
      Some(recipe) =>
        match
          plan_operand_boundary_error(
            recipe.boundary,
            recipe.demand,
            recipe.span,
          ) {
          Some(err) =>
            if self.plan_pending {
              return Ok(PlanEmbedResPending)
            } else {
              return Ok(PlanEmbedResFailed(err))
            }
          None => ()
        }
      None => ()
    }
    match desc.path[0] {
      PlanEmbedPathField(key) =>
        match
          self.make_host_slot_ref(
            scope,
            desc.expr,
            HostSlotField(key),
            Some(desc.expr.span()),
          ) {
          Err(v) => return Err(v)
          Ok(Some(slot_ref)) =>
            match self.alloc_plan(PHostSlot(slot_ref)) {
              Err(v) => return Err(v)
              Ok(root_pid) => {
                planned_root = Some(root_pid)
                path_start = 1
              }
            }
          Ok(None) => ()
        }
      PlanEmbedPathDynamic(key_expr, env_steps, env_depth) => {
        let kscope = match
          self.resolve_plan_env_scope(view, base_scope, env_steps, env_depth) {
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
        match
          self.make_host_slot_ref(
            scope,
            desc.expr,
            HostSlotDynamicKey(kpid),
            Some(key_expr.span()),
          ) {
          Err(v) => return Err(v)
          Ok(Some(slot_ref)) =>
            match self.alloc_plan(PHostSlot(slot_ref)) {
              Err(v) => return Err(v)
              Ok(root_pid) => {
                planned_root = Some(root_pid)
                path_start = 1
              }
            }
          Ok(None) => ()
        }
      }
      _ => ()
    }
  }
  match planned_root {
    None => self.eval_embed_descriptor_fallback_value(view, base_scope, desc)
    Some(pid) => {
      let origin = self.list_projection_origin(pid)
      let captured = []
      let capture = if origin is Some(_) && desc.closes.is_empty() {
        Some(captured)
      } else {
        None
      }
      let mut cur = pid
      match self.resolve_constraint_head(cur) {
        ConstraintHeadWaiting => return Ok(PlanEmbedResPending)
        ConstraintHeadFailed(v) =>
          return if plan_embed_value_is_resource_error(v) {
            Err(v)
          } else {
            Ok(PlanEmbedResFailed(v))
          }
        ConstraintHeadReady(pid2) => cur = pid2
      }
      for path_idx in path_start..<desc.path.length() {
        let seg = desc.path[path_idx]
        match embed_desc_recipe_at(desc, path_idx) {
          Some(recipe) =>
            match
              self.admit_planned_operand(
                { term: cur, boundary: recipe.boundary, span: recipe.span, },
                recipe.demand,
              ) {
              OperandReady(pid) => cur = pid
              OperandWaiting => return Ok(PlanEmbedResPending)
              OperandFailed(v) =>
                return if plan_embed_value_is_resource_error(v) {
                  Err(v)
                } else {
                  Ok(PlanEmbedResFailed(v))
                }
            }
          None => ()
        }
        match self.resolve_constraint_head(cur) {
          ConstraintHeadWaiting => return Ok(PlanEmbedResPending)
          ConstraintHeadFailed(v) =>
            return if plan_embed_value_is_resource_error(v) {
              Err(v)
            } else {
              Ok(PlanEmbedResFailed(v))
            }
          ConstraintHeadReady(pid2) => cur = pid2
        }
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        if seg is PlanEmbedPathListElem(pos) {
          match
            self.resolve_effective_list(
              cur,
              demand=EffectiveListDemandProjectionTarget,
            ) {
            EffectiveListReady(shape) => {
              if pos < 0 || pos >= shape.positions.length() {
                return Ok(
                  PlanEmbedResFailed(
                    bottom_err(InvalidOp, "list index out of bounds"),
                  ),
                )
              }
              if capture is Some(xs) {
                xs.push(pos.to_string())
              }
              cur = shape.positions[pos]
              continue
            }
            EffectiveListChoice(_) | EffectiveListEquivalent(_) =>
              return Ok(PlanEmbedResUnsupported)
            EffectiveListNeedChoice(v) =>
              if plan_embed_value_is_resource_error(v) {
                return Err(v)
              } else {
                return Ok(PlanEmbedResFailed(v))
              }
            EffectiveListFailed(v) =>
              if plan_embed_value_is_resource_error(v) {
                return Err(v)
              } else {
                return Ok(PlanEmbedResFailed(v))
              }
            EffectiveListWaiting => return Ok(PlanEmbedResPending)
            EffectiveListNotList => return Ok(PlanEmbedResUnsupported)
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
        let res = self.resolve_projection(cur, [pseg], capture~)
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
      match self.resolve_constraint_head(cur) {
        ConstraintHeadWaiting => return Ok(PlanEmbedResPending)
        ConstraintHeadFailed(v) =>
          return if plan_embed_value_is_resource_error(v) {
            Err(v)
          } else {
            Ok(PlanEmbedResFailed(v))
          }
        ConstraintHeadReady(pid2) => cur = pid2
      }
      if capture is Some(_) && !captured.is_empty() {
        cur = match self.list_wrap_origin_projection(pid, cur, captured) {
          Err(v) => return Err(v)
          Ok(id) => id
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
  match self.resolve_constraint_head(term) {
    ConstraintHeadWaiting => return Ok(PlanEmbedAnalyzePending)
    ConstraintHeadFailed(v) =>
      return if plan_embed_value_is_resource_error(v) {
        Err(v)
      } else {
        Ok(PlanEmbedAnalyzeFailed(v))
      }
    ConstraintHeadReady(pid) =>
      if pid != term {
        return self.analyze_plan_embed_term(
          pid, fallback_pkg, visited, out, patterns,
        )
      }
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
    PHostSlot(_) => Ok(PlanEmbedAnalyzePending)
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
    | PListSlice(_, _, _)
    | PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_) => Ok(PlanEmbedAnalyzeNonStruct)
    PChoice(_, _) | PListAndOr(_, _) => Ok(PlanEmbedAnalyzeUnsupported)
    PCloseArg(_) =>
      match self.demand_close_term(t) {
        DemandCloseReady(pid) =>
          self.analyze_plan_embed_term(
            pid, fallback_pkg, visited, out, patterns,
          )
        DemandCloseWaiting => Ok(PlanEmbedAnalyzePending)
        DemandCloseFailed(v) =>
          if plan_embed_value_is_resource_error(v) {
            Err(v)
          } else {
            Ok(PlanEmbedAnalyzeFailed(v))
          }
      }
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
) -> Result[EmbedExpansion, Value] {
  match value {
    Bottom(errs) =>
      if has_resource_limit_error(errs) {
        Err(Bottom(errs))
      } else {
        for e in errs {
          act.out_errors.push(e)
        }
        Ok(EmbedExpanded(true, ContributionNoContribution))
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
      let shape = match value {
        Top => ContributionNoContribution
        List(_) => ContributionTransparentList
        _ => ContributionScalarContribution
      }
      Ok(EmbedExpanded(true, shape))
    }
  }
}

///|
fn Evaluator::expand_plan_source_active_descriptor(
  self : Evaluator,
  act : PlanEmbedActiveState,
  desc : PlanEmbedSourceDesc,
) -> Result[EmbedExpansion, Value] {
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
      let list_like = match self.plan_is_list_like(term) {
        Err(v) => return Err(v)
        Ok(flag) => flag
      }
      if list_like {
        act.out_embed_lists.push({
          desc,
          selection_identity: self.host_selection_identity(),
          yield_owner_id: act.owner_yield_id,
          yield_group_id: act.yield_group_id,
          parent_yield: match act.parent_yield {
            Some(s) => s
            None => ""
          },
        })
        return Ok(EmbedExpanded(true, ContributionTransparentList))
      }
      let term = match
        self.select_plan_embed_term_choices(
          term,
          plan_embed_choice_key(desc),
          0,
        ) {
        Err(v) => return Err(v)
        Ok(pid) => pid
      }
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
          Ok(EmbedExpanded(true, ContributionExplicitStruct))
        }
        Ok(PlanEmbedAnalyzeNonStruct) =>
          match
            self.resolve_effective_list(term, demand=EffectiveListDemandEmbed) {
            EffectiveListReady(_)
            | EffectiveListChoice(_)
            | EffectiveListEquivalent(_) => {
              act.out_embed_lists.push({
                desc,
                selection_identity: self.host_selection_identity(),
                yield_owner_id: act.owner_yield_id,
                yield_group_id: act.yield_group_id,
                parent_yield: match act.parent_yield {
                  Some(s) => s
                  None => ""
                },
              })
              Ok(EmbedExpanded(true, ContributionTransparentList))
            }
            EffectiveListNeedChoice(v) =>
              if plan_embed_value_is_resource_error(v) {
                Err(v)
              } else {
                self.emit_plan_source_active_value_result(
                  act,
                  v,
                  FieldValueDerived,
                  desc.owner_pkg,
                  desc.under_closed,
                  desc.source_key,
                )
              }
            EffectiveListWaiting => {
              act.closed.pending = true
              Ok(EmbedWaiting)
            }
            EffectiveListFailed(v) =>
              if plan_embed_value_is_resource_error(v) {
                Err(v)
              } else {
                self.emit_plan_source_active_value_result(
                  act,
                  v,
                  FieldValueDerived,
                  desc.owner_pkg,
                  desc.under_closed,
                  desc.source_key,
                )
              }
            EffectiveListNotList =>
              match self.materialize_plan_outcome(term) {
                PlanPending => {
                  act.closed.pending = true
                  Ok(EmbedWaiting)
                }
                PlanReady(v, _) =>
                  if v is Bottom(_) {
                    self.emit_plan_source_active_value_result(
                      act,
                      v,
                      FieldValueDerived,
                      desc.owner_pkg,
                      desc.under_closed,
                      desc.source_key,
                    )
                  } else {
                    self.emit_plan_source_active_value_result(
                      act,
                      v,
                      desc.fallback_origin,
                      desc.owner_pkg,
                      desc.under_closed,
                      desc.source_key,
                    )
                  }
              }
          }
        Ok(PlanEmbedAnalyzePending) => {
          act.closed.pending = true
          Ok(EmbedWaiting)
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
              Err(
                bottom_err(Incomplete, "embed contribution requires resolution"),
              )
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
      Ok(EmbedWaiting)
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
          Err(bottom_err(Incomplete, "embed contribution requires resolution"))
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
) -> Result[EmbedExpansion, Value] {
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
) -> Result[EmbedExpansion, Value] {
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
      // Do not turn the incoming structure's complete projection into new
      // fixed declarations. The source streams the original label events once,
      // separately from the fields below, even for an empty reserved shape.
      let saved_registration = sv.iteration_order.registration
      if saved_registration is Some(trace) {
        for ev in trace.events {
          act.out_value_contribs.registration.push(ev)
        }
        if trace.has_deferred {
          act.out_value_contribs.has_deferred = true
        }
      }
      for fi, f in sv.iteration_fields().collect() {
        if saved_registration is None {
          act.out_value_contribs.registration.push(FrozenLabel(f.kind, f.name))
        }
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
        act.out_value_contribs.fields.push({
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
      Ok(EmbedExpanded(true, ContributionExplicitStruct))
    }
    _ => {
      act.out_embed_values.push(value)
      let shape = match value {
        Top => ContributionNoContribution
        List(_) => ContributionTransparentList
        _ => ContributionScalarContribution
      }
      Ok(EmbedExpanded(true, shape))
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
) -> Result[EmbedExpansion, Value] {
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
          match
            self.expand_plan_value_struct_into_view(
              vs.view,
              value,
              FieldValueDerived,
              owner_pkg_id,
              path_prefix,
              EmbeddedContribution,
            ) {
            Err(v) => Err(v)
            Ok(flag) => Ok(EmbedExpanded(flag, ContributionExplicitStruct))
          }
        _ => Ok(EmbedNoContribution)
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
) -> Result[EmbedExpansion, Value] {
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
        Ok(PlanEmbedChoiceExpanded(exp)) => return Ok(exp)
        Ok(PlanEmbedChoicePending) =>
          match sink {
            PlanEmbedActive(act) => {
              act.closed.pending = true
              return Ok(EmbedWaiting)
            }
            PlanEmbedView(vs) => {
              vs.view.pending = true
              return Ok(EmbedWaiting)
            }
          }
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
      let left_exp = match
        self.expand_plan_source_embed_value(
          sink,
          parent_scope,
          l,
          owner_pkg_id,
          plan_encoded_key([path_prefix, "L"]),
          parent_mode,
        ) {
        Err(v) => return Err(v)
        Ok(exp) => exp
      }
      let right_exp = match
        self.expand_plan_source_embed_value(
          sink,
          parent_scope,
          r,
          owner_pkg_id,
          plan_encoded_key([path_prefix, "R"]),
          parent_mode,
        ) {
        Err(v) => return Err(v)
        Ok(exp) => exp
      }
      Ok(combine_embed_expansion(left_exp, right_exp))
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
        PlanEmbedView(_) => Ok(EmbedNoContribution)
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
                plan_prelude_call(parent_scope, callee, "close") {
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
/// Shape-only callers use plan_callee_is_*; every scope-aware call admission
/// uses this shared check so an absolute builtin reaches the same plan as
/// an ordinary unshadowed builtin, even when the ordinary name is bound.
fn plan_prelude_call(
  scope : Scope,
  callee : @syntax.Expr,
  name : String,
) -> Bool {
  match unwrap_plan_parens(callee) {
    Ident(spelling, Regular, _) =>
      absolute_builtin_function(spelling) == Some(name) ||
      (spelling == name && !is_bound_in_scope(scope, name, Regular))
    _ => false
  }
}

///|
fn plan_callee_is_close(callee : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(callee) {
    Ident("close" | "__close", Regular, _) => true
    _ => false
  }
}

///|
fn plan_callee_is_and(callee : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(callee) {
    Ident("and" | "__and", Regular, _) => true
    _ => false
  }
}

///|
fn plan_callee_is_or(callee : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(callee) {
    Ident("or" | "__or", Regular, _) => true
    _ => false
  }
}

///|
priv enum PlanListOpResult {
  PlanListOpReady(Int32)
  PlanListOpEmptyOr
  PlanListOpWaiting
  PlanListOpNotList
  PlanListOpFailed(Value)
}

///|
fn Evaluator::plan_and_or_positions(
  self : Evaluator,
  is_and : Bool,
  positions : Array[Int32],
) -> Result[PlanListOpResult, Value] {
  if is_and {
    if positions.is_empty() {
      match self.alloc_plan(PTop) {
        Err(v) => Err(v)
        Ok(id) => Ok(PlanListOpReady(id))
      }
    } else {
      match self.normalize_meet(positions) {
        Err(v) => Err(v)
        Ok(id) => Ok(PlanListOpReady(id))
      }
    }
  } else if positions.is_empty() {
    Ok(PlanListOpEmptyOr)
  } else if positions.length() == 1 {
    Ok(PlanListOpReady(positions[0]))
  } else {
    let arms : Array[PlanChoiceArm] = []
    for id in positions {
      arms.push({ plan: id, is_default: false, })
    }
    match self.alloc_plan(PChoice(arms, false)) {
      Err(v) => Err(v)
      Ok(id) => Ok(PlanListOpReady(id))
    }
  }
}

///|
fn Evaluator::plan_and_or_list_term(
  self : Evaluator,
  is_and : Bool,
  term : Int32,
) -> PlanListOpResult {
  match
    self.resolve_effective_list(term, demand=EffectiveListDemandConstraint) {
    EffectiveListReady(shape) =>
      match self.plan_and_or_positions(is_and, shape.positions) {
        Err(v) => PlanListOpFailed(v)
        Ok(res) => res
      }
    EffectiveListChoice(choice_pid) | EffectiveListEquivalent(choice_pid) =>
      match
        self.map_choice_tree_plans(
          choice_pid,
          fn(arm) {
            match self.plan_and_or_list_term(is_and, arm) {
              PlanListOpReady(id) => ChoiceMapLeafReady(id)
              PlanListOpEmptyOr =>
                ChoiceMapLeafFailed(
                  Bottom([
                    CueError::new(ValueConflict, "empty list in call to or"),
                  ]),
                )
              PlanListOpWaiting => ChoiceMapLeafWaiting
              PlanListOpFailed(v) => ChoiceMapLeafFailed(v)
              PlanListOpNotList =>
                ChoiceMapLeafFailed(
                  Bottom([
                    CueError::new(InvalidArg, "and() expects a list argument"),
                  ]),
                )
            }
          },
          0,
        ) {
        ChoiceMapWaiting => PlanListOpWaiting
        ChoiceMapFailed(v) => PlanListOpFailed(v)
        ChoiceMapReady(id) => PlanListOpReady(id)
      }
    EffectiveListNeedChoice(v) => PlanListOpFailed(v)
    EffectiveListWaiting => PlanListOpWaiting
    EffectiveListFailed(v) => PlanListOpFailed(v)
    EffectiveListNotList => PlanListOpNotList
  }
}

///|
fn Evaluator::plan_builtin_and_or(
  self : Evaluator,
  scope : Scope,
  is_and : Bool,
  arg : @syntax.Expr,
  visited : Array[(Int32, String)],
  cache : Map[String, Int32],
) -> Result[Int32?, Value] {
  let arg_pid = match
    self.plan_operand_with_boundary(scope, arg, visited, cache) {
    Err(v) => return Err(v)
    Ok(None) => return Ok(None)
    Ok(Some(op)) =>
      match self.admit_planned_operand(op, OperandBuiltinListArgument) {
        OperandReady(id) => id
        OperandWaiting => {
          self.plan_pending = true
          return Ok(None)
        }
        OperandFailed(v) =>
          return match self.plan_operand_failure(v) {
            Err(v) => Err(v)
            Ok(pid) => Ok(Some(pid))
          }
      }
  }
  match self.plan_and_or_list_term(is_and, arg_pid) {
    PlanListOpReady(id) => Ok(Some(id))
    PlanListOpEmptyOr | PlanListOpNotList => Ok(None)
    PlanListOpWaiting =>
      match self.alloc_plan(PListAndOr(is_and, arg_pid)) {
        Err(v) => Err(v)
        Ok(id) => Ok(Some(id))
      }
    PlanListOpFailed(v) => Err(v)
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
) -> Result[EmbedExpansion, Value] {
  let mut result : EmbedExpansion = EmbedNoContribution
  for j, entry in fg.entries {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let entry_path = plan_encoded_key([path_prefix, "fe", j.to_string()])
    let one = match entry.payload {
      FieldExpr(expr) =>
        self.expand_plan_source_embed_expr(
          PlanEmbedActive(act),
          entry.scope,
          expr,
          owner_pkg_id,
          under_closed,
          entry_path,
          parent_mode=PlanParentFieldOwner(field_key),
        )
      FieldValue(value, origin, owner_pkg) =>
        if plan_value_is_struct(value) {
          self.expand_plan_source_active_value_embed(
            act, field_key, value, origin, owner_pkg, under_closed, entry_path,
          )
        } else {
          act.out_embed_values.push(value)
          Ok(EmbedExpanded(true, embed_value_contribution_shape(value)))
        }
    }
    match one {
      Err(v) => return Err(v)
      Ok(exp) => result = combine_embed_expansion(result, exp)
    }
  }
  Ok(result)
}

///|
fn Evaluator::expand_plan_source_active_fallback(
  self : Evaluator,
  act : PlanEmbedActiveState,
  scope : Scope,
  expr : @syntax.Expr,
) -> Result[EmbedExpansion, Value] {
  let prev_pending = self.plan_pending
  self.plan_pending = false
  let v = self.eval_expr_in_scope(scope, expr)
  let hit_pending = self.plan_pending
  self.plan_pending = prev_pending
  if hit_pending {
    act.closed.pending = true
    return Ok(EmbedWaiting)
  }
  match v {
    Bottom(errs) =>
      if has_resource_limit_error(errs) {
        Err(Bottom(errs))
      } else {
        for e in errs {
          act.out_errors.push(e)
        }
        Ok(EmbedExpanded(true, ContributionNoContribution))
      }
    _ => {
      let fb_key = plan_encoded_key([
        act.spec.key,
        "fallback",
        (act.out_embed_values.length() + act.out_value_contribs.fields.length()).to_string(),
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
) -> Result[EmbedExpansion, Value] {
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
      Ok(EmbedWaiting)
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
        Ok(EmbedExpanded(true, ContributionNoContribution))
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
) -> Result[EmbedExpansion, Value] {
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
          return Ok(EmbedExpanded(true, ContributionNoContribution))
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
              None => Ok(EmbedExpanded(true, ContributionNoContribution))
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
          return Ok(EmbedExpanded(true, ContributionNoContribution))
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
            return Ok(EmbedExpanded(true, ContributionNoContribution))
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
        None => return Ok(EmbedExpanded(true, ContributionNoContribution))
      }
    }
    cur = sc.parent
  }
  self.expand_plan_source_active_fallback(act, scope, original_expr)
}

///|
fn plan_merge_view_shape(
  view : PlanSourceView,
  participant : Int32,
  shape : ContributionShape,
) -> Unit {
  if participant >= 0 && participant < view.participant_shapes.length() {
    view.participant_shapes[participant] = combine_contribution_shape(
      view.participant_shapes[participant],
      shape,
    )
  }
}

///|
fn plan_merge_view_list_term(
  view : PlanSourceView,
  participant : Int32,
  term : Int32,
) -> Unit {
  if participant >= 0 && participant < view.participant_list_terms.length() {
    let terms = view.participant_list_terms[participant]
    if !terms.contains(term) {
      terms.push(term)
    }
  }
}

///|
fn plan_direct_list_expr_candidate(expr : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(expr) {
    Slice(_, _, _, _) | List(_, _, _, _) => true
    Call(callee, args, _) =>
      args.length() == 1 &&
      (plan_callee_is_and(callee) || plan_callee_is_or(callee))
    _ => false
  }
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
) -> Result[EmbedExpansion, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let source_link = match list_source_occurrence(pscope) {
    Some(l) => Some(l)
    None =>
      match sink {
        PlanEmbedActive(act) => list_source_occurrence(act.spec.scope)
        _ => None
      }
  }
  let pscope = self.list_explicit_scope(pscope, source_link)
  let expr_span = expr.span()
  if plan_direct_list_expr_candidate(expr) {
    match
      self.plan_operand_for_demand(pscope, expr, [], Map([]), OperandEmbed) {
      Err(v) => return Err(v)
      Ok(Some(list_pid)) => {
        let list_ok = match self.plan_is_list_like(list_pid) {
          Err(v) =>
            if plan_embed_value_is_resource_error(v) {
              return Err(v)
            } else {
              false
            }
          Ok(flag) => flag
        }
        if list_ok {
          match sink {
            PlanEmbedView(vs) => {
              plan_merge_view_list_term(vs.view, vs.participant, list_pid)
              return Ok(EmbedExpanded(false, ContributionTransparentList))
            }
            PlanEmbedActive(act) => {
              let desc = match
                self.build_plan_embed_descriptor(
                  act.view,
                  act.spec.scope,
                  pscope,
                  expr,
                  act.steps_prefix,
                  0,
                  owner_pkg_id,
                  under_closed,
                  true,
                  plan_encoded_key([act.spec.key, path_prefix, "dl"]),
                  act.spec.key,
                  path_prefix,
                  None,
                  FieldValueDerived,
                  false,
                ) {
                Err(v) => return Err(v)
                Ok(d) => d
              }
              act.out_embed_lists.push({
                desc,
                selection_identity: self.host_selection_identity(),
                yield_owner_id: act.owner_yield_id,
                yield_group_id: act.yield_group_id,
                parent_yield: match act.parent_yield {
                  Some(s) => s
                  None => ""
                },
              })
              return Ok(EmbedExpanded(true, ContributionTransparentList))
            }
          }
        }
      }
      Ok(None) => ()
    }
  }
  match plan_embed_expr_shape(expr) {
    PlanShapeOther =>
      match
        self.try_expand_embed_choice_source(
          sink, pscope, expr, owner_pkg_id, under_closed, path_prefix, parent_mode,
        ) {
        Err(v) => return Err(v)
        Ok(PlanEmbedChoiceExpanded(exp)) => return Ok(exp)
        Ok(PlanEmbedChoicePending) =>
          match sink {
            PlanEmbedActive(act) => {
              act.closed.pending = true
              return Ok(EmbedWaiting)
            }
            PlanEmbedView(vs) => {
              vs.view.pending = true
              return Ok(EmbedWaiting)
            }
          }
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
      let left_exp = match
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
        Ok(exp) => exp
      }
      let right_exp = match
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
        Ok(exp) => exp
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
      Ok(combine_embed_expansion(left_exp, right_exp))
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
          let mut saw_any = false
          let mut child_exp : EmbedExpansion = EmbedNoContribution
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
                  Ok(exp) => {
                    saw_any = true
                    child_exp = combine_embed_expansion(child_exp, exp)
                    if embed_expansion_flag(exp) {
                      child_closed = true
                    }
                  }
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
                    Ok(exp) => {
                      saw_any = true
                      child_exp = combine_embed_expansion(child_exp, exp)
                      if embed_expansion_flag(exp) {
                        child_closed = true
                      }
                    }
                  }
                } else {
                  saw_any = true
                  match sink {
                    PlanEmbedActive(act) => act.out_embed_values.push(value)
                    PlanEmbedView(_) => ()
                  }
                }
            }
          }
          match child_exp {
            EmbedWaiting => return Ok(EmbedWaiting)
            EmbedNeedChoice => return Ok(EmbedNeedChoice)
            EmbedFailed(v) => return Ok(EmbedFailed(v))
            _ => ()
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
          let def_shape = if saw_any {
            ContributionExplicitStruct
          } else {
            ContributionNoContribution
          }
          Ok(EmbedExpanded(true, def_shape))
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
              Ok(EmbedExpanded(true, ContributionNoContribution))
            }
            PlanEmbedView(_) => Ok(EmbedNoContribution)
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
                plan_prelude_call(pscope, callee, "close") {
                self.expand_plan_source_active_close(
                  act,
                  pscope,
                  args[0],
                  owner_pkg_id,
                  under_closed,
                  plan_encoded_key([path_prefix, "closecall"]),
                  parent_mode,
                )
              } else if args.length() == 1 &&
                (
                  plan_prelude_call(pscope, callee, "and") ||
                  plan_prelude_call(pscope, callee, "or")
                ) {
                self.expand_plan_source_active_selector(
                  act, pscope, expr, owner_pkg_id, under_closed, path_prefix,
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
                plan_prelude_call(pscope, callee, "close") {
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
                Ok(exp) =>
                  match exp {
                    EmbedExpanded(_, shape) => Ok(EmbedExpanded(true, shape))
                    EmbedNoContribution =>
                      Ok(EmbedExpanded(true, ContributionNoContribution))
                    other => Ok(other)
                  }
              }
            None => {
              // A projection contributes the same constraints whether written
              // directly inside a literal or emitted by a comprehension.
              vs.view.arc_cursor.push(StaticEmbed(path_prefix))
              vs.view.sources.push({
                key: path_prefix,
                participant: vs.participant,
                boundary: vs.boundary,
                owner_pkg: owner_pkg_id,
                under_closed,
                scope: pscope,
                kind: PlanSourceProjection(expr),
              })
              Ok(EmbedNoContribution)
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
) -> Result[EmbedExpansion, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match sink {
    PlanEmbedActive(act) => {
      let parent = match parent_scope {
        Some(sc) => sc
        None => return Err(bottom_err(InvalidOp, "missing active parent scope"))
      }
      match
        self.eval_plan_source_active_body(
          act,
          parent,
          decls,
          plan_encoded_key([path_prefix, "body"]),
          owner_pkg_id,
          under_closed,
          parent_mode,
          false,
        ) {
        Err(v) => Err(v)
        Ok((flag, shape)) => Ok(EmbedExpanded(flag, shape))
      }
    }
    PlanEmbedView(vs) => {
      let view = vs.view
      let participant = vs.participant
      let facts = collect_struct_boundary_facts(decls, StructExpression)
      let boundary_id = view.struct_boundaries.length()
      view.struct_boundaries.push({
        facts,
        participant,
        parent: vs.boundary,
        produced: ContributionNoContribution,
      })
      let child_sink = PlanEmbedView({
        view,
        participant,
        boundary: boundary_id,
      })
      if plan_struct_decls_have_ellipsis(decls) {
        view.current_allow_ellipsis = true
        if participant >= 0 &&
          participant < view.participant_has_ellipsis.length() {
          view.participant_has_ellipsis[participant] = true
        }
      }
      let pscope = self.new_scope(parent_scope)
      pscope.owner_pkg_id = owner_pkg_id
      view.plan_scope_ids.set(pscope.id, true)
      view.scope_pkgs.set(pscope.id, owner_pkg_id)
      if under_closed {
        pscope.close_field_values = true
      }
      let scoped : Array[ScopedDecl] = []
      let cursor : Ref[Int32] = { val: 0, }
      let view_ctx_key = plan_encoded_key([path_prefix, "viewstruct"])
      let view_ctx = build_body_binding_context(decls, view_ctx_key, false)
      let view_base_scope = match parent_scope {
        Some(sc) => sc
        None => pscope
      }
      let view_analysis : BodyBindingAnalysis = {
        current: view_ctx,
        parent_scope: view_base_scope,
        dep_cache: Map([]),
        dep_visiting: Map([]),
        presence_cache: Map([]),
        presence_visiting: Map([]),
        evidence_scope: None,
        evidence_cache: Map([]),
        evidence_visiting: Map([]),
      }
      let view_decisions = match
        self.compute_body_field_decisions(
          view_analysis, view_ctx, view_base_scope, decls,
        ) {
        Err(v) => return Err(v)
        Ok(d) => d
      }
      register_decls_scoped(
        ev=Some(self),
        grounding=true,
        pscope,
        pscope,
        decls,
        scoped,
        true,
        cursor,
      )
      for di, decl in decls {
        match decl {
          Field(labels, value, attrs, span) =>
            if !labels.is_empty() {
              let (first, _rhs) = desugar_chained_field(
                labels, value, attrs, span,
              )
              match view_decisions.get(di) {
                Some(dec) =>
                  if body_field_decision_is_promoted(dec) {
                    let found : (String, @syntax.IdentKind)? = match
                      first.label {
                      Ident(name, kind, _) => Some((name, kind))
                      StringLit(name, _) => Some((name, Regular))
                      _ => None
                    }
                    match found {
                      Some(pair) =>
                        match find_field_group(pscope, pair.1, pair.0) {
                          Some(group) =>
                            group.constraint = merge_field_constraint(
                              group.constraint,
                              dec.effective_constraint,
                            )
                          None => ()
                        }
                      None => ()
                    }
                  }
                None => ()
              }
            }
          _ => ()
        }
      }
      pscope.body_binding_context = Some(view_ctx)
      while pscope.embeds.length() > 0 {
        ignore(pscope.embeds.pop())
      }
      let decl_infos : Map[String, Array[(Int32, @syntax.FieldConstraint)]] = Map([],
      )
      for di, decl in decls {
        match decl {
          Field(labels, value, attrs, span) =>
            if !labels.is_empty() {
              let (first, _rhs) = desugar_chained_field(
                labels, value, attrs, span,
              )
              let pair_opt : (String, @syntax.FieldConstraint)? = match
                first.label {
                Ident(name, kind, _) =>
                  Some(
                    (plan_ident_kind_tag(kind) + ":" + name, first.constraint),
                  )
                StringLit(name, _) => Some(("R:" + name, first.constraint))
                _ => None
              }
              match pair_opt {
                Some(pair) => {
                  let key = pair.0
                  let arr = match decl_infos.get(key) {
                    Some(a) => a
                    None => {
                      let a : Array[(Int32, @syntax.FieldConstraint)] = []
                      decl_infos.set(key, a)
                      a
                    }
                  }
                  arr.push((di, pair.1))
                }
                None => ()
              }
            }
          _ => ()
        }
      }
      for fi in 0..<pscope.fields.length() {
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let fg = pscope.fields[fi]
        if list_explicit_slot_error(pscope, fg) is Some(e) {
          return Err(Bottom([e]))
        }
        let field_key = FieldKey::new(fg.kind, fg.name, owner_pkg_id)
        let infos : Array[(Int32, @syntax.FieldConstraint)] = match
          decl_infos.get(plan_ident_kind_tag(fg.kind) + ":" + fg.name) {
          Some(a) => a
          None => []
        }
        let key_text = field_key_cache_key(field_key)
        match view.slot_index.get(key_text) {
          Some(found) => {
            let shared = view.slot_groups[found]
            shared.constraint = merge_field_constraint(
              shared.constraint,
              fg.constraint,
            )
            let start = shared.entries.length()
            for entry in fg.entries {
              shared.entries.push(entry)
            }
            shared.state = Unstarted
            pscope.fields[fi] = shared
            for j in 0..<fg.entries.length() {
              let info = if j < infos.length() {
                infos[j]
              } else {
                (-1, fg.constraint)
              }
              let di = info.0
              let declared = info.1
              let eff = if di >= 0 {
                match view_decisions.get(di) {
                  Some(d) => d.effective_constraint
                  None => declared
                }
              } else {
                declared
              }
              slot_evidence_record(
                view,
                found,
                start + j,
                field_key,
                path_prefix,
                path_prefix + "/d" + di.to_string(),
                StaticDeclaration,
                declared,
                eff,
                false,
                false,
              )
            }
          }
          None => {
            let si = view.slot_groups.length()
            view.slot_index.set(key_text, si)
            view.slot_groups.push(fg)
            view.slot_owner_scopes.push(pscope)
            slot_evidence_ensure(view, si)
            for j in 0..<fg.entries.length() {
              let info = if j < infos.length() {
                infos[j]
              } else {
                (-1, fg.constraint)
              }
              let di = info.0
              let declared = info.1
              let eff = if di >= 0 {
                match view_decisions.get(di) {
                  Some(d) => d.effective_constraint
                  None => declared
                }
              } else {
                declared
              }
              slot_evidence_record(
                view,
                si,
                j,
                field_key,
                path_prefix,
                path_prefix + "/d" + di.to_string(),
                StaticDeclaration,
                declared,
                eff,
                false,
                false,
              )
            }
          }
        }
      }
      let mut closed_any = false
      let mut produced : ContributionShape = ContributionNoContribution
      for di, decl in decls {
        match decl {
          Field(labels, value, attrs, span) =>
            if !labels.is_empty() {
              let (first, rhs) = desugar_chained_field(
                labels, value, attrs, span,
              )
              let key = path_prefix + "/d" + di.to_string()
              let eff_constraint : @syntax.FieldConstraint = match
                view_decisions.get(di) {
                Some(d) => d.effective_constraint
                None => first.constraint
              }
              match first.label {
                DynamicExpr(_, _) | DynamicInterp(_, _) => {
                  view.arc_cursor.push(DynamicArc(key))
                  view.sources.push({
                    key,
                    participant,
                    boundary: boundary_id,
                    owner_pkg: owner_pkg_id,
                    under_closed,
                    scope: pscope,
                    kind: PlanSourceDynamic(
                      {
                        alias_name: first.alias_name,
                        label: first.label,
                        constraint: eff_constraint,
                        span: first.span,
                      },
                      eff_constraint,
                      rhs,
                      span,
                    ),
                  })
                }
                Pattern(alias_opt, key_expr, _) =>
                  view.sources.push({
                    key,
                    participant,
                    boundary: boundary_id,
                    owner_pkg: owner_pkg_id,
                    under_closed,
                    scope: pscope,
                    kind: PlanSourcePattern(alias_opt, key_expr, rhs, span),
                  })
                Ident(name, kind, _) =>
                  view.arc_cursor.push(FixedArc(kind, name))
                StringLit(name, _) =>
                  view.arc_cursor.push(FixedArc(Regular, name))
              }
            }
          Comprehension(clauses, body, span) => {
            for name in comp_direct_field_labels(body) {
              view.arc_cursor.push(FixedArc(name.0, name.1))
            }
            view.arc_cursor.push(YieldArcs(path_prefix + "/d" + di.to_string()))
            view.sources.push({
              key: path_prefix + "/d" + di.to_string(),
              participant,
              boundary: boundary_id,
              owner_pkg: owner_pkg_id,
              under_closed,
              scope: pscope,
              kind: PlanSourceComp(clauses, body, span),
            })
          }
          Embed(expr, _, _) =>
            match
              self.expand_plan_source_embed_expr(
                child_sink,
                pscope,
                expr,
                owner_pkg_id,
                under_closed,
                path_prefix + "/e" + di.to_string(),
              ) {
              Err(v) => return Err(v)
              Ok(exp) =>
                match exp {
                  EmbedExpanded(flag, _) => {
                    produced = merge_embed_expansion(produced, exp)
                    if flag {
                      closed_any = true
                    }
                  }
                  EmbedNoContribution => ()
                  EmbedWaiting | EmbedNeedChoice => {
                    view.pending = true
                    closed_any = true
                  }
                  EmbedFailed(v) => return Err(v)
                }
            }
          _ => ()
        }
      }
      view.struct_boundaries[boundary_id].produced = produced
      Ok(EmbedExpanded(closed_any, ContributionNoContribution))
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

///|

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
) -> Result[(Bool, ContributionShape), Value] {
  let view = st.view
  let self_allowed = st.self_allowed
  let static_fields : Array[PlanBodyField] = []
  let lets : Array[(String, @syntax.Expr)] = []
  let direct_fields : Array[String] = []
  let boundary_role = if is_comprehension_body {
    ComprehensionYield
  } else {
    StructExpression
  }
  let boundary_facts = collect_struct_boundary_facts(decls, boundary_role)
  let body_ctx = build_body_binding_context(
    decls, body_key, is_comprehension_body,
  )
  let analysis : BodyBindingAnalysis = {
    current: body_ctx,
    parent_scope,
    dep_cache: Map([]),
    dep_visiting: Map([]),
    presence_cache: Map([]),
    presence_visiting: Map([]),
    evidence_scope: None,
    evidence_cache: Map([]),
    evidence_visiting: Map([]),
  }
  let decisions = match
    self.compute_body_field_decisions(analysis, body_ctx, parent_scope, decls) {
    Err(v) => return Err(v)
    Ok(d) => d
  }
  let mut produced : ContributionShape = ContributionNoContribution
  for di, decl in decls {
    match decl {
      Let(name, expr, _) => lets.push((name, expr))
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
          let eff_constraint : @syntax.FieldConstraint = match
            decisions.get(di) {
            Some(d) => d.effective_constraint
            None => first.constraint
          }
          match first.label {
            Ident(name, kind, _) =>
              if !(kind == Regular && !plan_self_allows(self_allowed, name)) {
                static_fields.push({
                  decl_idx: di,
                  kind,
                  name,
                  constraint: eff_constraint,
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
                  constraint: eff_constraint,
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
    binding_context: Some(body_ctx),
    list_link: list_source_occurrence(parent_scope),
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
  body_scope.body_binding_context = Some(body_ctx)
  for f in static_fields {
    if is_comprehension_body &&
      list_owner_consumed_field(body_scope, f.kind, f.name) {
      continue
    }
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
        fkey,
        ActiveYield,
        f.constraint,
        f.constraint,
        false,
        false,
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
          let eff_constraint : @syntax.FieldConstraint = match
            decisions.get(di) {
            Some(d) => d.effective_constraint
            None => first.constraint
          }
          let promoted = match decisions.get(di) {
            Some(d) => body_field_decision_is_promoted(d)
            None => first.constraint == Optional && eff_constraint != Optional
          }
          if promoted {
            produced = combine_contribution_shape(
              produced,
              ContributionExplicitStruct,
            )
          }
          if is_comprehension_body &&
            list_skip_consumed_plain(parent_scope, first) {
            continue
          }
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
                  constraint: eff_constraint,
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
                  constraint: eff_constraint,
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
                      constraint: eff_constraint,
                      expr: rhs,
                      owner_pkg: owner_pkg_id,
                      lexical: false,
                      dynamic_key: true,
                      pattern_generated: false,
                    })
                    if !st.out_writes.contains(dyn_name) {
                      st.out_writes.push(dyn_name)
                    }
                    produced = combine_contribution_shape(
                      produced,
                      ContributionExplicitStruct,
                    )
                    let fkey = FieldKey::new(Regular, dyn_name, owner_pkg_id)
                    let (si, group) = match
                      self.ensure_plan_source_slot(
                        view, fkey, eff_constraint, body_scope,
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
                        fkey,
                        DynamicLabel,
                        eff_constraint,
                        eff_constraint,
                        true,
                        false,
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
                      constraint: eff_constraint,
                      expr: rhs,
                      owner_pkg: owner_pkg_id,
                      lexical: false,
                      dynamic_key: true,
                      pattern_generated: false,
                    })
                    if !st.out_writes.contains(dyn_name) {
                      st.out_writes.push(dyn_name)
                    }
                    produced = combine_contribution_shape(
                      produced,
                      ContributionExplicitStruct,
                    )
                    let fkey = FieldKey::new(Regular, dyn_name, owner_pkg_id)
                    let (si, group) = match
                      self.ensure_plan_source_slot(
                        view, fkey, eff_constraint, body_scope,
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
                        fkey,
                        DynamicLabel,
                        eff_constraint,
                        eff_constraint,
                        true,
                        false,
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
        let sink_state : PlanEmbedActiveState = {
          ..st,
          body_key,
          steps_prefix: steps,
        }
        match
          self.expand_plan_source_embed_expr(
            PlanEmbedActive(sink_state),
            body_scope,
            expr,
            owner_pkg_id,
            under_closed,
            plan_encoded_key([body_key, "e", di.to_string()]),
            parent_mode~,
          ) {
          Err(v) => return Err(v)
          Ok(exp) =>
            match exp {
              EmbedExpanded(_, shape) =>
                produced = combine_contribution_shape(produced, shape)
              EmbedNoContribution => ()
              EmbedWaiting | EmbedNeedChoice => st.closed.pending = true
              EmbedFailed(v) =>
                if plan_embed_value_is_resource_error(v) {
                  return Err(v)
                } else {
                  match v {
                    Bottom(errs) =>
                      for e in errs {
                        st.out_errors.push(e)
                      }
                    _ =>
                      st.out_errors.push(
                        CueError::new(InvalidOp, "embed contribution failed"),
                      )
                  }
                }
            }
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
            st.out_embed_lists,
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
          Ok(nested_shape) =>
            produced = combine_contribution_shape(produced, nested_shape)
        }
      }
      Ellipsis(span) => {
        produced = combine_contribution_shape(
          produced,
          ContributionExplicitStruct,
        )
        st.out_errors.push(
          CueError::new(
            InvalidOp,
            "ellipsis is not supported in comprehension body",
            span~,
          ),
        )
      }
      Attribute(_) => ()
    }
    match decl {
      Field(_, _, _, _) => {
        plan_collect_active_decl_fields(
          st.out_contribs,
          direct_c0,
          direct_fields,
        )
        if is_comprehension_body {
          for ci in direct_c0..<st.out_contribs.length() {
            self.list_check_active_field_contribution(
              body_scope,
              st.out_contribs[ci],
              st.closed.list_uses,
            )
          }
        }
      }
      Embed(_, _, _) => {
        if is_comprehension_body {
          for ci in direct_c0..<st.out_contribs.length() {
            self.list_check_active_field_contribution(
              body_scope,
              st.out_contribs[ci],
              st.closed.list_uses,
            )
          }
        }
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
      if f.kind != Regular ||
        f.constraint == Optional ||
        list_owner_consumed_field(body_scope, f.kind, f.name) {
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
  Ok(
    (
      st.closed.rules.length() > rules_before,
      finalize_struct_boundary(boundary_facts, produced),
    ),
  )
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
  host~ : HostBinding? = None,
) -> Result[PlanSourceView, Value] {
  let root_arcs = []
  let view : PlanSourceView = {
    root_arcs,
    arc_cursor: root_arcs,
    embed_arcs: Map([]),
    participant_arc_starts: [],
    slot_groups: [],
    slot_owner_scopes: [],
    slot_index: Map([]),
    slot_evidence: [],
    plan_scope_ids: Map([]),
    sources: [],
    closed_flags: [],
    ellipsis_flags: [],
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
    struct_boundaries: [],
    participant_shapes: [],
    participant_has_ellipsis: [],
    participant_list_terms: [],
    current_allow_ellipsis: false,
    pending: false,
  }
  for sel in participant_selections {
    view.participant_selections.push(sel.copy())
  }
  for _ in 0..<participants.length() {
    view.participant_shapes.push(ContributionNoContribution)
    view.participant_has_ellipsis.push(false)
    view.participant_list_terms.push([])
  }
  match host {
    Some(_) =>
      self.with_host_view_env(host, view, HostCollecting, fn() {
        self.build_plan_source_view_into(
          view, participants, closed_pids, participant_selections,
        )
      })
    None =>
      self.build_plan_source_view_into(
        view, participants, closed_pids, participant_selections,
      )
  }
}

///|
fn Evaluator::build_plan_source_view_into(
  self : Evaluator,
  view : PlanSourceView,
  participants : Array[Int32],
  closed_pids : Map[Int32, Bool],
  participant_selections : Array[Array[(String, Int32)]],
) -> Result[PlanSourceView, Value] {
  self.plan_choice_selected_fields = Map([])
  let pid_seen : Map[Int32, Int32] = Map([])
  for idx, pid in participants {
    view.participant_arc_starts.push(view.root_arcs.length())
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
    view.current_allow_ellipsis = false
    let rule_count_before = view.value_closed_rules.length()
    let step_res : Result[Bool, Value] = match self.plan_nodes[pid] {
      PStruct(node) => {
        let sink = PlanEmbedView({ view, participant: idx, boundary: -1, })
        match
          self.expand_plan_source_struct_scope(
            sink,
            node.parent_scope,
            node.decls,
            node.owner_pkg_id,
            closed_pids.contains(pid),
            prefix,
            PlanParentCurrent,
          ) {
          Err(v) => Err(v)
          Ok(exp) =>
            match exp {
              EmbedExpanded(flag, _) => Ok(flag)
              EmbedNoContribution => Ok(false)
              EmbedWaiting | EmbedNeedChoice => {
                view.pending = true
                Ok(false)
              }
              EmbedFailed(v) => Err(v)
            }
        }
      }
      PValue(v, origin, owner_pkg) => {
        if plan_value_allows_ellipsis(v) {
          view.current_allow_ellipsis = true
        }
        if plan_value_is_struct(v) {
          plan_merge_view_shape(view, idx, ContributionExplicitStruct)
        }
        self.expand_plan_value_struct_into_view(
          view,
          v,
          origin,
          owner_pkg,
          prefix,
          ExternalContribution,
        )
      }
      _ => Ok(false)
    }
    self.plan_choice_selection = saved_sel
    match step_res {
      Err(v) => return Err(v)
      Ok(flag) => {
        if view.current_allow_ellipsis {
          while view.value_closed_rules.length() > rule_count_before {
            ignore(view.value_closed_rules.pop())
          }
        }
        view.closed_flags.push(flag)
        view.ellipsis_flags.push(view.current_allow_ellipsis)
      }
    }
  }
  view.static_entry_counts.clear()
  while view.slot_evidence.length() < view.slot_groups.length() {
    view.slot_evidence.push({ contributions: [], })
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
  slot_origin : SlotContributionOrigin,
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
      let retained = sv.iteration_order.registration
      if retained is Some(arcs) {
        view.arc_cursor.push(RetainedArcs(arcs.events))
      }
      for fi, f in sv.fields {
        if retained is None && fi == 0 {
          for ordered in sv.iteration_fields() {
            view.arc_cursor.push(FixedArc(ordered.kind, ordered.name))
          }
        }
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
        slot_evidence_record(
          view,
          si,
          entry_idx,
          fkey,
          path_prefix,
          entry_path,
          slot_origin,
          f.constraint,
          f.constraint,
          false,
          false,
        )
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
        for pair in desc.iteration_bindings {
          child.iteration_bindings.push(pair)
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
                  match
                    self.resolve_effective_list(
                      pid,
                      demand=EffectiveListDemandProjectionTarget,
                    ) {
                    EffectiveListReady(shape) =>
                      if proj.elem_index < shape.positions.length() {
                        child.element_terms.set(
                          desc.value_name,
                          shape.positions[proj.elem_index],
                        )
                      }
                    EffectiveListChoice(_)
                    | EffectiveListEquivalent(_)
                    | EffectiveListNeedChoice(_) => self.plan_pending = true
                    EffectiveListFailed(v) =>
                      if plan_embed_value_is_resource_error(v) {
                        return Err(v)
                      }
                    EffectiveListWaiting => self.plan_pending = true
                    EffectiveListNotList => ()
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
  field_key : FieldKey,
  slot_origin : SlotContributionOrigin,
  declared_constraint : @syntax.FieldConstraint,
  effective_constraint : @syntax.FieldConstraint,
  dynamic_key : Bool,
  pattern_generated : Bool,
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
            slot_evidence_record(
              view, old_si, old_ei, field_key, spec_key, contrib_key, slot_origin,
              declared_constraint, effective_constraint, dynamic_key, pattern_generated,
            )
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
  slot_evidence_record(
    view, si, idx, field_key, spec_key, contrib_key, slot_origin, declared_constraint,
    effective_constraint, dynamic_key, pattern_generated,
  )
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
  boundary : Int32,
  origin_passthrough~ : Bool = false,
) -> Result[Bool, Value] {
  let source_link = match self.find_plan_source_spec(view, desc.spec_key) {
    Some(spec) => list_source_occurrence(spec.scope)
    None => None
  }
  let origin_passthrough = origin_passthrough ||
    (source_link is Some(link) && self.list_exact_origin_projection(term, link))
  if view.pending {
    return Ok(false)
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let t = match self.resolve_constraint_head(term) {
    ConstraintHeadWaiting => {
      view.pending = true
      return Ok(false)
    }
    ConstraintHeadFailed(v) => return Err(v)
    ConstraintHeadReady(pid) =>
      if pid != term {
        return self.expand_plan_embed_term_into_view(
          view,
          pid,
          desc,
          participant,
          path_prefix,
          under_closed,
          boundary,
          origin_passthrough~,
        )
      } else {
        self.plan_unwrap_bindings(term)
      }
  }
  match self.plan_nodes[t] {
    PStruct(node) => {
      let sink = PlanEmbedView({ view, participant, boundary, })
      let parent_scope = match source_link {
        Some(link) if !link.prefix.is_empty() && !origin_passthrough => {
          let parent = match node.parent_scope {
            Some(sc) => sc
            None => self.new_scope(None)
          }
          Some(self.list_explicit_scope(parent, source_link))
        }
        _ => node.parent_scope
      }
      match
        self.expand_plan_source_struct_scope(
          sink,
          parent_scope,
          node.decls,
          node.owner_pkg_id,
          under_closed,
          path_prefix,
          PlanParentCurrent,
        ) {
        Err(v) => Err(v)
        Ok(exp) =>
          match exp {
            EmbedExpanded(flag, _) => Ok(flag)
            EmbedNoContribution => Ok(false)
            EmbedWaiting | EmbedNeedChoice => {
              view.pending = true
              Ok(false)
            }
            EmbedFailed(v) => Err(v)
          }
      }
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
            boundary,
            origin_passthrough~,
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
      if !self.plan_term_has_ellipsis(inner) &&
        !view.value_closed_rules.contains(rule) {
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
          boundary,
          origin_passthrough~,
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
      if !self.plan_term_has_ellipsis(inner) &&
        !view.value_closed_rules.contains(rule) {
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
          boundary,
          origin_passthrough~,
        ) {
        Err(v) => Err(v)
        Ok(_) => Ok(true)
      }
    }
    PHostSlot(_) => {
      view.pending = true
      Ok(false)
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
            EmbeddedContribution,
          )
        _ => Ok(false)
      }
    PBinding(inner, _) =>
      self.expand_plan_embed_term_into_view(
        view,
        inner,
        desc,
        participant,
        path_prefix,
        under_closed,
        boundary,
        origin_passthrough~,
      )
    PProjection(target, path) => {
      let captured = []
      let capture = if self.list_projection_origin(target) is Some(_) {
        Some(captured)
      } else {
        None
      }
      match self.resolve_projection(target, path, capture~) {
        ProjectionTerms(pid) => {
          let pid = match
            self.list_wrap_origin_projection(target, pid, captured) {
            Ok(p) => p
            Err(v) => return Err(v)
          }
          self.expand_plan_embed_term_into_view(
            view,
            pid,
            desc,
            participant,
            path_prefix,
            under_closed,
            boundary,
            origin_passthrough~,
          )
        }
        ProjectionSlot(prep, si) =>
          match self.projection_slot_term(prep, si) {
            ProjectionTerms(pid) => {
              let pid = match
                self.list_wrap_origin_projection(target, pid, captured) {
                Ok(p) => p
                Err(v) => return Err(v)
              }
              self.expand_plan_embed_term_into_view(
                view,
                pid,
                desc,
                participant,
                path_prefix,
                under_closed,
                boundary,
                origin_passthrough~,
              )
            }
            ProjectionPending => {
              view.pending = true
              Ok(false)
            }
            ProjectionFailed(v) => Err(v)
            ProjectionAbsent =>
              Err(bottom_err(UndefinedRef, "projected field not found"))
            ProjectionUnsupported | ProjectionSlot(_, _) => Ok(false)
          }
        ProjectionPending => {
          view.pending = true
          Ok(false)
        }
        ProjectionFailed(v) => Err(v)
        ProjectionAbsent =>
          Err(bottom_err(UndefinedRef, "projected field not found"))
        ProjectionUnsupported => Ok(false)
      }
    }
    PCloseArg(_) =>
      match self.demand_close_term(t) {
        DemandCloseReady(pid) =>
          self.expand_plan_embed_term_into_view(
            view,
            pid,
            desc,
            participant,
            path_prefix,
            under_closed,
            boundary,
            origin_passthrough~,
          )
        DemandCloseWaiting => {
          view.pending = true
          Ok(false)
        }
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
            boundary,
            origin_passthrough~,
          ) {
          Err(v) => {
            failure = Some(v)
            break
          }
          Ok(flag) => {
            if flag {
              closed_any = true
            }
            if view.pending {
              break
            }
          }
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
    | PListSlice(_, _, _)
    | PExpr(_, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_) => Ok(false)
    PChoice(_, _) | PListAndOr(_, _) => Ok(false)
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
        EmbeddedContribution,
      )
    _ => Ok(false)
  }
}

///|
priv enum EmbedInjectOutcome {
  EmbedInjected
  EmbedNoContribution
  EmbedWaiting
  EmbedFailed(Value)
  EmbedRequiresResolution
}

///|
fn Evaluator::inject_plan_embed_descriptor(
  self : Evaluator,
  view : PlanSourceView,
  spec : SourceSpec,
  desc : PlanEmbedSourceDesc,
  scope_by_key : Map[String, Scope],
) -> Result[EmbedInjectOutcome, Value] {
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
      let term = match
        self.select_plan_embed_term_choices(
          term,
          plan_embed_choice_key(desc),
          0,
        ) {
        Err(v) => return Err(v)
        Ok(pid) => pid
      }
      let metas : Array[PlanResolvedFieldMeta] = []
      let pats : Array[Value] = []
      let visited : Map[String, Bool] = Map([])
      match
        self.analyze_plan_embed_term(term, desc.owner_pkg, visited, metas, pats) {
        Err(v) => Err(v)
        Ok(PlanEmbedAnalyzeStruct(_)) => {
          let expand_term = self.strip_plan_embed_final_close(term, desc)
          let passthrough = list_source_occurrence(spec.scope) is Some(link) &&
            self.list_exact_origin_projection(term, link)
          match
            self.expand_plan_embed_term_into_view(
              view,
              expand_term,
              desc,
              spec.participant,
              path_prefix,
              desc.under_closed,
              spec.boundary,
              origin_passthrough=passthrough,
            ) {
            Err(v) => Err(v)
            Ok(_) => Ok(EmbedInjected)
          }
        }
        Ok(PlanEmbedAnalyzeNonStruct) =>
          match desc.fallback_value {
            Some(v) =>
              match
                self.inject_plan_embed_fallback_value(
                  view, desc, v, path_prefix,
                ) {
                Err(e) => Err(e)
                Ok(true) => Ok(EmbedInjected)
                Ok(false) => Ok(EmbedNoContribution)
              }
            None => Ok(EmbedRequiresResolution)
          }
        Ok(PlanEmbedAnalyzePending) => Ok(EmbedWaiting)
        Ok(PlanEmbedAnalyzeFailed(v)) => Ok(EmbedFailed(v))
        Ok(PlanEmbedAnalyzeUnsupported) =>
          match desc.fallback_value {
            Some(v) =>
              match
                self.inject_plan_embed_fallback_value(
                  view, desc, v, path_prefix,
                ) {
                Err(e) => Err(e)
                Ok(true) => Ok(EmbedInjected)
                Ok(false) => Ok(EmbedNoContribution)
              }
            None => Ok(EmbedRequiresResolution)
          }
      }
    }
    PlanEmbedResScalar(v) =>
      match self.inject_plan_embed_fallback_value(view, desc, v, path_prefix) {
        Err(e) => Err(e)
        Ok(true) => Ok(EmbedInjected)
        Ok(false) => Ok(EmbedNoContribution)
      }
    PlanEmbedResPending => Ok(EmbedWaiting)
    PlanEmbedResFailed(v) => Ok(EmbedFailed(v))
    PlanEmbedResUnsupported =>
      match desc.fallback_value {
        Some(v) =>
          match
            self.inject_plan_embed_fallback_value(view, desc, v, path_prefix) {
            Err(e) => Err(e)
            Ok(true) => Ok(EmbedInjected)
            Ok(false) => Ok(EmbedNoContribution)
          }
        None => Ok(EmbedRequiresResolution)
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
            let mut entry_scope = entry_scope
            if list_source_occurrence(entry_scope) is Some(link) {
              for proof in res.list_uses {
                if c.source_key == proof.contribution {
                  let route : ListContributionRoute = {
                    source: c.spec_key,
                    contribution: c.source_key,
                    reads: proof.source_reads,
                    mask_inherited: !c.dynamic_key,
                  }
                  entry_scope = {
                    ..self.new_scope(Some(entry_scope)),
                    list_occurrence: Some({ ..link, route: Some(route), }),
                  }
                  break
                }
              }
            }
            let field_key = FieldKey::new(c.kind, c.name, c.owner_pkg)
            let contrib_origin : SlotContributionOrigin = if c.dynamic_key {
              DynamicLabel
            } else if c.pattern_generated {
              PatternContribution
            } else {
              ActiveYield
            }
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
                field_key,
                contrib_origin,
                c.constraint,
                c.constraint,
                c.dynamic_key,
                c.pattern_generated,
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
          for vc in res.value_contributions.fields {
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
                field_key,
                EmbeddedContribution,
                vc.constraint,
                vc.constraint,
                vc.dynamic_key,
                false,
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
      if view.pending {
        break
      }
      match prev.get(spec.key) {
        Some(res) =>
          for desc in res.embed_sources {
            if view.pending {
              break
            }
            let segment = match view.embed_arcs.get(spec.key) {
              Some(arcs) => arcs
              None => {
                let arcs = []
                view.embed_arcs.set(spec.key, arcs)
                arcs
              }
            }
            let previous_cursor = view.arc_cursor
            view.arc_cursor = segment
            let outcome = self.inject_plan_embed_descriptor(
              view, spec, desc, scope_by_key,
            )
            view.arc_cursor = previous_cursor
            match outcome {
              Err(v) => return Err(v)
              Ok(EmbedInjected) | Ok(EmbedNoContribution) => ()
              Ok(EmbedWaiting) | Ok(EmbedRequiresResolution) => {
                view.pending = true
                break
              }
              Ok(EmbedFailed(v)) => return Err(v)
            }
          }
        None => ()
      }
    }
    if view.pending {
      break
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
    list_uses: [],
    contributions: [],
    value_contributions: StoredContributions::new(),
    embed_sources: [],
    embed_lists: [],
    patterns: [],
    raw_patterns: [],
    embed_values: [],
    reads: [],
    writes: [],
    errors: [],
    pending: false,
    closed_any: false,
    zero_yield: false,
    yield_groups: [],
    shape: ContributionNoContribution,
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
          if list_source_occurrence(spec.scope) is Some(link) {
            let additions = []
            list_expr_additions(
              Some(spec.scope),
              rhs,
              list_path_add(link.prefix, dyn_name),
              additions,
              0,
            )
            if list_check_field_use(link.reads, additions, span~) is Some(err) {
              // Existing direct-label diagnostics are rooted at the owning
              // list; a nested resolved path belongs to the element.
              if link.prefix.is_empty() &&
                list_path_contains(link.reads, [dyn_name]) &&
                list_path_contains(additions, [dyn_name]) &&
                self.list_direct_dynamic_checks.last() is Some(keys) {
                keys.push(eval_error_key(err))
              }
              return Err(Bottom([err]))
            }
          }
          res.writes.push(dyn_name)
          res.shape = ContributionExplicitStruct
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
        Ok(_) => {
          res.shape = ContributionNoContribution
          Ok(res)
        }
      }
    }
    PlanSourceProjection(expr) => {
      let closed : PlanActiveClosed = {
        list_uses: res.list_uses,
        any: false,
        pending: false,
        yielded: false,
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
        out_embed_lists: res.embed_lists,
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
        Ok(exp) =>
          match exp {
            EmbedFailed(v) => Err(v)
            _ => {
              let exp_pending = match exp {
                EmbedWaiting | EmbedNeedChoice => true
                _ => false
              }
              res.closed_any = closed.any
              res.pending = closed.pending || exp_pending
              res.shape = if res.pending {
                ContributionPending
              } else {
                merge_embed_expansion(ContributionNoContribution, exp)
              }
              Ok(res)
            }
          }
      }
    }
    PlanSourceComp(clauses, body, span) => {
      let _ = span
      let _ = spec.under_closed
      plan_comp_clause_reads(clauses, res.reads)
      plan_comp_potential_writes(body, res.writes)
      let closed : PlanActiveClosed = {
        list_uses: res.list_uses,
        any: false,
        pending: false,
        yielded: false,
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
          res.embed_lists,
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
        Ok(shape) => {
          res.closed_any = closed.any
          res.pending = closed.pending
          res.zero_yield = !closed.yielded
          res.yield_groups = closed.yield_groups
          res.shape = if closed.pending { ContributionPending } else { shape }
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
  out_value_contribs : StoredContributions,
  out_embed_sources : Array[PlanEmbedSourceDesc],
  out_embed_lists : Array[PlanEmbedListDesc],
  out_patterns : Array[PatternConstraint],
  out_raw : Array[RawPattern],
  out_errors : Array[CueError],
  out_writes : Array[String],
  out_embed_values : Array[Value],
  closed : PlanActiveClosed,
  self_allowed~ : Map[String, Bool]? = None,
  group_id~ : String = "",
  parent_yield~ : String? = None,
) -> Result[ContributionShape, Value] {
  let read_source = self.list_enter_source(cur_scope, idx)
  let result = self.eval_list_source_clauses_inner(
    view,
    spec,
    cur_scope,
    clauses,
    idx,
    body,
    path_key,
    steps,
    out_contribs,
    out_value_contribs,
    out_embed_sources,
    out_embed_lists,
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
  if read_source is Some(frame) {
    ignore(self.list_read_frames.pop())
    // A source's own dependency can be observed after an earlier yield
    // (e.g. a later iteration produced no fields). Preserve every actual
    // yield and make its source-level dependency order-independent.
    if result is Ok(_) {
      for item in closed.list_uses {
        if item.source == spec.key {
          item.source_reads = frame.reads.copy()
          if list_path_contains(frame.reads, item.path) {
            item.blocked = true
          }
        }
      }
    }
    if result is Ok(_) && frame.violation is Some(err) {
      return Err(Bottom([err]))
    }
  }
  result
}

///|
fn Evaluator::eval_list_source_clauses_inner(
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
  out_value_contribs : StoredContributions,
  out_embed_sources : Array[PlanEmbedSourceDesc],
  out_embed_lists : Array[PlanEmbedListDesc],
  out_patterns : Array[PatternConstraint],
  out_raw : Array[RawPattern],
  out_errors : Array[CueError],
  out_writes : Array[String],
  out_embed_values : Array[Value],
  closed : PlanActiveClosed,
  self_allowed~ : Map[String, Bool]? = None,
  group_id~ : String = "",
  parent_yield~ : String? = None,
) -> Result[ContributionShape, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if idx < clauses.length() {
    match clauses[idx] {
      If(cond, span) => {
        let frame_opt = if self.list_read_frames.length() > 0 {
          Some(self.list_read_frames[self.list_read_frames.length() - 1])
        } else {
          None
        }
        let previous = frame_opt is Some(active) && active.recording
        match frame_opt {
          Some(f) => f.recording = true
          None => ()
        }
        let cv = self.resolve_for_op(
          self.eval_expr_in_scope_with_use(cur_scope, cond, ConditionOperand),
        )
        match frame_opt {
          Some(f) => f.recording = previous
          None => ()
        }
        match cv {
          Bottom(errs) if has_resource_limit_error(errs) =>
            return Err(Bottom(errs))
          Bottom(errs) => {
            for e in errs {
              out_errors.push(e)
            }
            Ok(ContributionNoContribution)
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
              out_embed_lists,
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
          Bool(false) => Ok(ContributionNoContribution)
          other =>
            if !is_concrete_value(other) {
              out_errors.push(
                CueError::new(
                  Incomplete,
                  "comprehension condition is not concrete",
                  span~,
                ),
              )
              Ok(ContributionNoContribution)
            } else {
              out_errors.push(
                CueError::new(
                  TypeConflict,
                  "comprehension condition must be boolean",
                  span~,
                ),
              )
              Ok(ContributionNoContribution)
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
            Ok(ContributionNoContribution)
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
                iteration_bindings: [],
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
              out_embed_lists,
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
        let mut branch_shape : ContributionShape = ContributionNoContribution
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
            self.list_binding_operand_plan(
              view,
              spec.scope,
              cur_scope,
              source_expr,
              steps,
              0,
            ) {
            Err(v) => return Err(v)
            Ok(None) => EffectiveListNotList
            Ok(Some(op)) =>
              match self.admit_planned_operand(op, OperandIteration) {
                OperandReady(id) =>
                  self.resolve_effective_list(
                    id,
                    demand=EffectiveListDemandIteration,
                  )
                OperandWaiting => {
                  closed.pending = true
                  return Ok(ContributionPending)
                }
                OperandFailed(v) => EffectiveListFailed(v)
              }
          }
          match planned {
            EffectiveListReady(shape) => {
              bound_positions = Some(shape.positions)
              read_projection = Some({
                root: source_expr,
                steps: steps.copy(),
                parent_depth: 0,
                path: [],
                recipes: [],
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
            EffectiveListWaiting => {
              closed.pending = true
              return Ok(ContributionPending)
            }
            EffectiveListFailed(v) => v
            EffectiveListNeedChoice(v) => v
            EffectiveListChoice(choice_pid)
            | EffectiveListEquivalent(choice_pid) =>
              match self.materialize_plan_outcome(choice_pid) {
                PlanPending => {
                  closed.pending = true
                  return Ok(ContributionPending)
                }
                PlanReady(v, _) => v
              }
            EffectiveListNotList =>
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
            Ok(ContributionNoContribution)
          }
          Struct(s) => {
            for fi, f in s.iteration_fields().collect() {
              if struct_iter_required_error(f, cspan) is Some(err) {
                return Err(err)
              }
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
              let iter_bindings : Array[(String, String)] = []
              match key_opt {
                Some(kname) =>
                  if kname != "_" {
                    iter_bindings.push(
                      (
                        kname,
                        plan_encoded_key([
                          path_key,
                          "iter",
                          idx.to_string(),
                          "k",
                          kname,
                        ]),
                      ),
                    )
                  }
                None => ()
              }
              if val_name != "_" {
                iter_bindings.push(
                  (
                    val_name,
                    plan_encoded_key([
                      path_key,
                      "iter",
                      idx.to_string(),
                      "v",
                      val_name,
                    ]),
                  ),
                )
              }
              for pair in iter_bindings {
                child.iteration_bindings.push(pair)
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
                    iteration_bindings: iter_bindings.copy(),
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
                  out_embed_lists,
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
                Ok(shape) =>
                  branch_shape = combine_contribution_shape(branch_shape, shape)
              }
            }
            Ok(branch_shape)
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
              let iter_bindings : Array[(String, String)] = []
              match key_opt {
                Some(kname) =>
                  if kname != "_" {
                    iter_bindings.push(
                      (
                        kname,
                        plan_encoded_key([
                          path_key,
                          "iter",
                          idx.to_string(),
                          "k",
                          kname,
                        ]),
                      ),
                    )
                  }
                None => ()
              }
              if val_name != "_" {
                iter_bindings.push(
                  (
                    val_name,
                    plan_encoded_key([
                      path_key,
                      "iter",
                      idx.to_string(),
                      "v",
                      val_name,
                    ]),
                  ),
                )
              }
              for pair in iter_bindings {
                child.iteration_bindings.push(pair)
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
                    recipes: proj.recipes.copy(),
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
                    iteration_bindings: iter_bindings.copy(),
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
                  out_embed_lists,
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
                Ok(shape) =>
                  branch_shape = combine_contribution_shape(branch_shape, shape)
              }
            }
            Ok(branch_shape)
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
            Ok(ContributionNoContribution)
          }
        }
      }
    }
  } else {
    let body_key = plan_encoded_key([path_key, "body"])
    self.list_check_struct_comp_body_decls(cur_scope, body, planned_fields=true)
    closed.yielded = true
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
      out_embed_lists,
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
      Ok((_, shape)) => Ok(shape)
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
        plan_sig_push(buf, plan_iteration_bindings_key(desc.iteration_bindings))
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
  plan_sig_push(buf, plan_embed_recipes_signature(d.recipes))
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
fn plan_embed_list_signature_line(d : PlanEmbedListDesc) -> String {
  let buf = StringBuilder()
  plan_sig_push(buf, plan_embed_source_signature_line(d.desc))
  plan_sig_push(buf, d.selection_identity)
  plan_sig_push(buf, d.yield_owner_id)
  plan_sig_push(buf, d.yield_group_id)
  plan_sig_push(buf, d.parent_yield)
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
        for vc in r.value_contributions.fields {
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
        let embed_list_lines : Array[String] = []
        for d in r.embed_lists {
          embed_list_lines.push(plan_embed_list_signature_line(d))
        }
        plan_sig_push(buf, embed_list_lines.length().to_string())
        for line in embed_list_lines {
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
        plan_sig_push(buf, contribution_shape_tag(r.shape))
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
        plan_sig_push(buf, r.zero_yield.to_string())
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
    PCloseArg(_) =>
      match self.demand_close_term(t) {
        DemandCloseReady(pid) =>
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
        DemandCloseWaiting => state.pending_flag[0] = true
        DemandCloseFailed(v) =>
          match self.plan_evidence_failure_value(v) {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
      }
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PListSlice(_, _, _)
    | PStruct(_)
    | PTop
    | PConflict(_)
    | PChoice(_, _)
    | PListAndOr(_, _) => ()
    PHostSlot(_) =>
      match self.resolve_constraint_head(t) {
        ConstraintHeadReady(pid) =>
          if pid != t {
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
          }
        ConstraintHeadWaiting => state.pending_flag[0] = true
        ConstraintHeadFailed(v) =>
          match self.plan_evidence_failure_value(v) {
            Err(e) => return Err(e)
            Ok(_) => ()
          }
      }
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
  if name.has_prefix("__") {
    return match lookup_predeclared(name) {
      Some(v) => Ok(v)
      None =>
        Err(
          bottom_err(
            UndefinedRef,
            "undefined reference " + name,
            span=original_expr.span(),
          ),
        )
    }
  }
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
  if name.has_prefix("__") {
    return if lookup_predeclared(name) is Some(_) ||
      absolute_builtin_function(name) is Some(_) {
      Ok(true)
    } else {
      Err(bottom_err(UndefinedRef, "undefined reference " + name))
    }
  }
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
  host~ : HostBinding? = None,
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
        host~,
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
fn[T] Evaluator::with_host_view_env(
  self : Evaluator,
  host : HostBinding?,
  view : PlanSourceView,
  phase : HostPhase,
  f : () -> T,
) -> T {
  match host {
    Some(binding) =>
      match self.find_host_frame_by_binding(binding) {
        Some(frame) => {
          let prev_env = frame.env
          let prev_prep = frame.prep
          let gen = self.next_host_view_generation
          self.next_host_view_generation += 1
          let (potential_fields, dynamic_sources) = plan_view_potential_field_info(
            view,
          )
          let env : HostSlotEnv = {
            binding,
            view_generation: gen,
            slot_groups: view.slot_groups,
            slot_owner_scopes: view.slot_owner_scopes,
            slot_index: view.slot_index,
            phase,
            selection_identity: self.host_selection_identity(),
            ctx_id: 0,
            potential_fields,
            dynamic_sources,
            dynamic_keys: Map([]),
          }
          frame.env = Some(env)
          frame.prep = None
          let result = f()
          frame.env = prev_env
          frame.prep = prev_prep
          result
        }
        None => f()
      }
    None => f()
  }
}

///|
fn Evaluator::solve_plan_sources(
  self : Evaluator,
  participants : Array[Int32],
  closed_pids : Map[Int32, Bool],
  participant_selections : Array[Array[(String, Int32)]],
  host~ : HostBinding? = None,
) -> Result[PlanSourceSolution, Value] {
  let mut prev_results : Map[String, SourceResult] = Map([])
  let mut prev_sig : String? = None
  let seen : Map[String, Bool] = Map([])
  for ;; {
    let order_view = match
      self.build_plan_source_view(
        participants,
        closed_pids,
        participant_selections,
        host~,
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
    let inject_order = self.with_host_view_env(
      host,
      order_view,
      HostCollecting,
      fn() {
        self.inject_plan_previous_results(
          order_view, prev_results, empty_excluded,
        )
      },
    )
    match inject_order {
      Err(v) => return Err(v)
      Ok(_) => ()
    }
    let ordered = match
      self.with_host_view_env(host, order_view, HostCollecting, fn() {
        self.plan_source_order_and_cycles(order_view, prev_results)
      }) {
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
          participants,
          closed_pids,
          participant_selections,
          host~,
        ) {
        Err(v) => return Err(v)
        Ok(v) => v
      }
      let r = self.with_host_view_env(host, fresh_view, HostCollecting, fn() {
        match
          self.inject_plan_previous_results(fresh_view, state_results, excluded) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        if fresh_view.pending {
          return Ok(pending_source_result())
        }
        let mut fresh_spec : SourceSpec? = None
        for fs in fresh_view.sources {
          if fs.key == key {
            fresh_spec = Some(fs)
            break
          }
        }
        match fresh_spec {
          Some(fs) => self.eval_plan_source_spec(fresh_view, fs)
          None =>
            Err(bottom_err(CycleError, "conditional source `\{key}` missing"))
        }
      })
      let r = match r {
        Err(v) => return Err(v)
        Ok(r) => r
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
          participants,
          closed_pids,
          participant_selections,
          host~,
        ) {
        Err(v) => return Err(v)
        Ok(v) => v
      }
      let final_check = self.with_host_view_env(
        host,
        final_view,
        HostCollecting,
        fn() {
          match
            self.inject_plan_previous_results(
              final_view, state_results, empty_excluded,
            ) {
            Err(v) => return Err(v)
            Ok(_) => ()
          }
          match
            self.check_plan_source_cycles(
              participants,
              closed_pids,
              final_view,
              state_results,
              host~,
            ) {
            Err(v) => return Err(v)
            Ok(_) => Ok(())
          }
        },
      )
      match final_check {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      if final_view.pending {
        return Err(
          bottom_err(
            CycleError,
            "cyclic reference: conditional embeds remained pending",
          ),
        )
      }
      if self.list_use_checks.last() is Some(checks) {
        let settled = []
        for spec in final_view.sources {
          if state_results.get(spec.key) is Some(r) &&
            !r.pending &&
            !r.zero_yield {
            for item in r.list_uses {
              settled.push(item)
            }
          }
        }
        if !settled.is_empty() {
          checks.push(settled)
        }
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
      | PListSlice(_, _, _)
      | PExpr(_, _)
      | PExprClose(_, _)
      | PTop
      | PConflict(_)
      | PListAndOr(_, _) => ()
      PHostSlot(_) =>
        match self.resolve_constraint_head(pid) {
          ConstraintHeadReady(pid2) =>
            if pid2 == pid {
              return Err(
                bottom_err(Incomplete, "incomplete host projection head"),
              )
            } else {
              stack.push((pid2, bnds.copy(), uc, sel.copy()))
            }
          ConstraintHeadWaiting =>
            return Err(
              bottom_err(Incomplete, "incomplete host projection head"),
            )
          ConstraintHeadFailed(v) => return Err(v)
        }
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
fn Evaluator::plan_term_has_ellipsis(self : Evaluator, term : Int32) -> Bool {
  let t = self.plan_unwrap_bindings(term)
  match self.plan_nodes[t] {
    PStruct(node) => plan_struct_decls_have_ellipsis(node.decls)
    PValue(v, _, _) => plan_value_allows_ellipsis(v)
    PClosed(inner, _) | PShallowClosed(inner, _) =>
      self.plan_term_has_ellipsis(inner)
    PConjunction(ids) => {
      for id in ids {
        if self.plan_term_has_ellipsis(id) {
          return true
        }
      }
      false
    }
    _ => false
  }
}

///|
fn Evaluator::plan_participant_allows_ellipsis(
  self : Evaluator,
  pid : Int32,
) -> Bool {
  match self.plan_nodes[self.plan_unwrap_bindings(pid)] {
    PStruct(node) => plan_struct_decls_have_ellipsis(node.decls)
    PValue(v, _, _) => plan_value_allows_ellipsis(v)
    _ => false
  }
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
      !covered.contains(pid) &&
      !self.plan_participant_allows_ellipsis(pid) &&
      !(i < final_view.ellipsis_flags.length() && final_view.ellipsis_flags[i]) {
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
            if !covered.contains(pid) &&
              !extra_closed.contains(pid) &&
              !self.plan_participant_allows_ellipsis(pid) &&
              !(idx < final_view.ellipsis_flags.length() &&
              final_view.ellipsis_flags[idx]) {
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
    let mut ellipsis_boundary = false
    for bpid in boundary.pids {
      if self.plan_participant_allows_ellipsis(bpid) {
        ellipsis_boundary = true
        break
      }
      for i, pid in participants {
        if pid == bpid &&
          i < final_view.ellipsis_flags.length() &&
          final_view.ellipsis_flags[i] {
          ellipsis_boundary = true
        }
      }
      if ellipsis_boundary {
        break
      }
    }
    if ellipsis_boundary {
      continue
    }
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
            for vc in r.value_contributions.fields {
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
            for vc in r.value_contributions.fields {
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
  PlanSelectForListOperand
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
) -> Result[PlanPreferenceBuild, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res = self.build_plan_preference_tree_inner(pid, host~, owner~)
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
) -> Result[PlanPreferenceBuild, Value] {
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PChoice(arms, had_default) => {
      let meta = self.ensure_choice_meta(cur, arms, had_default)
      let pref_arms : Array[PlanPreferenceArm] = []
      let dead_errs : Array[CueError] = []
      let mut cycle_errs : Array[CueError] = []
      let mut pending = false
      let mut ready_default = false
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
            self.build_plan_preference_tree(arm_unwrapped, host~, owner~)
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
                    let mut is_default = false
                    for d in decisions {
                      if d.selected_default {
                        is_default = true
                      }
                    }
                    if is_default {
                      ready_default = true
                    }
                    pref_arms.push({ tree, decisions, })
                  }
              }
          }
        } else {
          let prev_pending = self.plan_pending
          let prev_active = self.plan_active_instance_id
          self.plan_pending = false
          let (eval_res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
            self.materialize_candidate_result(arm.plan, host~, owner~)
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
                    let mut is_default = false
                    for d in decisions {
                      if d.selected_default {
                        is_default = true
                      }
                    }
                    if is_default {
                      ready_default = true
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
      if pending && !ready_default {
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
        self.materialize_candidate_result(pid, host~, owner~)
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
) -> EffectiveChoiceResult {
  match self.build_plan_preference_tree(pid, host~, owner~) {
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
  host~ : HostBinding? = None,
  owner~ : ListOwnerContext? = None,
) -> PlanOutcome {
  let _ = (arms, had_default)
  match self.resolve_effective_candidates(pid, host~, owner~) {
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
  owner~ : ListOwnerContext? = None,
) -> SelectorTargetOutcome {
  match purpose {
    PlanSelectForListOperand => ()
  }
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PChoice(_, _) =>
      match self.resolve_effective_candidates(cur, owner~) {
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
      for f in s.iteration_fields() {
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
        ).inherit_registration(s),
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
    PHostSlot(_) =>
      match self.resolve_constraint_head_at(plan_pid, "close_shallow") {
        ConstraintHeadReady(pid) =>
          if pid == cur {
            CloseOriginFailed(
              bottom_err(Incomplete, "incomplete host projection head"),
            )
          } else {
            self.close_resolved_plan_shallow(pid, leaf_value)
          }
        ConstraintHeadWaiting => CloseOriginWaiting
        ConstraintHeadFailed(v) => CloseOriginFailed(v)
      }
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
    PHostSlot(_) =>
      match self.resolve_constraint_head(arg_plan) {
        ConstraintHeadReady(pid) =>
          if pid == cur {
            DemandCloseFailed(
              bottom_err(CycleError, "cyclic close argument boundary"),
            )
          } else {
            self.demand_close_term(pid)
          }
        ConstraintHeadWaiting => DemandCloseWaiting
        ConstraintHeadFailed(v) => DemandCloseFailed(v)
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
  host~ : HostBinding? = None,
) -> PlanOutcome {
  match self.demand_close_term(arg_plan) {
    DemandCloseWaiting => PlanPending
    DemandCloseFailed(v) => PlanReady(v, self.new_scope(None))
    DemandCloseReady(pid) => self.materialize_plan_outcome(pid, host~)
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
priv enum ChoiceSourcePlanOutcome {
  ChoiceSourcePlanNone
  ChoiceSourcePlanPending
  ChoiceSourcePlanFound(Int32)
}

///|
fn Evaluator::resolve_choice_source_plan(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  cache : Map[String, Int32],
) -> Result[ChoiceSourcePlanOutcome, Value] {
  let planned = match self.plan_term_for_expr_inner(scope, expr, [], cache) {
    Err(v) => return Err(v)
    Ok(opt) => opt
  }
  match planned {
    None => Ok(ChoiceSourcePlanNone)
    Some(pid) => {
      let mut cur = self.plan_unwrap_bindings(pid)
      let max_steps = self.budget.limits().max_depth
      let mut steps = 0
      for ;; {
        steps += 1
        if steps > max_steps + 1 {
          return Err(
            bottom_err(ResourceLimit, "choice source resolution too deep"),
          )
        }
        match self.budget.consume_step() {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        cur = self.plan_unwrap_bindings(cur)
        match self.plan_nodes[cur] {
          PHostSlot(_) =>
            match self.resolve_constraint_head_at(cur, "choice_source") {
              ConstraintHeadReady(pid2) =>
                if pid2 == cur {
                  return Ok(ChoiceSourcePlanPending)
                } else {
                  cur = pid2
                  continue
                }
              ConstraintHeadWaiting => return Ok(ChoiceSourcePlanPending)
              ConstraintHeadFailed(v) => return Err(v)
            }
          PProjection(target, path) =>
            match self.resolve_projection(target, path) {
              ProjectionTerms(pid2) => {
                cur = pid2
                continue
              }
              ProjectionSlot(prep, si) =>
                match self.projection_slot_term(prep, si) {
                  ProjectionTerms(pid2) => {
                    cur = pid2
                    continue
                  }
                  ProjectionPending => return Ok(ChoiceSourcePlanPending)
                  ProjectionFailed(v) => return Err(v)
                  ProjectionAbsent
                  | ProjectionUnsupported
                  | ProjectionSlot(_, _) => return Ok(ChoiceSourcePlanNone)
                }
              ProjectionPending => return Ok(ChoiceSourcePlanPending)
              ProjectionFailed(v) => return Err(v)
              ProjectionAbsent | ProjectionUnsupported =>
                return Ok(ChoiceSourcePlanNone)
            }
          PCloseArg(_) =>
            match self.demand_close_term(cur) {
              DemandCloseReady(pid2) => {
                cur = pid2
                continue
              }
              DemandCloseWaiting => return Ok(ChoiceSourcePlanPending)
              DemandCloseFailed(v) => return Err(v)
            }
          PChoice(_, _) => return Ok(ChoiceSourcePlanFound(cur))
          _ => return Ok(ChoiceSourcePlanNone)
        }
      }
      Ok(ChoiceSourcePlanNone)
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
fn Evaluator::emit_plan_active_head_failure(
  self : Evaluator,
  act : PlanEmbedActiveState,
  failure : Value,
) -> Result[EmbedExpansion, Value] {
  let _ = self
  if plan_embed_value_is_resource_error(failure) {
    return Err(failure)
  }
  match failure {
    Bottom(errs) => {
      for e in errs {
        act.out_errors.push(e)
      }
      Ok(EmbedExpanded(true, ContributionNoContribution))
    }
    _ => {
      act.out_errors.push(CueError::new(InvalidOp, "projection failed"))
      Ok(EmbedExpanded(true, ContributionNoContribution))
    }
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
) -> Result[EmbedExpansion, Value] {
  if act.closed.pending {
    return Ok(EmbedWaiting)
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let t = match self.resolve_constraint_head(term) {
    ConstraintHeadWaiting => {
      act.closed.pending = true
      return Ok(EmbedWaiting)
    }
    ConstraintHeadFailed(v) => return self.emit_plan_active_head_failure(act, v)
    ConstraintHeadReady(pid) =>
      if pid != term {
        return self.expand_plan_term_embed_active(
          act, pid, scope, owner_pkg_id, under_closed, path_prefix, parent_mode,
        )
      } else {
        self.plan_unwrap_bindings(term)
      }
  }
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
      let mut acc : EmbedExpansion = EmbedNoContribution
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
          Ok(exp) => acc = combine_embed_expansion(acc, exp)
        }
      }
      Ok(acc)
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
        Ok(exp) => {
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
          Ok(exp)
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
              Ok(EmbedWaiting)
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
                    Ok(EmbedExpanded(true, ContributionNoContribution))
                  }
                  _ => {
                    act.out_errors.push(
                      CueError::new(InvalidOp, "projection failed"),
                    )
                    Ok(EmbedExpanded(true, ContributionNoContribution))
                  }
                }
              }
            ProjectionAbsent => {
              act.out_errors.push(
                CueError::new(UndefinedRef, "projected field not found"),
              )
              Ok(EmbedExpanded(true, ContributionNoContribution))
            }
            ProjectionUnsupported | ProjectionSlot(_, _) =>
              Ok(EmbedNoContribution)
          }
        ProjectionPending => {
          act.closed.pending = true
          Ok(EmbedWaiting)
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
                Ok(EmbedExpanded(true, ContributionNoContribution))
              }
              _ => {
                act.out_errors.push(
                  CueError::new(InvalidOp, "projection failed"),
                )
                Ok(EmbedExpanded(true, ContributionNoContribution))
              }
            }
          }
        ProjectionAbsent => {
          act.out_errors.push(
            CueError::new(UndefinedRef, "projected field not found"),
          )
          Ok(EmbedExpanded(true, ContributionNoContribution))
        }
        ProjectionUnsupported => Ok(EmbedNoContribution)
      }
    PHostSlot(_) => {
      act.closed.pending = true
      Ok(EmbedWaiting)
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
          self.emit_plan_source_active_value_result(
            act, v, origin, owner_pkg, under_closed, path_prefix,
          )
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
        Ok(None) => Ok(EmbedNoContribution)
      }
    PSelectedHost(roots, path_sel) => {
      let saved_sel = self.plan_choice_selection
      if !path_sel.is_empty() {
        self.plan_choice_selection = plan_apply_selection_pairs(
          saved_sel, path_sel,
        )
      }
      let mut failure : Value? = None
      let mut acc : EmbedExpansion = EmbedNoContribution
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
          Ok(exp) => {
            acc = combine_embed_expansion(acc, exp)
            if act.closed.pending {
              break
            }
          }
        }
      }
      self.plan_choice_selection = saved_sel
      match failure {
        Some(v) => Err(v)
        None => Ok(acc)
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
          Ok(EmbedWaiting)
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
            Ok(EmbedExpanded(true, ContributionNoContribution))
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
    | PListSlice(_, _, _)
    | PTop
    | PConflict(_)
    | PListAndOr(_, _) => Ok(EmbedNoContribution)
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
  boundary : Int32,
) -> Result[Bool, Value] {
  if view.pending {
    return Ok(false)
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let t = match self.resolve_constraint_head(term) {
    ConstraintHeadWaiting => {
      view.pending = true
      return Ok(false)
    }
    ConstraintHeadFailed(v) => return Err(v)
    ConstraintHeadReady(pid) =>
      if pid != term {
        return self.expand_plan_selected_term_into_view(
          view, pid, participant, path_prefix, under_closed, scope_hint, boundary,
        )
      } else {
        self.plan_unwrap_bindings(term)
      }
  }
  match self.plan_nodes[t] {
    PStruct(node) => {
      let sink = PlanEmbedView({ view, participant, boundary, })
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
      match
        self.expand_plan_source_struct_scope(
          sink,
          parent,
          node.decls,
          node.owner_pkg_id,
          under_closed,
          path_prefix,
          PlanParentCurrent,
        ) {
        Err(v) => Err(v)
        Ok(exp) =>
          match exp {
            EmbedExpanded(flag, _) => Ok(flag)
            EmbedNoContribution => Ok(false)
            EmbedWaiting | EmbedNeedChoice => {
              view.pending = true
              Ok(false)
            }
            EmbedFailed(v) => Err(v)
          }
      }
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
            boundary,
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
        boundary,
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
        boundary,
      )
    }
    PHostSlot(_) => {
      view.pending = true
      Ok(false)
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
            ExternalContribution,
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
            boundary,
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
                boundary,
              )
            ProjectionPending => {
              view.pending = true
              Ok(false)
            }
            ProjectionFailed(v) => Err(v)
            ProjectionAbsent =>
              Err(bottom_err(UndefinedRef, "projected field not found"))
            ProjectionUnsupported | ProjectionSlot(_, _) => Ok(false)
          }
        ProjectionPending => {
          view.pending = true
          Ok(false)
        }
        ProjectionFailed(v) => Err(v)
        ProjectionAbsent =>
          Err(bottom_err(UndefinedRef, "projected field not found"))
        ProjectionUnsupported => Ok(false)
      }
    PExpr(expr_scope, expr) =>
      match
        self.expand_plan_source_embed_expr(
          PlanEmbedView({ view, participant, boundary, }),
          expr_scope,
          expr,
          self.current_pkg_id,
          under_closed,
          plan_encoded_key([path_prefix, "e"]),
        ) {
        Err(v) => Err(v)
        Ok(exp) =>
          match exp {
            EmbedExpanded(flag, _) => Ok(flag)
            EmbedNoContribution => Ok(false)
            EmbedWaiting | EmbedNeedChoice => {
              view.pending = true
              Ok(false)
            }
            EmbedFailed(v) => Err(v)
          }
      }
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
            boundary,
          )
        Ok(None) => Ok(false)
      }
    PBinding(inner, _) =>
      self.expand_plan_selected_term_into_view(
        view, inner, participant, path_prefix, under_closed, scope_hint, boundary,
      )
    PCloseArg(_) =>
      match self.demand_close_term(t) {
        DemandCloseReady(pid) =>
          self.expand_plan_selected_term_into_view(
            view, pid, participant, path_prefix, under_closed, scope_hint, boundary,
          )
        DemandCloseWaiting => {
          view.pending = true
          Ok(false)
        }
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
            boundary,
          ) {
          Err(v) => {
            failure = Some(v)
            break
          }
          Ok(flag) => {
            if flag {
              closed_any = true
            }
            if view.pending {
              break
            }
          }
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
    | PListSlice(_, _, _)
    | PExprClose(_, _)
    | PTop
    | PConflict(_)
    | PListAndOr(_, _) => Ok(false)
  }
}

///|
priv enum PlanEmbedChoiceResult {
  PlanEmbedChoiceNotSource
  PlanEmbedChoiceExpanded(EmbedExpansion)
  PlanEmbedChoicePending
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
    Ok(ChoiceSourcePlanNone) => return Ok(PlanEmbedChoiceNotSource)
    Ok(ChoiceSourcePlanPending) => return Ok(PlanEmbedChoicePending)
    Ok(ChoiceSourcePlanFound(pid)) => pid
  }
  let choice_list_like = match self.plan_is_list_like(choice_pid) {
    Err(v) => return Err(v)
    Ok(flag) => flag
  }
  if choice_list_like {
    match sink {
      PlanEmbedActive(act) => {
        let exp = match
          self.expand_plan_source_active_selector(
            act, scope, expr, owner_pkg_id, under_closed, path_prefix,
          ) {
          Err(v) => return Err(v)
          Ok(ok) => ok
        }
        return Ok(PlanEmbedChoiceExpanded(exp))
      }
      PlanEmbedView(vs) => {
        plan_merge_view_list_term(vs.view, vs.participant, choice_pid)
        return Ok(
          PlanEmbedChoiceExpanded(
            EmbedExpanded(false, ContributionTransparentList),
          ),
        )
      }
    }
  }
  let arm_pid = match
    self.select_or_request_embed_choice(path_prefix, choice_pid) {
    Err(v) => return Err(v)
    Ok(None) => return Ok(PlanEmbedChoiceNotSource)
    Ok(Some(pid)) => pid
  }
  match self.plan_is_list_like(arm_pid) {
    Err(v) => return Err(v)
    Ok(true) =>
      match sink {
        PlanEmbedActive(act) => {
          let exp = match
            self.expand_plan_source_active_selector(
              act, scope, expr, owner_pkg_id, under_closed, path_prefix,
            ) {
            Err(v) => return Err(v)
            Ok(ok) => ok
          }
          return Ok(PlanEmbedChoiceExpanded(exp))
        }
        PlanEmbedView(vs) => {
          vs.view.sources.push({
            key: path_prefix,
            participant: vs.participant,
            boundary: vs.boundary,
            owner_pkg: owner_pkg_id,
            under_closed,
            scope,
            kind: PlanSourceProjection(expr),
          })
          return Ok(PlanEmbedChoiceExpanded(EmbedNoContribution))
        }
      }
    Ok(false) => ()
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
      match
        self.expand_plan_selected_term_into_view(
          vs.view,
          arm_pid,
          vs.participant,
          plan_encoded_key([path_prefix, "sel"]),
          under_closed,
          Some(scope),
          vs.boundary,
        ) {
        Err(v) => Err(v)
        Ok(flag) => Ok(EmbedExpanded(flag, ContributionNoContribution))
      }
  }
  match expanded {
    Err(v) => Err(v)
    Ok(exp) => Ok(PlanEmbedChoiceExpanded(exp))
  }
}

///|
fn Evaluator::materialize_plan_struct_choice_fork_result(
  self : Evaluator,
  root_ids : Array[Int32],
  req : PlanChoiceRequest,
  host~ : HostBinding? = None,
  replay_ids~ : Array[Int32]? = None,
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
          match replay_ids {
            Some(ids) =>
              self.materialize_plan_mixed_conjunction_result(ids, host~)
            None => self.materialize_struct_result(root_ids, host~)
          }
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
              Ok(ChoiceSourcePlanFound(_)) | Ok(ChoiceSourcePlanPending) =>
                return true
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
                  Ok(ChoiceSourcePlanFound(_)) =>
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
                  Ok(ChoiceSourcePlanPending) =>
                    return Err(
                      bottom_err(Incomplete, "incomplete host projection head"),
                    )
                  Ok(ChoiceSourcePlanNone) => ()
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
  host~ : HostBinding? = None,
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
  let result = self.materialize_struct_result(roots, host~)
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
    PHostSlot(_) =>
      match self.resolve_constraint_head(cur) {
        ConstraintHeadReady(pid) =>
          if pid == cur {
            Ok(true)
          } else {
            self.plan_term_may_fork(pid, visited, depth + 1)
          }
        ConstraintHeadWaiting => Ok(true)
        ConstraintHeadFailed(v) => Err(v)
      }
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
      PHostSlot(_) =>
        match
          self.resolve_constraint_head_at(
            cur,
            structural_target_purpose_tag(purpose),
          ) {
          ConstraintHeadReady(pid) =>
            if pid == cur {
              return StructuralTargetFailed(
                bottom_err(Incomplete, "incomplete host projection head"),
              )
            } else {
              cur_term = pid
              continue
            }
          ConstraintHeadWaiting => return StructuralTargetWaiting
          ConstraintHeadFailed(v) => return StructuralTargetFailed(v)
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
    PHostSlot(_) =>
      match self.resolve_constraint_head_at(pid, "structural_origin") {
        ConstraintHeadReady(pid2) =>
          if pid2 == cur {
            StructuralOriginWaiting
          } else {
            self.resolve_structural_plan_origin(pid2)
          }
        ConstraintHeadWaiting => StructuralOriginWaiting
        ConstraintHeadFailed(v) => StructuralOriginFailed(v)
      }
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
fn projection_stage_after_resolve(
  stage : ProjectionTargetStage,
  next_id : Int32,
) -> ProjectionTargetStage {
  match stage {
    TargetResolved(id) =>
      if id == next_id {
        TargetResolved(next_id)
      } else {
        TargetUnchecked
      }
    TargetUnchecked => TargetUnchecked
  }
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
    PHostSlot(_) =>
      match
        self.resolve_constraint_head_at(
          cur,
          plan_projection_position_key(path, offset),
        ) {
        ConstraintHeadReady(pid) =>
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
              projection_stage_after_resolve(stage, pid),
            )
          }
        ConstraintHeadWaiting => StructuralProjWaiting
        ConstraintHeadFailed(v) => StructuralProjFailed(v)
      }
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
              projection_stage_after_resolve(stage, pid),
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
                  projection_stage_after_resolve(stage, pid),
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
                projection_stage_after_resolve(stage, pid),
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
          let prep_res = self.prepare_plan_instance_roots_typed([cur])
          let request = self.plan_choice_request
          self.plan_choice_request = saved_req
          match request {
            Some(_) => {
              match prep_res {
                PreparedCheckErr(v, _) =>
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
            PreparedCheckPending => return StructuralProjWaiting
            PreparedCheckErr(v, _) => return StructuralProjFailed(v)
            PreparedCheckReady(p) => p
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
          match
            self.resolve_effective_list(
              cur,
              demand=EffectiveListDemandProjectionTarget,
            ) {
            EffectiveListReady(shape) => {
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
            EffectiveListChoice(choice_pid)
            | EffectiveListEquivalent(choice_pid) =>
              self.project_resolved_plan_path_depth(
                choice_pid,
                path,
                offset,
                depth + 1,
                TargetUnchecked,
              )
            EffectiveListNeedChoice(v) => StructuralProjFailed(v)
            EffectiveListFailed(v) => StructuralProjFailed(v)
            EffectiveListWaiting => StructuralProjWaiting
            EffectiveListNotList =>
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
    PList(_)
    | PListTemplate(_, _, _)
    | PListSources(_)
    | PListClosed(_)
    | PListSlice(_, _, _) =>
      match path[offset] {
        PlanPathIndex(idx) =>
          match
            self.resolve_effective_list(
              cur,
              demand=EffectiveListDemandProjectionTarget,
            ) {
            EffectiveListReady(shape) => {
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
            EffectiveListChoice(choice_pid)
            | EffectiveListEquivalent(choice_pid) =>
              self.project_resolved_plan_path_depth(
                choice_pid,
                path,
                offset,
                depth + 1,
                TargetUnchecked,
              )
            EffectiveListNeedChoice(v) => StructuralProjFailed(v)
            EffectiveListFailed(v) => StructuralProjFailed(v)
            EffectiveListWaiting => StructuralProjWaiting
            EffectiveListNotList =>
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

///|
fn Evaluator::plan_slice_expr_supported(
  self : Evaluator,
  plan_id : Int32,
) -> Result[Bool, Value] {
  match
    self.resolve_effective_list(plan_id, demand=EffectiveListDemandSliceOperand) {
    EffectiveListReady(_)
    | EffectiveListChoice(_)
    | EffectiveListEquivalent(_)
    | EffectiveListNeedChoice(_)
    | EffectiveListWaiting => Ok(true)
    EffectiveListFailed(v) => Err(v)
    EffectiveListNotList => Ok(false)
  }
}

///|
priv struct BodyBindingId {
  scope_identity : String
  declaration_index : Int32
  binding_kind : Int32
}

///|
priv enum BodyBindingOrigin {
  BodyLocalLet(BodyBindingId)
  BodyLocalField(BodyBindingId)
  IterationBinding(BodyBindingId)
  LexicalParentBinding
  OrdinaryFieldBinding
  UnknownBinding
}

///|
#derive(Eq)
priv enum BindingDependency {
  Independent
  IterationDependent
  DependencyWaiting
  DependencyUnknown
}

///|
#derive(Eq)
priv enum OptionalPresenceEvidence {
  OptionalAbsent
  OptionalPresent
  OptionalRequiredPresent
  OptionalPresenceWaiting
  OptionalPresenceUnknown
}

///|
priv struct BodyBindingDecl {
  id : BodyBindingId
  name : String
  alias_name : String?
  kind : @syntax.IdentKind
  is_let : Bool
  constraint : @syntax.FieldConstraint
  expr : @syntax.Expr
  lexical : Bool
}

///|
priv struct BodyBindingContext {
  body_key : String
  is_yield_body : Bool
  decls : Array[BodyBindingDecl]
}

///|
priv struct BodyFieldDecision {
  declared_constraint : @syntax.FieldConstraint
  effective_constraint : @syntax.FieldConstraint
  presence : OptionalPresenceEvidence
}

///|
priv struct BodyBindingAnalysis {
  current : BodyBindingContext
  parent_scope : Scope
  dep_cache : Map[String, BindingDependency]
  dep_visiting : Map[String, Bool]
  presence_cache : Map[String, OptionalPresenceEvidence]
  presence_visiting : Map[String, Bool]
  mut evidence_scope : Scope?
  evidence_cache : Map[String, BodyEvidenceCacheEntry]
  evidence_visiting : Map[String, Bool]
}

///|
priv struct BodyExprDeps {
  mut has_iteration : Bool
  lets : Array[BodyBindingId]
}

///|
fn body_binding_kind_code(kind : @syntax.IdentKind) -> Int32 {
  match kind {
    Regular => 1
    Def => 2
    Hidden => 3
    HiddenDef => 4
  }
}

///|
fn body_binding_id_key(id : BodyBindingId) -> String {
  plan_encoded_key([
    id.scope_identity,
    id.declaration_index.to_string(),
    id.binding_kind.to_string(),
  ])
}

///|
fn body_make_binding_id(
  scope_identity : String,
  declaration_index : Int32,
  binding_kind : Int32,
) -> BodyBindingId {
  { scope_identity, declaration_index, binding_kind, }
}

///|
fn body_iteration_binding_id(scope_identity : String) -> BodyBindingId {
  body_make_binding_id(scope_identity, 0, 6)
}

///|
fn build_body_binding_context(
  decls : Array[@syntax.Decl],
  body_key : String,
  is_yield_body : Bool,
) -> BodyBindingContext {
  let out : Array[BodyBindingDecl] = []
  for di, decl in decls {
    match decl {
      Let(name, expr, _) =>
        out.push({
          id: body_make_binding_id(body_key, di, 1),
          name,
          alias_name: None,
          kind: Regular,
          is_let: true,
          constraint: Normal,
          expr,
          lexical: true,
        })
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(name, kind, _) =>
              out.push({
                id: body_make_binding_id(
                  body_key,
                  di,
                  body_binding_kind_code(kind),
                ),
                name,
                alias_name: first.alias_name,
                kind,
                is_let: false,
                constraint: first.constraint,
                expr: rhs,
                lexical: true,
              })
            StringLit(name, _) =>
              if first.alias_name is Some(_) {
                out.push({
                  id: body_make_binding_id(
                    body_key,
                    di,
                    body_binding_kind_code(Regular),
                  ),
                  name,
                  alias_name: first.alias_name,
                  kind: Regular,
                  is_let: false,
                  constraint: first.constraint,
                  expr: rhs,
                  lexical: false,
                })
              }
            DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) => ()
          }
        }
      _ => ()
    }
  }
  { body_key, is_yield_body, decls: out, }
}

///|
fn find_body_decl_by_name(
  ctx : BodyBindingContext,
  name : String,
  kind : @syntax.IdentKind,
) -> BodyBindingDecl? {
  if kind == Regular {
    for d in ctx.decls {
      if d.alias_name is Some(alias_name) && alias_name == name {
        return Some(d)
      }
    }
    for d in ctx.decls {
      if d.is_let && d.name == name {
        return Some(d)
      }
    }
  }
  for d in ctx.decls {
    if !d.is_let && d.lexical && d.kind == kind && d.name == name {
      return Some(d)
    }
  }
  None
}

///|
fn find_body_decl_by_id(
  ctx : BodyBindingContext,
  key : String,
) -> BodyBindingDecl? {
  for d in ctx.decls {
    if body_binding_id_key(d.id) == key {
      return Some(d)
    }
  }
  None
}

///|
fn Evaluator::resolve_body_binding_identity(
  self : Evaluator,
  ctx : BodyBindingContext,
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
) -> Result[BodyBindingOrigin, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match find_body_decl_by_name(ctx, name, kind) {
    Some(d) =>
      return Ok(
        if d.is_let {
          BodyLocalLet(d.id)
        } else {
          BodyLocalField(d.id)
        },
      )
    None => ()
  }
  let mut cur : Scope? = Some(scope)
  while cur is Some(sc) {
    for pair in sc.iteration_bindings {
      if pair.0 == name && kind == Regular {
        return Ok(IterationBinding(body_iteration_binding_id(pair.1)))
      }
    }
    match sc.body_binding_context {
      Some(pctx) =>
        match find_body_decl_by_name(pctx, name, kind) {
          Some(d) =>
            return Ok(
              if d.is_let {
                BodyLocalLet(d.id)
              } else {
                BodyLocalField(d.id)
              },
            )
          None => ()
        }
      None => ()
    }
    if kind == Regular &&
      (
        sc.element_terms.contains(name) ||
        sc.list_consumed_bindings.contains(name)
      ) {
      return Ok(OrdinaryFieldBinding)
    }
    if kind == Regular {
      let mut alias_done = false
      for ab in sc.aliases {
        if !alias_done && ab.name == name {
          alias_done = true
          match ab.target {
            FieldAlias(fscope, tkind, tname) =>
              match fscope.body_binding_context {
                Some(fctx) =>
                  match find_body_decl_by_name(fctx, tname, tkind) {
                    Some(d) =>
                      return Ok(
                        if d.is_let {
                          BodyLocalLet(d.id)
                        } else {
                          BodyLocalField(d.id)
                        },
                      )
                    None => return Ok(OrdinaryFieldBinding)
                  }
                None => return Ok(OrdinaryFieldBinding)
              }
            ExprAlias(_, _) => return Ok(LexicalParentBinding)
            SelfStructAlias(_) | ValueAlias(_) =>
              return Ok(LexicalParentBinding)
          }
        }
      }
      let mut let_found = false
      for lb in sc.lets {
        if !let_found && lb.name == name {
          let_found = true
          return Ok(LexicalParentBinding)
        }
      }
    }
    if scope_has_lexical_field(sc, kind, name) {
      return Ok(OrdinaryFieldBinding)
    }
    if kind == Regular && find_scope_import(sc, name) is Some(_) {
      return Ok(LexicalParentBinding)
    }
    cur = sc.parent
  }
  Ok(UnknownBinding)
}

///|
fn Evaluator::find_body_binding_decl(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  id : BodyBindingId,
) -> (BodyBindingContext, Scope, BodyBindingDecl)? {
  let key = body_binding_id_key(id)
  match find_body_decl_by_id(analysis.current, key) {
    Some(d) => return Some((analysis.current, analysis.parent_scope, d))
    None => ()
  }
  let mut cur : Scope? = Some(analysis.parent_scope)
  while cur is Some(sc) {
    match sc.body_binding_context {
      Some(ctx) =>
        match find_body_decl_by_id(ctx, key) {
          Some(d) => return Some((ctx, sc, d))
          None => ()
        }
      None => ()
    }
    cur = sc.parent
  }
  let _ = self
  None
}

///|
fn body_context_in_yield_context(
  ctx : BodyBindingContext,
  base_scope : Scope,
) -> Bool {
  if ctx.is_yield_body {
    return true
  }
  let mut cur : Scope? = Some(base_scope)
  while cur is Some(sc) {
    match sc.body_binding_context {
      Some(c) => if c.is_yield_body { return true }
      None => ()
    }
    cur = sc.parent
  }
  false
}

///|
fn body_shadow_contains(shadow : Array[String], name : String) -> Bool {
  for s in shadow {
    if s == name {
      return true
    }
  }
  false
}

///|
fn body_push_regular_label_name(
  labels : Array[@syntax.FieldLabel],
  shadow : Array[String],
) -> Unit {
  for lab in labels {
    match lab.label {
      Ident(name, Regular, _) => shadow.push(name)
      _ => ()
    }
  }
}

///|
fn body_push_decl_names(
  decls : Array[@syntax.Decl],
  shadow : Array[String],
) -> Unit {
  for decl in decls {
    match decl {
      Let(name, _, _) => shadow.push(name)
      Field(labels, _, _, _) => body_push_regular_label_name(labels, shadow)
      _ => ()
    }
  }
}

///|
fn body_deps_push_let(deps : BodyExprDeps, id : BodyBindingId) -> Unit {
  let key = body_binding_id_key(id)
  for existing in deps.lets {
    if body_binding_id_key(existing) == key {
      return
    }
  }
  deps.lets.push(id)
}

///|
fn Evaluator::collect_body_clauses_deps(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  clauses : Array[@syntax.Clause],
  shadow : Array[String],
  deps : BodyExprDeps,
  depth : Int32,
) -> Result[Unit, Value] {
  for clause in clauses {
    match clause {
      For(key_opt, val_name, source, _) => {
        match
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            source,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        match key_opt {
          Some(k) => if k != "_" { shadow.push(k) }
          None => ()
        }
        if val_name != "_" {
          shadow.push(val_name)
        }
      }
      If(cond, _) =>
        match
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            cond,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      Let(name, expr, _) => {
        match
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            expr,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        shadow.push(name)
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::collect_body_decls_deps(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  decls : Array[@syntax.Decl],
  shadow : Array[String],
  deps : BodyExprDeps,
  depth : Int32,
) -> Result[Unit, Value] {
  let old_len = shadow.length()
  body_push_decl_names(decls, shadow)
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) => {
        let _ = (attrs, span)
        for lab in labels {
          match lab.label {
            DynamicExpr(e, _) | Pattern(_, e, _) =>
              match
                self.collect_body_expr_deps(
                  analysis,
                  ctx,
                  base_scope,
                  e,
                  shadow,
                  deps,
                  depth + 1,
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
                      self.collect_body_expr_deps(
                        analysis,
                        ctx,
                        base_scope,
                        e,
                        shadow,
                        deps,
                        depth + 1,
                      ) {
                      Err(v) => return Err(v)
                      Ok(_) => ()
                    }
                }
              }
            Ident(_, _, _) | StringLit(_, _) => ()
          }
        }
        match
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            value,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
      Let(_, expr, _) =>
        match
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            expr,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      Embed(expr, _, _) =>
        match
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            expr,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      Comprehension(clauses, body, _) => {
        let clause_len = shadow.length()
        match
          self.collect_body_clauses_deps(
            analysis,
            ctx,
            base_scope,
            clauses,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        match
          self.collect_body_decls_deps(
            analysis,
            ctx,
            base_scope,
            body,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
        while shadow.length() > clause_len {
          ignore(shadow.pop())
        }
      }
      Ellipsis(_) | Attribute(_) => ()
    }
  }
  while shadow.length() > old_len {
    ignore(shadow.pop())
  }
  Ok(())
}

///|
fn Evaluator::collect_body_expr_deps(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  shadow : Array[String],
  deps : BodyExprDeps,
  depth : Int32,
) -> Result[Unit, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match expr {
    Paren(inner, _) =>
      self.collect_body_expr_deps(
        analysis,
        ctx,
        base_scope,
        inner,
        shadow,
        deps,
        depth + 1,
      )
    Ident(name, kind, _) => {
      if kind == Regular && body_shadow_contains(shadow, name) {
        return Ok(())
      }
      match self.resolve_body_binding_identity(ctx, base_scope, name, kind) {
        Err(v) => Err(v)
        Ok(origin) =>
          match origin {
            IterationBinding(id) => {
              let _ = body_binding_id_key(id)
              deps.has_iteration = true
              Ok(())
            }
            BodyLocalLet(id) => {
              body_deps_push_let(deps, id)
              Ok(())
            }
            BodyLocalField(_)
            | LexicalParentBinding
            | OrdinaryFieldBinding
            | UnknownBinding => Ok(())
          }
      }
    }
    Unary(_, inner, _) =>
      self.collect_body_expr_deps(
        analysis,
        ctx,
        base_scope,
        inner,
        shadow,
        deps,
        depth + 1,
      )
    Binary(_, left, right, _) => {
      match
        self.collect_body_expr_deps(
          analysis,
          ctx,
          base_scope,
          left,
          shadow,
          deps,
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      self.collect_body_expr_deps(
        analysis,
        ctx,
        base_scope,
        right,
        shadow,
        deps,
        depth + 1,
      )
    }
    Struct(decls, _) =>
      self.collect_body_decls_deps(
        analysis,
        ctx,
        base_scope,
        decls,
        shadow,
        deps,
        depth + 1,
      )
    List(elems, tail, _, _) => {
      for elem in elems {
        match elem {
          Expr(e) =>
            match
              self.collect_body_expr_deps(
                analysis,
                ctx,
                base_scope,
                e,
                shadow,
                deps,
                depth + 1,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
          Comprehension(clauses, body_expr, _) => {
            let old_len = shadow.length()
            match
              self.collect_body_clauses_deps(
                analysis,
                ctx,
                base_scope,
                clauses,
                shadow,
                deps,
                depth + 1,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
            match
              self.collect_body_expr_deps(
                analysis,
                ctx,
                base_scope,
                body_expr,
                shadow,
                deps,
                depth + 1,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
            while shadow.length() > old_len {
              ignore(shadow.pop())
            }
          }
        }
      }
      match tail {
        Some(t) =>
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            t,
            shadow,
            deps,
            depth + 1,
          )
        None => Ok(())
      }
    }
    Selector(target, _, _) =>
      self.collect_body_expr_deps(
        analysis,
        ctx,
        base_scope,
        target,
        shadow,
        deps,
        depth + 1,
      )
    Index(target, index, _) => {
      match
        self.collect_body_expr_deps(
          analysis,
          ctx,
          base_scope,
          target,
          shadow,
          deps,
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      self.collect_body_expr_deps(
        analysis,
        ctx,
        base_scope,
        index,
        shadow,
        deps,
        depth + 1,
      )
    }
    Slice(target, low, high, _) => {
      match
        self.collect_body_expr_deps(
          analysis,
          ctx,
          base_scope,
          target,
          shadow,
          deps,
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      match low {
        Some(e) =>
          match
            self.collect_body_expr_deps(
              analysis,
              ctx,
              base_scope,
              e,
              shadow,
              deps,
              depth + 1,
            ) {
            Err(v) => return Err(v)
            Ok(_) => ()
          }
        None => ()
      }
      match high {
        Some(e) =>
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            e,
            shadow,
            deps,
            depth + 1,
          )
        None => Ok(())
      }
    }
    Call(callee, args, _) => {
      match
        self.collect_body_expr_deps(
          analysis,
          ctx,
          base_scope,
          callee,
          shadow,
          deps,
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(_) => ()
      }
      for arg in args {
        match
          self.collect_body_expr_deps(
            analysis,
            ctx,
            base_scope,
            arg,
            shadow,
            deps,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      }
      Ok(())
    }
    StringInterp(parts, _) => {
      for part in parts {
        match part {
          Text(_) => ()
          Expr(e) =>
            match
              self.collect_body_expr_deps(
                analysis,
                ctx,
                base_scope,
                e,
                shadow,
                deps,
                depth + 1,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
        }
      }
      Ok(())
    }
    BytesInterp(parts, _) => {
      for part in parts {
        match part {
          BytesChunk(_) => ()
          Expr(e) =>
            match
              self.collect_body_expr_deps(
                analysis,
                ctx,
                base_scope,
                e,
                shadow,
                deps,
                depth + 1,
              ) {
              Err(v) => return Err(v)
              Ok(_) => ()
            }
        }
      }
      Ok(())
    }
    Alias(_, inner, _) =>
      self.collect_body_expr_deps(
        analysis,
        ctx,
        base_scope,
        inner,
        shadow,
        deps,
        depth + 1,
      )
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_) => Ok(())
  }
}

///|
fn Evaluator::classify_body_binding_dependency(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  id : BodyBindingId,
  depth : Int32,
) -> Result[BindingDependency, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if id.binding_kind == 6 {
    return Ok(IterationDependent)
  }
  let key = body_binding_id_key(id)
  match analysis.dep_cache.get(key) {
    Some(cached) => return Ok(cached)
    None => ()
  }
  if analysis.dep_visiting.get(key) is Some(true) {
    return Ok(DependencyUnknown)
  }
  let found = match self.find_body_binding_decl(analysis, id) {
    Some(x) => x
    None => return Ok(DependencyUnknown)
  }
  let (ctx, base_scope, decl) = found
  if !decl.is_let {
    return Ok(Independent)
  }
  analysis.dep_visiting.set(key, true)
  let deps : BodyExprDeps = { has_iteration: false, lets: [], }
  let shadow : Array[String] = []
  match
    self.collect_body_expr_deps(
      analysis,
      ctx,
      base_scope,
      decl.expr,
      shadow,
      deps,
      depth + 1,
    ) {
    Err(v) => {
      analysis.dep_visiting.set(key, false)
      return Err(v)
    }
    Ok(_) => ()
  }
  let mut result : BindingDependency = if deps.has_iteration {
    IterationDependent
  } else {
    Independent
  }
  if result != IterationDependent {
    for dep_id in deps.lets {
      if body_binding_id_key(dep_id) == key {
        analysis.dep_visiting.set(key, false)
        return Err(
          self.eval_bottom_failure(
            StaticReferenceError,
            UndefinedRef,
            "undefined reference `\{decl.name}`",
            span=decl.expr.span(),
          ),
        )
      }
      let dep = match
        self.classify_body_binding_dependency(analysis, dep_id, depth + 1) {
        Err(v) => {
          analysis.dep_visiting.set(key, false)
          return Err(v)
        }
        Ok(d) => d
      }
      match dep {
        IterationDependent => {
          result = IterationDependent
          break
        }
        DependencyWaiting =>
          if result == Independent {
            result = DependencyWaiting
          }
        DependencyUnknown =>
          if result == Independent {
            result = DependencyUnknown
          }
        Independent => ()
      }
    }
  }
  analysis.dep_visiting.set(key, false)
  if result == Independent || result == IterationDependent {
    analysis.dep_cache.set(key, result)
  }
  Ok(result)
}

///|
#cfg(false)
fn body_presence_any(
  a : OptionalPresenceEvidence,
  b : OptionalPresenceEvidence,
) -> OptionalPresenceEvidence {
  match (a, b) {
    (OptionalPresent, _)
    | (OptionalRequiredPresent, _)
    | (_, OptionalPresent)
    | (_, OptionalRequiredPresent) => OptionalPresent
    (OptionalPresenceWaiting, _) | (_, OptionalPresenceWaiting) =>
      OptionalPresenceWaiting
    (OptionalPresenceUnknown, _) | (_, OptionalPresenceUnknown) =>
      OptionalPresenceUnknown
    (OptionalAbsent, OptionalAbsent) => OptionalAbsent
  }
}

///|
fn Evaluator::analyze_body_binding_presence(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  id : BodyBindingId,
  depth : Int32,
) -> Result[OptionalPresenceEvidence, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  if id.binding_kind == 6 {
    return Ok(OptionalAbsent)
  }
  let key = body_binding_id_key(id)
  match analysis.presence_cache.get(key) {
    Some(cached) => return Ok(cached)
    None => ()
  }
  if analysis.presence_visiting.get(key) is Some(true) {
    return Ok(OptionalPresenceUnknown)
  }
  let found = match self.find_body_binding_decl(analysis, id) {
    Some(x) => x
    None => return Ok(OptionalAbsent)
  }
  let (ctx, base_scope, decl) = found
  analysis.presence_visiting.set(key, true)
  let res = if decl.is_let {
    if ctx.is_yield_body {
      match self.classify_body_binding_dependency(analysis, id, depth + 1) {
        Err(v) => {
          analysis.presence_visiting.set(key, false)
          return Err(v)
        }
        Ok(dep) =>
          match dep {
            Independent => OptionalPresent
            IterationDependent => OptionalAbsent
            DependencyWaiting => OptionalPresenceWaiting
            DependencyUnknown => OptionalPresenceUnknown
          }
      }
    } else {
      match
        self.analyze_body_expr_presence(
          analysis,
          ctx,
          base_scope,
          decl.expr,
          depth + 1,
        ) {
        Err(v) => {
          analysis.presence_visiting.set(key, false)
          return Err(v)
        }
        Ok(ev) => ev
      }
    }
  } else if decl.constraint == Optional {
    if !body_context_in_yield_context(ctx, base_scope) {
      OptionalAbsent
    } else {
      match
        self.analyze_body_expr_presence(
          analysis,
          ctx,
          base_scope,
          decl.expr,
          depth + 1,
        ) {
        Err(v) => {
          analysis.presence_visiting.set(key, false)
          return Err(v)
        }
        Ok(ev) => ev
      }
    }
  } else if ctx.is_yield_body {
    OptionalPresent
  } else {
    match
      self.analyze_body_expr_presence(
        analysis,
        ctx,
        base_scope,
        decl.expr,
        depth + 1,
      ) {
      Err(v) => {
        analysis.presence_visiting.set(key, false)
        return Err(v)
      }
      Ok(ev) => ev
    }
  }
  analysis.presence_visiting.set(key, false)
  if res == OptionalPresent ||
    res == OptionalRequiredPresent ||
    res == OptionalAbsent {
    analysis.presence_cache.set(key, res)
  }
  Ok(res)
}

///|
fn Evaluator::collect_body_or_branches(
  self : Evaluator,
  expr : @syntax.Expr,
  out : Array[@syntax.Expr],
) -> Unit {
  match expr {
    Paren(inner, _) => self.collect_body_or_branches(inner, out)
    Binary(Or, left, right, _) => {
      self.collect_body_or_branches(left, out)
      self.collect_body_or_branches(right, out)
    }
    _ => out.push(expr)
  }
}

///|
#cfg(false)
fn Evaluator::analyze_body_expr_presence_legacy(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  depth : Int32,
) -> Result[OptionalPresenceEvidence, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match expr {
    Paren(inner, _) =>
      self.analyze_body_expr_presence(
        analysis,
        ctx,
        base_scope,
        inner,
        depth + 1,
      )
    Ident(name, kind, _) =>
      match self.resolve_body_binding_identity(ctx, base_scope, name, kind) {
        Err(v) => Err(v)
        Ok(origin) =>
          match origin {
            BodyLocalLet(id) | BodyLocalField(id) =>
              self.analyze_body_binding_presence(analysis, id, depth + 1)
            IterationBinding(id) => {
              let _ = body_binding_id_key(id)
              Ok(OptionalAbsent)
            }
            LexicalParentBinding | OrdinaryFieldBinding | UnknownBinding =>
              Ok(OptionalAbsent)
          }
      }
    Selector(target, _, _) =>
      match
        self.analyze_body_expr_presence(
          analysis,
          ctx,
          base_scope,
          target,
          depth + 1,
        ) {
        Err(v) => Err(v)
        Ok(OptionalPresent) | Ok(OptionalRequiredPresent) => Ok(OptionalPresent)
        Ok(other) =>
          match other {
            OptionalPresenceWaiting => Ok(OptionalPresenceWaiting)
            OptionalPresenceUnknown => Ok(OptionalPresenceUnknown)
            OptionalAbsent | OptionalPresent | OptionalRequiredPresent =>
              Ok(OptionalAbsent)
          }
      }
    Index(target, index, _) =>
      match unwrap_plan_parens(index) {
        String(_, _) =>
          match
            self.analyze_body_expr_presence(
              analysis,
              ctx,
              base_scope,
              target,
              depth + 1,
            ) {
            Err(v) => Err(v)
            Ok(OptionalPresent) | Ok(OptionalRequiredPresent) =>
              Ok(OptionalPresent)
            Ok(other) =>
              match other {
                OptionalPresenceWaiting => Ok(OptionalPresenceWaiting)
                OptionalPresenceUnknown => Ok(OptionalPresenceUnknown)
                OptionalAbsent | OptionalPresent | OptionalRequiredPresent =>
                  Ok(OptionalAbsent)
              }
          }
        _ => Ok(OptionalAbsent)
      }
    Binary(And, left, right, _) => {
      let l = match
        self.analyze_body_expr_presence(
          analysis,
          ctx,
          base_scope,
          left,
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(e) => e
      }
      let r = match
        self.analyze_body_expr_presence(
          analysis,
          ctx,
          base_scope,
          right,
          depth + 1,
        ) {
        Err(v) => return Err(v)
        Ok(e) => e
      }
      Ok(body_presence_any(l, r))
    }
    Binary(Or, _, _, _) => {
      let branches : Array[@syntax.Expr] = []
      self.collect_body_or_branches(expr, branches)
      let mut any_present = false
      let mut waiting = false
      let mut unknown = false
      let mut count = 0
      for branch in branches {
        if unwrap_plan_parens(branch) is Bottom(_) {
          continue
        }
        count += 1
        let ev = match
          self.analyze_body_expr_presence(
            analysis,
            ctx,
            base_scope,
            branch,
            depth + 1,
          ) {
          Err(v) => return Err(v)
          Ok(e) => e
        }
        match ev {
          OptionalPresent | OptionalRequiredPresent => any_present = true
          OptionalAbsent => return Ok(OptionalAbsent)
          OptionalPresenceWaiting => waiting = true
          OptionalPresenceUnknown => unknown = true
        }
      }
      if count == 0 {
        Ok(OptionalAbsent)
      } else if waiting {
        Ok(OptionalPresenceWaiting)
      } else if unknown {
        Ok(OptionalPresenceUnknown)
      } else if any_present {
        Ok(OptionalPresent)
      } else {
        Ok(OptionalAbsent)
      }
    }
    Alias(_, inner, _) =>
      self.analyze_body_expr_presence(
        analysis,
        ctx,
        base_scope,
        inner,
        depth + 1,
      )
    Unary(_, _, _)
    | Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_)
    | StringInterp(_, _)
    | BytesInterp(_, _)
    | Binary(_, _, _, _)
    | Struct(_, _)
    | List(_, _, _, _)
    | Slice(_, _, _, _)
    | Call(_, _, _) => Ok(OptionalAbsent)
  }
}

///|
fn Evaluator::resolve_body_field_presence(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  label : @syntax.FieldLabel,
  rhs : @syntax.Expr,
  decl_index : Int32,
) -> Result[OptionalPresenceEvidence, Value] {
  if label.constraint != Optional {
    return Ok(OptionalPresent)
  }
  if !body_context_in_yield_context(ctx, base_scope) {
    return Ok(OptionalAbsent)
  }
  match label.label {
    Ident(_, kind, _) if kind != Regular => Ok(OptionalAbsent)
    Ident(_, _, _) | StringLit(_, _) => {
      let id = body_make_binding_id(
        ctx.body_key,
        decl_index,
        body_binding_kind_code(Regular),
      )
      let key = body_binding_id_key(id)
      if find_body_decl_by_id(ctx, key) is Some(_) {
        return self.analyze_body_binding_presence(analysis, id, 0)
      }
      self.analyze_body_expr_presence(analysis, ctx, base_scope, rhs, 0)
    }
    DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) =>
      self.analyze_body_expr_presence(analysis, ctx, base_scope, rhs, 0)
  }
}

///|
fn Evaluator::compute_body_field_decisions(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  decls : Array[@syntax.Decl],
) -> Result[Map[Int32, BodyFieldDecision], Value] {
  let out : Map[Int32, BodyFieldDecision] = Map([])
  let in_yield = body_context_in_yield_context(ctx, base_scope)
  if in_yield {
    let sc = self.new_scope(Some(base_scope))
    sc.owner_pkg_id = base_scope.owner_pkg_id
    sc.body_binding_context = Some(ctx)
    let scoped : Array[ScopedDecl] = []
    let cursor : Ref[Int32] = { val: 0, }
    register_decls_scoped(ev=Some(self), sc, sc, decls, scoped, true, cursor)
    analysis.evidence_scope = Some(sc)
  }
  for di, decl in decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
          let presence = match
            self.resolve_body_field_presence(
              analysis, ctx, base_scope, first, rhs, di,
            ) {
            Err(v) => return Err(v)
            Ok(p) => p
          }
          let effective : @syntax.FieldConstraint = if first.constraint ==
            Optional &&
            in_yield {
            match presence {
              OptionalPresent => Normal
              OptionalRequiredPresent => Required
              _ => first.constraint
            }
          } else {
            first.constraint
          }
          out.set(di, {
            declared_constraint: first.constraint,
            effective_constraint: effective,
            presence,
          })
        }
      _ => ()
    }
  }
  Ok(out)
}

///|
fn embed_make_recipe(
  scope : Scope,
  target : @syntax.Expr,
  demand : OperandDemand,
) -> EmbedOperandRecipe {
  {
    original_operand: target,
    boundary: plan_expr_result_boundary(scope, target),
    demand,
    span: Some(target.span()),
  }
}

///|
fn embed_parsed_push_seg(
  parsed : PlanEmbedParsed,
  seg : PlanEmbedPathSeg,
  recipe : EmbedOperandRecipe?,
) -> Unit {
  parsed.path.push(seg)
  parsed.recipes.push(recipe)
}

///|
fn plan_result_boundary_tag(boundary : PlanResultBoundary) -> String {
  match boundary {
    BoundaryOrdinary => "ordinary"
    BoundaryBuiltinAnd => "builtin_and"
  }
}

///|
fn plan_operand_demand_tag(demand : OperandDemand) -> String {
  match demand {
    OperandConstraint => "constraint"
    OperandFinalValue => "final"
    OperandEmbed => "embed"
    OperandFieldBinding => "field"
    OperandLetBinding => "let"
    OperandSelector => "selector"
    OperandIndex => "index"
    OperandSlice => "slice"
    OperandIteration => "iteration"
    OperandBuiltinListArgument => "listarg"
  }
}

///|
fn plan_embed_recipe_signature(r : EmbedOperandRecipe) -> String {
  let span_key = match r.span {
    Some(sp) =>
      sp.start.offset.to_string() +
      ":" +
      sp.end.offset.to_string() +
      ":" +
      sp.start.line.to_string() +
      ":" +
      sp.start.column.to_string()
    None => ""
  }
  plan_encoded_key([
    plan_result_boundary_tag(r.boundary),
    plan_operand_demand_tag(r.demand),
    span_key,
    @syntax.format_expr(r.original_operand),
  ])
}

///|
fn plan_embed_recipes_signature(recipes : Array[EmbedOperandRecipe?]) -> String {
  let parts : Array[String] = ["R", recipes.length().to_string()]
  for item in recipes {
    match item {
      Some(r) => parts.push(plan_embed_recipe_signature(r))
      None => parts.push("-")
    }
  }
  plan_encoded_key(parts)
}

///|
fn embed_desc_recipe_at(
  desc : PlanEmbedSourceDesc,
  path_idx : Int32,
) -> EmbedOperandRecipe? {
  if path_idx >= 0 && path_idx < desc.recipes.length() {
    desc.recipes[path_idx]
  } else {
    None
  }
}

///|
fn body_field_decision_is_promoted(d : BodyFieldDecision) -> Bool {
  d.declared_constraint == Optional &&
  (d.presence == OptionalPresent || d.presence == OptionalRequiredPresent) &&
  d.effective_constraint != Optional
}

///|
priv enum BodyReferenceEvidence {
  ReferencePresent
  ReferenceAbsent
  ReferenceUnknown
}

///|
priv struct BodyEvidenceCacheEntry {
  reference : BodyReferenceEvidence
  required : Bool
}

///|
priv enum BodyConstraintState {
  ConstraintLive
  ConstraintDead(Value)
  ConstraintUndetermined
}

///|
priv enum CandidateDisposition {
  CandidateLive
  CandidateDead(Value)
  CandidateWaiting
  CandidateReject(Value)
  CandidateFatal(Value)
}

///|
priv struct BodyConstraintEvidence {
  reference : BodyReferenceEvidence
  liveness : BodyConstraintState
  required : Bool
}

///|
priv enum BodyEvidenceOutcome {
  EvidenceReady(BodyConstraintEvidence)
  EvidenceWaiting
  EvidenceFailed(Value)
}

///|
priv enum BodyEvidencePurpose {
  PresenceRoot
  ProjectionTarget
  ProjectionSegment
  DisjunctionCandidate
  ConjunctionMember
}

///|
priv enum BodyProjectionSegment {
  BodyField(@syntax.IdentKind, String)
  BodyStringIndex(String)
  BodyDynamicIndex(@syntax.Expr)
  BodyNumericIndex(Int32)
}

///|
priv enum BodyProjectionSourceOutcome {
  BodySourcePresent(Bool)
  BodySourceAbsent
  BodySourceWaiting
  BodySourceUnknown
}

///|
priv enum BodyProjectionKeyOutcome {
  BodyKeyField(FieldKey)
  BodyKeyAbsent
  BodyKeyWaiting
}

///|
priv enum BodyEvidenceEvalResult {
  BodyEvalReady(Value)
  BodyEvalWaiting
  BodyEvalFailed(Value)
}

///|
fn body_evidence_purpose_tag(purpose : BodyEvidencePurpose) -> String {
  match purpose {
    PresenceRoot => "root"
    ProjectionTarget => "ptarget"
    ProjectionSegment => "pseg"
    DisjunctionCandidate => "or"
    ConjunctionMember => "and"
  }
}

///|
fn body_evidence_ready_with(
  reference : BodyReferenceEvidence,
  required : Bool,
) -> BodyEvidenceOutcome {
  EvidenceReady({ reference, liveness: ConstraintLive, required, })
}

///|
fn body_evidence_ready(
  reference : BodyReferenceEvidence,
) -> BodyEvidenceOutcome {
  body_evidence_ready_with(reference, false)
}

///|
fn body_evidence_expr_key(
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  purpose : BodyEvidencePurpose,
) -> String {
  plan_encoded_key([
    ctx.body_key,
    base_scope.id.to_string(),
    body_evidence_purpose_tag(purpose),
    @syntax.format_expr(expr),
  ])
}

///|
fn body_evidence_strip_default(expr : @syntax.Expr) -> @syntax.Expr {
  match unwrap_plan_parens(expr) {
    Unary(Default, inner, _) => body_evidence_strip_default(inner)
    Alias(_, inner, _) => body_evidence_strip_default(inner)
    other => other
  }
}

///|
fn body_evidence_always_live(expr : @syntax.Expr) -> Bool {
  match body_evidence_strip_default(expr) {
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _) => true
    _ => false
  }
}

///|
fn Evaluator::classify_candidate_failures(
  self : Evaluator,
  failures : Array[EvalFailure],
  original : Value,
) -> CandidateDisposition {
  let _ = self
  let mut dead = false
  let mut waiting = false
  for f in failures {
    let _ = (f.origin_span, f.origin_binding, f.origin_slot)
    match f.cause {
      ResourceFailure | MatcherFatal => return CandidateFatal(original)
      StaticReferenceError => return CandidateReject(original)
      InvalidOperand =>
        if failure_requires_global_rejection(f) {
          return CandidateReject(original)
        } else {
          dead = true
        }
      NonConcreteOperation =>
        if failure_requires_global_rejection(f) {
          return CandidateReject(original)
        } else if f.container_depth <= 1 {
          dead = true
        }
      NonConcreteInterpolation | MissingProjection | AbsentOptionalRead =>
        if f.container_depth <= 1 {
          dead = true
        }
      ConstraintConflict | AmbiguousChoice => dead = true
      UnresolvedDependency => waiting = true
      OtherFailure => if f.container_depth <= 1 { dead = true }
    }
  }
  if dead {
    CandidateDead(original)
  } else if waiting {
    CandidateWaiting
  } else {
    CandidateLive
  }
}

///|
fn body_evidence_combine_and(
  l : BodyEvidenceOutcome,
  r : BodyEvidenceOutcome,
) -> BodyEvidenceOutcome {
  match (l, r) {
    (EvidenceFailed(v), _) | (_, EvidenceFailed(v)) => EvidenceFailed(v)
    (EvidenceReady(a), EvidenceReady(b)) => {
      let required = a.required || b.required
      match (a.reference, b.reference) {
        (ReferencePresent, _) | (_, ReferencePresent) =>
          body_evidence_ready_with(ReferencePresent, required)
        (ReferenceUnknown, _) | (_, ReferenceUnknown) =>
          body_evidence_ready_with(ReferenceUnknown, required)
        _ => body_evidence_ready_with(ReferenceAbsent, required)
      }
    }
    (EvidenceWaiting, EvidenceReady(b)) =>
      match b.reference {
        ReferencePresent =>
          body_evidence_ready_with(ReferencePresent, b.required)
        _ => EvidenceWaiting
      }
    (EvidenceReady(a), EvidenceWaiting) =>
      match a.reference {
        ReferencePresent =>
          body_evidence_ready_with(ReferencePresent, a.required)
        _ => EvidenceWaiting
      }
    (EvidenceWaiting, EvidenceWaiting) => EvidenceWaiting
  }
}

///|
fn Evaluator::body_evidence_eval_outcome(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
) -> EvalOutcome {
  let saved_pending = self.plan_pending
  let saved_req = self.plan_choice_request
  let saved_sel = self.plan_choice_selection
  let saved_active = self.plan_active_instance_id
  let saved_eval_depth = self.plan_eval_depth
  let saved_pkg = self.current_pkg_id
  let saved_host_len = self.host_frames.length()
  self.plan_pending = false
  self.plan_choice_request = None
  let (outcome, trapped) = self.budget.with_matcher_fatal_trap(fn() {
    self.eval_expr_outcome(scope, expr, Ordinary, CandidateViability)
  })
  let hit_pending = self.plan_pending
  self.plan_pending = saved_pending
  self.plan_choice_request = saved_req
  self.plan_choice_selection = saved_sel
  self.plan_active_instance_id = saved_active
  self.plan_eval_depth = saved_eval_depth
  self.current_pkg_id = saved_pkg
  while self.host_frames.length() > saved_host_len {
    ignore(self.host_frames.pop())
  }
  if !trapped.is_empty() {
    let fatal = Bottom(pick_trapped_fatal(trapped))
    self.record_value_failures(fatal, MatcherFatal)
    return EvalFatal(fatal)
  }
  if hit_pending {
    return EvalWaiting
  }
  outcome
}

///|
fn Evaluator::body_evidence_eval_expr(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
) -> BodyEvidenceEvalResult {
  match self.body_evidence_eval_outcome(scope, expr) {
    EvalReady(v) => BodyEvalReady(v)
    EvalWaiting => BodyEvalWaiting
    EvalFailed(failures) =>
      BodyEvalFailed(self.eval_outcome_to_value(EvalFailed(failures)))
    EvalFatal(v) => BodyEvalFailed(v)
  }
}

///|
fn Evaluator::body_evidence_branch_liveness(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  expr : @syntax.Expr,
) -> Result[BodyConstraintState, Value] {
  let stripped = body_evidence_strip_default(expr)
  match stripped {
    Bottom(_) =>
      return Ok(ConstraintDead(bottom_err(ValueConflict, "explicit bottom")))
    _ => ()
  }
  if body_evidence_always_live(stripped) {
    return Ok(ConstraintLive)
  }
  let scope = match analysis.evidence_scope {
    Some(s) => s
    None => analysis.parent_scope
  }
  match self.body_evidence_eval_outcome(scope, stripped) {
    EvalWaiting => Ok(ConstraintUndetermined)
    EvalFatal(v) => Err(v)
    EvalReady(_) => Ok(ConstraintLive)
    EvalFailed(failures) => {
      let original = self.eval_outcome_to_value(EvalFailed(failures))
      match self.classify_candidate_failures(failures, original) {
        CandidateLive => Ok(ConstraintLive)
        CandidateDead(v) => Ok(ConstraintDead(v))
        CandidateWaiting => Ok(ConstraintUndetermined)
        CandidateReject(v) | CandidateFatal(v) => Err(v)
      }
    }
  }
}

///|
fn body_collect_projection_segments(
  expr : @syntax.Expr,
  out : Array[BodyProjectionSegment],
) -> @syntax.Expr {
  match expr {
    Paren(inner, _) => body_collect_projection_segments(inner, out)
    Alias(_, inner, _) => body_collect_projection_segments(inner, out)
    Selector(target, label, _) => {
      let root = body_collect_projection_segments(target, out)
      match label {
        Ident(name, kind) => out.push(BodyField(kind, name))
        StringLit(name) => out.push(BodyStringIndex(name))
      }
      root
    }
    Index(target, index, _) => {
      let root = body_collect_projection_segments(target, out)
      let seg = match unwrap_plan_parens(index) {
        String(name, _) => BodyStringIndex(name)
        Int(raw, _) => {
          let idx : Int32 = @string.from_str(raw) catch { _ => -1 }
          if idx >= 0 {
            BodyNumericIndex(idx)
          } else {
            BodyDynamicIndex(index)
          }
        }
        _ => BodyDynamicIndex(index)
      }
      out.push(seg)
      root
    }
    _ => expr
  }
}

///|
fn Evaluator::body_collect_source_value_errors(
  self : Evaluator,
  value : Value,
  out : Array[CueError],
  depth : Int32,
  max_depth : Int32,
) -> Unit {
  if depth > max_depth {
    out.push(
      CueError::new(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
    return
  }
  match value {
    Bottom(errs) =>
      for err in errs {
        out.push(err)
      }
    Struct(s) => {
      match check_struct_closedness(s, self.budget) {
        Bottom(errs) =>
          for err in errs {
            out.push(err)
          }
        _ => ()
      }
      for f in s.fields {
        if f.constraint != Optional {
          self.body_collect_source_value_errors(
            f.value,
            out,
            depth + 1,
            max_depth,
          )
        }
      }
    }
    List(l) => {
      for elem in l.elems {
        self.body_collect_source_value_errors(elem, out, depth + 1, max_depth)
      }
      match l.tail {
        Some(tail) =>
          self.body_collect_source_value_errors(tail, out, depth + 1, max_depth)
        None => ()
      }
    }
    Constrained(inner, _) =>
      self.body_collect_source_value_errors(inner, out, depth + 1, max_depth)
    Disjunction(_) => ()
    _ => ()
  }
}

///|
fn Evaluator::body_projection_expr_eligible(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  visited : Array[String],
  depth : Int32,
) -> Result[Bool, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match expr {
    Paren(inner, _) | Alias(_, inner, _) | Unary(Default, inner, _) =>
      self.body_projection_expr_eligible(scope, inner, visited, depth + 1)
    Struct(_, _) => Ok(true)
    Ident(name, kind, _) => {
      if kind == Regular && name == "_" && !is_bound_in_scope(scope, name, kind) {
        return Ok(true)
      }
      let mut cur : Scope? = Some(scope)
      while cur is Some(sc) {
        if kind == Regular {
          for ab in sc.aliases {
            if ab.name == name {
              match ab.target {
                ExprAlias(target_scope, texpr) => {
                  let key = "E:" + plan_encoded_key([sc.id.to_string(), name])
                  if visited.contains(key) {
                    return Ok(false)
                  }
                  let next_visited = visited.copy()
                  next_visited.push(key)
                  return self.body_projection_expr_eligible(
                    target_scope,
                    texpr,
                    next_visited,
                    depth + 1,
                  )
                }
                _ => return Ok(false)
              }
            }
          }
          for lb in sc.lets {
            if lb.name == name {
              let key = "L:" + plan_encoded_key([sc.id.to_string(), name])
              if visited.contains(key) {
                return Ok(false)
              }
              let next_visited = visited.copy()
              next_visited.push(key)
              return self.body_projection_expr_eligible(
                lb.decl_scope,
                lb.expr,
                next_visited,
                depth + 1,
              )
            }
          }
          match sc.body_binding_context {
            Some(bctx) =>
              match find_body_decl_by_name(bctx, name, kind) {
                Some(d) => {
                  if !d.is_let && d.constraint == Optional {
                    return Ok(false)
                  }
                  let key = "B:" +
                    plan_encoded_key([
                      sc.id.to_string(),
                      body_binding_id_key(d.id),
                    ])
                  if visited.contains(key) {
                    return Ok(false)
                  }
                  let next_visited = visited.copy()
                  next_visited.push(key)
                  return self.body_projection_expr_eligible(
                    sc,
                    d.expr,
                    next_visited,
                    depth + 1,
                  )
                }
                None => ()
              }
            None => ()
          }
        }
        if scope_has_lexical_field(sc, kind, name) {
          match find_field_group(sc, kind, name) {
            Some(fg) =>
              if fg.constraint == Optional {
                return Ok(false)
              } else {
                let key = "F:" +
                  plan_encoded_key([
                    sc.id.to_string(),
                    field_key_cache_key(
                      FieldKey::new(kind, name, sc.owner_pkg_id),
                    ),
                  ])
                if visited.contains(key) {
                  return Ok(false)
                }
                let next_visited = visited.copy()
                next_visited.push(key)
                for entry in fg.entries {
                  match entry.payload {
                    FieldExpr(e) =>
                      match
                        self.body_projection_expr_eligible(
                          entry.scope,
                          e,
                          next_visited,
                          depth + 1,
                        ) {
                        Err(v) => return Err(v)
                        Ok(true) => ()
                        Ok(false) => return Ok(false)
                      }
                    FieldValue(v, _, _) =>
                      match v {
                        Struct(_) | Top => ()
                        _ => return Ok(false)
                      }
                  }
                }
                return Ok(true)
              }
            None => return Ok(false)
          }
        }
        cur = sc.parent
      }
      Ok(false)
    }
    _ => Ok(false)
  }
}

///|
fn Evaluator::body_projection_entry_eligible(
  self : Evaluator,
  entry : FieldEntry,
  depth : Int32,
) -> Result[Bool, Value] {
  match entry.payload {
    FieldExpr(expr) =>
      self.body_projection_expr_eligible(entry.scope, expr, [], depth + 1)
    FieldValue(value, _, _) =>
      match value {
        Struct(_) | Top => Ok(true)
        _ => Ok(false)
      }
  }
}

///|
fn Evaluator::body_projection_eligible_entries(
  self : Evaluator,
  group : FieldGroup,
  depth : Int32,
) -> Result[Array[FieldEntry]?, Value] {
  let out : Array[FieldEntry] = []
  for entry in group.entries {
    match self.body_projection_entry_eligible(entry, depth + 1) {
      Err(v) => return Err(v)
      Ok(true) => out.push(entry)
      Ok(false) => ()
    }
  }
  if out.is_empty() {
    Ok(None)
  } else {
    Ok(Some(out))
  }
}

///|
fn Evaluator::body_projection_filtered_slot_term(
  self : Evaluator,
  prep : PreparedInstance,
  group : FieldGroup,
  entries : Array[FieldEntry],
) -> ProjectionResult {
  let filtered : FieldGroup = {
    name: group.name,
    kind: group.kind,
    constraint: group.constraint,
    entries,
    state: Unstarted,
    plan_ctx_id: 0,
    plan_slot_idx: -1,
  }
  self.plan_slot_group_entries_terms(filtered, Some(prep.id), false)
}

///|
priv enum PreparedTargetOutcome {
  PreparedTargetPresent(Bool)
  PreparedTargetAbsent
  PreparedTargetWaiting
  PreparedTargetFailed(Value)
}

///|
priv enum SourceErrorVerdict {
  SourceErrorFatal(Value)
  SourceErrorConflict
  SourceErrorDeferred
}

///|
priv struct SourceConsistencyFacts {
  conflicts : Array[EvalFailure]
  deferred_reads : Array[EvalFailure]
  pending : Bool
  fatal : Value?
}

///|
priv enum TargetPresenceOrigin {
  NoTarget
  OptionalOnly
  StaticTarget
  ActiveRegularTarget
  ActiveRequiredTarget
  UndeterminedTarget
}

///|
priv enum TargetEvidenceOutcome {
  TargetEvidencePresent(Bool)
  TargetEvidenceAbsent
  TargetEvidenceWaiting
  TargetEvidenceFailed(Value)
}

///|
fn Evaluator::classify_source_error_verdict(
  self : Evaluator,
  errs : Array[CueError],
) -> SourceErrorVerdict {
  if errs.is_empty() {
    return SourceErrorDeferred
  }
  let mut conflict = false
  let mut fatal = false
  let failures = self.eval_failures_of_errors(errs)
  for f in failures {
    match f.cause {
      ResourceFailure | MatcherFatal | StaticReferenceError => fatal = true
      InvalidOperand =>
        if failure_requires_global_rejection(f) {
          fatal = true
        } else {
          conflict = true
        }
      NonConcreteOperation =>
        if failure_requires_global_rejection(f) {
          fatal = true
        }
      ConstraintConflict => conflict = true
      MissingProjection
      | AbsentOptionalRead
      | NonConcreteInterpolation
      | UnresolvedDependency
      | AmbiguousChoice
      | OtherFailure => ()
    }
  }
  if fatal {
    SourceErrorFatal(Bottom(dedup_sorted_errors(errs)))
  } else if conflict {
    SourceErrorConflict
  } else {
    SourceErrorDeferred
  }
}

///|
fn Evaluator::collect_source_consistency(
  self : Evaluator,
  prep : PreparedInstance,
  demand~ : EvalDemand = SourceConsistency,
) -> SourceConsistencyFacts {
  let conflicts : Array[EvalFailure] = []
  let deferred : Array[EvalFailure] = []
  let mut pending = false
  let mut fatal_found = false
  let mut collected : Array[CueError] = []
  if demand == SourceConsistency {
    match self.force_prepared_instance(prep) {
      PlanPending => pending = true
      PlanReady(v, _) => {
        let errs : Array[CueError] = []
        let max_depth = self.budget.limits().max_depth
        self.body_collect_source_value_errors(v, errs, 0, max_depth)
        collected = errs
        let failures = self.eval_failures_of_errors(errs)
        for f in failures {
          match f.cause {
            ResourceFailure | MatcherFatal | StaticReferenceError =>
              fatal_found = true
            InvalidOperand =>
              if failure_requires_global_rejection(f) {
                fatal_found = true
              } else {
                conflicts.push(f)
              }
            NonConcreteOperation =>
              if failure_requires_global_rejection(f) {
                fatal_found = true
              } else {
                deferred.push(f)
              }
            ConstraintConflict => conflicts.push(f)
            MissingProjection
            | AbsentOptionalRead
            | NonConcreteInterpolation
            | UnresolvedDependency
            | AmbiguousChoice
            | OtherFailure => deferred.push(f)
          }
        }
      }
    }
  }
  let fatal = if fatal_found {
    Some(Bottom(dedup_sorted_errors(collected)))
  } else {
    None
  }
  { conflicts, deferred_reads: deferred, pending, fatal, }
}

///|
fn target_presence_origin_from(
  slot_groups : Array[FieldGroup],
  slot_index : Map[String, Int32],
  slot_evidence : Array[SlotEvidence],
  field_key : FieldKey,
) -> TargetPresenceOrigin {
  let key_text = field_key_cache_key(field_key)
  let si = match slot_index.get(key_text) {
    Some(si) => si
    None => return NoTarget
  }
  if si < 0 || si >= slot_groups.length() {
    return NoTarget
  }
  let group = slot_groups[si]
  let mut has_static = false
  let mut has_active_regular = false
  let mut has_active_required = false
  let mut has_any = false
  if si < slot_evidence.length() {
    let slot = slot_evidence[si]
    for c in slot.contributions {
      if c.field_key.kind != field_key.kind ||
        c.field_key.name != field_key.name {
        continue
      }
      has_any = true
      match c.origin {
        StaticDeclaration | ExternalContribution | EmbeddedContribution =>
          if !c.dynamic_key &&
            !c.pattern_generated &&
            (
              c.effective_constraint != Optional ||
              c.declared_constraint != Optional
            ) {
            has_static = true
          }
        ActiveYield =>
          if !c.dynamic_key && !c.pattern_generated {
            match c.effective_constraint {
              Required => has_active_required = true
              Normal => has_active_regular = true
              Optional => ()
            }
          }
        DynamicLabel | PatternContribution => ()
      }
    }
  }
  if has_active_required {
    return ActiveRequiredTarget
  }
  if has_active_regular {
    return ActiveRegularTarget
  }
  if group.constraint == Optional {
    return OptionalOnly
  }
  if has_static {
    return StaticTarget
  }
  if has_any {
    return NoTarget
  }
  if group.entries.is_empty() {
    NoTarget
  } else {
    UndeterminedTarget
  }
}

///|
fn Evaluator::resolve_target_presence_origin(
  self : Evaluator,
  prep : PreparedInstance,
  field_key : FieldKey,
) -> TargetPresenceOrigin {
  let _ = self
  target_presence_origin_from(
    prep.slot_groups,
    prep.slot_index,
    prep.slot_evidence,
    field_key,
  )
}

///|
fn Evaluator::query_static_target_evidence(
  self : Evaluator,
  prep : PreparedInstance,
  target : FieldKey,
  demand : EvalDemand,
  facts : SourceConsistencyFacts,
) -> TargetEvidenceOutcome {
  let has_deferred_reads = !facts.deferred_reads.is_empty()
  let outcome = self.query_prepared_target(prep, target, demand)
  if has_deferred_reads {
    match outcome {
      PreparedTargetAbsent => TargetEvidenceAbsent
      PreparedTargetWaiting => TargetEvidenceWaiting
      PreparedTargetFailed(v) =>
        match self.body_projection_failure_outcome(v) {
          Err(e) => TargetEvidenceFailed(e)
          Ok(_) => TargetEvidenceAbsent
        }
      PreparedTargetPresent(required) => TargetEvidencePresent(required)
    }
  } else {
    match outcome {
      PreparedTargetAbsent => TargetEvidenceAbsent
      PreparedTargetWaiting => TargetEvidenceWaiting
      PreparedTargetFailed(v) =>
        match self.body_projection_failure_outcome(v) {
          Err(e) => TargetEvidenceFailed(e)
          Ok(_) => TargetEvidenceAbsent
        }
      PreparedTargetPresent(required) => TargetEvidencePresent(required)
    }
  }
}

///|
fn Evaluator::query_active_target_evidence(
  self : Evaluator,
  prep : PreparedInstance,
  target : FieldKey,
  demand : EvalDemand,
) -> TargetEvidenceOutcome {
  let key_text = field_key_cache_key(target)
  let si = match prep.slot_index.get(key_text) {
    Some(si) => si
    None => return TargetEvidenceAbsent
  }
  let group = prep.slot_groups[si]
  let origin_required = group.constraint == Required
  if demand == ProjectionAvailability {
    return TargetEvidencePresent(origin_required)
  }
  match self.query_prepared_target(prep, target, ProjectionRead) {
    PreparedTargetAbsent => TargetEvidenceAbsent
    PreparedTargetWaiting => TargetEvidenceWaiting
    PreparedTargetFailed(v) => TargetEvidenceFailed(v)
    PreparedTargetPresent(required) =>
      TargetEvidencePresent(required || origin_required)
  }
}

///|
fn Evaluator::resolve_target_evidence(
  self : Evaluator,
  prep : PreparedInstance,
  target : FieldKey,
  demand : EvalDemand,
) -> TargetEvidenceOutcome {
  self.resolve_target_evidence_with_override(prep, target, demand, false)
}

///|
fn Evaluator::resolve_target_evidence_with_override(
  self : Evaluator,
  prep : PreparedInstance,
  target : FieldKey,
  demand : EvalDemand,
  active_override : Bool,
) -> TargetEvidenceOutcome {
  let facts = self.collect_source_consistency(prep)
  if facts.pending {
    return TargetEvidenceWaiting
  }
  match facts.fatal {
    Some(v) => return TargetEvidenceFailed(v)
    None => ()
  }
  let origin = self.resolve_target_presence_origin(prep, target)
  match origin {
    NoTarget | OptionalOnly => TargetEvidenceAbsent
    UndeterminedTarget => TargetEvidenceWaiting
    StaticTarget =>
      if active_override {
        self.query_active_target_evidence(prep, target, demand)
      } else if !facts.conflicts.is_empty() {
        TargetEvidenceAbsent
      } else {
        self.query_static_target_evidence(prep, target, demand, facts)
      }
    ActiveRegularTarget | ActiveRequiredTarget =>
      self.query_active_target_evidence(prep, target, demand)
  }
}

///|
fn Evaluator::collect_prepared_slot_deps(
  self : Evaluator,
  prep : PreparedInstance,
  group : FieldGroup,
  owner_slot : Int32,
  out : Map[Int32, Bool],
) -> Result[Unit, Value] {
  for entry in group.entries {
    match entry.payload {
      FieldExpr(expr) =>
        match
          self.collect_plan_dep_slots(
            entry.scope,
            expr,
            prep.slot_index,
            prep.plan_scope_ids,
            out,
            owner_slot~,
          ) {
          Err(v) => return Err(v)
          Ok(_) => ()
        }
      FieldValue(_, _, _) => ()
    }
  }
  Ok(())
}

///|
fn Evaluator::query_prepared_target(
  self : Evaluator,
  prep : PreparedInstance,
  field_key : FieldKey,
  demand : EvalDemand,
) -> PreparedTargetOutcome {
  let key_text = field_key_cache_key(field_key)
  let si = match prep.slot_index.get(key_text) {
    Some(si) => si
    None => return PreparedTargetAbsent
  }
  let group = prep.slot_groups[si]
  if group.constraint == Optional {
    return PreparedTargetAbsent
  }
  if demand == ProjectionAvailability {
    return PreparedTargetPresent(group.constraint == Required)
  }
  let seen : Map[Int32, Bool] = Map([])
  let postorder : Array[Int32] = []
  let stack : Array[(Int32, Bool)] = [(si, false)]
  seen.set(si, true)
  while stack.length() > 0 {
    let (s, expanded) = stack.pop().unwrap()
    if expanded {
      postorder.push(s)
      continue
    }
    stack.push((s, true))
    let deps : Map[Int32, Bool] = Map([])
    match self.collect_prepared_slot_deps(prep, prep.slot_groups[s], s, deps) {
      Err(v) => return PreparedTargetFailed(v)
      Ok(_) => ()
    }
    for dep in deps.keys() {
      if dep != s &&
        dep >= 0 &&
        dep < prep.slot_groups.length() &&
        !seen.contains(dep) {
        seen.set(dep, true)
        stack.push((dep, false))
      }
    }
  }
  let mut target_value : Value? = None
  for s in postorder {
    match self.force_prepared_slot(prep, s) {
      PlanPending => return PreparedTargetWaiting
      PlanReady(v, _) =>
        if s == si {
          target_value = Some(v)
        } else if v is Bottom(errs) {
          if has_resource_limit_error(errs) {
            return PreparedTargetFailed(v)
          }
        }
    }
  }
  match target_value {
    Some(v) =>
      match v {
        Bottom(_) => PreparedTargetFailed(v)
        _ => PreparedTargetPresent(group.constraint == Required)
      }
    None => PreparedTargetAbsent
  }
}

///|
fn Evaluator::body_projection_failure_outcome(
  self : Evaluator,
  v : Value,
) -> Result[BodyProjectionSourceOutcome, Value] {
  match v {
    Bottom(errs) => {
      for err in errs {
        let f = self.ensure_eval_failure(err)
        match f.cause {
          ResourceFailure
          | MatcherFatal
          | StaticReferenceError
          | MissingProjection
          | NonConcreteInterpolation => return Err(v)
          InvalidOperand | NonConcreteOperation =>
            if failure_requires_global_rejection(f) {
              return Err(v)
            }
          AbsentOptionalRead
          | ConstraintConflict
          | UnresolvedDependency
          | AmbiguousChoice
          | OtherFailure => ()
        }
      }
      Ok(BodySourceAbsent)
    }
    _ => Ok(BodySourceAbsent)
  }
}

///|
fn Evaluator::body_projection_resolve_key(
  self : Evaluator,
  scope : Scope,
  owner_pkg : Int32,
  seg : BodyProjectionSegment,
) -> Result[BodyProjectionKeyOutcome, Value] {
  match seg {
    BodyField(kind, name) =>
      Ok(BodyKeyField(FieldKey::new(kind, name, owner_pkg)))
    BodyStringIndex(name) =>
      Ok(BodyKeyField(FieldKey::new(Regular, name, owner_pkg)))
    BodyNumericIndex(idx) => {
      let _ = idx
      Ok(BodyKeyAbsent)
    }
    BodyDynamicIndex(index_expr) =>
      match self.body_evidence_eval_expr(scope, index_expr) {
        BodyEvalWaiting => Ok(BodyKeyWaiting)
        BodyEvalFailed(v) => Err(v)
        BodyEvalReady(kv) =>
          match kv {
            Bottom(errs) =>
              if has_resource_limit_error(errs) {
                Err(kv)
              } else {
                Ok(BodyKeyAbsent)
              }
            String(name) =>
              Ok(BodyKeyField(FieldKey::new(Regular, name, owner_pkg)))
            _ => Ok(BodyKeyAbsent)
          }
      }
  }
}

///|
fn Evaluator::resolve_body_projection_chain(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  segments : Array[BodyProjectionSegment],
  visited : Array[String],
  depth : Int32,
) -> Result[BodyProjectionSourceOutcome, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match expr {
    Paren(inner, _) | Alias(_, inner, _) =>
      self.resolve_body_projection_chain(
        analysis,
        ctx,
        base_scope,
        inner,
        segments,
        visited,
        depth + 1,
      )
    Selector(_, _, _) | Index(_, _, _) => {
      let inner_segments : Array[BodyProjectionSegment] = []
      let root = body_collect_projection_segments(expr, inner_segments)
      let combined : Array[BodyProjectionSegment] = []
      for seg in inner_segments {
        combined.push(seg)
      }
      for seg in segments {
        combined.push(seg)
      }
      self.resolve_body_projection_chain(
        analysis,
        ctx,
        base_scope,
        root,
        combined,
        visited,
        depth + 1,
      )
    }
    Ident(name, kind, _) =>
      match self.resolve_body_binding_identity(ctx, base_scope, name, kind) {
        Err(v) => Err(v)
        Ok(origin) =>
          match origin {
            BodyLocalLet(id) | BodyLocalField(id) => {
              let key = body_binding_id_key(id)
              if visited.contains(key) {
                return Ok(BodySourceUnknown)
              }
              match
                self.classify_body_binding_dependency(analysis, id, depth + 1) {
                Err(v) => return Err(v)
                Ok(dep) =>
                  match dep {
                    IterationDependent => return Ok(BodySourceAbsent)
                    DependencyWaiting => return Ok(BodySourceWaiting)
                    DependencyUnknown => return Ok(BodySourceUnknown)
                    Independent => ()
                  }
              }
              let found = match self.find_body_binding_decl(analysis, id) {
                Some(x) => x
                None => return Ok(BodySourceUnknown)
              }
              let (dctx, dbase, decl) = found
              if !decl.is_let && decl.constraint == Optional {
                match
                  self.analyze_body_binding_presence(analysis, id, depth + 1) {
                  Err(v) => return Err(v)
                  Ok(OptionalPresent) | Ok(OptionalRequiredPresent) => ()
                  Ok(OptionalAbsent) => return Ok(BodySourceAbsent)
                  Ok(OptionalPresenceWaiting) => return Ok(BodySourceWaiting)
                  Ok(OptionalPresenceUnknown) => return Ok(BodySourceUnknown)
                }
              }
              let next_visited = visited.copy()
              next_visited.push(key)
              self.resolve_body_projection_chain(
                analysis,
                dctx,
                dbase,
                decl.expr,
                segments,
                next_visited,
                depth + 1,
              )
            }
            IterationBinding(id) => {
              let _ = body_binding_id_key(id)
              Ok(BodySourceAbsent)
            }
            LexicalParentBinding | OrdinaryFieldBinding | UnknownBinding =>
              Ok(BodySourceAbsent)
          }
      }
    Binary(And, _, _, _) =>
      self.resolve_body_projection_struct_path(
        analysis,
        ctx,
        base_scope,
        expr,
        segments,
        depth + 1,
      )
    Struct(_, _) =>
      self.resolve_body_projection_struct_path(
        analysis,
        ctx,
        base_scope,
        expr,
        segments,
        depth + 1,
      )
    _ => Ok(BodySourceAbsent)
  }
}

///|
fn Evaluator::resolve_body_projection_struct_path(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  segments : Array[BodyProjectionSegment],
  depth : Int32,
) -> Result[BodyProjectionSourceOutcome, Value] {
  if segments.is_empty() {
    return Ok(BodySourceAbsent)
  }
  let eval_scope = match analysis.evidence_scope {
    Some(sc) =>
      if ctx.body_key == analysis.current.body_key {
        sc
      } else {
        base_scope
      }
    None => base_scope
  }
  let owner_pkg = eval_scope.owner_pkg_id
  let first_key = match
    self.body_projection_resolve_key(eval_scope, owner_pkg, segments[0]) {
    Err(v) => return Err(v)
    Ok(BodyKeyField(key)) => key
    Ok(BodyKeyAbsent) => return Ok(BodySourceAbsent)
    Ok(BodyKeyWaiting) => return Ok(BodySourceWaiting)
  }
  let rest_segments : Array[BodyProjectionSegment] = []
  for i in 1..<segments.length() {
    rest_segments.push(segments[i])
  }
  let saved_pending = self.plan_pending
  let saved_req = self.plan_choice_request
  let saved_sel = self.plan_choice_selection
  let saved_selected_fields = self.plan_choice_selected_fields
  let saved_active = self.plan_active_instance_id
  let saved_eval_depth = self.plan_eval_depth
  let saved_pkg = self.current_pkg_id
  let saved_host_len = self.host_frames.length()
  self.plan_pending = false
  self.plan_choice_request = None
  self.current_pkg_id = owner_pkg
  let (res, trapped) = self.budget.with_matcher_fatal_trap(fn() {
    self.resolve_body_projection_struct_query(
      expr, eval_scope, owner_pkg, first_key, rest_segments, depth,
    )
  })
  let hit_pending = self.plan_pending
  self.plan_pending = saved_pending
  self.plan_choice_request = saved_req
  self.plan_choice_selection = saved_sel
  self.plan_choice_selected_fields = saved_selected_fields
  self.plan_active_instance_id = saved_active
  self.plan_eval_depth = saved_eval_depth
  self.current_pkg_id = saved_pkg
  while self.host_frames.length() > saved_host_len {
    ignore(self.host_frames.pop())
  }
  if !trapped.is_empty() {
    return Err(Bottom(pick_trapped_fatal(trapped)))
  }
  match res {
    Err(v) => Err(v)
    Ok(out) =>
      match out {
        BodySourcePresent(_) | BodySourceAbsent | BodySourceUnknown =>
          if hit_pending {
            Ok(BodySourceWaiting)
          } else {
            Ok(out)
          }
        BodySourceWaiting => Ok(BodySourceWaiting)
      }
  }
}

///|
fn Evaluator::query_struct_target_fallback(
  self : Evaluator,
  expr : @syntax.Expr,
  eval_scope : Scope,
  owner_pkg : Int32,
  first_key : FieldKey,
  rest_segments : Array[BodyProjectionSegment],
) -> Result[BodyProjectionSourceOutcome, Value] {
  let decls = match expr {
    Struct(ds, _) => ds
    _ => return Ok(BodySourceAbsent)
  }
  let saved_pkg = self.current_pkg_id
  let saved_pending = self.plan_pending
  self.current_pkg_id = owner_pkg
  self.plan_pending = false
  let sc = self.new_scope(Some(eval_scope))
  let scoped : Array[ScopedDecl] = []
  let cursor : Ref[Int32] = { val: 0, }
  register_decls_scoped(ev=Some(self), sc, sc, decls, scoped, true, cursor)
  let group = match find_field_group(sc, first_key.kind, first_key.name) {
    Some(g) => g
    None => {
      self.current_pkg_id = saved_pkg
      self.plan_pending = saved_pending
      return Ok(BodySourceAbsent)
    }
  }
  if group.constraint == Optional {
    self.current_pkg_id = saved_pkg
    self.plan_pending = saved_pending
    return Ok(BodySourceAbsent)
  }
  let v = self.eval_field_group(sc, group, None)
  let hit_pending = self.plan_pending
  self.current_pkg_id = saved_pkg
  self.plan_pending = saved_pending
  if hit_pending {
    return Ok(BodySourceWaiting)
  }
  if v is Bottom(_) {
    return self.body_projection_failure_outcome(v)
  }
  let mut cur = v
  let mut required = group.constraint == Required
  for seg in rest_segments {
    let key = match
      self.body_projection_resolve_key(eval_scope, owner_pkg, seg) {
      Err(e) => return Err(e)
      Ok(BodyKeyField(key)) => key
      Ok(BodyKeyAbsent) => return Ok(BodySourceAbsent)
      Ok(BodyKeyWaiting) => return Ok(BodySourceWaiting)
    }
    if cur is Bottom(_) {
      return self.body_projection_failure_outcome(cur)
    }
    match cur {
      Struct(s) =>
        match find_field_index(s.fields, key.kind, key.name) {
          Some(idx) => {
            let f = s.fields[idx]
            if f.constraint == Optional {
              return Ok(BodySourceAbsent)
            }
            required = f.constraint == Required
            cur = f.value
          }
          None => return Ok(BodySourceAbsent)
        }
      _ => return Ok(BodySourceAbsent)
    }
  }
  if cur is Bottom(_) {
    return self.body_projection_failure_outcome(cur)
  }
  Ok(BodySourcePresent(required))
}

///|
fn Evaluator::resolve_body_projection_struct_query(
  self : Evaluator,
  expr : @syntax.Expr,
  eval_scope : Scope,
  owner_pkg : Int32,
  first_key : FieldKey,
  rest_segments : Array[BodyProjectionSegment],
  depth : Int32,
) -> Result[BodyProjectionSourceOutcome, Value] {
  let decls = match expr {
    Struct(ds, _) => ds
    _ => []
  }
  let is_conjunction_source = match expr {
    Binary(And, _, _, _) => true
    _ => false
  }
  let pid = match self.plan_term_for_expr(eval_scope, expr) {
    Err(v) => return Err(v)
    Ok(Some(id)) => id
    Ok(None) =>
      if self.plan_pending {
        return Ok(BodySourceWaiting)
      } else if decls.is_empty() {
        return Ok(BodySourceAbsent)
      } else {
        match self.plan_from_struct_decls(decls, Some(eval_scope), owner_pkg) {
          Err(v) => return Err(v)
          Ok(id) => id
        }
      }
  }
  let view_out : Ref[PlanSourceView?] = { val: None, }
  let prep = match self.prepare_plan_instance_roots_typed([pid], view_out~) {
    PreparedCheckPending => return Ok(BodySourceWaiting)
    PreparedCheckErr(v, _) =>
      match v {
        Bottom(errs) =>
          match self.classify_source_error_verdict(errs) {
            SourceErrorFatal(v) => return Err(v)
            SourceErrorConflict => {
              let active_target = match view_out.val {
                Some(view) =>
                  match
                    target_presence_origin_from(
                      view.slot_groups,
                      view.slot_index,
                      view.slot_evidence,
                      first_key,
                    ) {
                    ActiveRegularTarget | ActiveRequiredTarget => true
                    _ => false
                  }
                None => false
              }
              if active_target {
                return Err(Bottom(dedup_sorted_errors(errs)))
              }
              return Ok(BodySourceAbsent)
            }
            SourceErrorDeferred =>
              return self.query_struct_target_fallback(
                expr, eval_scope, owner_pkg, first_key, rest_segments,
              )
          }
        _ => return Ok(BodySourceWaiting)
      }
    PreparedCheckReady(p) => p
  }
  let first_demand : EvalDemand = if rest_segments.is_empty() {
    ProjectionRead
  } else {
    ProjectionAvailability
  }
  let first_origin = self.resolve_target_presence_origin(prep, first_key)
  if is_conjunction_source &&
    (match first_origin {
      StaticTarget | NoTarget | OptionalOnly => true
      _ => false
    }) {
    let facts = self.collect_source_consistency(prep)
    if facts.pending {
      return Ok(BodySourceWaiting)
    }
    match facts.fatal {
      Some(v) => return Err(v)
      None => ()
    }
    return Ok(BodySourceAbsent)
  }
  match self.resolve_target_evidence(prep, first_key, first_demand) {
    TargetEvidenceAbsent => return Ok(BodySourceAbsent)
    TargetEvidenceWaiting => return Ok(BodySourceWaiting)
    TargetEvidenceFailed(v) => return Err(v)
    TargetEvidencePresent(required) =>
      if rest_segments.is_empty() {
        return Ok(BodySourcePresent(required))
      }
  }
  let mut active_override = match first_origin {
    ActiveRegularTarget | ActiveRequiredTarget => true
    _ => false
  }
  let key_text = field_key_cache_key(first_key)
  let si = match prep.slot_index.get(key_text) {
    Some(si) => si
    None => return Ok(BodySourceAbsent)
  }
  let group = prep.slot_groups[si]
  if group.constraint == Optional {
    return Ok(BodySourceAbsent)
  }
  let eligible_entries = match
    self.body_projection_eligible_entries(group, depth + 1) {
    Err(v) => return Err(v)
    Ok(Some(es)) => es
    Ok(None) => return Ok(BodySourceAbsent)
  }
  let mut term = match
    self.body_projection_filtered_slot_term(prep, group, eligible_entries) {
    ProjectionTerms(id) => id
    ProjectionPending => return Ok(BodySourceWaiting)
    ProjectionFailed(v) => return self.body_projection_failure_outcome(v)
    ProjectionAbsent => return Ok(BodySourceAbsent)
    ProjectionUnsupported => return Ok(BodySourceAbsent)
    ProjectionSlot(_, _) => return Ok(BodySourceWaiting)
  }
  let mut idx = 0
  while idx < rest_segments.length() {
    let seg = rest_segments[idx]
    let max_depth = self.budget.limits().max_depth
    if depth > max_depth {
      return Err(
        bottom_err(
          ResourceLimit,
          LimitError::MaxDepthExceeded(depth, max_depth).message(),
        ),
      )
    }
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let key = match
      self.body_projection_resolve_key(eval_scope, owner_pkg, seg) {
      Err(v) => return Err(v)
      Ok(BodyKeyField(key)) => key
      Ok(BodyKeyAbsent) => return Ok(BodySourceAbsent)
      Ok(BodyKeyWaiting) => return Ok(BodySourceWaiting)
    }
    let nview_out : Ref[PlanSourceView?] = { val: None, }
    let nprep = match
      self.prepare_plan_instance_roots_typed([term], view_out=nview_out) {
      PreparedCheckPending => return Ok(BodySourceWaiting)
      PreparedCheckErr(v, _) =>
        match v {
          Bottom(errs) =>
            match self.classify_source_error_verdict(errs) {
              SourceErrorFatal(v) => return Err(v)
              SourceErrorConflict => {
                let origin_is_active = match nview_out.val {
                  Some(view) =>
                    match
                      target_presence_origin_from(
                        view.slot_groups,
                        view.slot_index,
                        view.slot_evidence,
                        key,
                      ) {
                      ActiveRegularTarget | ActiveRequiredTarget => true
                      _ => false
                    }
                  None => false
                }
                if active_override || origin_is_active {
                  return Err(Bottom(dedup_sorted_errors(errs)))
                }
                return Ok(BodySourceAbsent)
              }
              SourceErrorDeferred => return Ok(BodySourceWaiting)
            }
          _ => return Ok(BodySourceWaiting)
        }
      PreparedCheckReady(p) => p
    }
    match
      self.resolve_target_evidence_with_override(
        nprep,
        key,
        ProjectionRead,
        active_override,
      ) {
      TargetEvidenceAbsent => return Ok(BodySourceAbsent)
      TargetEvidenceWaiting => return Ok(BodySourceWaiting)
      TargetEvidenceFailed(v) => return Err(v)
      TargetEvidencePresent(required) =>
        if idx + 1 >= rest_segments.length() {
          return Ok(BodySourcePresent(required))
        }
    }
    match self.resolve_target_presence_origin(nprep, key) {
      ActiveRegularTarget | ActiveRequiredTarget => active_override = true
      _ => ()
    }
    let nsi = match nprep.slot_index.get(field_key_cache_key(key)) {
      Some(nsi) => nsi
      None => return Ok(BodySourceAbsent)
    }
    let ng = nprep.slot_groups[nsi]
    if ng.constraint == Optional {
      return Ok(BodySourceAbsent)
    }
    let eligible_entries = match
      self.body_projection_eligible_entries(ng, depth + 1) {
      Err(v) => return Err(v)
      Ok(Some(es)) => es
      Ok(None) => return Ok(BodySourceAbsent)
    }
    term = match
      self.body_projection_filtered_slot_term(nprep, ng, eligible_entries) {
      ProjectionTerms(id) => id
      ProjectionPending => return Ok(BodySourceWaiting)
      ProjectionFailed(v) => return self.body_projection_failure_outcome(v)
      ProjectionAbsent => return Ok(BodySourceAbsent)
      ProjectionUnsupported => return Ok(BodySourceAbsent)
      ProjectionSlot(_, _) => return Ok(BodySourceWaiting)
    }
    idx += 1
  }
  Ok(BodySourcePresent(false))
}

///|
fn Evaluator::resolve_body_projection_path_source(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  root_expr : @syntax.Expr,
  segments : Array[BodyProjectionSegment],
  visited : Array[String],
  depth : Int32,
) -> Result[BodyProjectionSourceOutcome, Value] {
  self.resolve_body_projection_chain(
    analysis, ctx, base_scope, root_expr, segments, visited, depth,
  )
}

///|
fn Evaluator::resolve_body_projection_evidence(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  root_expr : @syntax.Expr,
  segments : Array[BodyProjectionSegment],
  purpose : BodyEvidencePurpose,
  depth : Int32,
) -> Result[BodyEvidenceOutcome, Value] {
  let _ = purpose
  match
    self.resolve_body_projection_path_source(
      analysis,
      ctx,
      base_scope,
      root_expr,
      segments,
      [],
      depth + 1,
    ) {
    Err(v) => Err(v)
    Ok(BodySourcePresent(required)) =>
      Ok(body_evidence_ready_with(ReferencePresent, required))
    Ok(BodySourceAbsent) => Ok(body_evidence_ready(ReferenceAbsent))
    Ok(BodySourceWaiting) => Ok(EvidenceWaiting)
    Ok(BodySourceUnknown) => Ok(body_evidence_ready(ReferenceUnknown))
  }
}

///|
fn Evaluator::resolve_body_or_evidence(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  depth : Int32,
) -> Result[BodyEvidenceOutcome, Value] {
  let branches : Array[@syntax.Expr] = []
  self.collect_body_or_branches(expr, branches)
  let mut live_seen = false
  let mut last_waiting = false
  let mut last_ref : BodyReferenceEvidence? = None
  let mut last_required = false
  for branch in branches {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match self.body_evidence_branch_liveness(analysis, branch) {
      Err(v) => return Err(v)
      Ok(ConstraintDead(v)) => {
        let _ = v.is_bottom()
        continue
      }
      Ok(ConstraintUndetermined) => {
        live_seen = true
        last_waiting = true
        last_ref = None
        last_required = false
        continue
      }
      Ok(ConstraintLive) => live_seen = true
    }
    let ev = match
      self.analyze_body_expr_evidence(
        analysis,
        ctx,
        base_scope,
        branch,
        DisjunctionCandidate,
        depth + 1,
      ) {
      Err(v) => return Err(v)
      Ok(o) => o
    }
    match ev {
      EvidenceFailed(v) => return Ok(EvidenceFailed(v))
      EvidenceWaiting => {
        last_waiting = true
        last_ref = None
        last_required = false
      }
      EvidenceReady(ce) => {
        last_waiting = false
        last_ref = Some(ce.reference)
        last_required = ce.required
      }
    }
  }
  if !live_seen {
    return Ok(body_evidence_ready(ReferenceAbsent))
  }
  if last_waiting {
    return Ok(EvidenceWaiting)
  }
  match last_ref {
    Some(reference) => Ok(body_evidence_ready_with(reference, last_required))
    None => Ok(body_evidence_ready(ReferenceAbsent))
  }
}

///|
fn Evaluator::analyze_body_expr_evidence(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  purpose : BodyEvidencePurpose,
  depth : Int32,
) -> Result[BodyEvidenceOutcome, Value] {
  let max_depth = self.budget.limits().max_depth
  if depth > max_depth {
    return Err(
      bottom_err(
        ResourceLimit,
        LimitError::MaxDepthExceeded(depth, max_depth).message(),
      ),
    )
  }
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let key = body_evidence_expr_key(ctx, base_scope, expr, purpose)
  match analysis.evidence_cache.get(key) {
    Some(entry) =>
      return Ok(body_evidence_ready_with(entry.reference, entry.required))
    None => ()
  }
  if analysis.evidence_visiting.get(key) is Some(true) {
    return Ok(
      EvidenceReady({
        reference: ReferenceUnknown,
        liveness: ConstraintUndetermined,
        required: false,
      }),
    )
  }
  analysis.evidence_visiting.set(key, true)
  let res = match unwrap_plan_parens(expr) {
    Paren(inner, _) =>
      self.analyze_body_expr_evidence(
        analysis,
        ctx,
        base_scope,
        inner,
        purpose,
        depth + 1,
      )
    Alias(_, inner, _) =>
      self.analyze_body_expr_evidence(
        analysis,
        ctx,
        base_scope,
        inner,
        purpose,
        depth + 1,
      )
    Unary(Default, inner, _) =>
      self.analyze_body_expr_evidence(
        analysis,
        ctx,
        base_scope,
        inner,
        purpose,
        depth + 1,
      )
    Ident(name, kind, _) =>
      match self.resolve_body_binding_identity(ctx, base_scope, name, kind) {
        Err(v) => Err(v)
        Ok(origin) =>
          match origin {
            BodyLocalLet(id) | BodyLocalField(id) =>
              match
                self.analyze_body_binding_presence(analysis, id, depth + 1) {
                Err(v) => Err(v)
                Ok(p) =>
                  Ok(
                    match p {
                      OptionalPresent | OptionalRequiredPresent =>
                        body_evidence_ready(ReferencePresent)
                      OptionalAbsent => body_evidence_ready(ReferenceAbsent)
                      OptionalPresenceWaiting => EvidenceWaiting
                      OptionalPresenceUnknown =>
                        body_evidence_ready(ReferenceUnknown)
                    },
                  )
              }
            IterationBinding(id) => {
              let _ = body_binding_id_key(id)
              Ok(body_evidence_ready(ReferenceAbsent))
            }
            LexicalParentBinding | OrdinaryFieldBinding | UnknownBinding =>
              Ok(body_evidence_ready(ReferenceAbsent))
          }
      }
    Selector(_, _, _) | Index(_, _, _) => {
      let segments : Array[BodyProjectionSegment] = []
      let root = body_collect_projection_segments(expr, segments)
      let projection_purpose : BodyEvidencePurpose = match
        unwrap_plan_parens(expr) {
        Index(_, index, _) =>
          match unwrap_plan_parens(index) {
            String(_, _) => ProjectionSegment
            _ => ProjectionTarget
          }
        _ => ProjectionTarget
      }
      if segments.is_empty() {
        Ok(body_evidence_ready(ReferenceAbsent))
      } else {
        self.resolve_body_projection_evidence(
          analysis,
          ctx,
          base_scope,
          root,
          segments,
          projection_purpose,
          depth + 1,
        )
      }
    }
    Binary(And, left, right, _) =>
      match
        self.analyze_body_expr_evidence(
          analysis,
          ctx,
          base_scope,
          left,
          ConjunctionMember,
          depth + 1,
        ) {
        Err(v) => Err(v)
        Ok(l) =>
          match
            self.analyze_body_expr_evidence(
              analysis,
              ctx,
              base_scope,
              right,
              ConjunctionMember,
              depth + 1,
            ) {
            Err(v) => Err(v)
            Ok(r) => Ok(body_evidence_combine_and(l, r))
          }
      }
    Binary(Or, _, _, _) =>
      self.resolve_body_or_evidence(analysis, ctx, base_scope, expr, depth + 1)
    _ => Ok(body_evidence_ready(ReferenceAbsent))
  }
  analysis.evidence_visiting.set(key, false)
  match res {
    Ok(EvidenceReady(ev)) =>
      match ev.liveness {
        ConstraintLive =>
          match ev.reference {
            ReferencePresent | ReferenceAbsent =>
              analysis.evidence_cache.set(key, {
                reference: ev.reference,
                required: ev.required,
              })
            ReferenceUnknown => ()
          }
        _ => ()
      }
    _ => ()
  }
  res
}

///|
fn Evaluator::analyze_body_expr_presence(
  self : Evaluator,
  analysis : BodyBindingAnalysis,
  ctx : BodyBindingContext,
  base_scope : Scope,
  expr : @syntax.Expr,
  depth : Int32,
) -> Result[OptionalPresenceEvidence, Value] {
  match
    self.analyze_body_expr_evidence(
      analysis,
      ctx,
      base_scope,
      expr,
      PresenceRoot,
      depth,
    ) {
    Err(v) => Err(v)
    Ok(EvidenceWaiting) => Ok(OptionalPresenceWaiting)
    Ok(EvidenceFailed(v)) => Err(v)
    Ok(EvidenceReady(ev)) =>
      match ev.liveness {
        ConstraintDead(_) => Ok(OptionalAbsent)
        ConstraintLive =>
          Ok(
            match ev.reference {
              ReferencePresent =>
                if ev.required {
                  OptionalRequiredPresent
                } else {
                  OptionalPresent
                }
              ReferenceAbsent => OptionalAbsent
              ReferenceUnknown => OptionalPresenceUnknown
            },
          )
        ConstraintUndetermined =>
          Ok(
            match ev.reference {
              ReferencePresent => OptionalPresent
              ReferenceAbsent => OptionalAbsent
              ReferenceUnknown => OptionalPresenceUnknown
            },
          )
      }
  }
}

///|
priv struct ListOwnerContext {
  owner_scope : Scope
  owner_group : FieldGroup
  key : FieldKey
  host : HostBinding?
  instance_id : Int32
  view_generation : Int32
  selection_identity : String
}

///|
priv enum ListSourceRole {
  IndependentSource
  DirectSelfTemplate
  DeferredDependency
  UnsupportedDependency
}

///|
priv struct ClassifiedListSource {
  pid : Int32
  role : ListSourceRole
}

///|
priv enum ListBasis {
  NoIndependentBasis
  ReadyBasis(PreparedList)
  ChoiceBasis(Int32)
  WaitingBasis
  FailedBasis(Value)
}

///|
priv struct ListPreparationContext {
  owner : ListOwnerContext
  basis : ListBasis
  preparation_id : Int32
  cache : Map[String, EffectiveListOutcome]
  building : Map[String, Bool]
}

///|
priv enum ListIterationBinding {
  ListIterationOwner
  ListIterationOther
  ListIterationUnknown
}

///|
priv enum ListIndependentPrep {
  ListIndependentReady(PreparedList)
  ListIndependentEmpty
  ListIndependentChoice(Int32, Int32)
  ListIndependentStop(EffectiveListOutcome)
}

///|
fn Evaluator::make_list_owner_context(
  self : Evaluator,
  owner_scope : Scope,
  fg : FieldGroup,
  host : HostBinding?,
) -> ListOwnerContext {
  {
    owner_scope,
    owner_group: fg,
    key: FieldKey::new(fg.kind, fg.name, owner_scope.owner_pkg_id),
    host,
    instance_id: self.plan_active_instance_id,
    view_generation: self.current_host_view_generation(),
    selection_identity: self.host_selection_identity(),
  }
}

///|
fn list_owner_cache_tag(owner : ListOwnerContext) -> String {
  let host_tag = match owner.host {
    Some(h) => h.host_id.to_string()
    None => "-"
  }
  plan_encoded_key([
    owner.owner_scope.id.to_string(),
    field_key_cache_key(owner.key),
    owner.owner_group.plan_ctx_id.to_string(),
    owner.owner_group.plan_slot_idx.to_string(),
    owner.instance_id.to_string(),
    owner.view_generation.to_string(),
    owner.selection_identity,
    host_tag,
  ])
}

///|
fn same_list_owner(
  actual_scope : Scope,
  actual_fg : FieldGroup,
  owner : ListOwnerContext,
) -> Bool {
  if actual_fg.kind == owner.owner_group.kind &&
    actual_fg.name == owner.owner_group.name &&
    actual_fg.plan_ctx_id > 0 &&
    owner.owner_group.plan_ctx_id > 0 &&
    actual_fg.plan_ctx_id == owner.owner_group.plan_ctx_id &&
    actual_fg.plan_slot_idx == owner.owner_group.plan_slot_idx {
    return true
  }
  let key = FieldKey::new(
    actual_fg.kind,
    actual_fg.name,
    actual_scope.owner_pkg_id,
  )
  if !host_field_key_eq(key, owner.key) {
    return false
  }
  actual_scope.id == owner.owner_scope.id
}

///|
fn Evaluator::classify_ident_list_binding(
  self : Evaluator,
  scope : Scope,
  name : String,
  kind : @syntax.IdentKind,
  owner : ListOwnerContext,
) -> Result[ListIterationBinding, Value] {
  match self.resolve_binding_identity(scope, name, kind) {
    Err(v) => Err(v)
    Ok(PureFieldBinding(actual_scope, fg)) =>
      if same_list_owner(actual_scope, fg, owner) {
        Ok(ListIterationOwner)
      } else {
        Ok(ListIterationOther)
      }
    Ok(PureOtherBinding) => Ok(ListIterationOther)
    Ok(PureMissingBinding) => Ok(ListIterationUnknown)
  }
}

///|
fn Evaluator::classify_list_source_binding(
  self : Evaluator,
  scope : Scope,
  source_expr : @syntax.Expr,
  owner : ListOwnerContext,
) -> Result[ListIterationBinding, Value] {
  match unwrap_plan_parens(source_expr) {
    Ident(name, kind, _) =>
      self.classify_ident_list_binding(scope, name, kind, owner)
    _ => Ok(ListIterationUnknown)
  }
}

///|
fn Evaluator::classify_local_list_source(
  self : Evaluator,
  scope : Scope,
  source_expr : @syntax.Expr,
  locals : Map[String, Int32],
  owner : ListOwnerContext,
) -> Result[ListIterationBinding, Value] {
  match unwrap_plan_parens(source_expr) {
    Ident(name, kind, _) =>
      match locals.get(name) {
        Some(mark) =>
          if mark == 1 {
            Ok(ListIterationOwner)
          } else {
            Ok(ListIterationOther)
          }
        None => self.classify_ident_list_binding(scope, name, kind, owner)
      }
    _ => Ok(ListIterationUnknown)
  }
}

///|
fn Evaluator::classify_local_let_alias(
  self : Evaluator,
  scope : Scope,
  let_expr : @syntax.Expr,
  locals : Map[String, Int32],
  owner : ListOwnerContext,
) -> Result[ListIterationBinding, Value] {
  match unwrap_plan_parens(let_expr) {
    Ident(name, kind, _) =>
      match locals.get(name) {
        Some(mark) =>
          if mark == 1 {
            Ok(ListIterationOwner)
          } else {
            Ok(ListIterationOther)
          }
        None => self.classify_ident_list_binding(scope, name, kind, owner)
      }
    _ => Ok(ListIterationUnknown)
  }
}

///|
fn Evaluator::classify_template_list_role(
  self : Evaluator,
  scope : Scope,
  expr : @syntax.Expr,
  owner : ListOwnerContext,
) -> Result[ListSourceRole, Value] {
  guard expr is List(elems, _, _, _) else { return Ok(IndependentSource) }
  let mut deferred = false
  let mut unsupported = false
  for elem in elems {
    match elem {
      Comprehension(clauses, _, _) => {
        let locals : Map[String, Int32] = Map([])
        for clause in clauses {
          match self.budget.consume_step() {
            Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          match clause {
            For(key_opt, val_name, source_expr, _) => {
              let cls = match
                self.classify_local_list_source(
                  scope, source_expr, locals, owner,
                ) {
                Err(v) => return Err(v)
                Ok(cls) => cls
              }
              match cls {
                ListIterationOwner => return Ok(DirectSelfTemplate)
                ListIterationOther => ()
                ListIterationUnknown =>
                  match unwrap_plan_parens(source_expr) {
                    Ident(_, _, _) => unsupported = true
                    List(_, _, _, _)
                    | Struct(_, _)
                    | Null(_)
                    | Bool(_, _)
                    | Int(_, _)
                    | Float(_, _)
                    | String(_, _)
                    | Bytes(_, _)
                    | StringInterp(_, _)
                    | BytesInterp(_, _) => ()
                    _ => deferred = true
                  }
              }
              match key_opt {
                Some(k) => if k != "_" { locals.set(k, 0) }
                None => ()
              }
              if val_name != "_" {
                locals.set(val_name, 0)
              }
            }
            Let(name, let_expr, _) => {
              let mark = match
                self.classify_local_let_alias(scope, let_expr, locals, owner) {
                Err(v) => return Err(v)
                Ok(ListIterationOwner) => 1
                Ok(ListIterationOther) => 0
                Ok(ListIterationUnknown) => {
                  deferred = true
                  0
                }
              }
              locals.set(name, mark)
            }
            If(_, _) => ()
          }
        }
      }
      Expr(_) => ()
    }
  }
  if unsupported {
    Ok(UnsupportedDependency)
  } else if deferred {
    Ok(DeferredDependency)
  } else {
    Ok(IndependentSource)
  }
}

///|
fn Evaluator::classify_list_term_role(
  self : Evaluator,
  pid : Int32,
  owner : ListOwnerContext,
  depth : Int32,
) -> Result[ListSourceRole, Value] {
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
  let cur = self.plan_unwrap_bindings(pid)
  match self.plan_nodes[cur] {
    PListTemplate(scope, expr, _) =>
      self.classify_template_list_role(scope, expr, owner)
    PListClosed(inner) => self.classify_list_term_role(inner, owner, depth + 1)
    PListSlice(inner, _, _) =>
      self.classify_list_term_role(inner, owner, depth + 1)
    _ => Ok(IndependentSource)
  }
}

///|
fn Evaluator::flatten_owned_list_source_ids(
  self : Evaluator,
  ids : Array[Int32],
  out : Array[Int32],
  depth : Int32,
) -> Result[Unit, Value] {
  let max_depth = self.budget.limits().max_depth
  for pid in ids {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let cur = self.plan_unwrap_bindings(pid)
    match self.plan_nodes[cur] {
      PListSources(inner) =>
        if depth < max_depth {
          match self.flatten_owned_list_source_ids(inner, out, depth + 1) {
            Err(v) => return Err(v)
            Ok(_) => ()
          }
        } else {
          out.push(pid)
        }
      _ => out.push(pid)
    }
  }
  Ok(())
}

///|
fn Evaluator::new_list_preparation_context(
  self : Evaluator,
  owner : ListOwnerContext,
  basis : ListBasis,
) -> ListPreparationContext {
  let id = self.next_list_preparation_id
  self.next_list_preparation_id += 1
  { owner, basis, preparation_id: id, cache: Map([]), building: Map([]), }
}

///|
fn Evaluator::prepare_independent_list_basis(
  self : Evaluator,
  source_ids : Array[Int32],
) -> ListIndependentPrep {
  if source_ids.is_empty() {
    return ListIndependentEmpty
  }
  let shapes : Array[PreparedList] = []
  for pid in source_ids {
    match self.budget.consume_step() {
      Err(e) =>
        return ListIndependentStop(
          EffectiveListFailed(bottom_err(ResourceLimit, e.message())),
        )
      Ok(_) => ()
    }
    match
      self.resolve_effective_list(
        pid,
        demand=EffectiveListDemandConstraint,
        owner=None,
        preparation=None,
      ) {
      EffectiveListReady(shape) => shapes.push(shape)
      EffectiveListChoice(cpid) => return ListIndependentChoice(pid, cpid)
      EffectiveListEquivalent(cpid) => return ListIndependentChoice(pid, cpid)
      EffectiveListNeedChoice(v) =>
        return ListIndependentStop(EffectiveListNeedChoice(v))
      EffectiveListWaiting => return ListIndependentStop(EffectiveListWaiting)
      EffectiveListFailed(v) =>
        return ListIndependentStop(EffectiveListFailed(v))
      EffectiveListNotList => return ListIndependentStop(EffectiveListNotList)
    }
  }
  match self.meet_prepared_list_shapes(shapes) {
    EffectiveListReady(shape) => ListIndependentReady(shape)
    other => ListIndependentStop(other)
  }
}

///|
fn Evaluator::distribute_owned_list_choice(
  self : Evaluator,
  choice_pid : Int32,
  choice_source : Int32,
  flat_ids : Array[Int32],
  demand : EffectiveListDemand,
  owner : ListOwnerContext,
  preparation : ListPreparationContext?,
) -> EffectiveListOutcome {
  let others : Array[Int32] = []
  for id in flat_ids {
    if id != choice_source {
      others.push(id)
    }
  }
  match
    self.map_choice_tree_plans(
      choice_pid,
      fn(arm) {
        let terms : Array[Int32] = [arm]
        for id in others {
          terms.push(id)
        }
        match self.combine_plan_ids(terms) {
          Err(v) => ChoiceMapLeafFailed(v)
          Ok(id) => ChoiceMapLeafReady(id)
        }
      },
      0,
    ) {
    ChoiceMapWaiting => EffectiveListWaiting
    ChoiceMapFailed(v) => EffectiveListFailed(v)
    ChoiceMapReady(cpid) =>
      self.resolve_effective_list(
        cpid,
        demand~,
        owner=Some(owner),
        preparation~,
      )
  }
}

///|
fn Evaluator::meet_owned_list_choice_outcome(
  self : Evaluator,
  choice_pid : Int32,
  prefix_terms : Array[Int32],
  remaining_dependent : Array[Int32],
  demand : EffectiveListDemand,
  owner : ListOwnerContext,
) -> EffectiveListOutcome {
  match
    self.map_choice_tree_plans(
      choice_pid,
      fn(arm) {
        let terms : Array[Int32] = []
        for id in prefix_terms {
          terms.push(id)
        }
        terms.push(arm)
        for id in remaining_dependent {
          terms.push(id)
        }
        match self.combine_plan_ids(terms) {
          Err(v) => ChoiceMapLeafFailed(v)
          Ok(id) => ChoiceMapLeafReady(id)
        }
      },
      0,
    ) {
    ChoiceMapWaiting => EffectiveListWaiting
    ChoiceMapFailed(v) => EffectiveListFailed(v)
    ChoiceMapReady(cpid) =>
      self.resolve_effective_list(cpid, demand~, owner=Some(owner))
  }
}

///|
fn Evaluator::resolve_owned_list_sources(
  self : Evaluator,
  ids : Array[Int32],
  demand : EffectiveListDemand,
  owner : ListOwnerContext,
  preparation : ListPreparationContext?,
) -> EffectiveListOutcome {
  let flat : Array[Int32] = []
  match self.flatten_owned_list_source_ids(ids, flat, 0) {
    Err(v) => return EffectiveListFailed(v)
    Ok(_) => ()
  }
  let classified : Array[ClassifiedListSource] = []
  for pid in flat {
    match self.budget.consume_step() {
      Err(e) =>
        return EffectiveListFailed(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let role = match self.classify_list_term_role(pid, owner, 0) {
      Err(v) => return EffectiveListFailed(v)
      Ok(role) => role
    }
    classified.push({ pid, role, })
  }
  let independent : Array[Int32] = []
  let dependent : Array[Int32] = []
  for entry in classified {
    match entry.role {
      DirectSelfTemplate => dependent.push(entry.pid)
      IndependentSource | DeferredDependency | UnsupportedDependency =>
        independent.push(entry.pid)
    }
  }
  if dependent.is_empty() && preparation is None {
    return self.meet_effective_list_ids(ids, demand)
  }
  let prepared = self.prepare_independent_list_basis(independent)
  let local_basis_shape : PreparedList? = match prepared {
    ListIndependentReady(shape) => Some(shape)
    ListIndependentEmpty => None
    ListIndependentChoice(source_pid, choice_pid) =>
      return self.distribute_owned_list_choice(
        choice_pid, source_pid, flat, demand, owner, preparation,
      )
    ListIndependentStop(outcome) => {
      let basis : ListBasis = match outcome {
        EffectiveListWaiting => WaitingBasis
        EffectiveListFailed(v) => FailedBasis(v)
        EffectiveListChoice(pid) | EffectiveListEquivalent(pid) =>
          ChoiceBasis(pid)
        _ => NoIndependentBasis
      }
      match basis {
        WaitingBasis => return EffectiveListWaiting
        FailedBasis(v) => return EffectiveListFailed(v)
        ChoiceBasis(pid) =>
          return self.resolve_effective_list(
            pid,
            demand~,
            owner=Some(owner),
            preparation~,
          )
        ReadyBasis(_) | NoIndependentBasis => return outcome
      }
    }
  }
  if dependent.is_empty() {
    match local_basis_shape {
      Some(shape) => return EffectiveListReady(shape)
      None =>
        return EffectiveListReady({ positions: [], tails: [], open_list: true, })
    }
  }
  let expansion_basis : ListBasis = match preparation {
    Some(prep) => prep.basis
    None =>
      match local_basis_shape {
        Some(shape) => ReadyBasis(shape)
        None => NoIndependentBasis
      }
  }
  match expansion_basis {
    WaitingBasis => return EffectiveListWaiting
    FailedBasis(v) => return EffectiveListFailed(v)
    ChoiceBasis(cpid) =>
      return self.distribute_owned_list_choice(
        cpid, -1, flat, demand, owner, preparation,
      )
    _ => ()
  }
  let prep = match preparation {
    Some(p) => p
    None => self.new_list_preparation_context(owner, expansion_basis)
  }
  let expanded_shapes : Array[PreparedList] = []
  let dep_count = dependent.length()
  for i in 0..<dep_count {
    let pid = dependent[i]
    match
      self.resolve_effective_list(
        pid,
        demand=EffectiveListDemandConstraint,
        owner=Some(owner),
        preparation=Some(prep),
      ) {
      EffectiveListReady(shape) => expanded_shapes.push(shape)
      EffectiveListChoice(cpid) | EffectiveListEquivalent(cpid) => {
        let prefix : Array[Int32] = []
        if !independent.is_empty() {
          let basis_plan = if independent.length() == 1 {
            independent[0]
          } else {
            match self.combine_plan_ids(independent) {
              Err(v) => return EffectiveListFailed(v)
              Ok(id) => id
            }
          }
          prefix.push(basis_plan)
        }
        for shape in expanded_shapes {
          if !shape.tails.is_empty() {
            return EffectiveListChoice(cpid)
          }
          match self.alloc_plan(PList(shape.positions)) {
            Err(v) => return EffectiveListFailed(v)
            Ok(id) => prefix.push(id)
          }
        }
        let remaining : Array[Int32] = []
        for j in (i + 1)..<dep_count {
          remaining.push(dependent[j])
        }
        return self.meet_owned_list_choice_outcome(
          cpid, prefix, remaining, demand, owner,
        )
      }
      EffectiveListNeedChoice(v) => return EffectiveListNeedChoice(v)
      EffectiveListWaiting => return EffectiveListWaiting
      EffectiveListFailed(v) => return EffectiveListFailed(v)
      EffectiveListNotList => return EffectiveListNotList
    }
  }
  let final_shapes : Array[PreparedList] = []
  for shape in expanded_shapes {
    final_shapes.push(shape)
  }
  match local_basis_shape {
    Some(shape) => final_shapes.push(shape)
    None => ()
  }
  self.meet_prepared_list_shapes(final_shapes)
}

///|
priv struct ListPositionSupport {
  independent : PreparedList?
  grounded_prefix : Array[Int32]
}

///|
priv struct ListIterationSnapshot {
  positions : Array[Int32]
  tails : Array[Int32]
  open_list : Bool
  supported_count : Int32
}

///|
priv enum ListSnapshotOutcome {
  ListSnapshotReady(ListIterationSnapshot)
  ListSnapshotFailed(Value)
}

///|
priv enum OwnedIterationOutcome {
  NotOwnedIteration
  OwnedPositions(ListIterationSnapshot)
  OwnedChoice(Int32)
  OwnedWaiting
  OwnedFailed(Value)
}

///|
priv struct ListExpansionState {
  support : ListPositionSupport?
  terms : Array[Int32]
  self_iteration_seen : Bool
  first_self_output_index : Int32?
  is_default : Bool
}

///|
fn supported_position_count(support : ListPositionSupport) -> Int32 {
  let independent_count = match support.independent {
    Some(shape) => shape.positions.length()
    None => 0
  }
  let prefix_count = support.grounded_prefix.length()
  if independent_count > prefix_count {
    independent_count
  } else {
    prefix_count
  }
}

///|
fn list_expansion_with_default(
  state : ListExpansionState,
  is_default : Bool,
) -> ListExpansionState {
  {
    support: state.support,
    terms: state.terms,
    self_iteration_seen: state.self_iteration_seen,
    first_self_output_index: state.first_self_output_index,
    is_default: state.is_default || is_default,
  }
}

///|
fn list_expansion_mark_self_iteration(
  state : ListExpansionState,
) -> ListExpansionState {
  {
    support: state.support,
    terms: state.terms,
    self_iteration_seen: true,
    first_self_output_index: state.first_self_output_index,
    is_default: state.is_default,
  }
}

///|
fn Evaluator::initialize_list_expansion_state(
  self : Evaluator,
  preparation : ListPreparationContext?,
) -> Result[ListExpansionState, Value] {
  match preparation {
    None =>
      Ok({
        support: None,
        terms: [],
        self_iteration_seen: false,
        first_self_output_index: None,
        is_default: false,
      })
    Some(prep) =>
      match prep.basis {
        ReadyBasis(shape) =>
          Ok({
            support: Some({ independent: Some(shape), grounded_prefix: [], }),
            terms: [],
            self_iteration_seen: false,
            first_self_output_index: None,
            is_default: false,
          })
        NoIndependentBasis =>
          Ok({
            support: Some({ independent: None, grounded_prefix: [], }),
            terms: [],
            self_iteration_seen: false,
            first_self_output_index: None,
            is_default: false,
          })
        WaitingBasis => {
          self.plan_pending = true
          Err(bottom_err(Incomplete, "incomplete list source in comprehension"))
        }
        FailedBasis(v) => Err(v)
        ChoiceBasis(_) =>
          Ok({
            support: Some({ independent: None, grounded_prefix: [], }),
            terms: [],
            self_iteration_seen: false,
            first_self_output_index: None,
            is_default: false,
          })
      }
  }
}

///|
fn Evaluator::build_supported_iteration_snapshot(
  self : Evaluator,
  state : ListExpansionState,
) -> ListSnapshotOutcome {
  let support = match state.support {
    Some(s) => s
    None =>
      return ListSnapshotReady({
        positions: [],
        tails: [],
        open_list: true,
        supported_count: 0,
      })
  }
  let count = supported_position_count(support)
  let positions : Array[Int32] = []
  for i in 0..<count {
    match self.budget.consume_step() {
      Err(e) =>
        return ListSnapshotFailed(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let members : Array[Int32] = []
    match support.independent {
      Some(shape) =>
        if i < shape.positions.length() {
          members.push(shape.positions[i])
        } else if shape.open_list {
          for tail in shape.tails {
            members.push(tail)
          }
        } else {
          let exact = shape.positions.length()
          return ListSnapshotFailed(
            bottom_err(
              ValueConflict,
              "incompatible list lengths: \{exact} and \{count}",
            ),
          )
        }
      None => ()
    }
    if i < support.grounded_prefix.length() {
      members.push(support.grounded_prefix[i])
    }
    match self.combine_plan_ids(members) {
      Err(v) => return ListSnapshotFailed(v)
      Ok(pid) => positions.push(pid)
    }
  }
  let (tails, open_list) = match support.independent {
    Some(shape) => (shape.tails.copy(), shape.open_list)
    None => ([], false)
  }
  ListSnapshotReady({ positions, tails, open_list, supported_count: count, })
}

///|
fn Evaluator::append_supported_list_term(
  self : Evaluator,
  state : ListExpansionState,
  term : Int32,
) -> Result[ListExpansionState, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let index = state.terms.length()
  let terms = state.terms.copy()
  terms.push(term)
  match state.support {
    None =>
      Ok({
        support: None,
        terms,
        self_iteration_seen: state.self_iteration_seen,
        first_self_output_index: state.first_self_output_index,
        is_default: state.is_default,
      })
    Some(support) =>
      if !state.self_iteration_seen {
        let grounded = support.grounded_prefix.copy()
        grounded.push(term)
        Ok({
          support: Some({
            independent: support.independent,
            grounded_prefix: grounded,
          }),
          terms,
          self_iteration_seen: false,
          first_self_output_index: state.first_self_output_index,
          is_default: state.is_default,
        })
      } else if index >= supported_position_count(support) {
        Err(
          bottom_err(
            CycleError,
            "element at index \{index} not allowed by earlier comprehension or reference cycle",
          ),
        )
      } else {
        let first = match state.first_self_output_index {
          None => Some(index)
          Some(_) => state.first_self_output_index
        }
        Ok({
          support: Some(support),
          terms,
          self_iteration_seen: true,
          first_self_output_index: first,
          is_default: state.is_default,
        })
      }
  }
}

///|
fn Evaluator::resolve_owned_iteration_input(
  self : Evaluator,
  scope : Scope,
  source_expr : @syntax.Expr,
  prep : ListPreparationContext,
  state : ListExpansionState,
) -> Result[OwnedIterationOutcome, Value] {
  match self.classify_list_source_binding(scope, source_expr, prep.owner) {
    Err(v) => Err(v)
    Ok(ListIterationOwner) =>
      match prep.basis {
        WaitingBasis => Ok(OwnedWaiting)
        FailedBasis(v) => Ok(OwnedFailed(v))
        ChoiceBasis(pid) => Ok(OwnedChoice(pid))
        ReadyBasis(_) | NoIndependentBasis =>
          match self.build_supported_iteration_snapshot(state) {
            ListSnapshotReady(snapshot) =>
              if snapshot.supported_count != snapshot.positions.length() {
                Ok(
                  OwnedFailed(
                    bottom_err(
                      Incomplete,
                      "list iteration snapshot mismatch: positions=\{snapshot.positions.length()} supported=\{snapshot.supported_count} tails=\{snapshot.tails.length()} open=\{snapshot.open_list}",
                    ),
                  ),
                )
              } else {
                Ok(OwnedPositions(snapshot))
              }
            ListSnapshotFailed(v) => Ok(OwnedFailed(v))
          }
      }
    Ok(_) => Ok(NotOwnedIteration)
  }
}

///|
fn list_check_field_use(
  reads : Array[Array[String]],
  additions : Array[Array[String]],
  span? : @syntax.Span,
) -> CueError? {
  for path in additions {
    if !path.is_empty() && list_path_contains(reads, path) {
      let leaf = path[path.length() - 1]
      return Some(
        CueError::new(
          ValueConflict,
          "cannot add field " + leaf + ": was already used",
          span?,
        ),
      )
    }
  }
  None
}

///|
/// Traverse occurrences, not a table indexed by label. A conjunction or
/// embedded struct can supply several independent RHSs at the same path.
fn list_expr_additions(
  scope : Scope?,
  expr : @syntax.Expr,
  prefix : Array[String],
  out : Array[Array[String]],
  depth : Int32,
) -> Unit {
  if depth > 64 {
    return
  }
  match unwrap_plan_parens(expr) {
    Struct(decls, _) =>
      list_decl_additions(scope, decls, prefix, out, depth + 1)
    Binary(And, a, b, _) => {
      list_expr_additions(scope, a, prefix, out, depth + 1)
      list_expr_additions(scope, b, prefix, out, depth + 1)
    }
    Selector(base, Ident(key, Regular), _)
    | Selector(base, StringLit(key), _)
    | Index(base, String(key, _), _) => {
      // Take only the selected subtree of the contributed occurrence.
      // An element alias yields no added paths; never convert a pass-through
      // projection on that alias to a write on the containing field.
      let parts = []
      list_expr_additions(scope, base, [], parts, depth + 1)
      let mut found = false
      for path in parts {
        if path.length() > 0 && path[0] == key {
          let sub = prefix.copy()
          for i in 1..<path.length() {
            sub.push(path[i])
          }
          out.push(sub)
          found = true
        }
      }
      if !found && !prefix.is_empty() {
        out.push(prefix)
      }
    }
    Ident(name, kind, _) => {
      let mut cur = scope
      while cur is Some(sc) {
        if sc.element_terms.contains(name) {
          return
        }
        if kind == Regular {
          for binding in sc.lets {
            if binding.name == name {
              list_expr_additions(
                Some(binding.decl_scope),
                binding.expr,
                prefix,
                out,
                depth + 1,
              )
              return
            }
          }
        }
        if find_field_group(sc, kind, name) is Some(group) {
          for entry in group.entries {
            match entry.payload {
              FieldExpr(rhs) =>
                list_expr_additions(
                  Some(entry.scope),
                  rhs,
                  prefix,
                  out,
                  depth + 1,
                )
              FieldValue(Struct(v), _, _) =>
                list_value_struct_contribs(v, prefix, out, depth + 1)
              _ => out.push(prefix)
            }
          }
          return
        }
        cur = sc.parent
      }
      out.push(prefix)
    }
    _ => out.push(prefix)
  }
}

///|
fn list_decl_additions(
  scope : Scope?,
  decls : Array[@syntax.Decl],
  prefix : Array[String],
  out : Array[Array[String]],
  depth : Int32,
) -> Unit {
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) if !labels.is_empty() => {
        let (label, rhs) = desugar_chained_field(labels, value, attrs, span)
        match label.label {
          Ident(name, Regular, _) | StringLit(name, _) =>
            list_expr_additions(
              scope,
              rhs,
              list_path_add(prefix, name),
              out,
              depth,
            )
          _ => () // Dynamic keys are checked at their resolved contribution.
        }
      }
      Embed(expr, _, _) => list_expr_additions(scope, expr, prefix, out, depth)
      _ => () // A comprehension contributes only on an actual yield.
    }
  }
}

///|
fn list_value_struct_contribs(
  sv : StructValue,
  prefix : Array[String],
  out : Array[Array[String]],
  depth : Int32,
) -> Unit {
  if depth > 64 {
    return
  }
  for f in sv.fields {
    if f.kind == Regular {
      let np = list_path_add(prefix, f.name)
      match f.value {
        Struct(s2) => {
          let nested : Array[Array[String]] = []
          list_value_struct_contribs(s2, np, nested, depth + 1)
          if nested.is_empty() {
            out.push(np)
          } else {
            for p in nested {
              out.push(p)
            }
          }
        }
        _ => out.push(np)
      }
    }
  }
}

///|
fn Evaluator::collect_list_term_contribs(
  self : Evaluator,
  pid : Int32,
  skip : Map[Int32, Bool],
  prefix : Array[String],
  out : Array[Array[String]],
  depth : Int32,
) -> Unit {
  if depth > 64 {
    return
  }
  if skip.contains(pid) {
    return
  }
  match self.plan_nodes[pid] {
    PConjunction(ids) =>
      for id in ids {
        self.collect_list_term_contribs(id, skip, prefix, out, depth + 1)
      }
    PBinding(inner, _) | PClosed(inner, _) | PShallowClosed(inner, _) =>
      self.collect_list_term_contribs(inner, skip, prefix, out, depth + 1)
    PStruct(node) =>
      list_decl_additions(node.parent_scope, node.decls, prefix, out, depth + 1)
    PValue(Struct(sv), _, _) =>
      list_value_struct_contribs(sv, prefix, out, depth + 1)
    PValue(_, _, _) => ()
    _ => ()
  }
}

///|
fn Evaluator::list_check_body_contribs(
  self : Evaluator,
  term : Int32,
  body_expr : @syntax.Expr,
) -> Unit {
  let n = self.list_read_frames.length()
  if n == 0 {
    return
  }
  let frame = self.list_read_frames[n - 1]
  if frame.reads.is_empty() {
    return
  }
  let contribs : Array[Array[String]] = []
  self.collect_list_term_contribs(term, frame.origin_parts, [], contribs, 0)
  if frame.violation is None {
    frame.violation = list_check_field_use(
      frame.reads,
      contribs,
      span=body_expr.span(),
    )
  }
}

///|
fn list_source_occurrence(scope : Scope) -> ListOccurrence? {
  let mut current = Some(scope)
  while current is Some(sc) {
    if sc.list_occurrence is Some(link) {
      return Some(link)
    }
    current = sc.parent
  }
  None
}

///|
/// Each actual source evaluation gets its own mutable read set. No reads
/// are stored on a shared plan or on an evaluated list position.
fn Evaluator::list_enter_source(
  self : Evaluator,
  scope : Scope,
  idx : Int32,
) -> ListReadFrame? {
  guard idx == 0 && list_source_occurrence(scope) is Some(link) else {
    return None
  }
  let frame : ListReadFrame = {
    origin_plan: link.origin,
    origin_parts: link.parts,
    reads: [],
    slot_prefixes: Map([]),
    recording: false,
    dep_stack: [],
    violation: None,
  }
  self.list_read_frames.push(frame)
  Some(frame)
}

///|
fn list_expr_nested_dynamic(expr : @syntax.Expr) -> Bool {
  match unwrap_plan_parens(expr) {
    Struct(ds, _) =>
      ds.any(fn(d) {
        match d {
          Field(ls, rhs, _, _) =>
            ls.any(fn(l) {
              l.label is DynamicExpr(_, _) || l.label is DynamicInterp(_, _)
            }) ||
            list_expr_nested_dynamic(rhs)
          Embed(e, _, _) => list_expr_nested_dynamic(e)
          Comprehension(_, _, _) => true
          _ => false
        }
      })
    Binary(And, a, b, _) =>
      list_expr_nested_dynamic(a) || list_expr_nested_dynamic(b)
    Ident(_, _, _) | Selector(_, _, _) | Index(_, _, _) => true
    _ => false
  }
}

///|
fn list_decls_deferred(ds : Array[@syntax.Decl]) -> Bool {
  ds.any(fn(d) {
    match d {
      Comprehension(_, _, _) => true
      Field(ls, rhs, _, _) =>
        ls.any(fn(l) {
          l.label is DynamicExpr(_, _) || l.label is DynamicInterp(_, _)
        }) ||
        list_expr_nested_dynamic(rhs)
      Embed(e, _, _) => list_expr_nested_dynamic(e)
      _ => false
    }
  })
}

///|
fn list_mask_plain_field(scope : Scope, name : String) -> Bool {
  guard scope.list_occurrence is Some(link) &&
    link.route is Some(route) &&
    route.mask_inherited else {
    return false
  }
  list_path_contains(link.reads, list_path_add(link.prefix, name))
}

///|
fn Evaluator::list_register_actual_group(
  self : Evaluator,
  group : FieldGroup,
) -> Unit {
  guard self.list_actual_supports.last() is Some(actual) else { return }
  if self.host_frames.last() is Some(host) &&
    host.env is Some(env) &&
    env.phase == HostCollecting {
    return
  }
  for entry in group.entries {
    if entry.scope.list_support_use is Some(proof) {
      actual.push(proof)
    }
  }
}

///|
fn Evaluator::list_rhs_scope(
  self : Evaluator,
  scope : Scope,
  name : String,
  rhs : @syntax.Expr,
  grounding~ : Bool = false,
) -> Scope {
  guard scope.list_occurrence is Some(link) else { return scope }
  let prefix = list_path_add(link.prefix, name)
  let route = match link.route {
    Some(r) =>
      // Only the current actual RHS's direct literal carries the lexical
      // plain-declaration chain. Parentheses unwrap without introducing a
      // participant. A referenced/composed structural RHS enters explicit
      // mode; a later actual comprehension can establish its own admission.
      Some({
        ..r,
        mask_inherited: r.mask_inherited &&
        unwrap_plan_parens(rhs) is Struct(_, _),
      })
    None =>
      if grounding &&
        link.track_ordinary &&
        !self.list_actual_supports.is_empty() {
        let key = "ordinary:" +
          plan_encoded_key([
            scope.id.to_string(),
            name,
            rhs.span().start.offset.to_string(),
          ])
        Some({
          source: key,
          contribution: key,
          reads: link.reads,
          mask_inherited: false,
        })
      } else {
        None
      }
  }
  let proof = match route {
    Some(r) =>
      Some({
        occurrence: link.occurrence,
        source: r.source,
        contribution: r.contribution,
        path: prefix,
        rhs,
        blocked: list_path_contains(r.reads, prefix),
        concrete: false,
        source_reads: r.reads,
      })
    None => None
  }
  if route is None &&
    !(list_expr_nested_dynamic(rhs) &&
    link.reads.any(fn(path) { list_path_strict_prefix(prefix, path) })) {
    return scope
  }
  {
    ..self.new_scope(Some(scope)),
    list_occurrence: Some({ ..link, prefix, route, }),
    list_support_use: proof,
  }
}

///|
fn list_has_nested_grounding_expr(expr : @syntax.Expr, depth : Int32) -> Bool {
  if depth > 64 {
    return false
  }
  match unwrap_plan_parens(expr) {
    Struct(ds, _) => list_has_nested_grounding_decls(ds, depth + 1)
    Binary(And, a, b, _) =>
      list_has_nested_grounding_expr(a, depth + 1) ||
      list_has_nested_grounding_expr(b, depth + 1)
    _ => false
  }
}

///|
fn list_has_nested_grounding_decls(
  ds : Array[@syntax.Decl],
  depth : Int32,
) -> Bool {
  if depth > 64 {
    return false
  }
  ds.any(fn(d) {
    match d {
      Comprehension(_, _, _) => true
      Field(_, rhs, _, _) | Embed(rhs, _, _) =>
        list_has_nested_grounding_expr(rhs, depth + 1)
      _ => false
    }
  })
}

///|
fn Evaluator::list_has_grounding_source(
  self : Evaluator,
  term : Int32,
  skip : Map[Int32, Bool],
  depth~ : Int32 = 0,
) -> Bool {
  if depth > 64 || skip.contains(term) {
    return false
  }
  match self.plan_nodes[term] {
    PStruct(node) => list_has_nested_grounding_decls(node.decls, depth)
    PConjunction(ids) =>
      ids.any(fn(id) {
        self.list_has_grounding_source(id, skip, depth=depth + 1)
      })
    PBinding(id, _) | PClosed(id, _) | PShallowClosed(id, _) =>
      self.list_has_grounding_source(id, skip, depth=depth + 1)
    _ => false
  }
}

///|
/// A distinct lexical parent per yielded source travels with the struct
/// through conjunction flattening, index selection, slices and caching.
fn list_path_strict_prefix(a : Array[String], b : Array[String]) -> Bool {
  if a.length() >= b.length() {
    return false
  }
  for i in 0..<a.length() {
    if a[i] != b[i] {
      return false
    }
  }
  true
}

///|
fn Evaluator::list_link_rhs_term(
  self : Evaluator,
  term : Int32,
  scope : Scope,
) -> Result[Int32, Value] {
  guard scope.list_occurrence is Some(link) &&
    !link.prefix.is_empty() &&
    (
      link.route is Some(_) ||
      link.reads.any(fn(path) { list_path_strict_prefix(link.prefix, path) })
    ) else {
    return Ok(term)
  }
  self.list_link_term(term, link)
}

///|
fn Evaluator::list_check_materialized_projection(
  self : Evaluator,
  target : Int32,
  captured : Array[String],
  outcome : PlanOutcome,
) -> PlanOutcome {
  guard self.list_projection_contribs.get(target) is Some(link) &&
    !self.list_projection_same_origin_path(target, captured, link) else {
    return outcome
  }
  if outcome is PlanReady(Struct(sv), scope) {
    let paths = []
    list_value_struct_contribs(sv, link.prefix, paths, 0)
    if list_check_field_use(link.reads, paths) is Some(err) {
      return PlanReady(Bottom([err]), scope)
    }
  }
  outcome
}

///|
fn Evaluator::list_projection_same_origin_path(
  self : Evaluator,
  target : Int32,
  suffix : Array[String],
  link : ListOccurrence,
) -> Bool {
  guard self.list_projection_origin(target) is Some((binding, prefix)) &&
    link.parts.contains(binding) &&
    !suffix.is_empty() else {
    return false
  }
  let selected = prefix.copy()
  for seg in suffix {
    selected.push(seg)
  }
  list_path_eq(link.prefix, selected)
}

///|
fn Evaluator::list_resolved_projection_contrib(
  self : Evaluator,
  target : Int32,
  pid : Int32,
  captured : Array[String],
) -> Result[Int32, Value] {
  guard self.list_projection_contribs.get(target) is Some(link) else {
    return Ok(pid)
  }
  if self.list_projection_same_origin_path(target, captured, link) {
    return Ok(pid)
  }
  let additions = []
  self.collect_list_term_contribs(pid, link.parts, link.prefix, additions, 0)
  if list_check_field_use(link.reads, additions) is Some(e) {
    return Err(Bottom([e]))
  }
  self.list_link_term(pid, link)
}

///|
fn Evaluator::list_yield_term(
  self : Evaluator,
  term : Int32,
) -> Result[Int32, Value] {
  guard self.list_read_frames.last() is Some(frame) else { return Ok(term) }
  let occurrence = self.next_list_occurrence
  self.next_list_occurrence += 1
  let link : ListOccurrence = {
    occurrence,
    prefix: [],
    route: None,
    track_ordinary: self.list_has_grounding_source(term, frame.origin_parts),
    origin: frame.origin_plan,
    parts: frame.origin_parts,
    reads: frame.reads.copy(),
  }
  self.list_link_term(term, link)
}

///|
fn Evaluator::list_projection_origin(
  self : Evaluator,
  target : Int32,
) -> (Int32, Array[String])? {
  let mut cur = target
  for _ in 0..<self.budget.limits().max_depth {
    if self.list_origin_projection_ids.get(cur) is Some(mark) {
      return Some(mark)
    }
    if self.list_element_binding_ids.contains(cur) {
      return Some((cur, []))
    }
    match self.plan_nodes[cur] {
      PBinding(inner, _) => cur = inner
      _ => break
    }
  }
  None
}

///|
fn Evaluator::list_wrap_origin_projection(
  self : Evaluator,
  target : Int32,
  pid : Int32,
  suffix : Array[String],
) -> Result[Int32, Value] {
  guard !suffix.is_empty() &&
    self.list_projection_origin(target) is Some((origin, prefix)) else {
    return Ok(pid)
  }
  let path = prefix.copy()
  for seg in suffix {
    path.push(seg)
  }
  let key = "list-origin-projection:" + self.plan_nodes.length().to_string()
  match self.alloc_plan(PBinding(pid, key)) {
    Err(v) => Err(v)
    Ok(id) => {
      self.list_origin_projection_ids.set(id, (origin, path))
      Ok(id)
    }
  }
}

///|
fn Evaluator::list_exact_origin_projection(
  self : Evaluator,
  term : Int32,
  link : ListOccurrence,
) -> Bool {
  self.list_projection_origin(term) is Some((binding, path)) &&
  link.parts.contains(binding) &&
  list_path_eq(path, link.prefix)
}

///|
fn list_explicit_occurrence(link : ListOccurrence) -> ListOccurrence {
  match link.route {
    Some(r) => { ..link, route: Some({ ..r, mask_inherited: false, }), }
    None =>
      if link.prefix.is_empty() {
        link
      } else {
        let key = "explicit:" + link.occurrence.to_string()
        {
          ..link,
          route: Some({
            source: key,
            contribution: key,
            reads: link.reads,
            mask_inherited: false,
          }),
        }
      }
  }
}

///|
fn Evaluator::list_explicit_scope(
  self : Evaluator,
  scope : Scope,
  link : ListOccurrence?,
) -> Scope {
  guard link is Some(l) else { return scope }
  guard !l.prefix.is_empty() else { return scope }
  let next = list_explicit_occurrence(l)
  if scope.list_occurrence is Some(existing) &&
    list_body_route_key(existing) == list_body_route_key(next) {
    return scope
  }
  { ..self.new_scope(Some(scope)), list_occurrence: Some(next), }
}

///|
fn list_explicit_slot_error(scope : Scope, group : FieldGroup) -> CueError? {
  guard scope.list_occurrence is Some(link) &&
    link.route is Some(r) &&
    !r.mask_inherited &&
    group.kind == Regular &&
    !group.entries.is_empty() else {
    return None
  }
  let path = list_path_add(link.prefix, group.name)
  let span = match group.entries[0].payload {
    FieldExpr(e) => Some(e.span())
    _ => None
  }
  list_check_field_use(link.reads, [path], span?)
}

///|
fn Evaluator::list_link_term(
  self : Evaluator,
  term : Int32,
  link : ListOccurrence,
) -> Result[Int32, Value] {
  if link.parts.contains(term) || self.list_exact_origin_projection(term, link) {
    return Ok(term)
  }
  match self.plan_nodes[term] {
    PProjection(target, path) => {
      // The projection's own target binding gives its new RHS occurrence a
      // unique, immutable identity even if the referenced plan is shared.
      guard !link.prefix.is_empty() else { return Ok(term) }
      // An origin binding is not enough to identify a passthrough: v.other
      // projected into meta is a distinct addition even if equal-valued.
      // Resolve the actual full path before the exclusion decision.
      let key = "list-contribution:" + self.plan_nodes.length().to_string()
      let binding = match self.alloc_plan(PBinding(target, key)) {
        Ok(id) => id
        Err(v) => return Err(v)
      }
      self.list_projection_contribs.set(binding, link)
      self.alloc_plan(PProjection(binding, path))
    }
    PStruct(node) => {
      let deferred = list_decls_deferred(node.decls)
      guard deferred || link.track_ordinary || link.route is Some(_) else {
        return Ok(term)
      }
      let parent : Scope = {
        ..self.new_scope(node.parent_scope),
        list_occurrence: Some(link),
      }
      self.alloc_plan(PStruct({ ..node, parent_scope: Some(parent), }))
    }
    PConjunction(ids) => {
      let next = ids.copy()
      let mut changed = false
      let link = if link.route is Some(_) && !link.prefix.is_empty() {
        list_explicit_occurrence(link)
      } else {
        link
      }
      for i, id in ids {
        match self.list_link_term(id, link) {
          Err(v) => return Err(v)
          Ok(child) => {
            next[i] = child
            if child != id {
              changed = true
            }
          }
        }
      }
      if changed {
        self.alloc_conjunction(next)
      } else {
        Ok(term)
      }
    }
    PBinding(inner, _) | PClosed(inner, _) | PShallowClosed(inner, _) =>
      match
        self.list_link_term(
          inner,
          if link.route is Some(_) && !link.prefix.is_empty() {
            list_explicit_occurrence(link)
          } else {
            link
          },
        ) {
        Err(v) => Err(v)
        Ok(child) if child == inner => Ok(term)
        Ok(child) =>
          match self.plan_nodes[term] {
            PBinding(_, key) => self.alloc_plan(PBinding(child, key))
            PClosed(_, names) => self.alloc_closed(child, names)
            PShallowClosed(_, names) =>
              self.alloc_plan(PShallowClosed(child, names))
            _ => Ok(term)
          }
      }
    PValue(Struct(sv), _, _) if link.route is Some(r) && !r.mask_inherited => {
      let paths = []
      list_value_struct_contribs(sv, link.prefix, paths, 0)
      if list_check_field_use(link.reads, paths) is Some(e) {
        Err(Bottom([e]))
      } else {
        Ok(term)
      }
    }
    _ => Ok(term)
  }
}

///|
fn Evaluator::list_check_struct_comp_body_decls(
  self : Evaluator,
  scope : Scope,
  body_decls : Array[@syntax.Decl],
  span? : @syntax.Span,
  planned_fields~ : Bool = false,
) -> Unit {
  let n = self.list_read_frames.length()
  if n == 0 {
    return
  }
  let frame = self.list_read_frames[n - 1]
  if frame.violation is Some(_) {
    return
  }
  let contribs : Array[Array[String]] = []
  let link = list_source_occurrence(scope)
  let prefix = match link {
    Some(l) => l.prefix
    None => []
  }
  for decl in body_decls {
    // For planned yields, actual active field contributions are checked at
    // registration. Embedding the origin remains its own explicit operation.
    if planned_fields && link is Some(_) && decl is Field(_, _, _, _) {
      continue
    }
    list_decl_additions(Some(scope), [decl], prefix, contribs, 0)
  }
  let all_reads = frame.reads.copy()
  if link is Some(l) {
    for path in l.reads {
      list_path_add_unique(all_reads, path)
    }
  }
  frame.violation = list_check_field_use(all_reads, contribs, span?)
}

///|
fn list_owner_consumed_field(
  scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  guard kind == Regular && list_source_occurrence(scope) is Some(link) else {
    return false
  }
  list_path_contains(link.reads, list_path_add(link.prefix, name))
}

///|
fn list_bind_consumed_reference(
  scope : Scope,
  name : String,
  alias_name : String?,
  lexical : Bool,
) -> Unit {
  guard list_source_occurrence(scope) is Some(link) else { return }
  let path = list_path_add(link.prefix, name)
  if lexical {
    scope.list_consumed_bindings.set(name, path)
  }
  if alias_name is Some(aname) {
    scope.list_consumed_bindings.set(aname, path)
  }
}

///|
fn Evaluator::list_consumed_plan(
  self : Evaluator,
  scope : Scope,
  path : Array[String],
) -> Result[Int32, Value] {
  guard list_source_occurrence(scope) is Some(link) else {
    return Err(bottom_err(Incomplete, "missing consumed binding origin"))
  }
  let segs = path.map(fn(name) {
    PlanPathField(FieldKey::new(Regular, name, scope.owner_pkg_id))
  })
  self.alloc_plan(PProjection(link.origin, segs))
}

///|
fn list_skip_consumed_plain(scope : Scope, label : @syntax.FieldLabel) -> Bool {
  guard list_source_occurrence(scope) is Some(link) else { return false }
  match label.label {
    Ident(name, Regular, _) | StringLit(name, _) =>
      list_path_contains(link.reads, list_path_add(link.prefix, name))
    _ => false
  }
}

///|
fn Evaluator::list_check_active_field_contribution(
  self : Evaluator,
  scope : Scope,
  contribution : PlanContribution,
  uses : Array[ListSourceUse],
) -> Unit {
  guard self.list_read_frames.last() is Some(frame) &&
    list_source_occurrence(scope) is Some(link) &&
    contribution.kind == Regular &&
    frame.violation is None else {
    return
  }
  let path = list_path_add(link.prefix, contribution.name)
  let additions = []
  list_expr_additions(Some(scope), contribution.expr, path, additions, 0)
  let check = []
  let start = uses.length()
  let inherited_reads = link.reads
  for p in additions {
    if contribution.dynamic_key &&
      (
        list_path_contains(inherited_reads, p) ||
        list_path_contains(frame.reads, p)
      ) {
      check.push(p)
    } else if !self.list_use_checks.is_empty() &&
      !list_path_contains(inherited_reads, p) {
      uses.push({
        occurrence: link.occurrence,
        source: contribution.spec_key,
        contribution: contribution.source_key,
        path: p,
        rhs: contribution.expr,
        blocked: list_path_contains(frame.reads, p),
        concrete: false,
        source_reads: frame.reads.copy(),
      })
    } else if !list_path_contains(inherited_reads, p) {
      check.push(p)
    }
  }
  if start == uses.length() && !self.list_use_checks.is_empty() {
    uses.push({
      occurrence: link.occurrence,
      source: contribution.spec_key,
      contribution: contribution.source_key,
      path,
      rhs: contribution.expr,
      blocked: false,
      concrete: false,
      source_reads: frame.reads.copy(),
    })
  }
  let all_reads = frame.reads.copy()
  for read in inherited_reads {
    list_path_add_unique(all_reads, read)
  }
  frame.violation = list_check_field_use(
    all_reads,
    check,
    span=contribution.expr.span(),
  )
}

///|
fn Evaluator::imported_field_scope(
  self : Evaluator,
  path : String,
) -> (Scope, Int32)? {
  if self.imported_plan_scopes.get(path) is Some(scope) &&
    self.imported_plan_roots.get(path) is Some(id) &&
    self.plan_nodes[id] is PStruct(node) {
    Some((scope, node.owner_pkg_id))
  } else {
    None
  }
}
