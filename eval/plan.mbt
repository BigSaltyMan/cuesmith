///|
priv struct StaticBindingRef {
  ident_kind : @syntax.IdentKind
  name : String
  binding_id : Int32
}

///|
/// Immutable lexical environment used by static name resolution.
///
/// This is deliberately separate from runtime field groups: only ordinary
/// identifier fields, definitions, hidden fields, let bindings, aliases,
/// imports, and comprehension variables create bare-identifier bindings.
priv struct StaticEnv {
  parent : StaticEnv?
  collision : StaticCollisionFrame
  frame_id : Int32
  declaration_path : Array[String]
  bindings : Array[StaticBindingRef]
  lets : Array[StaticBindingRef]
  aliases : Array[StaticBindingRef]
  imports : Array[StaticBindingRef]
  vars : Array[StaticBindingRef]
  declaration_ids : Array[Int32]
}

///|
/// Source-only lexical declaration namespace. Runtime scope reconstruction may
/// include fields from other package files or materialized contributors; those
/// must not participate in the source declaration conflict check.
priv struct StaticCollisionFrame {
  parent : StaticCollisionFrame?
  names : Map[String, StaticCollisionKind]
}

///|
#derive(Eq)
priv enum StaticCollisionKind {
  CollisionDeclLet
  CollisionBareField
  CollisionOtherAlias
  CollisionOtherName
}

///|
fn new_static_collision_frame(
  parent : StaticCollisionFrame?,
) -> StaticCollisionFrame {
  { parent, names: Map([]), }
}

///|
priv enum StaticBindingKind {
  DeclLet
  FieldAlias
  ExprAlias
  PatternAlias
  IterationKey
  IterationValue
  ClauseLet
  LexicalField(@syntax.IdentKind)
  ImportBinding
}

///|
priv enum StaticUsagePolicy {
  RequireReference
  ResolveOnly
  ExternalOnly
}

///|
priv struct StaticBindingRecord {
  id : Int32
  name : String
  kind : StaticBindingKind
  policy : StaticUsagePolicy
  decl_span : @syntax.Span?
  declaration_path : Array[String]
}

///|
priv struct StaticBindingUsage {
  mut referenced : Bool
}

///|
priv enum StaticResolution {
  ResolvedDeclaration(Int32)
  ResolvedExternal
  ResolvedPredeclared
  ResolvedBuiltin
  UnresolvedName
}

///|
priv struct StaticCheckCtx {
  budget : EvalBudget
  errors : Array[CueError]
  declaration_conflicts : Array[CueError]
  mut aborted : Bool
  mut depth : Int32
  mut next_frame_id : Int32
  bindings : Array[StaticBindingRecord]
  usages : Array[StaticBindingUsage]
  active_initializers : Array[Int32]
}

///|
fn StaticCheckCtx::new(budget : EvalBudget) -> StaticCheckCtx {
  {
    budget,
    errors: [],
    declaration_conflicts: [],
    aborted: false,
    depth: 0,
    next_frame_id: 0,
    bindings: [],
    usages: [],
    active_initializers: [],
  }
}

///|
priv struct StaticDeclCheckOutcome {
  errors : Array[CueError]
  completed : Bool
}

///|
fn StaticCheckCtx::abort_limit(self : StaticCheckCtx, message : String) -> Unit {
  if !self.aborted {
    self.aborted = true
    self.errors.push(CueError::new(ResourceLimit, message))
  }
}

///|
fn StaticCheckCtx::enter(self : StaticCheckCtx) -> Bool {
  if self.aborted {
    return false
  }
  if self.depth >= self.budget.limits().max_depth {
    self.abort_limit(
      LimitError::MaxDepthExceeded(
        self.depth + 1,
        self.budget.limits().max_depth,
      ).message(),
    )
    return false
  }
  self.depth += 1
  true
}

///|
fn StaticCheckCtx::leave(self : StaticCheckCtx) -> Unit {
  if self.depth > 0 {
    self.depth -= 1
  }
}

///|
fn new_static_frame(
  ctx : StaticCheckCtx,
  parent : StaticEnv?,
  path : Array[String],
) -> StaticEnv {
  let frame_id = ctx.next_frame_id
  ctx.next_frame_id += 1
  {
    parent,
    collision: new_static_collision_frame(parent.map(fn(p) { p.collision })),
    frame_id,
    declaration_path: path.copy(),
    bindings: [],
    lets: [],
    aliases: [],
    imports: [],
    vars: [],
    declaration_ids: [],
  }
}

///|
/// C08: a declaration let cannot be hidden by a bare identifier field in
/// a descendant lexical scope. The reverse in the same block is the same
/// mixed declaration conflict. Preserve existing lexical alias shadowing of
/// outer fields/imports; that is a distinct compatibility contract in CueSmith.
/// Other actual lexical names remain in the table to honor nearest binding.
fn register_static_collision(
  ctx : StaticCheckCtx,
  frame : StaticCollisionFrame,
  name : String,
  kind : StaticCollisionKind,
  span : @syntax.Span?,
  prefix : Array[String],
) -> Unit {
  if ctx.aborted || name == "_" {
    return
  }
  let mut cur : StaticCollisionFrame? = Some(frame)
  let mut same_block = true
  while cur is Some(sc) {
    match sc.names.get(name) {
      Some(existing) => {
        if (existing == CollisionDeclLet && kind == CollisionBareField) ||
          (
            same_block &&
            existing == CollisionBareField &&
            kind == CollisionDeclLet
          ) {
          ctx.declaration_conflicts.push({
            path: prefix.copy(),
            kind: SyntaxError,
            message: "cannot have both alias and field with name \"\{name}\" in same scope",
            span,
          })
          return
        }
        break
      }
      None => {
        cur = sc.parent
        same_block = false
      }
    }
  }
  frame.names[name] = kind
}

///|
fn new_static_binding(
  ctx : StaticCheckCtx,
  name : String,
  kind : StaticBindingKind,
  policy : StaticUsagePolicy,
  span : @syntax.Span?,
  declaration_path : Array[String],
) -> Int32 {
  let id = ctx.bindings.length()
  ctx.bindings.push({
    id,
    name,
    kind,
    policy,
    decl_span: span,
    declaration_path: declaration_path.copy(),
  })
  ctx.usages.push({ referenced: false, })
  id
}

///|
fn static_env_from_scope_with_ctx(
  ctx : StaticCheckCtx,
  scope : Scope,
) -> StaticEnv {
  let parent = match scope.parent {
    Some(p) => Some(static_env_from_scope_with_ctx(ctx, p))
    None => None
  }
  let frame = new_static_frame(ctx, parent, [])
  for pair in scope.lexical_fields {
    let kind = pair.0
    let name = pair.1
    let id = new_static_binding(
      ctx,
      name,
      LexicalField(kind),
      ExternalOnly,
      None,
      [],
    )
    frame.bindings.push({ ident_kind: kind, name, binding_id: id, })
  }
  for lb in scope.lets {
    let id = new_static_binding(ctx, lb.name, DeclLet, ExternalOnly, None, [])
    frame.lets.push({ ident_kind: Regular, name: lb.name, binding_id: id, })
  }
  for ab in scope.aliases {
    let alias_kind = match ab.target {
      AliasTarget::FieldAlias(_, _, _) => StaticBindingKind::FieldAlias
      _ => StaticBindingKind::ExprAlias
    }
    let id = new_static_binding(ctx, ab.name, alias_kind, ExternalOnly, None, [])
    frame.aliases.push({ ident_kind: Regular, name: ab.name, binding_id: id, })
  }
  for pair in scope.imports {
    let id = new_static_binding(
      ctx,
      pair.0,
      ImportBinding,
      ExternalOnly,
      None,
      [],
    )
    frame.imports.push({ ident_kind: Regular, name: pair.0, binding_id: id, })
  }
  frame
}

///|
fn add_external_static_imports(
  ctx : StaticCheckCtx,
  frame : StaticEnv,
  imports : Array[(String, String)],
) -> Unit {
  for pair in imports {
    register_static_collision(
      ctx,
      frame.collision,
      pair.0,
      CollisionOtherName,
      None,
      frame.declaration_path,
    )
    let id = new_static_binding(
      ctx,
      pair.0,
      ImportBinding,
      ExternalOnly,
      None,
      [],
    )
    frame.imports.push({ ident_kind: Regular, name: pair.0, binding_id: id, })
  }
}

///|
fn is_active_static_initializer(ctx : StaticCheckCtx, id : Int32) -> Bool {
  for active in ctx.active_initializers {
    if active == id {
      return true
    }
  }
  false
}

///|
fn static_resolution_from_ref(
  ctx : StaticCheckCtx,
  binding_ref : StaticBindingRef,
) -> StaticResolution? {
  if binding_ref.binding_id < 0 {
    return Some(ResolvedExternal)
  }
  if is_active_static_initializer(ctx, binding_ref.binding_id) {
    return None
  }
  let record = ctx.bindings[binding_ref.binding_id]
  match record.policy {
    ExternalOnly => Some(ResolvedExternal)
    _ => Some(ResolvedDeclaration(record.id))
  }
}

///|
fn static_builtin_function_name(name : String) -> Bool {
  match name {
    "close" | "len" | "and" | "or" | "div" | "mod" | "quo" | "rem" | "matchN" =>
      true
    _ => false
  }
}

///|
fn resolve_static_binding(
  ctx : StaticCheckCtx,
  env : StaticEnv,
  kind : @syntax.IdentKind,
  name : String,
) -> StaticResolution {
  // Reserved absolute identifiers never participate in lexical resolution.
  if kind == Regular && name.has_prefix("__") {
    if absolute_builtin_function(name) is Some(_) {
      return ResolvedBuiltin
    }
    return if lookup_predeclared(name) is Some(_) {
      ResolvedPredeclared
    } else {
      UnresolvedName
    }
  }
  let mut cur : StaticEnv? = Some(env)
  while cur is Some(frame) {
    if kind == Regular {
      for binding_ref in frame.vars {
        if binding_ref.name == name {
          match static_resolution_from_ref(ctx, binding_ref) {
            Some(r) => return r
            None => ()
          }
        }
      }
      for binding_ref in frame.lets {
        if binding_ref.name == name {
          match static_resolution_from_ref(ctx, binding_ref) {
            Some(r) => return r
            None => ()
          }
        }
      }
      for binding_ref in frame.aliases {
        if binding_ref.name == name {
          match static_resolution_from_ref(ctx, binding_ref) {
            Some(r) => return r
            None => ()
          }
        }
      }
      for binding_ref in frame.imports {
        if binding_ref.name == name {
          match static_resolution_from_ref(ctx, binding_ref) {
            Some(r) => return r
            None => ()
          }
        }
      }
    }
    for binding_ref in frame.bindings {
      if binding_ref.ident_kind == kind && binding_ref.name == name {
        match static_resolution_from_ref(ctx, binding_ref) {
          Some(r) => return r
          None => ()
        }
      }
    }
    cur = frame.parent
  }
  if kind == Regular {
    if static_builtin_function_name(name) {
      return ResolvedBuiltin
    }
    match lookup_predeclared(name) {
      Some(_) => return ResolvedPredeclared
      None => ()
    }
  }
  UnresolvedName
}

///|
fn static_name_is_bound(
  ctx : StaticCheckCtx,
  env : StaticEnv,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  match resolve_static_binding(ctx, env, kind, name) {
    UnresolvedName => false
    _ => true
  }
}

///|
fn record_static_reference(
  ctx : StaticCheckCtx,
  binding_id : Int32,
  reference_span : @syntax.Span,
) -> Unit {
  ignore(reference_span)
  if ctx.aborted || binding_id < 0 {
    return
  }
  let record = ctx.bindings[binding_id]
  match record.policy {
    RequireReference => ctx.usages[binding_id].referenced = true
    ResolveOnly | ExternalOnly => ()
  }
}

///|
fn push_static_error(
  errors : Array[CueError],
  kind : CueErrorKind,
  message : String,
  span : @syntax.Span,
  prefix : Array[String],
) -> Unit {
  errors.push({ path: prefix.copy(), kind, message, span: Some(span), })
}

///|
fn push_static_undefined(
  errors : Array[CueError],
  name : String,
  span : @syntax.Span,
  prefix : Array[String],
) -> Unit {
  push_static_error(
    errors,
    UndefinedRef,
    "undefined reference `\{name}`",
    span,
    prefix,
  )
}

///|
fn push_static_unreferenced(
  ctx : StaticCheckCtx,
  decl : StaticBindingRecord,
) -> Unit {
  match decl.decl_span {
    Some(span) =>
      push_static_error(
        ctx.errors,
        SyntaxError,
        "unreferenced alias or let clause \{decl.name}",
        span,
        decl.declaration_path,
      )
    None => ()
  }
}

///|
fn static_check_expr(
  ctx : StaticCheckCtx,
  env : StaticEnv,
  expr : @syntax.Expr,
  prefix : Array[String],
) -> Unit {
  if !ctx.enter() {
    return
  }
  match expr {
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_) => ()
    StringInterp(parts, _) =>
      for part in parts {
        if ctx.aborted {
          break
        }
        match part {
          Text(_) => ()
          Expr(e) => static_check_expr(ctx, env, e, prefix)
        }
      }
    BytesInterp(parts, _) =>
      for part in parts {
        if ctx.aborted {
          break
        }
        match part {
          BytesChunk(_) => ()
          Expr(e) => static_check_expr(ctx, env, e, prefix)
        }
      }
    Ident(name, kind, span) =>
      if !ctx.aborted && consume_static_step(ctx) {
        match resolve_static_binding(ctx, env, kind, name) {
          ResolvedDeclaration(id) => record_static_reference(ctx, id, span)
          ResolvedExternal | ResolvedPredeclared | ResolvedBuiltin => ()
          UnresolvedName =>
            if !static_name_is_bound(ctx, env, kind, name) {
              push_static_undefined(ctx.errors, name, span, prefix)
            }
        }
      }
    Unary(_, inner, _) => static_check_expr(ctx, env, inner, prefix)
    Binary(_, left, right, _) => {
      static_check_expr(ctx, env, left, prefix)
      static_check_expr(ctx, env, right, prefix)
    }
    Struct(decls, _) =>
      if !ctx.aborted {
        static_check_decl_frame(ctx, Some(env), decls, prefix)
      }
    List(elems, tail, _, _) => {
      for elem in elems {
        if ctx.aborted {
          break
        }
        match elem {
          Expr(e) => static_check_expr(ctx, env, e, prefix)
          Comprehension(clauses, body, _) => {
            let comp_env = static_check_clauses(ctx, env, clauses, prefix)
            static_check_expr(ctx, comp_env, body, prefix)
          }
        }
      }
      match tail {
        Some(t) => if !ctx.aborted { static_check_expr(ctx, env, t, prefix) }
        None => ()
      }
    }
    Selector(target, _, _) => static_check_expr(ctx, env, target, prefix)
    Index(target, index, _) => {
      static_check_expr(ctx, env, target, prefix)
      static_check_expr(ctx, env, index, prefix)
    }
    Slice(target, low, high, _) => {
      static_check_expr(ctx, env, target, prefix)
      match low {
        Some(e) => static_check_expr(ctx, env, e, prefix)
        None => ()
      }
      match high {
        Some(e) => static_check_expr(ctx, env, e, prefix)
        None => ()
      }
    }
    Call(callee, args, _) => {
      static_check_expr(ctx, env, callee, prefix)
      for arg in args {
        if ctx.aborted {
          break
        }
        static_check_expr(ctx, env, arg, prefix)
      }
    }
    Paren(inner, _) => static_check_expr(ctx, env, inner, prefix)
    Alias(name, inner, span) =>
      if !ctx.aborted {
        let parent_path = env.declaration_path.copy()
        let child = new_static_frame(ctx, Some(env), prefix)
        register_static_collision(
          ctx,
          child.collision,
          name,
          CollisionOtherAlias,
          Some(span),
          parent_path,
        )
        let id = new_static_binding(
          ctx,
          name,
          ExprAlias,
          RequireReference,
          Some(span),
          parent_path,
        )
        child.aliases.push({ ident_kind: Regular, name, binding_id: id, })
        child.declaration_ids.push(id)
        match inner {
          Struct(decls, _) => {
            let body = {
              ..child,
              collision: new_static_collision_frame(Some(child.collision)),
            }
            let primary_ids = register_static_decls_into_frame(
              ctx,
              body,
              decls,
              prefix,
              [],
            )
            static_check_registered_decls(ctx, body, decls, prefix, primary_ids)
          }
          _ => static_check_expr(ctx, child, inner, prefix)
        }
        if !ctx.aborted {
          finalize_static_frame(ctx, child)
        }
      }
  }
  ctx.leave()
}

///|
fn static_check_clauses(
  ctx : StaticCheckCtx,
  env : StaticEnv,
  clauses : Array[@syntax.Clause],
  prefix : Array[String],
) -> StaticEnv {
  if !ctx.enter() {
    return env
  }
  let mut cur = env
  for clause in clauses {
    if ctx.aborted {
      break
    }
    match clause {
      For(key_name, value_name, source, span) => {
        static_check_expr(ctx, cur, source, prefix)
        if ctx.aborted {
          break
        }
        let child = new_static_frame(ctx, Some(cur), prefix)
        match key_name {
          Some(k) => {
            register_static_collision(
              ctx,
              child.collision,
              k,
              CollisionOtherName,
              Some(span),
              prefix,
            )
            let id = new_static_binding(
              ctx,
              k,
              IterationKey,
              ResolveOnly,
              Some(span),
              prefix,
            )
            child.vars.push({ ident_kind: Regular, name: k, binding_id: id, })
            child.declaration_ids.push(id)
          }
          None => ()
        }
        register_static_collision(
          ctx,
          child.collision,
          value_name,
          CollisionOtherName,
          Some(span),
          prefix,
        )
        let value_id = new_static_binding(
          ctx,
          value_name,
          IterationValue,
          ResolveOnly,
          Some(span),
          prefix,
        )
        child.vars.push({
          ident_kind: Regular,
          name: value_name,
          binding_id: value_id,
        })
        child.declaration_ids.push(value_id)
        cur = child
      }
      If(cond, _) => static_check_expr(ctx, cur, cond, prefix)
      Let(name, value, span) => {
        static_check_expr(ctx, cur, value, prefix)
        if ctx.aborted {
          break
        }
        let child = new_static_frame(ctx, Some(cur), prefix)
        register_static_collision(
          ctx,
          child.collision,
          name,
          CollisionOtherName,
          Some(span),
          prefix,
        )
        let id = new_static_binding(
          ctx,
          name,
          ClauseLet,
          ResolveOnly,
          Some(span),
          prefix,
        )
        child.vars.push({ ident_kind: Regular, name, binding_id: id, })
        child.declaration_ids.push(id)
        cur = child
      }
    }
  }
  ctx.leave()
  cur
}

///|
fn consume_static_step(ctx : StaticCheckCtx) -> Bool {
  match ctx.budget.consume_step() {
    Err(e) => {
      ctx.abort_limit(e.message())
      false
    }
    Ok(_) => true
  }
}

///|
fn register_static_decls_into_frame(
  ctx : StaticCheckCtx,
  frame : StaticEnv,
  decls : Array[@syntax.Decl],
  prefix : Array[String],
  scope_imports : Array[(String, String)],
) -> Array[Int32] {
  add_external_static_imports(ctx, frame, scope_imports)
  let primary_ids : Array[Int32] = Array::make(decls.length(), -1)
  for di, decl in decls {
    if ctx.aborted {
      break
    }
    match decl {
      Field(labels, value, attrs, span) => {
        if labels.is_empty() {
          continue
        }
        let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
        if first.alias_name is Some(_) && !consume_static_step(ctx) {
          break
        }
        match (first.alias_name, first.label) {
          (Some(alias_name), Pattern(_, _, _)) => ignore(alias_name)
          (Some(alias_name), _) =>
            register_static_collision(
              ctx,
              frame.collision,
              alias_name,
              CollisionOtherAlias,
              Some(first.span),
              prefix,
            )
          (None, _) => ()
        }
        match first.label {
          Ident(name, _, _) => {
            let rhs_span = match rhs {
              Alias(_, inner, _) => inner.span()
              _ => rhs.span()
            }
            register_static_collision(
              ctx,
              frame.collision,
              name,
              CollisionBareField,
              Some(rhs_span),
              prefix,
            )
          }
          _ => ()
        }
        match first.label {
          Ident(name, kind, label_span) => {
            if name == "_" || name.has_prefix("__") {
              push_static_error(
                ctx.errors,
                SyntaxError,
                if name == "_" {
                  "cannot use _ as label"
                } else {
                  "identifiers starting with '__' are reserved"
                },
                label_span,
                prefix,
              )
              continue
            }
            let id = new_static_binding(
              ctx,
              name,
              LexicalField(kind),
              ResolveOnly,
              Some(label_span),
              prefix,
            )
            frame.bindings.push({ ident_kind: kind, name, binding_id: id, })
            frame.declaration_ids.push(id)
            primary_ids[di] = id
          }
          StringLit(_, _) => ()
          DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) => ()
        }
        match first.alias_name {
          Some(alias_name) => {
            let alias_kind = match first.label {
              Ident(_, _, _) | StringLit(_, _) => StaticBindingKind::FieldAlias
              _ => StaticBindingKind::ExprAlias
            }
            let aid = new_static_binding(
              ctx,
              alias_name,
              alias_kind,
              RequireReference,
              Some(first.span),
              prefix,
            )
            frame.aliases.push({
              ident_kind: Regular,
              name: alias_name,
              binding_id: aid,
            })
            frame.declaration_ids.push(aid)
          }
          None => ()
        }
      }
      Let(name, _, span) => {
        if !consume_static_step(ctx) {
          break
        }
        register_static_collision(
          ctx,
          frame.collision,
          name,
          CollisionDeclLet,
          Some(span),
          prefix,
        )
        let id = new_static_binding(
          ctx,
          name,
          DeclLet,
          RequireReference,
          Some(span),
          prefix,
        )
        frame.lets.push({ ident_kind: Regular, name, binding_id: id, })
        frame.declaration_ids.push(id)
        primary_ids[di] = id
      }
      Embed(_, _, _) | Ellipsis(_) | Attribute(_) | Comprehension(_, _, _) => ()
    }
  }
  primary_ids
}

///|
fn collect_static_frame_bindings(
  ctx : StaticCheckCtx,
  parent : StaticEnv?,
  decls : Array[@syntax.Decl],
  prefix : Array[String],
  scope_imports : Array[(String, String)],
) -> (StaticEnv, Array[Int32]) {
  let frame = new_static_frame(ctx, parent, prefix)
  let primary_ids = register_static_decls_into_frame(
    ctx, frame, decls, prefix, scope_imports,
  )
  (frame, primary_ids)
}

///|
fn static_check_registered_decls(
  ctx : StaticCheckCtx,
  env : StaticEnv,
  decls : Array[@syntax.Decl],
  prefix : Array[String],
  primary_ids : Array[Int32],
) -> Unit {
  for di, decl in decls {
    if ctx.aborted {
      break
    }
    match decl {
      Field(labels, value, attrs, span) => {
        if labels.is_empty() {
          continue
        }
        let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
        match first.label {
          Ident(name, _, _) => {
            let path = prefix.copy()
            path.push(name)
            static_check_expr(ctx, env, rhs, path)
          }
          StringLit(name, _) => {
            let path = prefix.copy()
            path.push(name)
            static_check_expr(ctx, env, rhs, path)
          }
          DynamicExpr(expr, _) => {
            static_check_expr(ctx, env, expr, prefix)
            if !ctx.aborted {
              static_check_expr(ctx, env, rhs, prefix)
            }
          }
          DynamicInterp(parts, _) => {
            for part in parts {
              if ctx.aborted {
                break
              }
              match part {
                Text(_) => ()
                Expr(e) => static_check_expr(ctx, env, e, prefix)
              }
            }
            if !ctx.aborted {
              static_check_expr(ctx, env, rhs, prefix)
            }
          }
          Pattern(alias_opt, key_expr, label_span) => {
            let pattern_scope = new_static_collision_frame(Some(env.collision))
            match first.alias_name {
              Some(name) =>
                register_static_collision(
                  ctx,
                  pattern_scope,
                  name,
                  CollisionOtherAlias,
                  Some(first.span),
                  prefix,
                )
              None => ()
            }
            match alias_opt {
              Some(name) =>
                register_static_collision(
                  ctx,
                  pattern_scope,
                  name,
                  CollisionOtherAlias,
                  Some(key_expr.span()),
                  prefix,
                )
              None => ()
            }
            let pattern_env = { ..env, collision: pattern_scope, }
            static_check_expr(ctx, pattern_env, key_expr, prefix)
            if !ctx.aborted {
              match alias_opt {
                Some(alias_name) => {
                  let child = new_static_frame(
                    ctx,
                    Some(env),
                    env.declaration_path,
                  )
                  let child = { ..child, collision: pattern_scope, }
                  let aid = new_static_binding(
                    ctx,
                    alias_name,
                    PatternAlias,
                    ResolveOnly,
                    Some(label_span),
                    env.declaration_path,
                  )
                  child.aliases.push({
                    ident_kind: Regular,
                    name: alias_name,
                    binding_id: aid,
                  })
                  child.declaration_ids.push(aid)
                  static_check_expr(ctx, child, rhs, prefix)
                  if !ctx.aborted {
                    finalize_static_frame(ctx, child)
                  }
                }
                None => static_check_expr(ctx, pattern_env, rhs, prefix)
              }
            }
          }
        }
      }
      Let(name, value, _) => {
        let id = if di < primary_ids.length() { primary_ids[di] } else { -1 }
        if id >= 0 {
          ctx.active_initializers.push(id)
        }
        let path = prefix.copy()
        path.push("let[]")
        let saved_collision = env.collision.names.get(name)
        env.collision.names.remove(name)
        static_check_expr(ctx, env, value, path)
        match saved_collision {
          Some(kind) => env.collision.names[name] = kind
          None => ()
        }
        if id >= 0 {
          ignore(ctx.active_initializers.pop())
        }
      }
      Embed(expr, _, _) =>
        if !ctx.aborted {
          static_check_expr(ctx, env, expr, prefix)
        }
      Ellipsis(_) | Attribute(_) => ()
      Comprehension(clauses, body, _) => {
        let comp_env = static_check_clauses(ctx, env, clauses, prefix)
        if !ctx.aborted && ctx.enter() {
          static_check_decl_frame(ctx, Some(comp_env), body, prefix)
          ctx.leave()
        }
      }
    }
  }
}

///|
fn finalize_static_frame(ctx : StaticCheckCtx, env : StaticEnv) -> Unit {
  ignore(env.frame_id)
  if ctx.aborted {
    return
  }
  for id in env.declaration_ids {
    if ctx.aborted {
      break
    }
    if id < 0 {
      continue
    }
    let decl = ctx.bindings[id]
    match decl.policy {
      RequireReference => {
        let enforce = match decl.kind {
          DeclLet | FieldAlias | ExprAlias => true
          PatternAlias
          | IterationKey
          | IterationValue
          | ClauseLet
          | ImportBinding => false
          LexicalField(ident_kind) => {
            ignore(ident_kind)
            false
          }
        }
        if enforce && !consume_static_step(ctx) {
          break
        }
        if enforce && !ctx.usages[id].referenced {
          push_static_unreferenced(ctx, decl)
        }
      }
      ResolveOnly | ExternalOnly => ()
    }
  }
}

///|
fn static_check_decl_frame(
  ctx : StaticCheckCtx,
  parent : StaticEnv?,
  decls : Array[@syntax.Decl],
  prefix : Array[String],
) -> Unit {
  if ctx.aborted {
    return
  }
  let (frame, primary_ids) = collect_static_frame_bindings(
    ctx,
    parent,
    decls,
    prefix,
    [],
  )
  if !ctx.aborted {
    static_check_registered_decls(ctx, frame, decls, prefix, primary_ids)
  }
  if !ctx.aborted {
    finalize_static_frame(ctx, frame)
  }
}

///|
fn static_env_current_scope_fallback_with_ctx(
  ctx : StaticCheckCtx,
  scope : Scope,
) -> StaticEnv {
  let parent = match scope.parent {
    Some(p) => Some(static_env_from_scope_with_ctx(ctx, p))
    None => None
  }
  let frame = new_static_frame(ctx, parent, [])
  for pair in scope.lexical_fields {
    let kind = pair.0
    let name = pair.1
    let id = new_static_binding(
      ctx,
      name,
      LexicalField(kind),
      ExternalOnly,
      None,
      [],
    )
    frame.bindings.push({ ident_kind: kind, name, binding_id: id, })
  }
  for ab in scope.aliases {
    let alias_kind = match ab.target {
      AliasTarget::FieldAlias(_, _, _) => StaticBindingKind::FieldAlias
      _ => StaticBindingKind::ExprAlias
    }
    let id = new_static_binding(ctx, ab.name, alias_kind, ExternalOnly, None, [])
    frame.aliases.push({ ident_kind: Regular, name: ab.name, binding_id: id, })
  }
  for pair in scope.imports {
    let id = new_static_binding(
      ctx,
      pair.0,
      ImportBinding,
      ExternalOnly,
      None,
      [],
    )
    frame.imports.push({ ident_kind: Regular, name: pair.0, binding_id: id, })
  }
  frame
}

///|
fn run_static_declaration_check_with_ctx(
  ctx : StaticCheckCtx,
  parent_env : StaticEnv?,
  scope_imports : Array[(String, String)],
  decls : Array[@syntax.Decl],
  prefix : Array[String],
) -> StaticDeclCheckOutcome {
  let (frame, primary_ids) = collect_static_frame_bindings(
    ctx, parent_env, decls, prefix, scope_imports,
  )
  if !ctx.aborted {
    static_check_registered_decls(ctx, frame, decls, prefix, primary_ids)
  }
  if !ctx.aborted {
    finalize_static_frame(ctx, frame)
  }
  let errors = if !ctx.aborted && !ctx.declaration_conflicts.is_empty() {
    ctx.declaration_conflicts.copy()
  } else {
    ctx.errors.copy()
  }
  { errors, completed: !ctx.aborted, }
}

///|
fn run_static_declaration_check(
  parent_scope : Scope?,
  scope_imports : Array[(String, String)],
  decls : Array[@syntax.Decl],
  prefix : Array[String],
  budget : EvalBudget,
) -> StaticDeclCheckOutcome {
  let ctx = StaticCheckCtx::new(budget)
  let parent_env = match parent_scope {
    Some(ps) => Some(static_env_from_scope_with_ctx(ctx, ps))
    None => None
  }
  run_static_declaration_check_with_ctx(
    ctx, parent_env, scope_imports, decls, prefix,
  )
}

///|
fn static_check_scope_for_decls(
  scope : Scope,
  decls : Array[@syntax.Decl],
  budget : EvalBudget,
) -> Array[CueError] {
  if scope.static_checked {
    return scope.static_errors.copy()
  }
  match budget.consume_step() {
    Err(e) => return [CueError::new(ResourceLimit, e.message())]
    Ok(_) => ()
  }
  let ctx = StaticCheckCtx::new(budget)
  let parent_env = Some(static_env_current_scope_fallback_with_ctx(ctx, scope))
  let outcome = run_static_declaration_check_with_ctx(
    ctx,
    parent_env,
    scope.imports,
    decls,
    [],
  )
  if outcome.completed {
    scope.static_checked = true
    scope.static_errors = outcome.errors.copy()
  }
  outcome.errors
}

///|
fn find_lexical_field_group_owner(
  scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
) -> (Scope, FieldGroup)? {
  match find_field_group(scope, kind, name) {
    Some(fg) => Some((scope, fg))
    None => {
      let mut cur : Scope? = scope.parent
      while cur is Some(p) {
        match find_field_group(p, kind, name) {
          Some(fg) => return Some((p, fg))
          None => ()
        }
        cur = p.parent
      }
      None
    }
  }
}

///|
fn add_lexical_field(
  scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
) -> Unit {
  for pair in scope.lexical_fields {
    if pair.0 == kind && pair.1 == name {
      return
    }
  }
  scope.lexical_fields.push((kind, name))
}

///|
fn scope_has_lexical_field(
  scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  for pair in scope.lexical_fields {
    if pair.0 == kind && pair.1 == name {
      return true
    }
  }
  false
}
