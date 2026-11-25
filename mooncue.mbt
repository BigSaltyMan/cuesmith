///|
/// Tokenizes a CUE source string using the `syntax` package lexer.
pub fn tokenize(
  source : String,
) -> Result[Array[@syntax.Token], @syntax.LexError] {
  @syntax.tokenize(source)
}
