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
  match def_name {
    None => {
      let val = @eval.eval_sources_with_config([schema, data], config)
      check_concrete(
        val,
        limits=config.limits,
        validator?=config.validator_resolver,
      )
    }
    Some(name) => {
      let schema_val = @eval.eval_source_with_config(schema, config)
      let target_schema = match lookup_def_in_schema(schema_val, name) {
        Ok(v) => v
        Err(errs) => return Err(errs)
      }
      let data_val = @eval.eval_source_with_config(data, config)
      let budget = @eval.EvalBudget::new(config.limits)
      let unified = @eval.unify(
        target_schema,
        data_val,
        budget,
        validator?=config.validator_resolver,
      )
      check_concrete_with_budget(
        unified,
        budget,
        validator?=config.validator_resolver,
      )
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
  match def_name {
    None => {
      let schema_file = match @syntax.parse_file(schema) {
        Ok(f) => f
        Err(err) =>
          return Err([
            @eval.CueError::new(SyntaxError, err.message(), span=err.span()),
          ])
      }
      match data_expr {
        @syntax.Expr::Struct(decls, span) => {
          let data_file : @syntax.File = {
            pre_package_attrs: [],
            package_clause: None,
            imports: [],
            decls,
            span,
          }
          let val = @eval.eval_files_with_config(
            [schema_file, data_file],
            config,
          )
          check_concrete_with_budget(
            val,
            budget,
            validator?=config.validator_resolver,
          )
        }
        _ => {
          let schema_val = @eval.eval_file_with_config(schema_file, config)
          let data_val = @eval.eval_expr_with_config(data_expr, config)
          let unified = @eval.unify(
            schema_val,
            data_val,
            budget,
            validator?=config.validator_resolver,
          )
          check_concrete_with_budget(
            unified,
            budget,
            validator?=config.validator_resolver,
          )
        }
      }
    }
    Some(name) => {
      let schema_val = @eval.eval_source_with_config(schema, config)
      let target_schema = match lookup_def_in_schema(schema_val, name) {
        Ok(v) => v
        Err(errs) => return Err(errs)
      }
      let data_val = @eval.eval_expr_with_config(data_expr, config)
      let unified = @eval.unify(
        target_schema,
        data_val,
        budget,
        validator?=config.validator_resolver,
      )
      check_concrete_with_budget(
        unified,
        budget,
        validator?=config.validator_resolver,
      )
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
/// (`Draft-07` or `Draft 2020-12`) compiled in-memory with `config`.
pub fn vet_json_schema_with_config(
  schema_json : String,
  data : String,
  config : @eval.EvalConfig,
  def_name~ : String = "#Schema",
  is_yaml_data~ : Bool = false,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let compiled_cue = match
    import_json_schema(schema_json, def_name~, limits=config.limits) {
    Ok(c) => c
    Err(errs) => return Err(errs)
  }
  if is_yaml_data {
    vet_yaml_with_config(compiled_cue, data, config, def_name~)
  } else {
    vet_json_with_config(compiled_cue, data, config, def_name~)
  }
}

///|
/// Validates strict JSON `json_data` directly against a JSON Schema document.
pub fn vet_json_schema(
  schema_json : String,
  json_data : String,
  def_name~ : String = "#Schema",
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  vet_json_schema_with_config(
    schema_json,
    json_data,
    @eval.EvalConfig::new(limits=eff_limits),
    def_name~,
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
  let val = @eval.eval_sources_with_config(sources, config)
  export_json_value(
    val,
    limits=config.limits,
    indent?,
    validator?=config.validator_resolver,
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
/// Evaluates and unifies one or more CUE source strings using an explicit
/// `EvalConfig`, then exports the concretized result to deterministic YAML 1.2
/// Core Schema text.
pub fn export_yaml_with_config(
  sources : Array[String],
  config : @eval.EvalConfig,
) -> Result[String, Array[@eval.CueError]] {
  let val = @eval.eval_sources_with_config(sources, config)
  export_yaml_value(
    val,
    limits=config.limits,
    validator?=config.validator_resolver,
  )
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
