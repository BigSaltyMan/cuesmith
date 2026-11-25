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
fn format_string_interp(
  buf : StringBuilder,
  parts : Array[StringInterpPart],
  indent : Int,
) -> Unit {
  buf.write_char('"')
  for part in parts {
    match part {
      Text(text) => write_escaped_string_chunk(buf, text)
      Expr(expr) => {
        buf.write_string("\\(")
        format_expr_prec(buf, expr, 1, indent)
        buf.write_char(')')
      }
    }
  }
  buf.write_char('"')
}

///|
fn format_bytes_interp(
  buf : StringBuilder,
  parts : Array[BytesInterpPart],
  indent : Int,
) -> Unit {
  buf.write_char('\'')
  for part in parts {
    match part {
      BytesChunk(chunk) => write_escaped_bytes_chunk(buf, chunk)
      Expr(expr) => {
        buf.write_string("\\(")
        format_expr_prec(buf, expr, 1, indent)
        buf.write_char(')')
      }
    }
  }
  buf.write_char('\'')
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
fn format_import_decl(buf : StringBuilder, decl : ImportDecl) -> Unit {
  if !decl.grouped && decl.specs.length() == 1 {
    buf.write_string("import ")
    format_import_spec(buf, decl.specs[0])
  } else if decl.specs.is_empty() {
    buf.write_string("import ()")
  } else {
    buf.write_string("import (\n")
    for spec in decl.specs {
      buf.write_char('\t')
      format_import_spec(buf, spec)
      buf.write_char('\n')
    }
    buf.write_char(')')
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
fn clauses_are_multiline(clauses : Array[Clause]) -> Bool {
  for clause in clauses {
    let multiline = match clause {
      For(_, _, iter, _) => expr_is_multiline(iter)
      If(cond, _) => expr_is_multiline(cond)
      Let(_, value, _) => expr_is_multiline(value)
    }
    if multiline {
      return true
    }
  }
  false
}

///|
fn list_is_multiline(elems : Array[ListElem], ellipsis_type : Expr?) -> Bool {
  for elem in elems {
    let multiline = match elem {
      Expr(expr) => expr_is_multiline(expr)
      Comprehension(clauses, body, _) =>
        clauses_are_multiline(clauses) || expr_is_multiline(body)
    }
    if multiline {
      return true
    }
  }
  match ellipsis_type {
    Some(ty) => expr_is_multiline(ty)
    None => false
  }
}

///|
fn expr_is_multiline(expr : Expr) -> Bool {
  match expr {
    Struct(decls, _) => !decls.is_empty()
    List(elems, ellipsis_type, _, _) => list_is_multiline(elems, ellipsis_type)
    Paren(inner, _) | Unary(_, inner, _) | Alias(_, inner, _) =>
      expr_is_multiline(inner)
    Binary(_, left, right, _) =>
      expr_is_multiline(left) || expr_is_multiline(right)
    Selector(target, _, _) => expr_is_multiline(target)
    Index(target, index, _) =>
      expr_is_multiline(target) || expr_is_multiline(index)
    Slice(target, low, high, _) => {
      if expr_is_multiline(target) {
        return true
      }
      if low is Some(lo) && expr_is_multiline(lo) {
        return true
      }
      if high is Some(hi) && expr_is_multiline(hi) {
        return true
      }
      false
    }
    Call(callee, args, _) => {
      if expr_is_multiline(callee) {
        return true
      }
      for arg in args {
        if expr_is_multiline(arg) {
          return true
        }
      }
      false
    }
    StringInterp(parts, _) => {
      for part in parts {
        if part is Expr(e) && expr_is_multiline(e) {
          return true
        }
      }
      false
    }
    BytesInterp(parts, _) => {
      for part in parts {
        if part is Expr(e) && expr_is_multiline(e) {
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
fn expr_starts_with_match(expr : Expr, min_prec : Int) -> Bool {
  let e = unwrap_parens(expr)
  if expr_prec(e) < min_prec {
    return false
  }
  match e {
    Unary(Match, _, _) => true
    Binary(op, left, _, _) => expr_starts_with_match(left, binary_prec(op))
    Selector(target, _, _)
    | Index(target, _, _)
    | Slice(target, _, _, _)
    | Call(target, _, _) => expr_starts_with_match(target, 9)
    _ => false
  }
}

///|
fn format_label(buf : StringBuilder, label : Label, indent : Int) -> Unit {
  match label {
    Ident(name, kind, _) => format_ident(buf, name, kind)
    StringLit(text, _) => format_string_lit(buf, text)
    DynamicExpr(expr, _) => {
      buf.write_char('(')
      format_expr_prec(buf, expr, 0, indent)
      buf.write_char(')')
    }
    DynamicInterp(parts, _) => format_string_interp(buf, parts, indent)
    Pattern(alias_name, expr, _) => {
      buf.write_char('[')
      match alias_name {
        Some(name) => {
          buf.write_string(name)
          buf.write_char('=')
          if expr_starts_with_match(expr, 1) {
            buf.write_char(' ')
          }
        }
        None => ()
      }
      format_expr_prec(buf, expr, 1, indent)
      buf.write_char(']')
    }
  }
}

///|
fn format_field_label(
  buf : StringBuilder,
  field_label : FieldLabel,
  indent : Int,
) -> Unit {
  match field_label.alias_name {
    Some(name) => {
      buf.write_string(name)
      buf.write_char('=')
    }
    None => ()
  }
  format_label(buf, field_label.label, indent)
  match field_label.constraint {
    Normal => ()
    Optional => buf.write_char('?')
    Required => buf.write_char('!')
  }
}

///|
fn format_clause(buf : StringBuilder, clause : Clause, indent : Int) -> Unit {
  match clause {
    For(key_opt, val_name, iter, _) => {
      buf.write_string("for ")
      match key_opt {
        Some(key_name) => {
          buf.write_string(key_name)
          buf.write_string(", ")
        }
        None => ()
      }
      buf.write_string(val_name)
      buf.write_string(" in ")
      format_expr_prec(buf, iter, 1, indent)
    }
    If(cond, _) => {
      buf.write_string("if ")
      format_expr_prec(buf, cond, 1, indent)
    }
    Let(name, value, _) => {
      buf.write_string("let ")
      buf.write_string(name)
      buf.write_string(" = ")
      format_expr_prec(buf, value, 1, indent)
    }
  }
}

///|
fn format_clauses(
  buf : StringBuilder,
  clauses : Array[Clause],
  indent : Int,
) -> Unit {
  for i, clause in clauses {
    if i > 0 {
      buf.write_char(' ')
    }
    format_clause(buf, clause, indent)
  }
}

///|
fn format_struct_decls(
  buf : StringBuilder,
  decls : Array[Decl],
  indent : Int,
) -> Unit {
  if decls.is_empty() {
    buf.write_string("{}")
    return
  }
  buf.write_string("{\n")
  for decl in decls {
    format_decl(buf, decl, indent + 1)
    buf.write_char('\n')
  }
  write_indent(buf, indent)
  buf.write_char('}')
}

///|
fn format_list_elem(buf : StringBuilder, elem : ListElem, indent : Int) -> Unit {
  match elem {
    Expr(expr) => format_expr_prec(buf, expr, 0, indent)
    Comprehension(clauses, body, _) => {
      format_clauses(buf, clauses, indent)
      if !clauses.is_empty() {
        buf.write_char(' ')
      }
      let body_u = unwrap_parens(body)
      match body_u {
        Struct(decls, _) => format_struct_decls(buf, decls, indent)
        _ =>
          if expr_is_multiline(body_u) {
            buf.write_string("{\n")
            write_indent(buf, indent + 1)
            format_expr_prec(buf, body_u, 0, indent + 1)
            buf.write_char('\n')
            write_indent(buf, indent)
            buf.write_char('}')
          } else {
            buf.write_char('{')
            format_expr_prec(buf, body_u, 0, indent)
            buf.write_char('}')
          }
      }
    }
  }
}

///|
fn format_list(
  buf : StringBuilder,
  elems : Array[ListElem],
  ellipsis_type : Expr?,
  has_ellipsis : Bool,
  indent : Int,
) -> Unit {
  let show_ellipsis = has_ellipsis || ellipsis_type is Some(_)
  if elems.is_empty() && !show_ellipsis {
    buf.write_string("[]")
    return
  }
  if list_is_multiline(elems, ellipsis_type) {
    buf.write_string("[\n")
    for elem in elems {
      write_indent(buf, indent + 1)
      format_list_elem(buf, elem, indent + 1)
      buf.write_string(",\n")
    }
    if show_ellipsis {
      write_indent(buf, indent + 1)
      buf.write_string("...")
      match ellipsis_type {
        Some(ty) => format_expr_prec(buf, ty, 1, indent + 1)
        None => ()
      }
      buf.write_string(",\n")
    }
    write_indent(buf, indent)
    buf.write_char(']')
  } else {
    buf.write_char('[')
    for i, elem in elems {
      if i > 0 {
        buf.write_string(", ")
      }
      format_list_elem(buf, elem, indent)
    }
    if show_ellipsis {
      if !elems.is_empty() {
        buf.write_string(", ")
      }
      buf.write_string("...")
      match ellipsis_type {
        Some(ty) => format_expr_prec(buf, ty, 1, indent)
        None => ()
      }
    }
    buf.write_char(']')
  }
}

///|
fn format_decl(buf : StringBuilder, decl : Decl, indent : Int) -> Unit {
  write_indent(buf, indent)
  match decl {
    Field(labels, value, attrs, _) => {
      for i, field_label in labels {
        if i > 0 {
          buf.write_char(' ')
        }
        format_field_label(buf, field_label, indent)
        buf.write_char(':')
      }
      if !labels.is_empty() {
        buf.write_char(' ')
      }
      format_expr_prec(buf, value, 0, indent)
      for attr in attrs {
        buf.write_char(' ')
        format_attribute(buf, attr)
      }
    }
    Let(name, value, _) => {
      buf.write_string("let ")
      buf.write_string(name)
      buf.write_string(" = ")
      format_expr_prec(buf, value, 1, indent)
    }
    Embed(expr, attrs, _) => {
      format_expr_prec(buf, expr, 0, indent)
      for attr in attrs {
        buf.write_char(' ')
        format_attribute(buf, attr)
      }
    }
    Ellipsis(_) => buf.write_string("...")
    Comprehension(clauses, decls, _) => {
      format_clauses(buf, clauses, indent)
      if !clauses.is_empty() {
        buf.write_char(' ')
      }
      format_struct_decls(buf, decls, indent)
    }
    Attribute(attr) => format_attribute(buf, attr)
  }
}

///|
fn format_expr_prec(
  buf : StringBuilder,
  expr : Expr,
  min_prec : Int,
  indent : Int,
) -> Unit {
  let e = unwrap_parens(expr)
  let prec = expr_prec(e)
  let needs_parens = prec < min_prec
  if needs_parens {
    buf.write_char('(')
  }
  match e {
    Null(_) => buf.write_string("null")
    Bool(true, _) => buf.write_string("true")
    Bool(false, _) => buf.write_string("false")
    Int(raw, _) | Float(raw, _) => buf.write_string(raw)
    String(text, _) => format_string_lit(buf, text)
    Bytes(data, _) => format_bytes_lit(buf, data)
    Bottom(_) => buf.write_string("_|_")
    StringInterp(parts, _) => format_string_interp(buf, parts, indent)
    BytesInterp(parts, _) => format_bytes_interp(buf, parts, indent)
    Ident(name, kind, _) => format_ident(buf, name, kind)
    Unary(op, inner, _) => {
      buf.write_string(unary_op_str(op))
      let inner_u = unwrap_parens(inner)
      match inner_u {
        Unary(inner_op, _, _) if unary_needs_parens(op, inner_op) => {
          buf.write_char('(')
          format_expr_prec(buf, inner_u, 0, indent)
          buf.write_char(')')
        }
        _ => format_expr_prec(buf, inner_u, 8, indent)
      }
    }
    Binary(op, left, right, _) => {
      let p = binary_prec(op)
      format_expr_prec(buf, left, p, indent)
      buf.write_char(' ')
      buf.write_string(binary_op_str(op))
      buf.write_char(' ')
      format_expr_prec(buf, right, p + 1, indent)
    }
    Struct(decls, _) => format_struct_decls(buf, decls, indent)
    List(elems, ellipsis_type, has_ellipsis, _) =>
      format_list(buf, elems, ellipsis_type, has_ellipsis, indent)
    Selector(target, label, _) => {
      format_expr_prec(buf, target, 9, indent)
      buf.write_char('.')
      format_selector_label(buf, label)
    }
    Index(target, index, _) => {
      format_expr_prec(buf, target, 9, indent)
      buf.write_char('[')
      format_expr_prec(buf, index, 1, indent)
      buf.write_char(']')
    }
    Slice(target, low, high, _) => {
      format_expr_prec(buf, target, 9, indent)
      buf.write_char('[')
      match low {
        Some(lo) => format_expr_prec(buf, lo, 1, indent)
        None => ()
      }
      buf.write_char(':')
      match high {
        Some(hi) => format_expr_prec(buf, hi, 1, indent)
        None => ()
      }
      buf.write_char(']')
    }
    Call(callee, args, _) => {
      format_expr_prec(buf, callee, 9, indent)
      buf.write_char('(')
      for i, arg in args {
        if i > 0 {
          buf.write_string(", ")
        }
        format_expr_prec(buf, arg, 1, indent)
      }
      buf.write_char(')')
    }
    Alias(name, inner, _) => {
      buf.write_string(name)
      buf.write_char('=')
      if expr_starts_with_match(inner, 1) {
        buf.write_char(' ')
      }
      format_expr_prec(buf, inner, 1, indent)
    }
    Paren(inner, _) => format_expr_prec(buf, inner, 0, indent)
  }
  if needs_parens {
    buf.write_char(')')
  }
}

///|
/// Formats a CUE expression AST node into canonical `cue fmt`-style source text.
pub fn format_expr(expr : Expr) -> String {
  let buf = StringBuilder()
  format_expr_prec(buf, expr, 0, 0)
  buf.to_string()
}

///|
/// Formats a CUE file AST node into canonical `cue fmt`-style source text.
///
/// Non-empty files always terminate with a single trailing newline (`\n`).
pub fn format_file(file : File) -> String {
  let buf = StringBuilder()
  let mut has_content = false
  if !file.pre_package_attrs.is_empty() {
    for i, attr in file.pre_package_attrs {
      if i > 0 {
        buf.write_char('\n')
      }
      format_attribute(buf, attr)
    }
    has_content = true
  }
  match file.package_clause {
    Some(pkg) => {
      if has_content {
        buf.write_string("\n\n")
      }
      buf.write_string("package ")
      buf.write_string(pkg.name)
      has_content = true
    }
    None => ()
  }
  if !file.imports.is_empty() {
    if has_content {
      buf.write_string("\n\n")
    }
    for i, imp in file.imports {
      if i > 0 {
        buf.write_char('\n')
      }
      format_import_decl(buf, imp)
    }
    has_content = true
  }
  if !file.decls.is_empty() {
    if has_content {
      buf.write_string("\n\n")
    }
    for i, decl in file.decls {
      if i > 0 {
        buf.write_char('\n')
      }
      format_decl(buf, decl, 0)
    }
    has_content = true
  }
  if has_content {
    buf.write_char('\n')
  }
  buf.to_string()
}

///|
/// Parses and formats a CUE source string into canonical `cue fmt`-style text.
pub fn format(source : String) -> Result[String, SyntaxError] {
  match parse_file(source) {
    Ok(file) => Ok(format_file(file))
    Err(err) => Err(err)
  }
}
