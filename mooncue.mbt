///|
/// Tokenizes a CUE source string using the `syntax` package lexer.
pub fn tokenize(
  source : String,
) -> Result[Array[@syntax.Token], @syntax.LexError] {
  @syntax.tokenize(source)
}

///|
/// Parses a complete CUE source file into an AST using the `syntax` package parser.
pub fn parse(source : String) -> Result[@syntax.File, @syntax.SyntaxError] {
  @syntax.parse_file(source)
}

///|
/// Parses a standalone CUE expression using the `syntax` package parser.
pub fn parse_expr(source : String) -> Result[@syntax.Expr, @syntax.SyntaxError] {
  @syntax.parse_expr(source)
}

///|
/// Parses and formats a CUE source file into canonical `cue fmt`-style text.
pub fn format(source : String) -> Result[String, @syntax.SyntaxError] {
  @syntax.format(source)
}

///|
/// Evaluates a single CUE source string into a lattice `@eval.Value`.
///
/// Returns `Err(errs)` if any `Bottom` errors are present anywhere in the
/// evaluated value tree; incomplete non-concrete schemas succeed as `Ok(val)`.
pub fn eval(
  source : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let val = @eval.eval_source(source, limits?)
  let errs = @eval.collect_errors(val)
  if errs.is_empty() {
    Ok(val)
  } else {
    Err(errs)
  }
}

///|
/// Evaluates and unifies multiple CUE source strings in the same package scope.
///
/// Returns `Err(errs)` if any `Bottom` errors are present anywhere in the
/// evaluated value tree.
pub fn eval_all(
  sources : Array[String],
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  let val = @eval.eval_sources(sources, limits?)
  let errs = @eval.collect_errors(val)
  if errs.is_empty() {
    Ok(val)
  } else {
    Err(errs)
  }
}

///|
/// Validates CUE `data` against a CUE `schema` and verifies concreteness.
pub fn vet(
  schema : String,
  data : String,
  def_name? : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  @codec.vet(schema, data, def_name?, limits?)
}

///|
/// Validates strict RFC 8259 `json_data` against a CUE `schema` and verifies concreteness.
pub fn vet_json(
  schema : String,
  json_data : String,
  def_name? : String,
  limits? : @eval.EvalLimits,
) -> Result[@eval.Value, Array[@eval.CueError]] {
  @codec.vet_json(schema, json_data, def_name?, limits?)
}

///|
/// Evaluates and unifies one or more CUE source strings and exports deterministic JSON.
pub fn export_json(
  sources : Array[String],
  limits? : @eval.EvalLimits,
  indent? : Int,
) -> Result[String, Array[@eval.CueError]] {
  @codec.export_json(sources, limits?, indent?)
}

///|
/// Formats an evaluated `@eval.Value` into canonical CUE text.
pub fn format_value(val : @eval.Value) -> String {
  @codec.format_value(val)
}
