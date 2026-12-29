///|
priv enum ScopedDecl {
  StaticField(
    Scope,
    @syntax.IdentKind,
    String,
    @syntax.FieldConstraint,
    @syntax.Expr,
    @syntax.Span,
  )
  DynamicField(Scope, @syntax.FieldLabel, @syntax.Expr)
  PatternField(Scope, String?, @syntax.Expr, @syntax.Expr)
  ScopedEmbed(Scope, @syntax.Expr, Int32, @syntax.Span)
  ScopedEllipsis
  FieldReservation(@syntax.IdentKind, String)
}

///|
/// Static arcs in the immediate yield body reserve their place when its clause
/// is registered; dynamic labels, embeds and nested clauses wait for a yield.
fn comp_direct_field_labels(
  body : Array[@syntax.Decl],
) -> Array[(@syntax.IdentKind, String)] {
  let names : Array[(@syntax.IdentKind, String)] = []
  for decl in body {
    if decl is Field(labels, _, _, _) && !labels.is_empty() {
      match labels[0].label {
        Ident(name, kind, _) => names.push((kind, name))
        StringLit(name, _) => names.push((Regular, name))
        _ => ()
      }
    }
  }
  names
}

///|
fn add_field_entry_checked(
  ev~ : Evaluator? = None,
  grounding~ : Bool = false,
  field_scope : Scope,
  decl_scope : Scope,
  kind : @syntax.IdentKind,
  name : String,
  constraint : @syntax.FieldConstraint,
  expr : @syntax.Expr,
) -> Bool {
  let entry_scope = match ev {
    Some(ev) if kind == Regular =>
      ev.list_rhs_scope(decl_scope, name, expr, grounding~)
    _ => decl_scope
  }
  let entry : FieldEntry = { scope: entry_scope, payload: FieldExpr(expr), }
  match find_field_group(field_scope, kind, name) {
    Some(fg) => {
      fg.constraint = merge_field_constraint(fg.constraint, constraint)
      fg.entries.push(entry)
      match fg.state {
        Evaluated(_, _) => {
          fg.state = Unstarted
          true
        }
        _ => false
      }
    }
    None => {
      field_scope.fields.push({
        name,
        kind,
        constraint,
        entries: [entry],
        state: Unstarted,
        plan_ctx_id: 0,
        plan_slot_idx: -1,
      })
      false
    }
  }
}

///|
fn reset_evaluated_scope_states(scope : Scope) -> Unit {
  for fg in scope.fields {
    match fg.state {
      Evaluated(_, _) => fg.state = Unstarted
      _ => ()
    }
  }
  for lb in scope.lets {
    match lb.state {
      Evaluated(_, _) => lb.state = Unstarted
      _ => ()
    }
  }
  for ab in scope.aliases {
    match ab.target {
      ValueAlias(_) => ()
      _ =>
        match ab.state {
          Evaluated(_, _) => ab.state = Unstarted
          _ => ()
        }
    }
  }
  for emb in scope.embeds {
    match emb.state {
      Evaluated(_, _) => emb.state = Unstarted
      _ => ()
    }
  }
}

///|
fn register_decls_scoped(
  ev~ : Evaluator? = None,
  grounding~ : Bool = false,
  field_scope : Scope,
  decl_scope : Scope,
  decls : Array[@syntax.Decl],
  out : Array[ScopedDecl],
  register_into_scope : Bool,
  embed_cursor : Ref[Int32],
) -> Unit {
  for decl in decls {
    match decl {
      Field(labels, value, attrs, span) => {
        if labels.is_empty() {
          continue
        }
        let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
        match first.label {
          Ident(name, kind, _) => {
            if kind == Regular && list_mask_plain_field(decl_scope, name) {
              list_bind_consumed_reference(
                decl_scope,
                name,
                first.alias_name,
                true,
              )
              continue
            }
            if register_into_scope {
              // Package-level fields participate in lexical lookup across all
              // files of the package, while `let`/aliases stay file-local.
              add_lexical_field(field_scope, kind, name)
              let _ = add_field_entry_checked(
                ev~,
                grounding~,
                field_scope,
                decl_scope,
                kind,
                name,
                first.constraint,
                rhs,
              )
              match first.alias_name {
                Some(alias_name) =>
                  decl_scope.aliases.push({
                    name: alias_name,
                    target: FieldAlias(field_scope, kind, name),
                    state: Unstarted,
                  })
                None => ()
              }
            }
            out.push(
              StaticField(decl_scope, kind, name, first.constraint, rhs, span),
            )
          }
          StringLit(name, _) => {
            if list_mask_plain_field(decl_scope, name) {
              list_bind_consumed_reference(
                decl_scope,
                name,
                first.alias_name,
                false,
              )
              continue
            }
            if register_into_scope {
              let _ = add_field_entry_checked(
                ev~,
                grounding~,
                field_scope,
                decl_scope,
                Regular,
                name,
                first.constraint,
                rhs,
              )
              match first.alias_name {
                Some(alias_name) =>
                  decl_scope.aliases.push({
                    name: alias_name,
                    target: FieldAlias(field_scope, Regular, name),
                    state: Unstarted,
                  })
                None => ()
              }
            }
            out.push(
              StaticField(
                decl_scope,
                Regular,
                name,
                first.constraint,
                rhs,
                span,
              ),
            )
          }
          DynamicExpr(_, _) | DynamicInterp(_, _) => {
            if register_into_scope {
              match first.alias_name {
                Some(alias_name) =>
                  decl_scope.aliases.push({
                    name: alias_name,
                    target: ExprAlias(decl_scope, rhs),
                    state: Unstarted,
                  })
                None => ()
              }
            }
            out.push(DynamicField(decl_scope, first, rhs))
          }
          Pattern(alias_opt, key_expr, _) =>
            out.push(PatternField(decl_scope, alias_opt, key_expr, rhs))
        }
      }
      Let(name, expr, _) =>
        if register_into_scope {
          decl_scope.lets.push({ name, expr, decl_scope, state: Unstarted, })
        }
      Embed(expr, _, span) => {
        let idx = if register_into_scope {
          let i = field_scope.embeds.length()
          field_scope.embeds.push({
            scope: decl_scope,
            expr,
            close_result: false,
            state: Unstarted,
          })
          i
        } else {
          let i = embed_cursor.val
          embed_cursor.val = i + 1
          i
        }
        out.push(ScopedEmbed(decl_scope, expr, idx, span))
      }
      Ellipsis(_) => out.push(ScopedEllipsis)
      Comprehension(_, body, _) =>
        for label in comp_direct_field_labels(body) {
          out.push(FieldReservation(label.0, label.1))
        }
      Attribute(_) => ()
    }
  }
}

///|
priv struct PendingCompWork {
  comp_idx : Int32
  decl_scope : Scope
  cur_scope : Scope
  clauses : Array[@syntax.Clause]
  clause_idx : Int32
  body_decls : Array[@syntax.Decl]
  span : @syntax.Span
  out : Array[ScopedDecl]
  last_errs : Array[CueError]
}

///|

///|
fn is_field_active_key(key : String) -> Bool {
  key.has_prefix("R:") ||
  key.has_prefix("H:") ||
  key.has_prefix("D:") ||
  key.has_prefix("HD:")
}

///|
fn current_field_active_depth(ev : Evaluator) -> Int32 {
  if ev.active_keys.is_empty() {
    return -1
  }
  let top = ev.active_keys.length() - 1
  if is_field_active_key(ev.active_keys[top].1) {
    top
  } else {
    -1
  }
}

///|
fn is_self_comp_source_expr(expr : @syntax.Expr) -> Bool {
  match expr {
    Ident(_, _, _) | Selector(_, _, _) => true
    _ => false
  }
}

///|
fn all_direct_ref_cycle_errors(comp_errs : Array[CueError]) -> Bool {
  if comp_errs.is_empty() {
    return false
  }
  for e in comp_errs {
    if e.kind != CycleError ||
      e.message.has_prefix("comprehension source references itself") {
      return false
    }
  }
  true
}

///|
fn all_cycle_errors(comp_errs : Array[CueError]) -> Bool {
  if comp_errs.is_empty() {
    return false
  }
  for e in comp_errs {
    if e.kind != CycleError {
      return false
    }
  }
  true
}

///|
fn merge_min_cycle_depth(a : Int32, b : Int32) -> Int32 {
  if a < 0 {
    b
  } else if b < 0 {
    a
  } else if a < b {
    a
  } else {
    b
  }
}

///|
fn is_field_forbidden_by_self_comp(
  self_allowed_keys : Map[String, Bool]?,
  kind : @syntax.IdentKind,
  name : String,
) -> Bool {
  match self_allowed_keys {
    Some(allowed) => kind == Regular && !allowed.contains(name)
    None => false
  }
}

///|
fn Evaluator::expand_comp_body_decls(
  self : Evaluator,
  field_scope : Scope,
  decl_scope : Scope,
  comp_idx : Int32,
  iter_scope : Scope,
  body_decls : Array[@syntax.Decl],
  comp_span : @syntax.Span,
  out : Array[ScopedDecl],
  errs : Array[CueError],
  dirty : Ref[Bool],
  progressed : Ref[Bool],
  deferred : Array[PendingCompWork],
  tracked_scopes : Array[Scope],
  on_reset : () -> Unit,
  self_allowed_keys~ : Map[String, Bool]? = None,
) -> Result[Unit, Value] {
  let body_scope = self.new_scope(Some(iter_scope))
  tracked_scopes.push(body_scope)
  let out_before = out.length()
  let embeds_before = field_scope.embeds.length()
  let body_dirty : Ref[Bool] = { val: false, }
  let mut deferred_any = false
  let nested_comps : Array[
    (Array[@syntax.Clause], Array[@syntax.Decl], @syntax.Span),
  ] = []
  for decl in body_decls {
    match decl {
      Let(name, expr, _) =>
        body_scope.lets.push({
          name,
          expr,
          decl_scope: body_scope,
          state: Unstarted,
        })
      _ => ()
    }
  }
  // Phase 1: register all legal static body fields (shared FieldGroup
  // entries, body-local lexical bindings, aliases) before evaluating any
  // dynamic/interpolated labels in Phase 2.
  for decl in body_decls {
    match decl {
      Field(labels, value, attrs, span) =>
        if !labels.is_empty() {
          let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
          match first.label {
            Ident(name, kind, _) =>
              if !is_field_forbidden_by_self_comp(self_allowed_keys, kind, name) {
                add_lexical_field(body_scope, kind, name)
                if add_field_entry_checked(
                    ev=Some(self),
                    field_scope,
                    body_scope,
                    kind,
                    name,
                    first.constraint,
                    rhs,
                  ) {
                  body_dirty.val = true
                }
                match first.alias_name {
                  Some(alias_name) =>
                    body_scope.aliases.push({
                      name: alias_name,
                      target: FieldAlias(field_scope, kind, name),
                      state: Unstarted,
                    })
                  None => ()
                }
              }
            StringLit(name, _) =>
              if !is_field_forbidden_by_self_comp(
                  self_allowed_keys,
                  Regular,
                  name,
                ) {
                if add_field_entry_checked(
                    ev=Some(self),
                    field_scope,
                    body_scope,
                    Regular,
                    name,
                    first.constraint,
                    rhs,
                  ) {
                  body_dirty.val = true
                }
                match first.alias_name {
                  Some(alias_name) =>
                    body_scope.aliases.push({
                      name: alias_name,
                      target: FieldAlias(field_scope, Regular, name),
                      state: Unstarted,
                    })
                  None => ()
                }
              }
            DynamicExpr(_, _) | DynamicInterp(_, _) | Pattern(_, _, _) => ()
          }
        }
      _ => ()
    }
  }
  for decl in body_decls {
    match decl {
      Field(labels, value, attrs, span) => {
        if labels.is_empty() {
          continue
        }
        match self.budget.check_output_bytes(out.length() + 1) {
          Err(e) => return Err(bottom_err(ResourceLimit, e.message(), span~))
          Ok(_) => ()
        }
        let (first, rhs) = desugar_chained_field(labels, value, attrs, span)
        match first.label {
          Ident(name, kind, _) => {
            if is_field_forbidden_by_self_comp(self_allowed_keys, kind, name) {
              errs.push(
                CueError::new(
                  CycleError,
                  "field `\{name}` not allowed by earlier comprehension or reference cycle",
                  span~,
                ),
              )
              continue
            }
            out.push(
              StaticField(body_scope, kind, name, first.constraint, rhs, span),
            )
          }
          StringLit(name, _) => {
            if is_field_forbidden_by_self_comp(self_allowed_keys, Regular, name) {
              errs.push(
                CueError::new(
                  CycleError,
                  "field `\{name}` not allowed by earlier comprehension or reference cycle",
                  span~,
                ),
              )
              continue
            }
            out.push(
              StaticField(
                body_scope,
                Regular,
                name,
                first.constraint,
                rhs,
                span,
              ),
            )
          }
          DynamicExpr(label_expr, lspan) => {
            let key_val = self.resolve_for_op(
              self.eval_expr_in_scope(body_scope, label_expr),
            )
            match key_val {
              Bottom(kerrs) => {
                if has_resource_limit_error(kerrs) {
                  return Err(Bottom(kerrs))
                }
                if all_retryable_comp_errors(kerrs) {
                  deferred.push({
                    comp_idx,
                    decl_scope,
                    cur_scope: body_scope,
                    clauses: [],
                    clause_idx: 0,
                    body_decls: [decl],
                    span: comp_span,
                    out,
                    last_errs: kerrs,
                  })
                  deferred_any = true
                } else {
                  for e in kerrs {
                    errs.push(e)
                  }
                }
              }
              String(dyn_name) => {
                if is_field_forbidden_by_self_comp(
                    self_allowed_keys,
                    Regular,
                    dyn_name,
                  ) {
                  errs.push(
                    CueError::new(
                      CycleError,
                      "field `\{dyn_name}` not allowed by earlier comprehension or reference cycle",
                      span~,
                    ),
                  )
                  continue
                }
                if add_field_entry_checked(
                    ev=Some(self),
                    field_scope,
                    body_scope,
                    Regular,
                    dyn_name,
                    first.constraint,
                    rhs,
                  ) {
                  body_dirty.val = true
                }
                match first.alias_name {
                  Some(alias_name) =>
                    body_scope.aliases.push({
                      name: alias_name,
                      target: FieldAlias(field_scope, Regular, dyn_name),
                      state: Unstarted,
                    })
                  None => ()
                }
                out.push(
                  StaticField(
                    body_scope,
                    Regular,
                    dyn_name,
                    first.constraint,
                    rhs,
                    span,
                  ),
                )
              }
              _ => {
                let kind = if is_concrete_value(key_val) {
                  TypeConflict
                } else {
                  Incomplete
                }
                let err = CueError::new(
                  kind,
                  "dynamic field label must evaluate to a concrete string",
                  span=lspan,
                )
                if kind == Incomplete {
                  deferred.push({
                    comp_idx,
                    decl_scope,
                    cur_scope: body_scope,
                    clauses: [],
                    clause_idx: 0,
                    body_decls: [decl],
                    span: comp_span,
                    out,
                    last_errs: [err],
                  })
                  deferred_any = true
                } else {
                  errs.push(err)
                }
              }
            }
          }
          DynamicInterp(parts, lspan) => {
            let key_val = self.eval_string_interp(body_scope, parts, lspan)
            match key_val {
              Bottom(kerrs) => {
                if has_resource_limit_error(kerrs) {
                  return Err(Bottom(kerrs))
                }
                if all_retryable_comp_errors(kerrs) {
                  deferred.push({
                    comp_idx,
                    decl_scope,
                    cur_scope: body_scope,
                    clauses: [],
                    clause_idx: 0,
                    body_decls: [decl],
                    span: comp_span,
                    out,
                    last_errs: kerrs,
                  })
                  deferred_any = true
                } else {
                  for e in kerrs {
                    errs.push(e)
                  }
                }
              }
              String(dyn_name) => {
                if is_field_forbidden_by_self_comp(
                    self_allowed_keys,
                    Regular,
                    dyn_name,
                  ) {
                  errs.push(
                    CueError::new(
                      CycleError,
                      "field `\{dyn_name}` not allowed by earlier comprehension or reference cycle",
                      span~,
                    ),
                  )
                  continue
                }
                if add_field_entry_checked(
                    ev=Some(self),
                    field_scope,
                    body_scope,
                    Regular,
                    dyn_name,
                    first.constraint,
                    rhs,
                  ) {
                  body_dirty.val = true
                }
                match first.alias_name {
                  Some(alias_name) =>
                    body_scope.aliases.push({
                      name: alias_name,
                      target: FieldAlias(field_scope, Regular, dyn_name),
                      state: Unstarted,
                    })
                  None => ()
                }
                out.push(
                  StaticField(
                    body_scope,
                    Regular,
                    dyn_name,
                    first.constraint,
                    rhs,
                    span,
                  ),
                )
              }
              _ => {
                let kind = if is_concrete_value(key_val) {
                  TypeConflict
                } else {
                  Incomplete
                }
                let err = CueError::new(
                  kind,
                  "dynamic interpolated label must evaluate to a string",
                  span=lspan,
                )
                if kind == Incomplete {
                  deferred.push({
                    comp_idx,
                    decl_scope,
                    cur_scope: body_scope,
                    clauses: [],
                    clause_idx: 0,
                    body_decls: [decl],
                    span: comp_span,
                    out,
                    last_errs: [err],
                  })
                  deferred_any = true
                } else {
                  errs.push(err)
                }
              }
            }
          }
          Pattern(alias_opt, key_expr, _) =>
            out.push(PatternField(body_scope, alias_opt, key_expr, rhs))
        }
      }
      Embed(expr, _, span) => {
        let idx = field_scope.embeds.length()
        field_scope.embeds.push({
          scope: body_scope,
          expr,
          close_result: false,
          state: Unstarted,
        })
        out.push(ScopedEmbed(body_scope, expr, idx, span))
      }
      Ellipsis(_) => out.push(ScopedEllipsis)
      Comprehension(clauses, inner_body, cspan) =>
        nested_comps.push((clauses, inner_body, cspan))
      Let(_, _, _) | Attribute(_) => ()
    }
  }
  let emitted_or_dirty = out.length() > out_before ||
    field_scope.embeds.length() > embeds_before ||
    body_dirty.val
  if emitted_or_dirty {
    dirty.val = true
    on_reset()
  }
  if !deferred_any || emitted_or_dirty {
    progressed.val = true
  }
  for idx, comp in nested_comps {
    let (clauses, inner_body, cspan) = comp
    match
      self.enter_active(
        body_scope.id,
        "C:" + idx.to_string(),
        "<comprehension>",
        Some(cspan),
      ) {
      Err(v) =>
        match v {
          Bottom(cerrs) =>
            for e in cerrs {
              errs.push(e)
            }
          _ => ()
        }
      Ok(_) => {
        let r = self.eval_struct_comp_clauses(
          field_scope,
          body_scope,
          idx,
          body_scope,
          clauses,
          0,
          inner_body,
          cspan,
          out,
          errs,
          dirty,
          progressed,
          deferred,
          tracked_scopes,
          on_reset,
          self_allowed_keys~,
        )
        self.leave_active()
        match r {
          Err(limit_v) => return Err(limit_v)
          Ok(_) => ()
        }
      }
    }
  }
  Ok(())
}

///|
fn Evaluator::eval_struct_comp_clauses(
  self : Evaluator,
  field_scope : Scope,
  decl_scope : Scope,
  comp_idx : Int32,
  cur_scope : Scope,
  clauses : Array[@syntax.Clause],
  clause_idx : Int32,
  body_decls : Array[@syntax.Decl],
  span : @syntax.Span,
  out : Array[ScopedDecl],
  errs : Array[CueError],
  dirty : Ref[Bool],
  progressed : Ref[Bool],
  deferred : Array[PendingCompWork],
  tracked_scopes : Array[Scope],
  on_reset : () -> Unit,
  self_field_depth~ : Int32 = -1,
  self_allowed_keys~ : Map[String, Bool]? = None,
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let read_source = self.list_enter_source(decl_scope, clause_idx)
  let res : Result[Unit, Value] = if clause_idx >= clauses.length() {
    self.list_check_struct_comp_body_decls(cur_scope, body_decls, span~)
    self.expand_comp_body_decls(
      field_scope,
      decl_scope,
      comp_idx,
      cur_scope,
      body_decls,
      span,
      out,
      errs,
      dirty,
      progressed,
      deferred,
      tracked_scopes,
      on_reset,
      self_allowed_keys~,
    )
  } else {
    match clauses[clause_idx] {
      For(key_opt, val_name, source_expr, cspan) => {
        let prev_min_cycle = self.min_cycle_depth
        self.min_cycle_depth = -1
        let src_val = self.resolve_for_op(
          self.eval_expr_in_scope(cur_scope, source_expr),
        )
        let hit_min_cycle = self.min_cycle_depth
        if self_field_depth >= 0 &&
          is_self_comp_source_expr(source_expr) &&
          hit_min_cycle == self_field_depth {
          match src_val {
            Bottom(serrs) if all_direct_ref_cycle_errors(serrs) => {
              self.min_cycle_depth = prev_min_cycle
              let allowed : Map[String, Bool] = Map([])
              let snapshot_fgs : Array[FieldGroup] = []
              for fg in field_scope.fields {
                if fg.kind == Regular && fg.constraint == Normal {
                  allowed.set(fg.name, true)
                  snapshot_fgs.push(fg)
                }
              }
              let evaluated_entries : Array[(String, Value)] = []
              let mut snap_err_v : Value? = None
              let mut snap_failed = false
              for fg in snapshot_fgs {
                let saved_min = self.min_cycle_depth
                self.min_cycle_depth = -1
                let fg_val = self.eval_field_group(field_scope, fg, Some(cspan))
                let fg_hit = self.min_cycle_depth
                self.min_cycle_depth = if fg_hit == self_field_depth {
                  saved_min
                } else {
                  merge_min_cycle_depth(saved_min, fg_hit)
                }
                match fg_val {
                  Bottom(ferrs) => {
                    if has_resource_limit_error(ferrs) {
                      snap_err_v = Some(Bottom(ferrs))
                      break
                    }
                    for fe in ferrs {
                      errs.push(fe)
                    }
                    snap_failed = true
                    break
                  }
                  _ => evaluated_entries.push((fg.name, fg_val))
                }
              }
              match snap_err_v {
                Some(limit_v) => Err(limit_v)
                None =>
                  if snap_failed {
                    Ok(())
                  } else {
                    progressed.val = true
                    let mut res_loop : Result[Unit, Value] = Ok(())
                    for pair in evaluated_entries {
                      let (fname, fval) = pair
                      match self.budget.consume_step() {
                        Err(e) => {
                          res_loop = Err(
                            bottom_err(ResourceLimit, e.message(), span=cspan),
                          )
                          break
                        }
                        Ok(_) => ()
                      }
                      let child = self.new_scope(Some(cur_scope))
                      tracked_scopes.push(child)
                      match key_opt {
                        Some(kname) if kname != "_" =>
                          child.aliases.push({
                            name: kname,
                            target: ValueAlias(String(fname)),
                            state: Evaluated(String(fname), None),
                          })
                        _ => ()
                      }
                      if val_name != "_" {
                        child.aliases.push({
                          name: val_name,
                          target: ValueAlias(fval),
                          state: Evaluated(fval, None),
                        })
                      }
                      match
                        self.eval_struct_comp_clauses(
                          field_scope,
                          decl_scope,
                          comp_idx,
                          child,
                          clauses,
                          clause_idx + 1,
                          body_decls,
                          span,
                          out,
                          errs,
                          dirty,
                          progressed,
                          deferred,
                          tracked_scopes,
                          on_reset,
                          self_allowed_keys=Some(allowed),
                        ) {
                        Err(limit_v) => {
                          res_loop = Err(limit_v)
                          break
                        }
                        Ok(_) => ()
                      }
                    }
                    res_loop
                  }
              }
            }
            _ => {
              self.min_cycle_depth = merge_min_cycle_depth(
                prev_min_cycle, hit_min_cycle,
              )
              match src_val {
                Bottom(serrs) =>
                  if has_resource_limit_error(serrs) {
                    Err(Bottom(serrs))
                  } else if all_retryable_comp_errors(serrs) {
                    deferred.push({
                      comp_idx,
                      decl_scope,
                      cur_scope,
                      clauses,
                      clause_idx,
                      body_decls,
                      span,
                      out,
                      last_errs: serrs,
                    })
                    Ok(())
                  } else if all_cycle_errors(serrs) {
                    errs.push(
                      CueError::new(
                        CycleError,
                        "comprehension source references itself",
                        span=cspan,
                      ),
                    )
                    Ok(())
                  } else {
                    for e in serrs {
                      errs.push(e)
                    }
                    Ok(())
                  }
                Struct(s) => {
                  let mut res_loop : Result[Unit, Value] = Ok(())
                  for f in s.iteration_fields() {
                    if struct_iter_required_error(f, cspan) is Some(err) {
                      res_loop = Err(err)
                      break
                    }
                    if f.kind != Regular || f.constraint != Normal {
                      continue
                    }
                    match self.budget.consume_step() {
                      Err(e) => {
                        res_loop = Err(
                          bottom_err(ResourceLimit, e.message(), span=cspan),
                        )
                        break
                      }
                      Ok(_) => ()
                    }
                    let child = self.new_scope(Some(cur_scope))
                    tracked_scopes.push(child)
                    match key_opt {
                      Some(kname) if kname != "_" =>
                        child.aliases.push({
                          name: kname,
                          target: ValueAlias(String(f.name)),
                          state: Evaluated(String(f.name), None),
                        })
                      _ => ()
                    }
                    if val_name != "_" {
                      child.aliases.push({
                        name: val_name,
                        target: ValueAlias(f.value),
                        state: Evaluated(f.value, None),
                      })
                    }
                    match
                      self.eval_struct_comp_clauses(
                        field_scope,
                        decl_scope,
                        comp_idx,
                        child,
                        clauses,
                        clause_idx + 1,
                        body_decls,
                        span,
                        out,
                        errs,
                        dirty,
                        progressed,
                        deferred,
                        tracked_scopes,
                        on_reset,
                        self_allowed_keys~,
                      ) {
                      Err(limit_v) => {
                        res_loop = Err(limit_v)
                        break
                      }
                      Ok(_) => ()
                    }
                  }
                  res_loop
                }
                List(l) => {
                  let mut res_loop : Result[Unit, Value] = Ok(())
                  for i, elem in l.elems {
                    match self.budget.consume_step() {
                      Err(e) => {
                        res_loop = Err(
                          bottom_err(ResourceLimit, e.message(), span=cspan),
                        )
                        break
                      }
                      Ok(_) => ()
                    }
                    let child = self.new_scope(Some(cur_scope))
                    tracked_scopes.push(child)
                    match key_opt {
                      Some(kname) if kname != "_" => {
                        let kv = Value::Int(BigInt::from_int(i))
                        child.aliases.push({
                          name: kname,
                          target: ValueAlias(kv),
                          state: Evaluated(kv, None),
                        })
                      }
                      _ => ()
                    }
                    if val_name != "_" {
                      child.aliases.push({
                        name: val_name,
                        target: ValueAlias(elem),
                        state: Evaluated(elem, None),
                      })
                    }
                    match
                      self.eval_struct_comp_clauses(
                        field_scope,
                        decl_scope,
                        comp_idx,
                        child,
                        clauses,
                        clause_idx + 1,
                        body_decls,
                        span,
                        out,
                        errs,
                        dirty,
                        progressed,
                        deferred,
                        tracked_scopes,
                        on_reset,
                        self_allowed_keys~,
                      ) {
                      Err(limit_v) => {
                        res_loop = Err(limit_v)
                        break
                      }
                      Ok(_) => ()
                    }
                  }
                  res_loop
                }
                _ => {
                  let kind = if is_concrete_value(src_val) {
                    TypeConflict
                  } else {
                    Incomplete
                  }
                  let err = CueError::new(
                    kind,
                    "cannot iterate over \{value_kind_name(src_val)} in `for` clause",
                    span=cspan,
                  )
                  if kind == Incomplete {
                    deferred.push({
                      comp_idx,
                      decl_scope,
                      cur_scope,
                      clauses,
                      clause_idx,
                      body_decls,
                      span,
                      out,
                      last_errs: [err],
                    })
                  } else {
                    errs.push(err)
                  }
                  Ok(())
                }
              }
            }
          }
        } else {
          self.min_cycle_depth = merge_min_cycle_depth(
            prev_min_cycle, hit_min_cycle,
          )
          match src_val {
            Bottom(serrs) =>
              if has_resource_limit_error(serrs) {
                Err(Bottom(serrs))
              } else if all_retryable_comp_errors(serrs) {
                deferred.push({
                  comp_idx,
                  decl_scope,
                  cur_scope,
                  clauses,
                  clause_idx,
                  body_decls,
                  span,
                  out,
                  last_errs: serrs,
                })
                Ok(())
              } else if all_cycle_errors(serrs) {
                errs.push(
                  CueError::new(
                    CycleError,
                    "comprehension source references itself",
                    span=cspan,
                  ),
                )
                Ok(())
              } else {
                for e in serrs {
                  errs.push(e)
                }
                Ok(())
              }
            Struct(s) => {
              let mut res_loop : Result[Unit, Value] = Ok(())
              for f in s.iteration_fields() {
                if struct_iter_required_error(f, cspan) is Some(err) {
                  res_loop = Err(err)
                  break
                }
                if f.kind != Regular || f.constraint != Normal {
                  continue
                }
                match self.budget.consume_step() {
                  Err(e) => {
                    res_loop = Err(
                      bottom_err(ResourceLimit, e.message(), span=cspan),
                    )
                    break
                  }
                  Ok(_) => ()
                }
                let child = self.new_scope(Some(cur_scope))
                tracked_scopes.push(child)
                match key_opt {
                  Some(kname) if kname != "_" =>
                    child.aliases.push({
                      name: kname,
                      target: ValueAlias(String(f.name)),
                      state: Evaluated(String(f.name), None),
                    })
                  _ => ()
                }
                if val_name != "_" {
                  child.aliases.push({
                    name: val_name,
                    target: ValueAlias(f.value),
                    state: Evaluated(f.value, None),
                  })
                }
                match
                  self.eval_struct_comp_clauses(
                    field_scope,
                    decl_scope,
                    comp_idx,
                    child,
                    clauses,
                    clause_idx + 1,
                    body_decls,
                    span,
                    out,
                    errs,
                    dirty,
                    progressed,
                    deferred,
                    tracked_scopes,
                    on_reset,
                    self_allowed_keys~,
                  ) {
                  Err(limit_v) => {
                    res_loop = Err(limit_v)
                    break
                  }
                  Ok(_) => ()
                }
              }
              res_loop
            }
            List(l) => {
              let mut res_loop : Result[Unit, Value] = Ok(())
              for i, elem in l.elems {
                match self.budget.consume_step() {
                  Err(e) => {
                    res_loop = Err(
                      bottom_err(ResourceLimit, e.message(), span=cspan),
                    )
                    break
                  }
                  Ok(_) => ()
                }
                let child = self.new_scope(Some(cur_scope))
                tracked_scopes.push(child)
                match key_opt {
                  Some(kname) if kname != "_" => {
                    let kv = Value::Int(BigInt::from_int(i))
                    child.aliases.push({
                      name: kname,
                      target: ValueAlias(kv),
                      state: Evaluated(kv, None),
                    })
                  }
                  _ => ()
                }
                if val_name != "_" {
                  child.aliases.push({
                    name: val_name,
                    target: ValueAlias(elem),
                    state: Evaluated(elem, None),
                  })
                }
                match
                  self.eval_struct_comp_clauses(
                    field_scope,
                    decl_scope,
                    comp_idx,
                    child,
                    clauses,
                    clause_idx + 1,
                    body_decls,
                    span,
                    out,
                    errs,
                    dirty,
                    progressed,
                    deferred,
                    tracked_scopes,
                    on_reset,
                    self_allowed_keys~,
                  ) {
                  Err(limit_v) => {
                    res_loop = Err(limit_v)
                    break
                  }
                  Ok(_) => ()
                }
              }
              res_loop
            }
            _ => {
              let kind = if is_concrete_value(src_val) {
                TypeConflict
              } else {
                Incomplete
              }
              let err = CueError::new(
                kind,
                "cannot iterate over \{value_kind_name(src_val)} in `for` clause",
                span=cspan,
              )
              if kind == Incomplete {
                deferred.push({
                  comp_idx,
                  decl_scope,
                  cur_scope,
                  clauses,
                  clause_idx,
                  body_decls,
                  span,
                  out,
                  last_errs: [err],
                })
              } else {
                errs.push(err)
              }
              Ok(())
            }
          }
        }
      }
      If(cond_expr, cspan) => {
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
        let cond_val = self.resolve_for_op(
          self.eval_expr_in_scope(cur_scope, cond_expr),
        )
        match frame_opt {
          Some(f) => f.recording = previous
          None => ()
        }
        match cond_val {
          Bottom(cerrs) =>
            if has_resource_limit_error(cerrs) {
              Err(Bottom(cerrs))
            } else if all_retryable_comp_errors(cerrs) {
              deferred.push({
                comp_idx,
                decl_scope,
                cur_scope,
                clauses,
                clause_idx,
                body_decls,
                span,
                out,
                last_errs: cerrs,
              })
              Ok(())
            } else {
              for e in cerrs {
                errs.push(e)
              }
              Ok(())
            }
          Bool(true) =>
            self.eval_struct_comp_clauses(
              field_scope,
              decl_scope,
              comp_idx,
              cur_scope,
              clauses,
              clause_idx + 1,
              body_decls,
              span,
              out,
              errs,
              dirty,
              progressed,
              deferred,
              tracked_scopes,
              on_reset,
              self_allowed_keys~,
            )
          Bool(false) => {
            progressed.val = true
            Ok(())
          }
          _ => {
            let kind = if is_concrete_value(cond_val) {
              TypeConflict
            } else {
              Incomplete
            }
            let err = CueError::new(
              kind,
              "`if` condition must be bool, got \{value_kind_name(cond_val)}",
              span=cspan,
            )
            if kind == Incomplete {
              deferred.push({
                comp_idx,
                decl_scope,
                cur_scope,
                clauses,
                clause_idx,
                body_decls,
                span,
                out,
                last_errs: [err],
              })
            } else {
              errs.push(err)
            }
            Ok(())
          }
        }
      }
      Let(name, expr, _) => {
        let child = self.new_scope(Some(cur_scope))
        tracked_scopes.push(child)
        child.lets.push({ name, expr, decl_scope: cur_scope, state: Unstarted, })
        self.eval_struct_comp_clauses(
          field_scope,
          decl_scope,
          comp_idx,
          child,
          clauses,
          clause_idx + 1,
          body_decls,
          span,
          out,
          errs,
          dirty,
          progressed,
          deferred,
          tracked_scopes,
          on_reset,
          self_allowed_keys~,
        )
      }
    }
  }
  self.budget.leave_depth()
  if read_source is Some(frame) {
    ignore(self.list_read_frames.pop())
    if res is Ok(_) && frame.violation is Some(err) {
      return Err(Bottom([err]))
    }
  }
  res
}

///|
fn all_retryable_comp_errors(comp_errs : Array[CueError]) -> Bool {
  if comp_errs.is_empty() {
    return false
  }
  for e in comp_errs {
    match e.kind {
      UndefinedRef | Incomplete => ()
      _ => return false
    }
  }
  true
}

///|
fn Evaluator::expand_struct_comprehensions_multi(
  self : Evaluator,
  field_scope : Scope,
  sources : Array[(Scope, Array[@syntax.Decl], Array[ScopedDecl])],
  errs : Array[CueError],
  dirty : Ref[Bool],
  tracked_scopes : Array[Scope],
  on_reset : () -> Unit,
  self_field_depth~ : Int32 = -1,
) -> Result[Unit, Value] {
  let mut pending : Array[PendingCompWork] = []
  for src in sources {
    let (decl_scope, decls, out) = src
    let mut comp_idx = 0
    for decl in decls {
      match decl {
        Comprehension(clauses, body_decls, span) => {
          pending.push({
            comp_idx,
            decl_scope,
            cur_scope: decl_scope,
            clauses,
            clause_idx: 0,
            body_decls,
            span,
            out,
            last_errs: [],
          })
          comp_idx += 1
        }
        _ => ()
      }
    }
  }
  if pending.is_empty() {
    return Ok(())
  }
  while !pending.is_empty() {
    match self.budget.consume_step() {
      Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let next_deferred : Array[PendingCompWork] = []
    let pass_progress : Ref[Bool] = { val: false, }
    for item in pending {
      match
        self.enter_active(
          item.decl_scope.id,
          "C:" + item.comp_idx.to_string(),
          "<comprehension>",
          Some(item.span),
        ) {
        Err(v) =>
          match v {
            Bottom(cerrs) =>
              for e in cerrs {
                errs.push(e)
              }
            _ => ()
          }
        Ok(_) => {
          let r = self.eval_struct_comp_clauses(
            field_scope,
            item.decl_scope,
            item.comp_idx,
            item.cur_scope,
            item.clauses,
            item.clause_idx,
            item.body_decls,
            item.span,
            item.out,
            errs,
            dirty,
            pass_progress,
            next_deferred,
            tracked_scopes,
            on_reset,
            self_field_depth~,
          )
          self.leave_active()
          match r {
            Err(limit_v) => return Err(limit_v)
            Ok(_) => ()
          }
        }
      }
    }
    if pass_progress.val && !next_deferred.is_empty() {
      on_reset()
      pending = next_deferred
    } else {
      for item in next_deferred {
        for e in item.last_errs {
          errs.push(e)
        }
      }
      break
    }
  }
  Ok(())
}

///|
fn Evaluator::expand_struct_comprehensions(
  self : Evaluator,
  field_scope : Scope,
  decl_scope : Scope,
  decls : Array[@syntax.Decl],
  out : Array[ScopedDecl],
  errs : Array[CueError],
  dirty : Ref[Bool],
  tracked_scopes : Array[Scope],
  on_reset : () -> Unit,
  self_field_depth~ : Int32 = -1,
) -> Result[Unit, Value] {
  self.expand_struct_comprehensions_multi(
    field_scope,
    [(decl_scope, decls, out)],
    errs,
    dirty,
    tracked_scopes,
    on_reset,
    self_field_depth~,
  )
}

///|
fn Evaluator::eval_list_comp_clauses(
  self : Evaluator,
  cur_scope : Scope,
  clauses : Array[@syntax.Clause],
  clause_idx : Int32,
  body_expr : @syntax.Expr,
  values : Array[Int32],
  errs : Array[CueError],
  self_field_depth~ : Int32 = -1,
  preparation~ : ListPreparationContext? = None,
) -> Result[Unit, Value] {
  match self.budget.consume_step() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => return Err(bottom_err(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let res : Result[Unit, Value] = if clause_idx >= clauses.length() {
    match self.budget.check_output_bytes(values.length() + 1) {
      Err(e) =>
        Err(bottom_err(ResourceLimit, e.message(), span=body_expr.span()))
      Ok(_) =>
        // Emit the constraint in its iteration scope. Nothing here demands the RHS.
        match self.plan_or_expr(cur_scope, body_expr, Map([])) {
          Err(v) => Err(v)
          Ok(term) => {
            values.push(term)
            Ok(())
          }
        }
    }
  } else {
    match clauses[clause_idx] {
      For(key_opt, val_name, source_expr, span) => {
        let prev_min_cycle = self.min_cycle_depth
        self.min_cycle_depth = -1
        let (src_val, positions) = self.list_control_source(
          cur_scope,
          source_expr,
          preparation~,
        )
        let hit_min_cycle = self.min_cycle_depth
        let resolved_src_val = if preparation is None &&
          self_field_depth >= 0 &&
          is_self_comp_source_expr(source_expr) &&
          hit_min_cycle == self_field_depth {
          match src_val {
            Bottom(serrs) if all_direct_ref_cycle_errors(serrs) => {
              self.min_cycle_depth = prev_min_cycle
              List({ elems: [], tail: None, })
            }
            _ => {
              self.min_cycle_depth = merge_min_cycle_depth(
                prev_min_cycle, hit_min_cycle,
              )
              src_val
            }
          }
        } else {
          self.min_cycle_depth = merge_min_cycle_depth(
            prev_min_cycle, hit_min_cycle,
          )
          src_val
        }
        match resolved_src_val {
          Bottom(serrs) =>
            if has_resource_limit_error(serrs) {
              Err(Bottom(serrs))
            } else if all_cycle_errors(serrs) {
              errs.push(
                CueError::new(
                  CycleError,
                  "comprehension source references itself",
                  span~,
                ),
              )
              Ok(())
            } else {
              for e in serrs {
                errs.push(e)
              }
              Ok(())
            }
          Struct(s) => {
            let mut res_loop : Result[Unit, Value] = Ok(())
            for f in s.iteration_fields() {
              if struct_iter_required_error(f, span) is Some(err) {
                res_loop = Err(err)
                break
              }
              if f.kind != Regular || f.constraint != Normal {
                continue
              }
              match self.budget.consume_step() {
                Err(e) => {
                  res_loop = Err(bottom_err(ResourceLimit, e.message(), span~))
                  break
                }
                Ok(_) => ()
              }
              let child = self.new_scope(Some(cur_scope))
              match key_opt {
                Some(kname) if kname != "_" => {
                  let kv = String(f.name)
                  child.aliases.push({
                    name: kname,
                    target: ValueAlias(kv),
                    state: Evaluated(kv, None),
                  })
                }
                _ => ()
              }
              if val_name != "_" {
                child.aliases.push({
                  name: val_name,
                  target: ValueAlias(f.value),
                  state: Evaluated(f.value, None),
                })
              }
              match
                self.eval_list_comp_clauses(
                  child,
                  clauses,
                  clause_idx + 1,
                  body_expr,
                  values,
                  errs,
                  preparation~,
                ) {
                Err(limit_v) => {
                  res_loop = Err(limit_v)
                  break
                }
                Ok(_) => ()
              }
            }
            res_loop
          }
          List(l) => {
            let mut res_loop : Result[Unit, Value] = Ok(())
            for i, elem in l.elems {
              match self.budget.consume_step() {
                Err(e) => {
                  res_loop = Err(bottom_err(ResourceLimit, e.message(), span~))
                  break
                }
                Ok(_) => ()
              }
              let child = self.new_scope(Some(cur_scope))
              match key_opt {
                Some(kname) if kname != "_" => {
                  let kv = Value::Int(BigInt::from_int(i))
                  child.aliases.push({
                    name: kname,
                    target: ValueAlias(kv),
                    state: Evaluated(kv, None),
                  })
                }
                _ => ()
              }
              if val_name != "_" {
                child.aliases.push({
                  name: val_name,
                  target: ValueAlias(elem),
                  state: Evaluated(elem, None),
                })
              }
              if val_name != "_" && positions is Some(ids) {
                child.element_terms.set(val_name, ids[i])
              }
              match
                self.eval_list_comp_clauses(
                  child,
                  clauses,
                  clause_idx + 1,
                  body_expr,
                  values,
                  errs,
                  preparation~,
                ) {
                Err(limit_v) => {
                  res_loop = Err(limit_v)
                  break
                }
                Ok(_) => ()
              }
            }
            res_loop
          }
          _ => {
            let kind = if is_concrete_value(resolved_src_val) {
              TypeConflict
            } else {
              Incomplete
            }
            errs.push(
              CueError::new(
                kind,
                "cannot iterate over \{value_kind_name(resolved_src_val)} in `for` clause",
                span~,
              ),
            )
            Ok(())
          }
        }
      }
      If(cond_expr, span) => {
        let cond_val = self.resolve_for_op(
          self.eval_expr_in_scope(cur_scope, cond_expr),
        )
        match cond_val {
          Bottom(cerrs) =>
            if has_resource_limit_error(cerrs) {
              Err(Bottom(cerrs))
            } else {
              for e in cerrs {
                errs.push(e)
              }
              Ok(())
            }
          Bool(true) =>
            self.eval_list_comp_clauses(
              cur_scope,
              clauses,
              clause_idx + 1,
              body_expr,
              values,
              errs,
              preparation~,
            )
          Bool(false) => Ok(())
          _ => {
            let kind = if is_concrete_value(cond_val) {
              TypeConflict
            } else {
              Incomplete
            }
            errs.push(
              CueError::new(
                kind,
                "`if` condition must be bool, got \{value_kind_name(cond_val)}",
                span~,
              ),
            )
            Ok(())
          }
        }
      }
      Let(name, expr, _) => {
        let child = self.new_scope(Some(cur_scope))
        child.lets.push({ name, expr, decl_scope: cur_scope, state: Unstarted, })
        self.eval_list_comp_clauses(
          child,
          clauses,
          clause_idx + 1,
          body_expr,
          values,
          errs,
          preparation~,
        )
      }
    }
  }
  self.budget.leave_depth()
  res
}
