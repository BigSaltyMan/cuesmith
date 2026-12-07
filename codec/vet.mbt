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
fn parse_vet_file(
  source : String,
) -> Result[@syntax.File, Array[@eval.CueError]] {
  match @syntax.parse_file(source) {
    Ok(f) => Ok(f)
    Err(err) =>
      Err([@eval.CueError::new(SyntaxError, err.message(), span=err.span())])
  }
}

///|
/// Validates CUE `data` against a CUE `schema` using an explicit `EvalConfig`
/// and verifies concreteness.
pub fn vet_with_config(
  schema : String,
  data : String,
  config : @eval.EvalConfig,
  def_name? : String,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  match check_total_source_bytes([schema, data], config.limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let schema_file = match parse_vet_file(schema) {
    Ok(f) => f
    Err(errs) => return Err(errs)
  }
  let budget = @eval.EvalBudget::new(config.limits)
  match def_name {
    None => {
      let data_file = match parse_vet_file(data) {
        Ok(f) => f
        Err(errs) => return Err(errs)
      }
      let session = @eval.SchemaSession::from_files(
        [schema_file, data_file],
        config,
        budget~,
      )
      check_concrete_session(session)
    }
    Some(name) => {
      let session = @eval.SchemaSession::from_file(schema_file, config, budget~)
      let selected = match
        session.select_def(name, preferred_ident_kind(name)) {
        Ok(s) => s
        Err(errs) => return Err(errs)
      }
      let data_file = match parse_vet_file(data) {
        Ok(f) => f
        Err(errs) => return Err(errs)
      }
      let unified = selected.unify_file(data_file, tags=config.tags)
      check_concrete_session(unified)
    }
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
  vet_with_config(
    schema,
    data,
    @eval.EvalConfig::new(limits=eff_limits),
    def_name?,
  )
}

///|
fn vet_parsed_expr_with_config(
  schema : String,
  data_expr : @syntax.Expr,
  config : @eval.EvalConfig,
  budget : @eval.EvalBudget,
  def_name? : String,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let schema_file = match parse_vet_file(schema) {
    Ok(f) => f
    Err(errs) => return Err(errs)
  }
  match def_name {
    None =>
      match data_expr {
        @syntax.Expr::Struct(decls, span) => {
          let data_file : @syntax.File = {
            pre_package_attrs: [],
            package_clause: None,
            imports: [],
            decls,
            span,
          }
          let session = @eval.SchemaSession::from_files(
            [schema_file, data_file],
            config,
            budget~,
          )
          check_concrete_session(session)
        }
        _ => {
          let session = @eval.SchemaSession::from_file(
            schema_file,
            config,
            budget~,
          )
          check_concrete_session(session.unify_expr(data_expr))
        }
      }
    Some(name) => {
      let session = @eval.SchemaSession::from_file(schema_file, config, budget~)
      let selected = match
        session.select_def(name, preferred_ident_kind(name)) {
        Ok(s) => s
        Err(errs) => return Err(errs)
      }
      check_concrete_session(selected.unify_expr(data_expr))
    }
  }
}

///|
/// Validates strict RFC 8259 `json_data` against a CUE `schema` using an
/// explicit `EvalConfig` and verifies concreteness.
pub fn vet_json_with_config(
  schema : String,
  json_data : String,
  config : @eval.EvalConfig,
  def_name? : String,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  match check_total_source_bytes([schema, json_data], config.limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let budget = @eval.EvalBudget::new(config.limits)
  let json_expr = match validate_strict_json_with_budget(json_data, budget) {
    Ok(expr) => expr
    Err(errs) => return Err(errs)
  }
  vet_parsed_expr_with_config(schema, json_expr, config, budget, def_name?)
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
  vet_json_with_config(
    schema,
    json_data,
    @eval.EvalConfig::new(limits=eff_limits),
    def_name?,
  )
}

///|
/// Validates YAML 1.2 Core Schema `yaml_data` against a CUE `schema` using an
/// explicit `EvalConfig` and verifies concreteness.
pub fn vet_yaml_with_config(
  schema : String,
  yaml_data : String,
  config : @eval.EvalConfig,
  def_name? : String,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  match check_total_source_bytes([schema, yaml_data], config.limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let budget = @eval.EvalBudget::new(config.limits)
  let yaml_expr = match parse_yaml_expr_with_budget(yaml_data, budget) {
    Ok(expr) => expr
    Err(errs) => return Err(errs)
  }
  vet_parsed_expr_with_config(schema, yaml_expr, config, budget, def_name?)
}

///|
/// Validates YAML 1.2 Core Schema `yaml_data` against a CUE `schema` and
/// verifies concreteness.
pub fn vet_yaml(
  schema : String,
  yaml_data : String,
  def_name? : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  vet_yaml_with_config(
    schema,
    yaml_data,
    @eval.EvalConfig::new(limits=eff_limits),
    def_name?,
  )
}

///|
/// Validates strict JSON or YAML `data` directly against a JSON Schema document
/// (`Draft-07` or `Draft 2020-12`) using `config.limits`.
///
/// Supports Draft 2020-12 annotation propagation (`unevaluatedProperties` and
/// `unevaluatedItems`), embedded `$id`, `$anchor`, `$dynamicRef`/`$dynamicAnchor`,
/// and Draft 2020-12 content keywords (`contentEncoding`, `contentMediaType`,
/// `contentSchema`) as annotations by default or enforced when `assert_content=true`
/// (which also opts into Draft-07 `contentEncoding`/`contentMediaType` assertion).
pub fn vet_json_schema_with_config(
  schema_json : String,
  data : String,
  config : @eval.EvalConfig,
  def_name~ : String = "#Schema",
  is_yaml_data~ : Bool = false,
  external_resources? : Map[String, String],
  assert_content~ : Bool = false,
  assert_format~ : Bool = false,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  eval_json_schema_direct(
    schema_json,
    data,
    config,
    def_name~,
    is_yaml_data~,
    external_resources?,
    assert_content~,
    assert_format~,
  )
}

///|
/// Evaluates and unifies one or more CUE source strings using an explicit
/// `EvalConfig`, then exports the concretized result to deterministic RFC 8259
/// JSON text.
pub fn export_json_with_config(
  sources : Array[String],
  config : @eval.EvalConfig,
  indent? : Int32,
) -> Result[String, Array[@eval.CueError]] {
  export_json_session(
    @eval.SchemaSession::from_sources(sources, config),
    indent?,
  )
}

///|
/// Evaluates and unifies one or more CUE source strings, then exports the
/// concretized result to deterministic RFC 8259 JSON text.
pub fn export_json(
  sources : Array[String],
  limits? : @eval.EvalLimits,
  indent? : Int32,
) -> Result[String, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  export_json_with_config(
    sources,
    @eval.EvalConfig::new(limits=eff_limits),
    indent?,
  )
}

///|
/// Exports a concrete CUE value to deterministic YAML 1.2 Core Schema text,
/// sharing the caller's `EvalBudget` and optional builtin validator resolver.
pub fn export_yaml_value_with_budget(
  val : @eval.Value,
  budget : @eval.EvalBudget,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[String, Array[@eval.CueError]] {
  let concrete = match check_concrete_with_budget(val, budget, validator?) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  write_concrete_yaml_with_budget(concrete, budget)
}

///|
/// Exports a concrete CUE value to deterministic YAML 1.2 Core Schema text.
pub fn export_yaml_value(
  val : @eval.Value,
  limits? : @eval.EvalLimits,
  validator? : (
    String,
    String,
    Array[@eval.Value],
    @eval.Value,
    @eval.EvalBudget,
  ) -> @eval.BuiltinValidationResult,
) -> Result[String, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let budget = @eval.EvalBudget::new(eff_limits)
  export_yaml_value_with_budget(val, budget, validator?)
}

///|
/// Validates concreteness within a stateful `@eval.SchemaSession` and exports
/// deterministic YAML 1.2 Core Schema text sharing `session.budget()`.
pub fn export_yaml_session(
  session : @eval.SchemaSession,
) -> Result[String, Array[@eval.CueError]] {
  let concrete = match check_concrete_session(session) {
    Ok(v) => v
    Err(errs) => return Err(errs)
  }
  write_concrete_yaml_with_budget(concrete, session.budget())
}

///|
/// Evaluates and unifies one or more CUE source strings using an explicit
/// `EvalConfig`, then exports the concretized result to deterministic YAML 1.2
/// Core Schema text.
pub fn export_yaml_with_config(
  sources : Array[String],
  config : @eval.EvalConfig,
) -> Result[String, Array[@eval.CueError]] {
  export_yaml_session(@eval.SchemaSession::from_sources(sources, config))
}

///|
/// Evaluates and unifies one or more CUE source strings, then exports the
/// concretized result to deterministic YAML 1.2 Core Schema text.
pub fn export_yaml(
  sources : Array[String],
  limits? : @eval.EvalLimits,
) -> Result[String, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  export_yaml_with_config(sources, @eval.EvalConfig::new(limits=eff_limits))
}
