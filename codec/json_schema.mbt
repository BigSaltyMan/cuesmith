///|
/// Maximum absolute base-10 exponent permitted in JSON Schema numeric literals.
const JSON_SCHEMA_MAX_ABS_EXP : Int32 = 1000

///|
/// Maximum total decimal digits permitted when materializing an exact integer
/// from scientific notation (e.g. `1e1000`).
const JSON_SCHEMA_MAX_INT_DIGITS : Int32 = 1024

///|
/// Canonical Draft 2020-12 meta-schema URI emitted at the root of exported
/// object schemas.
const JSON_SCHEMA_2020_12_URI : String = "https://json-schema.org/draft/2020-12/schema"

///|
/// Number of scanned characters per step deducted from `EvalBudget` inside
/// JSON whitespace, string, and number loops.
const JSON_SCAN_STEP_STRIDE : Int32 = 64

///|
/// RE2-compatible character class equivalent to ECMAScript `.` (excludes all
/// four ECMAScript LineTerminator code points: LF, CR, LS, PS).
const ECMA_DOT_REWRITE : String = "[^\\n\\r\\u2028\\u2029]"

///|
/// Character-class body matching the exact ECMAScript `\s` whitespace +
/// LineTerminator character set (usable verbatim in both RE2 and ECMAScript).
const ECMA_WS_CLASS_BODY : String = "\\t\\n\\v\\f\\r \\u00a0\\u1680\\u2000-\\u200a\\u2028\\u2029\\u202f\\u205f\\u3000\\ufeff"

///|
#derive(Eq)
priv enum JsonSchemaDialect {
  Draft07
  Draft2020_12
}

///|
priv struct Draft2020VocabSet {
  is_custom : Bool
  core : Bool
  applicator : Bool
  unevaluated : Bool
  validation : Bool
  meta_data : Bool
  format_annotation : Bool
  format_assertion : Bool
  content : Bool
}

///|
fn default_draft2020_vocab_set() -> Draft2020VocabSet {
  {
    is_custom: false,
    core: true,
    applicator: true,
    unevaluated: true,
    validation: true,
    meta_data: true,
    format_annotation: true,
    format_assertion: false,
    content: true,
  }
}

///|
fn default_draft07_vocab_set() -> Draft2020VocabSet {
  {
    is_custom: false,
    core: true,
    applicator: true,
    unevaluated: true,
    validation: true,
    meta_data: true,
    format_annotation: true,
    format_assertion: false,
    content: true,
  }
}

///|
priv struct JsonNumber {
  raw : String
  negative : Bool
  sig_digits : String
  exp10 : Int32
}

///|
priv enum JsonNode {
  JNull(@syntax.Span)
  JBool(Bool, @syntax.Span)
  JNumber(JsonNumber, @syntax.Span)
  JString(String, @syntax.Span)
  JArray(Array[JsonNode], @syntax.Span)
  JObject(Array[(String, JsonNode)], Map[String, JsonNode], @syntax.Span)
}

///|
fn JsonNode::span(self : JsonNode) -> @syntax.Span {
  match self {
    JNull(sp)
    | JBool(_, sp)
    | JNumber(_, sp)
    | JString(_, sp)
    | JArray(_, sp)
    | JObject(_, _, sp) => sp
  }
}

///|
fn js_error_at(
  path : Array[String],
  kind : @eval.CueErrorKind,
  message : String,
  span? : @syntax.Span,
) -> @eval.CueError {
  { path: path.copy(), kind, message, span, }
}

///|
fn push_path(path : Array[String], seg : String) -> Array[String] {
  let out = path.copy()
  out.push(seg)
  out
}

///|
priv suberror SchemaError {
  SchemaError(@eval.CueError)
}

///|
fn raise_schema_err(
  path : Array[String],
  kind : @eval.CueErrorKind,
  message : String,
  span? : @syntax.Span,
) -> Unit raise SchemaError {
  raise SchemaError(js_error_at(path, kind, message, span?))
}

///|
fn JsonNumber::is_zero(self : JsonNumber) -> Bool {
  self.sig_digits.is_empty()
}

///|
fn JsonNumber::is_negative(self : JsonNumber) -> Bool {
  self.negative && !self.is_zero()
}

///|
fn JsonNumber::is_integer(self : JsonNumber) -> Bool {
  self.is_zero() || self.exp10 >= 0
}

///|
fn JsonNumber::to_exact_bigint(self : JsonNumber) -> Result[BigInt, String] {
  if self.is_zero() {
    return Ok(BigInt::from_int(0))
  }
  if self.exp10 < 0 {
    return Err("number `\{self.raw}` is not an integer")
  }
  if self.sig_digits.length() + self.exp10 > JSON_SCHEMA_MAX_INT_DIGITS {
    return Err(
      "integer literal `\{self.raw}` exceeds maximum decimal digit limit (\{JSON_SCHEMA_MAX_INT_DIGITS})",
    )
  }
  let buf = StringBuilder()
  buf.write_string(self.sig_digits)
  for _ in 0..<self.exp10 {
    buf.write_char('0')
  }
  let mag = @string.parse_bigint(buf.to_string(), radix=10) catch {
    _ => return Err("invalid integer literal `\{self.raw}`")
  }
  Ok(if self.negative { -mag } else { mag })
}

///|
fn parse_decimal_string_norm(
  s : String,
) -> Result[(Bool, String, Int32), String] {
  let chars = s.to_array()
  let len = chars.length()
  if len == 0 {
    return Err("empty decimal string")
  }
  let mut idx = 0
  let mut neg = false
  if chars[idx] == '-' {
    neg = true
    idx += 1
  } else if chars[idx] == '+' {
    idx += 1
  }
  let raw_digits = StringBuilder()
  let mut frac_digits = 0
  let mut saw_dot = false
  while idx < len {
    let ch = chars[idx]
    if ch == 'e' || ch == 'E' {
      idx += 1
      break
    } else if ch == '.' {
      saw_dot = true
      idx += 1
    } else if ch >= '0' && ch <= '9' {
      raw_digits.write_char(ch)
      if saw_dot {
        frac_digits += 1
      }
      idx += 1
    } else {
      return Err("unexpected character '\{ch}' in decimal string '\{s}'")
    }
  }
  let mut exp_val = 0
  if idx < len {
    let mut exp_neg = false
    if chars[idx] == '-' {
      exp_neg = true
      idx += 1
    } else if chars[idx] == '+' {
      idx += 1
    }
    while idx < len {
      let ch = chars[idx]
      if ch >= '0' && ch <= '9' {
        exp_val = exp_val * 10 + (ch.to_int() - '0'.to_int())
        idx += 1
      } else {
        return Err("unexpected exponent character in decimal string '\{s}'")
      }
    }
    if exp_neg {
      exp_val = -exp_val
    }
  }
  let dchars = raw_digits.to_string().to_array()
  let mut start = 0
  while start < dchars.length() && dchars[start] == '0' {
    start += 1
  }
  if start >= dchars.length() {
    return Ok((false, "", 0))
  }
  let mut end = dchars.length()
  while end > start && dchars[end - 1] == '0' {
    end -= 1
  }
  let trailing = dchars.length() - end
  let sig = StringBuilder()
  for i in start..<end {
    sig.write_char(dchars[i])
  }
  Ok((neg, sig.to_string(), exp_val - frac_digits + trailing))
}

///|
fn JsonNumber::to_cue_lexeme(
  self : JsonNumber,
  path : Array[String],
  span : @syntax.Span,
) -> (String, Bool) raise SchemaError {
  if self.is_integer() {
    match self.to_exact_bigint() {
      Ok(bi) => return (bi.to_string(), true)
      Err(msg) => raise_schema_err(path, InvalidArg, msg, span~)
    }
  }
  let unsigned_raw = if self.negative && self.raw.has_prefix("-") {
    let chars = self.raw.to_array()
    let sb = StringBuilder()
    for i in 1..<chars.length() {
      sb.write_char(chars[i])
    }
    sb.to_string()
  } else {
    self.raw
  }
  match @eval.parse_decimal_literal(unsigned_raw) {
    Ok(d) => {
      let signed = if self.negative { d.neg() } else { d }
      (signed.format_cue(), false)
    }
    Err(msg) => {
      raise_schema_err(
        path,
        InvalidArg,
        "decimal number `\{self.raw}` cannot be represented as exact decimal: \{msg}",
        span~,
      )
      ("0.0", false)
    }
  }
}

///|
priv struct JsonSchemaParser {
  chars : Array[Char]
  mut idx : Int32
  mut offset : Int32
  mut line : Int32
  mut col : Int32
  budget : @eval.EvalBudget
  mut nodes : Int32
  mut scan_ticks : Int32
  max_abs_exp : Int32
  exp_err_kind : @eval.CueErrorKind
}

///|
fn JsonSchemaParser::new(
  source : String,
  budget : @eval.EvalBudget,
  max_abs_exp~ : Int32 = JSON_SCHEMA_MAX_ABS_EXP,
  exp_err_kind~ : @eval.CueErrorKind = InvalidArg,
) -> JsonSchemaParser {
  {
    chars: source.to_array(),
    idx: 0,
    offset: 0,
    line: 1,
    col: 1,
    budget,
    nodes: 0,
    scan_ticks: 0,
    max_abs_exp,
    exp_err_kind,
  }
}

///|
fn JsonSchemaParser::pos(self : JsonSchemaParser) -> @syntax.Position {
  { offset: self.offset, line: self.line, column: self.col, }
}

///|
fn JsonSchemaParser::peek(self : JsonSchemaParser) -> Char? {
  if self.idx < self.chars.length() {
    Some(self.chars[self.idx])
  } else {
    None
  }
}

///|
fn JsonSchemaParser::advance(self : JsonSchemaParser) -> Char? {
  if self.idx >= self.chars.length() {
    return None
  }
  let ch = self.chars[self.idx]
  self.idx += 1
  self.offset += utf8_char_byte_len(ch)
  if ch == '\n' {
    self.line += 1
    self.col = 1
  } else {
    self.col += 1
  }
  Some(ch)
}

///|
fn JsonSchemaParser::fail(
  self : JsonSchemaParser,
  path : Array[String],
  kind : @eval.CueErrorKind,
  start : @syntax.Position,
  message : String,
) -> Unit raise SchemaError {
  let sp : @syntax.Span = { start, end: self.pos(), }
  raise SchemaError(js_error_at(path, kind, message, span=sp))
}

///|
fn JsonSchemaParser::consume_step(
  self : JsonSchemaParser,
) -> Unit raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn JsonSchemaParser::tick_scan_chars(
  self : JsonSchemaParser,
  count : Int32,
) -> Unit raise SchemaError {
  if count <= 0 {
    return
  }
  self.scan_ticks += count
  while self.scan_ticks >= JSON_SCAN_STEP_STRIDE {
    self.scan_ticks -= JSON_SCAN_STEP_STRIDE
    self.consume_step()
  }
}

///|
fn JsonSchemaParser::tick_scan(
  self : JsonSchemaParser,
) -> Unit raise SchemaError {
  self.tick_scan_chars(1)
}

///|
fn JsonSchemaParser::count_node(
  self : JsonSchemaParser,
) -> Unit raise SchemaError {
  self.consume_step()
  let next = self.nodes + 1
  let max_nodes = self.budget.limits().max_ast_nodes
  if next > max_nodes {
    let msg = @eval.LimitError::AstNodesExceeded(next, max_nodes).message()
    raise SchemaError(@eval.CueError::new(ResourceLimit, msg))
  }
  self.nodes = next
}

///|
fn JsonSchemaParser::skip_ws(self : JsonSchemaParser) -> Unit raise SchemaError {
  while self.peek() is Some(ch) {
    if ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r' {
      let _ = self.advance()
      self.tick_scan()
    } else {
      break
    }
  }
}

///|
fn JsonSchemaParser::parse_u4(
  self : JsonSchemaParser,
  path : Array[String],
  esc_start : @syntax.Position,
) -> Int32 raise SchemaError {
  let mut val = 0
  for _ in 0..<4 {
    match self.advance() {
      Some(ch) =>
        match json_hex_val(ch) {
          Some(d) => val = (val << 4) | d
          None =>
            self.fail(
              path,
              SyntaxError,
              esc_start,
              "invalid hex digit in JSON \\u escape",
            )
        }
      None =>
        self.fail(path, SyntaxError, esc_start, "incomplete JSON \\u escape")
    }
  }
  val
}

///|
fn JsonSchemaParser::parse_string_raw(
  self : JsonSchemaParser,
  path : Array[String],
) -> (String, @syntax.Span) raise SchemaError {
  let start = self.pos()
  match self.advance() {
    Some('"') => ()
    _ =>
      self.fail(
        path,
        SyntaxError,
        start,
        "expected JSON string starting with '\"'",
      )
  }
  let buf = StringBuilder()
  while true {
    let prev_idx = self.idx
    let ch_pos = self.pos()
    match self.advance() {
      None => self.fail(path, SyntaxError, start, "unterminated JSON string")
      Some('"') => {
        self.tick_scan_chars(self.idx - prev_idx)
        return (buf.to_string(), { start, end: self.pos(), })
      }
      Some('\\') =>
        match self.advance() {
          None =>
            self.fail(
              path,
              SyntaxError,
              ch_pos,
              "unterminated JSON escape sequence",
            )
          Some('"') => buf.write_char('"')
          Some('\\') => buf.write_char('\\')
          Some('/') => buf.write_char('/')
          Some('b') => buf.write_char('\u{08}')
          Some('f') => buf.write_char('\u{0c}')
          Some('n') => buf.write_char('\n')
          Some('r') => buf.write_char('\r')
          Some('t') => buf.write_char('\t')
          Some('u') => {
            let u1 = self.parse_u4(path, ch_pos)
            if u1 >= 0xD800 && u1 <= 0xDBFF {
              let low_pos = self.pos()
              if self.advance() != Some('\\') || self.advance() != Some('u') {
                self.fail(
                  path,
                  SyntaxError,
                  ch_pos,
                  "unpaired high UTF-16 surrogate in JSON string",
                )
              }
              let u2 = self.parse_u4(path, low_pos)
              if u2 < 0xDC00 || u2 > 0xDFFF {
                self.fail(
                  path,
                  SyntaxError,
                  ch_pos,
                  "invalid low UTF-16 surrogate in JSON string",
                )
              }
              let cp = 0x10000 + ((u1 - 0xD800) << 10) + (u2 - 0xDC00)
              match cp.to_char() {
                Some(c) => buf.write_char(c)
                None =>
                  self.fail(
                    path,
                    SyntaxError,
                    ch_pos,
                    "invalid Unicode scalar value",
                  )
              }
            } else if u1 >= 0xDC00 && u1 <= 0xDFFF {
              self.fail(
                path,
                SyntaxError,
                ch_pos,
                "unpaired low UTF-16 surrogate in JSON string",
              )
            } else {
              match u1.to_char() {
                Some(c) => buf.write_char(c)
                None =>
                  self.fail(
                    path,
                    SyntaxError,
                    ch_pos,
                    "invalid Unicode scalar value",
                  )
              }
            }
          }
          Some(other) =>
            self.fail(
              path,
              SyntaxError,
              ch_pos,
              "invalid JSON escape sequence '\\\{other}'",
            )
        }
      Some(ch) =>
        if ch.to_int() < 0x20 {
          self.fail(
            path,
            SyntaxError,
            ch_pos,
            "unescaped control character in JSON string",
          )
        } else {
          buf.write_char(ch)
        }
    }
    self.tick_scan_chars(self.idx - prev_idx)
  }
  ("", { start, end: self.pos(), })
}

///|
fn JsonSchemaParser::parse_number(
  self : JsonSchemaParser,
  path : Array[String],
) -> JsonNode raise SchemaError {
  let start = self.pos()
  let raw_buf = StringBuilder()
  let digits_buf = StringBuilder()
  let negative = if self.peek() == Some('-') {
    let _ = self.advance()
    raw_buf.write_char('-')
    true
  } else {
    false
  }
  match self.peek() {
    Some('0') => {
      let _ = self.advance()
      raw_buf.write_char('0')
      digits_buf.write_char('0')
      if self.peek() is Some(next) && is_json_digit(next) {
        self.fail(
          path,
          SyntaxError,
          start,
          "leading zeros are not allowed in JSON numbers",
        )
      }
    }
    Some(ch) if ch >= '1' && ch <= '9' =>
      while self.peek() is Some(d) && is_json_digit(d) {
        let _ = self.advance()
        self.tick_scan()
        raw_buf.write_char(d)
        digits_buf.write_char(d)
      }
    _ => self.fail(path, SyntaxError, start, "invalid JSON number")
  }
  let mut frac_digits = 0
  if self.peek() == Some('.') {
    let _ = self.advance()
    raw_buf.write_char('.')
    while self.peek() is Some(d) && is_json_digit(d) {
      let _ = self.advance()
      self.tick_scan()
      raw_buf.write_char(d)
      digits_buf.write_char(d)
      frac_digits += 1
    }
    if frac_digits == 0 {
      self.fail(
        path,
        SyntaxError,
        start,
        "JSON number cannot end with trailing decimal point",
      )
    }
  }
  let mut raw_exp = 0
  if self.peek() == Some('e') || self.peek() == Some('E') {
    let exp_ch = self.advance().unwrap()
    raw_buf.write_char(exp_ch)
    let mut exp_neg = false
    if self.peek() == Some('+') {
      raw_buf.write_char(self.advance().unwrap())
    } else if self.peek() == Some('-') {
      raw_buf.write_char(self.advance().unwrap())
      exp_neg = true
    }
    let mut exp_digits = 0
    let mut exp_abs = 0
    let mut exp_exceeded = false
    while self.peek() is Some(d) && is_json_digit(d) {
      let _ = self.advance()
      self.tick_scan()
      raw_buf.write_char(d)
      exp_digits += 1
      if !exp_exceeded {
        exp_abs = exp_abs * 10 + (d.to_int() - '0'.to_int())
        if exp_abs > self.max_abs_exp {
          exp_exceeded = true
        }
      }
    }
    if exp_digits == 0 {
      self.fail(
        path,
        SyntaxError,
        start,
        "missing exponent digits in JSON number",
      )
    }
    if exp_exceeded {
      self.fail(
        path,
        self.exp_err_kind,
        start,
        "JSON number exponent exceeds maximum supported magnitude (\{self.max_abs_exp})",
      )
    }
    raw_exp = if exp_neg { -exp_abs } else { exp_abs }
  }
  let span : @syntax.Span = { start, end: self.pos(), }
  let dchars = digits_buf.to_string().to_array()
  let mut dstart = 0
  while dstart < dchars.length() && dchars[dstart] == '0' {
    self.tick_scan()
    dstart += 1
  }
  let (sig_digits, exp10) = if dstart >= dchars.length() {
    ("", 0)
  } else {
    let mut dend = dchars.length()
    while dend > dstart && dchars[dend - 1] == '0' {
      self.tick_scan()
      dend -= 1
    }
    let trailing = dchars.length() - dend
    let sig_sb = StringBuilder()
    for i in dstart..<dend {
      self.tick_scan()
      sig_sb.write_char(dchars[i])
    }
    (sig_sb.to_string(), raw_exp - frac_digits + trailing)
  }
  self.count_node()
  JNumber({ raw: raw_buf.to_string(), negative, sig_digits, exp10, }, span)
}

///|
fn JsonSchemaParser::expect_keyword(
  self : JsonSchemaParser,
  path : Array[String],
  kw : String,
) -> @syntax.Span raise SchemaError {
  let start = self.pos()
  for expected in kw {
    match self.advance() {
      Some(ch) if ch == expected => ()
      _ =>
        self.fail(
          path,
          SyntaxError,
          start,
          "invalid JSON literal, expected '\{kw}'",
        )
    }
  }
  { start, end: self.pos(), }
}

///|
fn JsonSchemaParser::parse_value(
  self : JsonSchemaParser,
  path : Array[String],
) -> JsonNode raise SchemaError {
  self.skip_ws()
  let start = self.pos()
  match self.peek() {
    None => {
      self.fail(path, SyntaxError, start, "unexpected end of JSON input")
      JNull({ start, end: start, })
    }
    Some('{') => self.parse_object(path)
    Some('[') => self.parse_array(path)
    Some('"') => {
      let (text, span) = self.parse_string_raw(path)
      self.count_node()
      JString(text, span)
    }
    Some('t') => {
      let span = self.expect_keyword(path, "true")
      self.count_node()
      JBool(true, span)
    }
    Some('f') => {
      let span = self.expect_keyword(path, "false")
      self.count_node()
      JBool(false, span)
    }
    Some('n') => {
      let span = self.expect_keyword(path, "null")
      self.count_node()
      JNull(span)
    }
    Some(ch) if ch == '-' || is_json_digit(ch) => self.parse_number(path)
    Some(ch) => {
      self.fail(
        path,
        SyntaxError,
        start,
        "unexpected character '\{ch}' in strict JSON",
      )
      JNull({ start, end: start, })
    }
  }
}

///|
fn JsonSchemaParser::parse_object(
  self : JsonSchemaParser,
  path : Array[String],
) -> JsonNode raise SchemaError {
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  let start = self.pos()
  let _ = self.advance() // '{'
  self.count_node()
  self.skip_ws()
  let entries : Array[(String, JsonNode)] = []
  let index : Map[String, JsonNode] = Map([])
  if self.peek() == Some('}') {
    let _ = self.advance()
    return JObject(entries, index, { start, end: self.pos(), })
  }
  while true {
    self.skip_ws()
    let key_start = self.pos()
    if self.peek() != Some('"') {
      self.fail(
        path,
        SyntaxError,
        key_start,
        "JSON object key must be a double-quoted string",
      )
    }
    let (key, key_span) = self.parse_string_raw(path)
    let key_path = push_path(path, key)
    if index.contains(key) {
      raise SchemaError(
        js_error_at(
          key_path,
          SyntaxError,
          "duplicate JSON object key \"\{key}\"",
          span=key_span,
        ),
      )
    }
    self.skip_ws()
    let colon_pos = self.pos()
    if self.peek() != Some(':') {
      self.fail(
        key_path,
        SyntaxError,
        colon_pos,
        "expected ':' after JSON object key",
      )
    }
    let _ = self.advance()
    let val = self.parse_value(key_path)
    entries.push((key, val))
    index[key] = val
    self.skip_ws()
    match self.peek() {
      Some(',') => {
        let comma_pos = self.pos()
        let _ = self.advance()
        self.skip_ws()
        if self.peek() == Some('}') {
          self.fail(
            path,
            SyntaxError,
            comma_pos,
            "trailing comma is not allowed in strict JSON",
          )
        }
      }
      Some('}') => {
        let _ = self.advance()
        break
      }
      _ =>
        self.fail(
          path,
          SyntaxError,
          self.pos(),
          "expected ',' or '}' in JSON object",
        )
    }
  }
  JObject(entries, index, { start, end: self.pos(), })
}

///|
fn JsonSchemaParser::parse_array(
  self : JsonSchemaParser,
  path : Array[String],
) -> JsonNode raise SchemaError {
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  let start = self.pos()
  let _ = self.advance() // '['
  self.count_node()
  self.skip_ws()
  let elems : Array[JsonNode] = []
  if self.peek() == Some(']') {
    let _ = self.advance()
    return JArray(elems, { start, end: self.pos(), })
  }
  while true {
    let elem_path = push_path(path, elems.length().to_string())
    let val = self.parse_value(elem_path)
    elems.push(val)
    self.skip_ws()
    match self.peek() {
      Some(',') => {
        let comma_pos = self.pos()
        let _ = self.advance()
        self.skip_ws()
        if self.peek() == Some(']') {
          self.fail(
            path,
            SyntaxError,
            comma_pos,
            "trailing comma is not allowed in strict JSON",
          )
        }
      }
      Some(']') => {
        let _ = self.advance()
        break
      }
      _ =>
        self.fail(
          path,
          SyntaxError,
          self.pos(),
          "expected ',' or ']' in JSON array",
        )
    }
  }
  JArray(elems, { start, end: self.pos(), })
}

///|
fn parse_strict_json_node_with_options(
  source : String,
  budget : @eval.EvalBudget,
  max_abs_exp~ : Int32 = JSON_SCHEMA_MAX_ABS_EXP,
  exp_err_kind~ : @eval.CueErrorKind = InvalidArg,
  check_bytes~ : Bool = true,
) -> JsonNode raise SchemaError {
  if check_bytes {
    let byte_len = utf8_string_byte_len(source)
    match budget.check_source_bytes(byte_len) {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
  }
  let parser = JsonSchemaParser::new(
    source,
    budget,
    max_abs_exp~,
    exp_err_kind~,
  )
  let root = parser.parse_value([])
  parser.skip_ws()
  if parser.peek() is Some(ch) {
    let pos = parser.pos()
    let _ = parser.advance()
    parser.fail(
      [],
      SyntaxError,
      pos,
      "unexpected trailing character '\{ch}' after JSON value",
    )
  }
  root
}

///|
fn parse_strict_json_schema(
  source : String,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  parse_strict_json_node_with_options(source, budget)
}

///|
fn parse_strict_json_schema_no_byte_check(
  source : String,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  parse_strict_json_node_with_options(source, budget, check_bytes=false)
}

///|
fn is_cue_ident_start_ch(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_' || ch == '$'
}

///|
fn is_cue_ident_cont_ch(ch : Char) -> Bool {
  is_cue_ident_start_ch(ch) || (ch >= '0' && ch <= '9')
}

///|
fn is_valid_cue_def_name(name : String) -> Bool {
  let chars = name.to_array()
  let len = chars.length()
  let start_idx = if len >= 3 && chars[0] == '_' && chars[1] == '#' {
    2
  } else if len >= 2 && chars[0] == '#' {
    1
  } else {
    return false
  }
  if !is_cue_ident_start_ch(chars[start_idx]) {
    return false
  }
  for i in (start_idx + 1)..<len {
    if !is_cue_ident_cont_ch(chars[i]) {
      return false
    }
  }
  true
}

///|
const MAX_METASCHEMA_CHAIN_DEPTH : Int32 = 16

///|
fn match_standard_dialect_uri(
  canonical_uri : String,
) -> (JsonSchemaDialect, Draft2020VocabSet)? {
  match canonical_uri {
    "http://json-schema.org/draft-07/schema"
    | "https://json-schema.org/draft-07/schema" =>
      Some((Draft07, default_draft07_vocab_set()))
    "https://json-schema.org/draft/2020-12/schema"
    | "http://json-schema.org/draft/2020-12/schema" =>
      Some((Draft2020_12, default_draft2020_vocab_set()))
    _ => None
  }
}

///|
fn normalize_schema_dialect_uri(
  raw_uri : String,
  base_uri : ParsedUri?,
  path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
) -> (String, ParsedUri) raise SchemaError {
  if raw_uri.is_empty() {
    raise_schema_err(path, InvalidArg, "`$schema` URI must not be empty", span~)
  }
  let parsed = parse_uri_ref(raw_uri, path, span, budget)
  match parsed.fragment {
    Some(f) if !f.is_empty() =>
      raise_schema_err(
        path,
        InvalidArg,
        "`$schema` URI `\{raw_uri}` must not contain a non-empty fragment",
        span~,
      )
    _ => ()
  }
  let resolved : ParsedUri = match parsed.scheme {
    Some(_) => {
      let norm_path = remove_dot_segments(parsed.path, budget)
      { ..parsed, path: norm_path, fragment: None, }
    }
    None =>
      match base_uri {
        Some(base) if base.scheme is Some(_) => {
          let r = resolve_uri_reference(base, raw_uri, path, span, budget)
          { ..r, fragment: None, }
        }
        _ => {
          raise_schema_err(
            path,
            InvalidArg,
            "`$schema` URI `\{raw_uri}` must be an absolute URI with a scheme",
            span~,
          )
          parsed
        }
      }
  }
  (recompose_uri_without_fragment(resolved), resolved)
}

///|
fn parse_metaschema_vocabulary(
  vocab_node : JsonNode,
  vocab_path : Array[String],
  budget : @eval.EvalBudget,
) -> Draft2020VocabSet raise SchemaError {
  let vocab_entries = match vocab_node {
    JObject(entries, _, _) => entries
    _ => {
      raise_schema_err(
        vocab_path,
        InvalidArg,
        "`$vocabulary` must be a JSON object",
        span=vocab_node.span(),
      )
      []
    }
  }
  let mut has_core = false
  let mut applicator = false
  let mut unevaluated = false
  let mut validation = false
  let mut meta_data = false
  let mut format_annotation = false
  let mut format_assertion = false
  let mut content = false
  for ve in vocab_entries {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let (vocab_uri, vocab_req) = ve
    let vpath = push_path(vocab_path, vocab_uri)
    let parsed_vocab = parse_uri_ref(
      vocab_uri,
      vpath,
      vocab_node.span(),
      budget,
    )
    if parsed_vocab.scheme is None {
      raise_schema_err(
        vpath,
        InvalidArg,
        "`$vocabulary` key `\{vocab_uri}` must be a valid URI with a scheme",
        span=vocab_node.span(),
      )
    }
    let required = match vocab_req {
      JBool(b, _) => b
      _ => {
        raise_schema_err(
          vpath,
          InvalidArg,
          "`$vocabulary` entry `\{vocab_uri}` value must be a boolean",
          span=vocab_req.span(),
        )
        false
      }
    }
    match vocab_uri {
      "https://json-schema.org/draft/2020-12/vocab/core" => {
        if !required {
          raise_schema_err(
            vpath,
            InvalidArg,
            "`$vocabulary` entry `\{vocab_uri}` must be `true`",
            span=vocab_req.span(),
          )
        }
        has_core = true
      }
      "https://json-schema.org/draft/2020-12/vocab/applicator" =>
        applicator = true
      "https://json-schema.org/draft/2020-12/vocab/unevaluated" =>
        unevaluated = true
      "https://json-schema.org/draft/2020-12/vocab/validation" =>
        validation = true
      "https://json-schema.org/draft/2020-12/vocab/meta-data" =>
        meta_data = true
      "https://json-schema.org/draft/2020-12/vocab/format-annotation" =>
        format_annotation = true
      "https://json-schema.org/draft/2020-12/vocab/format-assertion" =>
        format_assertion = true
      "https://json-schema.org/draft/2020-12/vocab/content" => content = true
      _ =>
        if required {
          raise_schema_err(
            vpath,
            InvalidArg,
            "unsupported required vocabulary `\{vocab_uri}`",
            span=vocab_req.span(),
          )
        }
    }
  }
  if !has_core {
    raise_schema_err(
      vocab_path,
      InvalidArg,
      "`$vocabulary` must declare `https://json-schema.org/draft/2020-12/vocab/core: true`",
      span=vocab_node.span(),
    )
  }
  {
    is_custom: true,
    core: true,
    applicator,
    unevaluated,
    validation,
    meta_data,
    format_annotation,
    format_assertion,
    content,
  }
}

///|
fn resolve_dialect_and_vocab_in(
  store : SchemaResourceStore,
  uri : String,
  path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
  seen_stack : Array[String],
  base_uri~ : ParsedUri? = None,
) -> (JsonSchemaDialect, Draft2020VocabSet) raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  let (canonical_uri, parsed_canonical) = normalize_schema_dialect_uri(
    uri, base_uri, path, span, budget,
  )
  match match_standard_dialect_uri(canonical_uri) {
    Some(pair) => return pair
    None => ()
  }
  if seen_stack.contains(canonical_uri) {
    raise_schema_err(
      path,
      CycleError,
      "cyclic `$schema` meta-schema reference `\{canonical_uri}`",
      span~,
    )
  }
  if seen_stack.length() >= MAX_METASCHEMA_CHAIN_DEPTH {
    raise_schema_err(
      path,
      InvalidArg,
      "`$schema` meta-schema resolution exceeded maximum chain depth (\{MAX_METASCHEMA_CHAIN_DEPTH})",
      span~,
    )
  }
  match store.metaschema_cache.get(canonical_uri) {
    Some(cached) => return cached
    None => ()
  }
  let (meta_src, is_builtin) = match store.external_sources.get(canonical_uri) {
    Some(s) => (s, false)
    None =>
      match lookup_builtin_metaschema(canonical_uri) {
        Some(s) => (s, true)
        None => {
          raise_schema_err(
            path,
            InvalidArg,
            "unsupported or unknown $schema dialect `\{uri}` (supported: Draft-07 and Draft 2020-12)",
            span~,
          )
          ("", false)
        }
      }
  }
  if !is_builtin {
    store.charge_external_once(canonical_uri, meta_src, budget)
  }
  let meta_node = parse_strict_json_schema_no_byte_check(meta_src, budget)
  let meta_idx = match meta_node {
    JObject(_, idx, _) => idx
    _ => {
      raise_schema_err(
        path,
        InvalidArg,
        "meta-schema `\{canonical_uri}` must be a JSON object",
        span=meta_node.span(),
      )
      Map([])
    }
  }
  let next_seen = seen_stack.copy()
  next_seen.push(canonical_uri)
  let parent_pair_opt : (JsonSchemaDialect, Draft2020VocabSet)? = match
    meta_idx.get("$schema") {
    Some(JString(parent_uri, psp)) =>
      Some(
        resolve_dialect_and_vocab_in(
          store,
          parent_uri,
          push_path(path, "$schema"),
          psp,
          budget,
          next_seen,
          base_uri=Some(parsed_canonical),
        ),
      )
    Some(other) => {
      raise_schema_err(
        push_path(path, "$schema"),
        InvalidArg,
        "`$schema` must be a string",
        span=other.span(),
      )
      None
    }
    None => None
  }
  let result : (JsonSchemaDialect, Draft2020VocabSet) = match
    meta_idx.get("$vocabulary") {
    Some(vocab_node) => {
      match parent_pair_opt {
        Some((Draft07, _)) =>
          raise_schema_err(
            push_path(path, "$vocabulary"),
            InvalidArg,
            "`$vocabulary` is a Draft 2020-12 keyword and is not supported in Draft-07",
            span=vocab_node.span(),
          )
        _ => ()
      }
      let vocab = parse_metaschema_vocabulary(
        vocab_node,
        push_path(path, "$vocabulary"),
        budget,
      )
      (Draft2020_12, vocab)
    }
    None =>
      match parent_pair_opt {
        Some((Draft07, _)) =>
          (Draft07, { ..default_draft07_vocab_set(), is_custom: true, })
        Some((Draft2020_12, parent_vocab)) =>
          (Draft2020_12, { ..parent_vocab, is_custom: true, })
        None => {
          raise_schema_err(
            path,
            InvalidArg,
            "custom meta-schema `\{canonical_uri}` must declare `$schema` or `$vocabulary`",
            span=meta_node.span(),
          )
          (Draft2020_12, default_draft2020_vocab_set())
        }
      }
  }
  store.metaschema_cache[canonical_uri] = result
  result
}

///|
fn resolve_root_dialect_and_vocab_in(
  store : SchemaResourceStore,
  root : JsonNode,
  budget : @eval.EvalBudget,
) -> (JsonSchemaDialect, Draft2020VocabSet) raise SchemaError {
  match root {
    JBool(_, _) => (Draft2020_12, default_draft2020_vocab_set())
    JObject(_, index, _) =>
      match index.get("$schema") {
        None => (Draft2020_12, default_draft2020_vocab_set())
        Some(JString(uri, sp)) =>
          resolve_dialect_and_vocab_in(store, uri, ["$schema"], sp, budget, [])
        Some(other) => {
          raise_schema_err(
            ["$schema"],
            InvalidArg,
            "`$schema` must be a string",
            span=other.span(),
          )
          (Draft2020_12, default_draft2020_vocab_set())
        }
      }
    _ => {
      raise_schema_err(
        [],
        InvalidArg,
        "JSON Schema root must be a JSON object or boolean",
        span=root.span(),
      )
      (Draft2020_12, default_draft2020_vocab_set())
    }
  }
}

///|
fn hex_digit_lower(n : Int32) -> Char {
  if n < 10 {
    (n + '0'.to_int()).to_char().unwrap()
  } else {
    (n - 10 + 'a'.to_int()).to_char().unwrap()
  }
}

///|
fn lower_ecma_control_escape(
  chars : Array[Char],
  idx : Int32,
  pat : String,
  path : Array[String],
  span : @syntax.Span?,
) -> (String, Int32) raise SchemaError {
  if idx + 2 >= chars.length() {
    raise_schema_err(
      path,
      InvalidArg,
      "incomplete control escape `\\c` in regex `\{pat}`",
      span?,
    )
  }
  let ch = chars[idx + 2]
  if !((ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z')) {
    raise_schema_err(
      path,
      InvalidArg,
      "invalid ECMA-262 control escape `\\c\{ch}` in regex `\{pat}` (expected ASCII letter A-Z or a-z)",
      span?,
    )
  }
  let code = ch.to_int() % 32
  let hi = hex_digit_lower(code / 16)
  let lo = hex_digit_lower(code % 16)
  ("\\x\{hi}\{lo}", idx + 3)
}

///|
fn ecma_general_category_to_re2(name : String) -> String? {
  match name {
    "C" | "Other" => Some("C")
    "Cc" | "Control" | "cntrl" => Some("Cc")
    "Cf" | "Format" => Some("Cf")
    "Cn" | "Unassigned" => Some("Cn")
    "Co" | "Private_Use" => Some("Co")
    "Cs" | "Surrogate" => Some("Cs")
    "L" | "Letter" => Some("L")
    "Ll" | "Lowercase_Letter" => Some("Ll")
    "Lm" | "Modifier_Letter" => Some("Lm")
    "Lo" | "Other_Letter" => Some("Lo")
    "Lt" | "Titlecase_Letter" => Some("Lt")
    "Lu" | "Uppercase_Letter" => Some("Lu")
    "LC" | "Cased_Letter" => Some("LC")
    "M" | "Mark" | "Combining_Mark" => Some("M")
    "Mc" | "Spacing_Mark" => Some("Mc")
    "Me" | "Enclosing_Mark" => Some("Me")
    "Mn" | "Nonspacing_Mark" => Some("Mn")
    "N" | "Number" => Some("N")
    "Nd" | "Decimal_Number" | "digit" => Some("Nd")
    "Nl" | "Letter_Number" => Some("Nl")
    "No" | "Other_Number" => Some("No")
    "P" | "Punctuation" | "punct" => Some("P")
    "Pc" | "Connector_Punctuation" => Some("Pc")
    "Pd" | "Dash_Punctuation" => Some("Pd")
    "Pe" | "Close_Punctuation" => Some("Pe")
    "Pf" | "Final_Punctuation" => Some("Pf")
    "Pi" | "Initial_Punctuation" => Some("Pi")
    "Po" | "Other_Punctuation" => Some("Po")
    "Ps" | "Open_Punctuation" => Some("Ps")
    "S" | "Symbol" => Some("S")
    "Sc" | "Currency_Symbol" => Some("Sc")
    "Sk" | "Modifier_Symbol" => Some("Sk")
    "Sm" | "Math_Symbol" => Some("Sm")
    "So" | "Other_Symbol" => Some("So")
    "Z" | "Separator" => Some("Z")
    "Zl" | "Line_Separator" => Some("Zl")
    "Zp" | "Paragraph_Separator" => Some("Zp")
    "Zs" | "Space_Separator" => Some("Zs")
    _ => None
  }
}

///|
fn ecma_script_to_re2(name : String) -> String? {
  match name {
    "Adlam" | "Adlm" => Some("Adlam")
    "Ahom" => Some("Ahom")
    "Anatolian_Hieroglyphs" | "Hluw" => Some("Anatolian_Hieroglyphs")
    "Arabic" | "Arab" => Some("Arabic")
    "Armenian" | "Armn" => Some("Armenian")
    "Avestan" | "Avst" => Some("Avestan")
    "Balinese" | "Bali" => Some("Balinese")
    "Bamum" | "Bamu" => Some("Bamum")
    "Bassa_Vah" | "Bass" => Some("Bassa_Vah")
    "Batak" | "Batk" => Some("Batak")
    "Bengali" | "Beng" => Some("Bengali")
    "Bhaiksuki" | "Bhks" => Some("Bhaiksuki")
    "Bopomofo" | "Bopo" => Some("Bopomofo")
    "Brahmi" | "Brah" => Some("Brahmi")
    "Braille" | "Brai" => Some("Braille")
    "Buginese" | "Bugi" => Some("Buginese")
    "Buhid" | "Buhd" => Some("Buhid")
    "Canadian_Aboriginal" | "Cans" => Some("Canadian_Aboriginal")
    "Carian" | "Cari" => Some("Carian")
    "Caucasian_Albanian" | "Aghb" => Some("Caucasian_Albanian")
    "Chakma" | "Cakm" => Some("Chakma")
    "Cham" => Some("Cham")
    "Cherokee" | "Cher" => Some("Cherokee")
    "Chorasmian" | "Chrs" => Some("Chorasmian")
    "Common" | "Zyyy" => Some("Common")
    "Coptic" | "Copt" | "Qaac" => Some("Coptic")
    "Cuneiform" | "Xsux" => Some("Cuneiform")
    "Cypriot" | "Cprt" => Some("Cypriot")
    "Cypro_Minoan" | "Cpmn" => Some("Cypro_Minoan")
    "Cyrillic" | "Cyrl" => Some("Cyrillic")
    "Deseret" | "Dsrt" => Some("Deseret")
    "Devanagari" | "Deva" => Some("Devanagari")
    "Dives_Akuru" | "Diak" => Some("Dives_Akuru")
    "Dogra" | "Dogr" => Some("Dogra")
    "Duployan" | "Dupl" => Some("Duployan")
    "Egyptian_Hieroglyphs" | "Egyp" => Some("Egyptian_Hieroglyphs")
    "Elbasan" | "Elba" => Some("Elbasan")
    "Elymaic" | "Elym" => Some("Elymaic")
    "Ethiopic" | "Ethi" => Some("Ethiopic")
    "Garay" | "Gara" => Some("Garay")
    "Georgian" | "Geor" => Some("Georgian")
    "Glagolitic" | "Glag" => Some("Glagolitic")
    "Gothic" | "Goth" => Some("Gothic")
    "Grantha" | "Gran" => Some("Grantha")
    "Greek" | "Grek" => Some("Greek")
    "Gujarati" | "Gujr" => Some("Gujarati")
    "Gunjala_Gondi" | "Gong" => Some("Gunjala_Gondi")
    "Gurmukhi" | "Guru" => Some("Gurmukhi")
    "Gurung_Khema" | "Gukh" => Some("Gurung_Khema")
    "Han" | "Hani" => Some("Han")
    "Hangul" | "Hang" => Some("Hangul")
    "Hanifi_Rohingya" | "Rohg" => Some("Hanifi_Rohingya")
    "Hanunoo" | "Hano" => Some("Hanunoo")
    "Hatran" | "Hatr" => Some("Hatran")
    "Hebrew" | "Hebr" => Some("Hebrew")
    "Hiragana" | "Hira" => Some("Hiragana")
    "Imperial_Aramaic" | "Armi" => Some("Imperial_Aramaic")
    "Inherited" | "Qaai" | "Zinh" => Some("Inherited")
    "Inscriptional_Pahlavi" | "Phli" => Some("Inscriptional_Pahlavi")
    "Inscriptional_Parthian" | "Prti" => Some("Inscriptional_Parthian")
    "Javanese" | "Java" => Some("Javanese")
    "Kaithi" | "Kthi" => Some("Kaithi")
    "Kannada" | "Knda" => Some("Kannada")
    "Katakana" | "Kana" => Some("Katakana")
    "Kawi" => Some("Kawi")
    "Kayah_Li" | "Kali" => Some("Kayah_Li")
    "Kharoshthi" | "Khar" => Some("Kharoshthi")
    "Khitan_Small_Script" | "Kits" => Some("Khitan_Small_Script")
    "Khmer" | "Khmr" => Some("Khmer")
    "Khojki" | "Khoj" => Some("Khojki")
    "Khudawadi" | "Sind" => Some("Khudawadi")
    "Kirat_Rai" | "Krai" => Some("Kirat_Rai")
    "Lao" | "Laoo" => Some("Lao")
    "Latin" | "Latn" => Some("Latin")
    "Lepcha" | "Lepc" => Some("Lepcha")
    "Limbu" | "Limb" => Some("Limbu")
    "Linear_A" | "Lina" => Some("Linear_A")
    "Linear_B" | "Linb" => Some("Linear_B")
    "Lisu" => Some("Lisu")
    "Lycian" | "Lyci" => Some("Lycian")
    "Lydian" | "Lydi" => Some("Lydian")
    "Mahajani" | "Mahj" => Some("Mahajani")
    "Makasar" | "Maka" => Some("Makasar")
    "Malayalam" | "Mlym" => Some("Malayalam")
    "Mandaic" | "Mand" => Some("Mandaic")
    "Manichaean" | "Mani" => Some("Manichaean")
    "Marchen" | "Marc" => Some("Marchen")
    "Masaram_Gondi" | "Gonm" => Some("Masaram_Gondi")
    "Medefaidrin" | "Medf" => Some("Medefaidrin")
    "Meetei_Mayek" | "Mtei" => Some("Meetei_Mayek")
    "Mende_Kikakui" | "Mend" => Some("Mende_Kikakui")
    "Meroitic_Cursive" | "Merc" => Some("Meroitic_Cursive")
    "Meroitic_Hieroglyphs" | "Mero" => Some("Meroitic_Hieroglyphs")
    "Miao" | "Plrd" => Some("Miao")
    "Modi" => Some("Modi")
    "Mongolian" | "Mong" => Some("Mongolian")
    "Mro" | "Mroo" => Some("Mro")
    "Multani" | "Mult" => Some("Multani")
    "Myanmar" | "Mymr" => Some("Myanmar")
    "Nabataean" | "Nbat" => Some("Nabataean")
    "Nag_Mundari" | "Nagm" => Some("Nag_Mundari")
    "Nandinagari" | "Nand" => Some("Nandinagari")
    "New_Tai_Lue" | "Talu" => Some("New_Tai_Lue")
    "Newa" => Some("Newa")
    "Nko" | "Nkoo" => Some("Nko")
    "Nushu" | "Nshu" => Some("Nushu")
    "Nyiakeng_Puachue_Hmong" | "Hmnp" => Some("Nyiakeng_Puachue_Hmong")
    "Ogham" | "Ogam" => Some("Ogham")
    "Ol_Chiki" | "Olck" => Some("Ol_Chiki")
    "Ol_Onal" | "Onao" => Some("Ol_Onal")
    "Old_Hungarian" | "Hung" => Some("Old_Hungarian")
    "Old_Italic" | "Ital" => Some("Old_Italic")
    "Old_North_Arabian" | "Narb" => Some("Old_North_Arabian")
    "Old_Permic" | "Perm" => Some("Old_Permic")
    "Old_Persian" | "Xpeo" => Some("Old_Persian")
    "Old_Sogdian" | "Sogo" => Some("Old_Sogdian")
    "Old_South_Arabian" | "Sarb" => Some("Old_South_Arabian")
    "Old_Turkic" | "Orkh" => Some("Old_Turkic")
    "Old_Uyghur" | "Ougr" => Some("Old_Uyghur")
    "Oriya" | "Orya" => Some("Oriya")
    "Osage" | "Osge" => Some("Osage")
    "Osmanya" | "Osma" => Some("Osmanya")
    "Pahawh_Hmong" | "Hmng" => Some("Pahawh_Hmong")
    "Palmyrene" | "Palm" => Some("Palmyrene")
    "Pau_Cin_Hau" | "Pauc" => Some("Pau_Cin_Hau")
    "Phags_Pa" | "Phag" => Some("Phags_Pa")
    "Phoenician" | "Phnx" => Some("Phoenician")
    "Psalter_Pahlavi" | "Phlp" => Some("Psalter_Pahlavi")
    "Rejang" | "Rjng" => Some("Rejang")
    "Runic" | "Runr" => Some("Runic")
    "Samaritan" | "Samr" => Some("Samaritan")
    "Saurashtra" | "Saur" => Some("Saurashtra")
    "Sharada" | "Shrd" => Some("Sharada")
    "Shavian" | "Shaw" => Some("Shavian")
    "Siddham" | "Sidd" => Some("Siddham")
    "SignWriting" | "Sgnw" => Some("SignWriting")
    "Sinhala" | "Sinh" => Some("Sinhala")
    "Sogdian" | "Sogd" => Some("Sogdian")
    "Sora_Sompeng" | "Sora" => Some("Sora_Sompeng")
    "Soyombo" | "Soyo" => Some("Soyombo")
    "Sundanese" | "Sund" => Some("Sundanese")
    "Sunuwar" | "Sunu" => Some("Sunuwar")
    "Syloti_Nagri" | "Sylo" => Some("Syloti_Nagri")
    "Syriac" | "Syrc" => Some("Syriac")
    "Tagalog" | "Tglg" => Some("Tagalog")
    "Tagbanwa" | "Tagb" => Some("Tagbanwa")
    "Tai_Le" | "Tale" => Some("Tai_Le")
    "Tai_Tham" | "Lana" => Some("Tai_Tham")
    "Tai_Viet" | "Tavt" => Some("Tai_Viet")
    "Takri" | "Takr" => Some("Takri")
    "Tamil" | "Taml" => Some("Tamil")
    "Tangsa" | "Tnsa" => Some("Tangsa")
    "Tangut" | "Tang" => Some("Tangut")
    "Telugu" | "Telu" => Some("Telugu")
    "Thaana" | "Thaa" => Some("Thaana")
    "Thai" => Some("Thai")
    "Tibetan" | "Tibt" => Some("Tibetan")
    "Tifinagh" | "Tfng" => Some("Tifinagh")
    "Tirhuta" | "Tirh" => Some("Tirhuta")
    "Todhri" | "Todr" => Some("Todhri")
    "Toto" => Some("Toto")
    "Tulu_Tigalari" | "Tutg" => Some("Tulu_Tigalari")
    "Ugaritic" | "Ugar" => Some("Ugaritic")
    "Unknown" | "Zzzz" => Some("Unknown")
    "Vai" | "Vaii" => Some("Vai")
    "Vithkuqi" | "Vith" => Some("Vithkuqi")
    "Wancho" | "Wcho" => Some("Wancho")
    "Warang_Citi" | "Wara" => Some("Warang_Citi")
    "Yezidi" | "Yezi" => Some("Yezidi")
    "Yi" | "Yiii" => Some("Yi")
    "Zanabazar_Square" | "Zanb" => Some("Zanabazar_Square")
    _ => None
  }
}

///|
fn format_ecma_unicode_property_re2(
  canon : String,
  is_neg : Bool,
  in_class : Bool,
  pat : String,
  path : Array[String],
  span : @syntax.Span?,
) -> String raise SchemaError {
  if canon == "LC" {
    if is_neg && in_class {
      raise_schema_err(
        path,
        InvalidArg,
        "negated compound Unicode property `\\P{LC}` / `\\P{Cased_Letter}` inside character class in regex `\{pat}` is not supported",
        span?,
      )
      ""
    } else if is_neg {
      "[^\\p{Lu}\\p{Ll}\\p{Lt}]"
    } else if in_class {
      "\\p{Lu}\\p{Ll}\\p{Lt}"
    } else {
      "(?:\\p{Lu}|\\p{Ll}|\\p{Lt})"
    }
  } else if canon == "Assigned" {
    if is_neg {
      "\\p{Cn}"
    } else {
      "\\P{Cn}"
    }
  } else if canon == "ASCII" {
    if is_neg && in_class {
      "[:^ascii:]"
    } else if is_neg {
      "[[:^ascii:]]"
    } else if in_class {
      "[:ascii:]"
    } else {
      "[[:ascii:]]"
    }
  } else if is_neg {
    "\\P{\{canon}}"
  } else {
    "\\p{\{canon}}"
  }
}

///|
fn lower_ecma_unicode_property_escape(
  chars : Array[Char],
  idx : Int32,
  is_neg : Bool,
  in_class : Bool,
  pat : String,
  path : Array[String],
  budget : @eval.EvalBudget,
  span : @syntax.Span?,
) -> (String, Int32) raise SchemaError {
  let len = chars.length()
  let esc_ch = if is_neg { 'P' } else { 'p' }
  if idx + 2 >= len || chars[idx + 2] != '{' {
    raise_schema_err(
      path,
      InvalidArg,
      "invalid ECMA-262 Unicode property escape `\\\{esc_ch}` without `{...}` in regex `\{pat}`",
      span?,
    )
  }
  let buf = StringBuilder()
  let mut j = idx + 3
  let mut closed = false
  while j < len {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let ch = chars[j]
    if ch == '}' {
      closed = true
      j += 1
      break
    }
    buf.write_char(ch)
    j += 1
  }
  if !closed {
    raise_schema_err(
      path,
      InvalidArg,
      "unclosed Unicode property escape `\\\{esc_ch}{...` in regex `\{pat}`",
      span?,
    )
  }
  let inner = buf.to_string()
  if inner.is_empty() || inner.has_prefix("^") {
    raise_schema_err(
      path,
      InvalidArg,
      "invalid ECMA-262 Unicode property escape `\\\{esc_ch}{\{inner}}` in regex `\{pat}`",
      span?,
    )
  }
  let inner_chars = inner.to_array()
  let mut eq_idx = -1
  let mut eq_count = 0
  for k in 0..<inner_chars.length() {
    if inner_chars[k] == '=' {
      eq_count += 1
      if eq_idx < 0 {
        eq_idx = k
      }
    }
  }
  if eq_count > 1 {
    raise_schema_err(
      path,
      InvalidArg,
      "invalid ECMA-262 Unicode property escape `\\\{esc_ch}{\{inner}}` in regex `\{pat}`",
      span?,
    )
  }
  let canon = if eq_count == 1 {
    let key_buf = StringBuilder()
    for k in 0..<eq_idx {
      key_buf.write_char(inner_chars[k])
    }
    let val_buf = StringBuilder()
    for k in (eq_idx + 1)..<inner_chars.length() {
      val_buf.write_char(inner_chars[k])
    }
    let key = key_buf.to_string()
    let value = val_buf.to_string()
    match key {
      "General_Category" | "gc" =>
        match ecma_general_category_to_re2(value) {
          Some(c) => c
          None => {
            raise_schema_err(
              path,
              InvalidArg,
              "unsupported ECMA-262 General_Category `\{value}` in regex `\{pat}`",
              span?,
            )
            ""
          }
        }
      "Script" | "sc" =>
        match ecma_script_to_re2(value) {
          Some(c) => c
          None => {
            raise_schema_err(
              path,
              InvalidArg,
              "unsupported ECMA-262 Script `\{value}` in regex `\{pat}`",
              span?,
            )
            ""
          }
        }
      _ => {
        raise_schema_err(
          path,
          InvalidArg,
          "unsupported ECMA-262 Unicode property key `\{key}` in regex `\{pat}`",
          span?,
        )
        ""
      }
    }
  } else {
    match inner {
      "ASCII" => "ASCII"
      "Any" => "Any"
      "Assigned" => "Assigned"
      _ =>
        match ecma_general_category_to_re2(inner) {
          Some(c) => c
          None => {
            raise_schema_err(
              path,
              InvalidArg,
              "unsupported ECMA-262 Unicode property `\\\{esc_ch}{\{inner}}` in regex `\{pat}`",
              span?,
            )
            ""
          }
        }
    }
  }
  let lowered = format_ecma_unicode_property_re2(
    canon, is_neg, in_class, pat, path, span,
  )
  (lowered, j)
}

///|
/// Validates a regex pattern against the verified ECMAScript / RE2 common
/// subset and compiles it with CueSmith's linear-time regex engine.
///
/// When `for_import` is `true` (ECMAScript -> RE2), unescaped `.` outside
/// `[...]` is rewritten to `[^\n\r\u2028\u2029]`, `\s`/`\S` are rewritten to
/// the exact ECMAScript whitespace character class, and ECMA-262 `/u` escapes
/// (`\cA`-`\cz` and `\p{...}`/`\P{...}`) are validated and lowered to RE2 so
/// both engines have identical match sets. When `for_import` is `false`
/// (RE2 -> ECMAScript), raw `.` outside `[...]`, `\s`/`\S`, `\p`/`\P`, and
/// `\c` fail closed with `InvalidArg`.
fn validate_or_rewrite_portable_regex(
  pat : String,
  for_import : Bool,
  path : Array[String],
  budget : @eval.EvalBudget,
  span? : @syntax.Span,
) -> String raise SchemaError {
  let chars = pat.to_array()
  let len = chars.length()
  let mut i = 0
  let mut in_class = false
  let mut class_first = false
  let mut saw_negation_caret = false
  let mut class_prev_atom = false
  let mut class_pending_range_dash = false
  let out = StringBuilder()
  while i < len {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let ch = chars[i]
    if in_class {
      if ch == ']' {
        if class_first {
          raise_schema_err(
            path,
            InvalidArg,
            "unescaped `]` at start of character class in regex `\{pat}` is not portable across ECMAScript and RE2 (use `\\]`)",
            span?,
          )
        }
        in_class = false
        saw_negation_caret = false
        class_prev_atom = false
        class_pending_range_dash = false
        if for_import {
          out.write_char(']')
        }
        i += 1
        continue
      }
      if ch == '^' && class_first && !saw_negation_caret {
        saw_negation_caret = true
        if for_import {
          out.write_char('^')
        }
        i += 1
        continue
      }
      class_first = false
      if ch == '[' && i + 1 < len && chars[i + 1] == ':' {
        raise_schema_err(
          path,
          InvalidArg,
          "POSIX character class `[:...:]` in regex `\{pat}` is not portable across ECMAScript and RE2",
          span?,
        )
      }
      if ch == '\\' {
        if i + 1 >= len {
          raise_schema_err(
            path,
            InvalidArg,
            "trailing backslash in regex `\{pat}`",
            span?,
          )
        }
        let esc = chars[i + 1]
        if esc >= '0' && esc <= '9' {
          raise_schema_err(
            path,
            InvalidArg,
            "octal or backreference escape `\\\{esc}` in regex `\{pat}` is not supported",
            span?,
          )
        }
        match esc {
          'p' | 'P' =>
            if !for_import {
              raise_schema_err(
                path,
                InvalidArg,
                "non-portable escape `\\\{esc}` inside character class in regex `\{pat}`",
                span?,
              )
            } else {
              let (re2_frag, next_i) = lower_ecma_unicode_property_escape(
                chars,
                i,
                esc == 'P',
                true,
                pat,
                path,
                budget,
                span,
              )
              let next_is_range_dash = next_i < len &&
                chars[next_i] == '-' &&
                next_i + 1 < len &&
                chars[next_i + 1] != ']'
              if class_pending_range_dash || next_is_range_dash {
                raise_schema_err(
                  path,
                  InvalidArg,
                  "`\\\{esc}{...}` cannot be used as a range endpoint inside character class in regex `\{pat}`",
                  span?,
                )
              }
              out.write_string(re2_frag)
              class_prev_atom = false
              class_pending_range_dash = false
              i = next_i
              continue
            }
          'c' =>
            if !for_import {
              raise_schema_err(
                path,
                InvalidArg,
                "non-portable escape `\\\{esc}` inside character class in regex `\{pat}`",
                span?,
              )
            } else {
              let (re2_frag, next_i) = lower_ecma_control_escape(
                chars, i, pat, path, span,
              )
              if class_pending_range_dash {
                class_pending_range_dash = false
                class_prev_atom = false
              } else {
                class_prev_atom = true
              }
              out.write_string(re2_frag)
              i = next_i
              continue
            }
          'A' | 'z' | 'Z' | 'a' | 'b' | 'B' | 'Q' | 'E' | 'C' =>
            raise_schema_err(
              path,
              InvalidArg,
              "non-portable escape `\\\{esc}` inside character class in regex `\{pat}`",
              span?,
            )
          'S' =>
            raise_schema_err(
              path,
              InvalidArg,
              "non-portable escape `\\S` inside character class in regex `\{pat}` (RE2 and ECMAScript whitespace sets differ)",
              span?,
            )
          's' =>
            if !for_import {
              raise_schema_err(
                path,
                InvalidArg,
                "RE2 `\\s` inside character class in regex `\{pat}` is not portable to ECMAScript (RE2 matches ASCII whitespace while ECMAScript includes Unicode spaces such as `\\u00a0`)",
                span?,
              )
            } else {
              let next_is_range_dash = i + 2 < len &&
                chars[i + 2] == '-' &&
                i + 3 < len &&
                chars[i + 3] != ']'
              if class_pending_range_dash || next_is_range_dash {
                raise_schema_err(
                  path,
                  InvalidArg,
                  "`\\s` cannot be used as a range endpoint inside character class in regex `\{pat}`",
                  span?,
                )
              }
              out.write_string(ECMA_WS_CLASS_BODY)
              class_prev_atom = false
              class_pending_range_dash = false
              i += 2
              continue
            }
          'u' => {
            if i + 2 < len && chars[i + 2] == '{' {
              raise_schema_err(
                path,
                InvalidArg,
                "ES6 braced Unicode escape `\\u{...}` in regex `\{pat}` is not supported",
                span?,
              )
            }
            if class_pending_range_dash {
              class_pending_range_dash = false
              class_prev_atom = false
            } else {
              class_prev_atom = true
            }
            if for_import {
              out.write_char('\\')
              out.write_char('u')
            }
          }
          'x' => {
            if i + 2 < len && chars[i + 2] == '{' {
              raise_schema_err(
                path,
                InvalidArg,
                "RE2 braced hex escape `\\x{...}` in regex `\{pat}` is not portable to ECMAScript",
                span?,
              )
            }
            if class_pending_range_dash {
              class_pending_range_dash = false
              class_prev_atom = false
            } else {
              class_prev_atom = true
            }
            if for_import {
              out.write_char('\\')
              out.write_char('x')
            }
          }
          'd' | 'D' | 'w' | 'W' => {
            class_prev_atom = false
            class_pending_range_dash = false
            if for_import {
              out.write_char('\\')
              out.write_char(esc)
            }
          }
          _ => {
            if class_pending_range_dash {
              class_pending_range_dash = false
              class_prev_atom = false
            } else {
              class_prev_atom = true
            }
            if for_import {
              out.write_char('\\')
              out.write_char(esc)
            }
          }
        }
        i += 2
        continue
      }
      if ch == '-' {
        if class_prev_atom && i + 1 < len && chars[i + 1] != ']' {
          class_pending_range_dash = true
          class_prev_atom = false
        } else if class_pending_range_dash {
          class_pending_range_dash = false
          class_prev_atom = false
        } else {
          class_prev_atom = true
        }
      } else if class_pending_range_dash {
        class_pending_range_dash = false
        class_prev_atom = false
      } else {
        class_prev_atom = true
      }
      if for_import {
        out.write_char(ch)
      }
      i += 1
    } else if ch == '[' {
      in_class = true
      class_first = true
      saw_negation_caret = false
      class_prev_atom = false
      class_pending_range_dash = false
      if for_import {
        out.write_char('[')
      }
      i += 1
    } else if ch == '.' {
      if for_import {
        out.write_string(ECMA_DOT_REWRITE)
      } else {
        raise_schema_err(
          path,
          InvalidArg,
          "unescaped `.` in regex `\{pat}` is not portable from RE2 to ECMAScript (RE2 `.` matches `\\r`/`\\u2028`/`\\u2029`); use `[^\\n\\r\\u2028\\u2029]` or `[^\\n]` instead",
          span?,
        )
      }
      i += 1
    } else if ch == '(' {
      if i + 1 < len && chars[i + 1] == '?' {
        if i + 2 < len && chars[i + 2] == ':' {
          if for_import {
            out.write_string("(?:")
          }
          i += 3
          continue
        }
        raise_schema_err(
          path,
          InvalidArg,
          "unsupported regex group construct `(?...)` in pattern `\{pat}` (lookarounds, named groups, and inline flags are not supported; only `(?:...)` is portable)",
          span?,
        )
      }
      if for_import {
        out.write_char('(')
      }
      i += 1
    } else if ch == '\\' {
      if i + 1 >= len {
        raise_schema_err(
          path,
          InvalidArg,
          "trailing backslash in regex `\{pat}`",
          span?,
        )
      }
      let esc = chars[i + 1]
      if esc >= '0' && esc <= '9' {
        raise_schema_err(
          path,
          InvalidArg,
          "regex backreference or octal escape `\\\{esc}` in pattern `\{pat}` is not supported",
          span?,
        )
      }
      match esc {
        'p' | 'P' =>
          if !for_import {
            raise_schema_err(
              path,
              InvalidArg,
              "non-portable regex escape `\\\{esc}` in pattern `\{pat}`",
              span?,
            )
          } else {
            let (re2_frag, next_i) = lower_ecma_unicode_property_escape(
              chars,
              i,
              esc == 'P',
              false,
              pat,
              path,
              budget,
              span,
            )
            out.write_string(re2_frag)
            i = next_i
            continue
          }
        'c' =>
          if !for_import {
            raise_schema_err(
              path,
              InvalidArg,
              "non-portable regex escape `\\\{esc}` in pattern `\{pat}`",
              span?,
            )
          } else {
            let (re2_frag, next_i) = lower_ecma_control_escape(
              chars, i, pat, path, span,
            )
            out.write_string(re2_frag)
            i = next_i
            continue
          }
        'k' | 'A' | 'z' | 'Z' | 'a' | 'Q' | 'E' | 'C' =>
          raise_schema_err(
            path,
            InvalidArg,
            "non-portable regex escape `\\\{esc}` in pattern `\{pat}`",
            span?,
          )
        's' =>
          if for_import {
            out.write_char('[')
            out.write_string(ECMA_WS_CLASS_BODY)
            out.write_char(']')
          } else {
            raise_schema_err(
              path,
              InvalidArg,
              "RE2 regex escape `\\s` in pattern `\{pat}` is not portable to ECMAScript (RE2 matches ASCII whitespace while ECMAScript includes Unicode spaces such as `\\u00a0`)",
              span?,
            )
          }
        'S' =>
          if for_import {
            out.write_string("[^")
            out.write_string(ECMA_WS_CLASS_BODY)
            out.write_char(']')
          } else {
            raise_schema_err(
              path,
              InvalidArg,
              "RE2 regex escape `\\S` in pattern `\{pat}` is not portable to ECMAScript (RE2 and ECMAScript whitespace sets differ)",
              span?,
            )
          }
        'u' => {
          if i + 2 < len && chars[i + 2] == '{' {
            raise_schema_err(
              path,
              InvalidArg,
              "ES6 braced Unicode escape `\\u{...}` in regex `\{pat}` is not supported",
              span?,
            )
          }
          if for_import {
            out.write_char('\\')
            out.write_char('u')
          }
        }
        'x' => {
          if i + 2 < len && chars[i + 2] == '{' {
            raise_schema_err(
              path,
              InvalidArg,
              "RE2 braced hex escape `\\x{...}` in regex `\{pat}` is not portable to ECMAScript",
              span?,
            )
          }
          if for_import {
            out.write_char('\\')
            out.write_char('x')
          }
        }
        _ =>
          if for_import {
            out.write_char('\\')
            out.write_char(esc)
          }
      }
      i += 2
    } else {
      if for_import {
        out.write_char(ch)
      }
      i += 1
    }
  }
  let effective_pat = if for_import { out.to_string() } else { pat }
  match @eval.compile_regex_with_budget(effective_pat, budget) {
    Ok(_) => effective_pat
    Err(e) =>
      if e.kind == ResourceLimit {
        raise SchemaError(e)
      } else {
        raise_schema_err(
          path,
          InvalidArg,
          "invalid regex `\{pat}`: \{e.message}",
          span?,
        )
        effective_pat
      }
  }
}

///|
fn import_portable_regex(
  pat : String,
  path : Array[String],
  budget : @eval.EvalBudget,
  span? : @syntax.Span,
) -> String raise SchemaError {
  validate_or_rewrite_portable_regex(pat, true, path, budget, span?)
}

///|
fn validate_export_portable_regex(
  pat : String,
  path : Array[String],
  budget : @eval.EvalBudget,
  span? : @syntax.Span,
) -> Unit raise SchemaError {
  let _ = validate_or_rewrite_portable_regex(pat, false, path, budget, span?)
}

///|
fn escape_re2_literal(s : String) -> String {
  let buf = StringBuilder()
  for ch in s {
    match ch {
      '\\'
      | '.'
      | '+'
      | '*'
      | '?'
      | '('
      | ')'
      | '|'
      | '['
      | ']'
      | '{'
      | '}'
      | '^'
      | '$' => {
        buf.write_char('\\')
        buf.write_char(ch)
      }
      _ => buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
fn decode_utf8_bytes(bytes : Array[Int32]) -> Result[String, String] {
  let buf = StringBuilder()
  let len = bytes.length()
  let mut i = 0
  while i < len {
    let b0 = bytes[i]
    if b0 < 0x80 {
      buf.write_char(b0.to_char().unwrap())
      i += 1
    } else if (b0 & 0xE0) == 0xC0 {
      if i + 1 >= len {
        return Err("truncated UTF-8 sequence in $ref")
      }
      let b1 = bytes[i + 1]
      if (b1 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte in $ref")
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      if cp < 0x80 {
        return Err("overlong UTF-8 sequence in $ref")
      }
      match cp.to_char() {
        Some(c) => buf.write_char(c)
        None => return Err("invalid Unicode scalar value in $ref")
      }
      i += 2
    } else if (b0 & 0xF0) == 0xE0 {
      if i + 2 >= len {
        return Err("truncated UTF-8 sequence in $ref")
      }
      let b1 = bytes[i + 1]
      let b2 = bytes[i + 2]
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte in $ref")
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      if cp < 0x800 || (cp >= 0xD800 && cp <= 0xDFFF) {
        return Err("invalid UTF-8 code point in $ref")
      }
      match cp.to_char() {
        Some(c) => buf.write_char(c)
        None => return Err("invalid Unicode scalar value in $ref")
      }
      i += 3
    } else if (b0 & 0xF8) == 0xF0 {
      if i + 3 >= len {
        return Err("truncated UTF-8 sequence in $ref")
      }
      let b1 = bytes[i + 1]
      let b2 = bytes[i + 2]
      let b3 = bytes[i + 3]
      if (b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80 {
        return Err("invalid UTF-8 continuation byte in $ref")
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      if cp < 0x10000 || cp > 0x10FFFF {
        return Err("invalid UTF-8 code point in $ref")
      }
      match cp.to_char() {
        Some(c) => buf.write_char(c)
        None => return Err("invalid Unicode scalar value in $ref")
      }
      i += 4
    } else {
      return Err("invalid UTF-8 leading byte in $ref")
    }
  }
  Ok(buf.to_string())
}

///|
fn percent_decode_fragment(
  raw : String,
  budget : @eval.EvalBudget,
) -> Result[String, String] raise SchemaError {
  let chars = raw.to_array()
  let len = chars.length()
  let buf = StringBuilder()
  let mut i = 0
  let mut ticks = 0
  while i < len {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      match budget.consume_step() {
        Err(e) =>
          raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
    }
    if chars[i] == '%' {
      let bytes : Array[Int32] = []
      while i < len && chars[i] == '%' {
        ticks += 1
        if ticks >= JSON_SCAN_STEP_STRIDE {
          ticks = 0
          match budget.consume_step() {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
        }
        if i + 2 >= len {
          return Err("incomplete percent-encoding in $ref fragment `\{raw}`")
        }
        match (json_hex_val(chars[i + 1]), json_hex_val(chars[i + 2])) {
          (Some(hi), Some(lo)) => {
            bytes.push((hi << 4) | lo)
            i += 3
          }
          _ => return Err("invalid percent-encoding in $ref fragment `\{raw}`")
        }
      }
      match decode_utf8_bytes(bytes) {
        Ok(decoded) => buf.write_string(decoded)
        Err(msg) => return Err(msg)
      }
    } else {
      buf.write_char(chars[i])
      i += 1
    }
  }
  Ok(buf.to_string())
}

///|
fn unescape_json_pointer_token(token : String) -> Result[String, String] {
  let chars = token.to_array()
  let len = chars.length()
  let buf = StringBuilder()
  let mut i = 0
  while i < len {
    if chars[i] == '~' {
      if i + 1 >= len {
        return Err("invalid JSON Pointer escape '~' at end of token `\{token}`")
      }
      match chars[i + 1] {
        '0' => {
          buf.write_char('~')
          i += 2
        }
        '1' => {
          buf.write_char('/')
          i += 2
        }
        other =>
          return Err("invalid JSON Pointer escape '~\{other}' in `\{token}`")
      }
    } else {
      buf.write_char(chars[i])
      i += 1
    }
  }
  Ok(buf.to_string())
}

///|
fn escape_json_pointer_token(seg : String) -> String {
  let buf = StringBuilder()
  for ch in seg {
    if ch == '~' {
      buf.write_string("~0")
    } else if ch == '/' {
      buf.write_string("~1")
    } else {
      buf.write_char(ch)
    }
  }
  buf.to_string()
}

///|
priv struct ParsedUri {
  scheme : String?
  authority : String?
  path : String
  query : String?
  fragment : String?
}

///|
fn chars_slice_to_string(
  chars : Array[Char],
  start : Int32,
  end : Int32,
) -> String {
  let buf = StringBuilder()
  for i in start..<end {
    buf.write_char(chars[i])
  }
  buf.to_string()
}

///|
fn is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_valid_2020_plain_anchor(name : String) -> Bool {
  let chars = name.to_array()
  if chars.is_empty() {
    return false
  }
  let c0 = chars[0]
  if !(is_ascii_alpha(c0) || c0 == '_') {
    return false
  }
  for i in 1..<chars.length() {
    let ch = chars[i]
    if !(is_ascii_alpha(ch) ||
      is_ascii_digit(ch) ||
      ch == '.' ||
      ch == '_' ||
      ch == '-') {
      return false
    }
  }
  true
}

///|
fn is_valid_draft07_plain_anchor(name : String) -> Bool {
  let chars = name.to_array()
  if chars.is_empty() {
    return false
  }
  if !is_ascii_alpha(chars[0]) {
    return false
  }
  for i in 1..<chars.length() {
    let ch = chars[i]
    if !(is_ascii_alpha(ch) ||
      is_ascii_digit(ch) ||
      ch == '.' ||
      ch == '_' ||
      ch == '-' ||
      ch == ':') {
      return false
    }
  }
  true
}

///|
fn is_uri_scheme_char(ch : Char) -> Bool {
  is_ascii_alpha(ch) ||
  is_ascii_digit(ch) ||
  ch == '+' ||
  ch == '-' ||
  ch == '.'
}

///|
fn is_disallowed_uri_char(ch : Char) -> Bool {
  let code = ch.to_int()
  if code <= 0x20 || code == 0x7F {
    return true
  }
  match ch {
    '<' | '>' | '"' | '{' | '}' | '|' | '\\' | '^' | '`' => true
    _ => false
  }
}

///|
fn parse_uri_ref(
  raw : String,
  path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
) -> ParsedUri raise SchemaError {
  let chars = raw.to_array()
  let len = chars.length()
  let mut ticks = 0
  let mut hash_idx = -1
  let mut i = 0
  while i < len {
    ticks += 1
    if ticks >= JSON_SCAN_STEP_STRIDE {
      ticks = 0
      match budget.consume_step() {
        Err(e) =>
          raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
    }
    let ch = chars[i]
    if is_disallowed_uri_char(ch) {
      raise_schema_err(
        path,
        InvalidArg,
        "invalid character in URI reference `\{raw}`",
        span~,
      )
    }
    if ch == '%' {
      if i + 2 >= len ||
        json_hex_val(chars[i + 1]) is None ||
        json_hex_val(chars[i + 2]) is None {
        raise_schema_err(
          path,
          InvalidArg,
          "invalid percent-encoding in URI reference `\{raw}`",
          span~,
        )
      }
    }
    if ch == '#' {
      if hash_idx >= 0 {
        raise_schema_err(
          path,
          InvalidArg,
          "invalid URI reference `\{raw}`: multiple `#` characters",
          span~,
        )
      }
      hash_idx = i
    }
    i += 1
  }
  let before_hash_end = if hash_idx >= 0 { hash_idx } else { len }
  let fragment : String? = if hash_idx >= 0 {
    Some(chars_slice_to_string(chars, hash_idx + 1, len))
  } else {
    None
  }
  let mut q_idx = -1
  for j in 0..<before_hash_end {
    if chars[j] == '?' {
      q_idx = j
      break
    }
  }
  let before_query_end = if q_idx >= 0 { q_idx } else { before_hash_end }
  let query : String? = if q_idx >= 0 {
    Some(chars_slice_to_string(chars, q_idx + 1, before_hash_end))
  } else {
    None
  }
  let mut colon_idx = -1
  let mut slash_idx = -1
  for j in 0..<before_query_end {
    let ch = chars[j]
    if ch == '/' && slash_idx < 0 {
      slash_idx = j
    } else if ch == ':' && colon_idx < 0 {
      colon_idx = j
    }
  }
  let mut scheme : String? = None
  let mut hier_start = 0
  if colon_idx >= 0 && (slash_idx < 0 || colon_idx < slash_idx) {
    if colon_idx == 0 || !is_ascii_alpha(chars[0]) {
      raise_schema_err(
        path,
        InvalidArg,
        "invalid URI scheme in `\{raw}`",
        span~,
      )
    }
    for j in 1..<colon_idx {
      if !is_uri_scheme_char(chars[j]) {
        raise_schema_err(
          path,
          InvalidArg,
          "invalid URI scheme in `\{raw}`",
          span~,
        )
      }
    }
    scheme = Some(
      ascii_lower_string(chars_slice_to_string(chars, 0, colon_idx)),
    )
    hier_start = colon_idx + 1
  }
  let hier_len = before_query_end - hier_start
  let (authority, uri_path) : (String?, String) = if hier_len >= 2 &&
    chars[hier_start] == '/' &&
    chars[hier_start + 1] == '/' {
    let mut auth_end = before_query_end
    for j in (hier_start + 2)..<before_query_end {
      if chars[j] == '/' {
        auth_end = j
        break
      }
    }
    let auth = chars_slice_to_string(chars, hier_start + 2, auth_end)
    let p = chars_slice_to_string(chars, auth_end, before_query_end)
    (Some(auth), p)
  } else {
    (None, chars_slice_to_string(chars, hier_start, before_query_end))
  }
  { scheme, authority, path: uri_path, query, fragment, }
}

///|
fn merge_uri_paths(
  base_has_auth : Bool,
  base_path : String,
  ref_path : String,
) -> String {
  if base_has_auth && base_path.is_empty() {
    return "/\{ref_path}"
  }
  let chars = base_path.to_array()
  let mut last_slash = -1
  for i in 0..<chars.length() {
    if chars[i] == '/' {
      last_slash = i
    }
  }
  if last_slash >= 0 {
    let prefix = chars_slice_to_string(chars, 0, last_slash + 1)
    "\{prefix}\{ref_path}"
  } else {
    ref_path
  }
}

///|
fn remove_dot_segments(
  uri_path : String,
  budget : @eval.EvalBudget,
) -> String raise SchemaError {
  if uri_path.is_empty() {
    return ""
  }
  let chars = uri_path.to_array()
  let len = chars.length()
  let out : Array[String] = []
  let mut idx = 0
  // Note: when rule B or C replaces a prefix like `/./` or `/../` with `/`,
  // we represent that virtual leading `/` via `pending_slash = true`.
  let mut pending_slash = false
  while idx < len || pending_slash {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let rem = len - idx
    if !pending_slash &&
      rem >= 3 &&
      chars[idx] == '.' &&
      chars[idx + 1] == '.' &&
      chars[idx + 2] == '/' {
      idx += 3
    } else if !pending_slash &&
      rem >= 2 &&
      chars[idx] == '.' &&
      chars[idx + 1] == '/' {
      idx += 2
    } else if !pending_slash &&
      rem >= 3 &&
      chars[idx] == '/' &&
      chars[idx + 1] == '.' &&
      chars[idx + 2] == '/' {
      idx += 3
      pending_slash = true
    } else if !pending_slash &&
      rem == 2 &&
      chars[idx] == '/' &&
      chars[idx + 1] == '.' {
      idx += 2
      pending_slash = true
    } else if !pending_slash &&
      rem >= 4 &&
      chars[idx] == '/' &&
      chars[idx + 1] == '.' &&
      chars[idx + 2] == '.' &&
      chars[idx + 3] == '/' {
      idx += 4
      pending_slash = true
      if !out.is_empty() {
        let _ = out.pop()
      }
    } else if !pending_slash &&
      rem == 3 &&
      chars[idx] == '/' &&
      chars[idx + 1] == '.' &&
      chars[idx + 2] == '.' {
      idx += 3
      pending_slash = true
      if !out.is_empty() {
        let _ = out.pop()
      }
    } else if pending_slash &&
      rem >= 2 &&
      chars[idx] == '.' &&
      chars[idx + 1] == '/' {
      idx += 2
    } else if pending_slash && rem == 1 && chars[idx] == '.' {
      idx += 1
    } else if pending_slash &&
      rem >= 3 &&
      chars[idx] == '.' &&
      chars[idx + 1] == '.' &&
      chars[idx + 2] == '/' {
      idx += 3
      if !out.is_empty() {
        let _ = out.pop()
      }
    } else if pending_slash &&
      rem == 2 &&
      chars[idx] == '.' &&
      chars[idx + 1] == '.' {
      idx += 2
      if !out.is_empty() {
        let _ = out.pop()
      }
    } else if !pending_slash && rem == 1 && chars[idx] == '.' {
      idx += 1
    } else if !pending_slash &&
      rem == 2 &&
      chars[idx] == '.' &&
      chars[idx + 1] == '.' {
      idx += 2
    } else {
      let seg = StringBuilder()
      if pending_slash {
        seg.write_char('/')
        pending_slash = false
      } else if idx < len && chars[idx] == '/' {
        seg.write_char('/')
        idx += 1
      }
      while idx < len && chars[idx] != '/' {
        seg.write_char(chars[idx])
        idx += 1
      }
      out.push(seg.to_string())
    }
  }
  let res = StringBuilder()
  for s in out {
    res.write_string(s)
  }
  res.to_string()
}

///|
fn resolve_uri_reference(
  base : ParsedUri,
  ref_str : String,
  path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
) -> ParsedUri raise SchemaError {
  let r = parse_uri_ref(ref_str, path, span, budget)
  let t_scheme : String? = match r.scheme {
    Some(_) => r.scheme
    None => base.scheme
  }
  let (t_auth, t_path, t_query) : (String?, String, String?) = match r.scheme {
    Some(_) => (r.authority, remove_dot_segments(r.path, budget), r.query)
    None =>
      match r.authority {
        Some(_) => (r.authority, remove_dot_segments(r.path, budget), r.query)
        None => {
          let (p, q) : (String, String?) = if r.path.is_empty() {
            let eff_q = match r.query {
              Some(_) => r.query
              None => base.query
            }
            (base.path, eff_q)
          } else {
            let eff_p = if r.path.has_prefix("/") {
              remove_dot_segments(r.path, budget)
            } else {
              let merged = merge_uri_paths(
                base.authority is Some(_),
                base.path,
                r.path,
              )
              remove_dot_segments(merged, budget)
            }
            (eff_p, r.query)
          }
          (base.authority, p, q)
        }
      }
  }
  {
    scheme: t_scheme,
    authority: t_auth,
    path: t_path,
    query: t_query,
    fragment: r.fragment,
  }
}

///|
fn recompose_uri_without_fragment(u : ParsedUri) -> String {
  let buf = StringBuilder()
  match u.scheme {
    Some(s) => {
      buf.write_string(s)
      buf.write_char(':')
    }
    None => ()
  }
  match u.authority {
    Some(a) => {
      buf.write_string("//")
      buf.write_string(a)
    }
    None => ()
  }
  buf.write_string(u.path)
  match u.query {
    Some(q) => {
      buf.write_char('?')
      buf.write_string(q)
    }
    None => ()
  }
  buf.to_string()
}

///|
fn make_memo_key(ptr_key : String, bindings_key : String) -> String {
  if bindings_key.is_empty() {
    ptr_key
  } else {
    "\{ptr_key}|\{bindings_key}"
  }
}

///|
fn canonical_pointer_key(segs : Array[String]) -> String {
  if segs.is_empty() {
    return "#"
  }
  let buf = StringBuilder()
  buf.write_char('#')
  for seg in segs {
    buf.write_char('/')
    buf.write_string(escape_json_pointer_token(seg))
  }
  buf.to_string()
}

///|
fn make_node_key(doc_id : String, segs : Array[String]) -> String {
  let ptr_key = canonical_pointer_key(segs)
  if doc_id.is_empty() {
    ptr_key
  } else {
    "\{doc_id}\{ptr_key}"
  }
}

///|
/// Parses a local URI fragment JSON Pointer per RFC 6901 §6:
/// 1. Strip the leading `#`.
/// 2. Percent-decode (`%XX`) the ENTIRE fragment string first.
/// 3. Split on `/` into JSON Pointer reference tokens.
/// 4. Unescape `~1` -> `/` and `~0` -> `~` within each token.
fn parse_ref_pointer(
  ref_str : String,
  path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
) -> Array[String] raise SchemaError {
  if !ref_str.has_prefix("#") {
    raise_schema_err(
      path,
      InvalidArg,
      "external or non-fragment $ref `\{ref_str}` is not supported",
      span~,
    )
  }
  if ref_str == "#" {
    return []
  }
  let raw_chars = ref_str.to_array()
  let raw_frag_sb = StringBuilder()
  for i in 1..<raw_chars.length() {
    raw_frag_sb.write_char(raw_chars[i])
  }
  let decoded_frag = match
    percent_decode_fragment(raw_frag_sb.to_string(), budget) {
    Ok(s) => s
    Err(msg) => {
      raise_schema_err(path, InvalidArg, msg, span~)
      ""
    }
  }
  if decoded_frag.is_empty() {
    return []
  }
  let chars = decoded_frag.to_array()
  if chars[0] != '/' {
    raise_schema_err(
      path,
      InvalidArg,
      "anchor $ref `\{ref_str}` is not supported; use a local JSON Pointer (`#/...`)",
      span~,
    )
  }
  let segs : Array[String] = []
  let mut cur = StringBuilder()
  for i in 1..<chars.length() {
    if chars[i] == '/' {
      segs.push(cur.to_string())
      cur = StringBuilder()
    } else {
      cur.write_char(chars[i])
    }
  }
  segs.push(cur.to_string())
  let decoded : Array[String] = []
  for raw_seg in segs {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    let unesc = match unescape_json_pointer_token(raw_seg) {
      Ok(s) => s
      Err(msg) => {
        raise_schema_err(path, InvalidArg, msg, span~)
        ""
      }
    }
    decoded.push(unesc)
  }
  decoded
}

///|
fn parse_rfc6901_array_index(seg : String) -> Int32? {
  let chars = seg.to_array()
  if chars.is_empty() {
    return None
  }
  if chars.length() == 1 && chars[0] == '0' {
    return Some(0)
  }
  if chars[0] < '1' || chars[0] > '9' {
    return None
  }
  let mut val = 0
  for ch in chars {
    if ch < '0' || ch > '9' {
      return None
    }
    let d = ch.to_int() - '0'.to_int()
    if val > (2147483647 - d) / 10 {
      return None
    }
    val = val * 10 + d
  }
  Some(val)
}

///|
fn resolve_pointer_target(
  root : JsonNode,
  segs : Array[String],
  ref_str : String,
  path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
) -> JsonNode raise SchemaError {
  let mut cur = root
  for seg in segs {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match cur {
      JObject(_, index, _) =>
        match index.get(seg) {
          Some(next) => cur = next
          None =>
            raise_schema_err(
              path,
              InvalidArg,
              "dangling $ref `\{ref_str}`: segment `\{seg}` not found",
              span~,
            )
        }
      JArray(elems, _) =>
        match parse_rfc6901_array_index(seg) {
          Some(idx) if idx >= 0 && idx < elems.length() => cur = elems[idx]
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "dangling $ref `\{ref_str}`: invalid array index `\{seg}`",
              span~,
            )
        }
      _ =>
        raise_schema_err(
          path,
          InvalidArg,
          "dangling $ref `\{ref_str}`: cannot traverse scalar at `\{seg}`",
          span~,
        )
    }
  }
  match cur {
    JBool(_, _) | JObject(_, _, _) => cur
    _ => {
      raise_schema_err(
        path,
        InvalidArg,
        "$ref `\{ref_str}` target is not a valid JSON Schema (expected object or boolean)",
        span~,
      )
      cur
    }
  }
}

///|
priv enum CuePrec {
  Atom
  Conj
  Disj
}

///|
priv struct CueChunk {
  text : String
  prec : CuePrec
  bytes : Int32
}

///|
fn chunk_atom_raw(text : String) -> CueChunk {
  { text, prec: Atom, bytes: utf8_string_byte_len(text), }
}

///|
fn chunk_for_conj(c : CueChunk) -> String {
  match c.prec {
    Disj => "(\{c.text})"
    Atom | Conj => c.text
  }
}

///|
fn chunk_for_disj(c : CueChunk) -> String {
  match c.prec {
    Conj => "(\{c.text})"
    Atom | Disj => c.text
  }
}

///|
fn is_plain_cue_field_ident(name : String) -> Bool {
  if name.is_empty() {
    return false
  }
  match name {
    "null"
    | "true"
    | "false"
    | "if"
    | "for"
    | "in"
    | "let"
    | "package"
    | "import" => return false
    _ => ()
  }
  let chars = name.to_array()
  let first = chars[0]
  if !((first >= 'a' && first <= 'z') || (first >= 'A' && first <= 'Z')) {
    return false
  }
  for i in 1..<chars.length() {
    let ch = chars[i]
    if !((ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_') {
      return false
    }
  }
  true
}

///|
fn emit_cue_field_label(name : String) -> String {
  if is_plain_cue_field_ident(name) {
    name
  } else {
    format_cue_string_val(name)
  }
}

///|
#derive(Eq)
priv enum NumTypeMode {
  NumNone
  NumInteger
  NumAny
}

///|
priv struct SchemaResource {
  doc_id : String
  dialect : JsonSchemaDialect
  vocab : Draft2020VocabSet
  parsed_base : ParsedUri
  root_node : JsonNode
  root_doc_segs : Array[String]
  anchors : Map[String, (JsonNode, Array[String])]
  dynamic_anchors : Map[String, (JsonNode, Array[String])]
}

///|
priv struct ResolvedSchemaTarget {
  node : JsonNode
  segs : Array[String]
  doc_id : String
  dialect : JsonSchemaDialect
  vocab : Draft2020VocabSet
}

///|
priv struct SchemaResourceStore {
  resources : Map[String, SchemaResource]
  node_to_resource : Map[String, String]
  node_to_vocab : Map[String, (JsonSchemaDialect, Draft2020VocabSet)]
  retrieval_aliases : Map[String, String]
  doc_dialects : Map[String, JsonSchemaDialect]
  doc_vocabs : Map[String, Draft2020VocabSet]
  doc_root_resource : Map[String, String]
  external_sources : Map[String, String]
  metaschema_cache : Map[String, (JsonSchemaDialect, Draft2020VocabSet)]
  charged_external_uris : Map[String, Bool]
  loaded_docs : Map[String, Bool]
  used_prop_names : Map[String, Bool]
  allow_unevaluated : Bool
  allow_content : Bool
  allow_draft07_content : Bool
  collect_props : Bool
  mut total_source_bytes : Int64
  mut has_any_dynamic_anchor : Bool
}

///|
priv struct RefDefEntry {
  ptr_key : String
  segs : Array[String]
  doc_id : String
  dialect : JsonSchemaDialect
  vocab : Draft2020VocabSet
  cue_name : String
  node : JsonNode
  scope_stack : Array[String]
  memo_key : String
  bindings_key : String
}

///|
priv struct SchemaImporter {
  root : JsonNode
  budget : @eval.EvalBudget
  mut validate_only : Bool
  // A lexical ancestor can introduce another provider at this value or a
  // descendant. Reference targets can be compiled before a later call site
  // exposes that hazard, so retain per-definition obligations and edges.
  mut unique_overlay : Bool
  unique_ref_edges : Map[String, Array[String]]
  unique_tainted_defs : Map[String, Bool]
  unique_obligations : Map[String, Array[Array[String]]]
  // Track actual static assertions after dialect/vocabulary/branch selection.
  // Used definitions are compiled by the same importer; unused definitions
  // and validate-only/native paths never acquire these obligations.
  mut carried_unique_path : Array[String]?
  mut unproven_contains_path : Array[String]?
  contains_obligations : Map[String, Array[String]]
  direct_eval_mode : Bool
  allow_openapi_nullable : Bool
  allow_unevaluated : Bool
  allow_content : Bool
  allow_draft07_content : Bool
  assert_content : Bool
  mut approx_bytes : Int64
  mut need_math : Bool
  mut need_strings : Bool
  mut need_list : Bool
  mut need_struct : Bool
  pkg_aliases : Map[String, String]
  mut hidden_string_name : String?
  mut hidden_number_name : String?
  mut hidden_bool_name : String?
  ptr_to_name : Map[String, String]
  raw_ref_cache : Map[String, (String, String)]
  validated_raw_refs : Map[String, String]
  used_def_names : Map[String, Bool]
  next_def_suffix : Map[String, Int32]
  def_queue : Array[RefDefEntry]
  hoisted_defs : Array[(String, String)]
  mut next_hoist_id : Int32
  unguarded_graph : Map[String, Array[(String, Array[String], @syntax.Span)]]
  unguarded_edge_set : Map[String, Map[String, Bool]]
  pending_def_validations : Array[(String, Array[String], JsonNode)]
  pending_def_doc_ids : Map[String, String]
  pending_def_vocabs : Map[String, (JsonSchemaDialect, Draft2020VocabSet)]
  seen_def_validations : Map[String, Bool]
  resources_indexed : Bool
  store : SchemaResourceStore
  mut current_doc_id : String
  mut current_dialect : JsonSchemaDialect
  mut current_vocab : Draft2020VocabSet
  mut scope_stack : Array[String]
  memo_to_name : Map[String, String]
  pending_def_scopes : Map[String, Array[String]]
}

///|
fn collect_all_prop_names(
  node : JsonNode,
  out : Map[String, Bool],
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match node {
    JObject(entries, _, _) =>
      for entry in entries {
        let (k, v) = entry
        if k == "properties" {
          match v {
            JObject(props, _, _) =>
              for pe in props {
                out[pe.0] = true
                collect_all_prop_names(pe.1, out, budget)
              }
            _ => ()
          }
        } else if k == "dependentRequired" {
          match v {
            JObject(deps, _, _) =>
              for de in deps {
                out[de.0] = true
                match de.1 {
                  JArray(reqs, _) =>
                    for r in reqs {
                      match r {
                        JString(s, _) => out[s] = true
                        _ => ()
                      }
                    }
                  _ => ()
                }
              }
            _ => ()
          }
        } else if k == "dependentSchemas" {
          match v {
            JObject(deps, _, _) =>
              for de in deps {
                out[de.0] = true
                collect_all_prop_names(de.1, out, budget)
              }
            _ => ()
          }
        } else if k == "dependencies" {
          match v {
            JObject(deps, _, _) =>
              for de in deps {
                out[de.0] = true
                match de.1 {
                  JArray(reqs, _) =>
                    for r in reqs {
                      match r {
                        JString(s, _) => out[s] = true
                        _ => ()
                      }
                    }
                  _ => collect_all_prop_names(de.1, out, budget)
                }
              }
            _ => ()
          }
        } else if k == "$defs" || k == "definitions" || k == "patternProperties" {
          // Map-of-schemas keywords: keys are definition names or regexes,
          // NOT schema keywords (e.g. `$defs.required` is a schema, not `required`!).
          match v {
            JObject(sub_entries, _, _) =>
              for se in sub_entries {
                collect_all_prop_names(se.1, out, budget)
              }
            _ => ()
          }
        } else if k == "required" {
          match v {
            JArray(reqs, _) =>
              for r in reqs {
                match r {
                  JString(s, _) => out[s] = true
                  _ => ()
                }
              }
            _ => ()
          }
        } else {
          collect_all_prop_names(v, out, budget)
        }
      }
    JArray(elems, _) =>
      for elem in elems {
        collect_all_prop_names(elem, out, budget)
      }
    _ => ()
  }
}

///|
fn pick_non_colliding_alias(
  base : String,
  used_props : Map[String, Bool],
  used_aliases : Map[String, Bool],
) -> String {
  if !used_props.contains(base) && !used_aliases.contains(base) {
    used_aliases[base] = true
    return base
  }
  let mut n = 1
  while true {
    let cand = "std_\{base}_\{n}"
    if !used_props.contains(cand) && !used_aliases.contains(cand) {
      used_aliases[cand] = true
      return cand
    }
    n += 1
  }
  base
}

///|
fn compute_pkg_aliases(used_props : Map[String, Bool]) -> Map[String, String] {
  let pkg_aliases : Map[String, String] = Map([])
  let used_aliases : Map[String, Bool] = Map([])
  for pkg in ["list", "math", "strings", "struct"] {
    pkg_aliases[pkg] = pick_non_colliding_alias(pkg, used_props, used_aliases)
  }
  pkg_aliases
}

///|
fn build_external_sources_map(
  external_resources : Map[String, String]?,
  budget : @eval.EvalBudget,
) -> Map[String, String] raise SchemaError {
  let out : Map[String, String] = Map([])
  match external_resources {
    None => out
    Some(raw_map) => {
      let dummy_span : @syntax.Span = {
        start: @syntax.Position::{ offset: 0, line: 1, column: 1, },
        end: @syntax.Position::{ offset: 0, line: 1, column: 1, },
      }
      for entry in raw_map {
        match budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let (raw_key, src) = entry
        if raw_key.is_empty() {
          raise_schema_err(
            [],
            InvalidArg,
            "external_resources key must not be empty",
            span=dummy_span,
          )
        }
        let parsed = parse_uri_ref(raw_key, [], dummy_span, budget)
        if parsed.scheme is None {
          raise_schema_err(
            [],
            InvalidArg,
            "external_resources key `\{raw_key}` must be an absolute URI with a scheme",
            span=dummy_span,
          )
        }
        match parsed.fragment {
          Some(f) if !f.is_empty() =>
            raise_schema_err(
              [],
              InvalidArg,
              "external_resources key `\{raw_key}` must not contain a non-empty fragment",
              span=dummy_span,
            )
          _ => ()
        }
        let norm_path = remove_dot_segments(parsed.path, budget)
        let canon_uri = recompose_uri_without_fragment({
          ..parsed,
          path: norm_path,
        })
        if out.contains(canon_uri) {
          raise_schema_err(
            [],
            InvalidArg,
            "duplicate canonical external_resources URI `\{canon_uri}`",
            span=dummy_span,
          )
        }
        out[canon_uri] = src
      }
      out
    }
  }
}

///|
fn SchemaResourceStore::new(
  external_resources : Map[String, String]?,
  budget : @eval.EvalBudget,
  allow_unevaluated~ : Bool = false,
  allow_content~ : Bool = false,
  allow_draft07_content~ : Bool = false,
  collect_props~ : Bool = false,
) -> SchemaResourceStore raise SchemaError {
  let external_sources = build_external_sources_map(external_resources, budget)
  {
    resources: Map([]),
    node_to_resource: Map([]),
    node_to_vocab: Map([]),
    retrieval_aliases: Map([]),
    doc_dialects: Map([]),
    doc_vocabs: Map([]),
    doc_root_resource: Map([]),
    external_sources,
    metaschema_cache: Map([]),
    charged_external_uris: Map([]),
    loaded_docs: Map([]),
    used_prop_names: Map([]),
    allow_unevaluated,
    allow_content,
    allow_draft07_content,
    collect_props,
    total_source_bytes: 0L,
    has_any_dynamic_anchor: false,
  }
}

///|
fn SchemaResourceStore::charge_external_once(
  self : SchemaResourceStore,
  canonical_uri : String,
  source : String,
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  if !self.charged_external_uris.contains(canonical_uri) {
    self.charged_external_uris[canonical_uri] = true
    self.charge_source_bytes(source, budget)
  }
}

///|
fn SchemaResourceStore::charge_source_bytes(
  self : SchemaResourceStore,
  source : String,
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  let add64 = utf8_string_byte_len(source).to_int64()
  let new_total = self.total_source_bytes + add64
  let max_int = budget.limits().max_source_bytes
  let max_bytes = max_int.to_int64()
  if new_total > 2147483647L {
    if new_total > max_bytes {
      raise SchemaError(
        @eval.CueError::new(
          ResourceLimit,
          "source size (>2147483647 bytes) exceeds limit (\{max_int} bytes)",
        ),
      )
    }
  } else {
    match budget.check_source_bytes(new_total.to_int()) {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
  }
  self.total_source_bytes = new_total
}

///|
fn SchemaResourceStore::init_root(
  self : SchemaResourceStore,
  root : JsonNode,
  dialect : JsonSchemaDialect,
  budget : @eval.EvalBudget,
  vocab? : Draft2020VocabSet,
) -> Unit raise SchemaError {
  let eff_vocab = match vocab {
    Some(v) => v
    None =>
      if dialect == Draft07 {
        default_draft07_vocab_set()
      } else {
        default_draft2020_vocab_set()
      }
  }
  let empty_uri : ParsedUri = {
    scheme: None,
    authority: None,
    path: "",
    query: None,
    fragment: None,
  }
  self.resources[""] = {
    doc_id: "",
    dialect,
    vocab: eff_vocab,
    parsed_base: empty_uri,
    root_node: root,
    root_doc_segs: [],
    anchors: Map([]),
    dynamic_anchors: Map([]),
  }
  self.doc_dialects[""] = dialect
  self.doc_vocabs[""] = eff_vocab
  self.doc_root_resource[""] = ""
  self.loaded_docs[""] = true
  if self.collect_props {
    collect_all_prop_names(root, self.used_prop_names, budget)
  }
}

///|
fn SchemaImporter::new_with_store(
  root : JsonNode,
  dialect : JsonSchemaDialect,
  root_def_name : String,
  budget : @eval.EvalBudget,
  store : SchemaResourceStore,
  pkg_aliases : Map[String, String],
  vocab? : Draft2020VocabSet,
  validate_only~ : Bool = false,
  direct_eval_mode~ : Bool = false,
  allow_openapi_nullable~ : Bool = false,
  allow_unevaluated~ : Bool = false,
  allow_content~ : Bool = false,
  allow_draft07_content~ : Bool = false,
  assert_content~ : Bool = false,
  assert_format~ : Bool = false,
  resources_indexed~ : Bool = false,
) -> SchemaImporter {
  let eff_vocab = match vocab {
    Some(v) => v
    None =>
      if dialect == Draft07 {
        default_draft07_vocab_set()
      } else {
        default_draft2020_vocab_set()
      }
  }
  let ptr_to_name : Map[String, String] = Map([])
  ptr_to_name["#"] = root_def_name
  let used_def_names : Map[String, Bool] = Map([])
  used_def_names[root_def_name] = true
  let memo_to_name : Map[String, String] = Map([])
  ignore(assert_format)
  {
    root,
    budget,
    validate_only,
    unique_overlay: false,
    unique_ref_edges: Map([]),
    unique_tainted_defs: Map([]),
    unique_obligations: Map([]),
    carried_unique_path: None,
    unproven_contains_path: None,
    contains_obligations: Map([]),
    direct_eval_mode,
    allow_openapi_nullable,
    allow_unevaluated,
    allow_content,
    allow_draft07_content,
    assert_content,
    approx_bytes: 0L,
    need_math: false,
    need_strings: false,
    need_list: false,
    need_struct: false,
    pkg_aliases,
    hidden_string_name: None,
    hidden_number_name: None,
    hidden_bool_name: None,
    ptr_to_name,
    raw_ref_cache: Map([]),
    validated_raw_refs: Map([]),
    used_def_names,
    next_def_suffix: Map([]),
    def_queue: [],
    hoisted_defs: [],
    next_hoist_id: 1,
    unguarded_graph: Map([]),
    unguarded_edge_set: Map([]),
    pending_def_validations: [],
    pending_def_doc_ids: Map([]),
    pending_def_vocabs: Map([]),
    seen_def_validations: Map([]),
    resources_indexed,
    store,
    current_doc_id: "",
    current_dialect: dialect,
    current_vocab: eff_vocab,
    scope_stack: [],
    memo_to_name,
    pending_def_scopes: Map([]),
  }
}

///|
fn SchemaImporter::new(
  root : JsonNode,
  dialect : JsonSchemaDialect,
  root_def_name : String,
  budget : @eval.EvalBudget,
  validate_only~ : Bool = false,
  direct_eval_mode~ : Bool = false,
  allow_openapi_nullable~ : Bool = false,
  allow_unevaluated~ : Bool = false,
  allow_content~ : Bool = false,
  allow_draft07_content~ : Bool = false,
  assert_content~ : Bool = false,
  assert_format~ : Bool = false,
) -> SchemaImporter raise SchemaError {
  let store = SchemaResourceStore::new(
    None,
    budget,
    allow_unevaluated~,
    allow_content~,
    allow_draft07_content~,
    collect_props=!validate_only,
  )
  store.init_root(root, dialect, budget)
  let pkg_aliases : Map[String, String] = if !validate_only {
    compute_pkg_aliases(store.used_prop_names)
  } else {
    let m : Map[String, String] = Map([])
    for pkg in ["list", "math", "strings", "struct"] {
      m[pkg] = pkg
    }
    m
  }
  SchemaImporter::new_with_store(
    root,
    dialect,
    root_def_name,
    budget,
    store,
    pkg_aliases,
    validate_only~,
    direct_eval_mode~,
    allow_openapi_nullable~,
    allow_unevaluated~,
    allow_content~,
    allow_draft07_content~,
    assert_content~,
    assert_format~,
  )
}

///|
fn SchemaImporter::charge_output_i64(
  self : SchemaImporter,
  add64 : Int64,
) -> Unit raise SchemaError {
  if self.validate_only || add64 <= 0L {
    return
  }
  let max_int = self.budget.limits().max_output_bytes
  let max_bytes = max_int.to_int64()
  if max_bytes < 0L ||
    self.approx_bytes > max_bytes ||
    add64 > max_bytes - self.approx_bytes {
    let msg = if add64 <= 2147483647L - self.approx_bytes {
      @eval.LimitError::OutputBytesExceeded(
        (self.approx_bytes + add64).to_int(),
        max_int,
      ).message()
    } else {
      "output size (>2147483647 bytes) exceeds limit (\{max_int} bytes)"
    }
    raise SchemaError(@eval.CueError::new(ResourceLimit, msg))
  }
  self.approx_bytes += add64
}

///|
fn SchemaImporter::charge_output(
  self : SchemaImporter,
  add_bytes : Int32,
) -> Unit raise SchemaError {
  if add_bytes > 0 {
    self.charge_output_i64(add_bytes.to_int64())
  }
}

///|
fn SchemaImporter::refund_output(
  self : SchemaImporter,
  sub_bytes : Int32,
) -> Unit {
  if self.validate_only || sub_bytes <= 0 {
    return
  }
  let sub64 = sub_bytes.to_int64()
  if sub64 >= self.approx_bytes {
    self.approx_bytes = 0L
  } else {
    self.approx_bytes -= sub64
  }
}

///|
fn SchemaImporter::chunk_leaf_prec(
  self : SchemaImporter,
  text : String,
  prec : CuePrec,
) -> CueChunk raise SchemaError {
  if self.validate_only {
    return { text, prec, bytes: 0, }
  }
  let b = utf8_string_byte_len(text)
  self.charge_output(b)
  { text, prec, bytes: b, }
}

///|
fn SchemaImporter::chunk_leaf(
  self : SchemaImporter,
  text : String,
) -> CueChunk raise SchemaError {
  self.chunk_leaf_prec(text, Atom)
}

///|
fn SchemaImporter::combine_conj_chunks(
  self : SchemaImporter,
  parts : Array[CueChunk],
) -> CueChunk raise SchemaError {
  if parts.is_empty() {
    return self.chunk_leaf("_")
  }
  let mut has_bottom = false
  for p in parts {
    if p.text == "_|_" {
      has_bottom = true
      break
    }
  }
  if has_bottom {
    for p in parts {
      self.refund_output(p.bytes)
    }
    return self.chunk_leaf("_|_")
  }
  let filtered : Array[CueChunk] = []
  for p in parts {
    if p.text == "_" {
      self.refund_output(p.bytes)
    } else {
      filtered.push(p)
    }
  }
  if filtered.is_empty() {
    return self.chunk_leaf("_")
  }
  if filtered.length() == 1 {
    return filtered[0]
  }
  if self.validate_only {
    return { text: "_", prec: Conj, bytes: 0, }
  }
  let mut wrapper : Int64 = (filtered.length() - 1).to_int64() * 3L
  let mut child_total = 0
  for p in filtered {
    child_total += p.bytes
    if p.prec is Disj {
      wrapper += 2L
    }
  }
  self.charge_output_i64(wrapper)
  let buf = StringBuilder()
  for i, p in filtered {
    if i > 0 {
      buf.write_string(" & ")
    }
    buf.write_string(chunk_for_conj(p))
  }
  { text: buf.to_string(), prec: Conj, bytes: child_total + wrapper.to_int(), }
}

///|
fn SchemaImporter::combine_disj_chunks(
  self : SchemaImporter,
  parts : Array[CueChunk],
) -> CueChunk raise SchemaError {
  if parts.is_empty() {
    return self.chunk_leaf("_|_")
  }
  let filtered : Array[CueChunk] = []
  for p in parts {
    if p.text == "_|_" {
      self.refund_output(p.bytes)
    } else {
      filtered.push(p)
    }
  }
  if filtered.is_empty() {
    return self.chunk_leaf("_|_")
  }
  if filtered.length() == 1 {
    return filtered[0]
  }
  if self.validate_only {
    return { text: "_", prec: Disj, bytes: 0, }
  }
  let mut wrapper : Int64 = (filtered.length() - 1).to_int64() * 3L
  let mut child_total = 0
  for p in filtered {
    child_total += p.bytes
    if p.prec is Conj {
      wrapper += 2L
    }
  }
  self.charge_output_i64(wrapper)
  let buf = StringBuilder()
  for i, p in filtered {
    if i > 0 {
      buf.write_string(" | ")
    }
    buf.write_string(chunk_for_disj(p))
  }
  { text: buf.to_string(), prec: Disj, bytes: child_total + wrapper.to_int(), }
}

///|
fn SchemaImporter::pkg_ident(self : SchemaImporter, pkg : String) -> String {
  if self.validate_only {
    return pkg
  }
  match pkg {
    "math" => self.need_math = true
    "strings" => self.need_strings = true
    "list" => self.need_list = true
    "struct" => self.need_struct = true
    _ => ()
  }
  self.pkg_aliases.get(pkg).unwrap_or(pkg)
}

///|
fn SchemaImporter::alloc_hidden_def_name(
  self : SchemaImporter,
  base : String,
) -> String {
  if !self.used_def_names.contains(base) {
    self.used_def_names[base] = true
    return base
  }
  let mut n = self.next_def_suffix.get(base).unwrap_or(2)
  while true {
    let cand = "\{base}_\{n}"
    n += 1
    if !self.used_def_names.contains(cand) {
      self.next_def_suffix[base] = n
      self.used_def_names[cand] = true
      return cand
    }
  }
  base
}

///|
fn SchemaImporter::type_ident(
  self : SchemaImporter,
  name : String,
  shadowed : Map[String, Bool],
) -> String {
  if self.validate_only || !shadowed.contains(name) {
    return name
  }
  match name {
    "string" =>
      match self.hidden_string_name {
        Some(n) => n
        None => {
          let n = self.alloc_hidden_def_name("_#js_string")
          self.hidden_string_name = Some(n)
          n
        }
      }
    "number" =>
      match self.hidden_number_name {
        Some(n) => n
        None => {
          let n = self.alloc_hidden_def_name("_#js_number")
          self.hidden_number_name = Some(n)
          n
        }
      }
    "bool" =>
      match self.hidden_bool_name {
        Some(n) => n
        None => {
          let n = self.alloc_hidden_def_name("_#js_bool")
          self.hidden_bool_name = Some(n)
          n
        }
      }
    _ => name
  }
}

///|
fn SchemaImporter::alloc_def_name(
  self : SchemaImporter,
  segs : Array[String],
) -> String {
  let raw_tail = if segs.is_empty() { "Def" } else { segs[segs.length() - 1] }
  let buf = StringBuilder()
  for ch in raw_tail {
    if (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_' {
      buf.write_char(ch)
    } else {
      buf.write_char('_')
    }
  }
  let cleaned = buf.to_string()
  let base = if cleaned.is_empty() {
    "#Def"
  } else {
    let first = cleaned.to_array()[0]
    if is_cue_ident_start_ch(first) {
      "#\{cleaned}"
    } else {
      "#Def_\{cleaned}"
    }
  }
  if !self.used_def_names.contains(base) {
    self.used_def_names[base] = true
    return base
  }
  let mut n = self.next_def_suffix.get(base).unwrap_or(2)
  while true {
    let cand = "\{base}_\{n}"
    n += 1
    if !self.used_def_names.contains(cand) {
      self.next_def_suffix[base] = n
      self.used_def_names[cand] = true
      return cand
    }
  }
  base
}

///|
fn SchemaImporter::alloc_hoisted_def(
  self : SchemaImporter,
  body : String,
) -> CueChunk raise SchemaError {
  if self.validate_only {
    return { text: "#_Hoist_0", prec: Atom, bytes: 0, }
  }
  while true {
    let cand = "#_Hoist_\{self.next_hoist_id}"
    self.next_hoist_id += 1
    if !self.used_def_names.contains(cand) {
      self.used_def_names[cand] = true
      self.hoisted_defs.push((cand, body))
      // `body` bytes were already accounted for; charge only the def header
      // `\n<cand>: \n` plus the inline reference `<cand>`.
      let cand_bytes = utf8_string_byte_len(cand)
      self.charge_output(cand_bytes * 2 + 4)
      return { text: cand, prec: Atom, bytes: cand_bytes, }
    }
  }
  chunk_atom_raw("#_Hoist_0")
}

///|
fn SchemaImporter::record_unguarded_edge(
  self : SchemaImporter,
  current_def_key : String,
  ptr_key : String,
  path : Array[String],
  span : @syntax.Span,
) -> Unit {
  let edge_map = match self.unguarded_edge_set.get(current_def_key) {
    Some(m) => m
    None => {
      let m : Map[String, Bool] = Map([])
      self.unguarded_edge_set[current_def_key] = m
      m
    }
  }
  if edge_map.contains(ptr_key) {
    return
  }
  edge_map[ptr_key] = true
  match self.unguarded_graph.get(current_def_key) {
    Some(edges) => edges.push((ptr_key, path.copy(), span))
    None =>
      self.unguarded_graph[current_def_key] = [(ptr_key, path.copy(), span)]
  }
}

///|
fn resolve_owning_resource_in(
  store : SchemaResourceStore,
  doc_id : String,
  segs : Array[String],
) -> String {
  let doc_ptr_key = make_node_key(doc_id, segs)
  match store.node_to_resource.get(doc_ptr_key) {
    Some(uri) => return uri
    None => ()
  }
  let cur = segs.copy()
  while !cur.is_empty() {
    let _ = cur.pop()
    match store.node_to_resource.get(make_node_key(doc_id, cur)) {
      Some(uri) => return uri
      None => ()
    }
  }
  match store.doc_root_resource.get(doc_id) {
    Some(uri) => uri
    None =>
      if doc_id.is_empty() {
        if store.resources.contains("") {
          ""
        } else {
          match store.node_to_resource.get("#") {
            Some(uri) => uri
            None => ""
          }
        }
      } else {
        doc_id
      }
  }
}

///|
fn SchemaImporter::resolve_owning_resource(
  self : SchemaImporter,
  segs : Array[String],
) -> String {
  resolve_owning_resource_in(self.store, self.current_doc_id, segs)
}

///|
fn resolve_owning_dialect_vocab_in(
  store : SchemaResourceStore,
  doc_id : String,
  segs : Array[String],
  fallback_dialect : JsonSchemaDialect,
  fallback_vocab : Draft2020VocabSet,
) -> (JsonSchemaDialect, Draft2020VocabSet) {
  let doc_ptr_key = make_node_key(doc_id, segs)
  match store.node_to_vocab.get(doc_ptr_key) {
    Some(pair) => return pair
    None => ()
  }
  let cur = segs.copy()
  while !cur.is_empty() {
    let _ = cur.pop()
    match store.node_to_vocab.get(make_node_key(doc_id, cur)) {
      Some(pair) => return pair
      None => ()
    }
  }
  (fallback_dialect, fallback_vocab)
}

///|
fn index_subschema_node_in(
  store : SchemaResourceStore,
  node : JsonNode,
  doc_segs : Array[String],
  doc_id : String,
  current_res_uri : String,
  dialect : JsonSchemaDialect,
  vocab : Draft2020VocabSet,
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  let doc_ptr_key = make_node_key(doc_id, doc_segs)
  let index = match node {
    JBool(_, _) => {
      store.node_to_resource[doc_ptr_key] = current_res_uri
      return
    }
    JObject(_, idx, _) => idx
    _ => {
      store.node_to_resource[doc_ptr_key] = current_res_uri
      return
    }
  }
  let is_root = doc_segs.is_empty()
  let has_d7_ref = dialect == Draft07 && index.contains("$ref")
  let cur_res = store.resources.get(current_res_uri).unwrap()
  let (eff_dialect, eff_vocab) : (JsonSchemaDialect, Draft2020VocabSet) = if !is_root &&
    !has_d7_ref {
    match index.get("$schema") {
      Some(JString(s_uri, s_sp)) => {
        let pair = resolve_dialect_and_vocab_in(
          store,
          s_uri,
          push_path(doc_segs, "$schema"),
          s_sp,
          budget,
          [],
          base_uri=Some(cur_res.parsed_base),
        )
        store.node_to_vocab[doc_ptr_key] = pair
        pair
      }
      Some(other) => {
        raise_schema_err(
          push_path(doc_segs, "$schema"),
          InvalidArg,
          "`$schema` must be a string",
          span=other.span(),
        )
        (dialect, vocab)
      }
      None => (dialect, vocab)
    }
  } else {
    (dialect, vocab)
  }
  let mut next_res_uri = current_res_uri
  if !has_d7_ref {
    match index.get("$id") {
      Some(JString(id_str, sp)) => {
        let id_path = push_path(doc_segs, "$id")
        if eff_dialect == Draft2020_12 {
          let parsed_id = parse_uri_ref(id_str, id_path, sp, budget)
          match parsed_id.fragment {
            Some(f) if !f.is_empty() =>
              raise_schema_err(
                id_path,
                InvalidArg,
                "`$id` in Draft 2020-12 must not contain a non-empty fragment `\{id_str}` (use `$anchor` instead)",
                span=sp,
              )
            _ => ()
          }
          if is_root && (id_str.is_empty() || id_str == "#") {
            next_res_uri = current_res_uri
          } else if !is_root && (id_str.is_empty() || id_str == "#") {
            raise_schema_err(
              id_path,
              InvalidArg,
              "subschema `$id` must not be empty",
              span=sp,
            )
          } else {
            let resolved = resolve_uri_reference(
              cur_res.parsed_base,
              id_str,
              id_path,
              sp,
              budget,
            )
            let uri = recompose_uri_without_fragment(resolved)
            if is_root && uri == current_res_uri {
              let parsed_base = parse_uri_ref(uri, id_path, sp, budget)
              store.resources[uri] = {
                doc_id,
                dialect: eff_dialect,
                vocab: eff_vocab,
                parsed_base,
                root_node: node,
                root_doc_segs: doc_segs.copy(),
                anchors: Map([]),
                dynamic_anchors: Map([]),
              }
              store.doc_root_resource[doc_id] = uri
              next_res_uri = uri
            } else {
              if store.resources.contains(uri) {
                raise_schema_err(
                  id_path,
                  InvalidArg,
                  "duplicate `$id` resource URI `\{uri}`",
                  span=sp,
                )
              }
              if is_root {
                let _ = store.resources.remove(current_res_uri)
                store.doc_root_resource[doc_id] = uri
                if !doc_id.is_empty() {
                  store.retrieval_aliases[doc_id] = uri
                }
              }
              let parsed_base = parse_uri_ref(uri, id_path, sp, budget)
              store.resources[uri] = {
                doc_id,
                dialect: eff_dialect,
                vocab: eff_vocab,
                parsed_base,
                root_node: node,
                root_doc_segs: doc_segs.copy(),
                anchors: Map([]),
                dynamic_anchors: Map([]),
              }
              next_res_uri = uri
            }
          }
          // Draft-07
        } else if id_str.has_prefix("#") {
          if id_str == "#" {
            if !is_root {
              raise_schema_err(
                id_path,
                InvalidArg,
                "invalid Draft-07 subschema `$id` anchor `#` (expected `#<name>`)",
                span=sp,
              )
            }
          } else {
            let chars = id_str.to_array()
            let anchor_name = chars_slice_to_string(chars, 1, chars.length())
            if !is_valid_draft07_plain_anchor(anchor_name) {
              raise_schema_err(
                id_path,
                InvalidArg,
                "invalid Draft-07 `$id` anchor `\{id_str}`",
                span=sp,
              )
            }
            if cur_res.anchors.contains(anchor_name) {
              raise_schema_err(
                id_path,
                InvalidArg,
                "duplicate Draft-07 `$id` anchor `\{id_str}` in resource `\{current_res_uri}`",
                span=sp,
              )
            }
            cur_res.anchors[anchor_name] = (node, doc_segs.copy())
          }
        } else {
          let parsed_id = parse_uri_ref(id_str, id_path, sp, budget)
          match parsed_id.fragment {
            Some(f) if !f.is_empty() =>
              raise_schema_err(
                id_path,
                InvalidArg,
                "`$id` `\{id_str}` must not combine a URI with a non-empty fragment",
                span=sp,
              )
            _ => ()
          }
          if is_root && (id_str.is_empty() || id_str == "#") {
            next_res_uri = current_res_uri
          } else if !is_root && id_str.is_empty() {
            raise_schema_err(
              id_path,
              InvalidArg,
              "subschema `$id` must not be empty",
              span=sp,
            )
          } else {
            let resolved = resolve_uri_reference(
              cur_res.parsed_base,
              id_str,
              id_path,
              sp,
              budget,
            )
            let uri = recompose_uri_without_fragment(resolved)
            if is_root && uri == current_res_uri {
              let parsed_base = parse_uri_ref(uri, id_path, sp, budget)
              store.resources[uri] = {
                doc_id,
                dialect: eff_dialect,
                vocab: eff_vocab,
                parsed_base,
                root_node: node,
                root_doc_segs: doc_segs.copy(),
                anchors: Map([]),
                dynamic_anchors: Map([]),
              }
              store.doc_root_resource[doc_id] = uri
              next_res_uri = uri
            } else {
              if store.resources.contains(uri) {
                raise_schema_err(
                  id_path,
                  InvalidArg,
                  "duplicate `$id` resource URI `\{uri}`",
                  span=sp,
                )
              }
              if is_root {
                let _ = store.resources.remove(current_res_uri)
                store.doc_root_resource[doc_id] = uri
                if !doc_id.is_empty() {
                  store.retrieval_aliases[doc_id] = uri
                }
              }
              let parsed_base = parse_uri_ref(uri, id_path, sp, budget)
              store.resources[uri] = {
                doc_id,
                dialect: eff_dialect,
                vocab: eff_vocab,
                parsed_base,
                root_node: node,
                root_doc_segs: doc_segs.copy(),
                anchors: Map([]),
                dynamic_anchors: Map([]),
              }
              next_res_uri = uri
            }
          }
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(doc_segs, "$id"),
          InvalidArg,
          "`$id` must be a string",
          span=other.span(),
        )
      None => ()
    }
  }
  store.node_to_resource[doc_ptr_key] = next_res_uri
  if eff_dialect == Draft2020_12 {
    let target_res = store.resources.get(next_res_uri).unwrap()
    match index.get("$anchor") {
      Some(JString(a, sp)) => {
        let apath = push_path(doc_segs, "$anchor")
        if !is_valid_2020_plain_anchor(a) {
          raise_schema_err(
            apath,
            InvalidArg,
            "invalid `$anchor` `\{a}` (must match ^[A-Za-z_][A-Za-z0-9._-]*$)",
            span=sp,
          )
        }
        if target_res.anchors.contains(a) ||
          target_res.dynamic_anchors.contains(a) {
          raise_schema_err(
            apath,
            InvalidArg,
            "duplicate anchor `\{a}` in resource `\{next_res_uri}`",
            span=sp,
          )
        }
        target_res.anchors[a] = (node, doc_segs.copy())
      }
      Some(other) =>
        raise_schema_err(
          push_path(doc_segs, "$anchor"),
          InvalidArg,
          "`$anchor` must be a string",
          span=other.span(),
        )
      None => ()
    }
    match index.get("$dynamicAnchor") {
      Some(JString(da, sp)) => {
        let dpath = push_path(doc_segs, "$dynamicAnchor")
        if !is_valid_2020_plain_anchor(da) {
          raise_schema_err(
            dpath,
            InvalidArg,
            "invalid `$dynamicAnchor` `\{da}` (must match ^[A-Za-z_][A-Za-z0-9._-]*$)",
            span=sp,
          )
        }
        if target_res.anchors.contains(da) ||
          target_res.dynamic_anchors.contains(da) {
          raise_schema_err(
            dpath,
            InvalidArg,
            "duplicate anchor `\{da}` in resource `\{next_res_uri}`",
            span=sp,
          )
        }
        target_res.dynamic_anchors[da] = (node, doc_segs.copy())
        store.has_any_dynamic_anchor = true
      }
      Some(other) =>
        raise_schema_err(
          push_path(doc_segs, "$dynamicAnchor"),
          InvalidArg,
          "`$dynamicAnchor` must be a string",
          span=other.span(),
        )
      None => ()
    }
  } else {
    for kw2020 in ["$anchor", "$dynamicAnchor", "$dynamicRef"] {
      match index.get(kw2020) {
        Some(v) =>
          raise_schema_err(
            push_path(doc_segs, kw2020),
            InvalidArg,
            "`\{kw2020}` is a Draft 2020-12 keyword and is not supported in Draft-07",
            span=v.span(),
          )
        None => ()
      }
    }
  }
  // Recurse strictly into subschema positions (never into enum/const/examples/default)
  let app_enabled = eff_dialect == Draft07 || eff_vocab.applicator
  let map_kws : Array[String] = if app_enabled {
    ["$defs", "definitions", "properties", "patternProperties"]
  } else {
    ["$defs", "definitions"]
  }
  for map_kw in map_kws {
    match index.get(map_kw) {
      Some(JObject(entries, _, _)) => {
        let mpath = push_path(doc_segs, map_kw)
        let sorted = entries.copy()
        sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
        for entry in sorted {
          index_subschema_node_in(
            store,
            entry.1,
            push_path(mpath, entry.0),
            doc_id,
            next_res_uri,
            eff_dialect,
            eff_vocab,
            budget,
          )
        }
      }
      _ => ()
    }
  }
  if app_enabled {
    if eff_dialect == Draft2020_12 {
      match index.get("dependentSchemas") {
        Some(JObject(entries, _, _)) => {
          let dpath = push_path(doc_segs, "dependentSchemas")
          let sorted = entries.copy()
          sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
          for entry in sorted {
            index_subschema_node_in(
              store,
              entry.1,
              push_path(dpath, entry.0),
              doc_id,
              next_res_uri,
              eff_dialect,
              eff_vocab,
              budget,
            )
          }
        }
        _ => ()
      }
    } else {
      match index.get("dependencies") {
        Some(JObject(entries, _, _)) => {
          let dpath = push_path(doc_segs, "dependencies")
          let sorted = entries.copy()
          sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
          for entry in sorted {
            match entry.1 {
              JObject(_, _, _) | JBool(_, _) =>
                index_subschema_node_in(
                  store,
                  entry.1,
                  push_path(dpath, entry.0),
                  doc_id,
                  next_res_uri,
                  eff_dialect,
                  eff_vocab,
                  budget,
                )
              _ => ()
            }
          }
        }
        _ => ()
      }
    }
    let arr_kws : Array[String] = if eff_dialect == Draft2020_12 {
      ["allOf", "anyOf", "oneOf", "prefixItems"]
    } else {
      ["allOf", "anyOf", "oneOf"]
    }
    for arr_kw in arr_kws {
      match index.get(arr_kw) {
        Some(JArray(elems, _)) => {
          let apath = push_path(doc_segs, arr_kw)
          for i, elem in elems {
            index_subschema_node_in(
              store,
              elem,
              push_path(apath, i.to_string()),
              doc_id,
              next_res_uri,
              eff_dialect,
              eff_vocab,
              budget,
            )
          }
        }
        _ => ()
      }
    }
    match index.get("items") {
      Some(JArray(elems, _)) if eff_dialect == Draft07 => {
        let ipath = push_path(doc_segs, "items")
        for i, elem in elems {
          index_subschema_node_in(
            store,
            elem,
            push_path(ipath, i.to_string()),
            doc_id,
            next_res_uri,
            eff_dialect,
            eff_vocab,
            budget,
          )
        }
      }
      Some(sub) =>
        index_subschema_node_in(
          store,
          sub,
          push_path(doc_segs, "items"),
          doc_id,
          next_res_uri,
          eff_dialect,
          eff_vocab,
          budget,
        )
      None => ()
    }
  }
  let single_kws : Array[String] = if eff_dialect == Draft07 {
    [
      "additionalProperties", "additionalItems", "contains", "not", "if", "then",
      "else", "propertyNames",
    ]
  } else {
    let kws : Array[String] = if eff_vocab.applicator {
      [
        "additionalProperties", "contains", "not", "if", "then", "else", "propertyNames",
      ]
    } else {
      []
    }
    if store.allow_unevaluated && eff_vocab.unevaluated {
      kws.push("unevaluatedProperties")
      kws.push("unevaluatedItems")
    }
    if store.allow_content && eff_vocab.content {
      kws.push("contentSchema")
    }
    kws
  }
  for skw in single_kws {
    match index.get(skw) {
      Some(sub) =>
        index_subschema_node_in(
          store,
          sub,
          push_path(doc_segs, skw),
          doc_id,
          next_res_uri,
          eff_dialect,
          eff_vocab,
          budget,
        )
      None => ()
    }
  }
}

///|
fn load_external_resource(
  store : SchemaResourceStore,
  retrieval_uri : String,
  ref_dialect : JsonSchemaDialect,
  ref_vocab : Draft2020VocabSet,
  err_path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  if store.loaded_docs.contains(retrieval_uri) {
    return
  }
  let (ext_src, is_builtin) = match store.external_sources.get(retrieval_uri) {
    Some(s) => (s, false)
    None =>
      match lookup_builtin_metaschema(retrieval_uri) {
        Some(s) => (s, true)
        None => {
          raise_schema_err(
            err_path,
            InvalidArg,
            "external resource `\{retrieval_uri}` is not in external_resources",
            span~,
          )
          ("", false)
        }
      }
  }
  if is_builtin &&
    retrieval_uri == "https://json-schema.org/draft-07/schema" &&
    store.resources.contains("http://json-schema.org/draft-07/schema") {
    store.retrieval_aliases[retrieval_uri] = "http://json-schema.org/draft-07/schema"
    store.doc_dialects[retrieval_uri] = Draft07
    store.doc_vocabs[retrieval_uri] = default_draft07_vocab_set()
    store.doc_root_resource[retrieval_uri] = "http://json-schema.org/draft-07/schema"
    store.loaded_docs[retrieval_uri] = true
    return
  }
  if !is_builtin {
    store.charge_external_once(retrieval_uri, ext_src, budget)
  }
  let parsed_retrieval = parse_uri_ref(retrieval_uri, err_path, span, budget)
  let ext_node = parse_strict_json_schema_no_byte_check(ext_src, budget)
  let (ext_dialect, ext_vocab) = match ext_node {
    JBool(_, _) => (ref_dialect, ref_vocab)
    JObject(_, idx, _) =>
      match idx.get("$schema") {
        None => (ref_dialect, ref_vocab)
        Some(JString(uri, sp)) =>
          resolve_dialect_and_vocab_in(
            store,
            uri,
            ["$schema"],
            sp,
            budget,
            [],
            base_uri=Some(parsed_retrieval),
          )
        Some(other) => {
          raise_schema_err(
            ["$schema"],
            InvalidArg,
            "`$schema` must be a string",
            span=other.span(),
          )
          (ref_dialect, ref_vocab)
        }
      }
    _ => {
      raise_schema_err(
        err_path,
        InvalidArg,
        "external JSON Schema `\{retrieval_uri}` root must be a JSON object or boolean",
        span=ext_node.span(),
      )
      (ref_dialect, ref_vocab)
    }
  }
  store.doc_dialects[retrieval_uri] = ext_dialect
  store.doc_vocabs[retrieval_uri] = ext_vocab
  store.doc_root_resource[retrieval_uri] = retrieval_uri
  store.resources[retrieval_uri] = {
    doc_id: retrieval_uri,
    dialect: ext_dialect,
    vocab: ext_vocab,
    parsed_base: parsed_retrieval,
    root_node: ext_node,
    root_doc_segs: [],
    anchors: Map([]),
    dynamic_anchors: Map([]),
  }
  index_subschema_node_in(
    store,
    ext_node,
    [],
    retrieval_uri,
    retrieval_uri,
    ext_dialect,
    ext_vocab,
    budget,
  )
  if store.collect_props {
    collect_all_prop_names(ext_node, store.used_prop_names, budget)
  }
  store.loaded_docs[retrieval_uri] = true
}

///|
fn compute_dynamic_bindings_key_in(
  resources : Map[String, SchemaResource],
  has_any_dynamic_anchor : Bool,
  stack : Array[String],
  budget : @eval.EvalBudget,
) -> String raise SchemaError {
  if !has_any_dynamic_anchor || stack.is_empty() {
    return ""
  }
  let bindings : Map[String, String] = Map([])
  for res_uri in stack {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match resources.get(res_uri) {
      Some(res) =>
        for entry in res.dynamic_anchors {
          let anchor_name = entry.0
          if !bindings.contains(anchor_name) {
            bindings[anchor_name] = res_uri
          }
        }
      None => ()
    }
  }
  if bindings.is_empty() {
    return ""
  }
  let keys : Array[String] = []
  for entry in bindings {
    keys.push(entry.0)
  }
  keys.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
  let buf = StringBuilder()
  for k in keys {
    let owner = bindings.get(k).unwrap()
    buf.write_string("\{k.length()}:\{k}=\{owner.length()}:\{owner};")
  }
  buf.to_string()
}

///|
fn SchemaImporter::compute_dynamic_bindings_key(
  self : SchemaImporter,
  stack : Array[String],
) -> String raise SchemaError {
  compute_dynamic_bindings_key_in(
    self.store.resources,
    self.store.has_any_dynamic_anchor,
    stack,
    self.budget,
  )
}

///|
fn resolve_schema_reference_in(
  store : SchemaResourceStore,
  current_doc_id : String,
  current_dialect : JsonSchemaDialect,
  current_vocab : Draft2020VocabSet,
  scope_stack : Array[String],
  ref_str : String,
  is_dynamic : Bool,
  schema_path : Array[String],
  err_path : Array[String],
  span : @syntax.Span,
  budget : @eval.EvalBudget,
) -> ResolvedSchemaTarget raise SchemaError {
  let cur_res_uri = resolve_owning_resource_in(
    store, current_doc_id, schema_path,
  )
  let base_res = match store.resources.get(cur_res_uri) {
    Some(r) => r
    None =>
      match store.doc_root_resource.get(current_doc_id) {
        Some(ruri) =>
          match store.resources.get(ruri) {
            Some(r) => r
            None => {
              raise_schema_err(
                err_path,
                InvalidArg,
                "internal error: missing base resource for `\{cur_res_uri}`",
                span~,
              )
              store.resources.get("").unwrap()
            }
          }
        None => {
          raise_schema_err(
            err_path,
            InvalidArg,
            "internal error: missing base resource for `\{cur_res_uri}`",
            span~,
          )
          store.resources.get("").unwrap()
        }
      }
  }
  let resolved = resolve_uri_reference(
    base_res.parsed_base,
    ref_str,
    err_path,
    span,
    budget,
  )
  let raw_target_uri = recompose_uri_without_fragment(resolved)
  let mut target_res_uri = store.retrieval_aliases
    .get(raw_target_uri)
    .unwrap_or(raw_target_uri)
  let target_res = match store.resources.get(target_res_uri) {
    Some(r) => r
    None =>
      if (
          store.external_sources.contains(raw_target_uri) ||
          lookup_builtin_metaschema(raw_target_uri) is Some(_)
        ) &&
        !store.loaded_docs.contains(raw_target_uri) {
        load_external_resource(
          store, raw_target_uri, current_dialect, current_vocab, err_path, span,
          budget,
        )
        target_res_uri = store.retrieval_aliases
          .get(raw_target_uri)
          .unwrap_or(raw_target_uri)
        match store.resources.get(target_res_uri) {
          Some(r) => r
          None => {
            raise_schema_err(
              err_path,
              InvalidArg,
              "internal error: failed to register external resource `\{raw_target_uri}`",
              span~,
            )
            base_res
          }
        }
      } else {
        let kw = if is_dynamic { "$dynamicRef" } else { "$ref" }
        raise_schema_err(
          err_path,
          InvalidArg,
          "external or unresolved \{kw} target resource `\{raw_target_uri}` (from `\{ref_str}`) is not in embedded resources or external_resources",
          span~,
        )
        base_res
      }
  }
  match resolved.fragment {
    None | Some("") => {
      let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
        store,
        target_res.doc_id,
        target_res.root_doc_segs,
        target_res.dialect,
        target_res.vocab,
      )
      {
        node: target_res.root_node,
        segs: target_res.root_doc_segs.copy(),
        doc_id: target_res.doc_id,
        dialect: eff_d,
        vocab: eff_v,
      }
    }
    Some(frag) =>
      if frag.has_prefix("/") {
        let ptr_segs = parse_ref_pointer("#\{frag}", err_path, span, budget)
        let target_node = resolve_pointer_target(
          target_res.root_node,
          ptr_segs,
          ref_str,
          err_path,
          span,
          budget,
        )
        let full_segs = target_res.root_doc_segs.copy()
        for s in ptr_segs {
          full_segs.push(s)
        }
        let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
          store,
          target_res.doc_id,
          full_segs,
          target_res.dialect,
          target_res.vocab,
        )
        {
          node: target_node,
          segs: full_segs,
          doc_id: target_res.doc_id,
          dialect: eff_d,
          vocab: eff_v,
        }
      } else {
        let anchor_name = match percent_decode_fragment(frag, budget) {
          Ok(s) => s
          Err(msg) => {
            raise_schema_err(err_path, InvalidArg, msg, span~)
            ""
          }
        }
        if anchor_name.is_empty() {
          let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
            store,
            target_res.doc_id,
            target_res.root_doc_segs,
            target_res.dialect,
            target_res.vocab,
          )
          return {
            node: target_res.root_node,
            segs: target_res.root_doc_segs.copy(),
            doc_id: target_res.doc_id,
            dialect: eff_d,
            vocab: eff_v,
          }
        }
        if anchor_name.has_prefix("/") {
          // e.g. percent-encoded `%2F...` decoded to leading `/` -> JSON Pointer
          let ptr_segs = parse_ref_pointer("#\{frag}", err_path, span, budget)
          let target_node = resolve_pointer_target(
            target_res.root_node,
            ptr_segs,
            ref_str,
            err_path,
            span,
            budget,
          )
          let full_segs = target_res.root_doc_segs.copy()
          for s in ptr_segs {
            full_segs.push(s)
          }
          let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
            store,
            target_res.doc_id,
            full_segs,
            target_res.dialect,
            target_res.vocab,
          )
          return {
            node: target_node,
            segs: full_segs,
            doc_id: target_res.doc_id,
            dialect: eff_d,
            vocab: eff_v,
          }
        }
        if !is_dynamic {
          match target_res.anchors.get(anchor_name) {
            Some((tnode, tsegs)) => {
              let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
                store,
                target_res.doc_id,
                tsegs,
                target_res.dialect,
                target_res.vocab,
              )
              {
                node: tnode,
                segs: tsegs.copy(),
                doc_id: target_res.doc_id,
                dialect: eff_d,
                vocab: eff_v,
              }
            }
            None =>
              match target_res.dynamic_anchors.get(anchor_name) {
                Some((tnode, tsegs)) if target_res.dialect == Draft2020_12 => {
                  let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
                    store,
                    target_res.doc_id,
                    tsegs,
                    target_res.dialect,
                    target_res.vocab,
                  )
                  {
                    node: tnode,
                    segs: tsegs.copy(),
                    doc_id: target_res.doc_id,
                    dialect: eff_d,
                    vocab: eff_v,
                  }
                }
                _ => {
                  raise_schema_err(
                    err_path,
                    InvalidArg,
                    "unresolved anchor `$ref` `\{ref_str}` in resource `\{target_res_uri}`",
                    span~,
                  )
                  {
                    node: target_res.root_node,
                    segs: target_res.root_doc_segs.copy(),
                    doc_id: target_res.doc_id,
                    dialect: target_res.dialect,
                    vocab: target_res.vocab,
                  }
                }
              }
          }
        } else {
          // Draft 2020-12 §8.2.3.2 bookending rule for `$dynamicRef`
          match target_res.dynamic_anchors.get(anchor_name) {
            Some((static_node, static_segs)) => {
              for scope_uri in scope_stack {
                match budget.consume_step() {
                  Err(e) =>
                    raise SchemaError(
                      @eval.CueError::new(ResourceLimit, e.message()),
                    )
                  Ok(_) => ()
                }
                match store.resources.get(scope_uri) {
                  Some(scope_res) =>
                    match scope_res.dynamic_anchors.get(anchor_name) {
                      Some((dyn_node, dyn_segs)) => {
                        let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
                          store,
                          scope_res.doc_id,
                          dyn_segs,
                          scope_res.dialect,
                          scope_res.vocab,
                        )
                        return {
                          node: dyn_node,
                          segs: dyn_segs.copy(),
                          doc_id: scope_res.doc_id,
                          dialect: eff_d,
                          vocab: eff_v,
                        }
                      }
                      None => ()
                    }
                  None => ()
                }
              }
              let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
                store,
                target_res.doc_id,
                static_segs,
                target_res.dialect,
                target_res.vocab,
              )
              {
                node: static_node,
                segs: static_segs.copy(),
                doc_id: target_res.doc_id,
                dialect: eff_d,
                vocab: eff_v,
              }
            }
            None =>
              match target_res.anchors.get(anchor_name) {
                Some((static_node, static_segs)) => {
                  let (eff_d, eff_v) = resolve_owning_dialect_vocab_in(
                    store,
                    target_res.doc_id,
                    static_segs,
                    target_res.dialect,
                    target_res.vocab,
                  )
                  {
                    node: static_node,
                    segs: static_segs.copy(),
                    doc_id: target_res.doc_id,
                    dialect: eff_d,
                    vocab: eff_v,
                  }
                }
                None => {
                  raise_schema_err(
                    err_path,
                    InvalidArg,
                    "unresolved `$dynamicRef` `\{ref_str}` in resource `\{target_res_uri}`",
                    span~,
                  )
                  {
                    node: target_res.root_node,
                    segs: target_res.root_doc_segs.copy(),
                    doc_id: target_res.doc_id,
                    dialect: target_res.dialect,
                    vocab: target_res.vocab,
                  }
                }
              }
          }
        }
      }
  }
}

///|
fn SchemaImporter::resolve_reference(
  self : SchemaImporter,
  ref_str : String,
  is_dynamic : Bool,
  schema_path : Array[String],
  err_path : Array[String],
  span : @syntax.Span,
) -> ResolvedSchemaTarget raise SchemaError {
  resolve_schema_reference_in(
    self.store,
    self.current_doc_id,
    self.current_dialect,
    self.current_vocab,
    self.scope_stack,
    ref_str,
    is_dynamic,
    schema_path,
    err_path,
    span,
    self.budget,
  )
}

///|
fn SchemaImporter::register_ref(
  self : SchemaImporter,
  ref_str : String,
  path : Array[String],
  span : @syntax.Span,
  current_def_key : String,
  is_unguarded : Bool,
  schema_path~ : Array[String] = [],
  is_dynamic~ : Bool = false,
) -> String raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  let fast_single_root = !self.resources_indexed && !is_dynamic
  if self.validate_only {
    if fast_single_root {
      match self.validated_raw_refs.get(ref_str) {
        Some(ptr_key) => {
          if is_unguarded {
            self.record_unguarded_edge(current_def_key, ptr_key, path, span)
          }
          return ptr_key
        }
        None => ()
      }
      match self.raw_ref_cache.get(ref_str) {
        Some((ptr_key, _)) => {
          if is_unguarded {
            self.record_unguarded_edge(current_def_key, ptr_key, path, span)
          }
          self.validated_raw_refs[ref_str] = ptr_key
          return ptr_key
        }
        None => ()
      }
      let segs = parse_ref_pointer(ref_str, path, span, self.budget)
      let ptr_key = make_node_key(self.current_doc_id, segs)
      if is_unguarded {
        self.record_unguarded_edge(current_def_key, ptr_key, path, span)
      }
      if self.ptr_to_name.contains(ptr_key) ||
        self.seen_def_validations.contains(ptr_key) {
        self.validated_raw_refs[ref_str] = ptr_key
        return ptr_key
      }
      let target_node = resolve_pointer_target(
        self.root,
        segs,
        ref_str,
        path,
        span,
        self.budget,
      )
      self.enqueue_def_validation(segs, target_node)
      self.validated_raw_refs[ref_str] = ptr_key
      return ptr_key
    }
    let target = self.resolve_reference(
      ref_str, is_dynamic, schema_path, path, span,
    )
    let target_ptr_key = make_node_key(target.doc_id, target.segs)
    let target_res_uri = resolve_owning_resource_in(
      self.store,
      target.doc_id,
      target.segs,
    )
    let target_scope = self.scope_stack.copy()
    if !target_scope.contains(target_res_uri) {
      target_scope.push(target_res_uri)
    }
    let bindings_key = self.compute_dynamic_bindings_key(target_scope)
    let memo_key = make_memo_key(target_ptr_key, bindings_key)
    if is_unguarded {
      self.record_unguarded_edge(current_def_key, memo_key, path, span)
    }
    if self.memo_to_name.contains(memo_key) ||
      self.seen_def_validations.contains(memo_key) ||
      (
        bindings_key.is_empty() &&
        (
          self.ptr_to_name.contains(target_ptr_key) ||
          self.seen_def_validations.contains(target_ptr_key)
        )
      ) {
      return memo_key
    }
    self.pending_def_scopes[memo_key] = target_scope
    self.pending_def_doc_ids[memo_key] = target.doc_id
    self.pending_def_vocabs[memo_key] = (target.dialect, target.vocab)
    self.enqueue_def_validation_keyed(memo_key, target.segs, target.node)
    return memo_key
  }
  if fast_single_root {
    match self.raw_ref_cache.get(ref_str) {
      Some((ptr_key, existing)) => {
        self.record_unique_ref_context(current_def_key, ptr_key, is_dynamic)
        if is_unguarded {
          self.record_unguarded_edge(current_def_key, ptr_key, path, span)
        }
        return existing
      }
      None => ()
    }
    let segs = parse_ref_pointer(ref_str, path, span, self.budget)
    let ptr_key = make_node_key(self.current_doc_id, segs)
    self.record_unique_ref_context(current_def_key, ptr_key, is_dynamic)
    if is_unguarded {
      self.record_unguarded_edge(current_def_key, ptr_key, path, span)
    }
    match self.ptr_to_name.get(ptr_key) {
      Some(existing) => {
        self.raw_ref_cache[ref_str] = (ptr_key, existing)
        return existing
      }
      None => {
        let target_node = resolve_pointer_target(
          self.root,
          segs,
          ref_str,
          path,
          span,
          self.budget,
        )
        let name = self.alloc_def_name(segs)
        self.ptr_to_name[ptr_key] = name
        self.raw_ref_cache[ref_str] = (ptr_key, name)
        self.def_queue.push({
          ptr_key,
          segs,
          doc_id: self.current_doc_id,
          dialect: self.current_dialect,
          vocab: self.current_vocab,
          cue_name: name,
          node: target_node,
          scope_stack: [],
          memo_key: ptr_key,
          bindings_key: "",
        })
        return name
      }
    }
  }
  let target = self.resolve_reference(
    ref_str, is_dynamic, schema_path, path, span,
  )
  match target.node {
    JBool(true, _) => return "_"
    JBool(false, _) => return "_|_"
    _ => ()
  }
  let target_ptr_key = make_node_key(target.doc_id, target.segs)
  let target_res_uri = resolve_owning_resource_in(
    self.store,
    target.doc_id,
    target.segs,
  )
  let target_scope = self.scope_stack.copy()
  if !target_scope.contains(target_res_uri) {
    target_scope.push(target_res_uri)
  }
  let bindings_key = self.compute_dynamic_bindings_key(target_scope)
  let memo_key = make_memo_key(target_ptr_key, bindings_key)
  self.record_unique_ref_context(current_def_key, memo_key, is_dynamic)
  if is_unguarded {
    self.record_unguarded_edge(current_def_key, memo_key, path, span)
  }
  match self.memo_to_name.get(memo_key) {
    Some(existing) => existing
    None => {
      let name = self.alloc_def_name(target.segs)
      self.memo_to_name[memo_key] = name
      if bindings_key.is_empty() && !self.ptr_to_name.contains(target_ptr_key) {
        self.ptr_to_name[target_ptr_key] = name
      }
      self.def_queue.push({
        ptr_key: target_ptr_key,
        segs: target.segs,
        doc_id: target.doc_id,
        dialect: target.dialect,
        vocab: target.vocab,
        cue_name: name,
        node: target.node,
        scope_stack: target_scope,
        memo_key,
        bindings_key,
      })
      name
    }
  }
}

///|
fn SchemaImporter::enqueue_def_validation_keyed(
  self : SchemaImporter,
  vkey : String,
  segs : Array[String],
  node : JsonNode,
) -> Unit {
  if !self.seen_def_validations.contains(vkey) {
    self.seen_def_validations[vkey] = true
    self.pending_def_validations.push((vkey, segs, node))
  }
}

///|
fn SchemaImporter::enqueue_def_validation(
  self : SchemaImporter,
  segs : Array[String],
  node : JsonNode,
) -> Unit {
  let ptr_key = make_node_key(self.current_doc_id, segs)
  self.pending_def_doc_ids[ptr_key] = self.current_doc_id
  self.pending_def_vocabs[ptr_key] = (self.current_dialect, self.current_vocab)
  self.enqueue_def_validation_keyed(ptr_key, segs, node)
}

///|
fn SchemaImporter::check_unguarded_cycles(
  self : SchemaImporter,
) -> Unit raise SchemaError {
  // 0 = unvisited, 1 = visiting (on stack), 2 = done
  let state : Map[String, Int32] = Map([])
  let keys : Array[String] = []
  for entry in self.unguarded_graph {
    keys.push(entry.0)
  }
  keys.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
  fn dfs(
    u : String,
    graph : Map[String, Array[(String, Array[String], @syntax.Span)]],
    st : Map[String, Int32],
    budget : @eval.EvalBudget,
  ) -> Unit raise SchemaError {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match budget.enter_depth() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    defer budget.leave_depth()
    st[u] = 1
    match graph.get(u) {
      Some(edges) =>
        for edge in edges {
          let (v, epath, espan) = edge
          let vst = st.get(v).unwrap_or(0)
          if vst == 1 {
            raise_schema_err(
              epath,
              CycleError,
              "unguarded cyclic $ref involving `\{v}`",
              span=espan,
            )
          } else if vst == 0 {
            dfs(v, graph, st, budget)
          }
        }
      None => ()
    }
    st[u] = 2
  }
  for k in keys {
    if state.get(k).unwrap_or(0) == 0 {
      dfs(k, self.unguarded_graph, state, self.budget)
    }
  }
  // This is the shared final static-compilation gate (JSON Schema and
  // OpenAPI). Do not let a later use of an already compiled $ref invalidate
  // the uniqueItems proof silently.
  self.check_unique_reference_contexts()
  self.check_unique_contains_context()
}

///|
fn sanitize_comment_lines(text : String) -> Array[String] {
  let out : Array[String] = []
  let cur = StringBuilder()
  let chars = text.to_array()
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '\r' {
      out.push(cur.to_string())
      cur.reset()
      if i + 1 < chars.length() && chars[i + 1] == '\n' {
        i += 2
      } else {
        i += 1
      }
    } else if ch == '\n' || ch == '\u{2028}' || ch == '\u{2029}' {
      out.push(cur.to_string())
      cur.reset()
      i += 1
    } else if ch == '\t' {
      cur.write_char(' ')
      i += 1
    } else {
      let code = ch.to_int()
      if code >= 0x20 && code != 0x7f {
        cur.write_char(ch)
      }
      i += 1
    }
  }
  out.push(cur.to_string())
  out
}

///|
fn extract_schema_doc_comments(
  node : JsonNode,
  allow_meta_data~ : Bool = true,
) -> Array[String] {
  let lines : Array[String] = []
  if !allow_meta_data {
    return lines
  }
  match node {
    JObject(_, index, _) => {
      match index.get("title") {
        Some(JString(t, _)) if !t.is_empty() =>
          for line in sanitize_comment_lines(t) {
            lines.push(line)
          }
        _ => ()
      }
      match index.get("description") {
        Some(JString(d, _)) if !d.is_empty() =>
          for line in sanitize_comment_lines(d) {
            lines.push(line)
          }
        _ => ()
      }
    }
    _ => ()
  }
  lines
}

///|
fn json_node_hash(
  node : JsonNode,
  budget : @eval.EvalBudget,
) -> Int32 raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match node {
    JNull(_) => 101
    JBool(false, _) => 102
    JBool(true, _) => 103
    JNumber(num, _) =>
      if num.is_zero() {
        104
      } else {
        let mut h = hash_mix(105, if num.negative { 1 } else { 0 })
        h = hash_string_fnv1a(h, num.sig_digits)
        hash_mix(h, num.exp10)
      }
    JString(s, _) => hash_string_fnv1a(106, s)
    JArray(elems, _) => {
      let mut h = hash_mix(107, elems.length())
      for elem in elems {
        h = hash_mix(h, json_node_hash(elem, budget))
      }
      h
    }
    JObject(entries, _, _) => {
      // Order-independent XOR/sum hash across (key, value) pairs
      let mut acc = 0
      for entry in entries {
        let kh = hash_string_fnv1a(108, entry.0)
        let vh = json_node_hash(entry.1, budget)
        acc = acc + hash_mix(kh, vh)
      }
      hash_mix(hash_mix(109, entries.length()), acc)
    }
  }
}

///|
fn json_nodes_equal(
  a : JsonNode,
  b : JsonNode,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match (a, b) {
    (JNull(_), JNull(_)) => true
    (JBool(x, _), JBool(y, _)) => x == y
    (JString(x, _), JString(y, _)) => x == y
    (JNumber(nx, _), JNumber(ny, _)) =>
      if nx.is_zero() && ny.is_zero() {
        true
      } else {
        nx.negative == ny.negative &&
        nx.sig_digits == ny.sig_digits &&
        nx.exp10 == ny.exp10
      }
    (JArray(xs, _), JArray(ys, _)) => {
      if xs.length() != ys.length() {
        return false
      }
      for i in 0..<xs.length() {
        if !json_nodes_equal(xs[i], ys[i], budget) {
          return false
        }
      }
      true
    }
    (JObject(ea, _, _), JObject(_, ib, _)) => {
      if ea.length() != ib.length() {
        return false
      }
      for entry in ea {
        match ib.get(entry.0) {
          Some(vb) => if !json_nodes_equal(entry.1, vb, budget) { return false }
          None => return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn SchemaImporter::emit_json_const_cue(
  self : SchemaImporter,
  node : JsonNode,
  path : Array[String],
  shadowed : Map[String, Bool],
) -> CueChunk raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  if self.validate_only {
    match node {
      JNull(_) | JBool(_, _) | JString(_, _) => ()
      JNumber(num, span) => {
        let _ = num.to_cue_lexeme(path, span)
      }
      JArray(elems, _) =>
        for i, elem in elems {
          let _ = self.emit_json_const_cue(
            elem,
            push_path(path, i.to_string()),
            shadowed,
          )
        }
      JObject(entries, _, _) =>
        for entry in entries {
          let _ = self.emit_json_const_cue(
            entry.1,
            push_path(path, entry.0),
            shadowed,
          )
        }
    }
    return { text: "_", prec: Atom, bytes: 0, }
  }
  match node {
    JNull(_) => self.chunk_leaf("null")
    JBool(true, _) => self.chunk_leaf("true")
    JBool(false, _) => self.chunk_leaf("false")
    JString(s, _) => {
      // Pre-check minimum escaped string length before allocating formatted text
      let min_str_bytes = utf8_string_byte_len(s).to_int64() + 2L
      let max_bytes = self.budget.limits().max_output_bytes.to_int64()
      if max_bytes < 0L ||
        self.approx_bytes > max_bytes ||
        min_str_bytes > max_bytes - self.approx_bytes {
        self.charge_output_i64(min_str_bytes)
      }
      self.chunk_leaf(format_cue_string_val(s))
    }
    JNumber(num, span) => {
      let (lex, is_int) = num.to_cue_lexeme(path, span)
      if is_int {
        self.chunk_leaf_prec(">=\{lex} & <=\{lex}", Conj)
      } else {
        self.chunk_leaf(lex)
      }
    }
    JArray(elems, _) => {
      let mut total_bytes = 2
      self.charge_output(2)
      let buf = StringBuilder()
      buf.write_char('[')
      for i, elem in elems {
        if i > 0 {
          self.charge_output(2)
          total_bytes += 2
          buf.write_string(", ")
        }
        let ec = self.emit_json_const_cue(
          elem,
          push_path(path, i.to_string()),
          shadowed,
        )
        total_bytes += ec.bytes
        buf.write_string(ec.text)
      }
      buf.write_char(']')
      { text: buf.to_string(), prec: Atom, bytes: total_bytes, }
    }
    JObject(entries, _, _) => {
      let sorted = entries.copy()
      sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
      let inner_shadowed = shadowed.copy()
      for entry in sorted {
        inner_shadowed[entry.0] = true
      }
      let buf = StringBuilder()
      let mut total_bytes = 0
      if sorted.is_empty() {
        self.charge_output(9)
        total_bytes = 9
        buf.write_string("close({})")
      } else {
        self.charge_output(10)
        total_bytes = 10
        buf.write_string("close({\n")
        for entry in sorted {
          let (k, v) = entry
          let k_label = emit_cue_field_label(k)
          let k_overhead = utf8_string_byte_len(k_label) + 4
          self.charge_output(k_overhead)
          total_bytes += k_overhead
          let vc = self.emit_json_const_cue(
            v,
            push_path(path, k),
            inner_shadowed,
          )
          total_bytes += vc.bytes
          buf.write_string(k_label)
          buf.write_string("!: ")
          buf.write_string(vc.text)
          buf.write_char('\n')
        }
        buf.write_string("})")
      }
      let s = buf.to_string()
      if shadowed.contains("close") {
        self.alloc_hoisted_def(s)
      } else {
        { text: s, prec: Atom, bytes: total_bytes, }
      }
    }
  }
}

///|
fn expect_non_neg_int_keyword(
  node : JsonNode,
  kw : String,
  path : Array[String],
) -> BigInt raise SchemaError {
  match node {
    JNumber(num, span) => {
      if num.is_negative() {
        raise_schema_err(
          path,
          InvalidArg,
          "`\{kw}` must be a non-negative integer, got `\{num.raw}`",
          span~,
        )
      }
      match num.to_exact_bigint() {
        Ok(bi) => bi
        Err(_) => {
          raise_schema_err(
            path,
            InvalidArg,
            "`\{kw}` must be a non-negative integer, got `\{num.raw}`",
            span~,
          )
          BigInt::from_int(0)
        }
      }
    }
    _ => {
      raise_schema_err(
        path,
        InvalidArg,
        "`\{kw}` must be a non-negative integer",
        span=node.span(),
      )
      BigInt::from_int(0)
    }
  }
}

///|

///|
fn is_supported_content_encoding(enc : String) -> Bool {
  match ascii_lower_string(enc) {
    "base64" | "base64url" | "7bit" => true
    _ => false
  }
}

///|
fn is_media_type_token_char(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') ||
  (ch >= '0' && ch <= '9') ||
  ch == '!' ||
  ch == '#' ||
  ch == '$' ||
  ch == '&' ||
  ch == '^' ||
  ch == '_' ||
  ch == '.' ||
  ch == '-'
}

///|
fn is_non_empty_media_type_token(s : String) -> Bool {
  if s.is_empty() {
    return false
  }
  for ch in s {
    if !is_media_type_token_char(ch) {
      return false
    }
  }
  true
}

///|
fn trim_ascii_ows(chars : Array[Char], start0 : Int32, end0 : Int32) -> String {
  let mut s = start0
  let mut e = end0
  while s < e && (chars[s] == ' ' || chars[s] == '\t') {
    s += 1
  }
  while e > s && (chars[e - 1] == ' ' || chars[e - 1] == '\t') {
    e -= 1
  }
  chars_slice_to_string(chars, s, e)
}

///|
fn is_supported_json_media_type(mt : String) -> Bool {
  let chars = mt.to_array()
  let len = chars.length()
  let mut semi_idx = -1
  for i in 0..<len {
    if chars[i] == ';' {
      if semi_idx >= 0 {
        return false
      }
      semi_idx = i
    }
  }
  let essence_end = if semi_idx >= 0 { semi_idx } else { len }
  if semi_idx >= 0 {
    let param = ascii_lower_string(trim_ascii_ows(chars, semi_idx + 1, len))
    if param != "charset=utf-8" && param != "charset=\"utf-8\"" {
      return false
    }
  }
  let essence = ascii_lower_string(trim_ascii_ows(chars, 0, essence_end))
  if essence == "application/json" {
    return true
  }
  let ech = essence.to_array()
  let elen = ech.length()
  let mut slash_idx = -1
  for i in 0..<elen {
    if ech[i] == '/' {
      if slash_idx >= 0 {
        return false
      }
      slash_idx = i
    }
  }
  if slash_idx <= 0 || slash_idx >= elen - 1 {
    return false
  }
  let mtype = chars_slice_to_string(ech, 0, slash_idx)
  let msubtype = chars_slice_to_string(ech, slash_idx + 1, elen)
  if !is_non_empty_media_type_token(mtype) {
    return false
  }
  let sub_len = msubtype.length()
  if sub_len <= 5 {
    return false
  }
  let sub_chars = msubtype.to_array()
  let suffix = chars_slice_to_string(sub_chars, sub_len - 5, sub_len)
  if suffix != "+json" {
    return false
  }
  let sub_prefix = chars_slice_to_string(sub_chars, 0, sub_len - 5)
  is_non_empty_media_type_token(sub_prefix)
}

///|
fn is_supported_schema_keyword(
  kw : String,
  dialect : JsonSchemaDialect,
  vocab~ : Draft2020VocabSet = default_draft2020_vocab_set(),
  allow_unevaluated~ : Bool = false,
  allow_content~ : Bool = false,
  allow_draft07_content~ : Bool = false,
) -> Bool {
  match kw {
    "$schema"
    | "$id"
    | "$ref"
    | "$defs"
    | "definitions"
    | "allOf"
    | "anyOf"
    | "oneOf"
    | "not"
    | "type"
    | "enum"
    | "const"
    | "multipleOf"
    | "minimum"
    | "maximum"
    | "exclusiveMinimum"
    | "exclusiveMaximum"
    | "minLength"
    | "maxLength"
    | "pattern"
    | "items"
    | "minItems"
    | "maxItems"
    | "uniqueItems"
    | "contains"
    | "properties"
    | "patternProperties"
    | "additionalProperties"
    | "propertyNames"
    | "required"
    | "minProperties"
    | "maxProperties"
    | "if"
    | "then"
    | "else"
    // Pure annotation keywords
    | "title"
    | "description"
    | "default"
    | "examples"
    | "$comment"
    | "readOnly"
    | "writeOnly"
    | "deprecated"
    | "format" => true
    "prefixItems"
    | "dependentRequired"
    | "dependentSchemas"
    | "minContains"
    | "maxContains"
    | "$anchor"
    | "$dynamicAnchor"
    | "$dynamicRef"
    | "$vocabulary" => dialect == Draft2020_12
    "unevaluatedProperties" | "unevaluatedItems" =>
      dialect == Draft2020_12 &&
      (allow_unevaluated || (vocab.is_custom && !vocab.unevaluated))
    "contentEncoding" | "contentMediaType" =>
      if dialect == Draft2020_12 {
        allow_content || (vocab.is_custom && !vocab.content)
      } else {
        allow_content && allow_draft07_content
      }
    "contentSchema" =>
      dialect == Draft2020_12 &&
      (allow_content || (vocab.is_custom && !vocab.content))
    "additionalItems" | "dependencies" => dialect == Draft07
    _ => false
  }
}

///|
fn SchemaImporter::validate_excluded_subschema(
  self : SchemaImporter,
  node : JsonNode,
  path : Array[String],
  current_def_key : String,
  shadowed : Map[String, Bool],
) -> Unit raise SchemaError {
  let prev = self.validate_only
  self.validate_only = true
  defer {
    self.validate_only = prev
  }
  let _ = self.compile_schema(
    node, path, false, current_def_key, false, shadowed,
  )
}

///|
/// Recursively scans sibling schema subtrees of a Draft-07 `$ref` object to
/// validate and enqueue all nested `definitions`/`$defs` entries, while leaving
/// sibling validation constraints ignored for CUE emission.
fn SchemaImporter::scan_draft07_ref_siblings(
  self : SchemaImporter,
  node : JsonNode,
  path : Array[String],
  skip_self_defs~ : Bool = false,
) -> Unit raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  let index = match node {
    JObject(_, idx, _) => idx
    _ => return
  }
  if !skip_self_defs {
    for def_kw in ["$defs", "definitions"] {
      match index.get(def_kw) {
        Some(JObject(def_entries, _, _)) => {
          let dpath = push_path(path, def_kw)
          let sorted_defs = def_entries.copy()
          sorted_defs.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
          for de in sorted_defs {
            self.enqueue_def_validation(push_path(dpath, de.0), de.1)
          }
        }
        Some(other) =>
          raise_schema_err(
            push_path(path, def_kw),
            InvalidArg,
            "`\{def_kw}` must be a JSON object",
            span=other.span(),
          )
        None => ()
      }
    }
  }
  for arr_kw in ["allOf", "anyOf", "oneOf"] {
    match index.get(arr_kw) {
      Some(JArray(elems, _)) => {
        let kpath = push_path(path, arr_kw)
        for i, elem in elems {
          self.scan_draft07_ref_siblings(elem, push_path(kpath, i.to_string()))
        }
      }
      _ => ()
    }
  }
  for
    single_kw in [
      "additionalProperties", "additionalItems", "not", "if", "then", "else", "contains",
      "propertyNames",
    ] {
    match index.get(single_kw) {
      Some(sub) =>
        self.scan_draft07_ref_siblings(sub, push_path(path, single_kw))
      None => ()
    }
  }
  match index.get("items") {
    Some(JArray(elems, _)) => {
      let ipath = push_path(path, "items")
      for i, elem in elems {
        self.scan_draft07_ref_siblings(elem, push_path(ipath, i.to_string()))
      }
    }
    Some(sub) => self.scan_draft07_ref_siblings(sub, push_path(path, "items"))
    None => ()
  }
  for map_kw in ["properties", "patternProperties"] {
    match index.get(map_kw) {
      Some(JObject(sub_entries, _, _)) => {
        let mpath = push_path(path, map_kw)
        let sorted = sub_entries.copy()
        sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
        for se in sorted {
          self.scan_draft07_ref_siblings(se.1, push_path(mpath, se.0))
        }
      }
      _ => ()
    }
  }
  match index.get("dependencies") {
    Some(JObject(dep_entries, _, _)) => {
      let dpath = push_path(path, "dependencies")
      let sorted = dep_entries.copy()
      sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
      for de in sorted {
        match de.1 {
          JObject(_, _, _) | JBool(_, _) =>
            self.scan_draft07_ref_siblings(de.1, push_path(dpath, de.0))
          _ => ()
        }
      }
    }
    _ => ()
  }
}

///|
fn SchemaImporter::compile_schema(
  self : SchemaImporter,
  node : JsonNode,
  path : Array[String],
  is_root : Bool,
  current_def_key : String,
  is_unguarded : Bool,
  shadowed : Map[String, Bool],
  unique_external~ : Bool = false,
) -> CueChunk raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  let mut pushed_scope = false
  if self.resources_indexed {
    let cur_res_uri = self.resolve_owning_resource(path)
    if !self.scope_stack.contains(cur_res_uri) {
      self.scope_stack.push(cur_res_uri)
      pushed_scope = true
    }
  }
  defer (if pushed_scope { let _ = self.scope_stack.pop() })
  let (entries, index) = match node {
    JBool(true, _) => return self.chunk_leaf("_")
    JBool(false, _) => return self.chunk_leaf("_|_")
    JObject(es, idx, _) => (es, idx)
    _ => {
      raise_schema_err(
        path,
        InvalidArg,
        "schema must be a JSON object or boolean",
        span=node.span(),
      )
      ([], Map([]))
    }
  }
  // Validate $schema if present on subschema and scope dialect/vocab
  let saved_dialect = self.current_dialect
  let saved_vocab = self.current_vocab
  defer {
    self.current_dialect = saved_dialect
    self.current_vocab = saved_vocab
  }
  match index.get("$schema") {
    Some(JString(uri, sp)) => {
      let cur_base : ParsedUri? = if !is_root && self.resources_indexed {
        let cur_res_uri = self.resolve_owning_resource(path)
        match self.store.resources.get(cur_res_uri) {
          Some(r) => Some(r.parsed_base)
          None => None
        }
      } else {
        None
      }
      let (d, v) = resolve_dialect_and_vocab_in(
        self.store,
        uri,
        push_path(path, "$schema"),
        sp,
        self.budget,
        [],
        base_uri=cur_base,
      )
      if !is_root && d != self.current_dialect && !index.contains("$id") {
        raise_schema_err(
          push_path(path, "$schema"),
          InvalidArg,
          "nested schema dialect `\{uri}` conflicts with root dialect",
          span=sp,
        )
      }
      self.current_dialect = d
      self.current_vocab = v
    }
    Some(other) =>
      raise_schema_err(
        push_path(path, "$schema"),
        InvalidArg,
        "`$schema` must be a string",
        span=other.span(),
      )
    None => ()
  }
  let saved_unique_overlay = self.unique_overlay
  defer {
    self.unique_overlay = saved_unique_overlay
  }
  if !self.validate_only && !self.direct_eval_mode {
    self.unique_overlay = saved_unique_overlay ||
      unique_external ||
      unique_same_value_overlay(
        entries,
        index,
        self.current_dialect,
        self.current_vocab,
      )
  }
  // Validate $id when resources were not indexed upfront (e.g. OpenAPI wrapper)
  if !self.resources_indexed {
    match index.get("$id") {
      Some(JString(id_str, sp)) =>
        if !is_root {
          raise_schema_err(
            push_path(path, "$id"),
            InvalidArg,
            "`$id` in subschemas is not supported (base URI scoping is unsupported)",
            span=sp,
          )
        } else if !id_str.is_empty() && id_str != "#" {
          raise_schema_err(
            push_path(path, "$id"),
            InvalidArg,
            "base-changing `$id` `\{id_str}` is not supported",
            span=sp,
          )
        }
      Some(other) =>
        raise_schema_err(
          push_path(path, "$id"),
          InvalidArg,
          "`$id` must be a string",
          span=other.span(),
        )
      None => ()
    }
  }
  // Always validate `$defs` / `definitions` container shape and enqueue every
  // entry for validation (even when unreferenced or alongside a Draft-07 `$ref`).
  if self.current_vocab.core {
    for def_kw in ["$defs", "definitions"] {
      match index.get(def_kw) {
        Some(JObject(def_entries, _, _)) => {
          let dpath = push_path(path, def_kw)
          let sorted_defs = def_entries.copy()
          sorted_defs.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
          for de in sorted_defs {
            self.enqueue_def_validation(push_path(dpath, de.0), de.1)
          }
        }
        Some(other) =>
          raise_schema_err(
            push_path(path, def_kw),
            InvalidArg,
            "`\{def_kw}` must be a JSON object",
            span=other.span(),
          )
        None => ()
      }
    }
  }
  // Draft-07: $ref ignores all sibling validation keywords for emission,
  // while still scanning sibling subtrees to enqueue nested `$defs`/`definitions`.
  match index.get("$ref") {
    Some(JString(ref_str, sp)) if self.current_dialect == Draft07 => {
      self.scan_draft07_ref_siblings(node, path, skip_self_defs=true)
      let ref_name = self.register_ref(
        ref_str,
        push_path(path, "$ref"),
        sp,
        current_def_key,
        is_unguarded,
        schema_path=path,
        is_dynamic=false,
      )
      return self.chunk_leaf(ref_name)
    }
    Some(other) if self.current_dialect == Draft07 =>
      raise_schema_err(
        push_path(path, "$ref"),
        InvalidArg,
        "`$ref` must be a string",
        span=other.span(),
      )
    _ => ()
  }
  // Validate every keyword against strict allowlist + annotation value types
  for entry in entries {
    let (kw, kw_val) = entry
    let kw_path = push_path(path, kw)
    if !(kw == "nullable" && self.allow_openapi_nullable) &&
      !is_supported_schema_keyword(
        kw,
        self.current_dialect,
        vocab=self.current_vocab,
        allow_unevaluated=self.allow_unevaluated,
        allow_content=self.allow_content,
        allow_draft07_content=self.allow_draft07_content &&
          self.store.allow_draft07_content,
      ) {
      let detail = match kw {
        "prefixItems"
        | "dependentRequired"
        | "dependentSchemas"
        | "minContains"
        | "maxContains"
        | "$anchor"
        | "$dynamicAnchor"
        | "$dynamicRef"
        | "$vocabulary" =>
          "`\{kw}` is a Draft 2020-12 keyword and is not supported in Draft-07"
        "unevaluatedProperties" | "unevaluatedItems" =>
          if self.current_dialect == Draft07 {
            "`\{kw}` is a Draft 2020-12 keyword and is not supported in Draft-07"
          } else {
            "lossless static CUE AST conversion of `\{kw}` is unsupported; use direct validation (`@cuesmith.vet_json_schema` or `cuesmith vet --schema-format json-schema`)"
          }
        "contentSchema" =>
          if self.current_dialect == Draft07 {
            "`contentSchema` is a Draft 2020-12 keyword and is not supported in Draft-07"
          } else {
            "lossless static CUE AST conversion of `\{kw}` is unsupported (CUE AST cannot preserve JSON Schema content annotations or optional content decoding/validation semantics); use direct validation (`@cuesmith.vet_json_schema` or `cuesmith vet --schema-format json-schema`, optionally with `--content-assertion`)"
          }
        "contentEncoding" | "contentMediaType" =>
          if self.current_dialect == Draft07 {
            if self.allow_content {
              "unsupported JSON Schema keyword `\{kw}`"
            } else {
              "lossless static CUE AST conversion of `\{kw}` is unsupported; use direct validation with `--content-assertion` (`@cuesmith.vet_json_schema(..., assert_content=true)`)"
            }
          } else {
            "lossless static CUE AST conversion of `\{kw}` is unsupported (CUE AST cannot preserve JSON Schema content annotations or optional content decoding/validation semantics); use direct validation (`@cuesmith.vet_json_schema` or `cuesmith vet --schema-format json-schema`, optionally with `--content-assertion`)"
          }
        "additionalItems" | "dependencies" =>
          "`\{kw}` is a Draft-07 keyword and is not supported in Draft 2020-12"
        _ => "unsupported JSON Schema keyword `\{kw}`"
      }
      raise_schema_err(kw_path, InvalidArg, detail, span=kw_val.span())
    }
    match kw {
      "$comment" =>
        match kw_val {
          JString(_, _) => ()
          _ =>
            raise_schema_err(
              kw_path,
              InvalidArg,
              "`\{kw}` annotation must be a string",
              span=kw_val.span(),
            )
        }
      "title" | "description" =>
        if self.current_vocab.meta_data {
          match kw_val {
            JString(_, _) => ()
            _ =>
              raise_schema_err(
                kw_path,
                InvalidArg,
                "`\{kw}` annotation must be a string",
                span=kw_val.span(),
              )
          }
        }
      "format" =>
        if self.current_vocab.format_annotation ||
          self.current_vocab.format_assertion {
          match kw_val {
            JString(_, fmt_sp) =>
              if !self.direct_eval_mode && self.current_vocab.format_assertion {
                raise_schema_err(
                  kw_path,
                  InvalidArg,
                  "lossless static CUE AST conversion of `format` under `vocab/format-assertion` is unsupported; use direct validation (`@cuesmith.vet_json_schema` or `cuesmith vet --schema-format json-schema`)",
                  span=fmt_sp,
                )
              }
            _ =>
              raise_schema_err(
                kw_path,
                InvalidArg,
                "`\{kw}` annotation must be a string",
                span=kw_val.span(),
              )
          }
        }
      "readOnly" | "writeOnly" | "deprecated" =>
        if self.current_vocab.meta_data {
          match kw_val {
            JBool(_, _) => ()
            _ =>
              raise_schema_err(
                kw_path,
                InvalidArg,
                "`\{kw}` annotation must be a boolean",
                span=kw_val.span(),
              )
          }
        }
      "examples" =>
        if self.current_vocab.meta_data {
          match kw_val {
            JArray(_, _) => ()
            _ =>
              raise_schema_err(
                kw_path,
                InvalidArg,
                "`examples` annotation must be an array",
                span=kw_val.span(),
              )
          }
        }
      "$defs" | "definitions" => () // already validated above
      "$vocabulary" =>
        match kw_val {
          JObject(vocab_entries, _, _) =>
            for ve in vocab_entries {
              match self.budget.consume_step() {
                Err(e) =>
                  raise SchemaError(
                    @eval.CueError::new(ResourceLimit, e.message()),
                  )
                Ok(_) => ()
              }
              let (vocab_uri, vocab_req) = ve
              let vpath = push_path(kw_path, vocab_uri)
              let parsed_vocab = parse_uri_ref(
                vocab_uri,
                vpath,
                kw_val.span(),
                self.budget,
              )
              if parsed_vocab.scheme is None {
                raise_schema_err(
                  vpath,
                  InvalidArg,
                  "`$vocabulary` key `\{vocab_uri}` must be a valid URI with a scheme",
                  span=kw_val.span(),
                )
              }
              match vocab_req {
                JBool(_, _) => ()
                _ =>
                  raise_schema_err(
                    vpath,
                    InvalidArg,
                    "`$vocabulary` entry `\{vocab_uri}` value must be a boolean",
                    span=vocab_req.span(),
                  )
              }
            }
          _ =>
            raise_schema_err(
              kw_path,
              InvalidArg,
              "`$vocabulary` must be a JSON object",
              span=kw_val.span(),
            )
        }
      "nullable" if self.allow_openapi_nullable =>
        match kw_val {
          JBool(_, _) => ()
          _ =>
            raise_schema_err(
              kw_path,
              InvalidArg,
              "`nullable` must be a boolean",
              span=kw_val.span(),
            )
        }
      "contentEncoding" =>
        if self.current_vocab.content {
          match kw_val {
            JString(enc_str, sp) =>
              if self.assert_content && !is_supported_content_encoding(enc_str) {
                raise_schema_err(
                  kw_path,
                  InvalidArg,
                  "unsupported `contentEncoding` `\{enc_str}` (supported: base64, base64url, 7bit)",
                  span=sp,
                )
              }
            _ =>
              raise_schema_err(
                kw_path,
                InvalidArg,
                "`contentEncoding` must be a string",
                span=kw_val.span(),
              )
          }
        }
      "contentMediaType" =>
        if self.current_vocab.content {
          match kw_val {
            JString(mt_str, sp) =>
              if self.assert_content && !is_supported_json_media_type(mt_str) {
                raise_schema_err(
                  kw_path,
                  InvalidArg,
                  "unsupported `contentMediaType` `\{mt_str}` (supported: application/json or <type>/<subtype>+json with optional `; charset=utf-8`)",
                  span=sp,
                )
              }
            _ =>
              raise_schema_err(
                kw_path,
                InvalidArg,
                "`contentMediaType` must be a string",
                span=kw_val.span(),
              )
          }
        }
      _ => ()
    }
  }
  // 1. Parse `type` keyword -> allowed JSON type set
  let mut allow_null = true
  let mut allow_bool = true
  let mut num_mode : NumTypeMode = NumAny
  let mut allow_string = true
  let mut allow_array = true
  let mut allow_object = true
  let mut has_type_kw = false
  let num_parts : Array[CueChunk] = []
  let mut has_num_kw = false
  let mut multiple_of_lex : (String, Bool)? = None
  let str_parts : Array[CueChunk] = []
  let mut has_str_kw = false
  if self.current_vocab.validation {
    match index.get("type") {
      Some(type_node) => {
        has_type_kw = true
        allow_null = false
        allow_bool = false
        num_mode = NumNone
        allow_string = false
        allow_array = false
        allow_object = false
        let type_path = push_path(path, "type")
        fn apply_type_name(
          name : String,
          sp : @syntax.Span,
          tpath : Array[String],
        ) -> Unit raise SchemaError {
          match name {
            "null" => allow_null = true
            "boolean" => allow_bool = true
            "integer" => if num_mode == NumNone { num_mode = NumInteger }
            "number" => num_mode = NumAny
            "string" => allow_string = true
            "array" => allow_array = true
            "object" => allow_object = true
            _ =>
              raise_schema_err(
                tpath,
                InvalidArg,
                "invalid JSON Schema type `\{name}`",
                span=sp,
              )
          }
        }
        match type_node {
          JString(name, sp) => apply_type_name(name, sp, type_path)
          JArray(items, sp) => {
            if items.is_empty() {
              raise_schema_err(
                type_path,
                InvalidArg,
                "`type` array must not be empty",
                span=sp,
              )
            }
            let seen_types : Map[String, Bool] = Map([])
            for i, item in items {
              let ipath = push_path(type_path, i.to_string())
              match item {
                JString(name, isp) => {
                  if seen_types.contains(name) {
                    raise_schema_err(
                      ipath,
                      InvalidArg,
                      "duplicate type `\{name}` in `type` array",
                      span=isp,
                    )
                  }
                  seen_types[name] = true
                  apply_type_name(name, isp, ipath)
                }
                _ =>
                  raise_schema_err(
                    ipath,
                    InvalidArg,
                    "`type` array elements must be strings",
                    span=item.span(),
                  )
              }
            }
          }
          _ =>
            raise_schema_err(
              type_path,
              InvalidArg,
              "`type` must be a string or non-empty array of unique strings",
              span=type_node.span(),
            )
        }
        if has_type_kw && self.allow_openapi_nullable {
          match index.get("nullable") {
            Some(JBool(true, _)) => allow_null = true
            _ => ()
          }
        }
      }
      None => ()
    }
    // 2. Parse & validate numeric keywords (always validate even if number disallowed)
    let num_kw_specs : Array[(String, String)] = [
      ("minimum", ">="),
      ("exclusiveMinimum", ">"),
      ("maximum", "<="),
      ("exclusiveMaximum", "<"),
    ]
    for spec in num_kw_specs {
      let (kw, op) = spec
      match index.get(kw) {
        Some(JNumber(num, sp)) => {
          has_num_kw = true
          let (lex, _) = num.to_cue_lexeme(push_path(path, kw), sp)
          if !self.validate_only && num_mode != NumNone {
            num_parts.push(self.chunk_leaf("\{op}\{lex}"))
          }
        }
        Some(other) =>
          raise_schema_err(
            push_path(path, kw),
            InvalidArg,
            "`\{kw}` must be a number",
            span=other.span(),
          )
        None => ()
      }
    }
    match index.get("multipleOf") {
      Some(JNumber(num, sp)) => {
        let mpath = push_path(path, "multipleOf")
        if num.is_zero() || num.is_negative() {
          raise_schema_err(
            mpath,
            InvalidArg,
            "`multipleOf` must be strictly greater than 0, got `\{num.raw}`",
            span=sp,
          )
        }
        let (lex, is_int) = num.to_cue_lexeme(mpath, sp)
        has_num_kw = true
        multiple_of_lex = Some((lex, is_int))
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "multipleOf"),
          InvalidArg,
          "`multipleOf` must be a positive number",
          span=other.span(),
        )
      None => ()
    }
    // 3. Parse & validate string keywords
    match index.get("minLength") {
      Some(n) => {
        let v = expect_non_neg_int_keyword(
          n,
          "minLength",
          push_path(path, "minLength"),
        )
        has_str_kw = true
        if !self.validate_only && allow_string && v > BigInt::from_int(0) {
          let s_pkg = self.pkg_ident("strings")
          str_parts.push(self.chunk_leaf("\{s_pkg}.MinRunes(\{v})"))
        }
      }
      None => ()
    }
    match index.get("maxLength") {
      Some(n) => {
        let v = expect_non_neg_int_keyword(
          n,
          "maxLength",
          push_path(path, "maxLength"),
        )
        has_str_kw = true
        if !self.validate_only && allow_string {
          let s_pkg = self.pkg_ident("strings")
          str_parts.push(self.chunk_leaf("\{s_pkg}.MaxRunes(\{v})"))
        }
      }
      None => ()
    }
    match index.get("pattern") {
      Some(JString(pat, sp)) => {
        let re2_pat = import_portable_regex(
          pat,
          push_path(path, "pattern"),
          self.budget,
          span=sp,
        )
        has_str_kw = true
        if !self.validate_only && allow_string {
          str_parts.push(self.chunk_leaf("=~\{format_cue_string_val(re2_pat)}"))
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "pattern"),
          InvalidArg,
          "`pattern` must be a string",
          span=other.span(),
        )
      None => ()
    }
  }
  // 4. Parse & validate array keywords
  let mut has_arr_kw = false
  let min_items_opt : BigInt? = if self.current_vocab.validation {
    match index.get("minItems") {
      Some(n) => {
        has_arr_kw = true
        Some(
          expect_non_neg_int_keyword(n, "minItems", push_path(path, "minItems")),
        )
      }
      None => None
    }
  } else {
    None
  }
  let max_items_opt : BigInt? = if self.current_vocab.validation {
    match index.get("maxItems") {
      Some(n) => {
        has_arr_kw = true
        Some(
          expect_non_neg_int_keyword(n, "maxItems", push_path(path, "maxItems")),
        )
      }
      None => None
    }
  } else {
    None
  }
  let mut unique_items = false
  if self.current_vocab.validation {
    match index.get("uniqueItems") {
      Some(JBool(b, _)) => {
        has_arr_kw = true
        unique_items = b
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "uniqueItems"),
          InvalidArg,
          "`uniqueItems` must be a boolean",
          span=other.span(),
        )
      None => ()
    }
  }
  let contains_node_opt : (JsonNode, Array[String])? = if self.current_vocab.applicator {
    match index.get("contains") {
      Some(cnode) => {
        let cpath = push_path(path, "contains")
        match cnode {
          JBool(_, _) | JObject(_, _, _) => {
            has_arr_kw = true
            Some((cnode, cpath))
          }
          _ => {
            raise_schema_err(
              cpath,
              InvalidArg,
              "`contains` must be a schema object or boolean",
              span=cnode.span(),
            )
            None
          }
        }
      }
      None => None
    }
  } else {
    None
  }
  let min_contains_opt : BigInt? = if self.current_vocab.validation &&
    self.current_dialect == Draft2020_12 {
    match index.get("minContains") {
      Some(n) => {
        let v = expect_non_neg_int_keyword(
          n,
          "minContains",
          push_path(path, "minContains"),
        )
        if contains_node_opt is Some(_) {
          has_arr_kw = true
        }
        Some(v)
      }
      None => None
    }
  } else {
    None
  }
  let max_contains_opt : BigInt? = if self.current_vocab.validation &&
    self.current_dialect == Draft2020_12 {
    match index.get("maxContains") {
      Some(n) => {
        let v = expect_non_neg_int_keyword(
          n,
          "maxContains",
          push_path(path, "maxContains"),
        )
        if contains_node_opt is Some(_) {
          has_arr_kw = true
        }
        Some(v)
      }
      None => None
    }
  } else {
    None
  }
  let prefix_items_nodes : Array[(JsonNode, Array[String])] = []
  let mut is_tuple_mode = false
  let mut single_items_node : (JsonNode, Array[String])? = None
  let mut tail_schema_node : (JsonNode, Array[String])? = None
  let mut ignored_addl_items_node : (JsonNode, Array[String])? = None
  if self.current_vocab.applicator {
    if self.current_dialect == Draft2020_12 {
      match index.get("prefixItems") {
        Some(JArray(elems, sp)) => {
          let ppath = push_path(path, "prefixItems")
          if elems.is_empty() {
            raise_schema_err(
              ppath,
              InvalidArg,
              "`prefixItems` must be a non-empty array",
              span=sp,
            )
          }
          has_arr_kw = true
          is_tuple_mode = true
          for i, elem in elems {
            prefix_items_nodes.push((elem, push_path(ppath, i.to_string())))
          }
        }
        Some(other) =>
          raise_schema_err(
            push_path(path, "prefixItems"),
            InvalidArg,
            "`prefixItems` must be a non-empty array of schemas",
            span=other.span(),
          )
        None => ()
      }
      match index.get("items") {
        Some(items_node) => {
          let ipath = push_path(path, "items")
          match items_node {
            JBool(_, _) | JObject(_, _, _) => {
              has_arr_kw = true
              if is_tuple_mode {
                tail_schema_node = Some((items_node, ipath))
              } else {
                single_items_node = Some((items_node, ipath))
              }
            }
            _ =>
              raise_schema_err(
                ipath,
                InvalidArg,
                "in Draft 2020-12 `items` must be a schema object or boolean (use `prefixItems` for tuple schemas)",
                span=items_node.span(),
              )
          }
        }
        None => ()
      }
    } else {
      // Draft-07
      match index.get("items") {
        Some(JArray(elems, sp)) => {
          let ipath = push_path(path, "items")
          if elems.is_empty() {
            raise_schema_err(
              ipath,
              InvalidArg,
              "in Draft-07 array `items` must not be empty",
              span=sp,
            )
          }
          has_arr_kw = true
          is_tuple_mode = true
          for i, elem in elems {
            prefix_items_nodes.push((elem, push_path(ipath, i.to_string())))
          }
        }
        Some(items_node) => {
          let ipath = push_path(path, "items")
          match items_node {
            JBool(_, _) | JObject(_, _, _) => {
              has_arr_kw = true
              single_items_node = Some((items_node, ipath))
            }
            _ =>
              raise_schema_err(
                ipath,
                InvalidArg,
                "`items` must be a schema or array of schemas",
                span=items_node.span(),
              )
          }
        }
        None => ()
      }
      match index.get("additionalItems") {
        Some(addl_node) => {
          let apath = push_path(path, "additionalItems")
          match addl_node {
            JBool(_, _) | JObject(_, _, _) =>
              if is_tuple_mode {
                has_arr_kw = true
                tail_schema_node = Some((addl_node, apath))
              } else {
                ignored_addl_items_node = Some((addl_node, apath))
              }
            _ =>
              raise_schema_err(
                apath,
                InvalidArg,
                "`additionalItems` must be a schema object or boolean",
                span=addl_node.span(),
              )
          }
        }
        None => ()
      }
    }
  }
  // 5. Parse & validate object keywords
  let mut has_obj_kw = false
  let prop_entries : Array[(String, JsonNode)] = []
  let prop_set : Map[String, Bool] = Map([])
  let pat_prop_entries : Array[(String, String, JsonNode)] = []
  let mut addl_props_node : JsonNode? = None
  let mut prop_names_node_opt : (JsonNode, Array[String])? = None
  if self.current_vocab.applicator {
    match index.get("properties") {
      Some(JObject(props, _, _)) => {
        has_obj_kw = true
        let sorted = props.copy()
        sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
        for pe in sorted {
          prop_entries.push(pe)
          prop_set[pe.0] = true
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "properties"),
          InvalidArg,
          "`properties` must be a JSON object",
          span=other.span(),
        )
      None => ()
    }
    match index.get("patternProperties") {
      Some(JObject(pprops, _, _)) => {
        has_obj_kw = true
        let ppath = push_path(path, "patternProperties")
        let sorted = pprops.copy()
        sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
        for pe in sorted {
          let (raw_pat, pnode) = pe
          let re2_pat = import_portable_regex(
            raw_pat,
            push_path(ppath, raw_pat),
            self.budget,
            span=pnode.span(),
          )
          pat_prop_entries.push((raw_pat, re2_pat, pnode))
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "patternProperties"),
          InvalidArg,
          "`patternProperties` must be a JSON object",
          span=other.span(),
        )
      None => ()
    }
    addl_props_node = match index.get("additionalProperties") {
      Some(ap_node) => {
        match ap_node {
          JBool(_, _) | JObject(_, _, _) => ()
          _ =>
            raise_schema_err(
              push_path(path, "additionalProperties"),
              InvalidArg,
              "`additionalProperties` must be a schema object or boolean",
              span=ap_node.span(),
            )
        }
        has_obj_kw = true
        Some(ap_node)
      }
      None => None
    }
    prop_names_node_opt = match index.get("propertyNames") {
      Some(pn_node) => {
        let pn_path = push_path(path, "propertyNames")
        match pn_node {
          JBool(_, _) | JObject(_, _, _) => {
            has_obj_kw = true
            Some((pn_node, pn_path))
          }
          _ => {
            raise_schema_err(
              pn_path,
              InvalidArg,
              "`propertyNames` must be a schema object or boolean",
              span=pn_node.span(),
            )
            None
          }
        }
      }
      None => None
    }
  }
  let req_keys : Array[String] = []
  let req_set : Map[String, Bool] = Map([])
  if self.current_vocab.validation {
    match index.get("required") {
      Some(JArray(elems, _)) => {
        has_obj_kw = true
        let rpath = push_path(path, "required")
        for i, elem in elems {
          let ipath = push_path(rpath, i.to_string())
          match elem {
            JString(k, sp) => {
              if req_set.contains(k) {
                raise_schema_err(
                  ipath,
                  InvalidArg,
                  "duplicate property `\{k}` in `required` array",
                  span=sp,
                )
              }
              req_set[k] = true
              req_keys.push(k)
            }
            _ =>
              raise_schema_err(
                ipath,
                InvalidArg,
                "`required` array elements must be strings",
                span=elem.span(),
              )
          }
        }
        req_keys.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "required"),
          InvalidArg,
          "`required` must be an array of unique strings",
          span=other.span(),
        )
      None => ()
    }
  }
  let min_props_opt : BigInt? = if self.current_vocab.validation {
    match index.get("minProperties") {
      Some(n) => {
        has_obj_kw = true
        Some(
          expect_non_neg_int_keyword(
            n,
            "minProperties",
            push_path(path, "minProperties"),
          ),
        )
      }
      None => None
    }
  } else {
    None
  }
  let max_props_opt : BigInt? = if self.current_vocab.validation {
    match index.get("maxProperties") {
      Some(n) => {
        has_obj_kw = true
        Some(
          expect_non_neg_int_keyword(
            n,
            "maxProperties",
            push_path(path, "maxProperties"),
          ),
        )
      }
      None => None
    }
  } else {
    None
  }
  let dep_req_entries : Array[(String, Array[String])] = []
  let dep_schema_entries : Array[(String, JsonNode, Array[String])] = []
  fn parse_dep_req_array(
    elems : Array[JsonNode],
    epath : Array[String],
    kw_name : String,
  ) -> Array[String] raise SchemaError {
    let seen : Map[String, Bool] = Map([])
    let keys : Array[String] = []
    for i, elem in elems {
      let ipath = push_path(epath, i.to_string())
      match elem {
        JString(k, sp) => {
          if seen.contains(k) {
            raise_schema_err(
              ipath,
              InvalidArg,
              "duplicate property `\{k}` in `\{kw_name}` array",
              span=sp,
            )
          }
          seen[k] = true
          keys.push(k)
        }
        _ =>
          raise_schema_err(
            ipath,
            InvalidArg,
            "`\{kw_name}` array elements must be strings",
            span=elem.span(),
          )
      }
    }
    keys.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
    keys
  }
  if self.current_dialect == Draft2020_12 {
    if self.current_vocab.validation {
      match index.get("dependentRequired") {
        Some(JObject(deps, _, _)) => {
          has_obj_kw = true
          let dpath = push_path(path, "dependentRequired")
          let sorted = deps.copy()
          sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
          for de in sorted {
            let (trigger, val) = de
            let tpath = push_path(dpath, trigger)
            match val {
              JArray(elems, _) =>
                dep_req_entries.push(
                  (
                    trigger,
                    parse_dep_req_array(elems, tpath, "dependentRequired"),
                  ),
                )
              _ =>
                raise_schema_err(
                  tpath,
                  InvalidArg,
                  "`dependentRequired` property values must be arrays of unique strings",
                  span=val.span(),
                )
            }
          }
        }
        Some(other) =>
          raise_schema_err(
            push_path(path, "dependentRequired"),
            InvalidArg,
            "`dependentRequired` must be a JSON object",
            span=other.span(),
          )
        None => ()
      }
    }
    if self.current_vocab.applicator {
      match index.get("dependentSchemas") {
        Some(JObject(deps, _, _)) => {
          has_obj_kw = true
          let dpath = push_path(path, "dependentSchemas")
          let sorted = deps.copy()
          sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
          for de in sorted {
            let (trigger, val) = de
            let tpath = push_path(dpath, trigger)
            match val {
              JBool(_, _) | JObject(_, _, _) =>
                dep_schema_entries.push((trigger, val, tpath))
              _ =>
                raise_schema_err(
                  tpath,
                  InvalidArg,
                  "`dependentSchemas` property values must be schema objects or booleans",
                  span=val.span(),
                )
            }
          }
        }
        Some(other) =>
          raise_schema_err(
            push_path(path, "dependentSchemas"),
            InvalidArg,
            "`dependentSchemas` must be a JSON object",
            span=other.span(),
          )
        None => ()
      }
    }
  } else {
    match index.get("dependencies") {
      Some(JObject(deps, _, _)) => {
        has_obj_kw = true
        let dpath = push_path(path, "dependencies")
        let sorted = deps.copy()
        sorted.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
        for de in sorted {
          let (trigger, val) = de
          let tpath = push_path(dpath, trigger)
          match val {
            JArray(elems, _) =>
              dep_req_entries.push(
                (trigger, parse_dep_req_array(elems, tpath, "dependencies")),
              )
            JBool(_, _) | JObject(_, _, _) =>
              dep_schema_entries.push((trigger, val, tpath))
            _ =>
              raise_schema_err(
                tpath,
                InvalidArg,
                "`dependencies` property values must be a schema or an array of unique strings",
                span=val.span(),
              )
          }
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "dependencies"),
          InvalidArg,
          "`dependencies` must be a JSON object",
          span=other.span(),
        )
      None => ()
    }
  }
  // 6. Build each active type branch. Excluded type branches are validated
  // strictly in `validate_only = true` mode (no CUE string building, no output
  // byte charging, no import/def pollution).
  let compiled_prefix : Array[CueChunk] = []
  let mut compiled_single_items : CueChunk? = None
  let mut compiled_tail : (Bool, CueChunk?) = (true, None)
  let mut compiled_contains : CueChunk? = None
  if allow_array {
    for pair in prefix_items_nodes {
      let (pnode, ppath) = pair
      compiled_prefix.push(
        self.compile_schema(
          pnode, ppath, false, current_def_key, false, shadowed,
        ),
      )
    }
    compiled_single_items = match single_items_node {
      Some((inode, ipath)) =>
        match inode {
          JBool(true, _) => None
          JBool(false, _) => Some(self.chunk_leaf("_|_"))
          _ =>
            Some(
              self.compile_schema(
                inode, ipath, false, current_def_key, false, shadowed,
              ),
            )
        }
      None => None
    }
    compiled_tail = match tail_schema_node {
      None => (true, None) // open unconstrained tail
      Some((JBool(true, _), _)) => (true, None)
      Some((JBool(false, _), _)) => (false, None) // closed tuple
      Some((tnode, tpath)) =>
        (
          true,
          Some(
            self.compile_schema(
              tnode, tpath, false, current_def_key, false, shadowed,
            ),
          ),
        )
    }
    compiled_contains = match contains_node_opt {
      None => None
      Some((JBool(true, _), _)) => Some(self.chunk_leaf("_"))
      Some((JBool(false, _), _)) => Some(self.chunk_leaf("_|_"))
      Some((cnode, cpath)) =>
        Some(
          self.compile_schema(
            cnode,
            cpath,
            false,
            current_def_key,
            false,
            shadowed,
            unique_external=true,
          ),
        )
    }
  } else {
    for pair in prefix_items_nodes {
      let (pnode, ppath) = pair
      self.validate_excluded_subschema(pnode, ppath, current_def_key, shadowed)
    }
    match single_items_node {
      Some((inode, ipath)) =>
        self.validate_excluded_subschema(
          inode, ipath, current_def_key, shadowed,
        )
      None => ()
    }
    match tail_schema_node {
      Some((tnode, tpath)) =>
        self.validate_excluded_subschema(
          tnode, tpath, current_def_key, shadowed,
        )
      None => ()
    }
    match contains_node_opt {
      Some((cnode, cpath)) =>
        self.validate_excluded_subschema(
          cnode, cpath, current_def_key, shadowed,
        )
      None => ()
    }
  }
  match ignored_addl_items_node {
    Some((anode, apath)) =>
      self.validate_excluded_subschema(anode, apath, current_def_key, shadowed)
    None => ()
  }
  // Prepare inner shadowed map for object body
  let obj_shadowed = shadowed.copy()
  for pe in prop_entries {
    obj_shadowed[pe.0] = true
  }
  for rk in req_keys {
    obj_shadowed[rk] = true
  }
  let compiled_props : Array[(String, CueChunk, Array[String])] = []
  let compiled_pat_props : Array[(String, CueChunk)] = []
  let mut compiled_addl_props : CueChunk? = None
  let mut compiled_prop_names : CueChunk? = None
  let compiled_dep_schemas : Array[(String, CueChunk)] = []
  let pbase = push_path(path, "properties")
  let ppbase = push_path(path, "patternProperties")
  if allow_object {
    for pe in prop_entries {
      let (k, pnode) = pe
      let pc = self.compile_schema(
        pnode,
        push_path(pbase, k),
        false,
        current_def_key,
        false,
        obj_shadowed,
      )
      let comments = extract_schema_doc_comments(
        pnode,
        allow_meta_data=self.current_vocab.meta_data,
      )
      compiled_props.push((k, pc, comments))
    }
    for pe in pat_prop_entries {
      let (raw_pat, re2_pat, pnode) = pe
      let pc = self.compile_schema(
        pnode,
        push_path(ppbase, raw_pat),
        false,
        current_def_key,
        false,
        obj_shadowed,
      )
      compiled_pat_props.push((re2_pat, pc))
    }
    compiled_addl_props = match addl_props_node {
      None | Some(JBool(true, _)) | Some(JBool(false, _)) => None
      Some(ap_node) =>
        Some(
          self.compile_schema(
            ap_node,
            push_path(path, "additionalProperties"),
            false,
            current_def_key,
            false,
            obj_shadowed,
          ),
        )
    }
    compiled_prop_names = match prop_names_node_opt {
      None => None
      Some((JBool(true, _), _)) => None
      Some((JBool(false, _), _)) => Some(self.chunk_leaf("_|_"))
      Some((pn_node, pn_path)) => {
        let pn_shadow : Map[String, Bool] = if shadowed.contains("close") {
          let empty : Map[String, Bool] = Map([])
          empty
        } else {
          shadowed
        }
        Some(
          self.compile_schema(
            pn_node, pn_path, false, current_def_key, true, pn_shadow,
          ),
        )
      }
    }
    for de in dep_schema_entries {
      let (trigger, dnode, dpath) = de
      match dnode {
        JBool(true, _) => ()
        JBool(false, _) =>
          compiled_dep_schemas.push((trigger, self.chunk_leaf("_|_")))
        _ => {
          let dc = self.compile_schema(
            dnode, dpath, false, current_def_key, is_unguarded, shadowed,
          )
          compiled_dep_schemas.push((trigger, dc))
        }
      }
    }
  } else {
    for pe in prop_entries {
      let (k, pnode) = pe
      self.validate_excluded_subschema(
        pnode,
        push_path(pbase, k),
        current_def_key,
        obj_shadowed,
      )
    }
    for pe in pat_prop_entries {
      let (raw_pat, _, pnode) = pe
      self.validate_excluded_subschema(
        pnode,
        push_path(ppbase, raw_pat),
        current_def_key,
        obj_shadowed,
      )
    }
    match addl_props_node {
      Some(ap_node) =>
        self.validate_excluded_subschema(
          ap_node,
          push_path(path, "additionalProperties"),
          current_def_key,
          obj_shadowed,
        )
      None => ()
    }
    match prop_names_node_opt {
      Some((pn_node, pn_path)) =>
        self.validate_excluded_subschema(
          pn_node, pn_path, current_def_key, shadowed,
        )
      None => ()
    }
    for de in dep_schema_entries {
      let (_, dnode, dpath) = de
      self.validate_excluded_subschema(dnode, dpath, current_def_key, shadowed)
    }
  }
  if self.allow_unevaluated &&
    self.current_dialect == Draft2020_12 &&
    self.current_vocab.unevaluated {
    for un_kw in ["unevaluatedProperties", "unevaluatedItems"] {
      match index.get(un_kw) {
        Some(un_node) => {
          let un_path = push_path(path, un_kw)
          match un_node {
            JBool(_, _) | JObject(_, _, _) =>
              self.validate_excluded_subschema(
                un_node, un_path, current_def_key, shadowed,
              )
            _ =>
              raise_schema_err(
                un_path,
                InvalidArg,
                "`\{un_kw}` must be a schema object or boolean",
                span=un_node.span(),
              )
          }
        }
        None => ()
      }
    }
  }
  if self.allow_content &&
    self.current_dialect == Draft2020_12 &&
    self.current_vocab.content {
    match index.get("contentSchema") {
      Some(cs_node) => {
        let cs_path = push_path(path, "contentSchema")
        match cs_node {
          JBool(_, _) | JObject(_, _, _) =>
            self.validate_excluded_subschema(
              cs_node, cs_path, current_def_key, shadowed,
            )
          _ =>
            raise_schema_err(
              cs_path,
              InvalidArg,
              "`contentSchema` must be a schema object or boolean",
              span=cs_node.span(),
            )
        }
      }
      None => ()
    }
  }
  let all_six_unconstrained = !has_type_kw &&
    !has_num_kw &&
    !has_str_kw &&
    !has_arr_kw &&
    !has_obj_kw
  let typed_expr : CueChunk? = if all_six_unconstrained {
    None
  } else {
    let branches : Array[CueChunk] = []
    if allow_null {
      branches.push(self.chunk_leaf("null"))
    }
    if allow_bool {
      branches.push(self.chunk_leaf(self.type_ident("bool", shadowed)))
    }
    if num_mode != NumNone {
      let nparts : Array[CueChunk] = [
        self.chunk_leaf(self.type_ident("number", shadowed)),
      ]
      if num_mode == NumInteger {
        let redundant_int_mult = match multiple_of_lex {
          Some((_, true)) => true
          _ => false
        }
        if !redundant_int_mult {
          let m_pkg = self.pkg_ident("math")
          nparts.push(self.chunk_leaf("\{m_pkg}.MultipleOf(1)"))
        }
      }
      for np in num_parts {
        nparts.push(np)
      }
      match multiple_of_lex {
        Some((lex, _)) => {
          let m_pkg = self.pkg_ident("math")
          nparts.push(self.chunk_leaf("\{m_pkg}.MultipleOf(\{lex})"))
        }
        None => ()
      }
      branches.push(self.combine_conj_chunks(nparts))
    }
    if allow_string {
      let sparts : Array[CueChunk] = [
        self.chunk_leaf(self.type_ident("string", shadowed)),
      ]
      for sp in str_parts {
        sparts.push(sp)
      }
      branches.push(self.combine_conj_chunks(sparts))
    }
    if allow_array {
      let unique_proof = if unique_items && !self.validate_only {
        self.unique_import_portability(
          is_tuple_mode, prefix_items_nodes, single_items_node, tail_schema_node,
          max_items_opt,
        )
      } else {
        Vacuous
      }
      if unique_items && !self.validate_only && !self.direct_eval_mode {
        if self.carried_unique_path is None {
          self.carried_unique_path = Some(push_path(path, "uniqueItems"))
        }
      }
      // A single scalar matcher over raw scalar items has no compound
      // providers. A closed, scalar tuple using the explicit shape matcher
      // has no open homogeneous base to prematurely count its empty prefix.
      let contains_proven = match contains_node_opt {
        Some((node, _)) =>
          unique_contains_matcher_scalar(node) &&
          (if is_tuple_mode {
            let closed = tail_schema_node is Some((JBool(false, _), _))
            let scalar_prefix = prefix_items_nodes
              .iter()
              .all(fn(pair) { unique_contains_scalar_domain(pair.0) })
            closed &&
            scalar_prefix &&
            (
              unique_proof is Equivalent ||
              (match min_items_opt {
                Some(n) => n >= BigInt::from_int(prefix_items_nodes.length())
                None => prefix_items_nodes.is_empty()
              })
            )
          } else {
            let eff_min = min_contains_opt.unwrap_or(BigInt::from_int(1))
            eff_min == BigInt::from_int(0) &&
            (match single_items_node {
              Some((e, _)) => unique_contains_scalar_domain(e)
              None => false
            })
          })
        None => true
      }
      match unique_proof {
        Equivalent | FiniteDomain(_) =>
          self.require_unique_context(
            current_def_key,
            push_path(path, "uniqueItems"),
          )
        _ => ()
      }
      let arr_chunk = self.build_array_branch(
        is_tuple_mode,
        compiled_prefix,
        compiled_single_items,
        compiled_tail,
        min_items_opt,
        max_items_opt,
        unique_proof,
        compiled_contains,
        min_contains_opt,
        max_contains_opt,
        push_path(path, "uniqueItems"),
        push_path(path, "contains"),
        contains_proven && !self.unique_overlay,
        current_def_key,
        shadowed,
      )
      branches.push(arr_chunk)
    }
    if allow_object {
      let obj_chunk = self.build_object_branch(
        compiled_props, prop_set, compiled_pat_props, addl_props_node, compiled_addl_props,
        compiled_prop_names, req_keys, req_set, min_props_opt, max_props_opt, dep_req_entries,
        compiled_dep_schemas, shadowed, obj_shadowed,
      )
      branches.push(obj_chunk)
    }
    match self.budget.check_branches(branches.length()) {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    Some(self.combine_disj_chunks(branches))
  }
  // 7. Type-independent conjuncts ($ref in 2020-12, typed_expr, const, enum, allOf, anyOf, oneOf, not)
  let conjuncts : Array[CueChunk] = []
  if self.current_dialect == Draft2020_12 {
    match index.get("$ref") {
      Some(JString(ref_str, sp)) => {
        let ref_name = self.register_ref(
          ref_str,
          push_path(path, "$ref"),
          sp,
          current_def_key,
          is_unguarded,
          schema_path=path,
          is_dynamic=false,
        )
        conjuncts.push(self.chunk_leaf(ref_name))
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "$ref"),
          InvalidArg,
          "`$ref` must be a string",
          span=other.span(),
        )
      None => ()
    }
    match index.get("$dynamicRef") {
      Some(JString(dref_str, sp)) => {
        let dref_name = self.register_ref(
          dref_str,
          push_path(path, "$dynamicRef"),
          sp,
          current_def_key,
          is_unguarded,
          schema_path=path,
          is_dynamic=true,
        )
        conjuncts.push(self.chunk_leaf(dref_name))
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "$dynamicRef"),
          InvalidArg,
          "`$dynamicRef` must be a string",
          span=other.span(),
        )
      None => ()
    }
  }
  match typed_expr {
    Some(te) => conjuncts.push(te)
    None => ()
  }
  if self.current_vocab.validation {
    match index.get("const") {
      Some(cval) =>
        conjuncts.push(
          self.emit_json_const_cue(cval, push_path(path, "const"), shadowed),
        )
      None => ()
    }
    match index.get("enum") {
      Some(JArray(items, sp)) => {
        let epath = push_path(path, "enum")
        if items.is_empty() {
          if self.current_dialect == Draft07 {
            raise_schema_err(
              epath,
              InvalidArg,
              "in Draft-07 `enum` must not be empty",
              span=sp,
            )
          }
          conjuncts.push(self.chunk_leaf("_|_"))
        } else {
          match self.budget.check_branches(items.length()) {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          if self.current_dialect == Draft07 {
            let buckets : Map[Int32, Array[JsonNode]] = Map([])
            for i, item in items {
              let h = json_node_hash(item, self.budget)
              match buckets.get(h) {
                Some(arr) => {
                  for prev in arr {
                    if json_nodes_equal(prev, item, self.budget) {
                      raise_schema_err(
                        push_path(epath, i.to_string()),
                        InvalidArg,
                        "in Draft-07 `enum` elements must be unique",
                        span=item.span(),
                      )
                    }
                  }
                  arr.push(item)
                }
                None => buckets[h] = [item]
              }
            }
          }
          let eparts : Array[CueChunk] = []
          for i, item in items {
            eparts.push(
              self.emit_json_const_cue(
                item,
                push_path(epath, i.to_string()),
                shadowed,
              ),
            )
          }
          conjuncts.push(self.combine_disj_chunks(eparts))
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "enum"),
          InvalidArg,
          "`enum` must be an array",
          span=other.span(),
        )
      None => ()
    }
  }
  if self.current_vocab.applicator {
    match index.get("allOf") {
      Some(JArray(items, sp)) => {
        let apath = push_path(path, "allOf")
        if items.is_empty() {
          raise_schema_err(
            apath,
            InvalidArg,
            "`allOf` must be a non-empty array",
            span=sp,
          )
        }
        for i, item in items {
          conjuncts.push(
            self.compile_schema(
              item,
              push_path(apath, i.to_string()),
              false,
              current_def_key,
              is_unguarded,
              shadowed,
            ),
          )
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "allOf"),
          InvalidArg,
          "`allOf` must be a non-empty array of schemas",
          span=other.span(),
        )
      None => ()
    }
    match index.get("anyOf") {
      Some(JArray(items, sp)) => {
        let apath = push_path(path, "anyOf")
        if items.is_empty() {
          raise_schema_err(
            apath,
            InvalidArg,
            "`anyOf` must be a non-empty array",
            span=sp,
          )
        }
        match self.budget.check_branches(items.length()) {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let wrapper = 15 + (items.length() - 1) * 2
        self.charge_output(wrapper)
        let mut total_bytes = wrapper
        let buf = StringBuilder()
        if !self.validate_only {
          buf.write_string("matchN(>=1, [")
        }
        let child_shadowed : Map[String, Bool] = if shadowed.contains("matchN") {
          Map([])
        } else {
          shadowed
        }
        for i, item in items {
          if !self.validate_only && i > 0 {
            buf.write_string(", ")
          }
          let sc = self.compile_schema(
            item,
            push_path(apath, i.to_string()),
            false,
            current_def_key,
            is_unguarded,
            child_shadowed,
          )
          total_bytes += sc.bytes
          if !self.validate_only {
            buf.write_string(sc.text)
          }
        }
        if self.validate_only {
          conjuncts.push({ text: "_", prec: Atom, bytes: 0, })
        } else {
          buf.write_string("])")
          let expr_text = buf.to_string()
          if shadowed.contains("matchN") {
            conjuncts.push(self.alloc_hoisted_def(expr_text))
          } else {
            conjuncts.push({ text: expr_text, prec: Atom, bytes: total_bytes, })
          }
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "anyOf"),
          InvalidArg,
          "`anyOf` must be a non-empty array of schemas",
          span=other.span(),
        )
      None => ()
    }
    match index.get("oneOf") {
      Some(JArray(items, sp)) => {
        let opath = push_path(path, "oneOf")
        if items.is_empty() {
          raise_schema_err(
            opath,
            InvalidArg,
            "`oneOf` must be a non-empty array",
            span=sp,
          )
        }
        match self.budget.check_branches(items.length()) {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let wrapper = 13 + (items.length() - 1) * 2
        self.charge_output(wrapper)
        let mut total_bytes = wrapper
        let buf = StringBuilder()
        if !self.validate_only {
          buf.write_string("matchN(1, [")
        }
        for i, item in items {
          if !self.validate_only && i > 0 {
            buf.write_string(", ")
          }
          let sc = self.compile_schema(
            item,
            push_path(opath, i.to_string()),
            false,
            current_def_key,
            is_unguarded,
            if shadowed.contains("matchN") {
              Map([])
            } else {
              shadowed
            },
          )
          total_bytes += sc.bytes
          if !self.validate_only {
            buf.write_string(sc.text)
          }
        }
        if self.validate_only {
          conjuncts.push({ text: "_", prec: Atom, bytes: 0, })
        } else {
          buf.write_string("])")
          let expr_text = buf.to_string()
          if shadowed.contains("matchN") {
            conjuncts.push(self.alloc_hoisted_def(expr_text))
          } else {
            conjuncts.push({ text: expr_text, prec: Atom, bytes: total_bytes, })
          }
        }
      }
      Some(other) =>
        raise_schema_err(
          push_path(path, "oneOf"),
          InvalidArg,
          "`oneOf` must be a non-empty array of schemas",
          span=other.span(),
        )
      None => ()
    }
    match index.get("not") {
      Some(not_node) => {
        let npath = push_path(path, "not")
        self.charge_output(13)
        let nc = self.compile_schema(
          not_node,
          npath,
          false,
          current_def_key,
          is_unguarded,
          if shadowed.contains("matchN") {
            Map([])
          } else {
            shadowed
          },
        )
        if self.validate_only {
          conjuncts.push({ text: "_", prec: Atom, bytes: 0, })
        } else {
          let expr_text = "matchN(0, [\{nc.text}])"
          if shadowed.contains("matchN") {
            conjuncts.push(self.alloc_hoisted_def(expr_text))
          } else {
            conjuncts.push({
              text: expr_text,
              prec: Atom,
              bytes: 13 + nc.bytes,
            })
          }
        }
      }
      None => ()
    }
    fn check_cond_schema_node(
      kw_name : String,
      n_opt : JsonNode?,
    ) -> (JsonNode, Array[String])? raise SchemaError {
      match n_opt {
        None => None
        Some(n) => {
          let npath = push_path(path, kw_name)
          match n {
            JBool(_, _) | JObject(_, _, _) => Some((n, npath))
            _ => {
              raise_schema_err(
                npath,
                InvalidArg,
                "`\{kw_name}` must be a schema object or boolean",
                span=n.span(),
              )
              None
            }
          }
        }
      }
    }
    let if_opt = check_cond_schema_node("if", index.get("if"))
    let then_opt = check_cond_schema_node("then", index.get("then"))
    let else_opt = check_cond_schema_node("else", index.get("else"))
    match if_opt {
      None => {
        match then_opt {
          Some((tnode, tpath)) =>
            self.validate_excluded_subschema(
              tnode, tpath, current_def_key, shadowed,
            )
          None => ()
        }
        match else_opt {
          Some((enode, epath)) =>
            self.validate_excluded_subschema(
              enode, epath, current_def_key, shadowed,
            )
          None => ()
        }
      }
      Some((if_node, if_path)) =>
        match (then_opt, else_opt) {
          (None, None) =>
            self.validate_excluded_subschema(
              if_node, if_path, current_def_key, shadowed,
            )
          _ =>
            match if_node {
              JBool(true, _) => {
                match then_opt {
                  Some((tnode, tpath)) =>
                    conjuncts.push(
                      self.compile_schema(
                        tnode, tpath, false, current_def_key, is_unguarded, shadowed,
                      ),
                    )
                  None => ()
                }
                match else_opt {
                  Some((enode, epath)) =>
                    self.validate_excluded_subschema(
                      enode, epath, current_def_key, shadowed,
                    )
                  None => ()
                }
              }
              JBool(false, _) => {
                match then_opt {
                  Some((tnode, tpath)) =>
                    self.validate_excluded_subschema(
                      tnode, tpath, current_def_key, shadowed,
                    )
                  None => ()
                }
                match else_opt {
                  Some((enode, epath)) =>
                    conjuncts.push(
                      self.compile_schema(
                        enode, epath, false, current_def_key, is_unguarded, shadowed,
                      ),
                    )
                  None => ()
                }
              }
              _ => {
                // Compile `if` once at unshadowed top-level scope and hoist it so
                // nested `if`/`then`/`else` chains stay linear in output size.
                let raw_if = self.compile_schema(
                  if_node,
                  if_path,
                  false,
                  current_def_key,
                  is_unguarded,
                  Map([]),
                )
                let if_ref : CueChunk = if self.validate_only {
                  raw_if
                } else {
                  self.alloc_hoisted_def(raw_if.text)
                }
                let then_chunk_opt = match then_opt {
                  Some((tnode, tpath)) =>
                    Some(
                      self.compile_schema(
                        tnode, tpath, false, current_def_key, is_unguarded, shadowed,
                      ),
                    )
                  None => None
                }
                let else_chunk_opt = match else_opt {
                  Some((enode, epath)) =>
                    Some(
                      self.compile_schema(
                        enode, epath, false, current_def_key, is_unguarded, shadowed,
                      ),
                    )
                  None => None
                }
                if !self.validate_only {
                  let not_if = self.make_matchn0_chunk(if_ref, shadowed)
                  let branch1 = match then_chunk_opt {
                    Some(tc) => self.combine_conj_chunks([if_ref, tc])
                    None => if_ref
                  }
                  let branch2 = match else_chunk_opt {
                    Some(ec) => self.combine_conj_chunks([not_if, ec])
                    None => not_if
                  }
                  conjuncts.push(
                    self.make_matchn1_pair(branch1, branch2, shadowed),
                  )
                }
              }
            }
        }
    }
  }
  self.combine_conj_chunks(conjuncts)
}

///|
fn SchemaImporter::make_req_fields_chunk(
  self : SchemaImporter,
  fields : Array[String],
) -> CueChunk raise SchemaError {
  let buf = StringBuilder()
  buf.write_string("{\n")
  for k in fields {
    buf.write_string(emit_cue_field_label(k))
    buf.write_string("!: _\n")
  }
  buf.write_string("...\n}")
  self.chunk_leaf(buf.to_string())
}

///|
fn SchemaImporter::make_matchn0_chunk(
  self : SchemaImporter,
  target : CueChunk,
  shadowed : Map[String, Bool],
) -> CueChunk raise SchemaError {
  if self.validate_only {
    return { text: "_", prec: Atom, bytes: 0, }
  }
  self.charge_output(13)
  let expr_text = "matchN(0, [\{target.text}])"
  if shadowed.contains("matchN") {
    self.alloc_hoisted_def(expr_text)
  } else {
    { text: expr_text, prec: Atom, bytes: 13 + target.bytes, }
  }
}

///|
fn SchemaImporter::make_matchn1_pair(
  self : SchemaImporter,
  branch1 : CueChunk,
  branch2 : CueChunk,
  shadowed : Map[String, Bool],
) -> CueChunk raise SchemaError {
  if self.validate_only {
    return { text: "_", prec: Atom, bytes: 0, }
  }
  self.charge_output(14)
  let expr_text = "matchN(1, [\{branch1.text}, \{branch2.text}])"
  if shadowed.contains("matchN") {
    self.alloc_hoisted_def(expr_text)
  } else {
    { text: expr_text, prec: Atom, bytes: 14 + branch1.bytes + branch2.bytes, }
  }
}

///|
priv enum UniqueItemsPortability {
  Equivalent
  Vacuous
  FiniteDomain(Array[JsonNode])
  NotProven
}

///|
fn unique_proof_step(budget : @eval.EvalBudget) -> Unit raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
}

///|
fn json_literal_number_free(
  node : JsonNode,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  unique_proof_step(budget)
  defer budget.leave_depth()
  match node {
    JNull(_) | JBool(_, _) | JString(_, _) => true
    JNumber(_, _) => false
    JArray(elems, _) => {
      for e in elems {
        if !json_literal_number_free(e, budget) {
          return false
        }
      }
      true
    }
    JObject(entries, _, _) => {
      for e in entries {
        if !json_literal_number_free(e.1, budget) {
          return false
        }
      }
      true
    }
  }
}

///|
fn unique_neutral_keyword(k : String, v : JsonNode) -> Bool {
  // Annotations, unused definitions, and cardinality-only constraints cannot
  // introduce an independent element or property provider. All other
  // keywords are conservatively considered potentially refining.
  match k {
    "$defs"
    | "definitions"
    | "$schema"
    | "$id"
    | "$anchor"
    | "$dynamicAnchor"
    | "$vocabulary"
    | "$comment"
    | "title"
    | "description"
    | "default"
    | "examples"
    | "deprecated"
    | "readOnly"
    | "writeOnly" => true
    "minItems" | "maxItems" => true
    "type" => v is JString("array", _)
    "uniqueItems" => v is JBool(false, _)
    _ => false
  }
}

///|
fn unique_provider_neutral_schema(node : JsonNode) -> Bool {
  // Single-level lookahead only; each inspected entry/branch is already
  // accounted for by the existing schema parse/compile budgets. Do not
  // impose additional evaluation limits on schemas without uniqueness.
  match node {
    JBool(_, _) => true
    JObject(entries, _, _) => {
      for e in entries {
        if !unique_neutral_keyword(e.0, e.1) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn unique_same_value_overlay(
  entries : Array[(String, JsonNode)],
  idx : Map[String, JsonNode],
  dialect : JsonSchemaDialect,
  vocab : Draft2020VocabSet,
) -> Bool {
  // Draft-07 ref ignores siblings. Propagate any *ancestor* overlay into the
  // referenced definition but do not treat ignored siblings as refinements.
  if dialect == Draft07 && idx.get("$ref") is Some(JString(_, _)) {
    return false
  }
  if vocab.core && idx.contains("$dynamicRef") {
    return true
  }
  if vocab.applicator {
    // Pattern/schema dependencies at an enclosing object may enter the same
    // property or descendant through multiple declarations. A pattern on an
    // array-only node is irrelevant; excluded subtrees stay validate-only.
    let possible_object = !vocab.validation ||
      (match idx.get("type") {
        Some(JString(t, _)) => t == "object"
        Some(JArray(ts, _)) =>
          ts.iter().any(fn(v) { v is JString("object", _) })
        _ => true
      })
    if possible_object {
      match idx.get("patternProperties") {
        Some(JObject(ps, _, _)) if !ps.is_empty() => return true
        _ => ()
      }
      match idx.get("dependentSchemas") {
        Some(JObject(ds, _, _)) if !ds.is_empty() => return true
        _ => ()
      }
      if dialect == Draft07 {
        match idx.get("dependencies") {
          Some(JObject(ds, _, _)) =>
            for d in ds {
              if d.1 is JObject(_, _, _) || d.1 is JBool(_) {
                return true
              }
            }
          _ => ()
        }
      }
    }
    // A matcher may see an already refined candidate from another branch;
    // condition/disjunction/negation do not provide an isolated domain proof.
    for kw in ["anyOf", "oneOf", "not", "if"] {
      if idx.contains(kw) {
        return true
      }
    }
  }
  let has_ref = vocab.core && idx.contains("$ref")
  let has_all = vocab.applicator && idx.contains("allOf")
  // A direct const/enum on the same instance may introduce a separate
  // concrete provider tree, not just a scalar item's finite-domain bound.
  if vocab.validation && (idx.contains("const") || idx.contains("enum")) {
    return true
  }
  if !has_ref && !has_all {
    return false
  }
  let mut total = if has_ref { 1 } else { 0 }
  let mut local_provider = false
  for e in entries {
    if (e.0 == "$ref" && has_ref) || (e.0 == "allOf" && has_all) {
      continue
    }
    if !unique_neutral_keyword(e.0, e.1) {
      local_provider = true
      break
    }
  }
  if local_provider {
    total += 1
  }
  if total > 1 {
    return true
  }
  if has_all {
    match idx.get("allOf") {
      Some(JArray(branches, _)) =>
        for br in branches {
          if !unique_provider_neutral_schema(br) {
            total += 1
          }
          if total > 1 {
            return true
          }
        }
      _ => return true
    }
  }
  false
}

///|
fn reject_unique_composed(path : Array[String]) -> Unit raise SchemaError {
  raise_schema_err(
    path,
    InvalidArg,
    "JSON Schema uniqueItems cannot be losslessly imported: JSON numeric equality differs from CUE, and intersected/refined list or descendant providers and ambiguous alternatives can change CUE equality even in a nonnumeric or finite domain. No equivalent whole constraint context was proven. Use vet_json_schema or cuesmith vet --schema-format json-schema on the original schema.",
  )
}

///|
fn SchemaImporter::record_unique_ref_context(
  self : SchemaImporter,
  from : String,
  target : String,
  is_dynamic : Bool,
) -> Unit {
  if self.validate_only || self.direct_eval_mode {
    return
  }
  match self.unique_ref_edges.get(from) {
    Some(edges) => edges.push(target)
    None => self.unique_ref_edges[from] = [target]
  }
  if self.unique_overlay || is_dynamic {
    self.unique_tainted_defs[target] = true
  }
}

///|
fn SchemaImporter::require_unique_context(
  self : SchemaImporter,
  current_def_key : String,
  path : Array[String],
) -> Unit raise SchemaError {
  if self.unique_overlay {
    reject_unique_composed(path)
  }
  match self.unique_obligations.get(current_def_key) {
    Some(paths) => paths.push(path.copy())
    None => self.unique_obligations[current_def_key] = [path.copy()]
  }
}

///|
fn SchemaImporter::check_unique_reference_contexts(
  self : SchemaImporter,
) -> Unit raise SchemaError {
  if self.validate_only ||
    self.direct_eval_mode ||
    (
      self.unique_obligations.is_empty() &&
      (self.carried_unique_path is None || self.contains_obligations.is_empty())
    ) ||
    self.unique_tainted_defs.is_empty() {
    return
  }
  let heads : Array[String] = []
  for entry in self.unique_tainted_defs {
    heads.push(entry.0)
  }
  heads.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
  let visited : Map[String, Bool] = Map([])
  let mut cursor = 0
  for h in heads {
    visited[h] = true
  }
  while cursor < heads.length() {
    let def_key = heads[cursor]
    cursor += 1
    match self.budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match self.unique_obligations.get(def_key) {
      Some(paths) if !paths.is_empty() => reject_unique_composed(paths[0])
      _ => ()
    }
    if self.carried_unique_path is Some(_) &&
      self.unproven_contains_path is None {
      match self.contains_obligations.get(def_key) {
        Some(cp) => self.unproven_contains_path = Some(cp)
        None => ()
      }
    }
    match self.unique_ref_edges.get(def_key) {
      Some(edges) =>
        for edge in edges {
          match self.budget.consume_step() {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          if !visited.contains(edge) {
            visited[edge] = true
            heads.push(edge)
          }
        }
      None => ()
    }
  }
}

///|
fn unique_contains_scalar_literal(v : JsonNode) -> Bool {
  match v {
    JNull(_) | JBool(_, _) | JNumber(_, _) | JString(_, _) => true
    _ => false
  }
}

///|
fn unique_contains_scalar_type(v : JsonNode) -> Bool {
  match v {
    JString(t, _) =>
      t == "string" ||
      t == "boolean" ||
      t == "null" ||
      t == "number" ||
      t == "integer"
    _ => false
  }
}

///|
fn unique_contains_scalar_domain(node : JsonNode) -> Bool {
  // No recursive inspection or additional budget on ordinary schemas.
  // Restrict to a direct scalar type or explicit scalar literal classes,
  // with no references/branch providers or overlapping structural matchers.
  match node {
    JBool(false, _) => true
    JObject(entries, idx, _) => {
      if !unique_local_schema(idx) {
        return false
      }
      let mut proven = false
      for e in entries {
        match e.0 {
          "type" =>
            match e.1 {
              JArray(ts, _) if !ts.is_empty() &&
                ts.iter().all(fn(t) { unique_contains_scalar_type(t) }) =>
                proven = true
              v if unique_contains_scalar_type(v) => proven = true
              _ => return false
            }
          "const" =>
            if unique_contains_scalar_literal(e.1) {
              proven = true
            } else {
              return false
            }
          "enum" =>
            match e.1 {
              JArray(xs, _) if xs
                .iter()
                .all(fn(x) { unique_contains_scalar_literal(x) }) =>
                proven = true
              _ => return false
            }
          _ => if !unique_neutral_keyword(e.0, e.1) { return false }
        }
      }
      proven
    }
    _ => false
  }
}

///|
fn unique_contains_matcher_scalar(node : JsonNode) -> Bool {
  match node {
    JBool(_, _) => true
    JObject(entries, _, _) if entries.is_empty() => true
    _ => unique_contains_scalar_domain(node)
  }
}

///|
fn SchemaImporter::check_unique_contains_context(
  self : SchemaImporter,
) -> Unit raise SchemaError {
  if self.validate_only || self.direct_eval_mode {
    return
  }
  match (self.carried_unique_path, self.unproven_contains_path) {
    (Some(up), Some(cp)) => {
      let loc = js_error_at(cp, InvalidArg, "").format_path()
      raise_schema_err(
        up,
        InvalidArg,
        "JSON Schema uniqueItems cannot be losslessly imported: contains at \{loc} generates a count matcher whose interaction with incomplete lists or compound providers (and hence whole-schema uniqueness) is not proven equivalent in both CUE engines. JSON and CUE also compare numeric kinds differently. Use vet_json_schema or cuesmith vet --schema-format json-schema on the original schema.",
      )
    }
    _ => ()
  }
}

///|
fn unique_local_schema(idx : Map[String, JsonNode]) -> Bool {
  // A nested resource can change dialect/vocabulary, and Draft-07 $ref
  // ignores siblings.  Do not infer a type from ignored keywords.
  for
    kw in [
      "$ref", "$dynamicRef", "$id", "$schema", "$vocabulary", "allOf", "anyOf", "oneOf",
      "not", "if", "patternProperties", "dependentSchemas", "dependencies",
    ] {
    if idx.contains(kw) {
      return false
    }
  }
  true
}

///|
fn unique_json_max(idx : Map[String, JsonNode]) -> BigInt? {
  match idx.get("maxItems") {
    Some(JNumber(n, _)) =>
      match n.to_exact_bigint() {
        Ok(v) if v >= BigInt::from_int(0) => Some(v)
        _ => None
      }
    _ => None
  }
}

///|
fn unique_max_le(max_items : BigInt?, n : Int32) -> Bool {
  match max_items {
    Some(m) => m <= BigInt::from_int(n)
    None => false
  }
}

///|
fn unique_json_type_number_free(
  typ : String,
  idx : Map[String, JsonNode],
  dialect : JsonSchemaDialect,
  vocab : Draft2020VocabSet,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  match typ {
    "string" | "boolean" | "null" => true
    "array" => {
      // For nested values, maxItems=1 alone doesn't exclude numbers.
      let max_items = unique_json_max(idx)
      if unique_max_le(max_items, 0) {
        return true
      }
      if !vocab.applicator {
        return false
      }
      let prefix = match dialect {
        Draft07 => idx.get("items")
        Draft2020_12 => idx.get("prefixItems")
      }
      match prefix {
        Some(JArray(elems, _)) => {
          for i, e in elems {
            if unique_max_le(max_items, i) {
              return true
            }
            if !unique_json_domain_number_free(e, dialect, vocab, budget) {
              return false
            }
          }
          if unique_max_le(max_items, elems.length()) {
            return true
          }
          let tail = if dialect == Draft07 {
            idx.get("additionalItems")
          } else {
            idx.get("items")
          }
          match tail {
            Some(e) => unique_json_domain_number_free(e, dialect, vocab, budget)
            None => false
          }
        }
        _ =>
          match idx.get("items") {
            Some(e) => unique_json_domain_number_free(e, dialect, vocab, budget)
            None => false
          }
      }
    }
    "object" => {
      // Only a statically closed explicit field set is proven here.  Do not
      // approximate property patterns or an open object to closed JSON.
      if !vocab.applicator ||
        !(idx.get("additionalProperties") is Some(JBool(false, _))) ||
        idx.contains("patternProperties") {
        return false
      }
      match idx.get("properties") {
        None => true
        Some(JObject(entries, _, _)) => {
          for e in entries {
            if !unique_json_domain_number_free(e.1, dialect, vocab, budget) {
              return false
            }
          }
          true
        }
        _ => false
      }
    }
    _ => false
  }
}

///|
fn unique_json_domain_number_free(
  node : JsonNode,
  dialect : JsonSchemaDialect,
  vocab : Draft2020VocabSet,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  unique_proof_step(budget)
  defer budget.leave_depth()
  match node {
    JBool(false, _) => true
    JObject(_, idx, _) => {
      if !vocab.validation || !unique_local_schema(idx) {
        return false
      }
      // A direct const or enum is an upper bound on the admitted domain.
      match idx.get("const") {
        Some(c) if json_literal_number_free(c, budget) => return true
        _ => ()
      }
      match idx.get("enum") {
        Some(JArray(elems, _)) => {
          let mut safe = true
          for e in elems {
            if !json_literal_number_free(e, budget) {
              safe = false
              break
            }
          }
          if safe {
            return true
          }
        }
        _ => ()
      }
      match idx.get("type") {
        Some(JString(typ, _)) =>
          unique_json_type_number_free(typ, idx, dialect, vocab, budget)
        Some(JArray(ts, _)) => {
          for ty in ts {
            match ty {
              JString(typ, _) if unique_json_type_number_free(
                  typ, idx, dialect, vocab, budget,
                ) => ()
              _ => return false
            }
          }
          true
        }
        _ => false
      }
    }
    _ => false
  }
}

///|
fn unique_finite_scalar_domain(
  node : JsonNode,
  budget : @eval.EvalBudget,
) -> UniqueItemsPortability raise SchemaError {
  // Explicit homogeneous scalar const/enum only. The existing exact JSON
  // constant emitter denotes integral numbers with inclusive singleton
  // bounds (both CUE numeric kinds), fractional numbers with exact decimals,
  // and other scalar kinds with literals. Classes are mathematical, not raw
  // token spellings, and disjoint. Do not infer an arbitrary finite domain.
  let elems = match node {
    JObject(_, idx, _) if unique_local_schema(idx) =>
      match idx.get("const") {
        Some(c) => [c]
        None =>
          match idx.get("enum") {
            Some(JArray(es, _)) => es
            _ => return NotProven
          }
      }
    _ => return NotProven
  }
  let representatives : Array[JsonNode] = []
  let buckets : Map[Int32, Array[JsonNode]] = Map([])
  for e in elems {
    match e {
      JNull(_) | JBool(_, _) | JString(_, _) | JNumber(_, _) => ()
      _ => return NotProven
    }
    let h = json_node_hash(e, budget)
    match buckets.get(h) {
      Some(xs) => {
        let mut duplicate = false
        for x in xs {
          if json_nodes_equal(x, e, budget) {
            duplicate = true
            break
          }
        }
        if !duplicate {
          xs.push(e)
          representatives.push(e)
        }
      }
      None => {
        buckets[h] = [e]
        representatives.push(e)
      }
    }
  }
  FiniteDomain(representatives)
}

///|
fn SchemaImporter::unique_import_portability(
  self : SchemaImporter,
  tuple_mode : Bool,
  prefix : Array[(JsonNode, Array[String])],
  single : (JsonNode, Array[String])?,
  tail : (JsonNode, Array[String])?,
  max_items : BigInt?,
) -> UniqueItemsPortability raise SchemaError {
  if unique_max_le(max_items, 1) {
    return Vacuous
  }
  if tuple_mode {
    // Ignore positions provably unreachable by the explicit maxItems.
    if prefix.length() <= 1 && tail is Some((JBool(false, _), _)) {
      return Vacuous
    }
    for i, pair in prefix {
      if unique_max_le(max_items, i) {
        return Equivalent
      }
      if !unique_json_domain_number_free(
          pair.0,
          self.current_dialect,
          self.current_vocab,
          self.budget,
        ) {
        return NotProven
      }
    }
    if unique_max_le(max_items, prefix.length()) {
      return Equivalent
    }
    match tail {
      Some((e, _)) if unique_json_domain_number_free(
          e,
          self.current_dialect,
          self.current_vocab,
          self.budget,
        ) => Equivalent
      _ => NotProven
    }
  } else {
    match single {
      Some((JBool(false, _), _)) => Vacuous
      Some((e, _)) =>
        if unique_json_domain_number_free(
            e,
            self.current_dialect,
            self.current_vocab,
            self.budget,
          ) {
          Equivalent
        } else {
          unique_finite_scalar_domain(e, self.budget)
        }
      None => NotProven
    }
  }
}

///|
fn SchemaImporter::emit_unique_items_portable(
  self : SchemaImporter,
  proof : UniqueItemsPortability,
  parts : Array[CueChunk],
  path : Array[String],
  shadowed : Map[String, Bool],
) -> Unit raise SchemaError {
  match proof {
    Equivalent => {
      let l_pkg = self.pkg_ident("list")
      parts.push(self.chunk_leaf("\{l_pkg}.UniqueItems()"))
    }
    Vacuous => ()
    FiniteDomain(classes) => {
      // For every allowed mathematical class, at most one member may match.
      // Standard CUE source remains usable by official CUE, without private
      // tags or dependence on the spelling of the input number.
      let l_pkg = self.pkg_ident("list")
      for c in classes {
        let cc = self.emit_json_const_cue(c, path, shadowed)
        let prefix = "\{l_pkg}.MatchN(<=1, "
        let extra = utf8_string_byte_len(prefix) + 1
        self.charge_output(extra)
        parts.push({
          text: "\{prefix}\{cc.text})",
          prec: Atom,
          bytes: cc.bytes + extra,
        })
      }
    }
    NotProven =>
      raise_schema_err(
        path,
        InvalidArg,
        "JSON Schema uniqueItems cannot be losslessly imported: JSON numeric equality merges 1 and 1.0, while CUE list.UniqueItems distinguishes numeric kinds; no equivalent item domain was proven. Use vet_json_schema or cuesmith vet --schema-format json-schema on the original schema.",
      )
  }
}

///|
fn SchemaImporter::build_array_branch(
  self : SchemaImporter,
  is_tuple_mode : Bool,
  prefix_chunks : Array[CueChunk],
  single_items : CueChunk?,
  tail_info : (Bool, CueChunk?),
  min_items : BigInt?,
  max_items : BigInt?,
  unique_proof : UniqueItemsPortability,
  compiled_contains : CueChunk?,
  min_contains : BigInt?,
  max_contains : BigInt?,
  unique_path : Array[String],
  contains_path : Array[String],
  contains_proven : Bool,
  current_def_key : String,
  shadowed : Map[String, Bool],
) -> CueChunk raise SchemaError {
  let zero = BigInt::from_int(0)
  if self.validate_only {
    if is_tuple_mode && prefix_chunks.length() > 0 {
      match self.budget.check_branches(prefix_chunks.length() + 1) {
        Err(e) =>
          raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
    }
    return { text: "[...]", prec: Atom, bytes: 0, }
  }
  let base_chunk : CueChunk = if is_tuple_mode {
    let k = prefix_chunks.length()
    let (tail_open, tail_chunk) = tail_info
    if k == 0 {
      if !tail_open {
        match tail_chunk {
          Some(tc) => self.refund_output(tc.bytes)
          None => ()
        }
        self.chunk_leaf("[]")
      } else {
        match tail_chunk {
          None => self.chunk_leaf("[...]")
          Some(tc) =>
            if tc.text == "_|_" {
              self.refund_output(tc.bytes)
              self.chunk_leaf("[]")
            } else {
              self.charge_output(5)
              { text: "[...\{tc.text}]", prec: Atom, bytes: tc.bytes + 5, }
            }
        }
      }
    } else {
      match self.budget.check_branches(k + 1) {
        Err(e) =>
          raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
        Ok(_) => ()
      }
      let active_lens : Array[Int32] = []
      let mut prefix_dead = false
      for len in 0..<=k {
        if len > 0 && prefix_chunks[len - 1].text == "_|_" {
          prefix_dead = true
        }
        if prefix_dead {
          break
        }
        let len_bi = BigInt::from_int(len)
        // For len < k, this branch represents exact length == len.
        // For len == k, if tail_open it represents length >= k, else length == k.
        let is_open_final = len == k && tail_open
        let below_min = match min_items {
          Some(mi) => !is_open_final && len_bi < mi
          None => false
        }
        let above_max = match max_items {
          Some(mx) => len_bi > mx
          None => false
        }
        if below_min || above_max {
          continue
        }
        active_lens.push(len)
      }
      if active_lens.is_empty() {
        for pc in prefix_chunks {
          self.refund_output(pc.bytes)
        }
        match tail_chunk {
          Some(tc) => self.refund_output(tc.bytes)
          None => ()
        }
        self.chunk_leaf("_|_")
      } else if self.validate_only {
        { text: "[...]", prec: Atom, bytes: 0, }
      } else {
        // Compute exact usage count of each prefix item across active branches
        // in O(k) via suffix counts, and verify remaining `Int64` output budget
        // BEFORE allocating any length branch `StringBuilder`!
        let len_freq : Array[Int32] = Array::make(k + 1, 0)
        for len in active_lens {
          len_freq[len] += 1
        }
        let uses : Array[Int32] = Array::make(k, 0)
        let mut suffix_cnt = len_freq[k]
        let mut idx = k - 1
        while idx >= 0 {
          uses[idx] = suffix_cnt
          suffix_cnt += len_freq[idx]
          idx -= 1
        }
        let mut refund_bytes = 0
        for i in 0..<k {
          if uses[i] == 0 {
            refund_bytes += prefix_chunks[i].bytes
          }
        }
        let has_open_final = len_freq[k] > 0 && tail_open
        match tail_chunk {
          Some(tc) =>
            if !has_open_final || tc.text == "_|_" {
              refund_bytes += tc.bytes
            }
          None => ()
        }
        self.refund_output(refund_bytes)
        // Pre-check duplicated prefix item bytes and exact wrapper bytes in Int64
        let mut total_branch_bytes : Int64 = 0L
        for i in 0..<k {
          if uses[i] > 1 {
            let dup = (uses[i] - 1).to_int64() *
              prefix_chunks[i].bytes.to_int64()
            self.charge_output_i64(dup)
          }
          total_branch_bytes += uses[i].to_int64() *
            prefix_chunks[i].bytes.to_int64()
        }
        // CUE v0.12.1 can reject valid instances when list.UniqueItems
        // constrains a length disjunction, or accept duplicate composite
        // instances when independent fixed-prefix providers survive
        // unification. Validate the tuple's shape via matchN instead of
        // imposing its provider metadata on the raw input list. Only use
        // this encoding for proven non-vacuous uniqueness; other tuples
        // retain the existing representation.
        let matchn_tuple = unique_proof is Equivalent
        let mut wrapper_bytes : Int64 = if matchn_tuple {
          15L + (active_lens.length() - 1).to_int64() * 2L
        } else if active_lens.length() > 1 {
          (active_lens.length() - 1).to_int64() * 3L
        } else {
          0L
        }
        for len in active_lens {
          match self.budget.consume_step() {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          let is_open_final = len == k && tail_open
          let mut bwrap : Int64 = 2L // '[' + ']'
          if len > 1 {
            bwrap += (len - 1).to_int64() * 2L // ", "
          }
          if is_open_final {
            match tail_chunk {
              None => bwrap += (if len > 0 { 2L } else { 0L }) + 3L
              Some(tc) =>
                if tc.text != "_|_" {
                  bwrap += (if len > 0 { 2L } else { 0L }) + 3L
                  total_branch_bytes += tc.bytes.to_int64()
                }
            }
          }
          wrapper_bytes += bwrap
        }
        self.charge_output_i64(wrapper_bytes)
        total_branch_bytes += wrapper_bytes
        // Safe to materialize branches now that exact total output fits budget
        let disj_buf = StringBuilder()
        if matchn_tuple {
          disj_buf.write_string("matchN(>=1, [")
        }
        for bi, len in active_lens {
          if bi > 0 {
            disj_buf.write_string(if matchn_tuple { ", " } else { " | " })
          }
          let is_open_final = len == k && tail_open
          disj_buf.write_char('[')
          for i in 0..<len {
            if i > 0 {
              disj_buf.write_string(", ")
            }
            disj_buf.write_string(prefix_chunks[i].text)
          }
          if is_open_final {
            match tail_chunk {
              None => {
                if len > 0 {
                  disj_buf.write_string(", ")
                }
                disj_buf.write_string("...")
              }
              Some(tc) =>
                if tc.text != "_|_" {
                  if len > 0 {
                    disj_buf.write_string(", ")
                  }
                  disj_buf.write_string("...")
                  disj_buf.write_string(tc.text)
                }
            }
          }
          disj_buf.write_char(']')
        }
        if matchn_tuple {
          disj_buf.write_string("])")
        }
        let text = disj_buf.to_string()
        if matchn_tuple && shadowed.contains("matchN") {
          self.alloc_hoisted_def(text)
        } else {
          let prec : CuePrec = if active_lens.length() > 1 && !matchn_tuple {
            Disj
          } else {
            Atom
          }
          { text, prec, bytes: total_branch_bytes.to_int(), }
        }
      }
    }
  } else {
    match single_items {
      None => self.chunk_leaf("[...]")
      Some(ic) =>
        if ic.text == "_|_" {
          self.refund_output(ic.bytes)
          self.chunk_leaf("[]")
        } else {
          self.charge_output(5)
          { text: "[...\{ic.text}]", prec: Atom, bytes: ic.bytes + 5, }
        }
    }
  }
  if base_chunk.text == "_|_" {
    match compiled_contains {
      Some(cc) => self.refund_output(cc.bytes)
      None => ()
    }
    return base_chunk
  }
  let parts : Array[CueChunk] = [base_chunk]
  match min_items {
    Some(mi) if mi > zero => {
      let l_pkg = self.pkg_ident("list")
      parts.push(self.chunk_leaf("\{l_pkg}.MinItems(\{mi})"))
    }
    _ => ()
  }
  match max_items {
    Some(mx) => {
      let l_pkg = self.pkg_ident("list")
      parts.push(self.chunk_leaf("\{l_pkg}.MaxItems(\{mx})"))
    }
    None => ()
  }
  self.emit_unique_items_portable(unique_proof, parts, unique_path, shadowed)
  match compiled_contains {
    Some(cc) => {
      let eff_min = min_contains.unwrap_or(BigInt::from_int(1))
      let contradiction = match max_contains {
        Some(mx) => eff_min > mx
        None => false
      }
      if contradiction || (cc.text == "_|_" && eff_min > zero) {
        self.refund_output(cc.bytes)
        for p in parts {
          self.refund_output(p.bytes)
        }
        return self.chunk_leaf("_|_")
      } else if cc.text == "_|_" || (eff_min == zero && max_contains is None) {
        self.refund_output(cc.bytes)
      } else {
        if !self.direct_eval_mode {
          if contains_proven {
            if !self.contains_obligations.contains(current_def_key) {
              self.contains_obligations[current_def_key] = contains_path.copy()
            }
          } else if self.unproven_contains_path is None {
            self.unproven_contains_path = Some(contains_path.copy())
          }
        }
        let count_expr = match max_contains {
          Some(mx) =>
            if mx == eff_min {
              "\{eff_min}"
            } else if eff_min == zero {
              "<=\{mx}"
            } else {
              ">=\{eff_min} & <=\{mx}"
            }
          None => ">=\{eff_min}"
        }
        let l_pkg = self.pkg_ident("list")
        if self.validate_only {
          parts.push({ text: "_", prec: Atom, bytes: 0, })
        } else {
          let prefix_text = "\{l_pkg}.MatchN(\{count_expr}, "
          let extra = utf8_string_byte_len(prefix_text) + 1
          self.charge_output(extra)
          parts.push({
            text: "\{prefix_text}\{cc.text})",
            prec: Atom,
            bytes: cc.bytes + extra,
          })
        }
      }
    }
    None => ()
  }
  self.combine_conj_chunks(parts)
}

///|
fn SchemaImporter::build_object_branch(
  self : SchemaImporter,
  compiled_props : Array[(String, CueChunk, Array[String])],
  prop_set : Map[String, Bool],
  compiled_pat_props : Array[(String, CueChunk)],
  addl_props_node : JsonNode?,
  compiled_addl_props : CueChunk?,
  compiled_prop_names : CueChunk?,
  req_keys : Array[String],
  req_set : Map[String, Bool],
  min_props : BigInt?,
  max_props : BigInt?,
  dep_req_entries : Array[(String, Array[String])],
  compiled_dep_schemas : Array[(String, CueChunk)],
  outer_shadowed : Map[String, Bool],
  obj_shadowed : Map[String, Bool],
) -> CueChunk raise SchemaError {
  let zero = BigInt::from_int(0)
  let orphan_reqs : Array[String] = []
  for rk in req_keys {
    if !prop_set.contains(rk) {
      orphan_reqs.push(rk)
    }
  }
  let addl_is_false = match addl_props_node {
    Some(JBool(false, _)) => true
    _ => false
  }
  let addl_is_open = match addl_props_node {
    None | Some(JBool(true, _)) => true
    _ => false
  }
  fn refund_all_obj_children() -> Unit {
    for p in compiled_props {
      self.refund_output(p.1.bytes)
    }
    for pp in compiled_pat_props {
      self.refund_output(pp.1.bytes)
    }
    match compiled_addl_props {
      Some(ap) => self.refund_output(ap.bytes)
      None => ()
    }
    match compiled_prop_names {
      Some(pn) => self.refund_output(pn.bytes)
      None => ()
    }
    for ds in compiled_dep_schemas {
      self.refund_output(ds.1.bytes)
    }
  }
  if addl_is_false {
    for rk in orphan_reqs {
      if compiled_pat_props.is_empty() {
        refund_all_obj_children()
        return self.chunk_leaf("_|_")
      }
      let mut matched_any = false
      for pp in compiled_pat_props {
        match @eval.regex_match_with_budget(pp.0, rk, self.budget) {
          Ok(true) => {
            matched_any = true
            break
          }
          Ok(false) => ()
          Err(e) => raise SchemaError(e)
        }
      }
      if !matched_any {
        refund_all_obj_children()
        return self.chunk_leaf("_|_")
      }
    }
  }
  if self.validate_only {
    return { text: "{}", prec: Atom, bytes: 0, }
  }
  let buf = StringBuilder()
  let mut wrapper_bytes = 0
  let mut child_bytes = 0
  if addl_is_false {
    buf.write_string("close(")
    wrapper_bytes += 6
  }
  let mut has_body_items = !compiled_props.is_empty() ||
    !compiled_pat_props.is_empty() ||
    addl_is_open ||
    compiled_addl_props is Some(_)
  if !addl_is_false && !orphan_reqs.is_empty() {
    has_body_items = true
  }
  if !has_body_items {
    buf.write_string("{}")
    wrapper_bytes += 2
  } else {
    buf.write_string("{\n")
    wrapper_bytes += 2
    for p in compiled_props {
      let (k, pc, comments) = p
      for line in comments {
        buf.write_string("// ")
        buf.write_string(line)
        buf.write_char('\n')
        wrapper_bytes += utf8_string_byte_len(line) + 4
      }
      let k_label = emit_cue_field_label(k)
      buf.write_string(k_label)
      if req_set.contains(k) {
        buf.write_string("!: ")
      } else {
        buf.write_string("?: ")
      }
      buf.write_string(pc.text)
      buf.write_char('\n')
      wrapper_bytes += utf8_string_byte_len(k_label) + 4
      child_bytes += pc.bytes
    }
    if !addl_is_false {
      for rk in orphan_reqs {
        let rk_label = emit_cue_field_label(rk)
        buf.write_string(rk_label)
        buf.write_string("!: _\n")
        wrapper_bytes += utf8_string_byte_len(rk_label) + 5
      }
    }
    for pp in compiled_pat_props {
      let (pat, pc) = pp
      let pat_lit = format_cue_string_val(pat)
      buf.write_string("[=~")
      buf.write_string(pat_lit)
      buf.write_string("]: ")
      buf.write_string(pc.text)
      buf.write_char('\n')
      wrapper_bytes += utf8_string_byte_len(pat_lit) + 7
      child_bytes += pc.bytes
    }
    match compiled_addl_props {
      Some(ap_chunk) => {
        let key_buf = StringBuilder()
        key_buf.write_string(self.type_ident("string", obj_shadowed))
        if !compiled_props.is_empty() {
          let alt_buf = StringBuilder()
          alt_buf.write_string("^(?:")
          for i, p in compiled_props {
            if i > 0 {
              alt_buf.write_char('|')
            }
            alt_buf.write_string(escape_re2_literal(p.0))
          }
          alt_buf.write_string(")$")
          let excl_pat = alt_buf.to_string()
          match @eval.compile_regex_with_budget(excl_pat, self.budget) {
            Ok(_) => {
              key_buf.write_string(" & !~")
              key_buf.write_string(format_cue_string_val(excl_pat))
            }
            Err(e) =>
              if e.kind == ResourceLimit {
                raise SchemaError(e)
              } else {
                // Fallback to exact `!=` exclusions when property list exceeds regex engine size limits.
                for p in compiled_props {
                  key_buf.write_string(" & !=")
                  key_buf.write_string(format_cue_string_val(p.0))
                }
              }
          }
        }
        for pp in compiled_pat_props {
          key_buf.write_string(" & !~")
          key_buf.write_string(format_cue_string_val(pp.0))
        }
        let key_str = key_buf.to_string()
        buf.write_char('[')
        buf.write_string(key_str)
        buf.write_string("]: ")
        buf.write_string(ap_chunk.text)
        buf.write_char('\n')
        wrapper_bytes += utf8_string_byte_len(key_str) + 5
        child_bytes += ap_chunk.bytes
      }
      None => ()
    }
    if addl_is_open {
      buf.write_string("...\n")
      wrapper_bytes += 4
    }
    buf.write_char('}')
    wrapper_bytes += 1
  }
  if addl_is_false {
    buf.write_char(')')
    wrapper_bytes += 1
  }
  self.charge_output(wrapper_bytes)
  let raw_struct = buf.to_string()
  let base_obj : CueChunk = if addl_is_false && outer_shadowed.contains("close") {
    self.alloc_hoisted_def(raw_struct)
  } else {
    { text: raw_struct, prec: Atom, bytes: child_bytes + wrapper_bytes, }
  }
  let parts : Array[CueChunk] = [base_obj]
  match compiled_prop_names {
    Some(pn_chunk) =>
      if pn_chunk.text == "_" {
        self.refund_output(pn_chunk.bytes)
      } else if pn_chunk.text == "_|_" {
        self.refund_output(pn_chunk.bytes)
        let raw_empty = "close({})"
        if outer_shadowed.contains("close") {
          parts.push(self.alloc_hoisted_def(raw_empty))
        } else {
          parts.push(self.chunk_leaf(raw_empty))
        }
      } else {
        let key_shadow : Map[String, Bool] = if outer_shadowed.contains("close") {
          let empty : Map[String, Bool] = Map([])
          empty
        } else {
          outer_shadowed
        }
        let str_chunk = self.chunk_leaf(self.type_ident("string", key_shadow))
        let key_conj = self.combine_conj_chunks([str_chunk, pn_chunk])
        if self.validate_only {
          parts.push({ text: "_", prec: Atom, bytes: 0, })
        } else {
          let raw_pn = "close({\n[\{key_conj.text}]: _\n})"
          if outer_shadowed.contains("close") {
            self.refund_output(key_conj.bytes)
            parts.push(self.alloc_hoisted_def(raw_pn))
          } else {
            self.charge_output(14)
            parts.push({ text: raw_pn, prec: Atom, bytes: key_conj.bytes + 14, })
          }
        }
      }
    None => ()
  }
  if addl_is_false && !orphan_reqs.is_empty() {
    let obuf = StringBuilder()
    obuf.write_string("{\n")
    for rk in orphan_reqs {
      obuf.write_string(emit_cue_field_label(rk))
      obuf.write_string("!: _\n")
    }
    obuf.write_string("...\n}")
    parts.push(self.chunk_leaf(obuf.to_string()))
  }
  match min_props {
    Some(mp) if mp > zero => {
      let s_pkg = self.pkg_ident("struct")
      parts.push(self.chunk_leaf("\{s_pkg}.MinFields(\{mp})"))
    }
    _ => ()
  }
  match max_props {
    Some(mx) => {
      let s_pkg = self.pkg_ident("struct")
      parts.push(self.chunk_leaf("\{s_pkg}.MaxFields(\{mx})"))
    }
    None => ()
  }
  for dre in dep_req_entries {
    let (trigger, reqs) = dre
    let filtered : Array[String] = []
    for rk in reqs {
      if rk != trigger {
        filtered.push(rk)
      }
    }
    if filtered.is_empty() {
      continue
    }
    let present_fields = filtered.copy()
    present_fields.push(trigger)
    present_fields.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
    let present_chunk = self.make_req_fields_chunk(present_fields)
    let absent_trigger = self.make_req_fields_chunk([trigger])
    let absent_chunk = self.make_matchn0_chunk(absent_trigger, outer_shadowed)
    parts.push(
      self.make_matchn1_pair(present_chunk, absent_chunk, outer_shadowed),
    )
  }
  for dse in compiled_dep_schemas {
    let (trigger, dep_chunk) = dse
    if dep_chunk.text == "_" {
      continue
    }
    let absent_trigger = self.make_req_fields_chunk([trigger])
    let absent_chunk = self.make_matchn0_chunk(absent_trigger, outer_shadowed)
    if dep_chunk.text == "_|_" {
      parts.push(absent_chunk)
    } else {
      let present_trigger = self.make_req_fields_chunk([trigger])
      let present_chunk = self.combine_conj_chunks([present_trigger, dep_chunk])
      parts.push(
        self.make_matchn1_pair(present_chunk, absent_chunk, outer_shadowed),
      )
    }
  }
  self.combine_conj_chunks(parts)
}

///|
/// Imports a JSON Schema (Draft-07 or Draft 2020-12) document into formatted,
/// self-contained CUE source defining `def_name` (default `"#Schema"`).
///
/// Enforces strict RFC 8259 JSON parsing (rejecting duplicate keys and
/// excessive exponents), supports embedded `$id` schema resources, Draft 2020-12
/// `$anchor` / `$dynamicAnchor` / `$dynamicRef` (and Draft-07 `$id: "#anchor"`),
/// and fails closed on unknown dialects, external/dangling `$ref` / `$dynamicRef`
/// targets, unsupported validation keywords, and unguarded reference cycles
/// while enforcing `limits`. `uniqueItems: true` is converted only when
/// equivalent equality is proven, when uniqueness is vacuous, or for an
/// explicit finite scalar item domain (exact mathematical classes via
/// `list.MatchN`). Otherwise `InvalidArg` directs callers to native
/// `vet_json_schema`, which preserves JSON numeric equality.
pub fn import_json_schema(
  schema_json : String,
  def_name~ : String = "#Schema",
  limits? : @eval.EvalLimits,
  external_resources? : Map[String, String],
) -> Result[String, Array[@eval.CueError]] {
  if !is_valid_cue_def_name(def_name) {
    return Err([
      @eval.CueError::new(
        InvalidArg,
        "invalid CUE definition name `\{def_name}` (expected `#Ident` or `_#Ident`)",
      ),
    ])
  }
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  let budget = @eval.EvalBudget::new(eff_limits)
  try {
    let store = SchemaResourceStore::new(
      external_resources,
      budget,
      allow_unevaluated=false,
      collect_props=true,
    )
    store.charge_source_bytes(schema_json, budget)
    let root = parse_strict_json_schema_no_byte_check(schema_json, budget)
    let (dialect, vocab) = resolve_root_dialect_and_vocab_in(
      store, root, budget,
    )
    store.init_root(root, dialect, budget, vocab~)
    index_subschema_node_in(store, root, [], "", "", dialect, vocab, budget)
    let root_res_uri = resolve_owning_resource_in(store, "", [])
    let root_scope_stack = [root_res_uri]
    let root_bindings_key = compute_dynamic_bindings_key_in(
      store.resources,
      store.has_any_dynamic_anchor,
      root_scope_stack,
      budget,
    )
    let root_memo_key = make_memo_key("#", root_bindings_key)
    let mut final_imp_opt : SchemaImporter? = None
    let mut final_root_chunk_opt : CueChunk? = None
    let mut final_compiled_defs : Array[(String, Array[String], String)] = []
    for _pass in 0..<6 {
      let pass_aliases = compute_pkg_aliases(store.used_prop_names)
      let imp = SchemaImporter::new_with_store(
        root,
        dialect,
        def_name,
        budget,
        store,
        pass_aliases,
        vocab~,
        resources_indexed=true,
      )
      imp.memo_to_name[root_memo_key] = def_name
      let root_chunk = imp.compile_schema(
        root,
        [],
        true,
        root_memo_key,
        true,
        Map([]),
      )
      let compiled_defs : Array[(String, Array[String], String)] = []
      let mut qi = 0
      while qi < imp.def_queue.length() {
        let entry = imp.def_queue[qi]
        qi += 1
        let saved_stack = imp.scope_stack
        let saved_doc_id = imp.current_doc_id
        let saved_dialect = imp.current_dialect
        let saved_vocab = imp.current_vocab
        imp.scope_stack = entry.scope_stack.copy()
        imp.current_doc_id = entry.doc_id
        imp.current_dialect = entry.dialect
        imp.current_vocab = entry.vocab
        let def_chunk = imp.compile_schema(
          entry.node,
          entry.segs,
          false,
          entry.memo_key,
          true,
          Map([]),
        )
        imp.scope_stack = saved_stack
        imp.current_doc_id = saved_doc_id
        imp.current_dialect = saved_dialect
        imp.current_vocab = saved_vocab
        let comments = extract_schema_doc_comments(
          entry.node,
          allow_meta_data=entry.vocab.meta_data,
        )
        compiled_defs.push((entry.cue_name, comments, def_chunk.text))
      }
      imp.check_unguarded_cycles()
      let after_aliases = compute_pkg_aliases(store.used_prop_names)
      let mut alias_changed = false
      for pkg in ["list", "math", "strings", "struct"] {
        if pass_aliases.get(pkg) != after_aliases.get(pkg) {
          alias_changed = true
          break
        }
      }
      final_imp_opt = Some(imp)
      final_root_chunk_opt = Some(root_chunk)
      final_compiled_defs = compiled_defs
      if !alias_changed {
        break
      }
    }
    let imp = final_imp_opt.unwrap()
    let root_chunk = final_root_chunk_opt.unwrap()
    let compiled_defs = final_compiled_defs
    // Validate ALL `$defs` / `definitions` entries even when unreferenced,
    // keyed directly by canonical memo key without allocating `#Def` names,
    // polluting emitted CUE definitions, imports, or output bytes.
    if !imp.pending_def_validations.is_empty() {
      let dummy_aliases : Map[String, String] = Map([])
      for pkg in ["list", "math", "strings", "struct"] {
        dummy_aliases[pkg] = pkg
      }
      let validator_imp = SchemaImporter::new_with_store(
        root,
        dialect,
        def_name,
        budget,
        store,
        dummy_aliases,
        vocab~,
        validate_only=true,
        resources_indexed=true,
      )
      validator_imp.seen_def_validations[root_memo_key] = true
      validator_imp.seen_def_validations["#"] = true
      for entry in imp.def_queue {
        validator_imp.seen_def_validations[entry.memo_key] = true
        if entry.bindings_key.is_empty() {
          validator_imp.seen_def_validations[entry.ptr_key] = true
        }
      }
      for entry in imp.raw_ref_cache {
        validator_imp.validated_raw_refs[entry.0] = entry.1.0
      }
      for item in imp.pending_def_validations {
        let vkey = item.0
        match imp.pending_def_scopes.get(vkey) {
          Some(ss) => validator_imp.pending_def_scopes[vkey] = ss.copy()
          None => ()
        }
        match imp.pending_def_doc_ids.get(vkey) {
          Some(did) => validator_imp.pending_def_doc_ids[vkey] = did
          None => ()
        }
        match imp.pending_def_vocabs.get(vkey) {
          Some(pair) => validator_imp.pending_def_vocabs[vkey] = pair
          None => ()
        }
        validator_imp.enqueue_def_validation_keyed(vkey, item.1, item.2)
      }
      let mut vi = 0
      while vi < validator_imp.pending_def_validations.length() {
        let (vkey, vsegs, vnode) = validator_imp.pending_def_validations[vi]
        vi += 1
        let saved_stack = validator_imp.scope_stack
        let saved_doc_id = validator_imp.current_doc_id
        let saved_dialect = validator_imp.current_dialect
        let saved_vocab = validator_imp.current_vocab
        let target_doc_id = validator_imp.pending_def_doc_ids
          .get(vkey)
          .unwrap_or("")
        let (target_dialect, target_vocab) = match
          validator_imp.pending_def_vocabs.get(vkey) {
          Some(pair) => pair
          None => {
            let fallback_d = store.doc_dialects
              .get(target_doc_id)
              .unwrap_or(dialect)
            let fallback_v = store.doc_vocabs
              .get(target_doc_id)
              .unwrap_or(vocab)
            resolve_owning_dialect_vocab_in(
              store, target_doc_id, vsegs, fallback_d, fallback_v,
            )
          }
        }
        validator_imp.current_doc_id = target_doc_id
        validator_imp.current_dialect = target_dialect
        validator_imp.current_vocab = target_vocab
        validator_imp.scope_stack = match
          validator_imp.pending_def_scopes.get(vkey) {
          Some(ss) => ss.copy()
          None => [resolve_owning_resource_in(store, target_doc_id, vsegs)]
        }
        let _ = validator_imp.compile_schema(
          vnode,
          vsegs,
          false,
          vkey,
          true,
          Map([]),
        )
        validator_imp.scope_stack = saved_stack
        validator_imp.current_doc_id = saved_doc_id
        validator_imp.current_dialect = saved_dialect
        validator_imp.current_vocab = saved_vocab
      }
      validator_imp.check_unguarded_cycles()
    }
    // Assemble final CUE file
    let out = StringBuilder()
    let needed_pkgs : Array[String] = []
    if imp.need_list {
      needed_pkgs.push("list")
    }
    if imp.need_math {
      needed_pkgs.push("math")
    }
    if imp.need_strings {
      needed_pkgs.push("strings")
    }
    if imp.need_struct {
      needed_pkgs.push("struct")
    }
    if needed_pkgs.length() == 1 {
      let pkg = needed_pkgs[0]
      let alias_name = imp.pkg_aliases.get(pkg).unwrap_or(pkg)
      out.write_string("import ")
      if alias_name != pkg {
        out.write_string(alias_name)
        out.write_char(' ')
      }
      out.write_string(format_cue_string_val(pkg))
      out.write_string("\n\n")
    } else if needed_pkgs.length() > 1 {
      out.write_string("import (\n")
      for pkg in needed_pkgs {
        let alias_name = imp.pkg_aliases.get(pkg).unwrap_or(pkg)
        out.write_char('\t')
        if alias_name != pkg {
          out.write_string(alias_name)
          out.write_char(' ')
        }
        out.write_string(format_cue_string_val(pkg))
        out.write_char('\n')
      }
      out.write_string(")\n\n")
    }
    match imp.hidden_string_name {
      Some(n) => out.write_string("\{n}: string\n")
      None => ()
    }
    match imp.hidden_number_name {
      Some(n) => out.write_string("\{n}: number\n")
      None => ()
    }
    match imp.hidden_bool_name {
      Some(n) => out.write_string("\{n}: bool\n")
      None => ()
    }
    if imp.hidden_string_name is Some(_) ||
      imp.hidden_number_name is Some(_) ||
      imp.hidden_bool_name is Some(_) {
      out.write_char('\n')
    }
    for
      line in extract_schema_doc_comments(root, allow_meta_data=vocab.meta_data) {
      out.write_string("// ")
      out.write_string(line)
      out.write_char('\n')
    }
    out.write_string(def_name)
    out.write_string(": ")
    out.write_string(root_chunk.text)
    out.write_char('\n')
    for def_item in compiled_defs {
      let (dname, dcomments, dbody) = def_item
      out.write_char('\n')
      for line in dcomments {
        out.write_string("// ")
        out.write_string(line)
        out.write_char('\n')
      }
      out.write_string(dname)
      out.write_string(": ")
      out.write_string(dbody)
      out.write_char('\n')
    }
    for hoist in imp.hoisted_defs {
      out.write_char('\n')
      out.write_string(hoist.0)
      out.write_string(": ")
      out.write_string(hoist.1)
      out.write_char('\n')
    }
    let raw_cue = out.to_string()
    match budget.check_output_bytes(utf8_string_byte_len(raw_cue)) {
      Err(e) => return Err([@eval.CueError::new(ResourceLimit, e.message())])
      Ok(_) => ()
    }
    match @syntax.format(raw_cue) {
      Ok(formatted) =>
        match budget.check_output_bytes(utf8_string_byte_len(formatted)) {
          Err(e) => Err([@eval.CueError::new(ResourceLimit, e.message())])
          Ok(_) => Ok(formatted)
        }
      Err(se) =>
        Err([@eval.CueError::new(SyntaxError, se.message(), span=se.span())])
    }
  } catch {
    SchemaError(err) => Err([err])
  }
}

// ============================================================================
// Reverse Export: CUE -> JSON Schema Draft 2020-12
// ============================================================================

///|
priv enum JsVal {
  JsNull
  JsBool(Bool)
  JsInt(BigInt)
  JsFloat(@eval.Decimal)
  JsString(String)
  JsArray(Array[JsVal])
  JsObject(Array[(String, JsVal)])
}

///|
fn js_obj_get(entries : Array[(String, JsVal)], key : String) -> JsVal? {
  for entry in entries {
    if entry.0 == key {
      return Some(entry.1)
    }
  }
  None
}

///|
fn js_obj_set(
  entries : Array[(String, JsVal)],
  key : String,
  val : JsVal,
) -> Unit {
  for i, entry in entries {
    if entry.0 == key {
      entries[i] = (key, val)
      return
    }
  }
  entries.push((key, val))
}

///|
fn js_num_to_val(nv : @eval.NumValue) -> Result[JsVal, @eval.CueError] {
  match nv {
    Int(n) => Ok(JsInt(n))
    Float(d) => Ok(JsFloat(d))
  }
}

///|
fn is_unsatisfiable_bottom_kind(kind : @eval.CueErrorKind) -> Bool {
  match kind {
    ValueConflict
    | TypeConflict
    | BoundsConflict
    | RegexConflict
    | FieldNotAllowed
    | MissingRequired => true
    SyntaxError
    | Incomplete
    | AmbiguousDefault
    | CycleError
    | UndefinedRef
    | InvalidOp
    | ResourceLimit
    | InvalidArg => false
  }
}

///|
fn check_runtime_errors_in_value(
  val : @eval.Value,
  path : Array[String],
  budget : @eval.EvalBudget,
) -> Array[@eval.CueError] {
  let out : Array[@eval.CueError] = []
  fn walk(
    v : @eval.Value,
    cur_path : Array[String],
    out_errs : Array[@eval.CueError],
    b : @eval.EvalBudget,
  ) -> Unit {
    match b.consume_step() {
      Err(e) => {
        out_errs.push(@eval.CueError::new(ResourceLimit, e.message()))
        return
      }
      Ok(_) => ()
    }
    match b.enter_depth() {
      Err(e) => {
        out_errs.push(@eval.CueError::new(ResourceLimit, e.message()))
        return
      }
      Ok(_) => ()
    }
    match v {
      Bottom(errs) =>
        for err in @eval.normalize_bottom_errors(errs) {
          if !is_unsatisfiable_bottom_kind(err.kind) {
            let full_path = cur_path.copy()
            for seg in err.path {
              full_path.push(seg)
            }
            out_errs.push({ ..err, path: full_path, })
          }
        }
      Struct(s) => {
        for f in s.fields {
          let fpath = push_path(cur_path, f.name)
          walk(f.value, fpath, out_errs, b)
        }
        for p in s.patterns {
          walk(p.key_constraint, cur_path, out_errs, b)
          walk(p.value_constraint, cur_path, out_errs, b)
        }
      }
      List(l) => {
        for i, elem in l.elems {
          walk(elem, push_path(cur_path, i.to_string()), out_errs, b)
        }
        match l.tail {
          Some(t) => walk(t, cur_path, out_errs, b)
          None => ()
        }
      }
      Disjunction(d) =>
        for item in d.items {
          walk(item.value, cur_path, out_errs, b)
        }
      Constrained(inner, cs) => {
        walk(inner, cur_path, out_errs, b)
        for c in cs {
          match c {
            MatchN(cnt, pats) => {
              walk(cnt, cur_path, out_errs, b)
              for pat in pats {
                walk(pat, cur_path, out_errs, b)
              }
            }
            Builtin(_, _, args) =>
              for arg in args {
                walk(arg, cur_path, out_errs, b)
              }
          }
        }
      }
      _ => ()
    }
    b.leave_depth()
  }
  walk(val, path, out, budget)
  @eval.dedup_sorted_errors(out)
}

///|
/// Iteratively unwraps parentheses and (only when `allow_close` is true, i.e.,
/// `close` is confirmed unshadowed in the current lexical scope) predeclared
/// `close(x)` calls, charging every hop against the cumulative `start_depth`
/// and `budget.limits().max_depth`.
fn unwrap_ast_with_close_depth(
  expr : @syntax.Expr,
  budget : @eval.EvalBudget,
  start_depth : Int32,
  allow_close : Bool,
) -> (@syntax.Expr, Bool, Int32) raise SchemaError {
  let mut cur = expr
  let mut saw_close = false
  let max_depth = budget.limits().max_depth
  let mut cur_depth = start_depth
  if cur_depth > max_depth {
    raise SchemaError(
      @eval.CueError::new(
        ResourceLimit,
        @eval.LimitError::MaxDepthExceeded(cur_depth, max_depth).message(),
      ),
    )
  }
  while true {
    match cur {
      Paren(inner, _) => {
        match budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        cur_depth += 1
        if cur_depth > max_depth {
          raise SchemaError(
            @eval.CueError::new(
              ResourceLimit,
              @eval.LimitError::MaxDepthExceeded(cur_depth, max_depth).message(),
            ),
          )
        }
        cur = inner
      }
      Call(Ident("close", Regular, _), args, _) if allow_close &&
        args.length() == 1 => {
        match budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        cur_depth += 1
        if cur_depth > max_depth {
          raise SchemaError(
            @eval.CueError::new(
              ResourceLimit,
              @eval.LimitError::MaxDepthExceeded(cur_depth, max_depth).message(),
            ),
          )
        }
        saw_close = true
        cur = args[0]
      }
      _ => return (cur, saw_close, cur_depth)
    }
  }
  (cur, saw_close, cur_depth)
}

///|
fn unwrap_ast_expr(
  expr : @syntax.Expr,
  budget : @eval.EvalBudget,
  allow_close~ : Bool = true,
) -> @syntax.Expr raise SchemaError {
  unwrap_ast_with_close_depth(expr, budget, budget.current_depth(), allow_close).0
}

///|
fn extract_static_field_name(
  fl : @syntax.FieldLabel,
) -> (String, @syntax.IdentKind)? {
  match fl.label {
    Ident(name, kind, _) => Some((name, kind))
    StringLit(name, _) => Some((name, Regular))
    _ => None
  }
}

///|
fn import_spec_alias(spec : @syntax.ImportSpec) -> String {
  match spec.alias_name {
    Some(a) => a
    None => {
      let chars = spec.path.to_array()
      let mut last_slash = -1
      for i, ch in chars {
        if ch == '/' {
          last_slash = i
        }
      }
      let buf = StringBuilder()
      for i in (last_slash + 1)..<chars.length() {
        if chars[i] == ':' {
          buf.reset()
        } else {
          buf.write_char(chars[i])
        }
      }
      buf.to_string()
    }
  }
}

///|
priv struct FileExpr {
  file_idx : Int32
  expr : @syntax.Expr
}

///|
priv struct ScopedFileExpr {
  file_idx : Int32
  expr : @syntax.Expr
  scope : LocalDefScope
}

///|
priv struct FileDecl {
  file_idx : Int32
  decl : @syntax.Decl
  scope : LocalDefScope
}

///|
priv struct TopLevelAstInfo {
  defs : Map[String, Array[FileExpr]]
  regs : Map[String, Array[FileExpr]]
  hiddens : Map[String, Array[FileExpr]]
  file_lets : Array[Map[String, Bool]]
  file_imports : Array[Map[String, Bool]]
  has_dynamic_decls : Bool
}

///|
fn collect_top_level_ast_info(files : Array[@syntax.File]) -> TopLevelAstInfo {
  let defs : Map[String, Array[FileExpr]] = Map([])
  let regs : Map[String, Array[FileExpr]] = Map([])
  let hiddens : Map[String, Array[FileExpr]] = Map([])
  let file_lets : Array[Map[String, Bool]] = []
  let file_imports : Array[Map[String, Bool]] = []
  let mut has_dynamic_decls = false
  for file_idx, file in files {
    let cur_lets : Map[String, Bool] = Map([])
    let cur_imports : Map[String, Bool] = Map([])
    for imp in file.imports {
      for spec in imp.specs {
        let alias_name = import_spec_alias(spec)
        if !alias_name.is_empty() {
          cur_imports[alias_name] = true
        }
      }
    }
    for decl in file.decls {
      match decl {
        Field(labels, rhs, _, _) =>
          if labels.length() == 1 {
            let fe : FileExpr = { file_idx, expr: rhs, }
            match extract_static_field_name(labels[0]) {
              Some((name, Def)) | Some((name, HiddenDef)) =>
                match defs.get(name) {
                  Some(arr) => arr.push(fe)
                  None => defs[name] = [fe]
                }
              Some((name, Regular)) =>
                match regs.get(name) {
                  Some(arr) => arr.push(fe)
                  None => regs[name] = [fe]
                }
              Some((name, Hidden)) =>
                match hiddens.get(name) {
                  Some(arr) => arr.push(fe)
                  None => hiddens[name] = [fe]
                }
              None => has_dynamic_decls = true
            }
          } else if !labels.is_empty() {
            match extract_static_field_name(labels[0]) {
              Some((name, Def)) | Some((name, HiddenDef)) =>
                if !defs.contains(name) {
                  defs[name] = []
                }
              Some((name, Regular)) =>
                if !regs.contains(name) {
                  regs[name] = []
                }
              Some((name, Hidden)) =>
                if !hiddens.contains(name) {
                  hiddens[name] = []
                }
              None => has_dynamic_decls = true
            }
          }
        Let(name, _, _) => cur_lets[name] = true
        Embed(_, _, _) | Comprehension(_, _, _) => has_dynamic_decls = true
        Ellipsis(_) | Attribute(_) => ()
      }
    }
    file_lets.push(cur_lets)
    file_imports.push(cur_imports)
  }
  { defs, regs, hiddens, file_lets, file_imports, has_dynamic_decls, }
}

///|
fn collect_struct_field_ast_hints(
  decls : Array[FileDecl],
) -> (Map[String, Array[ScopedFileExpr]], Map[String, Bool]) {
  let hints : Map[String, Array[ScopedFileExpr]] = Map([])
  let ambiguous : Map[String, Bool] = Map([])
  for fdecl in decls {
    match fdecl.decl {
      Field(labels, rhs, _, _) if labels.length() == 1 =>
        match extract_static_field_name(labels[0]) {
          Some((name, Regular)) => {
            let fe : ScopedFileExpr = {
              file_idx: fdecl.file_idx,
              expr: rhs,
              scope: fdecl.scope,
            }
            match hints.get(name) {
              Some(arr) => arr.push(fe)
              None => hints[name] = [fe]
            }
          }
          _ => ()
        }
      Field(labels, _, _, _) if labels.length() > 1 =>
        match extract_static_field_name(labels[0]) {
          Some((name, Regular)) => ambiguous[name] = true
          _ => ()
        }
      _ => ()
    }
  }
  (hints, ambiguous)
}

///|
fn collect_local_shadowed_defs(
  decls : Array[@syntax.Decl],
) -> Map[String, Bool] {
  let shadowed : Map[String, Bool] = Map([])
  for decl in decls {
    match decl {
      Field(labels, _, _, _) if !labels.is_empty() =>
        match extract_static_field_name(labels[0]) {
          Some((name, Def)) | Some((name, HiddenDef)) => shadowed[name] = true
          _ => ()
        }
      _ => ()
    }
  }
  shadowed
}

///|
fn collect_local_struct_bindings(
  decls : Array[@syntax.Decl],
  out : Map[String, Bool],
) -> Unit {
  for decl in decls {
    match decl {
      Let(name, _, _) => out[name] = true
      Field(labels, _, _, _) if !labels.is_empty() => {
        let first = labels[0]
        match first.alias_name {
          Some(a) => out[a] = true
          None => ()
        }
        match first.label {
          Ident(name, _, _) => out[name] = true
          Pattern(Some(a), _, _) => out[a] = true
          _ => ()
        }
      }
      _ => ()
    }
  }
}

///|
priv enum LocalDefBinding {
  Resolved(Array[FileExpr], Int32)
  Shadowed
}

///|
priv struct LocalDefScope {
  id : Int32
  parent_id : Int32
  shadowed_defs : Map[String, Bool]
  enclosing_locals : Map[String, Bool]
  defs : Map[String, LocalDefBinding]
}

///|
fn empty_local_def_scope() -> LocalDefScope {
  {
    id: 0,
    parent_id: -1,
    shadowed_defs: Map([]),
    enclosing_locals: Map([]),
    defs: Map([]),
  }
}

///|
fn leave_depth_n(budget : @eval.EvalBudget, count : Int32) -> Unit {
  for _ in 0..<count {
    budget.leave_depth()
  }
}

///|
fn enter_depth_to(
  budget : @eval.EvalBudget,
  target_depth : Int32,
) -> Int32 raise SchemaError {
  let mut entered = 0
  while budget.current_depth() < target_depth {
    match budget.enter_depth() {
      Err(e) => {
        leave_depth_n(budget, entered)
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      }
      Ok(_) => entered += 1
    }
  }
  entered
}

///|
/// Iteratively extracts scope-tagged struct declarations, struct-level alias
/// names, and a completeness flag from an AST expression (resolving
/// lexically-scoped `#Def` alias chains and `&` conjunctions without crossing
/// shadowed local definitions or leaking caller scopes into root `#Def`
/// bodies) while enforcing `budget.consume_step()`, `max_depth`, and per-file
/// `close` shadowing on every hop. The 3rd tuple element is `true` whenever
/// any conjunction branch or struct declaration (e.g. `Shadowed` local def,
/// unresolved ref, `Embed`, `Comprehension`, dynamic label, or non-struct
/// expression) could not be fully expanded statically.
fn SchemaExporter::extract_struct_decls_from_ast(
  self : SchemaExporter,
  fe : FileExpr,
  local_scope : LocalDefScope,
  eval_fields : Array[@eval.StructField],
  is_root_struct : Bool,
  visited : Map[String, Bool],
) -> (Array[FileDecl], Array[String], Bool) raise SchemaError {
  let raw_blocks : Array[
    (Int32, Array[@syntax.Decl], LocalDefScope, Array[String]),
  ] = []
  let aliases : Array[String] = []
  let mut incomplete = false
  let max_depth = self.budget.limits().max_depth
  let base_depth = self.budget.current_depth()
  let stack : Array[(Int32, @syntax.Expr, LocalDefScope, Int32)] = [
    (fe.file_idx, fe.expr, local_scope, 0),
  ]
  while !stack.is_empty() {
    let (cur_file_idx, raw_cur, cur_scope, depth) = stack.pop().unwrap()
    match self.budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if depth > max_depth || base_depth + depth > max_depth {
      let exceeded = if base_depth + depth > depth {
        base_depth + depth
      } else {
        depth
      }
      raise SchemaError(
        @eval.CueError::new(
          ResourceLimit,
          @eval.LimitError::MaxDepthExceeded(exceeded, max_depth).message(),
        ),
      )
    }
    let close_allowed = !self.is_close_shadowed_in_scope(
      cur_file_idx, cur_scope,
    )
    let mut cur = raw_cur
    let mut cur_depth = depth
    let local_aliases : Array[String] = []
    while true {
      match cur {
        Paren(inner, _) => {
          match self.budget.consume_step() {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          cur_depth += 1
          if cur_depth > max_depth || base_depth + cur_depth > max_depth {
            raise SchemaError(
              @eval.CueError::new(
                ResourceLimit,
                @eval.LimitError::MaxDepthExceeded(
                  base_depth + cur_depth,
                  max_depth,
                ).message(),
              ),
            )
          }
          cur = inner
        }
        Call(Ident("close", Regular, _), args, _) if close_allowed &&
          args.length() == 1 => {
          match self.budget.consume_step() {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          cur_depth += 1
          if cur_depth > max_depth || base_depth + cur_depth > max_depth {
            raise SchemaError(
              @eval.CueError::new(
                ResourceLimit,
                @eval.LimitError::MaxDepthExceeded(
                  base_depth + cur_depth,
                  max_depth,
                ).message(),
              ),
            )
          }
          cur = args[0]
        }
        Alias(alias_name, inner, _) => {
          aliases.push(alias_name)
          local_aliases.push(alias_name)
          match self.budget.consume_step() {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          cur_depth += 1
          if cur_depth > max_depth || base_depth + cur_depth > max_depth {
            raise SchemaError(
              @eval.CueError::new(
                ResourceLimit,
                @eval.LimitError::MaxDepthExceeded(
                  base_depth + cur_depth,
                  max_depth,
                ).message(),
              ),
            )
          }
          cur = inner
        }
        _ => break
      }
    }
    match cur {
      Struct(decls, _) =>
        raw_blocks.push((cur_file_idx, decls, cur_scope, local_aliases))
      Ident(ref_name, Def, _) | Ident(ref_name, HiddenDef, _) => {
        let visit_key = "\{cur_scope.id}:\{ref_name}"
        if !visited.contains(visit_key) {
          visited[visit_key] = true
          match self.scope_lookup_def(cur_scope, ref_name) {
            Some(Resolved(exprs, def_scope_id)) =>
              if exprs.is_empty() {
                incomplete = true
              } else {
                let def_scope = if def_scope_id >= 0 &&
                  def_scope_id < self.scopes.length() {
                  self.scopes[def_scope_id]
                } else {
                  empty_local_def_scope()
                }
                let mut idx = exprs.length() - 1
                while idx >= 0 {
                  let def_fe = exprs[idx]
                  stack.push(
                    (def_fe.file_idx, def_fe.expr, def_scope, cur_depth + 1),
                  )
                  idx -= 1
                }
              }
            Some(Shadowed) => incomplete = true
            None =>
              if !self.scope_is_shadowed_def(cur_scope, ref_name) &&
                !self.scope_has_enclosing_local(cur_scope, ref_name) {
                match self.root_defs_ast.get(ref_name) {
                  Some(exprs) if !exprs.is_empty() => {
                    let root_scope = self.scopes[0]
                    let mut idx = exprs.length() - 1
                    while idx >= 0 {
                      let def_fe = exprs[idx]
                      stack.push(
                        (
                          def_fe.file_idx,
                          def_fe.expr,
                          root_scope,
                          cur_depth + 1,
                        ),
                      )
                      idx -= 1
                    }
                  }
                  _ => incomplete = true
                }
              } else {
                incomplete = true
              }
          }
        }
      }
      Binary(And, left, right, _) => {
        stack.push((cur_file_idx, right, cur_scope, cur_depth + 1))
        stack.push((cur_file_idx, left, cur_scope, cur_depth + 1))
      }
      _ => incomplete = true
    }
  }
  // Pass 1: count across blocks which local `#Def`/`_#Def` names are declared
  // in multiple unified struct blocks and whether any block contains an Embed,
  // Comprehension, or dynamic field label.
  let def_decl_block_count : Map[String, Int32] = Map([])
  let mut any_block_complex = false
  for block in raw_blocks {
    let (_, decls, _, _) = block
    let seen_in_block : Map[String, Bool] = Map([])
    for d in decls {
      match d {
        Embed(_, _, _) | Comprehension(_, _, _) => {
          any_block_complex = true
          incomplete = true
        }
        Field(labels, _, _, _) if !labels.is_empty() =>
          match extract_static_field_name(labels[0]) {
            Some((name, Def)) | Some((name, HiddenDef)) =>
              if !seen_in_block.contains(name) {
                seen_in_block[name] = true
                let prev = def_decl_block_count.get(name).unwrap_or(0)
                def_decl_block_count[name] = prev + 1
              }
            Some(_) => ()
            None => incomplete = true
          }
        _ => ()
      }
    }
  }
  // Pass 2: derive each `Struct` block's own lexical `LocalDefScope` from its
  // defining `parent_scope` + its own declarations, and tag each emitted decl
  // with that defining scope.
  let out : Array[FileDecl] = []
  for block in raw_blocks {
    let (block_file_idx, decls, parent_scope, block_aliases) = block
    let block_scope : LocalDefScope = if is_root_struct {
      parent_scope
    } else {
      let block_shadowed : Map[String, Bool] = Map([])
      let block_locals : Map[String, Bool] = Map([])
      let block_defs : Map[String, LocalDefBinding] = Map([])
      for entry in collect_local_shadowed_defs(decls) {
        block_shadowed[entry.0] = true
      }
      for an in block_aliases {
        block_locals[an] = true
      }
      collect_local_struct_bindings(decls, block_locals)
      let mut block_complex = false
      let local_declared_defs : Map[String, Bool] = Map([])
      let local_single_defs : Map[String, Array[FileExpr]] = Map([])
      let ambiguous_local_defs : Map[String, Bool] = Map([])
      for d in decls {
        match d {
          Embed(_, _, _) | Comprehension(_, _, _) => block_complex = true
          Field(labels, rhs, _, _) if !labels.is_empty() =>
            match extract_static_field_name(labels[0]) {
              Some((name, Def)) | Some((name, HiddenDef)) => {
                local_declared_defs[name] = true
                if labels.length() == 1 {
                  let def_fe : FileExpr = {
                    file_idx: block_file_idx,
                    expr: rhs,
                  }
                  match local_single_defs.get(name) {
                    Some(arr) => arr.push(def_fe)
                    None => local_single_defs[name] = [def_fe]
                  }
                } else {
                  ambiguous_local_defs[name] = true
                }
              }
              _ => ()
            }
          _ => ()
        }
      }
      if block_complex {
        for f in eval_fields {
          block_locals[f.name] = true
          if f.kind == Def || f.kind == HiddenDef {
            block_shadowed[f.name] = true
            local_declared_defs[f.name] = true
          }
        }
      }
      if block_shadowed.is_empty() &&
        block_locals.is_empty() &&
        local_declared_defs.is_empty() {
        parent_scope
      } else {
        let scope = self.register_scope_unchecked(
          parent_scope.id,
          block_shadowed,
          block_locals,
          block_defs,
        )
        if !block_complex && !any_block_complex {
          for entry in local_single_defs {
            let name = entry.0
            if ambiguous_local_defs.contains(name) ||
              def_decl_block_count.get(name).unwrap_or(0) > 1 {
              block_defs[name] = Shadowed
            } else {
              block_defs[name] = Resolved(entry.1, scope.id)
            }
          }
          for entry in local_declared_defs {
            let name = entry.0
            if !local_single_defs.contains(name) ||
              ambiguous_local_defs.contains(name) ||
              def_decl_block_count.get(name).unwrap_or(0) > 1 {
              block_defs[name] = Shadowed
            }
          }
        } else {
          for entry in local_declared_defs {
            block_defs[entry.0] = Shadowed
          }
        }
        scope
      }
    }
    for d in decls {
      out.push({ file_idx: block_file_idx, decl: d, scope: block_scope, })
    }
  }
  (out, aliases, incomplete)
}

///|
/// Iteratively checks whether `expr` references top-level definition
/// `target_def` while enforcing step and depth budgets.
fn ast_expr_references_def(
  expr : @syntax.Expr,
  target_def : String,
  shadowed : Map[String, Bool],
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  let max_depth = budget.limits().max_depth
  let base_depth = budget.current_depth()
  let stack : Array[(@syntax.Expr, Map[String, Bool], Int32)] = [
    (expr, shadowed, 0),
  ]
  while !stack.is_empty() {
    let (cur, cur_shadowed, depth) = stack.pop().unwrap()
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if depth > max_depth || base_depth + depth > max_depth {
      raise SchemaError(
        @eval.CueError::new(
          ResourceLimit,
          @eval.LimitError::MaxDepthExceeded(base_depth + depth, max_depth).message(),
        ),
      )
    }
    match cur {
      Ident(name, Def, _) | Ident(name, HiddenDef, _) =>
        if name == target_def && !cur_shadowed.contains(name) {
          return true
        }
      Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
        stack.push((inner, cur_shadowed, depth + 1))
      Binary(_, l, r, _) => {
        stack.push((r, cur_shadowed, depth + 1))
        stack.push((l, cur_shadowed, depth + 1))
      }
      Struct(decls, _) => {
        let inner_shadowed = cur_shadowed.copy()
        for k in collect_local_shadowed_defs(decls) {
          inner_shadowed[k.0] = true
        }
        for decl in decls {
          match decl {
            Field(_, rhs, _, _) | Let(_, rhs, _) | Embed(rhs, _, _) =>
              stack.push((rhs, inner_shadowed, depth + 1))
            _ => ()
          }
        }
      }
      List(elems, tail_opt, _, _) => {
        match tail_opt {
          Some(t) => stack.push((t, cur_shadowed, depth + 1))
          None => ()
        }
        for elem in elems {
          match elem {
            Expr(e) => stack.push((e, cur_shadowed, depth + 1))
            Comprehension(_, body, _) =>
              stack.push((body, cur_shadowed, depth + 1))
          }
        }
      }
      Call(callee, args, _) => {
        for arg in args {
          stack.push((arg, cur_shadowed, depth + 1))
        }
        stack.push((callee, cur_shadowed, depth + 1))
      }
      Selector(target, _, _) => stack.push((target, cur_shadowed, depth + 1))
      Index(t, idx, _) => {
        stack.push((idx, cur_shadowed, depth + 1))
        stack.push((t, cur_shadowed, depth + 1))
      }
      Slice(t, lo, hi, _) => {
        match hi {
          Some(e) => stack.push((e, cur_shadowed, depth + 1))
          None => ()
        }
        match lo {
          Some(e) => stack.push((e, cur_shadowed, depth + 1))
          None => ()
        }
        stack.push((t, cur_shadowed, depth + 1))
      }
      _ => ()
    }
  }
  false
}

///|
/// Iteratively checks whether `expr` references any `#Def` / `_#Def`
/// identifier (conservatively flagging multi-declaration optional fields on a
/// struct that carries deferred recursive templates).
fn ast_expr_references_any_def(
  expr : @syntax.Expr,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  let max_depth = budget.limits().max_depth
  let base_depth = budget.current_depth()
  let stack : Array[(@syntax.Expr, Int32)] = [(expr, 0)]
  while !stack.is_empty() {
    let (cur, depth) = stack.pop().unwrap()
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    if depth > max_depth || base_depth + depth > max_depth {
      raise SchemaError(
        @eval.CueError::new(
          ResourceLimit,
          @eval.LimitError::MaxDepthExceeded(base_depth + depth, max_depth).message(),
        ),
      )
    }
    match cur {
      Ident(_, Def, _) | Ident(_, HiddenDef, _) => return true
      Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
        stack.push((inner, depth + 1))
      Binary(_, l, r, _) => {
        stack.push((r, depth + 1))
        stack.push((l, depth + 1))
      }
      Struct(decls, _) =>
        for decl in decls {
          match decl {
            Field(_, rhs, _, _) | Let(_, rhs, _) | Embed(rhs, _, _) =>
              stack.push((rhs, depth + 1))
            Comprehension(_, body_decls, sp) =>
              stack.push((Struct(body_decls, sp), depth + 1))
            _ => ()
          }
        }
      List(elems, tail_opt, _, _) => {
        match tail_opt {
          Some(t) => stack.push((t, depth + 1))
          None => ()
        }
        for elem in elems {
          match elem {
            Expr(e) => stack.push((e, depth + 1))
            Comprehension(_, body, _) => stack.push((body, depth + 1))
          }
        }
      }
      Call(callee, args, _) => {
        for arg in args {
          stack.push((arg, depth + 1))
        }
        stack.push((callee, depth + 1))
      }
      Selector(target, _, _) => stack.push((target, depth + 1))
      Index(t, idx, _) => {
        stack.push((idx, depth + 1))
        stack.push((t, depth + 1))
      }
      Slice(t, lo, hi, _) => {
        match hi {
          Some(e) => stack.push((e, depth + 1))
          None => ()
        }
        match lo {
          Some(e) => stack.push((e, depth + 1))
          None => ()
        }
        stack.push((t, depth + 1))
      }
      _ => ()
    }
  }
  false
}

///|
fn is_cue_predeclared_name(name : String) -> Bool {
  match name {
    "_"
    | "null"
    | "bool"
    | "string"
    | "bytes"
    | "number"
    | "int"
    | "float"
    | "uint"
    | "uint8"
    | "uint16"
    | "uint32"
    | "uint64"
    | "uint128"
    | "int8"
    | "int16"
    | "int32"
    | "int64"
    | "int128"
    | "float32"
    | "float64"
    | "rune"
    | "close"
    | "len"
    | "and"
    | "or"
    | "div"
    | "mod"
    | "quo"
    | "rem"
    | "matchN" => true
    _ => false
  }
}

///|
/// Collects all free identifier references `(name, kind, is_selector_target)` in
/// `expr` that are not bound within `expr` itself, checking step and depth
/// limits.
fn collect_free_idents_in_expr(
  expr : @syntax.Expr,
  bound : Map[String, Bool],
  out : Array[(String, @syntax.IdentKind, Bool)],
  budget : @eval.EvalBudget,
  is_selector_target~ : Bool = false,
) -> Unit raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  fn visit_clauses(
    clauses : Array[@syntax.Clause],
    cur_bound : Map[String, Bool],
  ) -> Map[String, Bool] raise SchemaError {
    let next_bound = cur_bound.copy()
    for cl in clauses {
      match cl {
        For(k_opt, v_name, iter_expr, _) => {
          collect_free_idents_in_expr(iter_expr, next_bound, out, budget)
          match k_opt {
            Some(k) => next_bound[k] = true
            None => ()
          }
          next_bound[v_name] = true
        }
        If(cond_expr, _) =>
          collect_free_idents_in_expr(cond_expr, next_bound, out, budget)
        Let(lname, rhs_expr, _) => {
          collect_free_idents_in_expr(rhs_expr, next_bound, out, budget)
          next_bound[lname] = true
        }
      }
    }
    next_bound
  }
  fn visit_decls(
    decls : Array[@syntax.Decl],
    cur_bound : Map[String, Bool],
  ) -> Unit raise SchemaError {
    let inner_bound = cur_bound.copy()
    collect_local_struct_bindings(decls, inner_bound)
    for decl in decls {
      match decl {
        Field(labels, rhs, _, _) => {
          let mut field_bound = inner_bound
          for i, fl in labels {
            if i > 0 {
              field_bound = field_bound.copy()
              match fl.alias_name {
                Some(a) => field_bound[a] = true
                None => ()
              }
              match fl.label {
                Ident(n, _, _) => field_bound[n] = true
                Pattern(Some(a), _, _) => field_bound[a] = true
                _ => ()
              }
            }
            match fl.label {
              DynamicExpr(e, _) =>
                collect_free_idents_in_expr(e, field_bound, out, budget)
              DynamicInterp(parts, _) =>
                for p in parts {
                  match p {
                    Expr(e) =>
                      collect_free_idents_in_expr(e, field_bound, out, budget)
                    Text(_) => ()
                  }
                }
              Pattern(_, key_expr, _) =>
                collect_free_idents_in_expr(key_expr, field_bound, out, budget)
              Ident(_, _, _) | StringLit(_, _) => ()
            }
          }
          collect_free_idents_in_expr(rhs, field_bound, out, budget)
        }
        Let(_, rhs, _) | Embed(rhs, _, _) =>
          collect_free_idents_in_expr(rhs, inner_bound, out, budget)
        Comprehension(clauses, body_decls, _) => {
          let cb = visit_clauses(clauses, inner_bound)
          visit_decls(body_decls, cb)
        }
        Ellipsis(_) | Attribute(_) => ()
      }
    }
  }
  match expr {
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_) => ()
    Ident(name, kind, _) =>
      if !bound.contains(name) {
        out.push((name, kind, is_selector_target))
      }
    StringInterp(parts, _) =>
      for p in parts {
        match p {
          Expr(e) => collect_free_idents_in_expr(e, bound, out, budget)
          Text(_) => ()
        }
      }
    BytesInterp(parts, _) =>
      for p in parts {
        match p {
          Expr(e) => collect_free_idents_in_expr(e, bound, out, budget)
          BytesChunk(_) => ()
        }
      }
    Paren(inner, _) =>
      collect_free_idents_in_expr(
        inner,
        bound,
        out,
        budget,
        is_selector_target~,
      )
    Unary(_, inner, _) => collect_free_idents_in_expr(inner, bound, out, budget)
    Binary(_, l, r, _) => {
      collect_free_idents_in_expr(l, bound, out, budget)
      collect_free_idents_in_expr(r, bound, out, budget)
    }
    Alias(name, inner, _) => {
      let inner_bound = bound.copy()
      inner_bound[name] = true
      collect_free_idents_in_expr(inner, inner_bound, out, budget)
    }
    Struct(decls, _) => visit_decls(decls, bound)
    List(elems, tail_opt, _, _) => {
      for elem in elems {
        match elem {
          Expr(e) => collect_free_idents_in_expr(e, bound, out, budget)
          Comprehension(clauses, body, _) => {
            let cb = visit_clauses(clauses, bound)
            collect_free_idents_in_expr(body, cb, out, budget)
          }
        }
      }
      match tail_opt {
        Some(t) => collect_free_idents_in_expr(t, bound, out, budget)
        None => ()
      }
    }
    Selector(target, _, _) =>
      collect_free_idents_in_expr(
        target,
        bound,
        out,
        budget,
        is_selector_target=true,
      )
    Index(t, idx, _) => {
      collect_free_idents_in_expr(t, bound, out, budget)
      collect_free_idents_in_expr(idx, bound, out, budget)
    }
    Slice(t, lo, hi, _) => {
      collect_free_idents_in_expr(t, bound, out, budget)
      match lo {
        Some(e) => collect_free_idents_in_expr(e, bound, out, budget)
        None => ()
      }
      match hi {
        Some(e) => collect_free_idents_in_expr(e, bound, out, budget)
        None => ()
      }
    }
    Call(callee, args, _) => {
      collect_free_idents_in_expr(callee, bound, out, budget)
      for arg in args {
        collect_free_idents_in_expr(arg, bound, out, budget)
      }
    }
  }
}

///|
fn strip_def_prefix(name : String) -> String {
  let chars = name.to_array()
  let start = if chars.length() >= 2 && chars[0] == '_' && chars[1] == '#' {
    2
  } else if chars.length() >= 1 && chars[0] == '#' {
    1
  } else {
    0
  }
  let buf = StringBuilder()
  for i in start..<chars.length() {
    buf.write_char(chars[i])
  }
  let res = buf.to_string()
  if res.is_empty() {
    "Def"
  } else {
    res
  }
}

///|
priv struct SchemaExporter {
  files : Array[@syntax.File]
  config : @eval.EvalConfig
  budget : @eval.EvalBudget
  root_defs_val : Map[String, @eval.Value]
  root_defs_ast : Map[String, Array[FileExpr]]
  root_regs_ast : Map[String, Array[FileExpr]]
  root_regular_fields : Map[String, Bool]
  root_hidden_fields : Map[String, Bool]
  file_lets : Array[Map[String, Bool]]
  file_imports : Array[Map[String, Bool]]
  def_to_key : Map[String, String]
  used_def_keys : Map[String, Bool]
  next_def_key_suffix : Map[String, Int32]
  needed_defs : Array[String]
  needed_set : Map[String, Bool]
  mut active_def : String?
  mut exported_unique_path : Array[String]?
  mut min_output_bytes : Int64
  has_dynamic_root_decls : Bool
  scopes : Array[LocalDefScope]
}

///|
fn SchemaExporter::new(
  files : Array[@syntax.File],
  config : @eval.EvalConfig,
  budget : @eval.EvalBudget,
  root_val : @eval.Value,
  top_info : TopLevelAstInfo,
) -> SchemaExporter {
  let root_defs_val : Map[String, @eval.Value] = Map([])
  let root_regular_fields : Map[String, Bool] = Map([])
  let root_hidden_fields : Map[String, Bool] = Map([])
  match root_val {
    Struct(s) =>
      for f in s.fields {
        match f.kind {
          Def | HiddenDef => root_defs_val[f.name] = f.value
          Regular => root_regular_fields[f.name] = true
          Hidden => root_hidden_fields[f.name] = true
        }
      }
    _ => ()
  }
  {
    files,
    config,
    budget,
    root_defs_val,
    root_defs_ast: top_info.defs,
    root_regs_ast: top_info.regs,
    root_regular_fields,
    root_hidden_fields,
    file_lets: top_info.file_lets,
    file_imports: top_info.file_imports,
    def_to_key: Map([]),
    used_def_keys: Map([]),
    next_def_key_suffix: Map([]),
    needed_defs: [],
    needed_set: Map([]),
    active_def: None,
    exported_unique_path: None,
    min_output_bytes: 0L,
    has_dynamic_root_decls: top_info.has_dynamic_decls,
    scopes: [empty_local_def_scope()],
  }
}

///|
fn SchemaExporter::register_scope_unchecked(
  self : SchemaExporter,
  parent_id : Int32,
  shadowed_defs : Map[String, Bool],
  enclosing_locals : Map[String, Bool],
  defs : Map[String, LocalDefBinding],
) -> LocalDefScope {
  let id = self.scopes.length()
  let scope : LocalDefScope = {
    id,
    parent_id,
    shadowed_defs,
    enclosing_locals,
    defs,
  }
  self.scopes.push(scope)
  scope
}

///|
fn SchemaExporter::register_scope(
  self : SchemaExporter,
  parent_scope : LocalDefScope,
  shadowed_defs : Map[String, Bool],
  enclosing_locals : Map[String, Bool],
  defs : Map[String, LocalDefBinding],
) -> LocalDefScope {
  if shadowed_defs.is_empty() && enclosing_locals.is_empty() && defs.is_empty() {
    return parent_scope
  }
  self.register_scope_unchecked(
    parent_scope.id,
    shadowed_defs,
    enclosing_locals,
    defs,
  )
}

///|
fn SchemaExporter::scope_lookup_def(
  self : SchemaExporter,
  scope : LocalDefScope,
  name : String,
) -> LocalDefBinding? {
  let mut cur = scope
  while true {
    match cur.defs.get(name) {
      Some(b) => return Some(b)
      None => ()
    }
    if cur.parent_id < 0 || cur.parent_id >= self.scopes.length() {
      return None
    }
    cur = self.scopes[cur.parent_id]
  }
  None
}

///|
fn SchemaExporter::scope_is_shadowed_def(
  self : SchemaExporter,
  scope : LocalDefScope,
  name : String,
) -> Bool {
  let mut cur = scope
  while true {
    if cur.shadowed_defs.contains(name) {
      return true
    }
    if cur.parent_id < 0 || cur.parent_id >= self.scopes.length() {
      return false
    }
    cur = self.scopes[cur.parent_id]
  }
  false
}

///|
fn SchemaExporter::scope_has_enclosing_local(
  self : SchemaExporter,
  scope : LocalDefScope,
  name : String,
) -> Bool {
  let mut cur = scope
  while true {
    if cur.enclosing_locals.contains(name) {
      return true
    }
    if cur.parent_id < 0 || cur.parent_id >= self.scopes.length() {
      return false
    }
    cur = self.scopes[cur.parent_id]
  }
  false
}

///|
fn SchemaExporter::is_close_shadowed_in_scope(
  self : SchemaExporter,
  file_idx : Int32,
  scope : LocalDefScope,
) -> Bool {
  if self.scope_has_enclosing_local(scope, "close") ||
    self.root_regular_fields.contains("close") ||
    self.root_regs_ast.contains("close") {
    return true
  }
  if file_idx >= 0 && file_idx < self.file_lets.length() {
    if self.file_lets[file_idx].contains("close") ||
      self.file_imports[file_idx].contains("close") {
      return true
    }
  }
  false
}

///|
fn SchemaExporter::charge_min_output(
  self : SchemaExporter,
  add_bytes : Int64,
) -> Unit raise SchemaError {
  if add_bytes <= 0L {
    return
  }
  let max_int = self.budget.limits().max_output_bytes
  let max_bytes = max_int.to_int64()
  if max_bytes < 0L ||
    self.min_output_bytes > max_bytes ||
    add_bytes > max_bytes - self.min_output_bytes {
    let msg = if add_bytes <= 2147483647L - self.min_output_bytes {
      @eval.LimitError::OutputBytesExceeded(
        (self.min_output_bytes + add_bytes).to_int(),
        max_int,
      ).message()
    } else {
      "output size (>2147483647 bytes) exceeds limit (\{max_int} bytes)"
    }
    raise SchemaError(@eval.CueError::new(ResourceLimit, msg))
  }
  self.min_output_bytes += add_bytes
}

///|
fn bigint_min_json_bytes(n : BigInt) -> Int64 {
  if n.is_zero() {
    return 1L
  }
  let sign_b : Int64 = if n < 0N { 1L } else { 0L }
  let abs_n = if n < 0N { -n } else { n }
  let bits = abs_n.bit_length()
  mul_log10_2_floor_lower(bits - 1) + 1L + sign_b
}

///|
fn js_val_min_scalar_bytes(v : JsVal) -> Int64 {
  match v {
    JsNull => 4L
    JsBool(true) => 4L
    JsBool(false) => 5L
    JsInt(n) => bigint_min_json_bytes(n)
    JsFloat(_) => 1L
    JsString(s) => utf8_string_byte_len(s).to_int64() + 2L
    JsArray(_) | JsObject(_) => 2L
  }
}

///|
fn SchemaExporter::register_def_ref(
  self : SchemaExporter,
  def_name : String,
) -> String {
  match self.def_to_key.get(def_name) {
    Some(k) => {
      if !self.needed_set.contains(def_name) {
        self.needed_set[def_name] = true
        self.needed_defs.push(def_name)
      }
      k
    }
    None => {
      let base = strip_def_prefix(def_name)
      let chosen = if !self.used_def_keys.contains(base) {
        base
      } else {
        let mut n = self.next_def_key_suffix.get(base).unwrap_or(2)
        let mut cand = "\{base}_\{n}"
        while self.used_def_keys.contains(cand) {
          n += 1
          cand = "\{base}_\{n}"
        }
        self.next_def_key_suffix[base] = n + 1
        cand
      }
      self.used_def_keys[chosen] = true
      self.def_to_key[def_name] = chosen
      if !self.needed_set.contains(def_name) {
        self.needed_set[def_name] = true
        self.needed_defs.push(def_name)
      }
      chosen
    }
  }
}

///|
fn SchemaExporter::make_ref_obj(
  self : SchemaExporter,
  def_name : String,
) -> JsVal raise SchemaError {
  let key = self.register_def_ref(def_name)
  let ptr = "#/$defs/" + escape_json_pointer_token(key)
  self.charge_min_output(utf8_string_byte_len(ptr).to_int64() + 11L)
  JsObject([("$ref", JsString(ptr))])
}

///|
fn extract_scalar_const_json(
  val : @eval.Value,
) -> Result[JsVal?, @eval.CueError] {
  match val {
    Null => Ok(Some(JsNull))
    Bool(b) => Ok(Some(JsBool(b)))
    Int(n) => Ok(Some(JsInt(n)))
    Float(d) =>
      match js_num_to_val(Float(d)) {
        Ok(jv) => Ok(Some(jv))
        Err(e) => Err(e)
      }
    String(s) => Ok(Some(JsString(s)))
    NumKind(nb) if nb.kind == Number && nb.excluded.is_empty() =>
      match (nb.lower, nb.upper) {
        (Some((lo, true)), Some((hi, true))) if @eval.compare_num(lo, hi) == 0 =>
          match js_num_to_val(lo) {
            Ok(jv) => Ok(Some(jv))
            Err(e) => Err(e)
          }
        _ => Ok(None)
      }
    _ => Ok(None)
  }
}

///|
fn SchemaExporter::extract_concrete_json_default_inner(
  self : SchemaExporter,
  val : @eval.Value,
  path : Array[String],
) -> JsVal? raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  match val {
    Null | Bool(_) | Int(_) | Float(_) | String(_) =>
      match extract_scalar_const_json(val) {
        Err(e) => {
          raise SchemaError({ ..e, path: path.copy(), })
          None
        }
        Ok(Some(jv)) => {
          self.charge_min_output(js_val_min_scalar_bytes(jv))
          Some(jv)
        }
        Ok(None) => None
      }
    List(l) =>
      if l.tail is Some(_) {
        None
      } else {
        self.charge_min_output(2L) // []
        let arr : Array[JsVal] = []
        for i, elem in l.elems {
          if i > 0 {
            self.charge_min_output(1L) // ,
          }
          match self.extract_concrete_json_default_inner(elem, path) {
            Some(jv) => arr.push(jv)
            None => return None
          }
        }
        Some(JsArray(arr))
      }
    Struct(s) => {
      self.charge_min_output(2L) // {}
      let entries : Array[(String, JsVal)] = []
      let mut field_count = 0
      for f in s.fields {
        if f.kind != Regular {
          continue
        }
        match f.constraint {
          Optional => continue
          Required => return None
          Normal => {
            let name_bytes = utf8_string_byte_len(f.name).to_int64()
            self.charge_min_output(
              name_bytes + 3L + (if field_count > 0 { 1L } else { 0L }),
            )
            field_count += 1
            match self.extract_concrete_json_default_inner(f.value, path) {
              Some(jv) => entries.push((f.name, jv))
              None => return None
            }
          }
        }
      }
      entries.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
      Some(JsObject(entries))
    }
    _ => None
  }
}

///|
/// Budgeted read-only concreteness check for JSON default values. Returns
/// `true` iff `val` can be converted to a concrete JSON value without
/// encountering non-concrete CUE nodes (e.g. `Top`, open lists, required
/// fields, type kinds, disjunctions), without charging `min_output_bytes`.
fn is_concrete_json_default_value(
  val : @eval.Value,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  match budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer budget.leave_depth()
  match val {
    Null | Bool(_) | Int(_) | Float(_) | String(_) => true
    List(l) =>
      if l.tail is Some(_) {
        false
      } else {
        for elem in l.elems {
          if !is_concrete_json_default_value(elem, budget) {
            return false
          }
        }
        true
      }
    Struct(s) => {
      for f in s.fields {
        if f.kind != Regular {
          continue
        }
        match f.constraint {
          Optional => continue
          Required => return false
          Normal =>
            if !is_concrete_json_default_value(f.value, budget) {
              return false
            }
        }
      }
      true
    }
    _ => false
  }
}

///|
/// Converts a concrete CUE default value into a `JsVal`, pre-checking
/// concreteness without charging output bytes so non-concrete defaults never
/// hit `ResourceLimit` prematurely, and then charging provable minimum JSON
/// bytes incrementally via `self.charge_min_output(...)` so huge concrete
/// list/struct defaults fail early under small `max_output_bytes` before
/// materializing the full `JsVal` tree.
fn SchemaExporter::extract_concrete_json_default(
  self : SchemaExporter,
  val : @eval.Value,
  path : Array[String],
) -> JsVal? raise SchemaError {
  if !is_concrete_json_default_value(val, self.budget) {
    return None
  }
  let saved_bytes = self.min_output_bytes
  self.charge_min_output(11L) // ,"default":
  match self.extract_concrete_json_default_inner(val, path) {
    Some(jv) => Some(jv)
    None => {
      self.min_output_bytes = saved_bytes
      None
    }
  }
}

///|
/// Verifies that a deferred recursive sub-expression originating from
/// `file_idx` can be safely evaluated at package root without capturing or
/// mis-resolving enclosing `let` bindings, local aliases, shadowed struct
/// fields/definitions, or file-scoped `let`/import bindings from `file_idx`
/// (while ignoring private `let`/import bindings from other files).
fn SchemaExporter::validate_deferred_ast_scope(
  self : SchemaExporter,
  expr : @syntax.Expr,
  file_idx : Int32,
  path : Array[String],
  local_scope : LocalDefScope,
) -> Unit raise SchemaError {
  let cur_file_lets : Map[String, Bool] = if file_idx >= 0 &&
    file_idx < self.file_lets.length() {
    self.file_lets[file_idx]
  } else {
    Map([])
  }
  let cur_file_imports : Map[String, Bool] = if file_idx >= 0 &&
    file_idx < self.file_imports.length() {
    self.file_imports[file_idx]
  } else {
    Map([])
  }
  let free : Array[(String, @syntax.IdentKind, Bool)] = []
  collect_free_idents_in_expr(expr, Map([]), free, self.budget)
  for item in free {
    let (name, kind, _) = item
    if self.scope_has_enclosing_local(local_scope, name) ||
      cur_file_lets.contains(name) {
      raise_schema_err(
        path,
        InvalidArg,
        "deferred recursive expression references enclosing local or shadowed binding `\{name}` which cannot be safely evaluated at package root",
      )
    }
    match kind {
      Def | HiddenDef =>
        if self.scope_is_shadowed_def(local_scope, name) {
          raise_schema_err(
            path,
            InvalidArg,
            "deferred recursive expression references shadowed definition `\{name}` which cannot be safely evaluated at package root",
          )
        } else if !self.root_defs_val.contains(name) &&
          !self.root_defs_ast.contains(name) {
          raise_schema_err(
            path,
            InvalidArg,
            "deferred recursive expression references non-root definition `\{name}` which cannot be safely evaluated at package root",
          )
        }
      Regular => {
        if cur_file_imports.contains(name) {
          raise_schema_err(
            path,
            InvalidArg,
            "deferred recursive expression references file-scoped import alias `\{name}` which cannot be safely evaluated at package root",
          )
        }
        let allowed = is_cue_predeclared_name(name) ||
          self.root_regular_fields.contains(name)
        if !allowed {
          raise_schema_err(
            path,
            InvalidArg,
            "deferred recursive expression references non-root identifier `\{name}` which cannot be safely evaluated at package root",
          )
        }
      }
      Hidden =>
        if !self.root_hidden_fields.contains(name) {
          raise_schema_err(
            path,
            InvalidArg,
            "deferred recursive expression references non-root hidden field `\{name}` which cannot be safely evaluated at package root",
          )
        }
    }
  }
}

///|
fn SchemaExporter::export_deferred_ast_expr_at_depth(
  self : SchemaExporter,
  file_expr : FileExpr,
  path : Array[String],
  local_scope : LocalDefScope,
  close_structs : Bool,
  target_depth : Int32,
) -> JsVal raise SchemaError {
  let extra = enter_depth_to(self.budget, target_depth - 1)
  defer leave_depth_n(self.budget, extra)
  self.export_deferred_ast_expr(file_expr, path, local_scope, close_structs)
}

///|
fn SchemaExporter::export_deferred_ast_expr(
  self : SchemaExporter,
  file_expr : FileExpr,
  path : Array[String],
  local_scope : LocalDefScope,
  close_structs : Bool,
) -> JsVal raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  let file_idx = file_expr.file_idx
  let close_allowed = !self.is_close_shadowed_in_scope(file_idx, local_scope)
  let (unwrapped, saw_close, unwrapped_depth) = unwrap_ast_with_close_depth(
    file_expr.expr,
    self.budget,
    self.budget.current_depth(),
    close_allowed,
  )
  let unwrap_extra = enter_depth_to(self.budget, unwrapped_depth)
  defer leave_depth_n(self.budget, unwrap_extra)
  let eff_close = close_structs || saw_close
  match unwrapped {
    Call(Ident("close", Regular, _), args, _) if !close_allowed &&
      args.length() == 1 => {
      raise_schema_err(
        path,
        InvalidArg,
        "deferred recursive expression calls shadowed `close` which cannot be safely unwrapped at package root",
      )
      JsObject([])
    }
    Ident("_", Regular, _) => JsObject([])
    Ident(name, Def, _) | Ident(name, HiddenDef, _) if !self.scope_is_shadowed_def(
        local_scope, name,
      ) &&
      !self.scope_has_enclosing_local(local_scope, name) &&
      self.root_defs_val.contains(name) => self.make_ref_obj(name)
    Null(_) => {
      self.charge_min_output(15L)
      JsObject([("type", JsString("null"))])
    }
    Binary(Or, l, r, _) => {
      let max_depth = self.budget.limits().max_depth
      let next_d = unwrapped_depth + 1
      if next_d > max_depth {
        raise SchemaError(
          @eval.CueError::new(
            ResourceLimit,
            @eval.LimitError::MaxDepthExceeded(next_d, max_depth).message(),
          ),
        )
      }
      let branches : Array[(@syntax.Expr, Bool, Int32)] = []
      let work : Array[(@syntax.Expr, Bool, Int32)] = [
        (r, eff_close, next_d),
        (l, eff_close, next_d),
      ]
      while !work.is_empty() {
        let (item_expr, item_close, item_depth) = work.pop().unwrap()
        match self.budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let (cur, cur_saw_close, cur_depth) = unwrap_ast_with_close_depth(
          item_expr,
          self.budget,
          item_depth,
          close_allowed,
        )
        let next_close = item_close || cur_saw_close
        match cur {
          Binary(Or, a, b, _) => {
            let child_d = cur_depth + 1
            if child_d > max_depth {
              raise SchemaError(
                @eval.CueError::new(
                  ResourceLimit,
                  @eval.LimitError::MaxDepthExceeded(child_d, max_depth).message(),
                ),
              )
            }
            work.push((b, next_close, child_d))
            work.push((a, next_close, child_d))
          }
          other => branches.push((other, next_close, cur_depth))
        }
      }
      self.charge_min_output(11L)
      let exported : Array[JsVal] = []
      for i, b_item in branches {
        let (b, b_close, b_depth) = b_item
        if i > 0 {
          self.charge_min_output(1L)
        }
        exported.push(
          self.export_deferred_ast_expr_at_depth(
            { file_idx, expr: b, },
            path,
            local_scope,
            b_close,
            b_depth,
          ),
        )
      }
      JsObject([("anyOf", JsArray(exported))])
    }
    Binary(And, _, _, _) => {
      raise_schema_err(
        path,
        InvalidArg,
        "recursive conjunction expression cannot be losslessly exported to JSON Schema",
      )
      JsObject([])
    }
    List(elems, tail_opt, has_ellipsis, _) =>
      if elems.is_empty() && has_ellipsis {
        self.charge_min_output(16L)
        match tail_opt {
          None => JsObject([("type", JsString("array"))])
          Some(t) =>
            JsObject([
              ("type", JsString("array")),
              (
                "items",
                self.export_deferred_ast_expr(
                  { file_idx, expr: t, },
                  path,
                  local_scope,
                  eff_close,
                ),
              ),
            ])
        }
      } else {
        raise_schema_err(
          path,
          InvalidArg,
          "complex recursive list expression cannot be exported to JSON Schema",
        )
        JsObject([])
      }
    other => {
      // Verify lexical scope safety BEFORE evaluating `other` at package root
      self.validate_deferred_ast_scope(other, file_idx, path, local_scope)
      // Non-recursive sub-expression (or struct referencing top-level `#Def`):
      // evaluate inside files scope and preserve definition closing semantics.
      let raw_ev = @eval.eval_files_expr_with_config(
        self.files,
        other,
        self.config,
      )
      let checked_ev = @eval.validate_determined_constraints(
        raw_ev,
        self.budget,
        validator?=self.config.validator_resolver,
      )
      let rt_errs = check_runtime_errors_in_value(checked_ev, path, self.budget)
      if !rt_errs.is_empty() {
        raise SchemaError(rt_errs[0])
      }
      let final_ev = if eff_close {
        let closed = @eval.close_value(checked_ev, self.budget)
        match closed {
          Bottom(errs) =>
            match @eval.first_resource_limit_error(errs) {
              Some(rl) => raise SchemaError(rl)
              None => closed
            }
          _ => closed
        }
      } else {
        checked_ev
      }
      self.export_value(
        final_ev,
        Some({ file_idx, expr: other, }),
        path,
        local_scope,
      )
    }
  }
}

///|
fn is_unconstrained_string_key(v : @eval.Value) -> Bool {
  match v {
    Top => true
    StringKind(sb, rc) =>
      sb.lower is None &&
      sb.upper is None &&
      sb.excluded.is_empty() &&
      rc.is_empty()
    _ => false
  }
}

///|
fn extract_single_positive_regex_key(v : @eval.Value) -> String? {
  match v {
    StringKind(sb, rc) =>
      if sb.lower is None &&
        sb.upper is None &&
        sb.excluded.is_empty() &&
        rc.positive.length() == 1 &&
        rc.negative.is_empty() {
        Some(rc.positive[0])
      } else {
        None
      }
    _ => None
  }
}

///|
fn is_exact_addl_props_exclusion_key(
  key_constraint : @eval.Value,
  prop_names : Array[String],
  pat_prop_regexes : Array[String],
) -> Bool {
  match key_constraint {
    StringKind(sb, rc) => {
      if sb.lower is Some(_) || sb.upper is Some(_) || !rc.positive.is_empty() {
        return false
      }
      // Build expected negative patterns: optional `^(?:escaped_p1|...)$` + all pat_prop_regexes.
      let expected_neg : Array[String] = []
      for p in pat_prop_regexes {
        expected_neg.push(p)
      }
      if !prop_names.is_empty() && sb.excluded.is_empty() {
        let sorted_props = prop_names.copy()
        sorted_props.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
        let alt_buf = StringBuilder()
        alt_buf.write_string("^(?:")
        for i, p in sorted_props {
          if i > 0 {
            alt_buf.write_char('|')
          }
          alt_buf.write_string(escape_re2_literal(p))
        }
        alt_buf.write_string(")$")
        expected_neg.push(alt_buf.to_string())
      } else if !prop_names.is_empty() {
        // Fallback `!=` exclusions must match prop_names exactly
        let sorted_props = prop_names.copy()
        sorted_props.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
        let sorted_excl = sb.excluded.copy()
        sorted_excl.sort_by(fn(a, b) { @eval.compare_cue_string(a, b) })
        if sorted_props != sorted_excl {
          return false
        }
      } else if !sb.excluded.is_empty() {
        return false
      }
      expected_neg.sort()
      let uniq_expected : Array[String] = []
      for s in expected_neg {
        if uniq_expected.is_empty() ||
          uniq_expected[uniq_expected.length() - 1] != s {
          uniq_expected.push(s)
        }
      }
      rc.negative == uniq_expected
    }
    _ => false
  }
}

///|
fn SchemaExporter::validate_single_closed_rule(
  self : SchemaExporter,
  s : @eval.StructValue,
  path : Array[String],
) -> Unit raise SchemaError {
  if s.closed_rules.length() > 1 {
    raise_schema_err(
      path,
      InvalidArg,
      "struct with multiple closedness clauses cannot be losslessly exported to JSON Schema",
    )
  }
  if s.closed_rules.is_empty() {
    return
  }
  let rule = s.closed_rules[0]
  let pat_keys : Array[@eval.Value] = []
  for p in s.patterns {
    pat_keys.push(p.key_constraint)
  }
  // Every pattern allowed by the closed rule must exist in s.patterns
  for rpat in rule.patterns {
    if !pat_keys.contains(rpat) {
      raise_schema_err(
        path,
        InvalidArg,
        "closed struct rule contains unrepresented pattern key constraint",
      )
    }
  }
  // Conversely, when closed without allow_all, every pattern in s.patterns must
  // be allowed by rule.patterns so export never widens keys rejected by CUE.
  if !rule.allow_all {
    for p in s.patterns {
      if !rule.patterns.contains(p.key_constraint) {
        raise_schema_err(
          path,
          InvalidArg,
          "struct pattern key constraint `\{format_value(p.key_constraint)}` is disallowed by closedness rule",
        )
      }
    }
  }
  let reg_names : Map[String, Bool] = Map([])
  for f in s.fields {
    if f.kind == Regular {
      reg_names[f.name] = true
      // Verify every declared regular field is actually permitted by `rule`
      let mut allowed = rule.allow_all || rule.fields.contains(f.name)
      if !allowed {
        for rpat in rule.patterns {
          match @eval.unify(@eval.Value::String(f.name), rpat, self.budget) {
            Bottom(errs) =>
              match @eval.first_resource_limit_error(errs) {
                Some(rl) => raise SchemaError(rl)
                None => ()
              }
            _ => {
              allowed = true
              break
            }
          }
        }
      }
      if !allowed {
        raise_schema_err(
          push_path(path, f.name),
          InvalidArg,
          "optional field `\{f.name}` is disallowed by struct closedness rule",
        )
      }
    }
  }
  // Verify `rule.fields` does not silently permit extra undeclared names
  for rf in rule.fields {
    if !reg_names.contains(rf) {
      raise_schema_err(
        path,
        InvalidArg,
        "closed struct allows undeclared field `\{rf}` not present in properties",
      )
    }
  }
}

///|
fn SchemaExporter::export_struct(
  self : SchemaExporter,
  s : @eval.StructValue,
  ast_hint : FileExpr?,
  path : Array[String],
  local_scope : LocalDefScope,
  is_root_struct~ : Bool = false,
  root_decls? : Array[FileDecl],
) -> JsVal raise SchemaError {
  // Check aliased patterns (key-dependent values cannot be represented in JSON Schema)
  for p in s.patterns {
    if p.alias_name is Some(_) {
      raise_schema_err(
        path,
        InvalidArg,
        "aliased pattern constraint `[K=...]` cannot be losslessly exported to JSON Schema",
      )
    }
  }
  let is_closed = !s.closed_rules.is_empty() && !s.allow_ellipsis
  if is_closed {
    self.validate_single_closed_rule(s, path)
  }
  // Extract scope-tagged AST child hints if available (using iterative budgeted traversal)
  let field_hints : Map[String, Array[ScopedFileExpr]] = Map([])
  let ambiguous_fields : Map[String, Bool] = Map([])
  let mut hints_incomplete = false
  let fallback_shadowed : Map[String, Bool] = Map([])
  let fallback_locals : Map[String, Bool] = Map([])
  match root_decls {
    Some(rdecls) =>
      if self.has_dynamic_root_decls {
        hints_incomplete = true
      } else {
        let (rhints, rambig) = collect_struct_field_ast_hints(rdecls)
        for entry in rhints {
          field_hints[entry.0] = entry.1
        }
        for entry in rambig {
          ambiguous_fields[entry.0] = true
        }
      }
    None =>
      match ast_hint {
        Some(fe) => {
          let (fdecls, alias_names, decls_incomplete) = self.extract_struct_decls_from_ast(
            fe,
            local_scope,
            s.fields,
            is_root_struct,
            Map([]),
          )
          if decls_incomplete {
            hints_incomplete = true
          } else {
            let (fhints, fambig) = collect_struct_field_ast_hints(fdecls)
            for entry in fhints {
              field_hints[entry.0] = entry.1
            }
            for entry in fambig {
              ambiguous_fields[entry.0] = true
            }
          }
          if !is_root_struct {
            let raw_decls : Array[@syntax.Decl] = []
            for fd in fdecls {
              raw_decls.push(fd.decl)
            }
            for entry in collect_local_shadowed_defs(raw_decls) {
              fallback_shadowed[entry.0] = true
            }
            for an in alias_names {
              fallback_locals[an] = true
            }
            collect_local_struct_bindings(raw_decls, fallback_locals)
          }
        }
        None => hints_incomplete = true
      }
  }
  if !is_root_struct {
    for f in s.fields {
      fallback_locals[f.name] = true
      if f.kind == Def || f.kind == HiddenDef {
        fallback_shadowed[f.name] = true
      }
    }
  }
  let fallback_scope : LocalDefScope = if is_root_struct {
    local_scope
  } else {
    let fb_defs : Map[String, LocalDefBinding] = Map([])
    for f in s.fields {
      if f.kind == Def || f.kind == HiddenDef {
        fb_defs[f.name] = Shadowed
      }
    }
    self.register_scope(
      local_scope, fallback_shadowed, fallback_locals, fb_defs,
    )
  }
  // Collect regular fields
  let regular_fields : Array[@eval.StructField] = []
  let prop_names : Array[String] = []
  for f in s.fields {
    if f.kind == Regular {
      regular_fields.push(f)
      prop_names.push(f.name)
    }
  }
  regular_fields.sort_by(fn(a, b) { @eval.compare_cue_string(a.name, b.name) })
  // Charge provable minimum serialized bytes early before materializing child JsVals
  self.charge_min_output(17L) // {"type":"object"}
  if !regular_fields.is_empty() {
    self.charge_min_output(15L) // ,"properties":{}
  }
  // Classify pattern constraints
  let catch_all_vals : Array[@eval.Value] = []
  let pat_prop_map : Array[(String, @eval.Value)] = []
  let pat_prop_names : Array[String] = []
  let other_patterns : Array[@eval.PatternConstraint] = []
  for p in s.patterns {
    if is_unconstrained_string_key(p.key_constraint) {
      catch_all_vals.push(p.value_constraint)
    } else {
      match extract_single_positive_regex_key(p.key_constraint) {
        Some(pat) => {
          let mut merged = false
          for i, existing in pat_prop_map {
            if existing.0 == pat {
              let unified = @eval.unify(
                existing.1,
                p.value_constraint,
                self.budget,
              )
              pat_prop_map[i] = (pat, unified)
              merged = true
              break
            }
          }
          if !merged {
            pat_prop_map.push((pat, p.value_constraint))
            pat_prop_names.push(pat)
          }
        }
        None => other_patterns.push(p)
      }
    }
  }
  let mut addl_excl_val : @eval.Value? = None
  for p in other_patterns {
    if is_exact_addl_props_exclusion_key(
        p.key_constraint,
        prop_names,
        pat_prop_names,
      ) {
      addl_excl_val = match addl_excl_val {
        None => Some(p.value_constraint)
        Some(prev) => Some(@eval.unify(prev, p.value_constraint, self.budget))
      }
    } else {
      raise_schema_err(
        path,
        InvalidArg,
        "complex struct pattern key constraint `\{format_value(p.key_constraint)}` cannot be losslessly exported to JSON Schema",
      )
    }
  }
  // Export properties and required list
  let props_out : Array[(String, JsVal)] = []
  let req_out : Array[JsVal] = []
  let can_use_field_hint = s.patterns.is_empty() && !hints_incomplete
  for i, f in regular_fields {
    let name_bytes = utf8_string_byte_len(f.name).to_int64()
    self.charge_min_output(name_bytes + 3L + (if i > 0 { 1L } else { 0L }))
    if f.constraint != Optional {
      self.charge_min_output(
        name_bytes + 2L + (if req_out.is_empty() { 0L } else { 1L }),
      )
    }
    let fpath = push_path(path, f.name)
    let raw_hints = field_hints.get(f.name)
    let f_hint : ScopedFileExpr? = if can_use_field_hint &&
      !ambiguous_fields.contains(f.name) {
      match raw_hints {
        Some(arr) if arr.length() == 1 => Some(arr[0])
        _ => None
      }
    } else {
      None
    }
    let is_deferred_rec = !s.deferred_ids.is_empty() &&
      f.constraint == Optional &&
      f.value == Top
    let is_self_rec_or_opt = if !is_deferred_rec &&
      f.constraint == Optional &&
      can_use_field_hint {
      match (self.active_def, f_hint) {
        (Some(def_n), Some(h_fe)) => {
          let allow_close = !self.is_close_shadowed_in_scope(
            h_fe.file_idx,
            h_fe.scope,
          )
          match unwrap_ast_expr(h_fe.expr, self.budget, allow_close~) {
            Binary(Or, _, _, _) =>
              if self.scope_is_shadowed_def(h_fe.scope, def_n) {
                false
              } else {
                ast_expr_references_def(h_fe.expr, def_n, Map([]), self.budget)
              }
            _ => false
          }
        }
        _ => false
      }
    } else {
      false
    }
    let has_unaccounted_deferred = if !is_deferred_rec &&
      !is_self_rec_or_opt &&
      f.constraint == Optional &&
      (!s.deferred_ids.is_empty() || self.active_def is Some(_)) {
      if !can_use_field_hint || ambiguous_fields.contains(f.name) {
        true
      } else {
        match raw_hints {
          None => true
          Some(arr) =>
            if arr.length() == 1 {
              match self.active_def {
                Some(def_n) =>
                  if self.scope_is_shadowed_def(arr[0].scope, def_n) {
                    false
                  } else {
                    ast_expr_references_def(
                      arr[0].expr,
                      def_n,
                      Map([]),
                      self.budget,
                    )
                  }
                None => false
              }
            } else {
              let mut any_def_ref = false
              for h in arr {
                if ast_expr_references_any_def(h.expr, self.budget) {
                  any_def_ref = true
                  break
                }
              }
              any_def_ref
            }
        }
      }
    } else {
      false
    }
    let f_schema = if has_unaccounted_deferred {
      raise_schema_err(
        fpath,
        InvalidArg,
        "deferred recursive optional field `\{f.name}` could not be losslessly resolved because additional constraints apply",
      )
      JsObject([])
    } else if is_deferred_rec || is_self_rec_or_opt {
      match f_hint {
        Some(h_expr) =>
          // Deferred recursive optional fields only arise inside `#Def`
          // definitions where CUE's `close_value` closes nested structs without `...`.
          self.export_deferred_ast_expr(
            { file_idx: h_expr.file_idx, expr: h_expr.expr, },
            fpath,
            h_expr.scope,
            true,
          )
        None => {
          raise_schema_err(
            fpath,
            InvalidArg,
            "deferred recursive optional field `\{f.name}` could not be resolved to a $ref",
          )
          JsObject([])
        }
      }
    } else {
      let (child_hint, child_scope) : (FileExpr?, LocalDefScope) = if can_use_field_hint {
        match f_hint {
          Some(h) => (Some({ file_idx: h.file_idx, expr: h.expr, }), h.scope)
          None => (None, fallback_scope)
        }
      } else {
        (None, fallback_scope)
      }
      self.export_value(f.value, child_hint, fpath, child_scope)
    }
    props_out.push((f.name, f_schema))
    if f.constraint != Optional {
      req_out.push(JsString(f.name))
    }
  }
  let obj : Array[(String, JsVal)] = [("type", JsString("object"))]
  if !props_out.is_empty() {
    obj.push(("properties", JsObject(props_out)))
  }
  if !req_out.is_empty() {
    obj.push(("required", JsArray(req_out)))
  }
  let catch_all_unified : @eval.Value? = if catch_all_vals.is_empty() {
    None
  } else {
    let mut acc = catch_all_vals[0]
    for i in 1..<catch_all_vals.length() {
      acc = @eval.unify(acc, catch_all_vals[i], self.budget)
    }
    Some(acc)
  }
  if !pat_prop_map.is_empty() {
    pat_prop_map.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
    let pp_out : Array[(String, JsVal)] = []
    for i, entry in pat_prop_map {
      let (pat, pval) = entry
      validate_export_portable_regex(pat, path, self.budget)
      self.charge_min_output(
        utf8_string_byte_len(pat).to_int64() +
        3L +
        (if i > 0 { 1L } else { 0L }),
      )
      let eff_val = match catch_all_unified {
        Some(ca) => @eval.unify(pval, ca, self.budget)
        None => pval
      }
      pp_out.push((pat, self.export_value(eff_val, None, path, fallback_scope)))
    }
    obj.push(("patternProperties", JsObject(pp_out)))
  }
  match (catch_all_unified, addl_excl_val) {
    (Some(ca), Some(ex)) => {
      let combined = @eval.unify(ca, ex, self.budget)
      obj.push(
        (
          "additionalProperties",
          self.export_value(combined, None, path, fallback_scope),
        ),
      )
    }
    (Some(ca), None) =>
      obj.push(
        (
          "additionalProperties",
          self.export_value(ca, None, path, fallback_scope),
        ),
      )
    (None, Some(ex)) =>
      obj.push(
        (
          "additionalProperties",
          self.export_value(ex, None, path, fallback_scope),
        ),
      )
    (None, None) => obj.push(("additionalProperties", JsBool(!is_closed)))
  }
  JsObject(obj)
}

///|
fn SchemaExporter::export_list(
  self : SchemaExporter,
  l : @eval.ListValue,
  ast_hint : FileExpr?,
  path : Array[String],
  local_scope : LocalDefScope,
) -> JsVal raise SchemaError {
  self.charge_min_output(16L) // {"type":"array"}
  let elem_hints : Array[FileExpr?] = []
  let mut tail_hint : FileExpr? = None
  match ast_hint {
    Some(fe) => {
      let allow_close = !self.is_close_shadowed_in_scope(
        fe.file_idx,
        local_scope,
      )
      match unwrap_ast_expr(fe.expr, self.budget, allow_close~) {
        List(ast_elems, ast_tail, _, _) => {
          for ae in ast_elems {
            match ae {
              Expr(e) =>
                elem_hints.push(Some({ file_idx: fe.file_idx, expr: e, }))
              Comprehension(_, _, _) => elem_hints.push(None)
            }
          }
          tail_hint = match ast_tail {
            Some(t) => Some({ file_idx: fe.file_idx, expr: t, })
            None => None
          }
        }
        _ => ()
      }
    }
    None => ()
  }
  let obj : Array[(String, JsVal)] = [("type", JsString("array"))]
  if l.elems.is_empty() {
    match l.tail {
      None => obj.push(("maxItems", JsInt(BigInt::from_int(0))))
      Some(Top) => ()
      Some(t) =>
        obj.push(("items", self.export_value(t, tail_hint, path, local_scope)))
    }
  } else {
    let prefix_out : Array[JsVal] = []
    for i, elem in l.elems {
      if i > 0 {
        self.charge_min_output(1L)
      }
      let eh = if i < elem_hints.length() { elem_hints[i] } else { None }
      prefix_out.push(
        self.export_value(elem, eh, push_path(path, i.to_string()), local_scope),
      )
    }
    let k = BigInt::from_int(l.elems.length())
    obj.push(("prefixItems", JsArray(prefix_out)))
    obj.push(("minItems", JsInt(k)))
    match l.tail {
      None => {
        obj.push(("maxItems", JsInt(k)))
        obj.push(("items", JsBool(false)))
      }
      Some(Top) => ()
      Some(t) =>
        obj.push(("items", self.export_value(t, tail_hint, path, local_scope)))
    }
  }
  JsObject(obj)
}

///|
fn SchemaExporter::export_num_bounds(
  self : SchemaExporter,
  nb : @eval.NumBounds,
  path : Array[String],
) -> JsVal raise SchemaError {
  // Singleton exact `>=v & <=v` on `number` -> `{"const": v}`
  if nb.kind == Number && nb.excluded.is_empty() {
    match (nb.lower, nb.upper) {
      (Some((lo, true)), Some((hi, true))) if @eval.compare_num(lo, hi) == 0 =>
        match js_num_to_val(lo) {
          Ok(jv) => {
            self.charge_min_output(10L + js_val_min_scalar_bytes(jv))
            return JsObject([("const", jv)])
          }
          Err(e) => raise SchemaError({ ..e, path: path.copy(), })
        }
      _ => ()
    }
  }
  let type_name = match nb.kind {
    Int => "integer"
    Number => "number"
    Float => {
      raise_schema_err(
        path,
        InvalidArg,
        "CUE `float` cannot be losslessly represented in JSON Schema 2020-12",
      )
      "number"
    }
  }
  self.charge_min_output(17L) // {"type":"number"} <= {"type":"integer"}
  let obj : Array[(String, JsVal)] = [("type", JsString(type_name))]
  match nb.lower {
    Some((v, inc)) =>
      match js_num_to_val(v) {
        Ok(jv) =>
          obj.push((if inc { "minimum" } else { "exclusiveMinimum" }, jv))
        Err(e) => raise SchemaError({ ..e, path: path.copy(), })
      }
    None => ()
  }
  match nb.upper {
    Some((v, inc)) =>
      match js_num_to_val(v) {
        Ok(jv) =>
          obj.push((if inc { "maximum" } else { "exclusiveMaximum" }, jv))
        Err(e) => raise SchemaError({ ..e, path: path.copy(), })
      }
    None => ()
  }
  if !nb.excluded.is_empty() {
    let excl : Array[JsVal] = []
    for e in nb.excluded {
      match js_num_to_val(e) {
        Ok(jv) => {
          self.charge_min_output(js_val_min_scalar_bytes(jv))
          excl.push(jv)
        }
        Err(err) => raise SchemaError({ ..err, path: path.copy(), })
      }
    }
    obj.push(("not", JsObject([("enum", JsArray(excl))])))
  }
  JsObject(obj)
}

///|
fn SchemaExporter::export_string_kind(
  self : SchemaExporter,
  sb : @eval.StringBounds,
  rc : @eval.RegexConstraints,
  path : Array[String],
) -> JsVal raise SchemaError {
  if sb.lower is Some(_) || sb.upper is Some(_) {
    raise_schema_err(
      path,
      InvalidArg,
      "string lexicographic ordering bounds (<, <=, >, >=) cannot be exported to JSON Schema",
    )
  }
  for p in rc.positive {
    validate_export_portable_regex(p, path, self.budget)
  }
  for np in rc.negative {
    validate_export_portable_regex(np, path, self.budget)
  }
  self.charge_min_output(17L) // {"type":"string"}
  let obj : Array[(String, JsVal)] = [("type", JsString("string"))]
  let all_of : Array[JsVal] = []
  if rc.positive.length() == 1 {
    self.charge_min_output(
      utf8_string_byte_len(rc.positive[0]).to_int64() + 12L,
    )
    obj.push(("pattern", JsString(rc.positive[0])))
  } else if rc.positive.length() > 1 {
    for p in rc.positive {
      self.charge_min_output(utf8_string_byte_len(p).to_int64() + 12L)
      all_of.push(JsObject([("pattern", JsString(p))]))
    }
  }
  let neg_clauses : Array[JsVal] = []
  if !sb.excluded.is_empty() {
    let excl : Array[JsVal] = []
    for s in sb.excluded {
      self.charge_min_output(utf8_string_byte_len(s).to_int64() + 2L)
      excl.push(JsString(s))
    }
    neg_clauses.push(JsObject([("enum", JsArray(excl))]))
  }
  for np in rc.negative {
    self.charge_min_output(utf8_string_byte_len(np).to_int64() + 12L)
    neg_clauses.push(JsObject([("pattern", JsString(np))]))
  }
  if neg_clauses.length() == 1 {
    obj.push(("not", neg_clauses[0]))
  } else if neg_clauses.length() > 1 {
    obj.push(("not", JsObject([("anyOf", JsArray(neg_clauses))])))
  }
  if !all_of.is_empty() {
    obj.push(("allOf", JsArray(all_of)))
  }
  JsObject(obj)
}

///|
fn merge_min_kw(obj : Array[(String, JsVal)], key : String, n : BigInt) -> Unit {
  match js_obj_get(obj, key) {
    Some(JsInt(prev)) => if n > prev { js_obj_set(obj, key, JsInt(n)) }
    _ => js_obj_set(obj, key, JsInt(n))
  }
}

///|
fn merge_max_kw(obj : Array[(String, JsVal)], key : String, n : BigInt) -> Unit {
  match js_obj_get(obj, key) {
    Some(JsInt(prev)) => if n < prev { js_obj_set(obj, key, JsInt(n)) }
    _ => js_obj_set(obj, key, JsInt(n))
  }
}

///|
fn push_all_of_entry(obj : Array[(String, JsVal)], item : JsVal) -> Unit {
  match js_obj_get(obj, "allOf") {
    Some(JsArray(arr)) => {
      let next = arr.copy()
      next.push(item)
      js_obj_set(obj, "allOf", JsArray(next))
    }
    _ => js_obj_set(obj, "allOf", JsArray([item]))
  }
}

///|
fn js_obj_remove(entries : Array[(String, JsVal)], key : String) -> Unit {
  let mut i = 0
  while i < entries.length() {
    if entries[i].0 == key {
      let _ = entries.remove(i)
    } else {
      i += 1
    }
  }
}

///|
fn intersect_json_types(a : String, b : String) -> String? {
  if a == b {
    Some(a)
  } else if (a == "number" && b == "integer") ||
    (a == "integer" && b == "number") {
    Some("integer")
  } else {
    None
  }
}

///|
fn js_val_matches_type(v : JsVal, req_t : String) -> Bool {
  match (v, req_t) {
    (JsNull, "null") => true
    (JsBool(_), "boolean") => true
    (JsString(_), "string") => true
    (JsArray(_), "array") => true
    (JsObject(_), "object") => true
    (JsInt(_), "integer") | (JsInt(_), "number") => true
    (JsFloat(_), "number") => true
    (JsFloat(d), "integer") => d.is_exact_int()
    _ => false
  }
}

///|
fn js_schema_may_match_type(schema : JsVal, req_t : String) -> Bool {
  match schema {
    JsBool(false) => false
    JsBool(true) => true
    JsObject(entries) => {
      match js_obj_get(entries, "type") {
        Some(JsString(t)) =>
          if intersect_json_types(t, req_t) is None {
            return false
          }
        Some(JsArray(ts)) => {
          let mut any_ok = false
          for item in ts {
            match item {
              JsString(t) if intersect_json_types(t, req_t) is Some(_) => {
                any_ok = true
                break
              }
              _ => ()
            }
          }
          if !any_ok {
            return false
          }
        }
        _ => ()
      }
      match js_obj_get(entries, "const") {
        Some(cv) => if !js_val_matches_type(cv, req_t) { return false }
        None => ()
      }
      match js_obj_get(entries, "enum") {
        Some(JsArray(vals)) => {
          let mut any_ok = false
          for v in vals {
            if js_val_matches_type(v, req_t) {
              any_ok = true
              break
            }
          }
          if !any_ok {
            return false
          }
        }
        _ => ()
      }
      match js_obj_get(entries, "anyOf") {
        Some(JsArray(branches)) => {
          let mut any_ok = false
          for b in branches {
            if js_schema_may_match_type(b, req_t) {
              any_ok = true
              break
            }
          }
          if !any_ok {
            return false
          }
        }
        _ => ()
      }
      true
    }
    _ => true
  }
}

///|
fn intersect_schema_obj_with_type(
  obj : Array[(String, JsVal)],
  req_t : String,
  path : Array[String],
) -> Unit raise SchemaError {
  match js_obj_get(obj, "type") {
    Some(JsString(cur_t)) =>
      match intersect_json_types(cur_t, req_t) {
        Some(merged) => js_obj_set(obj, "type", JsString(merged))
        None =>
          raise_schema_err(
            path,
            InvalidArg,
            "validator requires JSON type `\{req_t}` which is incompatible with base type `\{cur_t}`",
          )
      }
    Some(JsArray(ts)) => {
      let kept : Array[JsVal] = []
      for item in ts {
        match item {
          JsString(cur_t) =>
            match intersect_json_types(cur_t, req_t) {
              Some(merged) => kept.push(JsString(merged))
              None => ()
            }
          _ => ()
        }
      }
      if kept.is_empty() {
        raise_schema_err(
          path,
          InvalidArg,
          "validator requires JSON type `\{req_t}` which is incompatible with base `type` constraint",
        )
      } else if kept.length() == 1 {
        js_obj_set(obj, "type", kept[0])
      } else {
        js_obj_set(obj, "type", JsArray(kept))
      }
    }
    _ => {
      match js_obj_get(obj, "const") {
        Some(cv) =>
          if !js_val_matches_type(cv, req_t) {
            raise_schema_err(
              path,
              InvalidArg,
              "validator requires JSON type `\{req_t}` which is incompatible with base `const` value",
            )
          } else {
            return
          }
        None => ()
      }
      match js_obj_get(obj, "enum") {
        Some(JsArray(vals)) => {
          let mut any_ok = false
          for v in vals {
            if js_val_matches_type(v, req_t) {
              any_ok = true
              break
            }
          }
          if !any_ok {
            raise_schema_err(
              path,
              InvalidArg,
              "validator requires JSON type `\{req_t}` which is incompatible with base `enum` values",
            )
          }
        }
        _ => ()
      }
      match js_obj_get(obj, "anyOf") {
        Some(JsArray(branches)) => {
          let mut any_ok = false
          for b in branches {
            if js_schema_may_match_type(b, req_t) {
              any_ok = true
              break
            }
          }
          if !any_ok {
            raise_schema_err(
              path,
              InvalidArg,
              "validator requires JSON type `\{req_t}` which is incompatible with all base `anyOf` branches",
            )
          }
        }
        _ => ()
      }
      js_obj_set(obj, "type", JsString(req_t))
    }
  }
  // Drop any `default` annotation whose value does not satisfy the required type
  match js_obj_get(obj, "default") {
    Some(dv) if !js_val_matches_type(dv, req_t) => js_obj_remove(obj, "default")
    _ => ()
  }
}

///|
fn is_matchn_at_least_one(nb : @eval.NumBounds) -> Bool {
  if nb.kind == Float || nb.upper is Some(_) || !nb.excluded.is_empty() {
    return false
  }
  match nb.lower {
    Some((v, true)) =>
      @eval.compare_num(v, @eval.NumValue::int(BigInt::from_int(1))) == 0
    Some((v, false)) =>
      @eval.compare_num(v, @eval.NumValue::int(BigInt::from_int(0))) == 0
    None => false
  }
}

///|
fn unique_cue_scalar_domain(
  v : @eval.Value,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  unique_proof_step(budget)
  defer budget.leave_depth()
  match v {
    Null | BoolKind | Bool(_) | StringKind(_, _) | String(_) => true
    Disjunction(d) => {
      if d.default_eliminated || d.items.is_empty() {
        return false
      }
      for item in d.items {
        if item.is_default || !unique_cue_scalar_domain(item.value, budget) {
          return false
        }
      }
      true
    }
    Constrained(inner, cs) => {
      // Known string validators can only restrict an already string-only
      // domain; they don't add composite provider identity or numeric kinds.
      match inner {
        StringKind(_, _) | String(_) => ()
        _ => return false
      }
      for c in cs {
        match budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match c {
          Builtin("strings", "MinRunes", _)
          | Builtin("strings", "MaxRunes", _) => ()
          _ => return false
        }
      }
      true
    }
    _ => false
  }
}

///|
fn unique_cue_domain_number_free(
  v : @eval.Value,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  unique_proof_step(budget)
  defer budget.leave_depth()
  match v {
    Null | BoolKind | Bool(_) | StringKind(_, _) | String(_) => true
    List(l) => {
      for e in l.elems {
        if !unique_cue_domain_number_free(e, budget) {
          return false
        }
      }
      match l.tail {
        None => true
        Some(e) => unique_cue_domain_number_free(e, budget)
      }
    }
    Struct(s) => {
      // Only closed explicit field domains, with no unresolved providers or
      // pattern constraints.  An open struct may contain numeric values even
      // though all currently visible fields are strings.
      if s.allow_ellipsis ||
        s.closed_rules.is_empty() ||
        !s.patterns.is_empty() ||
        !s.deferred_ids.is_empty() {
        return false
      }
      let known : Map[String, Bool] = Map([])
      for f in s.fields {
        if f.kind != Regular || !unique_cue_domain_number_free(f.value, budget) {
          return false
        }
        known[f.name] = true
      }
      for rule in s.closed_rules {
        if rule.allow_all || !rule.patterns.is_empty() {
          return false
        }
        for name in rule.fields {
          match budget.consume_step() {
            Err(e) =>
              raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
            Ok(_) => ()
          }
          if !known.contains(name) {
            return false
          }
        }
      }
      true
    }
    // Only primitive disjunctions and known scalar constraints have an
    // equality proof independent of which provider alternative was chosen.
    Disjunction(_) | Constrained(_, _) => unique_cue_scalar_domain(v, budget)
    _ => false
  }
}

///|
fn unique_cue_list_portability(
  v : @eval.Value,
  max_items : BigInt?,
  budget : @eval.EvalBudget,
) -> UniqueItemsPortability raise SchemaError {
  // A bound on the number of elements does not solve an ambiguous outer
  // CUE disjunction. Only a single list domain is vacuous by maxItems alone.
  if unique_max_le(max_items, 1) && !(v is Disjunction(_)) {
    return Vacuous
  }
  unique_proof_step(budget)
  defer budget.leave_depth()
  match v {
    List(l) => {
      if l.tail is None && l.elems.length() <= 1 {
        return Vacuous
      }
      for i, e in l.elems {
        if unique_max_le(max_items, i) {
          return Equivalent
        }
        // CUE equality compares provider identity for composite values.
        // Independent explicit list-prefix positions do not share a proof,
        // even if they normalize to equal-looking closed records/lists.
        // A homogeneous tail shares the same template; scalar prefixes
        // have no compound provider identity and are safe.
        if !unique_cue_scalar_domain(e, budget) {
          return NotProven
        }
      }
      if unique_max_le(max_items, l.elems.length()) {
        return Equivalent
      }
      match l.tail {
        None => Equivalent
        Some(e) if unique_cue_domain_number_free(e, budget) => Equivalent
        _ => NotProven
      }
    }
    Disjunction(d) => {
      if d.default_eliminated || d.items.is_empty() {
        return NotProven
      }
      let seen_lengths : Map[Int32, Bool] = Map([])
      for item in d.items {
        if item.is_default {
          return NotProven
        }
        match item.value {
          List(l) if l.tail is None && l.elems.length() <= 1 => {
            if seen_lengths.contains(l.elems.length()) {
              return NotProven
            }
            seen_lengths[l.elems.length()] = true
          }
          _ => return NotProven
        }
      }
      // Disjoint fixed lengths 0/1 have no competing branch nor any pair
      // to compare. Independent open-list alternatives are unproven even
      // under MaxItems(1): the official CUE engine can reject [] as ambiguous.
      Vacuous
    }
    _ => NotProven
  }
}

///|
fn unique_cue_repr_portable(
  v : @eval.Value,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  unique_proof_step(budget)
  defer budget.leave_depth()
  match v {
    // JSON Schema integer/const compares mathematically; it cannot reject
    // an alternative integer/decimal spelling that CUE's kind disallows.
    Int(_) => false
    Float(d) => !d.is_exact_int()
    NumKind(nb) => nb.kind == Number
    List(l) => {
      for e in l.elems {
        if !unique_cue_repr_portable(e, budget) {
          return false
        }
      }
      match l.tail {
        Some(e) => unique_cue_repr_portable(e, budget)
        None => true
      }
    }
    Struct(s) => {
      // A deferred recursive/provider field may still refine a placeholder
      // Top to an integer kind during actual validation; no static proof.
      if !s.deferred_ids.is_empty() {
        return false
      }
      for f in s.fields {
        if !unique_cue_repr_portable(f.value, budget) {
          return false
        }
      }
      for p in s.patterns {
        if !unique_cue_repr_portable(p.value_constraint, budget) {
          return false
        }
      }
      true
    }
    Disjunction(d) => {
      for item in d.items {
        if !unique_cue_repr_portable(item.value, budget) {
          return false
        }
      }
      true
    }
    Constrained(inner, cs) =>
      unique_cue_repr_portable(inner, budget) &&
      unique_cue_match_patterns_repr_portable(cs, budget)
    _ => true
  }
}

///|
fn unique_cue_match_patterns_repr_portable(
  cs : Array[@eval.ValidatorConstraint],
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  for c in cs {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match c {
      MatchN(_, pats) =>
        for p in pats {
          if !unique_cue_repr_portable(p, budget) {
            return false
          }
        }
      _ => ()
    }
  }
  true
}

///|
fn unique_raw_matchn_domain(
  inner : @eval.Value,
  cs : Array[@eval.ValidatorConstraint],
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  // This proof is for a matcher applied to an otherwise raw list, not an
  // item-refining tuple. In that case a positive match count ensures every
  // admitted value matches at least one of the candidate schemas without
  // retaining the schema's compound providers in the compared list.
  match inner {
    Top => ()
    List(l) if l.elems.is_empty() && l.tail is Some(Top) => ()
    _ => return false
  }
  for c in cs {
    match budget.consume_step() {
      Err(e) =>
        raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
      Ok(_) => ()
    }
    match c {
      MatchN(count, pats) => {
        let positive = match count {
          Int(n) => n == BigInt::from_int(1)
          NumKind(nb) => is_matchn_at_least_one(nb)
          _ => false
        }
        if !positive || pats.is_empty() {
          continue
        }
        let mut all_safe = true
        for p in pats {
          match p {
            List(_) if unique_cue_domain_number_free(p, budget) => ()
            _ => {
              all_safe = false
              break
            }
          }
        }
        if all_safe {
          return true
        }
      }
      _ => ()
    }
  }
  false
}

///|
fn unique_export_risk(
  unique_path : Array[String],
  path : Array[String],
  detail : String,
) -> Unit raise SchemaError {
  let loc = js_error_at(path, InvalidArg, "").format_path()
  raise_schema_err(
    unique_path,
    InvalidArg,
    "CUE list.UniqueItems cannot be losslessly exported as JSON Schema uniqueItems: whole-schema constraint at \{loc}: \{detail}. Validate against the original CUE definition (cuesmith vet -d NAME).",
  )
}

///|
fn unique_unwrap_constraint(v : @eval.Value) -> @eval.Value {
  match v {
    Constrained(inner, _) => inner
    _ => v
  }
}

///|
fn unique_has_compound_pat(
  v : @eval.Value,
  budget : @eval.EvalBudget,
) -> Bool raise SchemaError {
  unique_proof_step(budget)
  defer budget.leave_depth()
  match v {
    Struct(_) | List(_) | Top => true
    Constrained(inner, _) => unique_has_compound_pat(inner, budget)
    Disjunction(d) =>
      for item in d.items {
        if unique_has_compound_pat(item.value, budget) {
          break true
        }
      } nobreak {
        false
      }
    _ => false
  }
}

///|
// Only called after the exporter actually emitted a UniqueItems assertion.
// Inspect selected value trees (regular fields/patterns) and the bodies of
// definitions actually exported below. Private/unused declarations are not
// a JSON domain. Do not change ordinary exporter paths.
fn check_unique_export_value_context(
  v : @eval.Value,
  path : Array[String],
  up : Array[String],
  budget : @eval.EvalBudget,
) -> Unit raise SchemaError {
  unique_proof_step(budget)
  defer budget.leave_depth()
  match v {
    Int(_) =>
      unique_export_risk(
        up, path, "CUE integer literal has a numeric-kind distinction that JSON mathematical equality cannot preserve",
      )
    Float(d) if d.is_exact_int() =>
      unique_export_risk(
        up, path, "CUE integral decimal literal has a numeric-kind distinction that JSON mathematical equality cannot preserve",
      )
    NumKind(nb) if nb.kind != Number =>
      unique_export_risk(
        up, path, "CUE numeric-kind restriction cannot be preserved by JSON mathematical numeric validation",
      )
    Struct(st) => {
      for f in st.fields {
        if f.kind == Regular {
          check_unique_export_value_context(
            f.value,
            push_path(path, f.name),
            up,
            budget,
          )
        }
      }
      for p in st.patterns {
        check_unique_export_value_context(
          p.value_constraint,
          push_path(path, "patternProperties"),
          up,
          budget,
        )
      }
    }
    List(l) => {
      for i, e in l.elems {
        check_unique_export_value_context(
          e,
          push_path(path, i.to_string()),
          up,
          budget,
        )
      }
      match l.tail {
        Some(e) =>
          check_unique_export_value_context(
            e,
            push_path(path, "items"),
            up,
            budget,
          )
        None => ()
      }
    }
    Disjunction(d) => {
      // Concrete JSON may belong to two independently provided compound
      // alternatives even when the corresponding CUE value is nonconcrete.
      // Distinct fixed lengths are proven disjoint. Scalars and distinct
      // instance kinds cannot create this compound ambiguity.
      let mut has_object = false
      let mut has_list = false
      let mut open_list = false
      let mut unknown = false
      let lengths : Map[Int32, Bool] = Map([])
      for i, item in d.items {
        match unique_unwrap_constraint(item.value) {
          Struct(_) => {
            if has_object || unknown {
              unique_export_risk(
                up, path, "overlapping compound object alternatives have no concrete-provider equivalence proof",
              )
            }
            has_object = true
          }
          List(l) => {
            if unknown ||
              open_list ||
              (
                has_list &&
                (l.tail is Some(_) || lengths.contains(l.elems.length()))
              ) {
              unique_export_risk(
                up, path, "overlapping compound list alternatives have no concrete-provider equivalence proof",
              )
            }
            has_list = true
            if l.tail is Some(_) {
              open_list = true
            } else {
              lengths[l.elems.length()] = true
            }
          }
          Top => {
            if has_list || has_object {
              unique_export_risk(
                up, path, "unbounded alternative overlaps a compound provider",
              )
            }
            unknown = true
          }
          _ => ()
        }
        check_unique_export_value_context(
          item.value,
          push_path(path, i.to_string()),
          up,
          budget,
        )
      }
    }
    Constrained(inner, cs) => {
      let mut max_zero = false
      for c in cs {
        match budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match c {
          Builtin("list", "MaxItems", [Int(n)]) if n == BigInt::from_int(0) =>
            max_zero = true
          MatchN(count, pats) => {
            let raw = match inner {
              Top => true
              List(l) if l.elems.is_empty() && l.tail is Some(Top) => true
              _ => false
            }
            let positive = match count {
              NumKind(nb) => is_matchn_at_least_one(nb)
              Int(n) => n == BigInt::from_int(1) && pats.length() == 1
              _ => false
            }
            for pat in pats {
              if unique_has_compound_pat(pat, budget) && !(raw && positive) {
                unique_export_risk(
                  up, path, "compound matchN count over a refined or multiply matching value is unproven",
                )
              }
              check_unique_export_value_context(
                pat,
                push_path(path, "matchN"),
                up,
                budget,
              )
            }
          }
          _ => ()
        }
      }
      // Zero maximum makes item numeric kinds unreachable, but unrelated
      // sibling constraints and actual matcher patterns are still checked.
      if !max_zero || !(inner is List(_)) {
        check_unique_export_value_context(inner, path, up, budget)
      }
    }
    _ => ()
  }
}

///|
fn reject_unique_export(path : Array[String]) -> Unit raise SchemaError {
  raise_schema_err(
    push_path(path, "uniqueItems"),
    InvalidArg,
    "CUE list.UniqueItems cannot be losslessly exported as JSON Schema uniqueItems: CUE distinguishes numeric kinds such as 1 and 1.0; JSON numeric equality merges them. CUE compound comparisons can also preserve different source providers. No equivalent item domain was proven. Validate against the original CUE definition (cuesmith vet -d NAME).",
  )
}

///|
fn unique_disj_branch_length(
  v : @eval.Value,
  budget : @eval.EvalBudget,
) -> (Bool, Int32?) raise SchemaError {
  // Normalization can distribute the constraint among disjuncts. Report
  // whether the branch carries uniqueness and only a provably fixed 0/1
  // length. A general MaxItems(1) guard does not disambiguate providers.
  match v {
    Constrained(inner, cs) => {
      let mut unique = false
      for c in cs {
        match budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        match c {
          Builtin("list", "UniqueItems", args) if args.is_empty() =>
            unique = true
          _ => ()
        }
      }
      let len = match inner {
        List(l) if l.tail is None && l.elems.length() <= 1 =>
          Some(l.elems.length())
        _ => None
      }
      (unique, len)
    }
    List(l) if l.tail is None && l.elems.length() <= 1 =>
      (false, Some(l.elems.length()))
    _ => (false, None)
  }
}

///|
fn SchemaExporter::export_constrained(
  self : SchemaExporter,
  inner : @eval.Value,
  cs : Array[@eval.ValidatorConstraint],
  ast_hint : FileExpr?,
  path : Array[String],
  local_scope : LocalDefScope,
) -> JsVal raise SchemaError {
  // Determine implied required JSON instance type across all stdlib validators
  let mut required_type : String? = None
  let mut has_int_mult_one = false
  fn add_req_type(req_t : String) -> Unit raise SchemaError {
    match required_type {
      None => required_type = Some(req_t)
      Some(prev) =>
        match intersect_json_types(prev, req_t) {
          Some(merged) => required_type = Some(merged)
          None =>
            raise_schema_err(
              path,
              InvalidArg,
              "conflicting stdlib validator types (`\{prev}` vs `\{req_t}`) cannot be exported to JSON Schema",
            )
        }
    }
  }
  for c in cs {
    match c {
      Builtin("strings", "MinRunes", args)
      | Builtin("strings", "MaxRunes", args) if args.length() == 1 =>
        add_req_type("string")
      Builtin("list", "MinItems", args) | Builtin("list", "MaxItems", args) if args.length() ==
        1 => add_req_type("array")
      Builtin("list", "UniqueItems", args) if args.is_empty() =>
        add_req_type("array")
      Builtin("struct", "MinFields", args)
      | Builtin("struct", "MaxFields", args) if args.length() == 1 =>
        add_req_type("object")
      Builtin("math", "MultipleOf", args) if args.length() == 1 => {
        let dec_one = @eval.Decimal::from_bigint(BigInt::from_int(1)).unwrap()
        match args[0] {
          Int(n) if n == BigInt::from_int(1) => {
            has_int_mult_one = true
            add_req_type("integer")
          }
          Float(d) if d == dec_one => {
            has_int_mult_one = true
            add_req_type("integer")
          }
          _ => add_req_type("number")
        }
      }
      MatchN(_, _) => ()
      Builtin(pkg, name, _) =>
        raise_schema_err(
          path,
          InvalidArg,
          "unsupported CUE stdlib validator `\{pkg}.\{name}` cannot be losslessly exported to JSON Schema",
        )
    }
  }
  let base_val = self.export_value(inner, ast_hint, path, local_scope)
  let obj : Array[(String, JsVal)] = match base_val {
    JsBool(false) => return JsBool(false)
    JsObject(entries) => entries.copy()
    _ => []
  }
  match required_type {
    Some(req_t) => intersect_schema_obj_with_type(obj, req_t, path)
    None => ()
  }
  let mut needs_unique_proof = false
  let drop_int_mult_one = has_int_mult_one &&
    (match js_obj_get(obj, "type") {
      Some(JsString("integer")) => true
      _ => false
    })
  for c in cs {
    match c {
      Builtin("strings", "MinRunes", args) if args.length() == 1 =>
        match args[0] {
          Int(n) if n >= BigInt::from_int(0) =>
            merge_min_kw(obj, "minLength", n)
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "strings.MinRunes requires a non-negative integer argument",
            )
        }
      Builtin("strings", "MaxRunes", args) if args.length() == 1 =>
        match args[0] {
          Int(n) if n >= BigInt::from_int(0) =>
            merge_max_kw(obj, "maxLength", n)
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "strings.MaxRunes requires a non-negative integer argument",
            )
        }
      Builtin("list", "MinItems", args) if args.length() == 1 =>
        match args[0] {
          Int(n) if n >= BigInt::from_int(0) => merge_min_kw(obj, "minItems", n)
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "list.MinItems requires a non-negative integer argument",
            )
        }
      Builtin("list", "MaxItems", args) if args.length() == 1 =>
        match args[0] {
          Int(n) if n >= BigInt::from_int(0) => merge_max_kw(obj, "maxItems", n)
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "list.MaxItems requires a non-negative integer argument",
            )
        }
      Builtin("list", "UniqueItems", args) if args.is_empty() =>
        needs_unique_proof = true
      Builtin("struct", "MinFields", args) if args.length() == 1 =>
        match args[0] {
          Int(n) if n >= BigInt::from_int(0) =>
            merge_min_kw(obj, "minProperties", n)
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "struct.MinFields requires a non-negative integer argument",
            )
        }
      Builtin("struct", "MaxFields", args) if args.length() == 1 =>
        match args[0] {
          Int(n) if n >= BigInt::from_int(0) =>
            merge_max_kw(obj, "maxProperties", n)
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "struct.MaxFields requires a non-negative integer argument",
            )
        }
      Builtin("math", "MultipleOf", args) if args.length() == 1 => {
        let m_val : JsVal = match args[0] {
          Int(n) => {
            if n <= BigInt::from_int(0) {
              raise_schema_err(
                path,
                InvalidArg,
                "math.MultipleOf(\{n}) cannot be exported to JSON Schema (multipleOf must be > 0)",
              )
            }
            if drop_int_mult_one && n == BigInt::from_int(1) {
              continue
            }
            JsInt(n)
          }
          Float(d) => {
            if d.is_zero() || d.is_negative() {
              raise_schema_err(
                path,
                InvalidArg,
                "math.MultipleOf(\{d.format_cue()}) cannot be exported to JSON Schema (multipleOf must be > 0)",
              )
            }
            let dec_one = @eval.Decimal::from_bigint(BigInt::from_int(1)).unwrap()
            if drop_int_mult_one && d == dec_one {
              continue
            }
            JsFloat(d)
          }
          _ => {
            raise_schema_err(
              path,
              InvalidArg,
              "math.MultipleOf requires a concrete positive number argument",
            )
            JsNull
          }
        }
        if js_obj_get(obj, "multipleOf") is None {
          js_obj_set(obj, "multipleOf", m_val)
        } else {
          push_all_of_entry(obj, JsObject([("multipleOf", m_val)]))
        }
      }
      MatchN(count_val, pats) => {
        fn push_matchn_list_kw(kw : String) -> JsVal? raise SchemaError {
          if pats.is_empty() {
            return Some(JsBool(false))
          }
          let out_pats : Array[JsVal] = []
          for p in pats {
            out_pats.push(self.export_value(p, None, path, local_scope))
          }
          if js_obj_get(obj, kw) is None {
            js_obj_set(obj, kw, JsArray(out_pats))
          } else {
            push_all_of_entry(obj, JsObject([(kw, JsArray(out_pats))]))
          }
          None
        }
        match count_val {
          Int(n) if n == BigInt::from_int(1) =>
            match push_matchn_list_kw("oneOf") {
              Some(b) => return b
              None => ()
            }
          NumKind(nb) if is_matchn_at_least_one(nb) =>
            match push_matchn_list_kw("anyOf") {
              Some(b) => return b
              None => ()
            }
          Int(n) if n == BigInt::from_int(0) =>
            if !pats.is_empty() {
              let not_target : JsVal = if pats.length() == 1 {
                self.export_value(pats[0], None, path, local_scope)
              } else {
                let out_pats : Array[JsVal] = []
                for p in pats {
                  out_pats.push(self.export_value(p, None, path, local_scope))
                }
                JsObject([("anyOf", JsArray(out_pats))])
              }
              if js_obj_get(obj, "not") is None {
                js_obj_set(obj, "not", not_target)
              } else {
                push_all_of_entry(obj, JsObject([("not", not_target)]))
              }
            }
          _ =>
            raise_schema_err(
              path,
              InvalidArg,
              "matchN count constraint `\{format_value(count_val)}` cannot be exported to JSON Schema (only 0, 1, and >=1 are supported)",
            )
        }
      }
      Builtin(pkg, name, _) =>
        raise_schema_err(
          path,
          InvalidArg,
          "unsupported CUE stdlib validator `\{pkg}.\{name}` cannot be losslessly exported to JSON Schema",
        )
    }
  }
  if needs_unique_proof {
    // At most one element removes the equality test, not the numeric-kind
    // restrictions on that element. Preserve this stricter conversion
    // contract only for schemas carrying UniqueItems, without changing the
    // existing standalone integer/constant export policy.
    let max_items = match js_obj_get(obj, "maxItems") {
      Some(JsInt(n)) => Some(n)
      _ => None
    }
    // A zero-item list never exposes an element's numeric kind; the old
    // integer/number distinction is observable as soon as one item is legal.
    if !unique_max_le(max_items, 0) &&
      (
        !unique_cue_repr_portable(inner, self.budget) ||
        !unique_cue_match_patterns_repr_portable(cs, self.budget)
      ) {
      reject_unique_export(path)
    }
    if self.exported_unique_path is None {
      self.exported_unique_path = Some(push_path(path, "uniqueItems"))
    }
    match unique_cue_list_portability(inner, max_items, self.budget) {
      Equivalent | Vacuous => js_obj_set(obj, "uniqueItems", JsBool(true))
      _ =>
        if unique_raw_matchn_domain(inner, cs, self.budget) {
          js_obj_set(obj, "uniqueItems", JsBool(true))
        } else {
          reject_unique_export(path)
        }
    }
  }
  JsObject(obj)
}

///|
fn js_scalar_kind_rank(v : JsVal) -> Int32 {
  match v {
    JsNull => 0
    JsBool(false) => 1
    JsBool(true) => 2
    JsInt(_) | JsFloat(_) => 3
    JsString(_) => 4
    JsArray(_) => 5
    JsObject(_) => 6
  }
}

///|
fn compare_js_scalar(a : JsVal, b : JsVal) -> Int32 {
  let ra = js_scalar_kind_rank(a)
  let rb = js_scalar_kind_rank(b)
  if ra != rb {
    return ra.compare(rb)
  }
  match (a, b) {
    (JsInt(x), JsInt(y)) => x.compare(y)
    (JsInt(x), JsFloat(y)) =>
      @eval.compare_num(@eval.NumValue::Int(x), @eval.NumValue::Float(y))
    (JsFloat(x), JsInt(y)) =>
      @eval.compare_num(@eval.NumValue::Float(x), @eval.NumValue::Int(y))
    (JsFloat(x), JsFloat(y)) =>
      @eval.compare_num(@eval.NumValue::Float(x), @eval.NumValue::Float(y))
    (JsString(x), JsString(y)) => @eval.compare_cue_string(x, y)
    _ => 0
  }
}

///|
fn SchemaExporter::export_disjunction(
  self : SchemaExporter,
  d : @eval.DisjunctionValue,
  ast_hint : FileExpr?,
  path : Array[String],
  local_scope : LocalDefScope,
) -> JsVal raise SchemaError {
  if d.items.is_empty() {
    return JsBool(false)
  }
  if d.items.length() == 1 {
    return self.export_value(d.items[0].value, ast_hint, path, local_scope)
  }
  let mut has_unique = false
  let mut disjoint_vacuous = !d.default_eliminated
  let lengths : Map[Int32, Bool] = Map([])
  for item in d.items {
    let (unique, len) = unique_disj_branch_length(item.value, self.budget)
    has_unique = has_unique || unique
    if item.is_default {
      disjoint_vacuous = false
    }
    match len {
      Some(n) if !lengths.contains(n) => lengths[n] = true
      _ => disjoint_vacuous = false
    }
  }
  if has_unique && !disjoint_vacuous {
    reject_unique_export(path)
  }
  // Extract unique concrete default if present (charging min_output_bytes incrementally)
  let mut default_val : JsVal? = None
  let mut default_idx = -1
  if !d.default_eliminated {
    let mut def_count = 0
    for i, item in d.items {
      if item.is_default {
        def_count += 1
        default_idx = i
      }
    }
    if def_count == 1 {
      default_val = self.extract_concrete_json_default(
        d.items[default_idx].value,
        path,
      )
    }
  }
  // Check if all branches are scalar constants -> emit `{"enum": [...]}`
  let enum_vals : Array[JsVal] = []
  let mut all_scalar_consts = true
  for item in d.items {
    match extract_scalar_const_json(item.value) {
      Err(e) => raise SchemaError({ ..e, path: path.copy(), })
      Ok(Some(jv)) => enum_vals.push(jv)
      Ok(None) => {
        all_scalar_consts = false
        break
      }
    }
  }
  if all_scalar_consts {
    enum_vals.sort_by(compare_js_scalar)
    let dedup_enum : Array[JsVal] = []
    self.charge_min_output(10L) // {"enum":[]}
    for v in enum_vals {
      if dedup_enum.is_empty() ||
        compare_js_scalar(dedup_enum[dedup_enum.length() - 1], v) != 0 {
        self.charge_min_output(
          js_val_min_scalar_bytes(v) +
          (if dedup_enum.is_empty() { 0L } else { 1L }),
        )
        dedup_enum.push(v)
      }
    }
    let obj : Array[(String, JsVal)] = [("enum", JsArray(dedup_enum))]
    match default_val {
      Some(dv) => obj.push(("default", dv))
      None => ()
    }
    return JsObject(obj)
  }
  // Idiomatic CUE `T | *default` where `T` is a scalar kind subsuming `*default`
  if d.items.length() == 2 && default_idx >= 0 && default_val is Some(dv) {
    let other_idx = 1 - default_idx
    let base_v = d.items[other_idx].value
    let def_v = d.items[default_idx].value
    let can_fold = match base_v {
      BoolKind | NumKind(_) | StringKind(_, _) =>
        @eval.unify(base_v, def_v, self.budget) == def_v
      _ => false
    }
    if can_fold {
      match self.export_value(base_v, None, path, local_scope) {
        JsObject(entries) => {
          let merged = entries.copy()
          js_obj_set(merged, "default", dv)
          return JsObject(merged)
        }
        _ => ()
      }
    }
  }
  // Collect any top-level `#Def` names directly referenced as branches in `ast_hint`
  let disj_ref_candidates : Array[String] = []
  match ast_hint {
    Some(h_fe) => {
      let allow_close = !self.is_close_shadowed_in_scope(
        h_fe.file_idx,
        local_scope,
      )
      let max_depth = self.budget.limits().max_depth
      let work : Array[(@syntax.Expr, Int32)] = [
        (h_fe.expr, self.budget.current_depth()),
      ]
      while !work.is_empty() {
        let (item_expr, item_depth) = work.pop().unwrap()
        match self.budget.consume_step() {
          Err(e) =>
            raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
          Ok(_) => ()
        }
        let (cur, _, cur_depth) = unwrap_ast_with_close_depth(
          item_expr,
          self.budget,
          item_depth,
          allow_close,
        )
        match cur {
          Binary(Or, l, r, _) => {
            let child_d = cur_depth + 1
            if child_d > max_depth {
              raise SchemaError(
                @eval.CueError::new(
                  ResourceLimit,
                  @eval.LimitError::MaxDepthExceeded(child_d, max_depth).message(),
                ),
              )
            }
            work.push((r, child_d))
            work.push((l, child_d))
          }
          Unary(Default, inner, _) => {
            let child_d = cur_depth + 1
            if child_d > max_depth {
              raise SchemaError(
                @eval.CueError::new(
                  ResourceLimit,
                  @eval.LimitError::MaxDepthExceeded(child_d, max_depth).message(),
                ),
              )
            }
            work.push((inner, child_d))
          }
          Ident(name, Def, _) | Ident(name, HiddenDef, _) =>
            if !self.scope_is_shadowed_def(local_scope, name) &&
              !self.scope_has_enclosing_local(local_scope, name) &&
              !disj_ref_candidates.contains(name) {
              disj_ref_candidates.push(name)
            }
          _ => ()
        }
      }
    }
    None => ()
  }
  self.charge_min_output(11L) // {"anyOf":[]}
  let any_of : Array[JsVal] = []
  for i, item in d.items {
    if i > 0 {
      self.charge_min_output(1L)
    }
    let mut matched_ref : JsVal? = None
    for ref_name in disj_ref_candidates {
      match self.root_defs_val.get(ref_name) {
        Some(def_v) if item.value == def_v => {
          matched_ref = Some(self.make_ref_obj(ref_name))
          break
        }
        _ => ()
      }
    }
    match matched_ref {
      Some(ref_obj) => any_of.push(ref_obj)
      None =>
        any_of.push(self.export_value(item.value, None, path, local_scope))
    }
  }
  let obj : Array[(String, JsVal)] = [("anyOf", JsArray(any_of))]
  match default_val {
    Some(dv) => obj.push(("default", dv))
    None => ()
  }
  JsObject(obj)
}

///|
fn SchemaExporter::export_value(
  self : SchemaExporter,
  val : @eval.Value,
  ast_hint : FileExpr?,
  path : Array[String],
  local_scope : LocalDefScope,
) -> JsVal raise SchemaError {
  match self.budget.consume_step() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => raise SchemaError(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  // AST-assisted `$ref` emission when `ast_hint` is a direct unshadowed `#Def`
  // reference whose evaluated value matches the definition value (no extra
  // unification overlaid on top).
  match ast_hint {
    Some(fe) => {
      let allow_close = !self.is_close_shadowed_in_scope(
        fe.file_idx,
        local_scope,
      )
      match unwrap_ast_expr(fe.expr, self.budget, allow_close~) {
        Ident(ref_name, Def, _) | Ident(ref_name, HiddenDef, _) if !self.scope_is_shadowed_def(
            local_scope, ref_name,
          ) &&
          !self.scope_has_enclosing_local(local_scope, ref_name) =>
          match self.root_defs_val.get(ref_name) {
            Some(def_v) if val == def_v => return self.make_ref_obj(ref_name)
            _ => ()
          }
        _ => ()
      }
    }
    None => ()
  }
  match val {
    Top => JsObject([])
    Bottom(errs) => {
      let norm = @eval.normalize_bottom_errors(errs)
      for err in norm {
        if !is_unsatisfiable_bottom_kind(err.kind) {
          let full_path = path.copy()
          for seg in err.path {
            full_path.push(seg)
          }
          raise SchemaError({ ..err, path: full_path, })
        }
      }
      JsBool(false)
    }
    Null => {
      self.charge_min_output(15L)
      JsObject([("type", JsString("null"))])
    }
    BoolKind => {
      self.charge_min_output(18L)
      JsObject([("type", JsString("boolean"))])
    }
    Bool(b) => {
      self.charge_min_output(if b { 14L } else { 15L })
      JsObject([("const", JsBool(b))])
    }
    Int(n) => {
      self.charge_min_output(10L + bigint_min_json_bytes(n))
      JsObject([("const", JsInt(n))])
    }
    Float(d) =>
      match js_num_to_val(Float(d)) {
        Ok(jv) => {
          self.charge_min_output(11L)
          JsObject([("const", jv)])
        }
        Err(e) => {
          raise SchemaError({ ..e, path: path.copy(), })
          JsNull
        }
      }
    String(s) => {
      self.charge_min_output(utf8_string_byte_len(s).to_int64() + 12L)
      JsObject([("const", JsString(s))])
    }
    Bytes(_) | BytesKind(_) => {
      raise_schema_err(
        path,
        InvalidArg,
        "CUE bytes type/value cannot be losslessly exported to JSON Schema",
      )
      JsNull
    }
    NumKind(nb) => self.export_num_bounds(nb, path)
    StringKind(sb, rc) => self.export_string_kind(sb, rc, path)
    Struct(s) => self.export_struct(s, ast_hint, path, local_scope)
    List(l) => self.export_list(l, ast_hint, path, local_scope)
    Disjunction(d) => self.export_disjunction(d, ast_hint, path, local_scope)
    Constrained(inner, cs) =>
      self.export_constrained(inner, cs, ast_hint, path, local_scope)
  }
}

///|
fn js_schema_key_rank(k : String) -> Int32 {
  match k {
    "$schema" => 0
    "$defs" => 1
    "$ref" => 2
    _ => 3
  }
}

///|
fn compare_schema_obj_keys(a : String, b : String) -> Int32 {
  let ra = js_schema_key_rank(a)
  let rb = js_schema_key_rank(b)
  if ra != rb {
    ra.compare(rb)
  } else {
    @eval.compare_cue_string(a, b)
  }
}

///|
fn JsonWriter::write_js_val(
  self : JsonWriter,
  val : JsVal,
  level : Int32,
  sort_schema_keys : Bool,
) -> Unit raise ExportFail {
  match self.budget.consume_step() {
    Err(e) => raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  match self.budget.enter_depth() {
    Err(e) => raise ExportFail(@eval.CueError::new(ResourceLimit, e.message()))
    Ok(_) => ()
  }
  defer self.budget.leave_depth()
  match val {
    JsNull => self.write_ascii("null")
    JsBool(true) => self.write_ascii("true")
    JsBool(false) => self.write_ascii("false")
    JsInt(n) => {
      self.check_bigint_fits(n)
      self.write_ascii(n.to_string())
    }
    JsFloat(d) =>
      match format_json_float(d) {
        Ok(s) => self.write_ascii(s)
        Err(e) => raise ExportFail(e)
      }
    JsString(s) => self.write_json_string(s)
    JsArray(elems) =>
      if elems.is_empty() {
        self.write_ascii("[]")
      } else if self.indent <= 0 {
        self.write_char('[')
        for i, elem in elems {
          if i > 0 {
            self.write_char(',')
          }
          self.write_js_val(elem, level + 1, sort_schema_keys)
        }
        self.write_char(']')
      } else {
        self.write_ascii("[\n")
        let child_indent = (level + 1).to_int64() * self.indent.to_int64()
        for i, elem in elems {
          if i > 0 {
            self.write_ascii(",\n")
          }
          self.write_spaces(child_indent)
          self.write_js_val(elem, level + 1, sort_schema_keys)
        }
        self.write_char('\n')
        self.write_spaces(level.to_int64() * self.indent.to_int64())
        self.write_char(']')
      }
    JsObject(entries) => {
      let ordered = entries.copy()
      if sort_schema_keys {
        ordered.sort_by(fn(a, b) { compare_schema_obj_keys(a.0, b.0) })
      } else {
        ordered.sort_by(fn(a, b) { @eval.compare_cue_string(a.0, b.0) })
      }
      if ordered.is_empty() {
        self.write_ascii("{}")
      } else if self.indent <= 0 {
        self.write_char('{')
        for i, entry in ordered {
          if i > 0 {
            self.write_char(',')
          }
          self.write_json_string(entry.0)
          self.write_char(':')
          let child_sort = entry.0 != "properties" &&
            entry.0 != "patternProperties" &&
            entry.0 != "$defs" &&
            entry.0 != "default"
          self.write_js_val(entry.1, level + 1, child_sort)
        }
        self.write_char('}')
      } else {
        self.write_ascii("{\n")
        let child_indent = (level + 1).to_int64() * self.indent.to_int64()
        for i, entry in ordered {
          if i > 0 {
            self.write_ascii(",\n")
          }
          self.write_spaces(child_indent)
          self.write_json_string(entry.0)
          self.write_ascii(": ")
          let child_sort = entry.0 != "properties" &&
            entry.0 != "patternProperties" &&
            entry.0 != "$defs" &&
            entry.0 != "default"
          self.write_js_val(entry.1, level + 1, child_sort)
        }
        self.write_char('\n')
        self.write_spaces(level.to_int64() * self.indent.to_int64())
        self.write_char('}')
      }
    }
  }
}

///|
/// Evaluates parsed CUE `files` using `config` and exports a deterministic
/// JSON Schema Draft 2020-12 document.
///
/// Fails closed with `InvalidArg` (annotated with the exact CUE field path) on
/// non-lossless CUE constructs such as `bytes`, string inequality bounds,
/// unmapped stdlib validators, unsupported `matchN` counts, and complex
/// pattern key or multi-clause closedness rules. Evaluation errors such as
/// `SyntaxError`, `UndefinedRef`, `CycleError`, `ResourceLimit`, `InvalidArg`,
/// and `InvalidOp` always return `Err`, never JSON Schema `false`.
/// `list.UniqueItems` is mapped only for proven number-free element domains
/// or vacuous uniqueness. CUE's typed numeric comparison cannot in general
/// be represented by JSON Schema's mathematical `uniqueItems` equality.
pub fn export_json_schema_files_with_config(
  files : Array[@syntax.File],
  config : @eval.EvalConfig,
  def_name? : String,
  indent? : Int32,
) -> Result[String, Array[@eval.CueError]] {
  let budget = @eval.EvalBudget::new(config.limits)
  let top_info = collect_top_level_ast_info(files)
  let root_defs_ast = top_info.defs
  let raw_root = @eval.eval_files_with_config(files, config)
  let root_val = @eval.validate_determined_constraints(
    raw_root,
    budget,
    validator?=config.validator_resolver,
  )
  // Check top-level runtime errors (never mask SyntaxError / UndefinedRef / CycleError / etc. as `false`)
  let runtime_errs = check_runtime_errors_in_value(root_val, [], budget)
  if !runtime_errs.is_empty() {
    return Err(runtime_errs)
  }
  let exporter = SchemaExporter::new(files, config, budget, root_val, top_info)
  let target_val : @eval.Value = match def_name {
    None => root_val
    Some(name) => {
      let kind = preferred_ident_kind(name)
      let exists_in_ast = match kind {
        Def | HiddenDef => top_info.defs.contains(name)
        Regular => top_info.regs.contains(name)
        Hidden => top_info.hiddens.contains(name)
      }
      let has_other_kind_in_ast = match kind {
        Def | HiddenDef =>
          top_info.regs.contains(name) || top_info.hiddens.contains(name)
        Regular =>
          top_info.defs.contains(name) || top_info.hiddens.contains(name)
        Hidden => top_info.defs.contains(name) || top_info.regs.contains(name)
      }
      match root_val {
        Struct(s) => {
          let mut found : @eval.Value? = None
          for f in s.fields {
            if f.name == name && f.kind == kind {
              found = Some(f.value)
              break
            }
          }
          match found {
            Some(v) =>
              @eval.validate_determined_constraints(
                v,
                budget,
                validator?=config.validator_resolver,
              )
            None =>
              return Err([
                @eval.CueError::new(
                  UndefinedRef,
                  "definition `\{name}` not found in schema",
                ),
              ])
          }
        }
        Bottom(root_errs) => {
          if !exists_in_ast && !top_info.has_dynamic_decls {
            return Err([
              @eval.CueError::new(
                UndefinedRef,
                "definition `\{name}` not found in schema",
              ),
            ])
          }
          let norm_errs = @eval.normalize_bottom_errors(root_errs)
          // Only treat `root_val` as unsatisfiable `false` for `def_name` when
          // `def_name` is declared with matching kind at top level, NO
          // non-matching-kind field (e.g. quoted regular `"#S"`) or dynamic
          // root decl can ambiguously produce path `[name]`, AND every error in
          // `norm_errs` is an unsatisfiable conflict scoped strictly under
          // `def_name`. Otherwise return `Err(norm_errs)`.
          let mut all_scoped_to_target = exists_in_ast &&
            !has_other_kind_in_ast &&
            !top_info.has_dynamic_decls &&
            !norm_errs.is_empty()
          if all_scoped_to_target {
            for err in norm_errs {
              if err.path.is_empty() ||
                err.path[0] != name ||
                !is_unsatisfiable_bottom_kind(err.kind) {
                all_scoped_to_target = false
                break
              }
            }
          }
          if all_scoped_to_target {
            root_val
          } else {
            return Err(norm_errs)
          }
        }
        _ => {
          if !exists_in_ast && !top_info.has_dynamic_decls {
            return Err([
              @eval.CueError::new(
                UndefinedRef,
                "definition `\{name}` not found in schema",
              ),
            ])
          }
          let raw_target = @eval.eval_files_expr_with_config(
            files,
            @syntax.Expr::Ident(name, kind, zero_span()),
            config,
          )
          @eval.validate_determined_constraints(
            raw_target,
            budget,
            validator?=config.validator_resolver,
          )
        }
      }
    }
  }
  let target_runtime_errs = check_runtime_errors_in_value(
    target_val,
    [],
    budget,
  )
  if !target_runtime_errs.is_empty() {
    return Err(target_runtime_errs)
  }
  let root_schema : JsVal = try {
    let root_scope = exporter.scopes[0]
    // Determine if `def_name` is a self-recursive definition; if so, emit
    // root `{"$schema": ..., "$ref": "#/$defs/Name", "$defs": {"Name": ...}}`.
    let is_self_rec_target = match def_name {
      Some(name) =>
        match root_defs_ast.get(name) {
          Some(exprs) => {
            let mut rec = false
            for fe in exprs {
              if ast_expr_references_def(fe.expr, name, Map([]), budget) {
                rec = true
                break
              }
            }
            rec
          }
          None => false
        }
      None => false
    }
    let body_val : JsVal = match (def_name, is_self_rec_target) {
      (Some(name), true) => exporter.make_ref_obj(name)
      (Some(name), false) => {
        let ast_hint : FileExpr? = match root_defs_ast.get(name) {
          Some(arr) if arr.length() == 1 => Some(arr[0])
          _ => None
        }
        // If `name` is a direct alias to another `#Def` (e.g. `#Schema: #Node`),
        // emit `$ref` to that target `#Def` so recursive aliases stay clean.
        let alias_ref : JsVal? = match ast_hint {
          Some(h_fe) => {
            let allow_close = !exporter.is_close_shadowed_in_scope(
              h_fe.file_idx,
              root_scope,
            )
            match unwrap_ast_expr(h_fe.expr, budget, allow_close~) {
              Ident(ref_name, Def, _) | Ident(ref_name, HiddenDef, _) if ref_name !=
                name =>
                match exporter.root_defs_val.get(ref_name) {
                  Some(def_v) if target_val == def_v =>
                    Some(exporter.make_ref_obj(ref_name))
                  _ => None
                }
              _ => None
            }
          }
          None => None
        }
        match alias_ref {
          Some(ref_obj) => ref_obj
          None =>
            // Export directly without replacing the target itself with `$ref`
            match target_val {
              Struct(s) => exporter.export_struct(s, ast_hint, [], root_scope)
              List(l) => exporter.export_list(l, ast_hint, [], root_scope)
              Disjunction(d) =>
                exporter.export_disjunction(d, ast_hint, [], root_scope)
              Constrained(inner, cs) =>
                exporter.export_constrained(inner, cs, ast_hint, [], root_scope)
              _ => exporter.export_value(target_val, None, [], root_scope)
            }
        }
      }
      (None, _) => {
        // Keep per-file decl tagging for multi-file top-level AST hints
        let all_file_decls : Array[FileDecl] = []
        for file_idx, f in files {
          for d in f.decls {
            all_file_decls.push({ file_idx, decl: d, scope: root_scope, })
          }
        }
        match target_val {
          Struct(s) =>
            exporter.export_struct(
              s,
              None,
              [],
              root_scope,
              is_root_struct=true,
              root_decls=all_file_decls,
            )
          _ => exporter.export_value(target_val, None, [], root_scope)
        }
      }
    }
    // Drain all referenced `$defs` transitively
    let defs_entries : Array[(String, JsVal)] = []
    let unique_context_defs : Array[(@eval.Value, Array[String])] = []
    let mut di = 0
    while di < exporter.needed_defs.length() {
      let dname = exporter.needed_defs[di]
      let dkey = exporter.def_to_key
        .get(dname)
        .unwrap_or(strip_def_prefix(dname))
      exporter.charge_min_output(
        utf8_string_byte_len(dkey).to_int64() +
        3L +
        (if di > 0 { 1L } else { 0L }),
      )
      di += 1
      let dval = match exporter.root_defs_val.get(dname) {
        Some(v) =>
          @eval.validate_determined_constraints(
            v,
            budget,
            validator?=config.validator_resolver,
          )
        None => {
          raise_schema_err(
            [dname],
            UndefinedRef,
            "referenced definition `\{dname}` not found",
          )
          @eval.Value::Top
        }
      }
      let d_ast : FileExpr? = match root_defs_ast.get(dname) {
        Some(arr) if arr.length() == 1 => Some(arr[0])
        _ => None
      }
      // Export the body of `dname` directly (not replacing itself with `$ref`)
      exporter.active_def = Some(dname)
      let exported_def = match dval {
        Struct(s) => exporter.export_struct(s, d_ast, [dname], root_scope)
        List(l) => exporter.export_list(l, d_ast, [dname], root_scope)
        Disjunction(d) =>
          exporter.export_disjunction(d, d_ast, [dname], root_scope)
        Constrained(inner, cs) =>
          exporter.export_constrained(inner, cs, d_ast, [dname], root_scope)
        _ => exporter.export_value(dval, None, [dname], root_scope)
      }
      exporter.active_def = None
      defs_entries.push((dkey, exported_def))
      unique_context_defs.push((dval, [dname]))
    }
    match (body_val, exporter.exported_unique_path) {
      (JsBool(false), _) => ()
      (_, Some(up)) => {
        check_unique_export_value_context(target_val, [], up, budget)
        for pair in unique_context_defs {
          check_unique_export_value_context(pair.0, pair.1, up, budget)
        }
      }
      _ => ()
    }
    match body_val {
      JsBool(false) => JsBool(false)
      JsObject(entries) => {
        let final_entries : Array[(String, JsVal)] = [
          ("$schema", JsString(JSON_SCHEMA_2020_12_URI)),
        ]
        if !defs_entries.is_empty() {
          final_entries.push(("$defs", JsObject(defs_entries)))
        }
        for e in entries {
          if e.0 != "$schema" {
            final_entries.push(e)
          }
        }
        JsObject(final_entries)
      }
      other => other
    }
  } catch {
    SchemaError(err) => return Err([err])
  }
  let eff_indent = match indent {
    Some(n) if n > 0 => n
    _ => 0
  }
  let writer = JsonWriter::new(budget, eff_indent)
  try {
    writer.write_js_val(root_schema, 0, true)
    Ok(writer.buf.to_string())
  } catch {
    ExportFail(err) => Err([err])
  }
}

///|
/// Parses and evaluates `cue_source` using `config` and exports a deterministic
/// JSON Schema Draft 2020-12 document.
pub fn export_json_schema_with_config(
  cue_source : String,
  config : @eval.EvalConfig,
  def_name? : String,
  indent? : Int32,
) -> Result[String, Array[@eval.CueError]] {
  match check_total_source_bytes([cue_source], config.limits) {
    Err(errs) => return Err(errs)
    Ok(_) => ()
  }
  let file = match @syntax.parse_file(cue_source) {
    Ok(f) => f
    Err(err) =>
      return Err([
        @eval.CueError::new(SyntaxError, err.message(), span=err.span()),
      ])
  }
  export_json_schema_files_with_config([file], config, def_name?, indent?)
}

///|
/// Parses and evaluates `cue_source` and exports a deterministic JSON Schema
/// Draft 2020-12 document.
pub fn export_json_schema(
  cue_source : String,
  def_name? : String,
  limits? : @eval.EvalLimits,
  indent? : Int32,
) -> Result[String, Array[@eval.CueError]] {
  let eff_limits = limits.unwrap_or(@eval.EvalLimits::default())
  export_json_schema_with_config(
    cue_source,
    @eval.EvalConfig::new(limits=eff_limits),
    def_name?,
    indent?,
  )
}
