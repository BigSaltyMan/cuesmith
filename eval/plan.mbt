///|
/// Immutable lexical environment used by static name resolution.
///
/// This is deliberately separate from runtime field groups: only ordinary
/// identifier fields, definitions, hidden fields, let bindings, aliases,
/// imports, and comprehension variables create bare-identifier bindings.
priv struct StaticEnv {
  parent : StaticEnv?
  bindings : Array[(@syntax.IdentKind, String)]
  lets : Array[String]
  aliases : Array[String]
  imports : Array[String]
  vars : Array[String]
}

///|
fn StaticEnv::new(
  parent? : StaticEnv,
  bindings~ : Array[(@syntax.IdentKind, String)] = [],
  lets~ : Array[String] = [],
  aliases~ : Array[String] = [],
  imports~ : Array[String] = [],
  vars~ : Array[String] = [],
) -> StaticEnv {
  { parent, bindings, lets, aliases, imports, vars, }
}

///|
fn static_env_from_scope(scope : Scope) -> StaticEnv {
  let parent = match scope.parent {
    Some(p) => Some(static_env_from_scope(p))
    None => None
  }
  let lets : Array[String] = []
  for lb in scope.lets {
    lets.push(lb.name)
  }
  let aliases : Array[String] = []
  for ab in scope.aliases {
    aliases.push(ab.name)
  }
  let imports : Array[String] = []
  for pair in scope.imports {
    imports.push(pair.0)
  }
  {
    parent,
    bindings: scope.lexical_fields.copy(),
    lets,
    aliases,
    imports,
    vars: [],
  }
}

///|
fn collect_decl_bindings(
  decls : Array[@syntax.Decl],
) -> (Array[(@syntax.IdentKind, String)], Array[String], Array[String]) {
  let bindings : Array[(@syntax.IdentKind, String)] = []
  let lets : Array[String] = []
  let aliases : Array[String] = []
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) => {
        if labels.is_empty() {
          continue
        }
        let (first, _rhs) = desugar_chained_field(labels, value, attrs, span)
        match first.label {
          Ident(name, kind, _) => bindings.push((kind, name))
          StringLit(_, _) => ()
          DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) => ()
        }
        match first.alias_name {
          Some(a) => aliases.push(a)
          None => ()
        }
      }
      Let(name, _, _) => lets.push(name)
      Embed(_, _, _) => ()
      Ellipsis(_) => ()
      Attribute(_) => ()
      Comprehension(_, _, _) => ()
    }
  }
  (bindings, lets, aliases)
}

///|
fn static_env_from_decls(
  parent : StaticEnv,
  decls : Array[@syntax.Decl],
) -> StaticEnv {
  let (bindings, lets, aliases) = collect_decl_bindings(decls)
  { parent: Some(parent), bindings, lets, aliases, imports: [], vars: [], }
}

///|
fn static_env_with_var(env : StaticEnv, name : String) -> StaticEnv {
  {
    parent: Some(env),
    bindings: [],
    lets: [],
    aliases: [],
    imports: [],
    vars: [name],
  }
}

///|
fn static_env_bound(
  env : StaticEnv,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  let mut cur : StaticEnv? = Some(env)
  while cur is Some(e) {
    if kind == Regular {
      if e.vars.contains(name) ||
        e.lets.contains(name) ||
        e.aliases.contains(name) ||
        e.imports.contains(name) {
        return true
      }
    }
    for pair in e.bindings {
      if pair.0 == kind && pair.1 == name {
        return true
      }
    }
    cur = e.parent
  }
  false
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
fn static_name_is_bound(
  env : StaticEnv,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  if static_env_bound(env, kind, name) {
    return true
  }
  kind == Regular &&
  (
    static_builtin_function_name(name) ||
    (match lookup_predeclared(name) {
      Some(_) => true
      None => false
    })
  )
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
priv struct StaticCheckCtx {
  budget : EvalBudget
  errors : Array[CueError]
  mut aborted : Bool
  mut depth : Int32
}

///|
fn StaticCheckCtx::new(budget : EvalBudget) -> StaticCheckCtx {
  { budget, errors: [], aborted: false, depth: 0, }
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
      if !static_name_is_bound(env, kind, name) {
        push_static_undefined(ctx.errors, name, span, prefix)
      }
    Unary(_, inner, _) => static_check_expr(ctx, env, inner, prefix)
    Binary(_, left, right, _) => {
      static_check_expr(ctx, env, left, prefix)
      static_check_expr(ctx, env, right, prefix)
    }
    Struct(decls, _) =>
      if !ctx.aborted {
        let child = static_env_from_decls(env, decls)
        static_check_decls(ctx, child, decls, prefix)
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
    Alias(name, inner, _) =>
      match inner {
        Struct(decls, _) =>
          if !ctx.aborted {
            let child = static_env_from_decls(env, decls)
            child.aliases.push(name)
            static_check_decls(ctx, child, decls, prefix)
          }
        _ =>
          if !ctx.aborted {
            let child = StaticEnv::new(parent=env, aliases=[name])
            static_check_expr(ctx, child, inner, prefix)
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
      For(key_name, value_name, source, _) => {
        static_check_expr(ctx, cur, source, prefix)
        match key_name {
          Some(k) => cur = static_env_with_var(cur, k)
          None => ()
        }
        cur = static_env_with_var(cur, value_name)
      }
      If(cond, _) => static_check_expr(ctx, cur, cond, prefix)
      Let(name, value, _) => {
        static_check_expr(ctx, cur, value, prefix)
        cur = static_env_with_var(cur, name)
      }
    }
  }
  ctx.leave()
  cur
}

///|
fn static_check_decls(
  ctx : StaticCheckCtx,
  env : StaticEnv,
  decls : Array[@syntax.Decl],
  prefix : Array[String],
) -> Unit {
  for decl in decls {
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
            static_check_expr(ctx, env, rhs, prefix)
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
            static_check_expr(ctx, env, rhs, prefix)
          }
          Pattern(alias_opt, key_expr, _) => {
            static_check_expr(ctx, env, key_expr, prefix)
            match alias_opt {
              Some(alias_name) => {
                let child = StaticEnv::new(parent=env, aliases=[alias_name])
                static_check_expr(ctx, child, rhs, prefix)
              }
              None => static_check_expr(ctx, env, rhs, prefix)
            }
          }
        }
      }
      Let(_name, value, _) => {
        let path = prefix.copy()
        path.push("let[]")
        static_check_expr(ctx, env, value, path)
      }
      Embed(expr, _, _) => static_check_expr(ctx, env, expr, prefix)
      Ellipsis(_) => ()
      Attribute(_) => ()
      Comprehension(clauses, body, _) => {
        let comp_env = static_check_clauses(ctx, env, clauses, prefix)
        if !ctx.aborted && ctx.enter() {
          let body_env = static_env_from_decls(comp_env, body)
          static_check_decls(ctx, body_env, body, prefix)
          ctx.leave()
        }
      }
    }
  }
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
  let env = static_env_from_scope(scope)
  static_check_decls(ctx, env, decls, [])
  scope.static_checked = true
  scope.static_errors = ctx.errors.copy()
  ctx.errors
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
