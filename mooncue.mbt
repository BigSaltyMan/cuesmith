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
