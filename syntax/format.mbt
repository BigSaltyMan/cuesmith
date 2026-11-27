///|
fn write_indent(buf : StringBuilder, indent : Int) -> Unit {
  for _ in 0..<indent {
    buf.write_char('\t')
  }
}

///|
fn hex_digit(n : Int) -> Char {
  match n & 0xf {
    0 => '0'
    1 => '1'
    2 => '2'
    3 => '3'
    4 => '4'
    5 => '5'
    6 => '6'
    7 => '7'
    8 => '8'
    9 => '9'
    10 => 'a'
    11 => 'b'
    12 => 'c'
    13 => 'd'
    14 => 'e'
    _ => 'f'
  }
}

///|
fn format_ident(buf : StringBuilder, name : String, kind : IdentKind) -> Unit {
  match kind {
    Regular => buf.write_string(name)
    Def =>
      if name.has_prefix("#") {
        buf.write_string(name)
      } else {
        buf.write_char('#')
        buf.write_string(name)
      }
    Hidden =>
      if name.has_prefix("_") {
        buf.write_string(name)
      } else {
        buf.write_char('_')
        buf.write_string(name)
      }
    HiddenDef =>
      if name.has_prefix("_#") {
        buf.write_string(name)
      } else if name.has_prefix("#") {
        buf.write_char('_')
        buf.write_string(name)
      } else {
        buf.write_string("_#")
        buf.write_string(name)
      }
  }
}

///|
fn write_escaped_string_chunk(buf : StringBuilder, text : String) -> Unit {
  for ch in text {
    match ch {
      '"' => buf.write_string("\\\"")
      '\\' => buf.write_string("\\\\")
      '\n' => buf.write_string("\\n")
      '\r' => buf.write_string("\\r")
      '\t' => buf.write_string("\\t")
      '\u{07}' => buf.write_string("\\a")
      '\u{08}' => buf.write_string("\\b")
      '\u{0c}' => buf.write_string("\\f")
      '\u{0b}' => buf.write_string("\\v")
      _ => {
        let code = ch.to_int()
        if code < 0x20 || code == 0x7f || (code >= 0x80 && code <= 0x9f) {
          buf.write_string("\\u")
          buf.write_char(hex_digit(code >> 12))
          buf.write_char(hex_digit(code >> 8))
          buf.write_char(hex_digit(code >> 4))
          buf.write_char(hex_digit(code))
        } else {
          buf.write_char(ch)
        }
      }
    }
  }
}

///|
fn format_string_lit(buf : StringBuilder, text : String) -> Unit {
  buf.write_char('"')
  write_escaped_string_chunk(buf, text)
  buf.write_char('"')
}

///|
fn write_escaped_bytes_chunk(buf : StringBuilder, data : Bytes) -> Unit {
  for byte in data {
    let b = byte.to_int()
    match b {
      0x27 => buf.write_string("\\'")
      0x5c => buf.write_string("\\\\")
      0x0a => buf.write_string("\\n")
      0x0d => buf.write_string("\\r")
      0x09 => buf.write_string("\\t")
      0x07 => buf.write_string("\\a")
      0x08 => buf.write_string("\\b")
      0x0c => buf.write_string("\\f")
      0x0b => buf.write_string("\\v")
      _ if b >= 0x20 && b <= 0x7e =>
        match b.to_char() {
          Some(ch) => buf.write_char(ch)
          None => {
            buf.write_string("\\x")
            buf.write_char(hex_digit(b >> 4))
            buf.write_char(hex_digit(b))
          }
        }
      _ => {
        buf.write_string("\\x")
        buf.write_char(hex_digit(b >> 4))
        buf.write_char(hex_digit(b))
      }
    }
  }
}

///|
fn format_bytes_lit(buf : StringBuilder, data : Bytes) -> Unit {
  buf.write_char('\'')
  write_escaped_bytes_chunk(buf, data)
  buf.write_char('\'')
}

///|
priv struct Formatter {
  buf : StringBuilder
  comments : Array[Comment]
  mut comment_idx : Int
}

///|
fn Formatter::new(comments : Array[Comment]) -> Formatter {
  { buf: StringBuilder(), comments, comment_idx: 0, }
}

///|
fn Formatter::peek_comment(self : Formatter) -> Comment? {
  if self.comment_idx < self.comments.length() {
    Some(self.comments[self.comment_idx])
  } else {
    None
  }
}

///|
fn Formatter::has_comment_in_range(
  self : Formatter,
  start_offset : Int,
  end_offset : Int,
) -> Bool {
  if self.comment_idx >= self.comments.length() || start_offset >= end_offset {
    return false
  }
  for i = self.comment_idx; i < self.comments.length(); i = i + 1 {
    let c = self.comments[i]
    if c.span.start.offset >= end_offset {
      return false
    }
    if c.span.start.offset >= start_offset && c.span.end.offset < end_offset {
      return true
    }
  }
  false
}

///|
fn Formatter::has_comment_in_span(self : Formatter, span : Span) -> Bool {
  self.has_comment_in_range(span.start.offset, span.end.offset)
}

///|
fn Formatter::emit_inline_comment(
  self : Formatter,
  end_pos : Position,
  limit_offset : Int?,
) -> Bool {
  match self.peek_comment() {
    Some(c) if c.span.start.line == end_pos.line &&
      c.span.start.offset >= end_pos.offset => {
      let within_limit = match limit_offset {
        Some(lim) => c.span.end.offset <= lim
        None => true
      }
      if within_limit {
        self.buf.write_char(' ')
        self.buf.write_string(c.text)
        self.comment_idx += 1
        true
      } else {
        false
      }
    }
    _ => false
  }
}

///|
fn Formatter::emit_open_delim_comment(
  self : Formatter,
  open_pos : Position,
  limit_offset : Int,
) -> Bool {
  match self.peek_comment() {
    Some(c) if c.span.start.line == open_pos.line &&
      c.span.start.offset > open_pos.offset &&
      c.span.end.offset <= limit_offset => {
      self.buf.write_char(' ')
      self.buf.write_string(c.text)
      self.comment_idx += 1
      true
    }
    _ => false
  }
}

///|
/// Emits all unconsumed comments ending at or before `before_offset` at `indent`.
/// Preserves single blank-line separation from `prev_end_line`, between comment
/// blocks, and before `next_start_line` (collapsing 2+ blank lines to 1).
fn Formatter::emit_leading_comments(
  self : Formatter,
  before_offset : Int,
  next_start_line : Int,
  indent : Int,
  prev_end_line : Int?,
) -> Bool {
  let mut emitted = false
  let mut prev_line = prev_end_line
  while self.peek_comment() is Some(c) && c.span.end.offset <= before_offset {
    if prev_line is Some(pl) && c.span.start.line > pl + 1 {
      self.buf.write_char('\n')
    }
    write_indent(self.buf, indent)
    self.buf.write_string(c.text)
    self.buf.write_char('\n')
    prev_line = Some(c.span.end.line)
    self.comment_idx += 1
    emitted = true
  }
  if emitted && prev_line is Some(pl) && next_start_line > pl + 1 {
    self.buf.write_char('\n')
  }
  emitted
}

///|
/// Flushes all unconsumed comments strictly ending before `end_offset` (or all
/// remaining comments when `end_offset` is `None`) at `indent`.
fn Formatter::flush_trailing_comments(
  self : Formatter,
  end_offset : Int?,
  indent : Int,
  prev_end_line : Int?,
) -> Bool {
  let mut emitted = false
  let mut prev_line = prev_end_line
  while self.peek_comment() is Some(c) {
    match end_offset {
      Some(lim) if c.span.end.offset >= lim => break
      _ => ()
    }
    if prev_line is Some(pl) && c.span.start.line > pl + 1 {
      self.buf.write_char('\n')
    }
    write_indent(self.buf, indent)
    self.buf.write_string(c.text)
    self.buf.write_char('\n')
    prev_line = Some(c.span.end.line)
    self.comment_idx += 1
    emitted = true
  }
  emitted
}

///|
fn list_elem_span(elem : ListElem) -> Span {
  match elem {
    Expr(expr) => expr.span()
    Comprehension(_, _, span) => span
  }
}

///|
fn binary_op_allows_newline_after(op : BinaryOp) -> Bool {
  match op {
    Div | Mod | Quo | Rem => false
    _ => true
  }
}

///|
fn Formatter::format_string_interp(
  self : Formatter,
  parts : Array[StringInterpPart],
  indent : Int,
) -> Unit {
  self.buf.write_char('"')
  for part in parts {
    match part {
      Text(text) => write_escaped_string_chunk(self.buf, text)
      Expr(expr) => {
        self.buf.write_string("\\(")
        self.format_expr_prec(expr, 1, indent)
        self.buf.write_char(')')
      }
    }
  }
  self.buf.write_char('"')
}

///|
fn Formatter::format_bytes_interp(
  self : Formatter,
  parts : Array[BytesInterpPart],
  indent : Int,
) -> Unit {
  self.buf.write_char('\'')
  for part in parts {
    match part {
      BytesChunk(chunk) => write_escaped_bytes_chunk(self.buf, chunk)
      Expr(expr) => {
        self.buf.write_string("\\(")
        self.format_expr_prec(expr, 1, indent)
        self.buf.write_char(')')
      }
    }
  }
  self.buf.write_char('\'')
}

///|
fn format_attribute(buf : StringBuilder, attr : Attribute) -> Unit {
  buf.write_char('@')
  buf.write_string(attr.name)
  buf.write_char('(')
  buf.write_string(attr.body)
  buf.write_char(')')
}

///|
fn format_import_spec(buf : StringBuilder, spec : ImportSpec) -> Unit {
  match spec.alias_name {
    Some(alias_name) => {
      buf.write_string(alias_name)
      buf.write_char(' ')
    }
    None => ()
  }
  format_string_lit(buf, spec.path)
}

///|
fn Formatter::format_import_decl(self : Formatter, decl : ImportDecl) -> Unit {
  if !decl.grouped && decl.specs.length() == 1 {
    self.buf.write_string("import ")
    format_import_spec(self.buf, decl.specs[0])
  } else if decl.specs.is_empty() && !self.has_comment_in_span(decl.span) {
    self.buf.write_string("import ()")
  } else {
    self.buf.write_string("import (")
    let open_limit = if !decl.specs.is_empty() {
      decl.specs[0].span.start.offset
    } else {
      decl.span.end.offset - 1
    }
    let _ = self.emit_open_delim_comment(decl.span.start, open_limit)
    self.buf.write_char('\n')
    let mut last_end_line : Int? = None
    for i, spec in decl.specs {
      let _ = self.emit_leading_comments(
        spec.span.start.offset,
        spec.span.start.line,
        1,
        last_end_line,
      )
      self.buf.write_char('\t')
      format_import_spec(self.buf, spec)
      let inline_limit = if i + 1 < decl.specs.length() {
        decl.specs[i + 1].span.start.offset
      } else {
        decl.span.end.offset - 1
      }
      let _ = self.emit_inline_comment(spec.span.end, Some(inline_limit))
      self.buf.write_char('\n')
      last_end_line = Some(spec.span.end.line)
    }
    let _ = self.flush_trailing_comments(
      Some(decl.span.end.offset),
      1,
      last_end_line,
    )
    self.buf.write_char(')')
  }
}

///|
fn unary_op_str(op : UnaryOp) -> String {
  match op {
    Plus => "+"
    Minus => "-"
    Not => "!"
    Default => "*"
    Lt => "<"
    Le => "<="
    Gt => ">"
    Ge => ">="
    Neq => "!="
    Match => "=~"
    NotMatch => "!~"
  }
}

///|
fn unary_needs_parens(outer : UnaryOp, inner : UnaryOp) -> Bool {
  match (outer, inner) {
    (Not | Lt | Gt | Le | Ge | Neq, Match) => true
    (Minus, Minus) | (Plus, Plus) => true
    _ => false
  }
}

///|
fn binary_op_str(op : BinaryOp) -> String {
  match op {
    Or => "|"
    And => "&"
    Lor => "||"
    Land => "&&"
    Eq => "=="
    Neq => "!="
    Lt => "<"
    Le => "<="
    Gt => ">"
    Ge => ">="
    Match => "=~"
    NotMatch => "!~"
    Add => "+"
    Sub => "-"
    Mul => "*"
    QuoSlash => "/"
    Div => "div"
    Mod => "mod"
    Quo => "quo"
    Rem => "rem"
  }
}

///|
fn binary_prec(op : BinaryOp) -> Int {
  match op {
    Or => 1
    And => 2
    Lor => 3
    Land => 4
    Eq | Neq | Lt | Le | Gt | Ge | Match | NotMatch => 5
    Add | Sub => 6
    Mul | QuoSlash | Div | Mod | Quo | Rem => 7
  }
}

///|
fn unwrap_parens(expr : Expr) -> Expr {
  let mut current = expr
  while true {
    match current {
      Paren(inner, _) => current = inner
      _ => break
    }
  }
  current
}

///|
fn Formatter::unwrap_comment_free_parens(self : Formatter, expr : Expr) -> Expr {
  let mut current = expr
  while true {
    match current {
      Paren(inner, span) if !self.has_comment_in_span(span) => current = inner
      _ => break
    }
  }
  current
}

///|
fn Formatter::format_paren_with_comments(
  self : Formatter,
  inner : Expr,
  span : Span,
  indent : Int,
) -> Unit {
  self.buf.write_char('(')
  let inner_span = inner.span()
  let _ = self.emit_open_delim_comment(span.start, inner_span.start.offset)
  self.buf.write_char('\n')
  let _ = self.emit_leading_comments(
    inner_span.start.offset,
    inner_span.start.line,
    indent + 1,
    None,
  )
  write_indent(self.buf, indent + 1)
  self.format_expr_prec(inner, 0, indent + 1)
  let _ = self.emit_inline_comment(inner_span.end, Some(span.end.offset - 1))
  self.buf.write_char('\n')
  let _ = self.flush_trailing_comments(
    Some(span.end.offset),
    indent + 1,
    Some(inner_span.end.line),
  )
  write_indent(self.buf, indent)
  self.buf.write_char(')')
}

///|
fn expr_prec(expr : Expr) -> Int {
  match expr {
    Alias(_, _, _) => 0
    Binary(op, _, _, _) => binary_prec(op)
    Unary(_, _, _) => 8
    Paren(inner, _) => expr_prec(unwrap_parens(inner))
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_)
    | StringInterp(_, _)
    | BytesInterp(_, _)
    | Ident(_, _, _)
    | Struct(_, _)
    | List(_, _, _, _)
    | Selector(_, _, _)
    | Index(_, _, _)
    | Slice(_, _, _, _)
    | Call(_, _, _) => 9
  }
}

///|
fn Formatter::clauses_are_multiline(
  self : Formatter,
  clauses : Array[Clause],
) -> Bool {
  for clause in clauses {
    let multiline = match clause {
      For(_, _, iter, _) => self.expr_is_multiline(iter)
      If(cond, _) => self.expr_is_multiline(cond)
      Let(_, value, _) => self.expr_is_multiline(value)
    }
    if multiline {
      return true
    }
  }
  false
}

///|
fn Formatter::list_is_multiline(
  self : Formatter,
  elems : Array[ListElem],
  ellipsis_type : Expr?,
  span : Span,
) -> Bool {
  if self.has_comment_in_span(span) {
    return true
  }
  for elem in elems {
    let multiline = match elem {
      Expr(expr) => self.expr_is_multiline(expr)
      Comprehension(clauses, body, comp_span) => {
        let body_start = if clauses.is_empty() {
          comp_span.start
        } else {
          clauses[clauses.length() - 1].span().end
        }
        self.clauses_are_multiline(clauses) ||
        self.expr_is_multiline(body) ||
        self.has_comment_in_range(body_start.offset, comp_span.end.offset)
      }
    }
    if multiline {
      return true
    }
  }
  match ellipsis_type {
    Some(ty) => self.expr_is_multiline(ty)
    None => false
  }
}

///|
fn Formatter::expr_is_multiline(self : Formatter, expr : Expr) -> Bool {
  match expr {
    Struct(decls, span) => !decls.is_empty() || self.has_comment_in_span(span)
    List(elems, ellipsis_type, _, span) =>
      self.list_is_multiline(elems, ellipsis_type, span)
    Paren(inner, span) =>
      self.has_comment_in_span(span) || self.expr_is_multiline(inner)
    Unary(_, inner, _) | Alias(_, inner, _) => self.expr_is_multiline(inner)
    Binary(op, left, right, _) =>
      self.expr_is_multiline(left) ||
      self.expr_is_multiline(right) ||
      (
        binary_op_allows_newline_after(op) &&
        self.has_comment_in_range(
          left.span().end.offset,
          right.span().start.offset,
        )
      )
    Selector(target, _, _) => self.expr_is_multiline(target)
    Index(target, index, _) =>
      self.expr_is_multiline(target) || self.expr_is_multiline(index)
    Slice(target, low, high, _) => {
      if self.expr_is_multiline(target) {
        return true
      }
      if low is Some(lo) && self.expr_is_multiline(lo) {
        return true
      }
      if high is Some(hi) && self.expr_is_multiline(hi) {
        return true
      }
      false
    }
    Call(callee, args, span) => {
      if self.expr_is_multiline(callee) ||
        self.has_comment_in_range(callee.span().end.offset, span.end.offset) {
        return true
      }
      for arg in args {
        if self.expr_is_multiline(arg) {
          return true
        }
      }
      false
    }
    StringInterp(parts, _) => {
      for part in parts {
        if part is Expr(e) && self.expr_is_multiline(e) {
          return true
        }
      }
      false
    }
    BytesInterp(parts, _) => {
      for part in parts {
        if part is Expr(e) && self.expr_is_multiline(e) {
          return true
        }
      }
      false
    }
    Null(_)
    | Bool(_, _)
    | Int(_, _)
    | Float(_, _)
    | String(_, _)
    | Bytes(_, _)
    | Bottom(_)
    | Ident(_, _, _) => false
  }
}

///|
fn format_selector_label(buf : StringBuilder, label : SelectorLabel) -> Unit {
  match label {
    Ident(name, kind) => format_ident(buf, name, kind)
    StringLit(text) => format_string_lit(buf, text)
  }
}

///|
fn Formatter::expr_starts_with_match(
  self : Formatter,
  expr : Expr,
  min_prec : Int,
) -> Bool {
  let e = self.unwrap_comment_free_parens(expr)
  if e is Paren(_, _) {
    return false
  }
  if expr_prec(e) < min_prec {
    return false
  }
  match e {
    Unary(Match, _, _) => true
    Binary(op, left, _, _) => self.expr_starts_with_match(left, binary_prec(op))
    Selector(target, _, _)
    | Index(target, _, _)
    | Slice(target, _, _, _)
    | Call(target, _, _) => self.expr_starts_with_match(target, 9)
    _ => false
  }
}

///|
fn Formatter::format_label(
  self : Formatter,
  label : Label,
  indent : Int,
) -> Unit {
  match label {
    Ident(name, kind, _) => format_ident(self.buf, name, kind)
    StringLit(text, _) => format_string_lit(self.buf, text)
    DynamicExpr(expr, _) => {
      self.buf.write_char('(')
      self.format_expr_prec(expr, 0, indent)
      self.buf.write_char(')')
    }
    DynamicInterp(parts, _) => self.format_string_interp(parts, indent)
    Pattern(alias_name, expr, _) => {
      self.buf.write_char('[')
      match alias_name {
        Some(name) => {
          self.buf.write_string(name)
          self.buf.write_char('=')
          if self.expr_starts_with_match(expr, 1) {
            self.buf.write_char(' ')
          }
        }
        None => ()
      }
      self.format_expr_prec(expr, 1, indent)
      self.buf.write_char(']')
    }
  }
}

///|
fn Formatter::format_field_label(
  self : Formatter,
  field_label : FieldLabel,
  indent : Int,
) -> Unit {
  match field_label.alias_name {
    Some(name) => {
      self.buf.write_string(name)
      self.buf.write_char('=')
    }
    None => ()
  }
  self.format_label(field_label.label, indent)
  match field_label.constraint {
    Normal => ()
    Optional => self.buf.write_char('?')
    Required => self.buf.write_char('!')
  }
}

///|
fn Formatter::format_clause(
  self : Formatter,
  clause : Clause,
  indent : Int,
) -> Unit {
  match clause {
    For(key_opt, val_name, iter, _) => {
      self.buf.write_string("for ")
      match key_opt {
        Some(key_name) => {
          self.buf.write_string(key_name)
          self.buf.write_string(", ")
        }
        None => ()
      }
      self.buf.write_string(val_name)
      self.buf.write_string(" in ")
      self.format_expr_prec(iter, 1, indent)
    }
    If(cond, _) => {
      self.buf.write_string("if ")
      self.format_expr_prec(cond, 1, indent)
    }
    Let(name, value, _) => {
      self.buf.write_string("let ")
      self.buf.write_string(name)
      self.buf.write_string(" = ")
      self.format_expr_prec(value, 1, indent)
    }
  }
}

///|
fn Formatter::format_clauses(
  self : Formatter,
  clauses : Array[Clause],
  indent : Int,
) -> Unit {
  for i, clause in clauses {
    if i > 0 {
      self.buf.write_char(' ')
    }
    self.format_clause(clause, indent)
  }
}

///|
fn Formatter::format_struct_decls(
  self : Formatter,
  decls : Array[Decl],
  span : Span,
  indent : Int,
) -> Unit {
  if decls.is_empty() && !self.has_comment_in_span(span) {
    self.buf.write_string("{}")
    return
  }
  self.buf.write_char('{')
  let open_limit = if !decls.is_empty() {
    decls[0].span().start.offset
  } else {
    span.end.offset - 1
  }
  let _ = self.emit_open_delim_comment(span.start, open_limit)
  self.buf.write_char('\n')
  let mut last_end_line : Int? = None
  for i, decl in decls {
    let decl_span = decl.span()
    let _ = self.emit_leading_comments(
      decl_span.start.offset,
      decl_span.start.line,
      indent + 1,
      last_end_line,
    )
    self.format_decl(decl, indent + 1)
    let inline_limit = if i + 1 < decls.length() {
      decls[i + 1].span().start.offset
    } else {
      span.end.offset - 1
    }
    let _ = self.emit_inline_comment(decl_span.end, Some(inline_limit))
    self.buf.write_char('\n')
    last_end_line = Some(decl_span.end.line)
  }
  let _ = self.flush_trailing_comments(
    Some(span.end.offset),
    indent + 1,
    last_end_line,
  )
  write_indent(self.buf, indent)
  self.buf.write_char('}')
}

///|
fn Formatter::format_list_elem(
  self : Formatter,
  elem : ListElem,
  indent : Int,
) -> Unit {
  match elem {
    Expr(expr) => self.format_expr_prec(expr, 0, indent)
    Comprehension(clauses, body, span) => {
      self.format_clauses(clauses, indent)
      if !clauses.is_empty() {
        self.buf.write_char(' ')
      }
      let body_u = self.unwrap_comment_free_parens(body)
      match body_u {
        Struct(decls, struct_span) =>
          self.format_struct_decls(decls, struct_span, indent)
        _ => {
          let body_start = if clauses.is_empty() {
            span.start
          } else {
            clauses[clauses.length() - 1].span().end
          }
          let has_body_comments = self.has_comment_in_range(
            body_start.offset,
            span.end.offset,
          )
          if self.expr_is_multiline(body_u) || has_body_comments {
            let body_span = body_u.span()
            self.buf.write_char('{')
            let _ = self.emit_open_delim_comment(
              body_start,
              body_span.start.offset,
            )
            self.buf.write_char('\n')
            let _ = self.emit_leading_comments(
              body_span.start.offset,
              body_span.start.line,
              indent + 1,
              None,
            )
            write_indent(self.buf, indent + 1)
            self.format_expr_prec(body_u, 0, indent + 1)
            let _ = self.emit_inline_comment(
              body_span.end,
              Some(span.end.offset - 1),
            )
            self.buf.write_char('\n')
            let _ = self.flush_trailing_comments(
              Some(span.end.offset),
              indent + 1,
              Some(body_span.end.line),
            )
            write_indent(self.buf, indent)
            self.buf.write_char('}')
          } else {
            self.buf.write_char('{')
            self.format_expr_prec(body_u, 0, indent)
            self.buf.write_char('}')
          }
        }
      }
    }
  }
}

///|
fn Formatter::format_list(
  self : Formatter,
  elems : Array[ListElem],
  ellipsis_type : Expr?,
  has_ellipsis : Bool,
  span : Span,
  indent : Int,
) -> Unit {
  let show_ellipsis = has_ellipsis || ellipsis_type is Some(_)
  if elems.is_empty() && !show_ellipsis && !self.has_comment_in_span(span) {
    self.buf.write_string("[]")
    return
  }
  if self.list_is_multiline(elems, ellipsis_type, span) {
    self.buf.write_char('[')
    let open_limit = if !elems.is_empty() {
      list_elem_span(elems[0]).start.offset
    } else if ellipsis_type is Some(ty) {
      ty.span().start.offset
    } else {
      span.end.offset - 1
    }
    let _ = self.emit_open_delim_comment(span.start, open_limit)
    self.buf.write_char('\n')
    let mut last_end_line : Int? = None
    for i, elem in elems {
      let elem_span = list_elem_span(elem)
      let _ = self.emit_leading_comments(
        elem_span.start.offset,
        elem_span.start.line,
        indent + 1,
        last_end_line,
      )
      write_indent(self.buf, indent + 1)
      self.format_list_elem(elem, indent + 1)
      self.buf.write_char(',')
      let inline_limit = if i + 1 < elems.length() {
        list_elem_span(elems[i + 1]).start.offset
      } else if ellipsis_type is Some(ty) {
        ty.span().start.offset
      } else {
        span.end.offset - 1
      }
      let _ = self.emit_inline_comment(elem_span.end, Some(inline_limit))
      self.buf.write_char('\n')
      last_end_line = Some(elem_span.end.line)
    }
    if show_ellipsis {
      match ellipsis_type {
        Some(ty) => {
          let ty_span = ty.span()
          let _ = self.emit_leading_comments(
            ty_span.start.offset,
            ty_span.start.line,
            indent + 1,
            last_end_line,
          )
          write_indent(self.buf, indent + 1)
          self.buf.write_string("...")
          self.format_expr_prec(ty, 1, indent + 1)
          self.buf.write_char(',')
          let _ = self.emit_inline_comment(
            ty_span.end,
            Some(span.end.offset - 1),
          )
          self.buf.write_char('\n')
          last_end_line = Some(ty_span.end.line)
        }
        None => {
          write_indent(self.buf, indent + 1)
          self.buf.write_string("...,\n")
          last_end_line = None
        }
      }
    }
    let _ = self.flush_trailing_comments(
      Some(span.end.offset),
      indent + 1,
      last_end_line,
    )
    write_indent(self.buf, indent)
    self.buf.write_char(']')
  } else {
    self.buf.write_char('[')
    for i, elem in elems {
      if i > 0 {
        self.buf.write_string(", ")
      }
      self.format_list_elem(elem, indent)
    }
    if show_ellipsis {
      if !elems.is_empty() {
        self.buf.write_string(", ")
      }
      self.buf.write_string("...")
      match ellipsis_type {
        Some(ty) => self.format_expr_prec(ty, 1, indent)
        None => ()
      }
    }
    self.buf.write_char(']')
  }
}

///|
fn Formatter::format_decl(self : Formatter, decl : Decl, indent : Int) -> Unit {
  write_indent(self.buf, indent)
  match decl {
    Field(labels, value, attrs, _) => {
      for i, field_label in labels {
        if i > 0 {
          self.buf.write_char(' ')
        }
        self.format_field_label(field_label, indent)
        self.buf.write_char(':')
      }
      if !labels.is_empty() {
        self.buf.write_char(' ')
      }
      self.format_expr_prec(value, 0, indent)
      for attr in attrs {
        self.buf.write_char(' ')
        format_attribute(self.buf, attr)
      }
    }
    Let(name, value, _) => {
      self.buf.write_string("let ")
      self.buf.write_string(name)
      self.buf.write_string(" = ")
      self.format_expr_prec(value, 1, indent)
    }
    Embed(expr, attrs, _) => {
      self.format_expr_prec(expr, 0, indent)
      for attr in attrs {
        self.buf.write_char(' ')
        format_attribute(self.buf, attr)
      }
    }
    Ellipsis(_) => self.buf.write_string("...")
    Comprehension(clauses, decls, span) => {
      self.format_clauses(clauses, indent)
      if !clauses.is_empty() {
        self.buf.write_char(' ')
      }
      let body_start = if clauses.is_empty() {
        span.start
      } else {
        clauses[clauses.length() - 1].span().end
      }
      self.format_struct_decls(
        decls,
        { start: body_start, end: span.end, },
        indent,
      )
    }
    Attribute(attr) => format_attribute(self.buf, attr)
  }
}

///|
fn Formatter::format_expr_prec(
  self : Formatter,
  expr : Expr,
  min_prec : Int,
  indent : Int,
) -> Unit {
  let e = self.unwrap_comment_free_parens(expr)
  match e {
    Paren(inner, span) => {
      self.format_paren_with_comments(inner, span, indent)
      return
    }
    _ => ()
  }
  let prec = expr_prec(e)
  let needs_parens = prec < min_prec
  if needs_parens {
    self.buf.write_char('(')
  }
  match e {
    Null(_) => self.buf.write_string("null")
    Bool(true, _) => self.buf.write_string("true")
    Bool(false, _) => self.buf.write_string("false")
    Int(raw, _) | Float(raw, _) => self.buf.write_string(raw)
    String(text, _) => format_string_lit(self.buf, text)
    Bytes(data, _) => format_bytes_lit(self.buf, data)
    Bottom(_) => self.buf.write_string("_|_")
    StringInterp(parts, _) => self.format_string_interp(parts, indent)
    BytesInterp(parts, _) => self.format_bytes_interp(parts, indent)
    Ident(name, kind, _) => format_ident(self.buf, name, kind)
    Unary(op, inner, _) => {
      self.buf.write_string(unary_op_str(op))
      let inner_u = self.unwrap_comment_free_parens(inner)
      match inner_u {
        Unary(inner_op, _, _) if unary_needs_parens(op, inner_op) => {
          self.buf.write_char('(')
          self.format_expr_prec(inner_u, 0, indent)
          self.buf.write_char(')')
        }
        _ => self.format_expr_prec(inner_u, 8, indent)
      }
    }
    Binary(op, left, right, _) => {
      let p = binary_prec(op)
      self.format_expr_prec(left, p, indent)
      self.buf.write_char(' ')
      self.buf.write_string(binary_op_str(op))
      let left_end = left.span().end
      let right_start = right.span().start
      if binary_op_allows_newline_after(op) &&
        self.has_comment_in_range(left_end.offset, right_start.offset) {
        let _ = self.emit_inline_comment(left_end, Some(right_start.offset))
        self.buf.write_char('\n')
        let _ = self.emit_leading_comments(
          right_start.offset,
          right_start.line,
          indent,
          Some(left_end.line),
        )
        write_indent(self.buf, indent)
        self.format_expr_prec(right, p + 1, indent)
      } else {
        self.buf.write_char(' ')
        self.format_expr_prec(right, p + 1, indent)
      }
    }
    Struct(decls, span) => self.format_struct_decls(decls, span, indent)
    List(elems, ellipsis_type, has_ellipsis, span) =>
      self.format_list(elems, ellipsis_type, has_ellipsis, span, indent)
    Selector(target, label, _) => {
      self.format_expr_prec(target, 9, indent)
      self.buf.write_char('.')
      format_selector_label(self.buf, label)
    }
    Index(target, index, _) => {
      self.format_expr_prec(target, 9, indent)
      self.buf.write_char('[')
      self.format_expr_prec(index, 1, indent)
      self.buf.write_char(']')
    }
    Slice(target, low, high, _) => {
      self.format_expr_prec(target, 9, indent)
      self.buf.write_char('[')
      match low {
        Some(lo) => self.format_expr_prec(lo, 1, indent)
        None => ()
      }
      self.buf.write_char(':')
      match high {
        Some(hi) => self.format_expr_prec(hi, 1, indent)
        None => ()
      }
      self.buf.write_char(']')
    }
    Call(callee, args, span) => {
      self.format_expr_prec(callee, 9, indent)
      self.buf.write_char('(')
      let callee_end = callee.span().end
      if self.has_comment_in_range(callee_end.offset, span.end.offset) {
        let open_limit = if !args.is_empty() {
          args[0].span().start.offset
        } else {
          span.end.offset - 1
        }
        let _ = self.emit_open_delim_comment(callee_end, open_limit)
        self.buf.write_char('\n')
        let mut last_end_line : Int? = None
        for i, arg in args {
          let arg_span = arg.span()
          let _ = self.emit_leading_comments(
            arg_span.start.offset,
            arg_span.start.line,
            indent + 1,
            last_end_line,
          )
          write_indent(self.buf, indent + 1)
          self.format_expr_prec(arg, 1, indent + 1)
          self.buf.write_char(',')
          let inline_limit = if i + 1 < args.length() {
            args[i + 1].span().start.offset
          } else {
            span.end.offset - 1
          }
          let _ = self.emit_inline_comment(arg_span.end, Some(inline_limit))
          self.buf.write_char('\n')
          last_end_line = Some(arg_span.end.line)
        }
        let _ = self.flush_trailing_comments(
          Some(span.end.offset),
          indent + 1,
          last_end_line,
        )
        write_indent(self.buf, indent)
      } else {
        for i, arg in args {
          if i > 0 {
            self.buf.write_string(", ")
          }
          self.format_expr_prec(arg, 1, indent)
        }
      }
      self.buf.write_char(')')
    }
    Alias(name, inner, _) => {
      self.buf.write_string(name)
      self.buf.write_char('=')
      if self.expr_starts_with_match(inner, 1) {
        self.buf.write_char(' ')
      }
      self.format_expr_prec(inner, 1, indent)
    }
    Paren(inner, span) => self.format_paren_with_comments(inner, span, indent)
  }
  if needs_parens {
    self.buf.write_char(')')
  }
}

///|
/// Formats a CUE expression AST node into canonical `cue fmt`-style source text.
pub fn format_expr(expr : Expr) -> String {
  let fmt = Formatter::new([])
  fmt.format_expr_prec(expr, 0, 0)
  fmt.buf.to_string()
}

///|
fn next_section_start_offset(
  pkg : PackageClause?,
  imports : Array[ImportDecl],
  decls : Array[Decl],
) -> Int? {
  match pkg {
    Some(p) => Some(p.span.start.offset)
    None =>
      if !imports.is_empty() {
        Some(imports[0].span.start.offset)
      } else if !decls.is_empty() {
        Some(decls[0].span().start.offset)
      } else {
        None
      }
  }
}

///|
/// Formats a CUE file AST node together with its lexed line comments into
/// canonical `cue fmt`-style source text.
///
/// Non-empty files always terminate with a single trailing newline (`\n`).
/// When `comments` is empty, output is byte-for-byte identical to `format_file`.
pub fn format_file_with_comments(
  file : File,
  comments : Array[Comment],
) -> String {
  let fmt = Formatter::new(comments)
  let mut has_content = false
  let mut last_end_line : Int? = None
  if !file.pre_package_attrs.is_empty() {
    let after_attrs = next_section_start_offset(
      file.package_clause,
      file.imports,
      file.decls,
    )
    for i, attr in file.pre_package_attrs {
      let _ = fmt.emit_leading_comments(
        attr.span.start.offset,
        attr.span.start.line,
        0,
        last_end_line,
      )
      format_attribute(fmt.buf, attr)
      let inline_limit = if i + 1 < file.pre_package_attrs.length() {
        Some(file.pre_package_attrs[i + 1].span.start.offset)
      } else {
        after_attrs
      }
      let _ = fmt.emit_inline_comment(attr.span.end, inline_limit)
      fmt.buf.write_char('\n')
      last_end_line = Some(attr.span.end.line)
    }
    has_content = true
  }
  match file.package_clause {
    Some(pkg) => {
      if has_content {
        fmt.buf.write_char('\n')
      }
      let _ = fmt.emit_leading_comments(
        pkg.span.start.offset,
        pkg.span.start.line,
        0,
        None,
      )
      fmt.buf.write_string("package ")
      fmt.buf.write_string(pkg.name)
      let after_pkg = next_section_start_offset(None, file.imports, file.decls)
      let _ = fmt.emit_inline_comment(pkg.span.end, after_pkg)
      fmt.buf.write_char('\n')
      last_end_line = Some(pkg.span.end.line)
      has_content = true
    }
    None => ()
  }
  if !file.imports.is_empty() {
    if has_content {
      fmt.buf.write_char('\n')
    }
    let after_imports = next_section_start_offset(None, [], file.decls)
    for i, imp in file.imports {
      let prev_line = if i == 0 && has_content { None } else { last_end_line }
      let lead_before = if !imp.grouped && imp.specs.length() == 1 {
        imp.specs[0].span.start.offset
      } else {
        imp.span.start.offset
      }
      let _ = fmt.emit_leading_comments(
        lead_before,
        imp.span.start.line,
        0,
        prev_line,
      )
      fmt.format_import_decl(imp)
      let inline_limit = if i + 1 < file.imports.length() {
        Some(file.imports[i + 1].span.start.offset)
      } else {
        after_imports
      }
      let _ = fmt.emit_inline_comment(imp.span.end, inline_limit)
      fmt.buf.write_char('\n')
      last_end_line = Some(imp.span.end.line)
    }
    has_content = true
  }
  if !file.decls.is_empty() {
    if has_content {
      fmt.buf.write_char('\n')
    }
    for i, decl in file.decls {
      let decl_span = decl.span()
      let prev_line = if i == 0 && has_content { None } else { last_end_line }
      let _ = fmt.emit_leading_comments(
        decl_span.start.offset,
        decl_span.start.line,
        0,
        prev_line,
      )
      fmt.format_decl(decl, 0)
      let inline_limit = if i + 1 < file.decls.length() {
        Some(file.decls[i + 1].span().start.offset)
      } else {
        None
      }
      let _ = fmt.emit_inline_comment(decl_span.end, inline_limit)
      fmt.buf.write_char('\n')
      last_end_line = Some(decl_span.end.line)
    }
    has_content = true
  }
  let _ = fmt.flush_trailing_comments(None, 0, last_end_line)
  fmt.buf.to_string()
}

///|
/// Formats a CUE file AST node into canonical `cue fmt`-style source text.
///
/// Non-empty files always terminate with a single trailing newline (`\n`).
pub fn format_file(file : File) -> String {
  format_file_with_comments(file, [])
}

///|
/// Parses and formats a CUE source string into canonical `cue fmt`-style text,
/// preserving line comments.
pub fn format(source : String) -> Result[String, SyntaxError] {
  let (_, comments) = match tokenize_with_comments(source) {
    Ok(res) => res
    Err(err) => return Err(SyntaxError::Lex(err))
  }
  match parse_file(source) {
    Ok(file) => Ok(format_file_with_comments(file, comments))
    Err(err) => Err(err)
  }
}
