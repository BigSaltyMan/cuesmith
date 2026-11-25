///|
priv struct Lexer {
  chars : Array[Char]
  mut index : Int
  mut offset : Int
  mut line : Int
  mut column : Int
}

///|
fn Lexer::new(source : String) -> Lexer {
  { chars: source.to_array(), index: 0, offset: 0, line: 1, column: 1, }
}

///|
fn utf8_char_len(ch : Char) -> Int {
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
fn Lexer::peek_at(self : Lexer, delta : Int) -> Char? {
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
fn is_octal_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '7'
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
fn Lexer::skip_whitespace_and_comments(self : Lexer) -> Unit {
  while true {
    match self.peek() {
      Some(' ') | Some('\t') | Some('\r') | Some('\n') => {
        let _ = self.advance()
      }
      Some('/') if self.peek_at(1) == Some('/') => {
        let _ = self.advance()
        let _ = self.advance()
        while true {
          match self.peek() {
            Some('\n') | None => break
            Some(_) => {
              let _ = self.advance()
            }
          }
        }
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
fn Lexer::lex_def_ident(
  self : Lexer,
  start : Position,
) -> Result[Token, LexError] {
  let _ = self.advance() // consume '#'
  match self.peek() {
    Some(ch) if is_ident_start(ch) => {
      let buf = StringBuilder()
      buf.write_char('#')
      while true {
        match self.peek() {
          Some(c) if is_ident_continue(c) => {
            let _ = self.advance()
            buf.write_char(c)
          }
          _ => break
        }
      }
      let text = buf.to_string()
      Ok({
        kind: DefIdent(text),
        lexeme: text,
        span: { start, end: self.position(), },
      })
    }
    _ =>
      Err({ kind: UnexpectedChar('#'), span: { start, end: self.position(), }, })
  }
}

///|
fn Lexer::scan_digits_with_underscores(
  self : Lexer,
  buf : StringBuilder,
  is_digit : (Char) -> Bool,
) -> (Int, Bool) {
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
fn Lexer::lex_number(self : Lexer, start : Position) -> Result[Token, LexError] {
  let buf = StringBuilder()
  // Leading dot float such as `.5`
  if self.peek() == Some('.') {
    let _ = self.advance()
    buf.write_char('.')
    let (frac_count, frac_bad) = self.scan_digits_with_underscores(
      buf, is_ascii_digit,
    )
    if frac_count == 0 || frac_bad {
      return Err({
        kind: InvalidNumber(buf.to_string()),
        span: { start, end: self.position(), },
      })
    }
    return self.finish_exponent(start, buf, true)
  }
  // Base-prefixed integers: 0x, 0o, 0b
  if self.peek() == Some('0') {
    match self.peek_at(1) {
      Some('x') | Some('X') => {
        let _ = self.advance()
        let prefix = self.advance().unwrap()
        buf.write_char('0')
        buf.write_char(prefix)
        let (count, bad) = self.scan_digits_with_underscores(buf, is_hex_digit)
        let text = buf.to_string()
        if count == 0 || bad {
          return Err({
            kind: InvalidNumber(text),
            span: { start, end: self.position(), },
          })
        }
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
        let text = buf.to_string()
        if count == 0 || bad {
          return Err({
            kind: InvalidNumber(text),
            span: { start, end: self.position(), },
          })
        }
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
        let text = buf.to_string()
        if count == 0 || bad {
          return Err({
            kind: InvalidNumber(text),
            span: { start, end: self.position(), },
          })
        }
        return Ok({
          kind: IntLit(text),
          lexeme: text,
          span: { start, end: self.position(), },
        })
      }
      _ => ()
    }
  }
  let (int_count, int_bad) = self.scan_digits_with_underscores(
    buf, is_ascii_digit,
  )
  if int_count == 0 || int_bad {
    return Err({
      kind: InvalidNumber(buf.to_string()),
      span: { start, end: self.position(), },
    })
  }
  let mut is_float = false
  if self.peek() == Some('.') {
    match self.peek_at(1) {
      Some(next_ch) if is_ascii_digit(next_ch) => {
        is_float = true
        let _ = self.advance()
        buf.write_char('.')
        let (frac_count, frac_bad) = self.scan_digits_with_underscores(
          buf, is_ascii_digit,
        )
        if frac_count == 0 || frac_bad {
          return Err({
            kind: InvalidNumber(buf.to_string()),
            span: { start, end: self.position(), },
          })
        }
      }
      _ => ()
    }
  }
  self.finish_exponent(start, buf, is_float)
}

///|
fn Lexer::finish_exponent(
  self : Lexer,
  start : Position,
  buf : StringBuilder,
  initial_float : Bool,
) -> Result[Token, LexError] {
  let mut is_float = initial_float
  match self.peek() {
    Some('e') | Some('E') => {
      is_float = true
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
      if exp_count == 0 || exp_bad {
        return Err({
          kind: InvalidNumber(buf.to_string()),
          span: { start, end: self.position(), },
        })
      }
    }
    _ => ()
  }
  let text = buf.to_string()
  let kind = if is_float { FloatLit(text) } else { IntLit(text) }
  Ok({ kind, lexeme: text, span: { start, end: self.position(), }, })
}

///|
fn Lexer::lex_string(self : Lexer, start : Position) -> Result[Token, LexError] {
  let raw = StringBuilder()
  let value = StringBuilder()
  let _ = self.advance() // consume opening '"'
  raw.write_char('"')
  while self.peek() is Some(ch) {
    match ch {
      '\n' | '\r' =>
        return Err({
          kind: UnterminatedString,
          span: { start, end: self.position(), },
        })
      '"' => {
        let _ = self.advance()
        raw.write_char('"')
        return Ok({
          kind: StringLit(value.to_string()),
          lexeme: raw.to_string(),
          span: { start, end: self.position(), },
        })
      }
      '\\' => {
        let esc_start = self.position()
        let _ = self.advance()
        raw.write_char('\\')
        match self.peek() {
          None | Some('\n') | Some('\r') =>
            return Err({
              kind: UnterminatedString,
              span: { start, end: self.position(), },
            })
          Some(esc) => {
            let _ = self.advance()
            raw.write_char(esc)
            match esc {
              '"' => value.write_char('"')
              '\\' => value.write_char('\\')
              '/' => value.write_char('/')
              'n' => value.write_char('\n')
              'r' => value.write_char('\r')
              't' => value.write_char('\t')
              'a' => value.write_char('\u{07}')
              'b' => value.write_char('\u{08}')
              'f' => value.write_char('\u{0c}')
              'v' => value.write_char('\u{0b}')
              _ =>
                return Err({
                  kind: InvalidEscape(esc),
                  span: { start: esc_start, end: self.position(), },
                })
            }
          }
        }
      }
      _ => {
        let _ = self.advance()
        raw.write_char(ch)
        value.write_char(ch)
      }
    }
  }
  Err({ kind: UnterminatedString, span: { start, end: self.position(), }, })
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
    None => Ok(self.make_token(Eof, "", start))
    Some(ch) if is_ident_start(ch) => Ok(self.lex_ident_or_keyword(start))
    Some('#') => self.lex_def_ident(start)
    Some(ch) if is_ascii_digit(ch) => self.lex_number(start)
    Some('"') => self.lex_string(start)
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
      Ok(self.make_token(LParen, "(", start))
    }
    Some(')') => {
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
      Ok(self.make_token(And, "&", start))
    }
    Some('|') => {
      let _ = self.advance()
      Ok(self.make_token(Or, "|", start))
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
/// Tokenizes a CUE source string into a sequence of tokens ending with `Eof`.
pub fn tokenize(source : String) -> Result[Array[Token], LexError] {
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
  Ok(tokens)
}
