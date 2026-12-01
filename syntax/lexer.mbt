///|
priv struct InterpFrame {
  is_bytes : Bool
  is_multiline : Bool
  hashes : Int32
  expected_indent : Array[Char]?
  lit_start : Position
  mut paren_depth : Int32
}

///|
priv enum LitBuf {
  Str(StringBuilder)
  Bin(Array[Byte])
}

///|
fn LitBuf::new(is_bytes : Bool) -> LitBuf {
  if is_bytes {
    Bin([])
  } else {
    Str(StringBuilder())
  }
}

///|
fn push_utf8_char(out : Array[Byte], ch : Char) -> Unit {
  let code = ch.to_int()
  if code < 0x80 {
    out.push(code.to_byte())
  } else if code < 0x800 {
    out.push((0xC0 | (code >> 6)).to_byte())
    out.push((0x80 | (code & 0x3F)).to_byte())
  } else if code < 0x10000 {
    out.push((0xE0 | (code >> 12)).to_byte())
    out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
    out.push((0x80 | (code & 0x3F)).to_byte())
  } else {
    out.push((0xF0 | (code >> 18)).to_byte())
    out.push((0x80 | ((code >> 12) & 0x3F)).to_byte())
    out.push((0x80 | ((code >> 6) & 0x3F)).to_byte())
    out.push((0x80 | (code & 0x3F)).to_byte())
  }
}

///|
fn LitBuf::push_char(self : LitBuf, ch : Char) -> Unit {
  match self {
    Str(sb) => sb.write_char(ch)
    Bin(arr) => push_utf8_char(arr, ch)
  }
}

///|
fn LitBuf::push_byte(self : LitBuf, b : Byte) -> Unit {
  match self {
    Bin(arr) => arr.push(b)
    Str(_) => ()
  }
}

///|
fn LitBuf::into_lit_kind(self : LitBuf) -> TokenKind {
  match self {
    Str(sb) => StringLit(sb.to_string())
    Bin(arr) => BytesLit(Bytes::from_array(arr))
  }
}

///|
fn LitBuf::into_interp_start(self : LitBuf) -> TokenKind {
  match self {
    Str(sb) => StringInterpStart(sb.to_string())
    Bin(arr) => BytesInterpStart(Bytes::from_array(arr))
  }
}

///|
fn LitBuf::into_interp_mid(self : LitBuf) -> TokenKind {
  match self {
    Str(sb) => StringInterpMid(sb.to_string())
    Bin(arr) => BytesInterpMid(Bytes::from_array(arr))
  }
}

///|
fn LitBuf::into_interp_end(self : LitBuf) -> TokenKind {
  match self {
    Str(sb) => StringInterpEnd(sb.to_string())
    Bin(arr) => BytesInterpEnd(Bytes::from_array(arr))
  }
}

///|
priv struct Lexer {
  chars : Array[Char]
  mut index : Int32
  mut offset : Int32
  mut line : Int32
  mut column : Int32
  interp_stack : Array[InterpFrame]
  comments : Array[Comment]
}

///|
fn Lexer::new(source : String) -> Lexer {
  {
    chars: source.to_array(),
    index: 0,
    offset: 0,
    line: 1,
    column: 1,
    interp_stack: [],
    comments: [],
  }
}

///|
fn utf8_char_len(ch : Char) -> Int32 {
  let code = ch.to_int()
  if code < 0x80 {
    1
  } else if code < 0x800 {
    2
  } else if code < 0x10000 {
    3
  } else {
    4
  }
}

///|
fn Lexer::position(self : Lexer) -> Position {
  { offset: self.offset, line: self.line, column: self.column, }
}

///|
fn Lexer::peek(self : Lexer) -> Char? {
  if self.index < self.chars.length() {
    Some(self.chars[self.index])
  } else {
    None
  }
}

///|
fn Lexer::peek_at(self : Lexer, delta : Int32) -> Char? {
  let target = self.index + delta
  if target >= 0 && target < self.chars.length() {
    Some(self.chars[target])
  } else {
    None
  }
}

///|
fn Lexer::advance(self : Lexer) -> Char? {
  if self.index >= self.chars.length() {
    return None
  }
  let ch = self.chars[self.index]
  self.index += 1
  self.offset += utf8_char_len(ch)
  if ch == '\n' {
    self.line += 1
    self.column = 1
  } else {
    self.column += 1
  }
  Some(ch)
}

///|
fn is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_hex_digit(ch : Char) -> Bool {
  (ch >= '0' && ch <= '9') ||
  (ch >= 'a' && ch <= 'f') ||
  (ch >= 'A' && ch <= 'F')
}

///|
fn hex_digit_value(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '9' {
    Some(ch.to_int() - '0'.to_int())
  } else if ch >= 'a' && ch <= 'f' {
    Some(ch.to_int() - 'a'.to_int() + 10)
  } else if ch >= 'A' && ch <= 'F' {
    Some(ch.to_int() - 'A'.to_int() + 10)
  } else {
    None
  }
}

///|
fn is_octal_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '7'
}

///|
fn octal_digit_value(ch : Char) -> Int32? {
  if ch >= '0' && ch <= '7' {
    Some(ch.to_int() - '0'.to_int())
  } else {
    None
  }
}

///|
fn is_binary_digit(ch : Char) -> Bool {
  ch == '0' || ch == '1'
}

///|
fn is_ident_start(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || ch == '_' || ch == '$'
}

///|
fn is_ident_continue(ch : Char) -> Bool {
  is_ident_start(ch) || is_ascii_digit(ch)
}

///|
fn is_si_multiplier_start(ch : Char) -> Bool {
  ch == 'K' || ch == 'M' || ch == 'G' || ch == 'T' || ch == 'P'
}

///|
fn Lexer::skip_whitespace_and_comments(self : Lexer) -> Unit {
  while true {
    match self.peek() {
      Some(' ') | Some('\t') | Some('\r') | Some('\n') => {
        let _ = self.advance()
      }
      Some('/') if self.peek_at(1) == Some('/') => {
        let start = self.position()
        let buf = StringBuilder()
        let _ = self.advance()
        let _ = self.advance()
        buf.write_string("//")
        while true {
          match self.peek() {
            Some('\n') | None => break
            Some('\r') if self.peek_at(1) == Some('\n') ||
              self.peek_at(1) == None => break
            Some(ch) => {
              let _ = self.advance()
              buf.write_char(ch)
            }
          }
        }
        self.comments.push({
          text: buf.to_string(),
          span: { start, end: self.position(), },
        })
      }
      _ => break
    }
  }
}

///|
fn keyword_or_ident(text : String) -> TokenKind {
  match text {
    "null" => Null
    "true" => True
    "false" => False
    "package" => Package
    "import" => Import
    "let" => Let
    "for" => For
    "in" => In
    "if" => If
    _ => Ident(text)
  }
}

///|
fn Lexer::lex_ident_or_keyword(self : Lexer, start : Position) -> Token {
  let buf = StringBuilder()
  match self.peek() {
    Some('_') if self.peek_at(1) == Some('|') && self.peek_at(2) == Some('_') => {
      let _ = self.advance()
      let _ = self.advance()
      let _ = self.advance()
      return {
        kind: Bottom,
        lexeme: "_|_",
        span: { start, end: self.position(), },
      }
    }
    Some('_') if self.peek_at(1) == Some('#') =>
      match self.peek_at(2) {
        Some(next_ch) if is_ident_start(next_ch) => {
          let _ = self.advance()
          let _ = self.advance()
          buf.write_char('_')
          buf.write_char('#')
          while self.peek() is Some(ch) && is_ident_continue(ch) {
            let _ = self.advance()
            buf.write_char(ch)
          }
          let text = buf.to_string()
          return {
            kind: HiddenDefIdent(text),
            lexeme: text,
            span: { start, end: self.position(), },
          }
        }
        _ => ()
      }
    _ => ()
  }
  let starts_with_underscore = self.peek() == Some('_')
  while self.peek() is Some(ch) && is_ident_continue(ch) {
    let _ = self.advance()
    buf.write_char(ch)
  }
  let text = buf.to_string()
  let kind = if starts_with_underscore && text.length() > 1 {
    HiddenIdent(text)
  } else {
    keyword_or_ident(text)
  }
  { kind, lexeme: text, span: { start, end: self.position(), }, }
}

///|
fn Lexer::lex_hash(self : Lexer, start : Position) -> Result[Token, LexError] {
  let mut hashes = 0
  while self.peek_at(hashes) == Some('#') {
    hashes += 1
  }
  match self.peek_at(hashes) {
    Some('"') => self.lex_string_or_bytes(start, false, hashes)
    Some('\'') => self.lex_string_or_bytes(start, true, hashes)
    Some(ch) if hashes == 1 && is_ident_start(ch) => {
      let _ = self.advance() // consume '#'
      let buf = StringBuilder()
      buf.write_char('#')
      while self.peek() is Some(c) && is_ident_continue(c) {
        let _ = self.advance()
        buf.write_char(c)
      }
      let text = buf.to_string()
      Ok({
        kind: DefIdent(text),
        lexeme: text,
        span: { start, end: self.position(), },
      })
    }
    _ => {
      let _ = self.advance() // consume one '#'
      Err({ kind: UnexpectedChar('#'), span: { start, end: self.position(), }, })
    }
  }
}

///|
fn Lexer::scan_digits_with_underscores(
  self : Lexer,
  buf : StringBuilder,
  is_digit : (Char) -> Bool,
) -> (Int32, Bool) {
  let mut count = 0
  let mut prev_underscore = false
  let mut bad_underscore = false
  while true {
    match self.peek() {
      Some(ch) if is_digit(ch) => {
        let _ = self.advance()
        buf.write_char(ch)
        count += 1
        prev_underscore = false
      }
      Some('_') => {
        if count == 0 || prev_underscore {
          bad_underscore = true
        }
        let _ = self.advance()
        buf.write_char('_')
        prev_underscore = true
      }
      _ => break
    }
  }
  if prev_underscore {
    bad_underscore = true
  }
  (count, bad_underscore)
}

///|
fn Lexer::consume_trailing_ident(self : Lexer, buf : StringBuilder) -> Unit {
  while self.peek() is Some(ch) && is_ident_continue(ch) {
    let _ = self.advance()
    buf.write_char(ch)
  }
}

///|
fn Lexer::lex_number(self : Lexer, start : Position) -> Result[Token, LexError] {
  let buf = StringBuilder()
  // Leading dot float or SI literal such as `.5` or `.5K`
  if self.peek() == Some('.') {
    let _ = self.advance()
    buf.write_char('.')
    let (frac_count, frac_bad) = self.scan_digits_with_underscores(
      buf, is_ascii_digit,
    )
    if frac_count == 0 || frac_bad {
      self.consume_trailing_ident(buf)
      return Err({
        kind: InvalidNumber(buf.to_string()),
        span: { start, end: self.position(), },
      })
    }
    return self.finish_number_suffix(start, buf, true, true, false)
  }
  // Base-prefixed integers: 0x, 0o, 0b (no SI/IEC multipliers allowed)
  if self.peek() == Some('0') {
    match self.peek_at(1) {
      Some('x') | Some('X') => {
        let _ = self.advance()
        let prefix = self.advance().unwrap()
        buf.write_char('0')
        buf.write_char(prefix)
        let (count, bad) = self.scan_digits_with_underscores(buf, is_hex_digit)
        if count == 0 ||
          bad ||
          (self.peek() is Some(ch) && is_ident_continue(ch)) {
          self.consume_trailing_ident(buf)
          return Err({
            kind: InvalidNumber(buf.to_string()),
            span: { start, end: self.position(), },
          })
        }
        let text = buf.to_string()
        return Ok({
          kind: IntLit(text),
          lexeme: text,
          span: { start, end: self.position(), },
        })
      }
      Some('o') | Some('O') => {
        let _ = self.advance()
        let prefix = self.advance().unwrap()
        buf.write_char('0')
        buf.write_char(prefix)
        let (count, bad) = self.scan_digits_with_underscores(
          buf, is_octal_digit,
        )
        if count == 0 ||
          bad ||
          (self.peek() is Some(ch) && is_ident_continue(ch)) {
          self.consume_trailing_ident(buf)
          return Err({
            kind: InvalidNumber(buf.to_string()),
            span: { start, end: self.position(), },
          })
        }
        let text = buf.to_string()
        return Ok({
          kind: IntLit(text),
          lexeme: text,
          span: { start, end: self.position(), },
        })
      }
      Some('b') | Some('B') => {
        let _ = self.advance()
        let prefix = self.advance().unwrap()
        buf.write_char('0')
        buf.write_char(prefix)
        let (count, bad) = self.scan_digits_with_underscores(
          buf, is_binary_digit,
        )
        if count == 0 ||
          bad ||
          (self.peek() is Some(ch) && is_ident_continue(ch)) {
          self.consume_trailing_ident(buf)
          return Err({
            kind: InvalidNumber(buf.to_string()),
            span: { start, end: self.position(), },
          })
        }
        let text = buf.to_string()
        return Ok({
          kind: IntLit(text),
          lexeme: text,
          span: { start, end: self.position(), },
        })
      }
      _ => ()
    }
  }
  let starts_with_zero = self.peek() == Some('0')
  let (int_count, int_bad) = self.scan_digits_with_underscores(
    buf, is_ascii_digit,
  )
  if int_count == 0 || int_bad {
    self.consume_trailing_ident(buf)
    return Err({
      kind: InvalidNumber(buf.to_string()),
      span: { start, end: self.position(), },
    })
  }
  let mut is_float = false
  let mut allow_multiplier = true
  if self.peek() == Some('.') {
    match self.peek_at(1) {
      Some('.') => ()
      Some(next_ch) if is_ascii_digit(next_ch) => {
        is_float = true
        let _ = self.advance()
        buf.write_char('.')
        let (frac_count, frac_bad) = self.scan_digits_with_underscores(
          buf, is_ascii_digit,
        )
        if frac_count == 0 || frac_bad {
          self.consume_trailing_ident(buf)
          return Err({
            kind: InvalidNumber(buf.to_string()),
            span: { start, end: self.position(), },
          })
        }
      }
      _ => {
        // Trailing-dot float such as `0.`, `1.`, `1.e5` (multiplier requires fractional digits)
        is_float = true
        allow_multiplier = false
        let _ = self.advance()
        buf.write_char('.')
      }
    }
  }
  self.finish_number_suffix(
    start, buf, is_float, allow_multiplier, starts_with_zero,
  )
}

///|
fn Lexer::finish_number_suffix(
  self : Lexer,
  start : Position,
  buf : StringBuilder,
  initial_float : Bool,
  allow_multiplier : Bool,
  starts_with_zero : Bool,
) -> Result[Token, LexError] {
  match self.peek() {
    Some('e') | Some('E') => {
      let exp_ch = self.advance().unwrap()
      buf.write_char(exp_ch)
      match self.peek() {
        Some('+') | Some('-') => {
          let sign = self.advance().unwrap()
          buf.write_char(sign)
        }
        _ => ()
      }
      let (exp_count, exp_bad) = self.scan_digits_with_underscores(
        buf, is_ascii_digit,
      )
      if exp_count == 0 ||
        exp_bad ||
        (self.peek() is Some(ch) && is_ident_continue(ch)) {
        self.consume_trailing_ident(buf)
        return Err({
          kind: InvalidNumber(buf.to_string()),
          span: { start, end: self.position(), },
        })
      }
      let text = buf.to_string()
      Ok({
        kind: FloatLit(text),
        lexeme: text,
        span: { start, end: self.position(), },
      })
    }
    Some(ch) if allow_multiplier && is_si_multiplier_start(ch) => {
      let _ = self.advance()
      buf.write_char(ch)
      if self.peek() == Some('i') {
        let _ = self.advance()
        buf.write_char('i')
      }
      if self.peek() is Some(next_ch) && is_ident_continue(next_ch) {
        self.consume_trailing_ident(buf)
        return Err({
          kind: InvalidNumber(buf.to_string()),
          span: { start, end: self.position(), },
        })
      }
      let text = buf.to_string()
      Ok({
        kind: IntLit(text),
        lexeme: text,
        span: { start, end: self.position(), },
      })
    }
    Some(ch) if is_ident_continue(ch) => {
      self.consume_trailing_ident(buf)
      Err({
        kind: InvalidNumber(buf.to_string()),
        span: { start, end: self.position(), },
      })
    }
    _ => {
      let text = buf.to_string()
      if !initial_float && starts_with_zero && text.length() > 1 {
        return Err({
          kind: InvalidNumber(text),
          span: { start, end: self.position(), },
        })
      }
      let kind = if initial_float { FloatLit(text) } else { IntLit(text) }
      Ok({ kind, lexeme: text, span: { start, end: self.position(), }, })
    }
  }
}

///|
fn matches_hashes_chars(
  chars : Array[Char],
  start_idx : Int32,
  hashes : Int32,
) -> Bool {
  if start_idx + hashes > chars.length() {
    return false
  }
  for i = 0; i < hashes; i = i + 1 {
    if chars[start_idx + i] != '#' {
      return false
    }
  }
  true
}

///|
fn matches_closing_multiline_chars(
  chars : Array[Char],
  start_idx : Int32,
  quote : Char,
  hashes : Int32,
) -> Bool {
  if start_idx + 3 + hashes > chars.length() {
    return false
  }
  chars[start_idx] == quote &&
  chars[start_idx + 1] == quote &&
  chars[start_idx + 2] == quote &&
  matches_hashes_chars(chars, start_idx + 3, hashes)
}

///|
fn skip_attr_quoted_in_prescan(
  chars : Array[Char],
  start_idx : Int32,
  hashes : Int32,
) -> Int32 {
  let mut i = start_idx + hashes
  if i >= chars.length() {
    return i
  }
  let quote = chars[i]
  let is_multiline = i + 2 < chars.length() &&
    chars[i + 1] == quote &&
    chars[i + 2] == quote
  if is_multiline {
    i += 3
    while i < chars.length() {
      if matches_closing_multiline_chars(chars, i, quote, hashes) {
        return i + 3 + hashes
      }
      if chars[i] == '\\' && matches_hashes_chars(chars, i + 1, hashes) {
        i += 1 + hashes
        if i < chars.length() {
          i += 1
        }
      } else {
        i += 1
      }
    }
    i
  } else {
    i += 1
    while i < chars.length() {
      let c = chars[i]
      if c == '\n' || c == '\r' {
        return i
      }
      if c == quote && matches_hashes_chars(chars, i + 1, hashes) {
        return i + 1 + hashes
      }
      if c == '\\' && matches_hashes_chars(chars, i + 1, hashes) {
        i += 1 + hashes
        if i < chars.length() && chars[i] != '\n' && chars[i] != '\r' {
          i += 1
        }
      } else {
        i += 1
      }
    }
    i
  }
}

///|
fn skip_attr_in_prescan(chars : Array[Char], start_idx : Int32) -> Int32 {
  let mut i = start_idx
  let delim_stack : Array[Char] = []
  while i < chars.length() {
    let ch = chars[i]
    if ch == '(' {
      delim_stack.push(')')
      i += 1
    } else if ch == '[' {
      delim_stack.push(']')
      i += 1
    } else if ch == '{' {
      delim_stack.push('}')
      i += 1
    } else if ch == ')' || ch == ']' || ch == '}' {
      if delim_stack.is_empty() {
        return i + 1
      } else {
        let expected = delim_stack.pop().unwrap()
        i += 1
        if ch != expected {
          return i
        }
      }
    } else if ch == '"' || ch == '\'' {
      i = skip_attr_quoted_in_prescan(chars, i, 0)
    } else if ch == '#' {
      let mut h = 0
      while i + h < chars.length() && chars[i + h] == '#' {
        h += 1
      }
      if i + h < chars.length() && (chars[i + h] == '"' || chars[i + h] == '\'') {
        i = skip_attr_quoted_in_prescan(chars, i, h)
      } else {
        i += 1
      }
    } else {
      i += 1
    }
  }
  i
}

///|
fn skip_lit_in_prescan(
  chars : Array[Char],
  start_idx : Int32,
  hashes : Int32,
  max_nest : Int32,
) -> Int32 {
  if max_nest <= 0 {
    return chars.length()
  }
  let mut i = start_idx + hashes
  if i >= chars.length() {
    return i
  }
  let quote = chars[i]
  let is_multiline = i + 2 < chars.length() &&
    chars[i + 1] == quote &&
    chars[i + 2] == quote
  if is_multiline {
    i += 3
    if i < chars.length() &&
      chars[i] == '\r' &&
      i + 1 < chars.length() &&
      chars[i + 1] == '\n' {
      i += 2
    } else if i < chars.length() && chars[i] == '\n' {
      i += 1
    } else {
      return i
    }
    while i < chars.length() {
      if matches_closing_multiline_chars(chars, i, quote, hashes) {
        return i + 3 + hashes
      }
      if chars[i] == '\\' && matches_hashes_chars(chars, i + 1, hashes) {
        i += 1 + hashes
        if i < chars.length() {
          if chars[i] == '(' {
            i = skip_interp_expr(chars, i + 1, max_nest - 1)
          } else {
            i += 1
          }
        }
      } else {
        i += 1
      }
    }
    i
  } else {
    i += 1
    while i < chars.length() {
      let c = chars[i]
      if c == '\n' || c == '\r' {
        return i
      }
      if c == quote && matches_hashes_chars(chars, i + 1, hashes) {
        return i + 1 + hashes
      }
      if c == '\\' && matches_hashes_chars(chars, i + 1, hashes) {
        i += 1 + hashes
        if i < chars.length() {
          if chars[i] == '(' {
            i = skip_interp_expr(chars, i + 1, max_nest - 1)
          } else if chars[i] != '\n' && chars[i] != '\r' {
            i += 1
          }
        }
      } else {
        i += 1
      }
    }
    i
  }
}

///|
fn skip_interp_expr(
  chars : Array[Char],
  start_idx : Int32,
  max_nest : Int32,
) -> Int32 {
  if max_nest <= 0 {
    return chars.length()
  }
  let mut i = start_idx
  let mut paren_depth = 1
  while i < chars.length() && paren_depth > 0 {
    let ch = chars[i]
    if ch == '(' {
      paren_depth += 1
      i += 1
    } else if ch == ')' {
      paren_depth -= 1
      i += 1
    } else if ch == '/' && i + 1 < chars.length() && chars[i + 1] == '/' {
      i += 2
      while i < chars.length() && chars[i] != '\n' {
        i += 1
      }
    } else if ch == '@' {
      let mut d = i + 1
      if d < chars.length() && is_ident_start(chars[d]) {
        d += 1
        while d < chars.length() && is_ident_continue(chars[d]) {
          d += 1
        }
        if d < chars.length() && chars[d] == '(' {
          i = skip_attr_in_prescan(chars, d + 1)
          continue
        }
      }
      i += 1
    } else if ch == '"' || ch == '\'' {
      i = skip_lit_in_prescan(chars, i, 0, max_nest - 1)
    } else if ch == '#' {
      let mut h = 0
      while i + h < chars.length() && chars[i + h] == '#' {
        h += 1
      }
      if i + h < chars.length() && (chars[i + h] == '"' || chars[i + h] == '\'') {
        i = skip_lit_in_prescan(chars, i, h, max_nest - 1)
      } else {
        i += 1
      }
    } else {
      i += 1
    }
  }
  i
}

///|
fn prescan_multiline_indent(
  chars : Array[Char],
  start_idx : Int32,
  quote : Char,
  hashes : Int32,
) -> Array[Char]? {
  let mut i = start_idx
  let mut at_line_start = true
  let mut ws_start = start_idx
  let mut ws_end = start_idx
  while i < chars.length() {
    if matches_closing_multiline_chars(chars, i, quote, hashes) {
      if at_line_start {
        let indent : Array[Char] = []
        for k = ws_start; k < ws_end; k = k + 1 {
          indent.push(chars[k])
        }
        return Some(indent)
      } else {
        return None
      }
    }
    let ch = chars[i]
    if ch == '\n' {
      i += 1
      at_line_start = true
      ws_start = i
      ws_end = i
    } else if ch == '\r' && i + 1 < chars.length() && chars[i + 1] == '\n' {
      i += 2
      at_line_start = true
      ws_start = i
      ws_end = i
    } else if (ch == ' ' || ch == '\t') && at_line_start {
      i += 1
      ws_end = i
    } else if ch == '\\' && matches_hashes_chars(chars, i + 1, hashes) {
      at_line_start = false
      i += 1 + hashes
      if i >= chars.length() {
        return None
      }
      let esc = chars[i]
      if esc == '(' {
        i = skip_interp_expr(chars, i + 1, 256)
      } else if esc == '\r' && i + 1 < chars.length() && chars[i + 1] == '\n' {
        i += 2
        at_line_start = true
        ws_start = i
        ws_end = i
      } else if esc == '\n' {
        i += 1
        at_line_start = true
        ws_start = i
        ws_end = i
      } else {
        i += 1
      }
    } else {
      at_line_start = false
      i += 1
    }
  }
  None
}

///|
fn Lexer::matches_hashes_at(
  self : Lexer,
  delta : Int32,
  hashes : Int32,
) -> Bool {
  matches_hashes_chars(self.chars, self.index + delta, hashes)
}

///|
fn Lexer::matches_closing_multiline_at(
  self : Lexer,
  delta : Int32,
  quote : Char,
  hashes : Int32,
) -> Bool {
  matches_closing_multiline_chars(self.chars, self.index + delta, quote, hashes)
}

///|
fn Lexer::peek_is_closing_multiline_line(
  self : Lexer,
  quote : Char,
  hashes : Int32,
) -> Bool {
  let mut d = 0
  while self.peek_at(d) == Some(' ') || self.peek_at(d) == Some('\t') {
    d += 1
  }
  self.matches_closing_multiline_at(d, quote, hashes)
}

///|
fn Lexer::consume_newline(self : Lexer, raw : StringBuilder) -> Unit {
  if self.peek() == Some('\r') && self.peek_at(1) == Some('\n') {
    let _ = self.advance()
    let _ = self.advance()
    raw.write_char('\r')
    raw.write_char('\n')
  } else if self.peek() == Some('\n') {
    let _ = self.advance()
    raw.write_char('\n')
  }
}

///|
fn Lexer::consume_closing_multiline(
  self : Lexer,
  raw : StringBuilder,
  quote : Char,
  hashes : Int32,
) -> Unit {
  for _i = 0; _i < 3; _i = _i + 1 {
    let _ = self.advance()
    raw.write_char(quote)
  }
  for _i = 0; _i < hashes; _i = _i + 1 {
    let _ = self.advance()
    raw.write_char('#')
  }
}

///|
fn Lexer::consume_indent_prefix(
  self : Lexer,
  indent : Array[Char],
  raw : StringBuilder,
) -> Bool {
  for expected in indent {
    if self.peek() == Some(expected) {
      let _ = self.advance()
      raw.write_char(expected)
    } else {
      match self.peek() {
        Some(ch) if ch != '\n' && ch != '\r' => {
          let _ = self.advance()
        }
        _ => ()
      }
      return false
    }
  }
  true
}

///|
fn unterminated_kind(is_bytes : Bool) -> LexErrorKind {
  if is_bytes {
    UnterminatedBytes
  } else {
    UnterminatedString
  }
}

///|
fn Lexer::decode_unicode_escape(
  self : Lexer,
  esc_start : Position,
  digits : Int32,
  raw : StringBuilder,
) -> Result[Char, LexError] {
  let label = if digits == 4 { "\\u" } else { "\\U" }
  let mut code = 0
  let mut overflow = false
  for _i = 0; _i < digits; _i = _i + 1 {
    match self.peek() {
      Some(ch) =>
        match hex_digit_value(ch) {
          Some(d) => {
            let _ = self.advance()
            raw.write_char(ch)
            if code > 0x10FFFF {
              overflow = true
            } else {
              code = (code << 4) | d
            }
          }
          None => {
            if ch != '\n' && ch != '\r' && ch != '"' && ch != '\'' {
              let _ = self.advance()
              raw.write_char(ch)
            }
            return Err({
              kind: InvalidEscapeSequence(
                "invalid hex digit in \{label} escape",
              ),
              span: { start: esc_start, end: self.position(), },
            })
          }
        }
      None =>
        return Err({
          kind: InvalidEscapeSequence("incomplete \{label} escape"),
          span: { start: esc_start, end: self.position(), },
        })
    }
  }
  if overflow || code > 0x10FFFF {
    return Err({
      kind: InvalidEscapeSequence("Unicode code point exceeds U+10FFFF"),
      span: { start: esc_start, end: self.position(), },
    })
  }
  if code >= 0xD800 && code <= 0xDFFF {
    return Err({
      kind: InvalidEscapeSequence("surrogate code point not allowed in escape"),
      span: { start: esc_start, end: self.position(), },
    })
  }
  match code.to_char() {
    Some(ch) => Ok(ch)
    None =>
      Err({
        kind: InvalidEscapeSequence("invalid Unicode scalar value"),
        span: { start: esc_start, end: self.position(), },
      })
  }
}

///|
fn Lexer::decode_hex_byte_escape(
  self : Lexer,
  esc_start : Position,
  raw : StringBuilder,
) -> Result[Byte, LexError] {
  let mut value = 0
  for _i = 0; _i < 2; _i = _i + 1 {
    match self.peek() {
      Some(ch) =>
        match hex_digit_value(ch) {
          Some(d) => {
            let _ = self.advance()
            raw.write_char(ch)
            value = (value << 4) | d
          }
          None => {
            if ch != '\n' && ch != '\r' && ch != '\'' {
              let _ = self.advance()
              raw.write_char(ch)
            }
            return Err({
              kind: InvalidEscapeSequence("invalid hex digit in \\x escape"),
              span: { start: esc_start, end: self.position(), },
            })
          }
        }
      None =>
        return Err({
          kind: InvalidEscapeSequence("incomplete \\x escape"),
          span: { start: esc_start, end: self.position(), },
        })
    }
  }
  Ok(value.to_byte())
}

///|
fn Lexer::decode_octal_byte_escape(
  self : Lexer,
  esc_start : Position,
  first_digit : Char,
  raw : StringBuilder,
) -> Result[Byte, LexError] {
  let mut value = octal_digit_value(first_digit).unwrap()
  for _i = 0; _i < 2; _i = _i + 1 {
    match self.peek() {
      Some(ch) =>
        match octal_digit_value(ch) {
          Some(d) => {
            let _ = self.advance()
            raw.write_char(ch)
            value = value * 8 + d
          }
          None => {
            if ch != '\n' && ch != '\r' && ch != '\'' {
              let _ = self.advance()
              raw.write_char(ch)
            }
            return Err({
              kind: InvalidEscapeSequence("invalid octal digit in octal escape"),
              span: { start: esc_start, end: self.position(), },
            })
          }
        }
      None =>
        return Err({
          kind: InvalidEscapeSequence("incomplete octal escape"),
          span: { start: esc_start, end: self.position(), },
        })
    }
  }
  if value > 255 {
    return Err({
      kind: InvalidEscapeSequence("octal escape value exceeds 255"),
      span: { start: esc_start, end: self.position(), },
    })
  }
  Ok(value.to_byte())
}

///|
fn Lexer::lex_escape(
  self : Lexer,
  esc_start : Position,
  is_bytes : Bool,
  raw : StringBuilder,
  out : LitBuf,
) -> Result[Unit, LexError] {
  let esc = self.advance().unwrap()
  raw.write_char(esc)
  match esc {
    '\\' => {
      out.push_char('\\')
      Ok(())
    }
    '/' => {
      out.push_char('/')
      Ok(())
    }
    'a' => {
      out.push_char('\u{07}')
      Ok(())
    }
    'b' => {
      out.push_char('\u{08}')
      Ok(())
    }
    'f' => {
      out.push_char('\u{0c}')
      Ok(())
    }
    'n' => {
      out.push_char('\n')
      Ok(())
    }
    'r' => {
      out.push_char('\r')
      Ok(())
    }
    't' => {
      out.push_char('\t')
      Ok(())
    }
    'v' => {
      out.push_char('\u{0b}')
      Ok(())
    }
    '"' if !is_bytes => {
      out.push_char('"')
      Ok(())
    }
    '\'' if is_bytes => {
      out.push_char('\'')
      Ok(())
    }
    'u' =>
      match self.decode_unicode_escape(esc_start, 4, raw) {
        Ok(ch) => {
          out.push_char(ch)
          Ok(())
        }
        Err(err) => Err(err)
      }
    'U' =>
      match self.decode_unicode_escape(esc_start, 8, raw) {
        Ok(ch) => {
          out.push_char(ch)
          Ok(())
        }
        Err(err) => Err(err)
      }
    'x' if is_bytes =>
      match self.decode_hex_byte_escape(esc_start, raw) {
        Ok(b) => {
          out.push_byte(b)
          Ok(())
        }
        Err(err) => Err(err)
      }
    d if is_bytes && is_octal_digit(d) =>
      match self.decode_octal_byte_escape(esc_start, d, raw) {
        Ok(b) => {
          out.push_byte(b)
          Ok(())
        }
        Err(err) => Err(err)
      }
    _ =>
      Err({
        kind: InvalidEscape(esc),
        span: { start: esc_start, end: self.position(), },
      })
  }
}

///|
fn Lexer::lex_string_or_bytes(
  self : Lexer,
  start : Position,
  is_bytes : Bool,
  hashes : Int32,
) -> Result[Token, LexError] {
  let quote = if is_bytes { '\'' } else { '"' }
  let raw = StringBuilder()
  for _i = 0; _i < hashes; _i = _i + 1 {
    let _ = self.advance()
    raw.write_char('#')
  }
  let is_multiline = self.peek() == Some(quote) &&
    self.peek_at(1) == Some(quote) &&
    self.peek_at(2) == Some(quote)
  if is_multiline {
    for _i = 0; _i < 3; _i = _i + 1 {
      let _ = self.advance()
      raw.write_char(quote)
    }
    match self.peek() {
      None =>
        return Err({
          kind: unterminated_kind(is_bytes),
          span: { start, end: self.position(), },
        })
      Some('\n') => self.consume_newline(raw)
      Some('\r') if self.peek_at(1) == Some('\n') => self.consume_newline(raw)
      _ =>
        return Err({
          kind: InvalidMultilineString(
            "opening multiline delimiter must be followed by a newline",
          ),
          span: { start, end: self.position(), },
        })
    }
    let expected_indent = prescan_multiline_indent(
      self.chars,
      self.index,
      quote,
      hashes,
    )
    self.scan_multiline_chunk(
      start, is_bytes, hashes, false, expected_indent, true, start, raw,
    )
  } else {
    let _ = self.advance() // consume opening quote
    raw.write_char(quote)
    self.scan_single_line_chunk(start, is_bytes, hashes, false, start, raw)
  }
}

///|
fn Lexer::scan_single_line_chunk(
  self : Lexer,
  token_start : Position,
  is_bytes : Bool,
  hashes : Int32,
  is_continuation : Bool,
  lit_start : Position,
  raw : StringBuilder,
) -> Result[Token, LexError] {
  let quote = if is_bytes { '\'' } else { '"' }
  let out = LitBuf::new(is_bytes)
  while self.peek() is Some(ch) {
    match ch {
      '\n' | '\r' =>
        return Err({
          kind: unterminated_kind(is_bytes),
          span: { start: lit_start, end: self.position(), },
        })
      c if c == quote && self.matches_hashes_at(1, hashes) => {
        let _ = self.advance()
        raw.write_char(quote)
        for _i = 0; _i < hashes; _i = _i + 1 {
          let _ = self.advance()
          raw.write_char('#')
        }
        let kind = if is_continuation {
          out.into_interp_end()
        } else {
          out.into_lit_kind()
        }
        return Ok({
          kind,
          lexeme: raw.to_string(),
          span: { start: token_start, end: self.position(), },
        })
      }
      '\\' if self.matches_hashes_at(1, hashes) => {
        let esc_start = self.position()
        let _ = self.advance()
        raw.write_char('\\')
        for _i = 0; _i < hashes; _i = _i + 1 {
          let _ = self.advance()
          raw.write_char('#')
        }
        match self.peek() {
          None | Some('\n') | Some('\r') =>
            return Err({
              kind: unterminated_kind(is_bytes),
              span: { start: lit_start, end: self.position(), },
            })
          Some('(') => {
            let _ = self.advance()
            raw.write_char('(')
            self.interp_stack.push({
              is_bytes,
              is_multiline: false,
              hashes,
              expected_indent: None,
              lit_start,
              paren_depth: 0,
            })
            let kind = if is_continuation {
              out.into_interp_mid()
            } else {
              out.into_interp_start()
            }
            return Ok({
              kind,
              lexeme: raw.to_string(),
              span: { start: token_start, end: self.position(), },
            })
          }
          Some(_) =>
            match self.lex_escape(esc_start, is_bytes, raw, out) {
              Ok(_) => ()
              Err(err) => return Err(err)
            }
        }
      }
      _ => {
        let _ = self.advance()
        raw.write_char(ch)
        out.push_char(ch)
      }
    }
  }
  Err({
    kind: unterminated_kind(is_bytes),
    span: { start: lit_start, end: self.position(), },
  })
}

///|
fn Lexer::scan_multiline_chunk(
  self : Lexer,
  token_start : Position,
  is_bytes : Bool,
  hashes : Int32,
  is_continuation : Bool,
  expected_indent : Array[Char]?,
  at_line_start_init : Bool,
  lit_start : Position,
  raw : StringBuilder,
) -> Result[Token, LexError] {
  let quote = if is_bytes { '\'' } else { '"' }
  let out = LitBuf::new(is_bytes)
  let mut at_line_start = at_line_start_init
  while true {
    if at_line_start {
      if self.peek_is_closing_multiline_line(quote, hashes) {
        let closing_start = self.position()
        let closing_ws : Array[Char] = []
        while self.peek() == Some(' ') || self.peek() == Some('\t') {
          let ws = self.advance().unwrap()
          raw.write_char(ws)
          closing_ws.push(ws)
        }
        self.consume_closing_multiline(raw, quote, hashes)
        match expected_indent {
          Some(exp) =>
            if closing_ws != exp {
              return Err({
                kind: InvalidMultilineString(
                  "closing delimiter indentation mismatch",
                ),
                span: { start: closing_start, end: self.position(), },
              })
            }
          None =>
            return Err({
              kind: InvalidMultilineString(
                "unable to determine multiline closing indentation",
              ),
              span: { start: closing_start, end: self.position(), },
            })
        }
        let kind = if is_continuation {
          out.into_interp_end()
        } else {
          out.into_lit_kind()
        }
        return Ok({
          kind,
          lexeme: raw.to_string(),
          span: { start: token_start, end: self.position(), },
        })
      }
      if self.peek() is None {
        return Err({
          kind: unterminated_kind(is_bytes),
          span: { start: lit_start, end: self.position(), },
        })
      }
      if self.peek() == Some('\n') ||
        (self.peek() == Some('\r') && self.peek_at(1) == Some('\n')) {
        self.consume_newline(raw)
        if !self.peek_is_closing_multiline_line(quote, hashes) {
          out.push_char('\n')
        }
        continue
      }
      let line_start = self.position()
      let indent = match expected_indent {
        Some(exp) => exp
        None => []
      }
      if !self.consume_indent_prefix(indent, raw) {
        return Err({
          kind: InvalidMultilineString(
            "line indentation does not match closing delimiter",
          ),
          span: { start: line_start, end: self.position(), },
        })
      }
      at_line_start = false
    }
    if self.matches_closing_multiline_at(0, quote, hashes) {
      let err_start = self.position()
      self.consume_closing_multiline(raw, quote, hashes)
      return Err({
        kind: InvalidMultilineString(
          "closing delimiter must be preceded only by whitespace",
        ),
        span: { start: err_start, end: self.position(), },
      })
    }
    match self.peek() {
      None =>
        return Err({
          kind: unterminated_kind(is_bytes),
          span: { start: lit_start, end: self.position(), },
        })
      Some('\n') => {
        self.consume_newline(raw)
        if !self.peek_is_closing_multiline_line(quote, hashes) {
          out.push_char('\n')
        }
        at_line_start = true
      }
      Some('\r') if self.peek_at(1) == Some('\n') => {
        self.consume_newline(raw)
        if !self.peek_is_closing_multiline_line(quote, hashes) {
          out.push_char('\n')
        }
        at_line_start = true
      }
      Some('\\') if self.matches_hashes_at(1, hashes) => {
        let esc_start = self.position()
        let _ = self.advance()
        raw.write_char('\\')
        for _i = 0; _i < hashes; _i = _i + 1 {
          let _ = self.advance()
          raw.write_char('#')
        }
        match self.peek() {
          None =>
            return Err({
              kind: unterminated_kind(is_bytes),
              span: { start: lit_start, end: self.position(), },
            })
          Some('(') => {
            let _ = self.advance()
            raw.write_char('(')
            self.interp_stack.push({
              is_bytes,
              is_multiline: true,
              hashes,
              expected_indent,
              lit_start,
              paren_depth: 0,
            })
            let kind = if is_continuation {
              out.into_interp_mid()
            } else {
              out.into_interp_start()
            }
            return Ok({
              kind,
              lexeme: raw.to_string(),
              span: { start: token_start, end: self.position(), },
            })
          }
          Some('\n') => {
            self.consume_newline(raw)
            if self.peek_is_closing_multiline_line(quote, hashes) {
              return Err({
                kind: InvalidMultilineString(
                  "cannot escape final newline before closing delimiter",
                ),
                span: { start: esc_start, end: self.position(), },
              })
            }
            at_line_start = true
          }
          Some('\r') if self.peek_at(1) == Some('\n') => {
            self.consume_newline(raw)
            if self.peek_is_closing_multiline_line(quote, hashes) {
              return Err({
                kind: InvalidMultilineString(
                  "cannot escape final newline before closing delimiter",
                ),
                span: { start: esc_start, end: self.position(), },
              })
            }
            at_line_start = true
          }
          Some(_) =>
            match self.lex_escape(esc_start, is_bytes, raw, out) {
              Ok(_) => ()
              Err(err) => return Err(err)
            }
        }
      }
      Some(ch) => {
        let _ = self.advance()
        raw.write_char(ch)
        out.push_char(ch)
      }
    }
  }
  Err({
    kind: unterminated_kind(is_bytes),
    span: { start: lit_start, end: self.position(), },
  })
}

///|
fn Lexer::scan_attr_quoted(
  self : Lexer,
  raw : StringBuilder,
  body : StringBuilder,
  hashes : Int32,
) -> Bool {
  for _i = 0; _i < hashes; _i = _i + 1 {
    let _ = self.advance()
    raw.write_char('#')
    body.write_char('#')
  }
  let quote = match self.peek() {
    Some(q) => q
    None => return false
  }
  let is_multiline = self.peek_at(1) == Some(quote) &&
    self.peek_at(2) == Some(quote)
  if is_multiline {
    for _i = 0; _i < 3; _i = _i + 1 {
      let _ = self.advance()
      raw.write_char(quote)
      body.write_char(quote)
    }
    while true {
      if self.matches_closing_multiline_at(0, quote, hashes) {
        for _i = 0; _i < 3; _i = _i + 1 {
          let _ = self.advance()
          raw.write_char(quote)
          body.write_char(quote)
        }
        for _i = 0; _i < hashes; _i = _i + 1 {
          let _ = self.advance()
          raw.write_char('#')
          body.write_char('#')
        }
        return true
      }
      match self.peek() {
        None => return false
        Some('\\') if self.matches_hashes_at(1, hashes) => {
          let _ = self.advance()
          raw.write_char('\\')
          body.write_char('\\')
          for _i = 0; _i < hashes; _i = _i + 1 {
            let _ = self.advance()
            raw.write_char('#')
            body.write_char('#')
          }
          match self.advance() {
            Some(esc) => {
              raw.write_char(esc)
              body.write_char(esc)
            }
            None => return false
          }
        }
        Some(ch) => {
          let _ = self.advance()
          raw.write_char(ch)
          body.write_char(ch)
        }
      }
    }
    false
  } else {
    let _ = self.advance()
    raw.write_char(quote)
    body.write_char(quote)
    while true {
      match self.peek() {
        None | Some('\n') | Some('\r') => return false
        Some(c) if c == quote && self.matches_hashes_at(1, hashes) => {
          let _ = self.advance()
          raw.write_char(quote)
          body.write_char(quote)
          for _i = 0; _i < hashes; _i = _i + 1 {
            let _ = self.advance()
            raw.write_char('#')
            body.write_char('#')
          }
          return true
        }
        Some('\\') if self.matches_hashes_at(1, hashes) => {
          let _ = self.advance()
          raw.write_char('\\')
          body.write_char('\\')
          for _i = 0; _i < hashes; _i = _i + 1 {
            let _ = self.advance()
            raw.write_char('#')
            body.write_char('#')
          }
          match self.peek() {
            None | Some('\n') | Some('\r') => return false
            Some(esc) => {
              let _ = self.advance()
              raw.write_char(esc)
              body.write_char(esc)
            }
          }
        }
        Some(ch) => {
          let _ = self.advance()
          raw.write_char(ch)
          body.write_char(ch)
        }
      }
    }
    false
  }
}

///|
fn Lexer::lex_attribute(
  self : Lexer,
  start : Position,
) -> Result[Token, LexError] {
  // Verify `@ident(` before committing; bare `@` returns UnexpectedChar('@').
  let mut delta = 1
  match self.peek_at(delta) {
    Some(ch) if is_ident_start(ch) => {
      delta += 1
      while self.peek_at(delta) is Some(c) && is_ident_continue(c) {
        delta += 1
      }
    }
    _ => {
      let _ = self.advance()
      return Err({
        kind: UnexpectedChar('@'),
        span: { start, end: self.position(), },
      })
    }
  }
  if self.peek_at(delta) != Some('(') {
    let _ = self.advance()
    return Err({
      kind: UnexpectedChar('@'),
      span: { start, end: self.position(), },
    })
  }
  let raw = StringBuilder()
  let name = StringBuilder()
  let body = StringBuilder()
  let _ = self.advance() // consume '@'
  raw.write_char('@')
  while self.peek() is Some(ch) && is_ident_continue(ch) {
    let _ = self.advance()
    raw.write_char(ch)
    name.write_char(ch)
  }
  let _ = self.advance() // consume '('
  raw.write_char('(')
  let delim_stack : Array[Char] = []
  while true {
    match self.peek() {
      None =>
        return Err({
          kind: UnterminatedAttribute,
          span: { start, end: self.position(), },
        })
      Some('(') => {
        let _ = self.advance()
        raw.write_char('(')
        body.write_char('(')
        delim_stack.push(')')
      }
      Some('[') => {
        let _ = self.advance()
        raw.write_char('[')
        body.write_char('[')
        delim_stack.push(']')
      }
      Some('{') => {
        let _ = self.advance()
        raw.write_char('{')
        body.write_char('{')
        delim_stack.push('}')
      }
      Some(')') | Some(']') | Some('}') as close_opt => {
        let close = close_opt.unwrap()
        if delim_stack.is_empty() {
          let _ = self.advance()
          if close == ')' {
            raw.write_char(')')
            return Ok({
              kind: Attribute(name.to_string(), body.to_string()),
              lexeme: raw.to_string(),
              span: { start, end: self.position(), },
            })
          } else {
            return Err({
              kind: UnterminatedAttribute,
              span: { start, end: self.position(), },
            })
          }
        } else {
          let expected = delim_stack.pop().unwrap()
          let _ = self.advance()
          if close == expected {
            raw.write_char(close)
            body.write_char(close)
          } else {
            return Err({
              kind: UnterminatedAttribute,
              span: { start, end: self.position(), },
            })
          }
        }
      }
      Some('"') | Some('\'') =>
        if !self.scan_attr_quoted(raw, body, 0) {
          return Err({
            kind: UnterminatedAttribute,
            span: { start, end: self.position(), },
          })
        }
      Some('#') => {
        let mut h = 0
        while self.peek_at(h) == Some('#') {
          h += 1
        }
        match self.peek_at(h) {
          Some('"') | Some('\'') =>
            if !self.scan_attr_quoted(raw, body, h) {
              return Err({
                kind: UnterminatedAttribute,
                span: { start, end: self.position(), },
              })
            }
          _ => {
            let _ = self.advance()
            raw.write_char('#')
            body.write_char('#')
          }
        }
      }
      Some(ch) => {
        let _ = self.advance()
        raw.write_char(ch)
        body.write_char(ch)
      }
    }
  }
  Err({ kind: UnterminatedAttribute, span: { start, end: self.position(), }, })
}

///|
fn Lexer::make_token(
  self : Lexer,
  kind : TokenKind,
  lexeme : String,
  start : Position,
) -> Token {
  { kind, lexeme, span: { start, end: self.position(), }, }
}

///|
fn Lexer::next_token(self : Lexer) -> Result[Token, LexError] {
  self.skip_whitespace_and_comments()
  let start = self.position()
  match self.peek() {
    None =>
      if !self.interp_stack.is_empty() {
        let frame = self.interp_stack[self.interp_stack.length() - 1]
        Err({
          kind: unterminated_kind(frame.is_bytes),
          span: { start: frame.lit_start, end: self.position(), },
        })
      } else {
        Ok(self.make_token(Eof, "", start))
      }
    Some(ch) if is_ident_start(ch) => Ok(self.lex_ident_or_keyword(start))
    Some('#') => self.lex_hash(start)
    Some('@') => self.lex_attribute(start)
    Some(ch) if is_ascii_digit(ch) => self.lex_number(start)
    Some('"') => self.lex_string_or_bytes(start, false, 0)
    Some('\'') => self.lex_string_or_bytes(start, true, 0)
    Some('.') =>
      if self.peek_at(1) == Some('.') && self.peek_at(2) == Some('.') {
        let _ = self.advance()
        let _ = self.advance()
        let _ = self.advance()
        Ok(self.make_token(Ellipsis, "...", start))
      } else {
        match self.peek_at(1) {
          Some(next_ch) if is_ascii_digit(next_ch) => self.lex_number(start)
          _ => {
            let _ = self.advance()
            Ok(self.make_token(Dot, ".", start))
          }
        }
      }
    Some('{') => {
      let _ = self.advance()
      Ok(self.make_token(LBrace, "{", start))
    }
    Some('}') => {
      let _ = self.advance()
      Ok(self.make_token(RBrace, "}", start))
    }
    Some('[') => {
      let _ = self.advance()
      Ok(self.make_token(LBracket, "[", start))
    }
    Some(']') => {
      let _ = self.advance()
      Ok(self.make_token(RBracket, "]", start))
    }
    Some('(') => {
      let _ = self.advance()
      if !self.interp_stack.is_empty() {
        self.interp_stack[self.interp_stack.length() - 1].paren_depth += 1
      }
      Ok(self.make_token(LParen, "(", start))
    }
    Some(')') =>
      if !self.interp_stack.is_empty() {
        let top_idx = self.interp_stack.length() - 1
        if self.interp_stack[top_idx].paren_depth > 0 {
          self.interp_stack[top_idx].paren_depth -= 1
          let _ = self.advance()
          Ok(self.make_token(RParen, ")", start))
        } else {
          let frame = self.interp_stack.pop().unwrap()
          let raw = StringBuilder()
          let _ = self.advance() // consume ')'
          raw.write_char(')')
          if frame.is_multiline {
            self.scan_multiline_chunk(
              start,
              frame.is_bytes,
              frame.hashes,
              true,
              frame.expected_indent,
              false,
              frame.lit_start,
              raw,
            )
          } else {
            self.scan_single_line_chunk(
              start,
              frame.is_bytes,
              frame.hashes,
              true,
              frame.lit_start,
              raw,
            )
          }
        }
      } else {
        let _ = self.advance()
        Ok(self.make_token(RParen, ")", start))
      }
    Some(':') => {
      let _ = self.advance()
      Ok(self.make_token(Colon, ":", start))
    }
    Some(',') => {
      let _ = self.advance()
      Ok(self.make_token(Comma, ",", start))
    }
    Some('&') => {
      let _ = self.advance()
      if self.peek() == Some('&') {
        let _ = self.advance()
        Ok(self.make_token(Land, "&&", start))
      } else {
        Ok(self.make_token(And, "&", start))
      }
    }
    Some('|') => {
      let _ = self.advance()
      if self.peek() == Some('|') {
        let _ = self.advance()
        Ok(self.make_token(Lor, "||", start))
      } else {
        Ok(self.make_token(Or, "|", start))
      }
    }
    Some('*') => {
      let _ = self.advance()
      Ok(self.make_token(Star, "*", start))
    }
    Some('?') => {
      let _ = self.advance()
      Ok(self.make_token(Question, "?", start))
    }
    Some('+') => {
      let _ = self.advance()
      Ok(self.make_token(Plus, "+", start))
    }
    Some('-') => {
      let _ = self.advance()
      Ok(self.make_token(Minus, "-", start))
    }
    Some('/') => {
      let _ = self.advance()
      Ok(self.make_token(Slash, "/", start))
    }
    Some('=') => {
      let _ = self.advance()
      match self.peek() {
        Some('=') => {
          let _ = self.advance()
          Ok(self.make_token(Eq, "==", start))
        }
        Some('~') => {
          let _ = self.advance()
          Ok(self.make_token(Match, "=~", start))
        }
        _ => Ok(self.make_token(Assign, "=", start))
      }
    }
    Some('!') => {
      let _ = self.advance()
      match self.peek() {
        Some('=') => {
          let _ = self.advance()
          Ok(self.make_token(Neq, "!=", start))
        }
        Some('~') => {
          let _ = self.advance()
          Ok(self.make_token(NotMatch, "!~", start))
        }
        _ => Ok(self.make_token(Bang, "!", start))
      }
    }
    Some('<') => {
      let _ = self.advance()
      if self.peek() == Some('=') {
        let _ = self.advance()
        Ok(self.make_token(Le, "<=", start))
      } else {
        Ok(self.make_token(Lt, "<", start))
      }
    }
    Some('>') => {
      let _ = self.advance()
      if self.peek() == Some('=') {
        let _ = self.advance()
        Ok(self.make_token(Ge, ">=", start))
      } else {
        Ok(self.make_token(Gt, ">", start))
      }
    }
    Some(unexpected) => {
      let _ = self.advance()
      Err({
        kind: UnexpectedChar(unexpected),
        span: { start, end: self.position(), },
      })
    }
  }
}

///|
/// Tokenizes a CUE source string into tokens (ending with `Eof`) and all line
/// comments in source order.
pub fn tokenize_with_comments(
  source : String,
) -> Result[(Array[Token], Array[Comment]), LexError] {
  let lexer = Lexer::new(source)
  let tokens : Array[Token] = []
  let mut done = false
  while !done {
    match lexer.next_token() {
      Ok(tok) => {
        done = tok.kind == Eof
        tokens.push(tok)
      }
      Err(err) => return Err(err)
    }
  }
  Ok((tokens, lexer.comments))
}

///|
/// Tokenizes a CUE source string into a sequence of tokens ending with `Eof`.
pub fn tokenize(source : String) -> Result[Array[Token], LexError] {
  match tokenize_with_comments(source) {
    Ok((tokens, _)) => Ok(tokens)
    Err(err) => Err(err)
  }
}
