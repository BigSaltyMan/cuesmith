///|
/// Bounded resource limits for safe CUE parsing, evaluation, and export.
///
/// The defaults are chosen to protect against pathological inputs such as
/// disjunction explosion, deep nesting (safe on Windows 1 MB native debug
/// stacks), huge ASTs, and unbounded output expansion.
#derive(Eq, Debug)
pub(all) struct EvalLimits {
  max_source_bytes : Int32
  max_ast_nodes : Int32
  max_eval_steps : Int32
  max_depth : Int32
  max_disjunction_branches : Int32
  max_output_bytes : Int32
}

///|
/// Returns the default safe `EvalLimits` configuration.
pub fn EvalLimits::default() -> EvalLimits {
  {
    max_source_bytes: 1_048_576,
    max_ast_nodes: 100_000,
    max_eval_steps: 200_000,
    max_depth: 128,
    max_disjunction_branches: 256,
    max_output_bytes: 4_194_304,
  }
}

///|
/// Diagnostic error returned when an `EvalLimits` guardrail is exceeded.
///
/// Each variant stores `(actual, limit)`.
#derive(Eq, Debug)
pub(all) enum LimitError {
  SourceBytesExceeded(Int32, Int32)
  AstNodesExceeded(Int32, Int32)
  EvalStepsExceeded(Int32, Int32)
  MaxDepthExceeded(Int32, Int32)
  DisjunctionBranchesExceeded(Int32, Int32)
  OutputBytesExceeded(Int32, Int32)
}

///|
/// Formats a `LimitError` as a human-readable diagnostic message.
pub fn LimitError::message(self : LimitError) -> String {
  match self {
    SourceBytesExceeded(actual, limit) =>
      "source size (\{actual} bytes) exceeds limit (\{limit} bytes)"
    AstNodesExceeded(actual, limit) =>
      "AST node count (\{actual}) exceeds limit (\{limit})"
    EvalStepsExceeded(actual, limit) =>
      "evaluation steps (\{actual}) exceeds limit (\{limit})"
    MaxDepthExceeded(actual, limit) =>
      "maximum evaluation depth (\{actual}) exceeds limit (\{limit})"
    DisjunctionBranchesExceeded(actual, limit) =>
      "disjunction branches (\{actual}) exceeds limit (\{limit})"
    OutputBytesExceeded(actual, limit) =>
      "output size (\{actual} bytes) exceeds limit (\{limit})"
  }
}

///|
/// Mutable runtime budget tracker enforcing `EvalLimits` during evaluation.
#derive(Eq, Debug)
pub struct EvalBudget {
  priv limits : EvalLimits
  priv mut steps : Int32
  priv mut depth : Int32
}

///|
/// Creates a fresh `EvalBudget` with the provided `EvalLimits`.
pub fn EvalBudget::new(limits : EvalLimits) -> EvalBudget {
  { limits, steps: 0, depth: 0, }
}

///|
/// Returns the `EvalLimits` configured for this budget.
pub fn EvalBudget::limits(self : EvalBudget) -> EvalLimits {
  self.limits
}

///|
/// Returns the number of evaluation steps consumed so far.
pub fn EvalBudget::steps_used(self : EvalBudget) -> Int32 {
  self.steps
}

///|
/// Returns the current nesting depth tracked by this budget.
pub fn EvalBudget::current_depth(self : EvalBudget) -> Int32 {
  self.depth
}

///|
/// Checks whether an input source byte length fits within `max_source_bytes`.
pub fn EvalBudget::check_source_bytes(
  self : EvalBudget,
  byte_len : Int32,
) -> Result[Unit, LimitError] {
  if byte_len > self.limits.max_source_bytes {
    Err(SourceBytesExceeded(byte_len, self.limits.max_source_bytes))
  } else {
    Ok(())
  }
}

///|
/// Consumes one evaluation step, failing if `max_eval_steps` would be exceeded.
pub fn EvalBudget::consume_step(self : EvalBudget) -> Result[Unit, LimitError] {
  if self.steps >= self.limits.max_eval_steps {
    let attempted = if self.steps < 0 { 1 } else { self.steps + 1 }
    Err(EvalStepsExceeded(attempted, self.limits.max_eval_steps))
  } else {
    self.steps += 1
    Ok(())
  }
}

///|
/// Enters one level of nesting, failing if `max_depth` would be exceeded.
///
/// On `Err`, the recorded depth is not incremented.
pub fn EvalBudget::enter_depth(self : EvalBudget) -> Result[Unit, LimitError] {
  if self.depth >= self.limits.max_depth {
    let attempted = if self.depth < 0 { 1 } else { self.depth + 1 }
    Err(MaxDepthExceeded(attempted, self.limits.max_depth))
  } else {
    self.depth += 1
    Ok(())
  }
}

///|
/// Leaves one level of nesting, saturating at `0`.
pub fn EvalBudget::leave_depth(self : EvalBudget) -> Unit {
  if self.depth > 0 {
    self.depth -= 1
  }
}

///|
/// Checks whether a disjunction branch count fits within `max_disjunction_branches`.
pub fn EvalBudget::check_branches(
  self : EvalBudget,
  count : Int32,
) -> Result[Unit, LimitError] {
  if count > self.limits.max_disjunction_branches {
    Err(
      DisjunctionBranchesExceeded(count, self.limits.max_disjunction_branches),
    )
  } else {
    Ok(())
  }
}

///|
/// Checks whether an output byte length fits within `max_output_bytes`.
pub fn EvalBudget::check_output_bytes(
  self : EvalBudget,
  byte_len : Int32,
) -> Result[Unit, LimitError] {
  if byte_len > self.limits.max_output_bytes {
    Err(OutputBytesExceeded(byte_len, self.limits.max_output_bytes))
  } else {
    Ok(())
  }
}

///|
priv enum AstWorkItem {
  WorkDecl(@syntax.Decl)
  WorkExpr(@syntax.Expr)
  WorkLabel(@syntax.Label)
  WorkClause(@syntax.Clause)
  WorkListElem(@syntax.ListElem)
}

///|
fn bump_ast_count(
  count : Ref[Int32],
  max_nodes : Int32,
) -> Result[Unit, LimitError] {
  let next = count.val + 1
  if next > max_nodes {
    Err(AstNodesExceeded(next, max_nodes))
  } else {
    count.val = next
    Ok(())
  }
}

///|
fn check_worklist_quota(
  count : Ref[Int32],
  work_len : Int32,
  add_count : Int64,
  max_nodes : Int32,
) -> Result[Unit, LimitError] {
  if max_nodes < 0 {
    return Err(AstNodesExceeded(1, max_nodes))
  }
  let total = count.val.to_int64() + work_len.to_int64() + add_count
  if total > max_nodes.to_int64() {
    let exceeded = if max_nodes == 2147483647 {
      max_nodes
    } else {
      max_nodes + 1
    }
    Err(AstNodesExceeded(exceeded, max_nodes))
  } else {
    Ok(())
  }
}

///|
fn run_ast_worklist(
  work : Array[AstWorkItem],
  count : Ref[Int32],
  max_nodes : Int32,
) -> Result[Int32, LimitError] {
  while !work.is_empty() {
    let item = work.pop().unwrap()
    match item {
      WorkDecl(decl) => {
        if bump_ast_count(count, max_nodes) is Err(e) {
          return Err(e)
        }
        match decl {
          Field(labels, value, attrs, _) => {
            let needed = attrs.length().to_int64() +
              1L +
              labels.length().to_int64() * 2L
            if check_worklist_quota(count, work.length(), needed, max_nodes)
              is Err(e) {
              return Err(e)
            }
            for attr in attrs {
              let _ = attr
              if bump_ast_count(count, max_nodes) is Err(e) {
                return Err(e)
              }
            }
            work.push(WorkExpr(value))
            for field_label in labels {
              if bump_ast_count(count, max_nodes) is Err(e) {
                return Err(e)
              }
              work.push(WorkLabel(field_label.label))
            }
          }
          Let(_, value, _) => {
            if check_worklist_quota(count, work.length(), 1L, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(value))
          }
          Embed(expr, attrs, _) => {
            let needed = attrs.length().to_int64() + 1L
            if check_worklist_quota(count, work.length(), needed, max_nodes)
              is Err(e) {
              return Err(e)
            }
            for attr in attrs {
              let _ = attr
              if bump_ast_count(count, max_nodes) is Err(e) {
                return Err(e)
              }
            }
            work.push(WorkExpr(expr))
          }
          Ellipsis(_) | Attribute(_) => ()
          Comprehension(clauses, decls, _) => {
            let needed = decls.length().to_int64() + clauses.length().to_int64()
            if check_worklist_quota(count, work.length(), needed, max_nodes)
              is Err(e) {
              return Err(e)
            }
            for child in decls {
              work.push(WorkDecl(child))
            }
            for clause in clauses {
              work.push(WorkClause(clause))
            }
          }
        }
      }
      WorkLabel(label) => {
        if bump_ast_count(count, max_nodes) is Err(e) {
          return Err(e)
        }
        match label {
          Ident(_, _, _) | StringLit(_, _) => ()
          DynamicExpr(expr, _) | Pattern(_, expr, _) => {
            if check_worklist_quota(count, work.length(), 1L, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(expr))
          }
          DynamicInterp(parts, _) => {
            if check_worklist_quota(
                count,
                work.length(),
                parts.length().to_int64(),
                max_nodes,
              )
              is Err(e) {
              return Err(e)
            }
            for part in parts {
              match part {
                Text(_) =>
                  if bump_ast_count(count, max_nodes) is Err(e) {
                    return Err(e)
                  }
                Expr(expr) => work.push(WorkExpr(expr))
              }
            }
          }
        }
      }
      WorkClause(clause) => {
        if bump_ast_count(count, max_nodes) is Err(e) {
          return Err(e)
        }
        if check_worklist_quota(count, work.length(), 1L, max_nodes) is Err(e) {
          return Err(e)
        }
        match clause {
          For(_, _, iter, _) => work.push(WorkExpr(iter))
          If(cond, _) => work.push(WorkExpr(cond))
          Let(_, value, _) => work.push(WorkExpr(value))
        }
      }
      WorkListElem(elem) =>
        match elem {
          Expr(expr) => {
            if check_worklist_quota(count, work.length(), 1L, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(expr))
          }
          Comprehension(clauses, body, _) => {
            if bump_ast_count(count, max_nodes) is Err(e) {
              return Err(e)
            }
            let needed = 1L + clauses.length().to_int64()
            if check_worklist_quota(count, work.length(), needed, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(body))
            for clause in clauses {
              work.push(WorkClause(clause))
            }
          }
        }
      WorkExpr(expr) => {
        if bump_ast_count(count, max_nodes) is Err(e) {
          return Err(e)
        }
        match expr {
          Null(_)
          | Bool(_, _)
          | Int(_, _)
          | Float(_, _)
          | String(_, _)
          | Bytes(_, _)
          | Bottom(_)
          | Ident(_, _, _) => ()
          StringInterp(parts, _) => {
            if check_worklist_quota(
                count,
                work.length(),
                parts.length().to_int64(),
                max_nodes,
              )
              is Err(e) {
              return Err(e)
            }
            for part in parts {
              match part {
                Text(_) =>
                  if bump_ast_count(count, max_nodes) is Err(e) {
                    return Err(e)
                  }
                Expr(inner) => work.push(WorkExpr(inner))
              }
            }
          }
          BytesInterp(parts, _) => {
            if check_worklist_quota(
                count,
                work.length(),
                parts.length().to_int64(),
                max_nodes,
              )
              is Err(e) {
              return Err(e)
            }
            for part in parts {
              match part {
                BytesChunk(_) =>
                  if bump_ast_count(count, max_nodes) is Err(e) {
                    return Err(e)
                  }
                Expr(inner) => work.push(WorkExpr(inner))
              }
            }
          }
          Unary(_, inner, _) | Paren(inner, _) | Alias(_, inner, _) => {
            if check_worklist_quota(count, work.length(), 1L, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(inner))
          }
          Binary(_, left, right, _) => {
            if check_worklist_quota(count, work.length(), 2L, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(right))
            work.push(WorkExpr(left))
          }
          Struct(decls, _) => {
            if check_worklist_quota(
                count,
                work.length(),
                decls.length().to_int64(),
                max_nodes,
              )
              is Err(e) {
              return Err(e)
            }
            for decl in decls {
              work.push(WorkDecl(decl))
            }
          }
          List(elems, ellipsis_type, _, _) => {
            let needed = elems.length().to_int64() +
              (if ellipsis_type is Some(_) { 1L } else { 0L })
            if check_worklist_quota(count, work.length(), needed, max_nodes)
              is Err(e) {
              return Err(e)
            }
            match ellipsis_type {
              Some(ty) => work.push(WorkExpr(ty))
              None => ()
            }
            for elem in elems {
              work.push(WorkListElem(elem))
            }
          }
          Selector(target, _, _) => {
            if check_worklist_quota(count, work.length(), 1L, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(target))
          }
          Index(target, index, _) => {
            if check_worklist_quota(count, work.length(), 2L, max_nodes)
              is Err(e) {
              return Err(e)
            }
            work.push(WorkExpr(index))
            work.push(WorkExpr(target))
          }
          Slice(target, low, high, _) => {
            let needed = 1L +
              (if low is Some(_) { 1L } else { 0L }) +
              (if high is Some(_) { 1L } else { 0L })
            if check_worklist_quota(count, work.length(), needed, max_nodes)
              is Err(e) {
              return Err(e)
            }
            match high {
              Some(hi) => work.push(WorkExpr(hi))
              None => ()
            }
            match low {
              Some(lo) => work.push(WorkExpr(lo))
              None => ()
            }
            work.push(WorkExpr(target))
          }
          Call(callee, args, _) => {
            let needed = args.length().to_int64() + 1L
            if check_worklist_quota(count, work.length(), needed, max_nodes)
              is Err(e) {
              return Err(e)
            }
            for arg in args {
              work.push(WorkExpr(arg))
            }
            work.push(WorkExpr(callee))
          }
        }
      }
    }
  }
  Ok(count.val)
}

///|
/// Counts all AST nodes in a `@syntax.File`, short-circuiting as soon as
/// `max_nodes` is exceeded. Uses an explicit worklist so deeply nested ASTs
/// cannot overflow the call stack.
pub fn count_file_ast_nodes(
  file : @syntax.File,
  max_nodes : Int32,
) -> Result[Int32, LimitError] {
  let count : Ref[Int32] = { val: 0, }
  if bump_ast_count(count, max_nodes) is Err(e) {
    return Err(e)
  }
  if check_worklist_quota(
      count,
      0,
      file.pre_package_attrs.length().to_int64(),
      max_nodes,
    )
    is Err(e) {
    return Err(e)
  }
  for attr in file.pre_package_attrs {
    let _ = attr
    if bump_ast_count(count, max_nodes) is Err(e) {
      return Err(e)
    }
  }
  match file.package_clause {
    Some(_) => if bump_ast_count(count, max_nodes) is Err(e) { return Err(e) }
    None => ()
  }
  if check_worklist_quota(count, 0, file.imports.length().to_int64(), max_nodes)
    is Err(e) {
    return Err(e)
  }
  for imp in file.imports {
    if bump_ast_count(count, max_nodes) is Err(e) {
      return Err(e)
    }
    if check_worklist_quota(count, 0, imp.specs.length().to_int64(), max_nodes)
      is Err(e) {
      return Err(e)
    }
    for spec in imp.specs {
      let _ = spec
      if bump_ast_count(count, max_nodes) is Err(e) {
        return Err(e)
      }
    }
  }
  if check_worklist_quota(count, 0, file.decls.length().to_int64(), max_nodes)
    is Err(e) {
    return Err(e)
  }
  let work : Array[AstWorkItem] = []
  for decl in file.decls {
    work.push(WorkDecl(decl))
  }
  run_ast_worklist(work, count, max_nodes)
}

///|
/// Counts all AST nodes in a `@syntax.Expr`, short-circuiting as soon as
/// `max_nodes` is exceeded. Uses an explicit worklist so deeply nested ASTs
/// cannot overflow the call stack.
pub fn count_expr_ast_nodes(
  expr : @syntax.Expr,
  max_nodes : Int32,
) -> Result[Int32, LimitError] {
  let count : Ref[Int32] = { val: 0, }
  let work : Array[AstWorkItem] = [WorkExpr(expr)]
  run_ast_worklist(work, count, max_nodes)
}
