///|
fn check_total_source_bytes(
  sources : Array[String],
  limits : @eval.EvalLimits,
) -> Result[Unit, Array[@eval.CueError]] {
  let budget = @eval.EvalBudget::new(limits)
  let mut total = 0
  for src in sources {
    total += utf8_string_byte_len(src)
    match budget.check_source_bytes(total) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
  }
  Ok(())
}

///|
fn preferred_ident_kind(name : String) -> @syntax.IdentKind {
  if name.has_prefix("_#") {
    HiddenDef
  } else if name.has_prefix("#") {
    Def
  } else if name.has_prefix("_") {
    Hidden
  } else {
    Regular
  }
}

///|
fn lookup_def_in_schema(
  schema_val : @eval.Value,
  def_name : String,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let schema_errs = @eval.collect_errors(schema_val)
  if !schema_errs.is_empty() {
    return Err(schema_errs)
  }
  match schema_val {
    Struct(s) => {
      let preferred = preferred_ident_kind(def_name)
      for f in s.fields {
        if f.name == def_name && f.kind == preferred {
          return Ok(f.value)
        }
      }
      Err([
        @eval.CueError::new(
          UndefinedRef,
          "definition `\{def_name}` not found in schema",
        ),
      ])
    }
    _ =>
      Err([
        @eval.CueError::new(
          UndefinedRef,
          "definition `\{def_name}` not found in schema",
        ),
      ])
  }
}

///|
/// Validates CUE `data` against a CUE `schema` and verifies concreteness.
///
/// When `def_name` is `None`, unifies `[schema, data]` in the same package scope
/// and resolves defaults before checking concreteness. When `def_name` is
/// `Some(name)` (for example `"#Server"`), looks up `name` in `schema`, unifies
/// it with the evaluated `data`, and checks concreteness.
pub fn vet(
  schema : String,
  data : String,
  def_name? : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  match check_total_source_bytes([schema, data], eff_limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  match def_name {
    None => {
      let val = @eval.eval_sources([schema, data], limits=eff_limits)
      check_concrete(val, limits=eff_limits)
    }
    Some(name) => {
      let schema_val = @eval.eval_source(schema, limits=eff_limits)
      let target_schema = match lookup_def_in_schema(schema_val, name) {
        Ok(v) => v
        Err(errs) => return Err(errs)
      }
      let data_val = @eval.eval_source(data, limits=eff_limits)
      let budget = @eval.EvalBudget::new(eff_limits)
      let unified = @eval.unify(target_schema, data_val, budget)
      check_concrete(unified, limits=eff_limits)
    }
  }
}

///|
/// Validates strict RFC 8259 `json_data` against a CUE `schema` and verifies concreteness.
///
/// Rejects non-JSON CUE extensions (comments, unquoted keys, trailing commas,
/// non-decimal/SI numbers, single-quoted bytes, unary `+`, `NaN`/`Infinity`)
/// before unifying with `schema` (or with `def_name` inside `schema`).
pub fn vet_json(
  schema : String,
  json_data : String,
  def_name? : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  match check_total_source_bytes([schema, json_data], eff_limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let json_expr = match validate_strict_json(json_data, limits=eff_limits) {
    Ok(expr) => expr
    Err(errs) => return Err(errs)
  }
  match def_name {
    None => {
      let schema_file = match @syntax.parse_file(schema) {
        Ok(f) => f
        Err(err) =>
          return Err([
            @eval.CueError::new(SyntaxError, err.message(), span=err.span()),
          ])
      }
      match json_expr {
        @syntax.Expr::Struct(decls, span) => {
          let json_file : @syntax.File = {
            pre_package_attrs: [],
            package_clause: None,
            imports: [],
            decls,
            span,
          }
          let val = @eval.eval_files(
            [schema_file, json_file],
            limits=eff_limits,
          )
          check_concrete(val, limits=eff_limits)
        }
        _ => {
          let schema_val = @eval.eval_file(schema_file, limits=eff_limits)
          let json_val = @eval.eval_expr(json_expr, limits=eff_limits)
          let budget = @eval.EvalBudget::new(eff_limits)
          let unified = @eval.unify(schema_val, json_val, budget)
          check_concrete(unified, limits=eff_limits)
        }
      }
    }
    Some(name) => {
      let schema_val = @eval.eval_source(schema, limits=eff_limits)
      let target_schema = match lookup_def_in_schema(schema_val, name) {
        Ok(v) => v
        Err(errs) => return Err(errs)
      }
      let json_val = @eval.eval_expr(json_expr, limits=eff_limits)
      let budget = @eval.EvalBudget::new(eff_limits)
      let unified = @eval.unify(target_schema, json_val, budget)
      check_concrete(unified, limits=eff_limits)
    }
  }
}

///|
/// Evaluates and unifies one or more CUE source strings, then exports the
/// concretized result to deterministic RFC 8259 JSON text.
pub fn export_json(
  sources : Array[String],
  limits? : @eval.EvalLimits,
  indent? : Int,
) -> Result[String, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let val = @eval.eval_sources(sources, limits=eff_limits)
  export_json_value(val, limits=eff_limits, indent?)
}
